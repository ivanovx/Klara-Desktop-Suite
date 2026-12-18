// Pointer and keyboard routing between Sora and Wayland clients.
//
// Pointer: a client gets the pointer only where Sora's frame is fully
// transparent (a "hole" Sora left for the client's content) or over a client
// popup. Everything else — Pane, Dock, menus, window chrome — goes to
// Flutter. A button press grabs the pointer for whoever got it until all
// buttons are released. Flutter always receives hover/motion so its hover
// state follows the pointer.
//
// Keyboard: Sora decides the focus ("focus" call). Shell shortcuts
// (Ctrl+arrows, F3, Ctrl+Shift+T/D) always go to Sora. Modifier keys go to
// both, so neither side sees a modifier stuck down.
#define _GNU_SOURCE
#include <linux/input-event-codes.h>
#include <stdlib.h>
#include <string.h>
#include <wlr/backend.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_data_device.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_input_device.h>
#include <wlr/types/wlr_keyboard.h>
#include <wlr/types/wlr_pointer.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/types/wlr_seat.h>
#include <wlr/types/wlr_xcursor_manager.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/util/log.h>

#include "server.h"

// Grab state that does not need to live in the header.
static struct wlr_surface *grab_surface;
static double grab_origin_x, grab_origin_y;
static uint8_t key_to_flutter[KEY_MAX + 1];

void input_set_cursor(struct klara_server *s, const char *name) {
	s->cursor_name = name;
	if (s->seat->pointer_state.focused_surface) return; // client owns the image
	if (!name || !*name) wlr_cursor_unset_image(s->cursor);
	else wlr_cursor_set_xcursor(s->cursor, s->cursor_mgr, name);
}

// Client surface under a layout point, honouring Sora's holes.
static struct wlr_surface *client_at(struct klara_server *s, double lx, double ly, double *sx, double *sy) {
	struct wlr_scene_node *node = wlr_scene_node_at(&s->popups_tree->node, lx, ly, sx, sy);
	if (!node && flutter_alpha_at(s, lx, ly) == 0)
		node = wlr_scene_node_at(&s->clients_tree->node, lx, ly, sx, sy);
	if (!node || node->type != WLR_SCENE_NODE_BUFFER) return NULL;
	struct wlr_scene_surface *ss = wlr_scene_surface_try_from_buffer(wlr_scene_buffer_from_node(node));
	return ss ? ss->surface : NULL;
}

static struct klara_toplevel *toplevel_of(struct klara_server *s, struct wlr_surface *surface) {
	struct wlr_surface *root = wlr_surface_get_root_surface(surface);
	struct wlr_xdg_surface *xdg = wlr_xdg_surface_try_from_wlr_surface(root);
	while (xdg && xdg->role == WLR_XDG_SURFACE_ROLE_POPUP && xdg->popup->parent) {
		xdg = wlr_xdg_surface_try_from_wlr_surface(wlr_surface_get_root_surface(xdg->popup->parent));
	}
	if (!xdg) return NULL;
	struct klara_toplevel *t;
	wl_list_for_each(t, &s->toplevels, link) {
		if (t->xdg->base == xdg) return t;
	}
	return NULL;
}

static void pointer_to_flutter(struct klara_server *s, uint32_t time) {
	(void)time;
	if (s->seat->pointer_state.focused_surface) {
		wlr_seat_pointer_clear_focus(s->seat);
		input_set_cursor(s, s->cursor_name ? s->cursor_name : "default");
	}
}

static void process_motion(struct klara_server *s, uint32_t time) {
	double x = s->cursor->x, y = s->cursor->y;
	if (s->grab == GRAB_CLIENT && grab_surface) {
		wlr_seat_pointer_notify_motion(s->seat, time, x - grab_origin_x, y - grab_origin_y);
	} else if (s->grab == GRAB_NONE) {
		double sx, sy;
		struct wlr_surface *surface = client_at(s, x, y, &sx, &sy);
		if (surface) {
			wlr_seat_pointer_notify_enter(s->seat, surface, sx, sy);
			wlr_seat_pointer_notify_motion(s->seat, time, sx, sy);
		} else {
			pointer_to_flutter(s, time);
		}
	}
	flutter_send_pointer(s, s->flutter_buttons ? kMove : kHover, x, y, s->flutter_buttons, 0, 0);
}

