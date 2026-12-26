#include "shell.h"

#include <algorithm>
#include <fstream>
#include <string>

#include "flutter.h"
#include "input.h"
#include "layers.h"
#include "outputs.h"
#include "protocols.h"
#include "server.h"

namespace klara {

namespace {

// cgroup v2 path of a process, "" if unknown. Pod puts every app in a scope
// named after it, so this identifies a client better than its own app_id.
std::string cgroup_of(pid_t pid) {
	if (pid <= 0) return {};
	std::ifstream file("/proc/" + std::to_string(pid) + "/cgroup");
	for (std::string line; std::getline(file, line);) {
		if (line.starts_with("0::")) return line.substr(3);
	}
	return {};
}

bool is_above(const wlr_scene_node *node, const wlr_scene_node *other) {
	wlr_scene_node *n;
	wl_list_for_each_reverse(n, &node->parent->children, link) {
		if (n == node) return true;
		if (n == other) return false;
	}
	return false;
}

} // namespace

// ── any window ────────────────────────────────────────────────────────────

Toplevel::Toplevel(Shell &shell, uint32_t id, wlr_surface *surface, wlr_scene_tree *tree)
	: shell(shell), server(shell.server_), id(id), surface(surface), tree(tree),
	  popup_tree(wlr_scene_tree_create(server.popups_tree)),
	  picture(*server.content, *this) {
	wlr_scene_node_set_enabled(&tree->node, false); // until Sora places it
	wlr_scene_node_set_enabled(&popup_tree->node, false);
}

Toplevel::~Toplevel() {
	wlr_scene_node_destroy(&popup_tree->node);
}

void Toplevel::tell(std::string_view method) const {
	server.flutter->invoke(method, JsonObject().add("id", id).text());
}

void Toplevel::ask(std::string_view method, bool on) const {
	if (mapped) server.flutter->invoke(method, JsonObject().add("id", id).add("on", on).text());
}

void Toplevel::update_frame() {
	const bool own = draws_own_title();
	if (own == own_title_) return;
	own_title_ = own;
	if (mapped) server.flutter->invoke("frame", JsonObject().add("id", id).add("ownTitle", own).text());
}

static JsonObject &add_limits(JsonObject &o, const Toplevel::Limits &l) {
	return o.add("minWidth", l.min_width).add("minHeight", l.min_height).add("maxWidth", l.max_width).add("maxHeight", l.max_height);
}

void Toplevel::send_map() {
	const wlr_box geo = geometry();
	width_ = geo.width;
	height_ = geo.height;
	limits_ = limits();
	JsonObject o;
	o.add("id", id)
		.add("appId", app_id())
		.add("title", title())
		.add("width", geo.width)
		.add("height", geo.height)
		.add("pid", pid())
		.add("cgroup", cgroup_of(pid()))
		.add("parent", parent_id())
		.add("ownTitle", own_title_);
	server.flutter->invoke("map", add_limits(o, limits_).text());
}

void Toplevel::map() {
	width_ = 0; // forget who drew the title bar last time
	own_title_ = draws_own_title();
	mapped = true;
	hide_at_ = 0;
	// The scene shows it now; it stays hidden until Sora has a place for it.
	wlr_scene_node_set_enabled(&tree->node, false);
	send_map();
	picture.mapped();
}

void Toplevel::unmap() {
	if (wlr_buffer *last = picture.unmapped()) {
		if (placed) shell.leave_ghost(*this, last);
		wlr_buffer_drop(last);
	}
	mapped = placed = false;
	open_.clear();
	wlr_scene_node_set_enabled(&tree->node, false);
	wlr_scene_node_set_enabled(&popup_tree->node, false);
	if (shell.focused_ == id) shell.focus(0);
	tell("unmap");
}

void Toplevel::committed() {
	if (!mapped) return;
	const Limits now = limits();
	if (std::exchange(limits_, now) != now) {
		JsonObject o;
		o.add("id", id);
		server.flutter->invoke("limits", add_limits(o, limits_).text());
	}
	const wlr_box geo = geometry();
	if (geo.width == width_ && geo.height == height_) return;
	width_ = geo.width;
	height_ = geo.height;
	server.flutter->invoke("geometry", JsonObject().add("id", id).add("width", width_).add("height", height_).text());
}

void Toplevel::title_changed() {
	if (mapped) server.flutter->invoke("title", JsonObject().add("id", id).add("title", title()).add("appId", app_id()).text());
}

// Sora moves and resizes all windows, also when it is the client's own title
// bar or edge that is dragged.
void Toplevel::hand_over_move() {
	if (mapped) server.input->hand_over(*this, "requestMove", JsonObject().add("id", id).text());
}

void Toplevel::hand_over_resize(uint32_t edges) {
	const int dx = edges & WLR_EDGE_LEFT ? -1 : edges & WLR_EDGE_RIGHT ? 1 : 0;
	const int dy = edges & WLR_EDGE_TOP ? -1 : edges & WLR_EDGE_BOTTOM ? 1 : 0;
	if (mapped && (dx || dy)) server.input->hand_over(*this, "requestResize", JsonObject().add("id", id).add("x", dx).add("y", dy).text());
}

bool Toplevel::drawn_at(double px, double py) const {
	return placed && std::any_of(open_.begin(), open_.end(), [&](const wlr_box &b) { return wlr_box_contains_point(&b, px, py); });
}

// ── xdg-shell windows ─────────────────────────────────────────────────────

class Shell::XdgToplevel final : public Toplevel {
 public:
	XdgToplevel(Shell &shell, uint32_t id, wlr_xdg_toplevel *xdg)
		: Toplevel(shell, id, xdg->base->surface, wlr_scene_xdg_surface_create(shell.server_.clients_tree, xdg->base)), xdg_(xdg) {
		surface->data = this;
		xdg->base->data = popup_tree; // for popups

		map_.connect<&Toplevel::map>(surface->events.map, static_cast<Toplevel *>(this));
		unmap_.connect<&Toplevel::unmap>(surface->events.unmap, static_cast<Toplevel *>(this));
		commit_.connect<&XdgToplevel::on_commit>(surface->events.commit, this);
		destroy_.connect<&XdgToplevel::on_destroy>(xdg->base->events.destroy, this);
		request_move_.connect<&Toplevel::hand_over_move>(xdg->events.request_move, static_cast<Toplevel *>(this));
		request_resize_.connect<&XdgToplevel::on_request_resize>(xdg->events.request_resize, this);
		request_maximize_.connect<&XdgToplevel::on_request_maximize>(xdg->events.request_maximize, this);
		request_fullscreen_.connect<&XdgToplevel::on_request_fullscreen>(xdg->events.request_fullscreen, this);
		request_minimize_.connect<&XdgToplevel::on_request_minimize>(xdg->events.request_minimize, this);
		set_title_.connect<&Toplevel::title_changed>(xdg->events.set_title, static_cast<Toplevel *>(this));
		set_app_id_.connect<&Toplevel::title_changed>(xdg->events.set_app_id, static_cast<Toplevel *>(this));
	}
	~XdgToplevel() override { surface->data = nullptr; }

