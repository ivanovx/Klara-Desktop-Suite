// Klara compositor: a wlroots Wayland compositor whose entire UI is the
// Flutter app Sora, embedded through the Flutter Embedder API.
//
// Scene (bottom → top):
//   background  – black
//   clients     – xdg_toplevel surfaces, placed where Sora says
//   flutter     – Sora's frame (premultiplied ARGB). Sora leaves fully
//                 transparent "holes" where client content must show, so
//                 Pane, Dock, menus and window chrome stay on top. What it
//                 cannot leave a hole for it draws itself (content.h).
//   layer_top   – layer-shell "top" surfaces (panels of other programs)
//   popups      – xdg_popups (client menus), X11 menus, input method popups
//   layer_over  – layer-shell "overlay" surfaces (notifications, launchers)
//   drag        – icon of a drag-and-drop
//   lock        – ext-session-lock surfaces; then nothing else is shown
//
// Threads: wlroots, Wayland and the calls into the engine belong to the main
// thread. What can be done without them is done elsewhere, and its result
// comes back through `main`:
//   bridge/          frames and textures (bridge.h has the list)
//   klara-clipboard  pipes of the clipboard, and its text as JSON
//   klara-keymaps    compiles keyboard layouts
//   klara-pictures   copies client pictures for Sora where there is no GPU
#pragma once

#include <cstdint>
#include <memory>
#include <string>

#include "threads.h"
#include "wayland.h"

namespace klara {

class Clipboard;
class Content;
class Flutter;
class Ime;
class Input;
class LayerShell;
class Outputs;
class Protocols;
class SessionLock;
class Shell;
class XWayland;

struct Options {
	std::string assets, icu; // paths
	std::string startup;     // shell command
	int width = 1440, height = 900;
	double scale = 1;
	bool no_vm_service = false;
};

// What the parts share. They are created in the order below.
struct Server {
	explicit Server(const Options &options);
	~Server();
	Server(const Server &) = delete;
	Server &operator=(const Server &) = delete;

	bool start(); // false: the log says why
	void run();   // until somebody ends the display
	// Locked by Sora or by another program: clients are neither seen nor told
	// of input.
	bool covered() const;
	void show_trees(); // those of the scene that may be seen now

	const Options options;
	// The primary screen in logical and in physical px, and the scale between.
	int width = 0, height = 0;
	int px_width = 0, px_height = 0;
	double scale;
	// Lock screen: clients are hidden and get no input until Sora unlocks.
	bool locked = false;

	wl_display *display = nullptr;
	wl_event_loop *loop = nullptr;
	wlr_session *session = nullptr; // null when nested
	wlr_backend *backend = nullptr;
	wlr_renderer *renderer = nullptr;
	wlr_allocator *allocator = nullptr;
	wlr_compositor *compositor = nullptr;
	wlr_output_layout *output_layout = nullptr;
	wlr_scene *scene = nullptr;
	wlr_scene_output_layout *scene_layout = nullptr;
	wlr_scene_tree *clients_tree = nullptr, *popups_tree = nullptr;
	wlr_scene_tree *layer_top_tree = nullptr, *layer_overlay_tree = nullptr, *drag_tree = nullptr, *lock_tree = nullptr;
	wlr_scene_buffer *flutter_node = nullptr;
	wlr_seat *seat = nullptr;

	std::unique_ptr<LoopQueue> main; // runs things on the main thread
	std::unique_ptr<Flutter> flutter;
	std::unique_ptr<Content> content;
	std::unique_ptr<Shell> shell;
	std::unique_ptr<Input> input;
	std::unique_ptr<Clipboard> clipboard;
	std::unique_ptr<Outputs> outputs;
	std::unique_ptr<Protocols> protocols;
	std::unique_ptr<LayerShell> layers;
	std::unique_ptr<SessionLock> lock;
	std::unique_ptr<Ime> ime;
	std::unique_ptr<XWayland> xwayland;
};

} // namespace klara
