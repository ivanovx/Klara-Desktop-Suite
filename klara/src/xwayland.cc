#include "xwayland.h"

#include <cstdlib>

#include "input.h"
#include "server.h"
#include "shell.h"

namespace klara {

XWayland::XWayland(Server &server) : s_(server) {}
XWayland::~XWayland() { stop(); }

#ifndef KLARA_XWAYLAND
void XWayland::start() { unsetenv("DISPLAY"); }
void XWayland::stop() {}
#else

namespace {

class X11Toplevel final : public Toplevel {
public:
	X11Toplevel(Shell &shell, uint32_t id, wlr_xwayland_surface *xw)
		: Toplevel(shell, id, xw->surface, wlr_scene_subsurface_tree_create(shell.server().clients_tree, xw->surface)), xw_(xw) {}
	~X11Toplevel() override { wlr_scene_node_destroy(&tree->node); }

	wlr_box geometry() const override {
		return {.x = 0, .y = 0, .width = surface->current.width, .height = surface->current.height};
	}
	std::string app_id() const override { return xw_->class_ ? xw_->class_ : ""; }
	std::string title() const override { return xw_->title ? xw_->title : ""; }
	int pid() const override { return xw_->pid; } // the socket belongs to Xwayland itself
	// Motif hints: programs with a title bar of their own ask for none.
	bool draws_own_title() const override { return xw_->decorations & WLR_XWAYLAND_SURFACE_DECORATIONS_NO_TITLE; }
	uint32_t parent_id() const override {
		for (const auto &t : shell.toplevels()) {
			if (xw_->parent && xw_->parent->surface && t->surface == xw_->parent->surface) return t->id;
		}
		return 0;
	}
	Limits limits() const override {
		const xcb_size_hints_t *h = xw_->size_hints;
		Limits l;
		if (h && (h->flags & XCB_ICCCM_SIZE_HINT_P_MIN_SIZE)) {
			l.min_width = std::max(h->min_width, 0);
			l.min_height = std::max(h->min_height, 0);
		}
		if (h && (h->flags & XCB_ICCCM_SIZE_HINT_P_MAX_SIZE)) {
			l.max_width = std::max(h->max_width, 0);
			l.max_height = std::max(h->max_height, 0);
		}
		return l;
	}
	void set_size(int w, int h) override {
		wlr_xwayland_surface_configure(xw_, xw_->x, xw_->y, static_cast<uint16_t>(w), static_cast<uint16_t>(h));
	}
	void set_activated(bool on) override {
		if (on) wlr_xwayland_surface_set_minimized(xw_, false);
		wlr_xwayland_surface_activate(xw_, on);
		if (on) wlr_xwayland_surface_restack(xw_, nullptr, XCB_STACK_MODE_ABOVE);
	}
	void set_maximized(bool on) override { wlr_xwayland_surface_set_maximized(xw_, on); }
	void set_fullscreen(bool on) override { wlr_xwayland_surface_set_fullscreen(xw_, on); }
	void close() override { wlr_xwayland_surface_close(xw_); }
	// X11 menus are positioned from the window's own idea of where it is.
	void moved() override {
		if (xw_->x != x || xw_->y != y)
			wlr_xwayland_surface_configure(xw_, static_cast<int16_t>(x), static_cast<int16_t>(y), xw_->width, xw_->height);
	}

private:
	wlr_xwayland_surface *xw_;
};

// Follows an X11 window from creation to destruction, mapped or not.
class X11Window {
public:
	X11Window(Server &s, wlr_xwayland_surface *xw) : s_(s), xw_(xw) {
		auto &e = xw->events;
		associate_.connect(e.associate, [this] {
			auto &surface = xw_->surface->events;
			map_.connect(surface.map, [this] { map(); });
			unmap_.connect(surface.unmap, [this] { unmap(); });
			commit_.connect(surface.commit, [this] { if (top_) top_->committed(); });
		});
		dissociate_.connect(e.dissociate, [this] {
			unmap();
			map_.disconnect();
			unmap_.disconnect();
			commit_.disconnect();
		});
		destroy_.connect(e.destroy, [this] { delete this; });
		configure_.connect<wlr_xwayland_surface_configure_event>(e.request_configure, [this](auto *ev) {
			// A managed window may choose its size, but Sora decides where it is.
			wlr_xwayland_surface_configure(xw_, top_ ? xw_->x : ev->x, top_ ? xw_->y : ev->y, ev->width, ev->height);
		});
		geometry_.connect(e.set_geometry, [this] {
			if (menu_) wlr_scene_node_set_position(&menu_->node, xw_->x, xw_->y);
		});
		title_.connect(e.set_title, [this] { if (top_) top_->title_changed(); });
		class_.connect(e.set_class, [this] { if (top_) top_->title_changed(); });
		// X11 cannot prove that the user asked for it: only draw attention.
		activate_.connect(e.request_activate, [this] {
			if (top_ && s_.shell->focused() != top_->id) top_->tell("attention");
		});
		maximize_.connect(e.request_maximize, [this] {
			if (top_) top_->ask("requestMaximize", xw_->maximized_vert && xw_->maximized_horz);
		});
		fullscreen_.connect(e.request_fullscreen, [this] { if (top_) top_->ask("requestFullscreen", xw_->fullscreen); });
		decorations_.connect(e.set_decorations, [this] { if (top_) top_->update_frame(); });
		move_.connect(e.request_move, [this] { if (top_) top_->hand_over_move(); });
		resize_.connect<wlr_xwayland_resize_event>(e.request_resize, [this](auto *ev) { if (top_) top_->hand_over_resize(ev->edges); });
		minimize_.connect<wlr_xwayland_minimize_event>(e.request_minimize, [this](auto *ev) {
			if (top_ && ev->minimize) top_->tell("requestMinimize");
		});
	}

private:
	~X11Window() { unmap(); }

