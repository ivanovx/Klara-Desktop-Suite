// klara — Wayland compositor whose whole UI is the Flutter app Sora.
//
//   klara --assets <sora/build/flutter_assets> --icu <icudtl.dat>
//         [--size 1440x900] [--scale 1] [-s "startup command"]
//
// Nested inside another Wayland session (e.g. WSLg) it opens a window;
// started from a TTY it takes over the display through DRM/KMS.
#define _GNU_SOURCE
#include <getopt.h>
#include <stdio.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <wlr/backend.h>
#include <wlr/render/allocator.h>
#include <wlr/render/wlr_renderer.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_data_device.h>
#include <wlr/types/wlr_output.h>
#include <wlr/types/wlr_output_layout.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/types/wlr_subcompositor.h>
#include <wlr/types/wlr_xcursor_manager.h>
#include <wlr/util/log.h>

#include "server.h"

struct klara_output {
	struct wl_list link;
	struct klara_server *server;
	struct wlr_output *wlr;
	struct wl_listener frame, request_state, destroy;
};

static int want_w = 1440, want_h = 900;

static void update_size(struct klara_server *s, struct wlr_output *o) {
	int w, h;
	wlr_output_effective_resolution(o, &w, &h);
	if (w == s->width && h == s->height) return;
	s->width = w;
	s->height = h;
	flutter_send_metrics(s);
}

struct frame_done {
	struct klara_server *server;
	struct wlr_scene_output *output;
	struct timespec now;
};

// As wlr_scene_output_send_frame_done, but not to clients that Sora is just
// about to draw: the picture it gets should still be what is on screen.
static void send_frame_done(struct wlr_scene_buffer *buffer, int sx, int sy, void *data) {
	(void)sx; (void)sy;
	struct frame_done *d = data;
	if (buffer->primary_output != d->output) return;
	struct wlr_scene_surface *ss = wlr_scene_surface_try_from_buffer(buffer);
	struct klara_toplevel *t = ss ? shell_toplevel_of(d->server, ss->surface) : NULL;
	if (t && t->content.held && t->placed) return;
	wlr_scene_buffer_send_frame_done(buffer, &d->now);
}

static void output_frame(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_output *o = wl_container_of(l, o, frame);
	struct wlr_scene_output *so = wlr_scene_get_scene_output(o->server->scene, o->wlr);
	wlr_scene_output_commit(so, NULL);
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	struct frame_done d = {o->server, so, now};
	wlr_scene_output_for_each_buffer(so, send_frame_done, &d);
}

static void output_request_state(struct wl_listener *l, void *data) {
	struct klara_output *o = wl_container_of(l, o, request_state);
	const struct wlr_output_event_request_state *ev = data;
	wlr_output_commit_state(o->wlr, ev->state);
	update_size(o->server, o->wlr);
}

static void output_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_output *o = wl_container_of(l, o, destroy);
	wl_list_remove(&o->frame.link);
	wl_list_remove(&o->request_state.link);
	wl_list_remove(&o->destroy.link);
	wl_list_remove(&o->link);
	free(o);
}

static void new_output(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, new_output);
	struct wlr_output *wlr = data;
	// Phase 1: one screen. Further outputs are ignored.
	if (!wl_list_empty(&s->outputs)) return;
	wlr_output_init_render(wlr, s->allocator, s->renderer);

	struct wlr_output_state state;
	wlr_output_state_init(&state);
	wlr_output_state_set_enabled(&state, true);
	struct wlr_output_mode *mode = wlr_output_preferred_mode(wlr);
	if (mode) wlr_output_state_set_mode(&state, mode);
	else wlr_output_state_set_custom_mode(&state, want_w, want_h, 0); // nested window
	wlr_output_commit_state(wlr, &state);
	wlr_output_state_finish(&state);

	struct klara_output *o = calloc(1, sizeof(*o));
	o->server = s;
	o->wlr = wlr;
	o->frame.notify = output_frame;
	wl_signal_add(&wlr->events.frame, &o->frame);
	o->request_state.notify = output_request_state;
	wl_signal_add(&wlr->events.request_state, &o->request_state);
	o->destroy.notify = output_destroy;
	wl_signal_add(&wlr->events.destroy, &o->destroy);
	wl_list_insert(&s->outputs, &o->link);

	struct wlr_output_layout_output *lo = wlr_output_layout_add_auto(s->output_layout, wlr);
	struct wlr_scene_output *so = wlr_scene_output_create(s->scene, wlr);
	wlr_scene_output_layout_add_output(s->scene_layout, lo, so);
	update_size(s, wlr);
}

