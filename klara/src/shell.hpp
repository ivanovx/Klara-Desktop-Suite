// Windows and the "klara/shell" channel to Sora.
//
// Compositor → Sora (method calls):
//   map       {id, appId, title, width, height, pid, x11}
//   unmap     {id}
//   title     {id, title, appId}
//   geometry  {id, width, height}          client committed a new size
//   activate  {id}                         user clicked into the client
//   attention {id}                         wants focus, but without user input
//   requestMaximize / requestFullscreen / requestMinimize {id}
//   keyboard  {layouts: [{name, short}], active}
//   reserved  {left, top, right, bottom}   taken by layer-shell panels
//   locked    {locked}
//   (channel klara/frames)                 pictures of clients, see capture.hpp
// Sora → compositor:
//   hello                                  → {width, height, scale}; re-sends map
//   layout    {windows: [{id, x, y, w, h}]} visible content rects, bottom→top
//   configure {id, width, height}          ask the client for a new size
//   state     {id, maximized, fullscreen}
//   focus     {id | null}                  keyboard focus (null = Sora)
//   close     {id}
//   watch     {ids: [...]}                 clients drawn from pictures now
//   workArea  {x, y, w, h, fullscreen}     area between Pane and Dock
//   setScale  {scale}
//   setKeyboard {layout, variant, options} → bool
//   setLayout {index}
//   activationToken                        → token for a new process
//   logout                                 → false if a window stayed open
//   quit                                   stop the compositor at once
#pragma once

#include <vector>

#include "capture.hpp"
#include "server.hpp"

namespace klara {

// A window: XdgToplevel below, or an X11 one from xwayland.cpp.
class Toplevel {
public:
	Toplevel(Server &server, uint32_t id);
	virtual ~Toplevel();
	Toplevel(const Toplevel &) = delete;

	virtual wlr_surface *surface() const = 0;
	virtual wlr_box geometry() const = 0; // visible part, surface coordinates
	virtual std::string app_id() const = 0;
	virtual std::string title() const = 0;
	virtual int pid() const = 0;
	virtual bool x11() const { return false; }
	virtual void set_size(int width, int height) = 0;
	virtual void set_activated(bool on) = 0;
	virtual void set_maximized(bool on) = 0;
	virtual void set_fullscreen(bool on) = 0;
	virtual void close() = 0;
	virtual void placed_at(int, int) {}

	void on_mapped();
	void on_unmapped();
	void on_committed();
	void on_title();
	void request(const char *method); // e.g. "requestMaximize"
	void send_map();

	const uint32_t id;
	bool mapped = false;
	bool placed = false; // in Sora's last layout
	wlr_scene_tree *tree = nullptr; // in clients_tree; set and destroyed by the subclass's scene helper
	wlr_scene_tree *popup_tree;     // in popups_tree, follows `tree`
	CaptureState capture;

protected:
	Server &s_;
	int width_ = 0, height_ = 0; // last size Sora knows
};

class Shell {
public:
	explicit Shell(Server &server);
	~Shell();

	Task<Json> handle_call(std::string method, Json args);

	std::vector<std::unique_ptr<Toplevel>> &toplevels() { return toplevels_; }
	Toplevel *by_id(uint32_t id) const;
	Toplevel *of(wlr_surface *surface) const; // through subsurfaces and popups
	void focus(uint32_t id);
	Toplevel *focused() const { return by_id(focused_id_); }
	uint32_t next_id() { return ++last_id_; }
	void add(std::unique_ptr<Toplevel> t) { toplevels_.push_back(std::move(t)); }
	void remove(Toplevel *t);
	void send(const char *method, uint32_t id);

	// Popup whose parent surface keeps its popup tree in wlr_surface.data.
	void add_popup(wlr_xdg_popup *popup);

	Event window_gone;

private:
	void apply_layout(const Json &windows);
	Task<Json> logout();

	Server &s_;
	std::vector<std::unique_ptr<Toplevel>> toplevels_;
	uint32_t last_id_ = 0, focused_id_ = 0;
	Listener new_surface_, new_decoration_;
};

} // namespace klara