static void on_motion(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, cursor_motion);
	struct wlr_pointer_motion_event *ev = data;
	wlr_cursor_move(s->cursor, &ev->pointer->base, ev->delta_x, ev->delta_y);
	process_motion(s, ev->time_msec);
}

static void on_motion_absolute(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, cursor_motion_absolute);
	struct wlr_pointer_motion_absolute_event *ev = data;
	wlr_cursor_warp_absolute(s->cursor, &ev->pointer->base, ev->x, ev->y);
	process_motion(s, ev->time_msec);
}

static int64_t flutter_button(uint32_t button) {
	switch (button) {
	case BTN_LEFT: return kFlutterPointerButtonMousePrimary;
	case BTN_RIGHT: return kFlutterPointerButtonMouseSecondary;
	case BTN_MIDDLE: return kFlutterPointerButtonMouseMiddle;
	case BTN_SIDE: return kFlutterPointerButtonMouseBack;
	case BTN_EXTRA: return kFlutterPointerButtonMouseForward;
	default: return 0;
	}
}

static void on_button(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, cursor_button);
	struct wlr_pointer_button_event *ev = data;
	double x = s->cursor->x, y = s->cursor->y;
	bool pressed = ev->state == WLR_BUTTON_PRESSED;

	wlr_log(WLR_DEBUG, "klara: button %u %s at %.0f,%.0f (down %d, grab %d, alpha %d)", ev->button,
		pressed ? "press" : "release", x, y, s->buttons_down, s->grab, flutter_alpha_at(s, x, y));
	if (pressed && s->buttons_down == 0) {
		double sx, sy;
		struct wlr_surface *surface = client_at(s, x, y, &sx, &sy);
		if (surface) {
			s->grab = GRAB_CLIENT;
			grab_surface = surface;
			grab_origin_x = x - sx;
			grab_origin_y = y - sy;
			wlr_seat_pointer_notify_enter(s->seat, surface, sx, sy);
			struct klara_toplevel *t = toplevel_of(s, surface);
			if (t) {
				char args[32];
				snprintf(args, sizeof(args), "{\"id\":%u}", t->id);
				flutter_invoke(s, "activate", args);
				shell_focus(s, t->id); // Sora confirms with "focus"
			}
		} else {
			s->grab = GRAB_FLUTTER;
			pointer_to_flutter(s, ev->time_msec);
		}
	}
	s->buttons_down += pressed ? 1 : (s->buttons_down ? -1 : 0);

	if (s->grab == GRAB_CLIENT) {
		wlr_seat_pointer_notify_button(s->seat, ev->time_msec, ev->button, ev->state);
	} else {
		int64_t before = s->flutter_buttons;
		int64_t bit = flutter_button(ev->button);
		s->flutter_buttons = pressed ? (before | bit) : (before & ~bit);
		FlutterPointerPhase phase;
		if (!before && s->flutter_buttons) phase = kDown;
		else if (before && !s->flutter_buttons) phase = kUp;
		else phase = kMove;
		flutter_send_pointer(s, phase, x, y, s->flutter_buttons, 0, 0);
	}
	if (s->buttons_down == 0) {
		s->grab = GRAB_NONE;
		grab_surface = NULL;
		process_motion(s, ev->time_msec); // re-evaluate what is under the pointer
	}
}

