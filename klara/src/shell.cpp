#include "shell.hpp"

#include <algorithm>

#include "flutter.hpp"
#include "input.hpp"
#include "layers.hpp"
#include "outputs.hpp"
#include "protocols.hpp"

namespace klara {

// ── any window ────────────────────────────────────────────────────────────

Toplevel::Toplevel(Server &server, uint32_t id) : id(id), popup_tree(wlr_scene_tree_create(server.popups_tree)), s_(server) {
	wlr_scene_node_set_enabled(&popup_tree->node, false);
}

Toplevel::~Toplevel() { wlr_scene_node_destroy(&popup_tree->node); }

void Toplevel::request(const char *method) {
	if (mapped) s_.shell->send(method, id);
}

void Toplevel::send_map() {
	auto geo = geometry();
	width_ = geo.width;
	height_ = geo.height;
	s_.flutter->invoke("map", Json::object({
		{"id", id}, {"appId", app_id()}, {"title", title()}, {"width", width_}, {"height", height_},
		{"pid", pid()}, {"x11", x11()},
	}));
}

void Toplevel::on_mapped() {
	mapped = true;
	send_map();
	s_.capture->committed(*this);
}

void Toplevel::on_unmapped() {
	if (!std::exchange(mapped, false)) return;
	placed = false;
	wlr_scene_node_set_enabled(&tree->node, false);
	wlr_scene_node_set_enabled(&popup_tree->node, false);
	if (s_.shell->focused() == this) s_.shell->focus(0);
	s_.shell->send("unmap", id);
	s_.input->refresh_pointer();
	s_.shell->window_gone.notify();
}

void Toplevel::on_committed() {
	if (!mapped) return;
	s_.capture->committed(*this);
	auto geo = geometry();
	if (geo.width == width_ && geo.height == height_) return;
	width_ = geo.width;
	height_ = geo.height;
	s_.flutter->invoke("geometry", Json::object({{"id", id}, {"width", width_}, {"height", height_}}));
}

void Toplevel::on_title() {
	if (mapped) s_.flutter->invoke("title", Json::object({{"id", id}, {"title", title()}, {"appId", app_id()}}));
}

// ── xdg-shell windows ─────────────────────────────────────────────────────

namespace {

class XdgToplevel final : public Toplevel {
public:
	XdgToplevel(Server &server, uint32_t id, wlr_xdg_toplevel *xdg) : Toplevel(server, id), xdg_(xdg) {
		auto *base = xdg->base;
		tree = wlr_scene_xdg_surface_create(s_.clients_tree, base); // goes away with the surface
		wlr_scene_node_set_enabled(&tree->node, false);
		base->surface->data = popup_tree;

		map_.connect(base->surface->events.map, [this] { on_mapped(); });
		unmap_.connect(base->surface->events.unmap, [this] { on_unmapped(); });
		commit_.connect(base->surface->events.commit, [this] {
			// First commit: let the client pick its size; Sora places it.
			if (xdg_->base->initial_commit) wlr_xdg_toplevel_set_size(xdg_, 0, 0);
			else on_committed();
		});
		destroy_.connect(base->events.destroy, [this] { s_.shell->remove(this); });
		title_.connect(xdg->events.set_title, [this] { on_title(); });
		app_id_.connect(xdg->events.set_app_id, [this] { on_title(); });
		// xdg-shell requires an answer even if nothing changes.
		maximize_.connect(xdg->events.request_maximize, [this] { answer("requestMaximize"); });
		fullscreen_.connect(xdg->events.request_fullscreen, [this] { answer("requestFullscreen"); });
		minimize_.connect(xdg->events.request_minimize, [this] { request("requestMinimize"); });
	}

	~XdgToplevel() override { xdg_->base->surface->data = nullptr; }

	wlr_surface *surface() const override { return xdg_->base->surface; }
	wlr_box geometry() const override {
		wlr_box box;
		wlr_xdg_surface_get_geometry(xdg_->base, &box);
		return box;
	}
	std::string app_id() const override { return xdg_->app_id ? xdg_->app_id : ""; }
	std::string title() const override { return xdg_->title ? xdg_->title : ""; }
	int pid() const override {
		pid_t pid = 0;
		wl_client_get_credentials(wl_resource_get_client(xdg_->base->resource), &pid, nullptr, nullptr);
		return pid;
	}
	void set_size(int w, int h) override { wlr_xdg_toplevel_set_size(xdg_, w, h); }
	void set_activated(bool on) override { wlr_xdg_toplevel_set_activated(xdg_, on); }
	void set_maximized(bool on) override { wlr_xdg_toplevel_set_maximized(xdg_, on); }
	void set_fullscreen(bool on) override { wlr_xdg_toplevel_set_fullscreen(xdg_, on); }
	void close() override { wlr_xdg_toplevel_send_close(xdg_); }

private:
	void answer(const char *method) {
		if (xdg_->base->initialized) wlr_xdg_surface_schedule_configure(xdg_->base);
		request(method);
	}

