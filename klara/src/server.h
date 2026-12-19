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
//   popups      – xdg_popups (client menus) above everything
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
class Input;
class Output;
class Shell;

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

	const Options options;
	// Output geometry (logical px) and scale for Flutter.
	int width = 0, height = 0;
	const double scale;
	// Lock screen: clients are hidden and get no input until Sora unlocks.
	bool locked = false;

	wl_display *display = nullptr;
	wl_event_loop *loop = nullptr;
	wlr_backend *backend = nullptr;
	wlr_renderer *renderer = nullptr;
	wlr_allocator *allocator = nullptr;
	wlr_output_layout *output_layout = nullptr;
	wlr_scene *scene = nullptr;
	wlr_scene_output_layout *scene_layout = nullptr;
	wlr_scene_tree *clients_tree = nullptr, *popups_tree = nullptr;
	wlr_scene_buffer *flutter_node = nullptr;
	wlr_seat *seat = nullptr;

	std::unique_ptr<LoopQueue> main; // runs things on the main thread
	std::unique_ptr<Flutter> flutter;
	std::unique_ptr<Content> content;
	std::unique_ptr<Shell> shell;
	std::unique_ptr<Input> input;
	std::unique_ptr<Clipboard> clipboard;

 private:
	friend class Output;
	void on_new_output(wlr_output *wlr);

	std::unique_ptr<Output> output_;
	Listener new_output_;
};

} // namespace klara
