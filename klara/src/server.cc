#include "server.h"

#include <cstdlib>

#include "clipboard.h"
#include "content.h"
#include "flutter.h"
#include "input.h"
#include "shell.h"

namespace klara {

// The screen.
class Output {
 public:
	Output(Server &server, wlr_output *wlr) : server_(server), wlr_(wlr) {
		wlr_output_init_render(wlr, server.allocator, server.renderer);

		wlr_output_state state;
		wlr_output_state_init(&state);
		wlr_output_state_set_enabled(&state, true);
		if (wlr_output_mode *mode = wlr_output_preferred_mode(wlr)) wlr_output_state_set_mode(&state, mode);
		else wlr_output_state_set_custom_mode(&state, server.options.width, server.options.height, 0); // nested window
		wlr_output_commit_state(wlr, &state);
		wlr_output_state_finish(&state);

		frame_.connect<&Output::on_frame>(wlr->events.frame, this);
		request_state_.connect<&Output::on_request_state>(wlr->events.request_state, this);
		destroy_.connect<&Output::on_destroy>(wlr->events.destroy, this);

		scene_output_ = wlr_scene_output_create(server.scene, wlr);
		wlr_scene_output_layout_add_output(server.scene_layout, wlr_output_layout_add_auto(server.output_layout, wlr), scene_output_);
		update_size();
	}

 private:
	void update_size() {
		int w, h;
		wlr_output_effective_resolution(wlr_, &w, &h);
		if (w == server_.width && h == server_.height) return;
		server_.width = w;
		server_.height = h;
		server_.flutter->send_metrics();
	}

	void on_frame() {
		wlr_scene_output_commit(scene_output_, nullptr);
		clock_gettime(CLOCK_MONOTONIC, &now_);
		// As wlr_scene_output_send_frame_done, but not to clients that Sora is
		// just about to draw: the picture it gets should still be what is on
		// screen.
		wlr_scene_output_for_each_buffer(scene_output_, [](wlr_scene_buffer *buffer, int, int, void *data) {
			auto *self = static_cast<Output *>(data);
			if (buffer->primary_output != self->scene_output_) return;
			const wlr_scene_surface *s = wlr_scene_surface_try_from_buffer(buffer);
			const Toplevel *t = s ? self->server_.shell->of(s->surface) : nullptr;
			if (t && t->picture.held && t->placed) return;
			wlr_scene_buffer_send_frame_done(buffer, &self->now_);
		}, this);
	}

	void on_request_state(wlr_output_event_request_state *e) {
		wlr_output_commit_state(wlr_, e->state);
		update_size();
	}

	void on_destroy() { server_.output_.reset(); }

	Server &server_;
	wlr_output *const wlr_;
	wlr_scene_output *scene_output_;
	timespec now_ = {};
	Listener frame_, request_state_, destroy_;
};

Server::Server(const Options &options) : options(options), scale(options.scale > 0 ? options.scale : 1) {}

void Server::on_new_output(wlr_output *wlr) {
	// Phase 1: one screen. Further outputs are ignored.
	if (!output_) output_ = std::make_unique<Output>(*this, wlr);
}

bool Server::start() {
	display = wl_display_create();
	loop = wl_display_get_event_loop(display);
	backend = wlr_backend_autocreate(display, nullptr);
	if (!backend) return false;
	renderer = wlr_renderer_autocreate(backend);
	if (!renderer) return false;
	wlr_renderer_init_wl_display(renderer, display);
	allocator = wlr_allocator_autocreate(backend, renderer);
	if (!allocator) return false;
	wlr_compositor_create(display, 5, renderer);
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
	popups_tree = wlr_scene_tree_create(&scene->tree);

	main = std::make_unique<LoopQueue>(loop);
	flutter = std::make_unique<Flutter>(*this); // before the threads of the others
	content = std::make_unique<Content>(*this);
	shell = std::make_unique<Shell>(*this);
	input = std::make_unique<Input>(*this);
	clipboard = std::make_unique<Clipboard>(*this);
	new_output_.connect<&Server::on_new_output>(backend->events.new_output, this);

	const char *socket = wl_display_add_socket_auto(display);
	if (!socket || !wlr_backend_start(backend)) return false;
	// Children (and Sora's Process.start) connect to us.
	setenv("WAYLAND_DISPLAY", socket, true);
	setenv("KLARA_COMPOSITOR", "1", true);
	unsetenv("DISPLAY");
	if (!width) {
		width = options.width;
		height = options.height;
	}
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
	if (display) wl_display_destroy_clients(display);
	clipboard.reset();
	input.reset();
	shell.reset();
	content.reset();
	if (main) main->drain(); // what the threads above left
	flutter.reset();
	main.reset();
	new_output_.disconnect();
	output_.reset();
	if (scene) wlr_scene_node_destroy(&scene->tree.node);
	if (allocator) wlr_allocator_destroy(allocator);
	if (renderer) wlr_renderer_destroy(renderer);
	if (backend) wlr_backend_destroy(backend);
	if (display) wl_display_destroy(display);
}

} // namespace klara
