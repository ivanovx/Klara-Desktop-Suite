// klara-demo-client: minimal xdg-shell client for testing Klara without a
// toolkit. Draws a gradient (hue changes per click), a crosshair at the
// pointer, and puts typed text into its title. Resizes on configure.
// Prints text copied elsewhere; with --copy TEXT it copies TEXT when focused.
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

#include "xdg-shell-client-protocol.h"

static wl_compositor *compositor;
static wl_shm *shm;
static xdg_wm_base *wm_base;
static wl_seat *seat;
static wl_surface *surface;
static xdg_toplevel *toplevel;
static xkb_context *xkb_ctx;
static xkb_state *key_state;
static int width = 640, height = 400, pending_w, pending_h;
static double px = -1, py = -1;
static int clicks;
static bool running = true, configured;
static std::string typed;

static void buffer_release(void *, wl_buffer *b) {
	wl_buffer_destroy(b);
}
static const wl_buffer_listener buffer_listener = {.release = buffer_release};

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
	auto *px32 = static_cast<uint32_t *>(mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0));
	if (px32 == MAP_FAILED) { close(fd); return; }
	double r1, g1, b1, r2, g2, b2;
	hue_rgb(clicks * 0.13, &r1, &g1, &b1);
	hue_rgb(clicks * 0.13 + 0.25, &r2, &g2, &b2);
	const auto rows = [&](int from, int to) {
		for (int y = from; y < to; y++) {
			for (int x = 0; x < width; x++) {
				double t = (double)(x + y) / (width + height);
				uint32_t r = (uint32_t)(255 * (r1 + (r2 - r1) * t)), g = (uint32_t)(255 * (g1 + (g2 - g1) * t)),
					 b = (uint32_t)(255 * (b1 + (b2 - b1) * t));
				bool cross = (px >= 0 && (abs(x - (int)px) < 2 || abs(y - (int)py) < 2));
				bool bar = y > height - 24 && x < int(typed.size()) * 12 && (x % 12) < 9;
				px32[y * width + x] = (cross || bar) ? 0xFFFFFFFF : (0xFF000000 | r << 16 | g << 8 | b);
			}
		}
	};
	// A large window is drawn by all cores.
	const int parts = width * height < 500000 ? 1 : std::max(1u, std::thread::hardware_concurrency());
	std::vector<std::thread> others;
	for (int i = 1; i < parts; i++) others.emplace_back(rows, height * i / parts, height * (i + 1) / parts);
	rows(0, height / parts);
	for (std::thread &t : others) t.join();
	munmap(px32, size);
	wl_shm_pool *pool = wl_shm_create_pool(shm, fd, size);
	wl_buffer *buf = wl_shm_pool_create_buffer(pool, 0, width, height, stride, WL_SHM_FORMAT_ARGB8888);
	wl_shm_pool_destroy(pool);
	close(fd);
	wl_buffer_add_listener(buf, &buffer_listener, nullptr);
	wl_surface_attach(surface, buf, 0, 0);
	wl_surface_damage_buffer(surface, 0, 0, width, height);
	wl_surface_commit(surface);
}

static void update_title(void) {
	const std::string title = "Klara Demo" + (typed.empty() ? typed : " — " + typed);
	xdg_toplevel_set_title(toplevel, title.c_str());
}

// xdg
static void wm_ping(void *, xdg_wm_base *b, uint32_t serial) { xdg_wm_base_pong(b, serial); }
static const xdg_wm_base_listener wm_listener = {.ping = wm_ping};

static void surface_configure(void *, xdg_surface *xs, uint32_t serial) {
	xdg_surface_ack_configure(xs, serial);
	if (pending_w > 0 && pending_h > 0) { width = pending_w; height = pending_h; }
	configured = true;
	draw();
}
static const xdg_surface_listener surface_listener = {.configure = surface_configure};

static void top_configure(void *, xdg_toplevel *t, int32_t w, int32_t h, wl_array *states) {
	pending_w = w;
	pending_h = h;
}
static void top_close(void *, xdg_toplevel *t) { running = false; }
static void top_bounds(void *, xdg_toplevel *t, int32_t w, int32_t h) { }
static void top_caps(void *, xdg_toplevel *t, wl_array *c) { }
static const xdg_toplevel_listener top_listener = {
	.configure = top_configure, .close = top_close, .configure_bounds = top_bounds, .wm_capabilities = top_caps,
};

