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
// (Ctrl+arrows, F3, F4, Super+Ctrl/Shift+Q, Ctrl+Shift+T/D) always go to Sora. Modifier keys go to
// both, so neither side sees a modifier stuck down.
#define _GNU_SOURCE
#include <linux/input-event-codes.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <wlr/backend.h>
#include <wlr/interfaces/wlr_keyboard.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_data_device.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_input_device.h>
#include <wlr/types/wlr_idle_inhibit_v1.h>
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
static bool handed_over; // the press went to a client, the rest to Sora
static uint8_t key_to_flutter[KEY_MAX + 1];

// Key held down for Sora. Clients repeat keys themselves; Flutter expects the
// platform to do it.
static struct {
	struct wl_event_source *timer;
	struct klara_keyboard *keyboard;
	uint32_t key;
} held;

// ── idle ──────────────────────────────────────────────────────────────────

static int64_t now_ms(void) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static void activity(struct klara_server *s) {
	s->last_input_ms = now_ms();
	if (s->idle_sent) {
		s->idle_sent = false;
		if (s->idle_ms) wl_event_source_timer_update(s->idle_timer, (int)s->idle_ms);
	}
}

// Input only stamps the time; the timer catches up when it fires.
static int on_idle_timer(void *data) {
	struct klara_server *s = data;
	if (!s->idle_ms) return 0;
	// A client showing a video keeps the screen awake.
	if (!s->locked && !wl_list_empty(&s->idle_inhibit->inhibitors)) s->last_input_ms = now_ms();
	int64_t left = s->last_input_ms + s->idle_ms - now_ms();
	if (left > 0) {
		wl_event_source_timer_update(s->idle_timer, (int)left);
	} else {
		s->idle_sent = true;
		flutter_invoke(s, "idle", "{}");
	}
	return 0;
}

void input_set_idle_timeout(struct klara_server *s, int64_t ms) {
	s->idle_ms = ms;
	s->idle_sent = false;
	s->last_input_ms = now_ms();
	wl_event_source_timer_update(s->idle_timer, (int)ms); // 0 disarms
}

void input_release_clients(struct klara_server *s) {
	if (s->grab == GRAB_CLIENT) {
		s->grab = GRAB_NONE;
		grab_surface = NULL;
	}
	wlr_seat_pointer_clear_focus(s->seat);
	wlr_seat_keyboard_clear_focus(s->seat);
}

void input_set_cursor(struct klara_server *s, const char *name) {
	s->cursor_name = name;
	if (s->seat->pointer_state.focused_surface) return; // client owns the image
	if (!name || !*name) wlr_cursor_unset_image(s->cursor);
	else wlr_cursor_set_xcursor(s->cursor, s->cursor_mgr, name);
}

// Client surface under a layout point, honouring Sora's holes.
static struct wlr_surface *client_at(struct klara_server *s, double lx, double ly, double *sx, double *sy) {
	if (s->locked) return NULL;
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

// The client wants its window moved or resized: Sora carries on with the
// button that is held. Only for the window that was pressed.
void input_hand_over(struct klara_toplevel *t, const char *method, const char *args) {
	struct klara_server *s = t->server;
	if (s->grab != GRAB_CLIENT || !grab_surface || toplevel_of(s, grab_surface) != t) return;
	s->grab = GRAB_FLUTTER;
	grab_surface = NULL;
	handed_over = true;
	pointer_to_flutter(s, 0);
	flutter_invoke(s, method, args);
	s->flutter_buttons = kFlutterPointerButtonMousePrimary;
	flutter_send_pointer(s, kDown, s->cursor->x, s->cursor->y, s->flutter_buttons, 0, 0);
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
	activity(s);
	wlr_cursor_move(s->cursor, &ev->pointer->base, ev->delta_x, ev->delta_y);
	process_motion(s, ev->time_msec);
}

static void on_motion_absolute(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, cursor_motion_absolute);
	struct wlr_pointer_motion_absolute_event *ev = data;
	activity(s);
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
	activity(s);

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
			// A click beside a client's menu closes it.
			if (wlr_seat_pointer_has_grab(s->seat)) wlr_seat_pointer_end_grab(s->seat);
			pointer_to_flutter(s, ev->time_msec);
		}
	}
	s->buttons_down += pressed ? 1 : (s->buttons_down ? -1 : 0);

	if (s->grab == GRAB_CLIENT) {
		wlr_seat_pointer_notify_button(s->seat, ev->time_msec, ev->button, ev->state);
	} else {
		// Nobody gets this one, but the seat counts the buttons that are down.
		if (handed_over) wlr_seat_pointer_notify_button(s->seat, ev->time_msec, ev->button, ev->state);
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
		handed_over = false;
		s->grab = GRAB_NONE;
		grab_surface = NULL;
		process_motion(s, ev->time_msec); // re-evaluate what is under the pointer
	}
}