static void on_axis(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, cursor_axis);
	struct wlr_pointer_axis_event *ev = data;
	double sx, sy;
	struct wlr_surface *surface = s->grab == GRAB_CLIENT ? grab_surface
		: s->grab == GRAB_FLUTTER ? NULL : client_at(s, s->cursor->x, s->cursor->y, &sx, &sy);
	if (surface) {
		wlr_seat_pointer_notify_axis(s->seat, ev->time_msec, ev->orientation, ev->delta,
			ev->delta_discrete, ev->source);
		return;
	}
	bool vertical = ev->orientation == WLR_AXIS_ORIENTATION_VERTICAL;
	// wlroots reports ~15 per wheel notch; Flutter wants pixels.
	double d = ev->delta * 3.0;
	flutter_send_pointer(s, s->flutter_buttons ? kMove : kHover, s->cursor->x, s->cursor->y,
		s->flutter_buttons, vertical ? 0 : d, vertical ? d : 0);
}

static void on_frame(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_server *s = wl_container_of(l, s, cursor_frame);
	wlr_seat_pointer_notify_frame(s->seat);
}

static void on_request_cursor(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, request_cursor);
	struct wlr_seat_pointer_request_set_cursor_event *ev = data;
	if (s->seat->pointer_state.focused_client == ev->seat_client)
		wlr_cursor_set_surface(s->cursor, ev->surface, ev->hotspot_x, ev->hotspot_y);
}

static void on_request_set_selection(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, request_set_selection);
	struct wlr_seat_request_set_selection_event *ev = data;
	wlr_seat_set_selection(s->seat, ev->source, ev->serial);
}

// ── keyboard ──────────────────────────────────────────────────────────────

static bool is_modifier(uint32_t key) {
	switch (key) {
	case KEY_LEFTSHIFT: case KEY_RIGHTSHIFT: case KEY_LEFTCTRL: case KEY_RIGHTCTRL:
	case KEY_LEFTALT: case KEY_RIGHTALT: case KEY_LEFTMETA: case KEY_RIGHTMETA:
	case KEY_CAPSLOCK:
		return true;
	default:
		return false;
	}
}

static bool is_shell_shortcut(struct wlr_keyboard *kb, uint32_t key) {
	uint32_t mods = wlr_keyboard_get_modifiers(kb);
	bool ctrl = mods & WLR_MODIFIER_CTRL, shift = mods & WLR_MODIFIER_SHIFT;
	if (key == KEY_F3) return true;
	if (ctrl && (key == KEY_LEFT || key == KEY_RIGHT || key == KEY_UP || key == KEY_DOWN)) return true;
	if (ctrl && shift && (key == KEY_T || key == KEY_D)) return true;
	return false;
}

static void on_key(struct wl_listener *l, void *data) {
	struct klara_keyboard *k = wl_container_of(l, k, key);
	struct klara_server *s = k->server;
	struct wlr_keyboard_key_event *ev = data;
	bool pressed = ev->state == WL_KEYBOARD_KEY_STATE_PRESSED;
	uint32_t key = ev->keycode;
	uint32_t mods = wlr_keyboard_get_modifiers(k->wlr);

	// Emergency exit: Ctrl+Alt+Backspace.
	if (pressed && key == KEY_BACKSPACE && (mods & WLR_MODIFIER_CTRL) && (mods & WLR_MODIFIER_ALT)) {
		wl_display_terminate(s->display);
		return;
	}

	wlr_seat_set_keyboard(s->seat, k->wlr);
	bool client = s->focused_id && s->seat->keyboard_state.focused_surface;
	bool to_flutter, to_client;
	if (is_modifier(key)) {
		to_flutter = true;
		to_client = client;
	} else if (pressed) {
		to_flutter = !client || is_shell_shortcut(k->wlr, key);
		to_client = !to_flutter;
		if (key <= KEY_MAX) key_to_flutter[key] = to_flutter;
	} else {
		// A release goes where its press went.
		to_flutter = key <= KEY_MAX ? key_to_flutter[key] : !client;
		to_client = !to_flutter && client;
	}
	if (to_flutter) flutter_send_key(s, k->wlr, key, pressed);
	if (to_client) wlr_seat_keyboard_notify_key(s->seat, ev->time_msec, key, ev->state);
}

