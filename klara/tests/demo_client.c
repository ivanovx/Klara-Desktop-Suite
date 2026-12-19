// klara-demo-client: minimal xdg-shell client for testing Klara without a
// toolkit. Draws a gradient (hue changes per click), a crosshair at the
// pointer, and puts typed text into its title. Resizes on configure.
// Prints text copied elsewhere; with --copy TEXT it copies TEXT when focused.
#define _GNU_SOURCE
#include <errno.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "xdg-shell-client-protocol.h"

static struct wl_compositor *compositor;
static struct wl_shm *shm;
static struct xdg_wm_base *wm_base;
static struct wl_seat *seat;
static struct wl_surface *surface;
static struct xdg_toplevel *toplevel;
static struct xkb_context *xkb_ctx;
static struct xkb_state *xkb_state;
static int width = 640, height = 400, pending_w, pending_h;
static double px = -1, py = -1;
static int clicks;
static bool running = true, configured;
static char typed[64];

static void buffer_release(void *data, struct wl_buffer *b) {
	(void)data;
	wl_buffer_destroy(b);
}
static const struct wl_buffer_listener buffer_listener = {.release = buffer_release};

static void hue_rgb(double h, double *r, double *g, double *b) {
	h = fmod(h, 1.0) * 6;
	double x = 1 - fabs(fmod(h, 2) - 1);
	double rr = 0, gg = 0, bb = 0;
	if (h < 1) { rr = 1; gg = x; } else if (h < 2) { rr = x; gg = 1; } else if (h < 3) { gg = 1; bb = x; }
	else if (h < 4) { gg = x; bb = 1; } else if (h < 5) { rr = x; bb = 1; } else { rr = 1; bb = x; }
	*r = rr; *g = gg; *b = bb;
}

static void draw(void) {
	int stride = width * 4, size = stride * height;
	int fd = memfd_create("klara-demo", MFD_CLOEXEC);
	if (fd < 0 || ftruncate(fd, size) < 0) return;
	uint32_t *px32 = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (px32 == MAP_FAILED) { close(fd); return; }
	double r1, g1, b1, r2, g2, b2;
	hue_rgb(clicks * 0.13, &r1, &g1, &b1);
	hue_rgb(clicks * 0.13 + 0.25, &r2, &g2, &b2);
	for (int y = 0; y < height; y++) {
		for (int x = 0; x < width; x++) {
			double t = (double)(x + y) / (width + height);
			uint32_t r = (uint32_t)(255 * (r1 + (r2 - r1) * t)), g = (uint32_t)(255 * (g1 + (g2 - g1) * t)),
				 b = (uint32_t)(255 * (b1 + (b2 - b1) * t));
			bool cross = (px >= 0 && (abs(x - (int)px) < 2 || abs(y - (int)py) < 2));
			bool bar = y > height - 24 && x < (int)strlen(typed) * 12 && (x % 12) < 9;
			px32[y * width + x] = (cross || bar) ? 0xFFFFFFFF : (0xFF000000 | r << 16 | g << 8 | b);
		}
	}
	munmap(px32, size);
	struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, size);
	struct wl_buffer *buf = wl_shm_pool_create_buffer(pool, 0, width, height, stride, WL_SHM_FORMAT_ARGB8888);
	wl_shm_pool_destroy(pool);
	close(fd);
	wl_buffer_add_listener(buf, &buffer_listener, NULL);
	wl_surface_attach(surface, buf, 0, 0);
	wl_surface_damage_buffer(surface, 0, 0, width, height);
	wl_surface_commit(surface);
}

static void update_title(void) {
	char title[128];
	snprintf(title, sizeof(title), "Klara Demo%s%s", typed[0] ? " — " : "", typed);
	xdg_toplevel_set_title(toplevel, title);
}

// xdg
static void wm_ping(void *d, struct xdg_wm_base *b, uint32_t serial) { (void)d; xdg_wm_base_pong(b, serial); }
static const struct xdg_wm_base_listener wm_listener = {.ping = wm_ping};