static void on_axis(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, cursor_axis);
	struct wlr_pointer_axis_event *ev = data;
	activity(s);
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
	if (key == KEY_F3 || key == KEY_F4) return true;
	if (ctrl && (key == KEY_LEFT || key == KEY_RIGHT || key == KEY_UP || key == KEY_DOWN)) return true;
	if ((mods & WLR_MODIFIER_LOGO) && (ctrl || shift) && key == KEY_Q) return true; // lock, log out
	if (ctrl && shift && (key == KEY_T || key == KEY_D)) return true;
	switch (key) { // sound and brightness belong to the desktop
	case KEY_MUTE: case KEY_VOLUMEDOWN: case KEY_VOLUMEUP: case KEY_MICMUTE:
	case KEY_BRIGHTNESSDOWN: case KEY_BRIGHTNESSUP:
		return true;
	default:
		return false;
	}
}

static int on_repeat(void *data) {
	struct klara_server *s = data;
	if (!held.keyboard || !s->kb_rate) return 0;
	flutter_send_key(s, held.keyboard->wlr, held.key, true);
	wl_event_source_timer_update(held.timer, 1000 / s->kb_rate);
	return 0;
}

static void hold_key(struct klara_keyboard *k, uint32_t key) {
	held.keyboard = k;
	held.key = key;
	wl_event_source_timer_update(held.timer, k && k->server->kb_rate ? k->server->kb_delay : 0);
}

static void on_key(struct wl_listener *l, void *data) {
	struct klara_keyboard *k = wl_container_of(l, k, key);
	struct klara_server *s = k->server;
	struct wlr_keyboard_key_event *ev = data;
	bool pressed = ev->state == WL_KEYBOARD_KEY_STATE_PRESSED;
	uint32_t key = ev->keycode;
	uint32_t mods = wlr_keyboard_get_modifiers(k->wlr);
	activity(s);

	// Emergency exit: Ctrl+Alt+Backspace. Not while locked, when somebody
	// else could end the session and lose the owner's work.
	if (!s->locked && pressed && key == KEY_BACKSPACE && (mods & WLR_MODIFIER_CTRL) && (mods & WLR_MODIFIER_ALT)) {
		wl_display_terminate(s->display);
		return;
	}

	wlr_seat_set_keyboard(s->seat, k->wlr);
	bool client = !s->locked && s->focused_id && s->seat->keyboard_state.focused_surface;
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
	if (pressed && !is_modifier(key)) hold_key(to_flutter ? k : NULL, key);
	else if (!pressed && key == held.key) hold_key(NULL, 0);
	if (to_client) wlr_seat_keyboard_notify_key(s->seat, ev->time_msec, key, ev->state);
}

// All keyboards share one layout: switching on one switches the others.
static bool syncing_groups;

static void sync_group(struct klara_server *s, struct klara_keyboard *from, uint32_t group) {
	syncing_groups = true;
	struct klara_keyboard *k;
	wl_list_for_each(k, &s->keyboards, link) {
		const struct wlr_keyboard_modifiers *m = &k->wlr->modifiers;
		if (k != from && m->group != group)
			wlr_keyboard_notify_modifiers(k->wlr, m->depressed, m->latched, m->locked, group);
	}
	syncing_groups = false;
}

static void set_group(struct klara_server *s, struct klara_keyboard *from, uint32_t group) {
	if (group == s->kb_group) return;
	s->kb_group = group;
	sync_group(s, from, group);
	char args[32];
	snprintf(args, sizeof(args), "{\"group\":%u}", group);
	flutter_invoke(s, "keyboardGroup", args);
}