	wlr_box geometry() const override {
		wlr_box geo;
		wlr_xdg_surface_get_geometry(xdg_->base, &geo);
		return geo;
	}
	std::string app_id() const override { return xdg_->app_id ? xdg_->app_id : ""; }
	std::string title() const override { return xdg_->title ? xdg_->title : ""; }
	pid_t pid() const override {
		pid_t pid = 0;
		uid_t uid;
		gid_t gid;
		wl_client_get_credentials(wl_resource_get_client(xdg_->base->resource), &pid, &uid, &gid);
		return pid;
	}

	// Who draws the title bar: Sora does, unless the client says it wants to
	// (GTK header bars, browsers): two title bars on one window would be
	// wrong. There are two protocols to say so; GTK 3 and 4 speak KDE's, Qt
	// and most others the xdg one.
	bool draws_own_title() const override {
		if (decoration_) return decoration_->requested_mode == WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE;
		wlr_server_decoration *d;
		wl_list_for_each(d, &shell.kde_manager_->decorations, link) {
			if (d->surface == surface) return d->mode != WLR_SERVER_DECORATION_MANAGER_MODE_SERVER;
		}
		if (mapped && width_) return own_title_; // decided when it appeared
		// It said nothing. A shadow around the window means it drew a frame.
		const wlr_box geo = geometry();
		return geo.x > 0 && geo.y > 0;
	}