static void surface_configure(void *d, struct xdg_surface *xs, uint32_t serial) {
	(void)d;
	xdg_surface_ack_configure(xs, serial);
	if (pending_w > 0 && pending_h > 0) { width = pending_w; height = pending_h; }
	configured = true;
	draw();
}
static const struct xdg_surface_listener surface_listener = {.configure = surface_configure};

static void top_configure(void *d, struct xdg_toplevel *t, int32_t w, int32_t h, struct wl_array *states) {
	(void)d; (void)t; (void)states;
	pending_w = w;
	pending_h = h;
}
static void top_close(void *d, struct xdg_toplevel *t) { (void)d; (void)t; running = false; }
static void top_bounds(void *d, struct xdg_toplevel *t, int32_t w, int32_t h) { (void)d; (void)t; (void)w; (void)h; }
static void top_caps(void *d, struct xdg_toplevel *t, struct wl_array *c) { (void)d; (void)t; (void)c; }
static const struct xdg_toplevel_listener top_listener = {
	.configure = top_configure, .close = top_close, .configure_bounds = top_bounds, .wm_capabilities = top_caps,
};

// pointer
static void p_enter(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf, wl_fixed_t x, wl_fixed_t y) {
	(void)d; (void)p; (void)s; (void)sf;
	px = wl_fixed_to_double(x); py = wl_fixed_to_double(y); draw();
}
static void p_leave(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf) {
	(void)d; (void)p; (void)s; (void)sf; px = py = -1; draw();
}
static void p_motion(void *d, struct wl_pointer *p, uint32_t t, wl_fixed_t x, wl_fixed_t y) {
	(void)d; (void)p; (void)t;
	px = wl_fixed_to_double(x); py = wl_fixed_to_double(y); draw();
}
static void p_button(void *d, struct wl_pointer *p, uint32_t s, uint32_t t, uint32_t b, uint32_t st) {
	(void)d; (void)p; (void)s; (void)t; (void)b;
	if (st == WL_POINTER_BUTTON_STATE_PRESSED) { clicks++; draw(); printf("click %d\n", clicks); fflush(stdout); }
}
static void p_axis(void *d, struct wl_pointer *p, uint32_t t, uint32_t a, wl_fixed_t v) { (void)d; (void)p; (void)t; (void)a; (void)v; }
static void p_frame(void *d, struct wl_pointer *p) { (void)d; (void)p; }
static void p_src(void *d, struct wl_pointer *p, uint32_t s) { (void)d; (void)p; (void)s; }
static void p_stop(void *d, struct wl_pointer *p, uint32_t t, uint32_t a) { (void)d; (void)p; (void)t; (void)a; }
static void p_disc(void *d, struct wl_pointer *p, uint32_t a, int32_t v) { (void)d; (void)p; (void)a; (void)v; }
static const struct wl_pointer_listener pointer_listener = {
	.enter = p_enter, .leave = p_leave, .motion = p_motion, .button = p_button, .axis = p_axis,
	.frame = p_frame, .axis_source = p_src, .axis_stop = p_stop, .axis_discrete = p_disc,
};

// clipboard
static struct wl_display *dpy;
static struct wl_data_device_manager *data_manager;
static struct wl_data_device *data_device;
static const char *copy_text;
static bool own_selection;