// pointer
static void p_enter(void *, wl_pointer *p, uint32_t s, wl_surface *sf, wl_fixed_t x, wl_fixed_t y) {
	px = wl_fixed_to_double(x); py = wl_fixed_to_double(y); draw();
}
static void p_leave(void *, wl_pointer *p, uint32_t s, wl_surface *sf) {
	px = py = -1; draw();
}
static void p_motion(void *, wl_pointer *p, uint32_t t, wl_fixed_t x, wl_fixed_t y) {
	px = wl_fixed_to_double(x); py = wl_fixed_to_double(y); draw();
}
static void p_button(void *, wl_pointer *p, uint32_t s, uint32_t t, uint32_t b, uint32_t st) {
	if (st == WL_POINTER_BUTTON_STATE_PRESSED) { clicks++; draw(); printf("click %d\n", clicks); fflush(stdout); }
}
static void p_axis(void *, wl_pointer *p, uint32_t t, uint32_t a, wl_fixed_t v) { }
static void p_frame(void *, wl_pointer *p) { }
static void p_src(void *, wl_pointer *p, uint32_t s) { }
static void p_stop(void *, wl_pointer *p, uint32_t t, uint32_t a) { }
static void p_disc(void *, wl_pointer *p, uint32_t a, int32_t v) { }
static const wl_pointer_listener pointer_listener = {
	.enter = p_enter, .leave = p_leave, .motion = p_motion, .button = p_button, .axis = p_axis,
	.frame = p_frame, .axis_source = p_src, .axis_stop = p_stop, .axis_discrete = p_disc,
};

// clipboard
static wl_display *dpy;
static wl_data_device_manager *data_manager;
static wl_data_device *data_device;
static const char *copy_text;
static bool own_selection;

static void offer_mime(void *, wl_data_offer *o, const char *m) { }
static const wl_data_offer_listener offer_listener = {.offer = offer_mime};
static void dd_offer(void *, wl_data_device *dd, wl_data_offer *o) {
	wl_data_offer_add_listener(o, &offer_listener, nullptr);
}
static void dd_enter(void *, wl_data_device *dd, uint32_t s, wl_surface *sf, wl_fixed_t x, wl_fixed_t y, wl_data_offer *o) {
}
static void dd_leave(void *, wl_data_device *dd) { }
static void dd_motion(void *, wl_data_device *dd, uint32_t t, wl_fixed_t x, wl_fixed_t y) { }
static void dd_selection(void *, wl_data_device *dd, wl_data_offer *o) {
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
static const wl_data_device_listener device_listener = {
	.data_offer = dd_offer, .enter = dd_enter, .leave = dd_leave, .motion = dd_motion, .drop = dd_leave, .selection = dd_selection,
};
static void ds_target(void *, wl_data_source *s, const char *m) { }
static void ds_send(void *, wl_data_source *s, const char *m, int32_t fd) {
	if (write(fd, copy_text, strlen(copy_text)) < 0) perror("write");
	close(fd);
}
static void ds_cancelled(void *, wl_data_source *s) { wl_data_source_destroy(s); own_selection = false; }
static const wl_data_source_listener source_listener = {.target = ds_target, .send = ds_send, .cancelled = ds_cancelled};

static void copy(uint32_t serial) {
	if (!copy_text || own_selection || !data_device) return;
	wl_data_source *src = wl_data_device_manager_create_data_source(data_manager);
	wl_data_source_add_listener(src, &source_listener, nullptr);
	wl_data_source_offer(src, "text/plain;charset=utf-8");
	own_selection = true;
	wl_data_device_set_selection(data_device, src, serial);
}

// keyboard
static void k_keymap(void *, wl_keyboard *k, uint32_t fmt, int32_t fd, uint32_t size) {
	if (fmt != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) { close(fd); return; }
	char *map = static_cast<char *>(mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0));
	close(fd);
	if (map == MAP_FAILED) return;
	xkb_keymap *km = xkb_keymap_new_from_string(xkb_ctx, map, XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
	munmap(map, size);
	if (key_state) xkb_state_unref(key_state);
	key_state = xkb_state_new(km);
	xkb_keymap_unref(km);
}
static void k_enter(void *, wl_keyboard *k, uint32_t s, wl_surface *sf, wl_array *keys) {
	printf("keyboard focus in\n"); fflush(stdout);
	copy(s);
}
static void k_leave(void *, wl_keyboard *k, uint32_t s, wl_surface *sf) {
	printf("keyboard focus out\n"); fflush(stdout);
}
static void k_key(void *, wl_keyboard *k, uint32_t s, uint32_t t, uint32_t key, uint32_t st) {
	if (st != WL_KEYBOARD_KEY_STATE_PRESSED || !key_state) return;
	char buf[8] = {0};
	xkb_state_key_get_utf8(key_state, key + 8, buf, sizeof(buf));
	if ((unsigned char)buf[0] >= 0x20 && typed.size() + strlen(buf) < 63) typed += buf;
	else if (xkb_state_key_get_one_sym(key_state, key + 8) == XKB_KEY_BackSpace && !typed.empty()) typed.pop_back();
	printf("key %s\n", buf); fflush(stdout);
	update_title();
	draw();
}
static void k_mods(void *, wl_keyboard *k, uint32_t s, uint32_t dep, uint32_t lat, uint32_t lock, uint32_t g) {
	if (key_state) xkb_state_update_mask(key_state, dep, lat, lock, 0, 0, g);
}
static void k_repeat(void *, wl_keyboard *k, int32_t r, int32_t dl) { }
static const wl_keyboard_listener keyboard_listener = {
	.keymap = k_keymap, .enter = k_enter, .leave = k_leave, .key = k_key, .modifiers = k_mods, .repeat_info = k_repeat,
};

static void seat_caps(void *, wl_seat *s, uint32_t caps) {
	static bool have_p, have_k;
	if ((caps & WL_SEAT_CAPABILITY_POINTER) && !have_p) { wl_pointer_add_listener(wl_seat_get_pointer(s), &pointer_listener, nullptr); have_p = true; }
	if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !have_k) { wl_keyboard_add_listener(wl_seat_get_keyboard(s), &keyboard_listener, nullptr); have_k = true; }
}
static void seat_name(void *, wl_seat *s, const char *n) { }
static const wl_seat_listener seat_listener = {.capabilities = seat_caps, .name = seat_name};