static void on_modifiers(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_keyboard *k = wl_container_of(l, k, modifiers);
	if (syncing_groups) return;
	set_group(k->server, k, k->wlr->modifiers.group); // a shortcut such as Super+Space
	wlr_seat_set_keyboard(k->server->seat, k->wlr);
	wlr_seat_keyboard_notify_modifiers(k->server->seat, &k->wlr->modifiers);
}

static struct xkb_keymap *make_keymap(const char *layouts, const char *variants, const char *options) {
	struct xkb_rule_names names = {.layout = layouts, .variant = variants, .options = options};
	struct xkb_context *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	struct xkb_keymap *keymap = xkb_keymap_new_from_names(ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
	xkb_context_unref(ctx);
	return keymap;
}

static bool same(const char *a, const char *b) {
	return !strcmp(a ? a : "", b ? b : "");
}

static void tell_client_group(struct klara_server *s) {
	struct wlr_keyboard *kb = wlr_seat_get_keyboard(s->seat);
	if (kb) wlr_seat_keyboard_notify_modifiers(s->seat, &kb->modifiers);
}

void input_set_keyboard_group(struct klara_server *s, uint32_t group) {
	struct klara_keyboard *k;
	wl_list_for_each(k, &s->keyboards, link) {
		if (k->wlr->keymap && group >= xkb_keymap_num_layouts(k->wlr->keymap)) return;
	}
	s->kb_group = group;
	sync_group(s, NULL, group);
	tell_client_group(s);
}

bool input_set_keyboard(struct klara_server *s, const char *layouts, const char *variants, const char *options, int rate, int delay) {
	s->kb_rate = rate < 0 ? 0 : rate > 100 ? 100 : rate;
	s->kb_delay = delay < 100 ? 100 : delay > 5000 ? 5000 : delay;
	struct klara_keyboard *k;
	wl_list_for_each(k, &s->keyboards, link) wlr_keyboard_set_repeat_info(k->wlr, s->kb_rate, s->kb_delay);
	// A new keymap forgets Caps Lock and held keys: only when it differs.
	if (s->kb_layouts && same(layouts, s->kb_layouts) && same(variants, s->kb_variants) && same(options, s->kb_options)) return true;
	struct xkb_keymap *keymap = make_keymap(layouts, variants, options);
	if (!keymap) {
		wlr_log(WLR_ERROR, "klara: no keymap for %s (%s)", layouts, variants);
		return false;
	}
	free(s->kb_layouts);
	free(s->kb_variants);
	free(s->kb_options);
	s->kb_layouts = strdup(layouts);
	s->kb_variants = strdup(variants);
	s->kb_options = strdup(options);
	s->kb_group = 0;
	hold_key(NULL, 0);
	syncing_groups = true;
	wl_list_for_each(k, &s->keyboards, link) wlr_keyboard_set_keymap(k->wlr, keymap);
	syncing_groups = false;
	sync_group(s, NULL, 0);
	tell_client_group(s);
	xkb_keymap_unref(keymap);
	return true;
}

static void on_keyboard_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_keyboard *k = wl_container_of(l, k, destroy);
	if (held.keyboard == k) hold_key(NULL, 0);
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
	struct xkb_keymap *keymap = make_keymap(s->kb_layouts, s->kb_variants, s->kb_options);
	if (keymap) {
		wlr_keyboard_set_keymap(wlr, keymap);
		if (s->kb_group) wlr_keyboard_notify_modifiers(wlr, 0, 0, 0, s->kb_group);
		xkb_keymap_unref(keymap);
	}
	wlr_keyboard_set_repeat_info(wlr, s->kb_rate, s->kb_delay);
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
	s->kb_rate = 25;
	s->kb_delay = 500;
	held.timer = wl_event_loop_add_timer(s->loop, on_repeat, s);
	s->idle_timer = wl_event_loop_add_timer(s->loop, on_idle_timer, s);
	s->idle_inhibit = wlr_idle_inhibit_v1_create(s->display);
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
