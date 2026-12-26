#include "server.h"

#include <cstdlib>

#include "clipboard.h"
#include "content.h"
#include "flutter.h"
#include "ime.h"
#include "input.h"
#include "layers.h"
#include "lock.h"
#include "outputs.h"
#include "protocols.h"
#include "shell.h"
#include "xwayland.h"

namespace klara {

Server::Server(const Options &options) : options(options), scale(options.scale >= 0.5 && options.scale <= 4 ? options.scale : 1) {}

bool Server::covered() const {
	return locked || (lock && lock->locked());
}

void Server::show_trees() {
	const bool other = lock && lock->locked(), clients = !covered();
	for (wlr_scene_tree *t : {clients_tree, popups_tree, layer_overlay_tree, drag_tree}) wlr_scene_node_set_enabled(&t->node, clients);
	wlr_scene_node_set_enabled(&layer_top_tree->node, clients && !(layers && layers->fullscreen()));
	wlr_scene_node_set_enabled(&flutter_node->node, !other);
	wlr_scene_node_set_enabled(&lock_tree->node, other);
}

bool Server::start() {
	display = wl_display_create();
	loop = wl_display_get_event_loop(display);
	backend = wlr_backend_autocreate(display, &session);
	if (!backend) return false;
	renderer = wlr_renderer_autocreate(backend);
	if (!renderer) return false;
	wlr_renderer_init_wl_display(renderer, display);
	allocator = wlr_allocator_autocreate(backend, renderer);
	if (!allocator) return false;
	compositor = wlr_compositor_create(display, 5, renderer);
	wlr_subcompositor_create(display);
	wlr_data_device_manager_create(display);
	seat = wlr_seat_create(display, "seat0");
	output_layout = wlr_output_layout_create();

	scene = wlr_scene_create();
	scene_layout = wlr_scene_attach_output_layout(scene, output_layout);
	const float black[4] = {0, 0, 0, 1};
	wlr_scene_rect_create(&scene->tree, 16384, 16384, black);
	clients_tree = wlr_scene_tree_create(&scene->tree);
	flutter_node = wlr_scene_buffer_create(&scene->tree, nullptr);
	for (wlr_scene_tree **t : {&layer_top_tree, &popups_tree, &layer_overlay_tree, &drag_tree, &lock_tree}) *t = wlr_scene_tree_create(&scene->tree);

	main = std::make_unique<LoopQueue>(loop);
	flutter = std::make_unique<Flutter>(*this); // before the threads of the others
	content = std::make_unique<Content>(*this);
	shell = std::make_unique<Shell>(*this);
	input = std::make_unique<Input>(*this);
	clipboard = std::make_unique<Clipboard>(*this);
	outputs = std::make_unique<Outputs>(*this);
	protocols = std::make_unique<Protocols>(*this);
	layers = std::make_unique<LayerShell>(*this);
	lock = std::make_unique<SessionLock>(*this);
	ime = std::make_unique<Ime>(*this);
	xwayland = std::make_unique<XWayland>(*this);
	show_trees();

	const char *socket = wl_display_add_socket_auto(display);
	if (!socket || !wlr_backend_start(backend)) return false;
	// Children (and Sora's Process.start) connect to us.
	setenv("WAYLAND_DISPLAY", socket, true);
	setenv("KLARA_COMPOSITOR", "1", true);
	if (!width) { // no screen yet
		px_width = options.width;
		px_height = options.height;
		width = int(px_width / scale);
		height = int(px_height / scale);
	}
	xwayland->start(); // sets DISPLAY
	if (!flutter->start()) return false;
	wlr_log(WLR_INFO, "Klara running on WAYLAND_DISPLAY=%s (%dx%d)", socket, width, height);

	if (!options.startup.empty() && fork() == 0) {
		execl("/bin/sh", "/bin/sh", "-c", options.startup.c_str(), static_cast<char *>(nullptr));
		_exit(127);
	}
	return true;
}

void Server::run() {
	wl_display_run(display);
}

Server::~Server() {
	if (flutter) flutter->stop();
	if (xwayland) xwayland->stop();
	if (display) wl_display_destroy_clients(display);
	xwayland.reset();
	ime.reset();
	lock.reset();
	layers.reset();
	protocols.reset();
	clipboard.reset();
	input.reset();
	shell.reset();
	content.reset();
	if (main) main->drain(); // what the threads above left
	flutter.reset();
	main.reset();
	outputs.reset();
	if (scene) wlr_scene_node_destroy(&scene->tree.node);
	if (allocator) wlr_allocator_destroy(allocator);
	if (renderer) wlr_renderer_destroy(renderer);
	if (backend) wlr_backend_destroy(backend);
	if (display) wl_display_destroy(display);
}

} // namespace klara
