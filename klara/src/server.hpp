// Klara compositor: a wlroots Wayland compositor whose entire UI is the
// Flutter app Sora, embedded through the Flutter Embedder API.
//
// Scene (bottom → top):
//   background  – black
//   clients     – windows, placed where Sora says
//   flutter     – Sora's frame (premultiplied ARGB). Sora leaves fully
//                 transparent "holes" where client content must show, so
//                 Pane, Dock, menus and window chrome stay on top.
//   layer_top   – layer-shell "top" surfaces (third-party panels, OSDs)
//   popups      – xdg_popups, X11 menus, input-method popups
//   layer_over  – layer-shell "overlay" surfaces (notifications, launchers)
//   drag        – drag-and-drop icon
//   lock        – ext-session-lock surfaces; when locked nothing else shows
//
// Server owns one object per concern; each keeps a reference back to it.
#pragma once

#include <memory>
#include <string>

#include "async.hpp"
#include "json.hpp"
#include "listener.hpp"
#include "wlr.hpp"

namespace klara {

class Capture;
class FlutterHost;
class Ime;
class Input;
class LayerShell;
class Outputs;
class Protocols;
class SessionLock;
class Shell;
class XWayland;

struct Options {
	std::string assets, icu, startup;
	int width = 1440, height = 900;
	double scale = 1;
};

class Server {
public:
	explicit Server(Options options);
	~Server();
	Server(const Server &) = delete;

	bool start();
	void run() { wl_display_run(display); }
	void quit() { wl_display_terminate(display); }

	Options options;
	wl_display *display;
	EventLoop loop;
	wlr_session *session = nullptr; // null when nested
	wlr_backend *backend = nullptr;
	wlr_renderer *renderer = nullptr;
	wlr_allocator *allocator = nullptr;
	wlr_compositor *compositor = nullptr;

	wlr_scene *scene = nullptr;
	wlr_scene_tree *clients_tree = nullptr;
	wlr_scene_buffer *flutter_node = nullptr;
	wlr_scene_tree *layer_top_tree = nullptr, *popups_tree = nullptr, *layer_overlay_tree = nullptr;
	wlr_scene_tree *drag_tree = nullptr, *lock_tree = nullptr;

	// Screen in logical px, in physical px, and the scale between them.
	int width, height;
	int px_width, px_height;
	double scale;

	std::unique_ptr<Outputs> outputs;
	std::unique_ptr<FlutterHost> flutter;
	std::unique_ptr<Shell> shell;
	std::unique_ptr<Input> input;
	std::unique_ptr<Capture> capture;
	std::unique_ptr<Protocols> protocols;
	std::unique_ptr<LayerShell> layers;
	std::unique_ptr<SessionLock> lock;
	std::unique_ptr<Ime> ime;
	std::unique_ptr<XWayland> xwayland;
};

} // namespace klara
