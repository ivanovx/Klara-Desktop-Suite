// xdg-shell windows and the "klara/shell" channel to Sora.
//
// Compositor → Sora (method calls):
//   map       {id, appId, title, width, height, pid, cgroup, parent, ownTitle,
//              minWidth, minHeight, maxWidth, maxHeight}   0 = none
//   frame     {id, ownTitle}               who draws the title bar changed
//   limits    {id, minWidth, minHeight, maxWidth, maxHeight}
//   unmap     {id}
//   title     {id, title, appId}
//   geometry  {id, width, height}          client committed a new size
//   activate  {id}                         user clicked into the client
//   requestMaximize / requestFullscreen {id, on}
//   requestMinimize {id}
//   requestMove {id} / requestResize {id, x, y}   the client's own title bar or
//              edge was dragged; x, y are -1, 0 or 1. From here on the pointer
//              is Sora's, button held, until it is released.
//   idle      {}                           no input for the time Sora asked for
//   keyboardGroup {group}                  a key switched to another layout
// Sora → compositor:
//   hello                                  → {width, height, scale}; re-sends map
//   layout    {serial, windows: [{id, x, y, w, h, open: [x, y, w, h, …]}],
//              draw: [{id, slow, hold}]}
//              windows: content rects of the clients on screen, bottom→top.
//              Sora leaves a hole there or, if `open` is given, draws the
//              client itself; `open` are the boxes where it lies uncovered and
//              gets the pointer. draw: clients whose picture Sora needs, now
//              and on each change (see content.h). hold: Sora is about to take
//              over from the hole, the client should not draw on meanwhile
//   forget    {id}                         the last picture is not painted any more
//   configure {id, width, height}          ask the client for a new size
//   state     {id, maximized, fullscreen}
//   focus     {id | null}                  keyboard focus (null = Sora)
//   close     {id}
//   lock      {locked}                     hide clients, all input to Sora
//   idle      {seconds}                    when to send idle (0 = never)
//   keyboard  {layouts, variants, options, rate, delay} → {ok, group}
//   keyboardGroup {group}                  which of the layouts
//   quit                                   stop the compositor
#pragma once

#include <cstdint>
#include <functional>
#include <memory>
#include <string_view>
#include <vector>

#include "content.h"
#include "json.h"
#include "wayland.h"

namespace klara {

struct Server;
class Shell;

// A window of a client.
class Toplevel {
 public:
	Toplevel(Shell &shell, uint32_t id, wlr_xdg_toplevel *xdg);
	~Toplevel();

	bool draws_own_title() const;
	void update_frame(); // who draws the title bar may have changed
	void send_map();
	bool drawn_at(double x, double y) const;

	Shell &shell;
	Server &server;
	const uint32_t id;
	wlr_xdg_toplevel *const xdg;
	wlr_surface *const surface;
	wlr_scene_tree *const tree;       // in clients_tree
	wlr_scene_tree *const popup_tree; // in popups_tree, follows tree
	bool mapped = false;
	bool placed = false;  // Sora reported a rect for it in the last layout
	int x = 0, y = 0;     // where Sora put it
	Picture picture;

 private:
	friend class Shell;
	struct Limits { // 0 = none
		int min_width = 0, min_height = 0, max_width = 0, max_height = 0;
		bool operator==(const Limits &) const = default;
	};

	void on_map();
	void on_unmap();
	void on_commit();
	void on_destroy();
	void on_title();
	void on_request_move();
	void on_request_resize(wlr_xdg_toplevel_resize_event *event);
	void on_request_maximize();
	void on_request_fullscreen();
	void on_request_minimize();
	void on_decoration_mode();
	void on_decoration_destroy();

	void decorated(wlr_xdg_toplevel_decoration_v1 *decoration);
	void answer_decoration();
	bool read_limits(); // whether they changed
	uint32_t parent_id() const;
	void tell(std::string_view method) const;

	int width_ = 0, height_ = 0; // last committed size
	bool own_title_ = false;     // the client draws its title bar itself
	Limits limits_;
	uint32_t hide_at_ = 0; // no longer placed: hidden when this frame is shown
	// Sora draws the window itself, over ours. Pointer input in these boxes
	// (screen coordinates) is still the client's.
	std::vector<wlr_box> open_;
	wlr_xdg_toplevel_decoration_v1 *decoration_ = nullptr; // null if it never asked

	Listener map_, unmap_, commit_, destroy_, request_move_, request_resize_, request_maximize_,
		request_fullscreen_, request_minimize_, set_title_, set_app_id_, decoration_mode_, decoration_destroy_;
};

class Shell {
 public:
	explicit Shell(Server &server);
	~Shell();

	// A call from Sora. `reply` gets the result as JSON, sometimes later.
	void call(std::string_view method, const Json &args, std::function<void(std::string_view)> reply);

	Toplevel *by_id(uint32_t id) const;
	// The window a surface is part of, or null.
	Toplevel *of(wlr_surface *surface) const;
	// The client whose content Sora draws at this point, or null.
	Toplevel *drawn_at(double x, double y) const;
	const std::vector<std::unique_ptr<Toplevel>> &toplevels() const { return toplevels_; }

	void focus(uint32_t id);
	uint32_t focused() const { return focused_; } // 0 = Sora itself
	void set_locked(bool locked);
	void frame_shown(); // a new frame of Sora is on screen

 private:
	friend class Toplevel;
	class Popup;
	class KdeDecoration;
	struct Ghost;

	void apply_layout(const Json &args);
	void leave_ghost(const Toplevel &t, wlr_buffer *picture);
	void on_new_xdg_surface(wlr_xdg_surface *xdg);
	void on_new_decoration(wlr_xdg_toplevel_decoration_v1 *decoration);
	void on_new_kde_decoration(wlr_server_decoration *decoration);

	Server &server_;
	std::vector<std::unique_ptr<Toplevel>> toplevels_; // oldest first
	std::vector<std::unique_ptr<Popup>> popups_;
	std::vector<std::unique_ptr<KdeDecoration>> kde_decorations_;
	std::vector<std::unique_ptr<Ghost>> ghosts_; // last picture of closed windows
	uint32_t next_id_ = 0, focused_ = 0;
	wlr_server_decoration_manager *kde_manager_;
	Listener new_xdg_surface_, new_decoration_, new_kde_decoration_;
};

} // namespace klara