static void reg_global(void *, wl_registry *r, uint32_t name, const char *iface, uint32_t v) {
	if (!strcmp(iface, wl_compositor_interface.name)) compositor = static_cast<wl_compositor *>(wl_registry_bind(r, name, &wl_compositor_interface, 4));
	else if (!strcmp(iface, wl_shm_interface.name)) shm = static_cast<wl_shm *>(wl_registry_bind(r, name, &wl_shm_interface, 1));
	else if (!strcmp(iface, wl_data_device_manager_interface.name)) data_manager = static_cast<wl_data_device_manager *>(wl_registry_bind(r, name, &wl_data_device_manager_interface, 1));
	else if (!strcmp(iface, xdg_wm_base_interface.name)) {
		wm_base = static_cast<xdg_wm_base *>(wl_registry_bind(r, name, &xdg_wm_base_interface, v < 3 ? v : 3));
		xdg_wm_base_add_listener(wm_base, &wm_listener, nullptr);
	} else if (!strcmp(iface, wl_seat_interface.name)) {
		seat = static_cast<wl_seat *>(wl_registry_bind(r, name, &wl_seat_interface, v < 5 ? v : 5));
		wl_seat_add_listener(seat, &seat_listener, nullptr);
	}
}
static void reg_remove(void *, wl_registry *r, uint32_t n) { }
static const wl_registry_listener reg_listener = {.global = reg_global, .global_remove = reg_remove};

int main(int argc, char **argv) {
	if (argc > 2 && !strcmp(argv[1], "--copy")) {
		copy_text = argv[2];
		argc -= 2;
		argv += 2;
	}
	dpy = wl_display_connect(nullptr);
	if (!dpy) { fprintf(stderr, "cannot connect: %s\n", strerror(errno)); return 1; }
	xkb_ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	wl_registry *reg = wl_display_get_registry(dpy);
	wl_registry_add_listener(reg, &reg_listener, nullptr);
	wl_display_roundtrip(dpy);
	if (!compositor || !shm || !wm_base) { fprintf(stderr, "missing globals\n"); return 1; }
	if (data_manager && seat) {
		data_device = wl_data_device_manager_get_data_device(data_manager, seat);
		wl_data_device_add_listener(data_device, &device_listener, nullptr);
	}
	surface = wl_compositor_create_surface(compositor);
	xdg_surface *xs = xdg_wm_base_get_xdg_surface(wm_base, surface);
	xdg_surface_add_listener(xs, &surface_listener, nullptr);
	toplevel = xdg_surface_get_toplevel(xs);
	xdg_toplevel_add_listener(toplevel, &top_listener, nullptr);
	xdg_toplevel_set_app_id(toplevel, argc > 1 ? argv[1] : "klara.demo");
	update_title();
	wl_surface_commit(surface);
	while (running && wl_display_dispatch(dpy) != -1) {}
	return 0;
}