static void on_sigpipe(int sig) { (void)sig; }

int main(int argc, char *argv[]) {
	wlr_log_init(getenv("KLARA_DEBUG") ? WLR_DEBUG : WLR_INFO, NULL);
	struct klara_server s = {0};
	s.scale = 1.0;
	const char *startup = NULL;

	static const struct option opts[] = {
		{"assets", required_argument, 0, 'a'},
		{"icu", required_argument, 0, 'i'},
		{"size", required_argument, 0, 'z'},
		{"scale", required_argument, 0, 'c'},
		{"startup", required_argument, 0, 's'},
		{"no-vm-service", no_argument, 0, 'n'},
		{0, 0, 0, 0},
	};
	int c;
	while ((c = getopt_long(argc, argv, "s:", opts, NULL)) != -1) {
		switch (c) {
		case 'a': s.assets_path = optarg; break;
		case 'i': s.icu_path = optarg; break;
		case 'z': sscanf(optarg, "%dx%d", &want_w, &want_h); break;
		case 'c': s.scale = atof(optarg); break;
		case 's': startup = optarg; break;
		case 'n': s.no_vm_service = true; break;
		default:
			fprintf(stderr, "usage: %s --assets DIR --icu FILE [--size WxH] [--scale S] [--no-vm-service] [-s CMD]\n", argv[0]);
			return 1;
		}
	}
	if (!s.assets_path || !s.icu_path) {
		fprintf(stderr, "klara: --assets and --icu are required\n");
		return 1;
	}
	if (s.scale <= 0) s.scale = 1.0;

	s.display = wl_display_create();
	s.loop = wl_display_get_event_loop(s.display);
	s.backend = wlr_backend_autocreate(s.display, NULL);
	if (!s.backend) return 1;
	s.renderer = wlr_renderer_autocreate(s.backend);
	if (!s.renderer) return 1;
	wlr_renderer_init_wl_display(s.renderer, s.display);
	s.allocator = wlr_allocator_autocreate(s.backend, s.renderer);
	wlr_compositor_create(s.display, 5, s.renderer);
	wlr_subcompositor_create(s.display);
	wlr_data_device_manager_create(s.display);

	s.output_layout = wlr_output_layout_create();
	wl_list_init(&s.outputs);
	s.new_output.notify = new_output;
	wl_signal_add(&s.backend->events.new_output, &s.new_output);

	s.scene = wlr_scene_create();
	s.scene_layout = wlr_scene_attach_output_layout(s.scene, s.output_layout);
	const float black[4] = {0, 0, 0, 1};
	wlr_scene_rect_create(&s.scene->tree, 16384, 16384, black);
	s.clients_tree = wlr_scene_tree_create(&s.scene->tree);
	s.flutter_node = wlr_scene_buffer_create(&s.scene->tree, NULL);
	s.popups_tree = wlr_scene_tree_create(&s.scene->tree);

	shell_init(&s);
	input_init(&s);

	const char *socket = wl_display_add_socket_auto(s.display);
	if (!socket) return 1;
	if (!wlr_backend_start(s.backend)) return 1;
	// Children (and Sora's Process.start) connect to us.
	// A program may close the pipe it pastes from. Caught, not ignored: what
	// the shell starts gets the default back.
	signal(SIGPIPE, on_sigpipe);
	setenv("WAYLAND_DISPLAY", socket, true);
	setenv("KLARA_COMPOSITOR", "1", true);
	unsetenv("DISPLAY");
	if (!s.width) { s.width = want_w; s.height = want_h; }

	if (!flutter_start(&s)) return 1;
	wlr_log(WLR_INFO, "Klara running on WAYLAND_DISPLAY=%s (%dx%d)", socket, s.width, s.height);

	if (startup && fork() == 0) {
		execl("/bin/sh", "/bin/sh", "-c", startup, (char *)NULL);
		_exit(127);
	}
	wl_display_run(s.display);

	flutter_stop(&s);
	wl_display_destroy_clients(s.display);
	wlr_scene_node_destroy(&s.scene->tree.node);
	wlr_xcursor_manager_destroy(s.cursor_mgr);
	wlr_cursor_destroy(s.cursor);
	wlr_allocator_destroy(s.allocator);
	wlr_renderer_destroy(s.renderer);
	wlr_backend_destroy(s.backend);
	wl_display_destroy(s.display);
	return 0;
}