	uint32_t parent_id() const override {
		for (const auto &t : shell.toplevels_) {
			if (xdg_->parent && t->surface == xdg_->parent->base->surface) return t->id;
		}
		return 0;
	}

	Limits limits() const override {
		const wlr_xdg_toplevel_state &c = xdg_->current;
		return {c.min_width, c.min_height, c.max_width, c.max_height};
	}

	void set_size(int w, int h) override { wlr_xdg_toplevel_set_size(xdg_, w, h); }
	void set_activated(bool on) override { wlr_xdg_toplevel_set_activated(xdg_, on); }
	void set_maximized(bool on) override { wlr_xdg_toplevel_set_maximized(xdg_, on); }
	void set_fullscreen(bool on) override { wlr_xdg_toplevel_set_fullscreen(xdg_, on); }
	void close() override { wlr_xdg_toplevel_send_close(xdg_); }

	void decorated(wlr_xdg_toplevel_decoration_v1 *decoration) {
		if (decoration_) return;
		decoration_ = decoration;
		decoration_mode_.connect<&XdgToplevel::on_decoration_mode>(decoration->events.request_mode, this);
		decoration_destroy_.connect<&XdgToplevel::on_decoration_destroy>(decoration->events.destroy, this);
		on_decoration_mode();
	}

 private:
	void on_commit() {
		if (xdg_->base->initial_commit) {
			// Let the client pick its size; Sora places it.
			wlr_xdg_toplevel_set_size(xdg_, 0, 0);
			answer_decoration();
			return;
		}
		committed();
	}

	void on_destroy() {
		if (shell.focused_ == id) shell.focused_ = 0;
		tell("unmap");
		shell.remove(this);
	}

	void on_request_resize(wlr_xdg_toplevel_resize_event *e) { hand_over_resize(e->edges); }

	void on_request_maximize() {
		// xdg-shell requires an answer even if nothing changes.
		if (xdg_->base->initialized) wlr_xdg_surface_schedule_configure(xdg_->base);
		ask("requestMaximize", xdg_->requested.maximized);
	}

	void on_request_fullscreen() {
		if (xdg_->base->initialized) wlr_xdg_surface_schedule_configure(xdg_->base);
		ask("requestFullscreen", xdg_->requested.fullscreen);
	}

	void on_request_minimize() {
		if (mapped) tell("requestMinimize");
	}

	void answer_decoration() {
		if (!decoration_ || !xdg_->base->initialized) return;
		wlr_xdg_toplevel_decoration_v1_set_mode(decoration_, draws_own_title()
			? WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE : WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
	}

	void on_decoration_mode() {
		answer_decoration();
		update_frame();
	}

	void on_decoration_destroy() {
		decoration_mode_.disconnect();
		decoration_destroy_.disconnect();
		decoration_ = nullptr;
	}

	wlr_xdg_toplevel *const xdg_;
	wlr_xdg_toplevel_decoration_v1 *decoration_ = nullptr; // null if it never asked

	Listener map_, unmap_, commit_, destroy_, request_move_, request_resize_, request_maximize_,
		request_fullscreen_, request_minimize_, set_title_, set_app_id_, decoration_mode_, decoration_destroy_;
};

// ── popups ────────────────────────────────────────────────────────────────

class Shell::Popup {
 public:
	Popup(Shell &shell, wlr_xdg_popup *popup) : shell_(shell), popup_(popup) {
		reposition_.connect<&Popup::place>(popup->events.reposition, this);
		commit_.connect<&Popup::on_commit>(popup->base->surface->events.commit, this);
		destroy_.connect<&Popup::on_destroy>(popup->base->events.destroy, this);
	}

 private:
	// Menus stay on the screen: they flip or slide as the client allows.
	void place() {
		wlr_box screen = {.x = 0, .y = 0, .width = shell_.server_.width, .height = shell_.server_.height};
		int x, y;
		if (const Toplevel *t = shell_.of(popup_->parent)) {
			const wlr_box geo = t->geometry();
			screen.x = geo.x - t->x;
			screen.y = geo.y - t->y;
		} else if (shell_.server_.layers->position(root_of(popup_->parent), &x, &y)) {
			screen.x = -x;
			screen.y = -y;
		} else {
			return;
		}
		wlr_xdg_popup_unconstrain_from_box(popup_, &screen);
	}