static void offer_mime(void *d, struct wl_data_offer *o, const char *m) { (void)d; (void)o; (void)m; }
static const struct wl_data_offer_listener offer_listener = {.offer = offer_mime};
static void dd_offer(void *d, struct wl_data_device *dd, struct wl_data_offer *o) {
	(void)d; (void)dd; wl_data_offer_add_listener(o, &offer_listener, NULL);
}
static void dd_enter(void *d, struct wl_data_device *dd, uint32_t s, struct wl_surface *sf, wl_fixed_t x, wl_fixed_t y, struct wl_data_offer *o) {
	(void)d; (void)dd; (void)s; (void)sf; (void)x; (void)y; (void)o;
}
static void dd_leave(void *d, struct wl_data_device *dd) { (void)d; (void)dd; }
static void dd_motion(void *d, struct wl_data_device *dd, uint32_t t, wl_fixed_t x, wl_fixed_t y) { (void)d; (void)dd; (void)t; (void)x; (void)y; }
static void dd_selection(void *d, struct wl_data_device *dd, struct wl_data_offer *o) {
	(void)d; (void)dd;
	int fds[2];
	if (!o || own_selection || pipe(fds) < 0) return;
	wl_data_offer_receive(o, "text/plain;charset=utf-8", fds[1]);
	close(fds[1]);
	wl_display_flush(dpy);
	size_t total = 0;
	char buf[4096], head[200] = {0};
	for (ssize_t n; (n = read(fds[0], buf, sizeof(buf))) > 0; total += (size_t)n)
		if (!total) memcpy(head, buf, (size_t)n < sizeof(head) - 1 ? (size_t)n : sizeof(head) - 1);
	close(fds[0]);
	printf("selection %zu bytes: %s\n", total, head); fflush(stdout);
	wl_data_offer_destroy(o);
}
static const struct wl_data_device_listener device_listener = {
	.data_offer = dd_offer, .enter = dd_enter, .leave = dd_leave, .motion = dd_motion, .drop = dd_leave, .selection = dd_selection,
};
static void ds_target(void *d, struct wl_data_source *s, const char *m) { (void)d; (void)s; (void)m; }
static void ds_send(void *d, struct wl_data_source *s, const char *m, int32_t fd) {
	(void)d; (void)s; (void)m;
	if (write(fd, copy_text, strlen(copy_text)) < 0) perror("write");
	close(fd);
}
static void ds_cancelled(void *d, struct wl_data_source *s) { (void)d; wl_data_source_destroy(s); own_selection = false; }
static const struct wl_data_source_listener source_listener = {.target = ds_target, .send = ds_send, .cancelled = ds_cancelled};

static void copy(uint32_t serial) {
	if (!copy_text || own_selection || !data_device) return;
	struct wl_data_source *src = wl_data_device_manager_create_data_source(data_manager);
	wl_data_source_add_listener(src, &source_listener, NULL);
	wl_data_source_offer(src, "text/plain;charset=utf-8");
	own_selection = true;
	wl_data_device_set_selection(data_device, src, serial);
}

// keyboard
static void k_keymap(void *d, struct wl_keyboard *k, uint32_t fmt, int32_t fd, uint32_t size) {
	(void)d; (void)k;
	if (fmt != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) { close(fd); return; }
	char *map = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
	close(fd);
	if (map == MAP_FAILED) return;
	struct xkb_keymap *km = xkb_keymap_new_from_string(xkb_ctx, map, XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
	munmap(map, size);
	if (xkb_state) xkb_state_unref(xkb_state);
	xkb_state = xkb_state_new(km);
	xkb_keymap_unref(km);
}
static void k_enter(void *d, struct wl_keyboard *k, uint32_t s, struct wl_surface *sf, struct wl_array *keys) {
	(void)d; (void)k; (void)sf; (void)keys; printf("keyboard focus in\n"); fflush(stdout);
	copy(s);
}
static void k_leave(void *d, struct wl_keyboard *k, uint32_t s, struct wl_surface *sf) {
	(void)d; (void)k; (void)s; (void)sf; printf("keyboard focus out\n"); fflush(stdout);
}
static void k_key(void *d, struct wl_keyboard *k, uint32_t s, uint32_t t, uint32_t key, uint32_t st) {
	(void)d; (void)k; (void)s; (void)t;
	if (st != WL_KEYBOARD_KEY_STATE_PRESSED || !xkb_state) return;
	char buf[8] = {0};
	xkb_state_key_get_utf8(xkb_state, key + 8, buf, sizeof(buf));
	if (buf[0] >= 0x20 && strlen(typed) + strlen(buf) < sizeof(typed) - 1) strcat(typed, buf);
	else if (xkb_state_key_get_one_sym(xkb_state, key + 8) == XKB_KEY_BackSpace && typed[0]) typed[strlen(typed) - 1] = 0;
	printf("key %s\n", buf); fflush(stdout);
	update_title();
	draw();
}
static void k_mods(void *d, struct wl_keyboard *k, uint32_t s, uint32_t dep, uint32_t lat, uint32_t lock, uint32_t g) {
	(void)d; (void)k; (void)s;
	if (xkb_state) xkb_state_update_mask(xkb_state, dep, lat, lock, 0, 0, g);
}
static void k_repeat(void *d, struct wl_keyboard *k, int32_t r, int32_t dl) { (void)d; (void)k; (void)r; (void)dl; }
static const struct wl_keyboard_listener keyboard_listener = {
	.keymap = k_keymap, .enter = k_enter, .leave = k_leave, .key = k_key, .modifiers = k_mods, .repeat_info = k_repeat,
};

static void seat_caps(void *d, struct wl_seat *s, uint32_t caps) {
	(void)d;
	static bool have_p, have_k;
	if ((caps & WL_SEAT_CAPABILITY_POINTER) && !have_p) { wl_pointer_add_listener(wl_seat_get_pointer(s), &pointer_listener, NULL); have_p = true; }
	if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !have_k) { wl_keyboard_add_listener(wl_seat_get_keyboard(s), &keyboard_listener, NULL); have_k = true; }
}
static void seat_name(void *d, struct wl_seat *s, const char *n) { (void)d; (void)s; (void)n; }
static const struct wl_seat_listener seat_listener = {.capabilities = seat_caps, .name = seat_name};