	wlr_xdg_toplevel *xdg_;
	Listener map_, unmap_, commit_, destroy_, title_, app_id_, maximize_, fullscreen_, minimize_;
};

// Lives as long as the popup.
class Popup {
public:
	Popup(Server &s, wlr_xdg_popup *popup, wlr_scene_tree *parent) : s_(s), popup_(popup) {
		auto *base = popup->base;
		tree_ = wlr_scene_xdg_surface_create(parent, base);
		base->surface->data = tree_;
		commit_.connect(base->surface->events.commit, [this] {
			if (!popup_->base->initial_commit) return;
			unconstrain();
			wlr_xdg_surface_schedule_configure(popup_->base);
		});
		reposition_.connect(popup->events.reposition, [this] { unconstrain(); });
		destroy_.connect(base->events.destroy, [this] { delete this; });
	}

private:
	~Popup() { popup_->base->surface->data = nullptr; }

	// Keep the popup on screen: flip/slide it as its positioner allows.
	void unconstrain() {
		int x = 0, y = 0;
		wlr_scene_node_coords(&tree_->node.parent->node, &x, &y);
		// The box is relative to the root window: walk up parent popups.
		for (auto *p = popup_; p->parent;) {
			auto *parent = wlr_xdg_surface_try_from_wlr_surface(p->parent);
			if (!parent || parent->role != WLR_XDG_SURFACE_ROLE_POPUP || !parent->popup) break;
			p = parent->popup;
			x -= p->current.geometry.x;
			y -= p->current.geometry.y;
		}
		wlr_box box{-x, -y, s_.width, s_.height};
		wlr_xdg_popup_unconstrain_from_box(popup_, &box);
	}