	void on_commit() {
		if (!popup_->base->initial_commit) return;
		place();
		wlr_xdg_surface_schedule_configure(popup_->base);
	}

	void on_destroy() { erase_owned(shell_.popups_, this); }

	Shell &shell_;
	wlr_xdg_popup *const popup_;
	Listener reposition_, commit_, destroy_;
};

// ── new surfaces ──────────────────────────────────────────────────────────

void Shell::on_new_xdg_surface(wlr_xdg_surface *xdg) {
	if (xdg->role == WLR_XDG_SURFACE_ROLE_TOPLEVEL) {
		add(std::make_unique<XdgToplevel>(*this, next_id(), xdg->toplevel));
	} else if (xdg->role == WLR_XDG_SURFACE_ROLE_POPUP) {
		// That of a layer surface has none yet: LayerShell adds it.
		if (!xdg->popup->parent) return;
		const wlr_xdg_surface *parent = wlr_xdg_surface_try_from_wlr_surface(xdg->popup->parent);
		if (!parent || !parent->data) return;
		// Popups (client menus) live in the layer above Sora so they are never
		// covered by it; parent->data is the parent's tree in that layer.
		add_popup(xdg->popup, static_cast<wlr_scene_tree *>(parent->data));
	}
}

void Shell::add_popup(wlr_xdg_popup *popup, wlr_scene_tree *parent) {
	popup->base->data = wlr_scene_xdg_surface_create(parent, popup->base);
	popups_.push_back(std::make_unique<Popup>(*this, popup));
}

void Shell::remove(const Toplevel *t) {
	erase_owned(toplevels_, t);
}

void Shell::on_new_decoration(wlr_xdg_toplevel_decoration_v1 *decoration) {
	if (auto *t = static_cast<XdgToplevel *>(decoration->toplevel->base->surface->data)) t->decorated(decoration);
}

class Shell::KdeDecoration {
 public:
	KdeDecoration(Shell &shell, wlr_server_decoration *decoration) : shell_(shell), decoration_(decoration) {
		mode_.connect<&KdeDecoration::on_mode>(decoration->events.mode, this);
		destroy_.connect<&KdeDecoration::on_destroy>(decoration->events.destroy, this);
	}

 private:
	void on_mode() {
		for (const auto &t : shell_.toplevels_) {
			if (t->surface == decoration_->surface) t->update_frame();
		}
	}

	void on_destroy() { erase_owned(shell_.kde_decorations_, this); }

	Shell &shell_;
	wlr_server_decoration *const decoration_;
	Listener mode_, destroy_;
};

void Shell::on_new_kde_decoration(wlr_server_decoration *decoration) {
	kde_decorations_.push_back(std::make_unique<KdeDecoration>(*this, decoration));
}

// The last picture of a window that is gone, shown where it was until Sora
// has closed the hole.
struct Shell::Ghost {
	uint32_t id, hide_at; // 0 = still in the layout
	wlr_scene_buffer *node;