static void reg_global(void *d, struct wl_registry *r, uint32_t name, const char *iface, uint32_t v) {
	(void)d;
	if (!strcmp(iface, wl_compositor_interface.name)) compositor = wl_registry_bind(r, name, &wl_compositor_interface, 4);
	else if (!strcmp(iface, wl_shm_interface.name)) shm = wl_registry_bind(r, name, &wl_shm_interface, 1);
	else if (!strcmp(iface, wl_data_device_manager_interface.name)) data_manager = wl_registry_bind(r, name, &wl_data_device_manager_interface, 1);
	else if (!strcmp(iface, xdg_wm_base_interface.name)) {
		wm_base = wl_registry_bind(r, name, &xdg_wm_base_interface, v < 3 ? v : 3);
		xdg_wm_base_add_listener(wm_base, &wm_listener, NULL);
	} else if (!strcmp(iface, wl_seat_interface.name)) {
		seat = wl_registry_bind(r, name, &wl_seat_interface, v < 5 ? v : 5);
		wl_seat_add_listener(seat, &seat_listener, NULL);
	}
}
static void reg_remove(void *d, struct wl_registry *r, uint32_t n) { (void)d; (void)r; (void)n; }
static const struct wl_registry_listener reg_listener = {.global = reg_global, .global_remove = reg_remove};

int main(int argc, char **argv) {
	if (argc > 2 && !strcmp(argv[1], "--copy")) {
		copy_text = argv[2];
		argc -= 2;
		argv += 2;
	}
	dpy = wl_display_connect(NULL);
	if (!dpy) { fprintf(stderr, "cannot connect: %s\n", strerror(errno)); return 1; }
	xkb_ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	struct wl_registry *reg = wl_display_get_registry(dpy);
	wl_registry_add_listener(reg, &reg_listener, NULL);
	wl_display_roundtrip(dpy);
	if (!compositor || !shm || !wm_base) { fprintf(stderr, "missing globals\n"); return 1; }
	if (data_manager && seat) {
		data_device = wl_data_device_manager_get_data_device(data_manager, seat);
		wl_data_device_add_listener(data_device, &device_listener, NULL);
	}
	surface = wl_compositor_create_surface(compositor);
	struct xdg_surface *xs = xdg_wm_base_get_xdg_surface(wm_base, surface);
	xdg_surface_add_listener(xs, &surface_listener, NULL);
	toplevel = xdg_surface_get_toplevel(xs);
	xdg_toplevel_add_listener(toplevel, &top_listener, NULL);
	xdg_toplevel_set_app_id(toplevel, argc > 1 ? argv[1] : "klara.demo");
	update_title();
	wl_surface_commit(surface);
	while (running && wl_display_dispatch(dpy) != -1) {}
	return 0;
}
