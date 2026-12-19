// Klara compositor: a wlroots Wayland compositor whose entire UI is the
// Flutter app Sora, embedded through the Flutter Embedder API.
//
// Scene (bottom → top):
//   background  – black
//   clients     – xdg_toplevel surfaces, placed where Sora says
//   flutter     – Sora's frame (premultiplied ARGB). Sora leaves fully
//                 transparent "holes" where client content must show, so
//                 Pane, Dock, menus and window chrome stay on top.
//   popups      – xdg_popups (client menus) above everything
#pragma once

#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <wayland-server-core.h>
#include <wlr/types/wlr_buffer.h>
#include <xkbcommon/xkbcommon.h>

#include "flutter_embedder.h"
#include "json.h"

struct wlr_scene_tree;
struct wlr_scene_buffer;

struct klara_frame {
	struct wlr_buffer base;
	void *data;
	int width, height;
	size_t stride;
};

struct klara_server {
	struct wl_display *display;
	struct wl_event_loop *loop;
	struct wlr_backend *backend;
	struct wlr_renderer *renderer;
	struct wlr_allocator *allocator;
	struct wlr_scene *scene;
	struct wlr_scene_output_layout *scene_layout;
	struct wlr_output_layout *output_layout;
	struct wl_list outputs;
	struct wl_listener new_output;

	struct wlr_scene_tree *clients_tree;
	struct wlr_scene_tree *popups_tree;
	struct wlr_scene_buffer *flutter_node;

	struct wlr_xdg_shell *xdg_shell;
	struct wl_listener new_xdg_surface;
	struct wl_list toplevels; // klara_toplevel.link
	uint32_t next_toplevel_id;

	struct wlr_cursor *cursor;
	struct wlr_xcursor_manager *cursor_mgr;
	struct wl_listener cursor_motion, cursor_motion_absolute, cursor_button,
		cursor_axis, cursor_frame;
	struct wlr_seat *seat;
	struct wl_listener new_input, request_cursor, request_set_selection;
	struct wl_list keyboards;

	// Pointer routing: who owns the pointer while a button is held.
	enum { GRAB_NONE, GRAB_FLUTTER, GRAB_CLIENT } grab;
	uint32_t buttons_down;
	int64_t flutter_buttons;
	bool flutter_pointer_added;
	const char *cursor_name; // cursor Sora asked for

	// Layouts for every keyboard, as RMLVO names (NULL = environment or us).
	char *kb_layouts, *kb_variants, *kb_options;
	int kb_rate, kb_delay; // repeats per second, ms before the first
	uint32_t kb_group;     // which of the layouts is in use

	// Keyboard target chosen by Sora (0 = Sora itself).
	uint32_t focused_id;

	// Lock screen: clients are hidden and get no input until Sora unlocks.
	bool locked;

	// Sora is told once nobody touched anything for idle_ms (0 = never).
	int64_t idle_ms, last_input_ms;
	bool idle_sent;
	struct wl_event_source *idle_timer;
	struct wlr_idle_inhibit_manager_v1 *idle_inhibit;

	// Output geometry (logical px) and scale for Flutter.
	int width, height;
	double scale;

	// ── Flutter ──────────────────────────────────────────────────────────
	FlutterEngine engine;
	pthread_t main_thread;
	int wake_fd; // eventfd: raster thread / task posts → main loop
	struct wl_event_source *wake_source;
	struct wl_event_source *task_timer;
	pthread_mutex_t lock;
	// pending tasks (protected by lock)
	struct klara_task *tasks;
	size_t task_count, task_cap;
	// latest frame from the raster thread (protected by lock)
	void *pending_pixels;
	int pending_w, pending_h;
	// frame on screen (main thread only), used for hit testing
	struct klara_frame *current_frame;

	const char *assets_path, *icu_path;
	bool no_vm_service;
};

struct klara_task {
	FlutterTask task;
	uint64_t target_nanos;
};

struct klara_toplevel {
	struct wl_list link;
	struct klara_server *server;
	uint32_t id;
	struct wlr_xdg_toplevel *xdg;
	struct wlr_scene_tree *tree;       // in clients_tree
	struct wlr_scene_tree *popup_tree; // in popups_tree, follows tree
	bool mapped;
	bool placed;     // Sora reported a rect for it in the last layout
	int width, height; // last committed size
	int x, y;          // where Sora put it
	bool own_title;    // the client draws its title bar itself
	struct { int min_w, min_h, max_w, max_h; } limits; // 0 = none
	struct wlr_xdg_toplevel_decoration_v1 *deco; // NULL if it never asked
	struct wl_listener map, unmap, destroy, commit, new_popup,
		request_move, request_resize, request_maximize, request_fullscreen,
		request_minimize, set_title, set_app_id, deco_mode, deco_destroy;
};

struct klara_popup {
	struct klara_server *server;
	struct wlr_xdg_popup *xdg;
	struct wl_listener commit, reposition, destroy;
};

struct klara_keyboard {
	struct wl_list link;
	struct klara_server *server;
	struct wlr_keyboard *wlr;
	struct wl_listener modifiers, key, destroy;
};

// flutter.c
bool flutter_start(struct klara_server *server);
void flutter_stop(struct klara_server *server);
void flutter_send_metrics(struct klara_server *server);
void flutter_send_pointer(struct klara_server *server, FlutterPointerPhase phase,
	double x, double y, int64_t buttons, double scroll_x, double scroll_y);
void flutter_send_key(struct klara_server *server, struct wlr_keyboard *kb,
	uint32_t keycode, bool pressed);
// Sends a method call on the "klara/shell" channel (JSONMethodCodec).
void flutter_invoke(struct klara_server *server, const char *method, const char *args_json);
// Alpha (0–255) of Sora's last frame at a logical point.
int flutter_alpha_at(struct klara_server *server, double x, double y);

// shell.c
void shell_init(struct klara_server *server);
void shell_handle_call(struct klara_server *server, const char *method,
	const struct json *args, char **result_json);
struct klara_toplevel *shell_toplevel_by_id(struct klara_server *server, uint32_t id);
void shell_focus(struct klara_server *server, uint32_t id);
void shell_set_locked(struct klara_server *server, bool locked);

// clipboard.c: calls on "flutter/platform"; false = not a clipboard call.
bool clipboard_handle_call(struct klara_server *server, const char *method,
	const struct json *args, const FlutterPlatformMessageResponseHandle *reply);

// input.c
void input_init(struct klara_server *server);
void input_set_idle_timeout(struct klara_server *server, int64_t ms);
// Takes pointer and keyboard away from clients.
void input_release_clients(struct klara_server *server);
// Gives a drag that began on a client to Sora, after telling it why.
void input_hand_over(struct klara_toplevel *t, const char *method, const char *args);
void input_set_cursor(struct klara_server *server, const char *name);
// Layouts, options and repeat for all keyboards, now and later. False and no
// change when xkb does not know such a layout.
bool input_set_keyboard(struct klara_server *server, const char *layouts,
	const char *variants, const char *options, int rate, int delay);
void input_set_keyboard_group(struct klara_server *server, uint32_t group);