	Ghost(const Toplevel &t, wlr_buffer *picture, int width, int height)
		: id(t.id), hide_at(0), node(wlr_scene_buffer_create(t.server.clients_tree, picture)) {
		wlr_scene_buffer_set_dest_size(node, width, height);
		wlr_scene_node_set_position(&node->node, t.x, t.y);
		wlr_scene_node_place_above(&node->node, &t.tree->node);
	}
	Ghost(const Ghost &) = delete;
	Ghost &operator=(const Ghost &) = delete;
	~Ghost() { wlr_scene_node_destroy(&node->node); }
};

void Shell::leave_ghost(const Toplevel &t, wlr_buffer *picture) {
	ghosts_.push_back(std::make_unique<Ghost>(t, picture, t.width_, t.height_));
}

// Needs the Content of the server.
Shell::Shell(Server &server) : server_(server), kde_manager_(wlr_server_decoration_manager_create(server.display)) {
	new_xdg_surface_.connect<&Shell::on_new_xdg_surface>(wlr_xdg_shell_create(server.display, 3)->events.new_surface, this);
	new_decoration_.connect<&Shell::on_new_decoration>(
		wlr_xdg_decoration_manager_v1_create(server.display)->events.new_toplevel_decoration, this);
	wlr_server_decoration_manager_set_default_mode(kde_manager_, WLR_SERVER_DECORATION_MANAGER_MODE_SERVER);
	new_kde_decoration_.connect<&Shell::on_new_kde_decoration>(kde_manager_->events.new_decoration, this);
}

Shell::~Shell() = default;

// ── finding and focusing ──────────────────────────────────────────────────

Toplevel *Shell::by_id(uint32_t id) const {
	const auto it = std::find_if(toplevels_.begin(), toplevels_.end(), [&](const auto &t) { return t->id == id; });
	return it == toplevels_.end() ? nullptr : it->get();
}

Toplevel *Shell::of(wlr_surface *surface) const {
	if (!surface) return nullptr;
	const wlr_surface *root = root_of(surface);
	const auto it = std::find_if(toplevels_.begin(), toplevels_.end(), [&](const auto &t) { return t->surface == root; });
	return it == toplevels_.end() ? nullptr : it->get();
}

wlr_surface *Shell::root_of(wlr_surface *surface) {
	wlr_surface *root = wlr_surface_get_root_surface(surface);
	for (;;) {
		const wlr_xdg_surface *xdg = wlr_xdg_surface_try_from_wlr_surface(root);
		if (!xdg || xdg->role != WLR_XDG_SURFACE_ROLE_POPUP || !xdg->popup || !xdg->popup->parent) return root;
		root = wlr_surface_get_root_surface(xdg->popup->parent);
	}
}

Toplevel *Shell::drawn_at(double x, double y) const {
	const auto it = std::find_if(toplevels_.begin(), toplevels_.end(), [&](const auto &t) { return t->drawn_at(x, y); });
	return it == toplevels_.end() ? nullptr : it->get();
}

void Shell::focus(uint32_t id) {
	if (server_.locked) id = 0;
	Toplevel *before = by_id(focused_), *next = by_id(id);
	if (next && !next->mapped) next = nullptr;
	if (before && before != next) before->set_activated(false);
	focused_ = next ? next->id : 0;
	if (next) next->set_activated(true);
	server_.input->update_focus();
}

void Shell::set_locked(bool locked) {
	server_.locked = locked;
	server_.show_trees();
	if (locked) {
		focus(0);
		server_.input->release_clients();
	} else {
		server_.input->update_focus(); // a panel may hold it
		server_.content->unlocked(); // Sora sends the new focus
	}
}

// ── the layout ────────────────────────────────────────────────────────────

static std::vector<wlr_box> boxes(const Json &list) {
	const auto &v = list.items();
	std::vector<wlr_box> out;
	for (size_t i = 0; i + 4 <= v.size(); i += 4) {
		out.push_back({.x = v[i].integer(), .y = v[i + 1].integer(), .width = v[i + 2].integer(), .height = v[i + 3].integer()});
	}
	return out;
}

void Shell::apply_layout(const Json &args) {
	server_.content->layout_serial = args["serial"].id();
	for (const auto &t : toplevels_) {
		t->placed = false;
		t->open_.clear();
	}
	// Gone from the layout means gone from the frame Sora draws now. One that
	// was begun before may still come first, with the hole.
	const uint32_t hide_at = server_.flutter->frames_shown() + 2;
	for (const auto &g : ghosts_) {
		if (!g->hide_at) g->hide_at = hide_at;
	}
	Toplevel *below = nullptr;
	for (const Json &w : args["windows"].items()) {
		const uint32_t id = w["id"].id();
		for (const auto &g : ghosts_) {
			if (g->id == id) g->hide_at = 0;
		}
		Toplevel *t = by_id(id);
		if (!t || !t->mapped) continue;
		// This is the window proper: the scene itself puts a shadow the client
		// draws outside of it.
		t->x = w["x"].integer();
		t->y = w["y"].integer();
		wlr_scene_node_set_position(&t->tree->node, t->x, t->y);
		wlr_scene_node_set_position(&t->popup_tree->node, t->x, t->y);
		t->moved();
		// Order follows the list: later entries are higher. Those that are
		// right stay where they are, so that a window which is about to be
		// hidden keeps its place among them until then.
		if (below && !is_above(&t->tree->node, &below->tree->node)) {
			wlr_scene_node_place_above(&t->tree->node, &below->tree->node);
		}
		wlr_scene_node_raise_to_top(&t->popup_tree->node);
		below = t;
		t->placed = true;
		t->open_ = boxes(w["open"]);
	}
	const auto &draw = args["draw"].items();
	for (const auto &t : toplevels_) {
		if (t->placed) {
			wlr_scene_node_set_enabled(&t->tree->node, true);
			t->hide_at_ = 0;
		} else if (t->tree->node.enabled && !t->hide_at_) {
			t->hide_at_ = hide_at;
		}
		wlr_scene_node_set_enabled(&t->popup_tree->node, t->placed);
		const auto d = std::find_if(draw.begin(), draw.end(), [&](const Json &j) { return j["id"].id() == t->id; });
		bool held = false;
		if (d == draw.end()) {
			t->picture.unwant();
		} else {
			t->picture.want((*d)["slow"].boolean().value_or(false));
			held = (*d)["hold"].boolean().value_or(false);
		}
		if (std::exchange(t->picture.held, held) && !held) {
			wlr_scene_output *so; // nothing else may ask for a frame
			wl_list_for_each(so, &server_.scene->outputs, link) wlr_output_schedule_frame(so->output);
		}
	}
}

void Shell::frame_shown() {
	const uint32_t shown = server_.flutter->frames_shown();
	for (const auto &t : toplevels_) {
		if (!t->hide_at_ || int32_t(shown - t->hide_at_) < 0) continue;
		t->hide_at_ = 0;
		wlr_scene_node_set_enabled(&t->tree->node, false);
	}
	std::erase_if(ghosts_, [&](const auto &g) { return g->hide_at && int32_t(shown - g->hide_at) >= 0; });
}

// ── calls from Sora ───────────────────────────────────────────────────────

void Shell::call(std::string_view method, const Json &args, std::function<void(std::string_view)> reply) {
	const uint32_t id = args["id"].id();
	Toplevel *t = by_id(id);
	if (method == "layout") {
		apply_layout(args);
	} else if (method == "keyboard") {
		const KeyboardConfig config = {args["layouts"].text("us"), args["variants"].text(), args["options"].text()};
		server_.input->set_keyboard(config, args["rate"].integer(25), args["delay"].integer(500), [reply](bool ok, uint32_t group) {
			reply(JsonObject().add("ok", ok).add("group", group).text());
		});
		return;
	} else if (method == "hello") {
		for (const auto &w : toplevels_) {
			if (w->mapped) w->send_map();
		}
		reply(JsonObject().add("width", server_.width).add("height", server_.height).add("scale", server_.scale).text());
		return;
	} else if (method == "forget") {
		if (id && !(t && t->mapped)) server_.content->forget(id);
	} else if (method == "configure") {
		const int w = args["width"].integer(), h = args["height"].integer();
		if (t && w > 0 && h > 0) t->set_size(w, h);
	} else if (method == "state") {
		if (const auto on = args["maximized"].boolean(); t && on) t->set_maximized(*on);
		if (const auto on = args["fullscreen"].boolean(); t && on) t->set_fullscreen(*on);
	} else if (method == "focus") {
		focus(id);
	} else if (method == "close") {
		if (t) t->close();
	} else if (method == "lock") {
		// Anything but a clear "false" keeps the screen locked.
		set_locked(args["locked"].boolean().value_or(true));
	} else if (method == "idle") {
		const double seconds = args["seconds"].number();
		server_.input->set_idle_timeout(seconds > 0 && seconds < 86400 ? int64_t(seconds * 1000) : 0);
	} else if (method == "keyboardGroup") {
		server_.input->set_keyboard_group(uint32_t(std::max(args["group"].integer(), 0)));
	} else if (method == "workArea") {
		server_.layers->set_work_area({.x = args["x"].integer(), .y = args["y"].integer(), .width = args["w"].integer(), .height = args["h"].integer()},
			args["fullscreen"].boolean().value_or(false));
	} else if (method == "setScale") {
		server_.outputs->set_scale(args["scale"].number());
	} else if (method == "activationToken") {
		std::string token;
		json_quote(token, server_.protocols->activation_token());
		reply(token);
		return;
	} else if (method == "quit") {
		wl_display_terminate(server_.display);
	} else {
		wlr_log(WLR_DEBUG, "klara/shell: unhandled %.*s", int(method.size()), method.data());
	}
	reply("null");
}

} // namespace klara