	Server &s_;
	wlr_xdg_popup *popup_;
	wlr_scene_tree *tree_;
	Listener commit_, reposition_, destroy_;
};

} // namespace

void Shell::add_popup(wlr_xdg_popup *popup) {
	// Popups (client menus) live in the layer above Sora so they are never
	// covered by it. A layer-shell popup has no parent yet when it is
	// created: LayerShell calls again once it has.
	if (popup->parent && popup->parent->data)
		new Popup(s_, popup, static_cast<wlr_scene_tree *>(popup->parent->data));
}

// ── the shell ─────────────────────────────────────────────────────────────

Shell::Shell(Server &server) : window_gone(server.loop), s_(server) {
	auto *xdg = wlr_xdg_shell_create(s_.display, 3);
	new_surface_.connect<wlr_xdg_surface>(xdg->events.new_surface, [this](wlr_xdg_surface *surface) {
		if (surface->role == WLR_XDG_SURFACE_ROLE_POPUP) add_popup(surface->popup);
		else if (surface->role == WLR_XDG_SURFACE_ROLE_TOPLEVEL)
			add(std::make_unique<XdgToplevel>(s_, next_id(), surface->toplevel));
	});
	// Ask clients that support it to leave decorations to us: Sora draws the
	// title bar and traffic lights.
	auto *deco = wlr_xdg_decoration_manager_v1_create(s_.display);
	new_decoration_.connect<wlr_xdg_toplevel_decoration_v1>(deco->events.new_toplevel_decoration, [](auto *d) {
		wlr_xdg_toplevel_decoration_v1_set_mode(d, WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
	});
}

Shell::~Shell() = default;

void Shell::send(const char *method, uint32_t id) { s_.flutter->invoke(method, Json::object({{"id", id}})); }

Toplevel *Shell::by_id(uint32_t id) const {
	auto it = std::ranges::find_if(toplevels_, [&](auto &t) { return t->id == id; });
	return it == toplevels_.end() ? nullptr : it->get();
}

Toplevel *Shell::of(wlr_surface *surface) const {
	if (!surface) return nullptr;
	auto *root = wlr_surface_get_root_surface(surface);
	for (;;) {
		auto *xdg = wlr_xdg_surface_try_from_wlr_surface(root);
		if (!xdg || xdg->role != WLR_XDG_SURFACE_ROLE_POPUP || !xdg->popup || !xdg->popup->parent) break;
		root = wlr_surface_get_root_surface(xdg->popup->parent);
	}
	auto it = std::ranges::find_if(toplevels_, [&](auto &t) { return t->surface() == root; });
	return it == toplevels_.end() ? nullptr : it->get();
}

void Shell::remove(Toplevel *t) {
	t->on_unmapped();
	if (focused_id_ == t->id) focused_id_ = 0;
	std::erase_if(toplevels_, [&](auto &p) { return p.get() == t; });
}

void Shell::focus(uint32_t id) {
	auto *prev = by_id(focused_id_);
	auto *next = by_id(id);
	if (next && !next->mapped) next = nullptr;
	if (prev && prev != next) prev->set_activated(false);
	focused_id_ = next ? next->id : 0;
	if (next) next->set_activated(true);
	s_.input->update_focus();
}

void Shell::apply_layout(const Json &windows) {
	for (auto &t : toplevels_) t->placed = false;
	for (auto &w : windows.items()) {
		auto *t = by_id(static_cast<uint32_t>(w["id"].num()));
		if (!t || !t->mapped) continue;
		// Sora places the window geometry; CSD shadows lie outside it.
		auto geo = t->geometry();
		int x = w["x"].integer() - geo.x, y = w["y"].integer() - geo.y;
		// Order follows the list: later entries are higher.
		for (auto *tree : {t->tree, t->popup_tree}) {
			wlr_scene_node_set_position(&tree->node, x, y);
			wlr_scene_node_raise_to_top(&tree->node);
		}
		t->placed_at(x, y);
		t->placed = true;
	}
	for (auto &t : toplevels_)
		for (auto *tree : {t->tree, t->popup_tree}) wlr_scene_node_set_enabled(&tree->node, t->placed);
	s_.input->refresh_pointer();
}

// Asks every window to close and leaves once they have. An app that shows
// "Save changes?" keeps its window, which cancels the logout.
Task<Json> Shell::logout() {
	for (auto &t : toplevels_)
		if (t->mapped) t->close();
	auto deadline = Clock::now() + 10s;
	while (std::ranges::any_of(toplevels_, &Toplevel::mapped)) {
		auto left = std::chrono::ceil<Millis>(deadline - Clock::now());
		if (left <= 0ms || !co_await window_gone.wait_for(left)) {
			info("logout cancelled: a window stayed open");
			co_return false;
		}
	}
	s_.quit();
	co_return true;
}

Task<Json> Shell::handle_call(std::string method, Json args) {
	auto *t = by_id(static_cast<uint32_t>(args["id"].num()));
	if (method == "hello") {
		for (auto &w : toplevels_)
			if (w->mapped) w->send_map();
		s_.input->send_layouts();
		co_return Json::object({{"width", s_.width}, {"height", s_.height}, {"scale", s_.scale}});
	}
	if (method == "layout") {
		apply_layout(args["windows"]);
	} else if (method == "configure") {
		int w = args["width"].integer(), h = args["height"].integer();
		if (t && w > 0 && h > 0) t->set_size(w, h);
	} else if (method == "state") {
		if (auto *v = args["maximized"].if_bool(); t && v) t->set_maximized(*v);
		if (auto *v = args["fullscreen"].if_bool(); t && v) t->set_fullscreen(*v);
	} else if (method == "focus") {
		focus(t ? t->id : 0);
	} else if (method == "close") {
		if (t) t->close();
	} else if (method == "watch") {
		s_.capture->watch(args["ids"]);
	} else if (method == "workArea") {
		s_.layers->set_work_area({args["x"].integer(), args["y"].integer(), args["w"].integer(), args["h"].integer()},
			args["fullscreen"].boolean());
	} else if (method == "setScale") {
		s_.outputs->set_scale(args["scale"].num(1));
	} else if (method == "setKeyboard") {
		co_return s_.input->set_keymap(std::string(args["layout"].str()), std::string(args["variant"].str()),
			std::string(args["options"].str()));
	} else if (method == "setLayout") {
		s_.input->set_layout(static_cast<uint32_t>(args["index"].num()));
	} else if (method == "activationToken") {
		co_return s_.protocols->activation_token();
	} else if (method == "logout") {
		co_return co_await logout();
	} else if (method == "quit") {
		s_.quit();
	} else {
		debug("klara/shell: unhandled {}", method);
	}
	co_return Json();
}

} // namespace klara