static void on_modifiers(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_keyboard *k = wl_container_of(l, k, modifiers);
	wlr_seat_set_keyboard(k->server->seat, k->wlr);
	wlr_seat_keyboard_notify_modifiers(k->server->seat, &k->wlr->modifiers);
}

static void on_keyboard_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_keyboard *k = wl_container_of(l, k, destroy);
	wl_list_remove(&k->modifiers.link);
	wl_list_remove(&k->key.link);
	wl_list_remove(&k->destroy.link);
	wl_list_remove(&k->link);
	free(k);
}

static void new_keyboard(struct klara_server *s, struct wlr_input_device *device) {
	struct wlr_keyboard *wlr = wlr_keyboard_from_input_device(device);
	struct klara_keyboard *k = calloc(1, sizeof(*k));
	k->server = s;
	k->wlr = wlr;
	struct xkb_context *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	struct xkb_keymap *keymap = xkb_keymap_new_from_names(ctx, NULL, XKB_KEYMAP_COMPILE_NO_FLAGS);
	wlr_keyboard_set_keymap(wlr, keymap);
	xkb_keymap_unref(keymap);
	xkb_context_unref(ctx);
	wlr_keyboard_set_repeat_info(wlr, 25, 600);
	k->modifiers.notify = on_modifiers;
	wl_signal_add(&wlr->events.modifiers, &k->modifiers);
	k->key.notify = on_key;
	wl_signal_add(&wlr->events.key, &k->key);
	k->destroy.notify = on_keyboard_destroy;
	wl_signal_add(&device->events.destroy, &k->destroy);
	wlr_seat_set_keyboard(s->seat, wlr);
	wl_list_insert(&s->keyboards, &k->link);
}

static void on_new_input(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, new_input);
	struct wlr_input_device *device = data;
	switch (device->type) {
	case WLR_INPUT_DEVICE_KEYBOARD:
		new_keyboard(s, device);
		break;
	case WLR_INPUT_DEVICE_POINTER:
		wlr_cursor_attach_input_device(s->cursor, device);
		break;
	default:
		break;
	}
	uint32_t caps = WL_SEAT_CAPABILITY_POINTER;
	if (!wl_list_empty(&s->keyboards)) caps |= WL_SEAT_CAPABILITY_KEYBOARD;
	wlr_seat_set_capabilities(s->seat, caps);
}

void input_init(struct klara_server *s) {
	wl_list_init(&s->keyboards);
	s->cursor = wlr_cursor_create();
	wlr_cursor_attach_output_layout(s->cursor, s->output_layout);
	s->cursor_mgr = wlr_xcursor_manager_create(NULL, 24);
	s->cursor_name = "default";

	s->cursor_motion.notify = on_motion;
	wl_signal_add(&s->cursor->events.motion, &s->cursor_motion);
	s->cursor_motion_absolute.notify = on_motion_absolute;
	wl_signal_add(&s->cursor->events.motion_absolute, &s->cursor_motion_absolute);
	s->cursor_button.notify = on_button;
	wl_signal_add(&s->cursor->events.button, &s->cursor_button);
	s->cursor_axis.notify = on_axis;
	wl_signal_add(&s->cursor->events.axis, &s->cursor_axis);
	s->cursor_frame.notify = on_frame;
	wl_signal_add(&s->cursor->events.frame, &s->cursor_frame);

	s->new_input.notify = on_new_input;
	wl_signal_add(&s->backend->events.new_input, &s->new_input);
	s->seat = wlr_seat_create(s->display, "seat0");
	s->request_cursor.notify = on_request_cursor;
	wl_signal_add(&s->seat->events.request_set_cursor, &s->request_cursor);
	s->request_set_selection.notify = on_request_set_selection;
	wl_signal_add(&s->seat->events.request_set_selection, &s->request_set_selection);
}