	void map() {
		if (xw_->override_redirect) {
			menu_ = wlr_scene_subsurface_tree_create(s_.popups_tree, xw_->surface);
			wlr_scene_node_set_position(&menu_->node, xw_->x, xw_->y);
			s_.input->refresh_pointer();
			return;
		}
		auto t = std::make_unique<X11Toplevel>(*s_.shell, s_.shell->next_id(), xw_);
		top_ = t.get();
		s_.shell->add(std::move(t));
		top_->map();
	}

	void unmap() {
		if (menu_) wlr_scene_node_destroy(&std::exchange(menu_, nullptr)->node);
		if (top_) {
			Toplevel *gone = std::exchange(top_, nullptr);
			gone->unmap();
			s_.shell->remove(gone);
		}
		s_.input->refresh_pointer();
	}

	Server &s_;
	wlr_xwayland_surface *xw_;
	Toplevel *top_ = nullptr;        // while mapped and managed
	wlr_scene_tree *menu_ = nullptr; // while mapped and override-redirect
	Listener associate_, dissociate_, destroy_, map_, unmap_, commit_, configure_, geometry_, title_, class_, activate_,
		maximize_, fullscreen_, minimize_, decorations_, move_, resize_;
};

} // namespace

void XWayland::start() {
	unsetenv("DISPLAY"); // never the outer session's X server
	if (getenv("KLARA_NO_XWAYLAND")) return;
	// Not lazy: wlroots waits for the forked server with waitpid(), but the
	// Dart VM reaps every child of this process once Sora has started an app.
	// Starting Xwayland before Flutter avoids that race.
	wlr_ = wlr_xwayland_create(s_.display, s_.compositor, false);
	if (!wlr_) {
		wlr_log(WLR_ERROR, "klara: Xwayland is not available; X11 apps will not run");
		return;
	}
	ready_.connect(wlr_->events.ready, [this] {
		wlr_xwayland_set_seat(wlr_, s_.seat);
		if (auto *c = wlr_xcursor_manager_get_xcursor(s_.input->cursor_theme(), "default", static_cast<float>(s_.scale))) {
			auto *i = c->images[0];
			wlr_xwayland_set_cursor(wlr_, i->buffer, i->width * 4, i->width, i->height,
				static_cast<int32_t>(i->hotspot_x), static_cast<int32_t>(i->hotspot_y));
		}
		wlr_log(WLR_INFO, "klara: Xwayland ready on DISPLAY=%s", wlr_->display_name);
	});
	new_surface_.connect<wlr_xwayland_surface>(wlr_->events.new_surface, [this](auto *xw) { new X11Window(s_, xw); });
	setenv("DISPLAY", wlr_->display_name, true);
}

void XWayland::stop() {
	ready_.disconnect();
	new_surface_.disconnect();
	if (wlr_) wlr_xwayland_destroy(std::exchange(wlr_, nullptr));
}
#endif

} // namespace klara
