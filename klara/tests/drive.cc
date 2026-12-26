// klara-drive: plays the user (or an input method) for testing Klara.
//
//   klara-drive move 400 300 click key 30 chord 125 57 sleep 500 ...
//     move X Y       pointer to X,Y (logical px; the screen is --size WxH)
//     glide X Y      the same in small steps
//     down | up | click      left button
//     key CODE       tap an evdev key; chord MOD CODE holds MOD meanwhile
//     sleep MS
//   klara-drive panel HEIGHT layer-shell panel at the top edge, with keyboard
//   klara-drive lock MS      lock the session, unlock after MS (0: just die)
//   klara-drive idle MS      report when the user is idle / active again
//   klara-drive ime TEXT     input method that types TEXT into each text field
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <string>
#include <string_view>

#include <linux/input-event-codes.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "ext-idle-notify-v1-client-protocol.h"
#include "ext-session-lock-v1-client-protocol.h"
#include "input-method-unstable-v2-client-protocol.h"
#include "virtual-keyboard-unstable-v1-client-protocol.h"
#include "wlr-virtual-pointer-unstable-v1-client-protocol.h"
// This header names an argument "namespace".
#define namespace namespace_
#include "wlr-layer-shell-unstable-v1-client-protocol.h"
#undef namespace

namespace {

wl_seat *seat;
zwlr_virtual_pointer_manager_v1 *pointers;
zwp_virtual_keyboard_manager_v1 *keyboards;
zwp_input_method_manager_v2 *methods;
wl_compositor *compositor;
wl_shm *shm;
wl_output *output;
zwlr_layer_shell_v1 *layers;
ext_session_lock_manager_v1 *locks;
ext_idle_notifier_v1 *idles;

template <class... A> void ignore(A...) {}

uint32_t now() {
	timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return static_cast<uint32_t>(t.tv_sec * 1000 + t.tv_nsec / 1000000);
}

constexpr wl_registry_listener registry_listener{
	.global = [](void *, wl_registry *r, uint32_t name, const char *iface, uint32_t) {
		auto bind = [&]<class T>(T *&out, const wl_interface &i) {
			if (!strcmp(iface, i.name)) out = static_cast<T *>(wl_registry_bind(r, name, &i, 1));
		};
		bind(seat, wl_seat_interface);
		bind(pointers, zwlr_virtual_pointer_manager_v1_interface);
		bind(keyboards, zwp_virtual_keyboard_manager_v1_interface);
		bind(methods, zwp_input_method_manager_v2_interface);
		bind(compositor, wl_compositor_interface);
		bind(shm, wl_shm_interface);
		bind(output, wl_output_interface);
		bind(layers, zwlr_layer_shell_v1_interface);
		bind(locks, ext_session_lock_manager_v1_interface);
		bind(idles, ext_idle_notifier_v1_interface);
	},
	.global_remove = ignore,
};

void fill(wl_surface *surface, uint32_t w, uint32_t h, uint32_t argb) {
	auto stride = static_cast<int>(w * 4), size = stride * static_cast<int>(h);
	int fd = memfd_create("fill", MFD_CLOEXEC);
	if (ftruncate(fd, size) < 0) return;
	auto *px = static_cast<uint32_t *>(mmap(nullptr, static_cast<size_t>(size), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0));
	for (uint32_t i = 0; i < w * h; i++) px[i] = argb;
	munmap(px, static_cast<size_t>(size));
	auto *pool = wl_shm_create_pool(shm, fd, size);
	auto *buffer = wl_shm_pool_create_buffer(pool, 0, static_cast<int>(w), static_cast<int>(h), stride, WL_SHM_FORMAT_ARGB8888);
	close(fd);
	wl_surface_attach(surface, buffer, 0, 0);
	wl_surface_damage(surface, 0, 0, static_cast<int>(w), static_cast<int>(h));
	wl_surface_commit(surface);
}

void say(const char *text) {
	puts(text);
	fflush(stdout);
}

int run_panel(wl_display *dpy, int height) {
	if (!layers) return 1;
	auto *surface = wl_compositor_create_surface(compositor);
	auto *panel = zwlr_layer_shell_v1_get_layer_surface(layers, surface, nullptr, ZWLR_LAYER_SHELL_V1_LAYER_TOP, "klara-test");
	zwlr_layer_surface_v1_set_size(panel, 0, static_cast<uint32_t>(height));
	zwlr_layer_surface_v1_set_anchor(panel, ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);
	zwlr_layer_surface_v1_set_exclusive_zone(panel, height);
	zwlr_layer_surface_v1_set_keyboard_interactivity(panel, 1);
	static constexpr zwlr_layer_surface_v1_listener listener{
		.configure = [](void *d, zwlr_layer_surface_v1 *l, uint32_t serial, uint32_t w, uint32_t h) {
			printf("panel %ux%u\n", w, h);
			fflush(stdout);
			zwlr_layer_surface_v1_ack_configure(l, serial);
			fill(static_cast<wl_surface *>(d), w, h, 0xFF30D158);
		},
		.closed = [](void *, zwlr_layer_surface_v1 *) { say("panel closed"); exit(0); },
	};
	zwlr_layer_surface_v1_add_listener(panel, &listener, surface);
	static constexpr wl_keyboard_listener keys{
		.keymap = [](void *, wl_keyboard *, uint32_t, int32_t fd, uint32_t) { close(fd); },
		.enter = [](void *, wl_keyboard *, uint32_t, wl_surface *, wl_array *) { say("panel has keyboard"); },
		.leave = [](void *, wl_keyboard *, uint32_t, wl_surface *) { say("panel lost keyboard"); },
		.key = ignore, .modifiers = ignore, .repeat_info = ignore,
	};
	wl_keyboard_add_listener(wl_seat_get_keyboard(seat), &keys, nullptr);
	wl_surface_commit(surface);
	while (wl_display_dispatch(dpy) >= 0) {}
	return 0;
}

int run_lock(wl_display *dpy, int ms) {
	if (!locks) return 1;
	static bool locked;
	auto *lock = ext_session_lock_manager_v1_lock(locks);
	static constexpr ext_session_lock_v1_listener listener{
		.locked = [](void *, ext_session_lock_v1 *) { locked = true; say("locked"); },
		.finished = [](void *, ext_session_lock_v1 *) { say("refused"); exit(1); },
	};
	ext_session_lock_v1_add_listener(lock, &listener, nullptr);
	auto *surface = wl_compositor_create_surface(compositor);
	auto *ls = ext_session_lock_v1_get_lock_surface(lock, surface, output);
	static constexpr ext_session_lock_surface_v1_listener surface_listener{
		.configure = [](void *d, ext_session_lock_surface_v1 *l, uint32_t serial, uint32_t w, uint32_t h) {
			ext_session_lock_surface_v1_ack_configure(l, serial);
			fill(static_cast<wl_surface *>(d), w, h, 0xFF1C3A5E);
		}};
	ext_session_lock_surface_v1_add_listener(ls, &surface_listener, surface);
	while (!locked && wl_display_dispatch(dpy) >= 0) {}
	wl_display_roundtrip(dpy);
	if (!ms) return 0;
	usleep(static_cast<useconds_t>(ms) * 1000);
	ext_session_lock_v1_unlock_and_destroy(lock);
	wl_display_roundtrip(dpy);
	return 0;
}

int run_idle(wl_display *dpy, int ms) {
	if (!idles) return 1;
	auto *n = ext_idle_notifier_v1_get_idle_notification(idles, static_cast<uint32_t>(ms), seat);
	static constexpr ext_idle_notification_v1_listener listener{
		.idled = [](void *, ext_idle_notification_v1 *) { say("idle"); },
		.resumed = [](void *, ext_idle_notification_v1 *) { say("active"); },
	};
	ext_idle_notification_v1_add_listener(n, &listener, nullptr);
	while (wl_display_dispatch(dpy) >= 0) {}
	return 0;
}

struct Method {
	std::string text;
	uint32_t serial = 0;
	bool activated = false;
};

int run_method(wl_display *dpy, const char *text) {
	if (!methods) return 1;
	Method m{text};
	auto *im = zwp_input_method_manager_v2_get_input_method(methods, seat);
	static constexpr zwp_input_method_v2_listener listener{
		.activate = [](void *d, zwp_input_method_v2 *) { static_cast<Method *>(d)->activated = true; },
		.deactivate = ignore,
		.surrounding_text = ignore,
		.text_change_cause = ignore,
		.content_type = ignore,
		.done = [](void *d, zwp_input_method_v2 *im) {
			auto &m = *static_cast<Method *>(d);
			m.serial++;
			if (!m.activated) return;
			m.activated = false;
			zwp_input_method_v2_commit_string(im, m.text.c_str());
			zwp_input_method_v2_commit(im, m.serial);
		},
		.unavailable = [](void *, zwp_input_method_v2 *) { fputs("unavailable\n", stderr); exit(1); },
	};
	zwp_input_method_v2_add_listener(im, &listener, &m);
	while (wl_display_dispatch(dpy) >= 0) {}
	return 0;
}

zwp_virtual_keyboard_v1 *make_keyboard() {
	auto *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	auto *map = xkb_keymap_new_from_names(ctx, nullptr, XKB_KEYMAP_COMPILE_NO_FLAGS);
	char *text = xkb_keymap_get_as_string(map, XKB_KEYMAP_FORMAT_TEXT_V1);
	size_t size = strlen(text) + 1;
	int fd = memfd_create("keymap", MFD_CLOEXEC);
	if (write(fd, text, size) < 0) perror("write");
	auto *kb = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(keyboards, seat);
	zwp_virtual_keyboard_v1_keymap(kb, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, static_cast<uint32_t>(size));
	return kb;
}

uint32_t modifier_mask(int key) {
	switch (key) {
	case KEY_LEFTSHIFT: return 1;
	case KEY_LEFTCTRL: return 4;
	case KEY_LEFTALT: return 8;
	case KEY_LEFTMETA: return 64;
	default: return 0;
	}
}

} // namespace

int main(int argc, char **argv) {
	auto *dpy = wl_display_connect(nullptr);
	if (!dpy) {
		perror("cannot connect");
		return 1;
	}
	wl_registry_add_listener(wl_display_get_registry(dpy), &registry_listener, nullptr);
	wl_display_roundtrip(dpy);
	if (argc == 3 && !strcmp(argv[1], "ime")) return run_method(dpy, argv[2]);
	if (argc == 3 && !strcmp(argv[1], "panel")) return run_panel(dpy, atoi(argv[2]));
	if (argc == 3 && !strcmp(argv[1], "lock")) return run_lock(dpy, atoi(argv[2]));
	if (argc == 3 && !strcmp(argv[1], "idle")) return run_idle(dpy, atoi(argv[2]));
	if (!pointers || !keyboards) return 1;

	auto *p = zwlr_virtual_pointer_manager_v1_create_virtual_pointer(pointers, seat);
	zwp_virtual_keyboard_v1 *kb = nullptr;
	uint32_t w = 1440, h = 900;
	int x = 0, y = 0;
	auto pause = [&](int ms) {
		wl_display_roundtrip(dpy);
		usleep(static_cast<useconds_t>(ms) * 1000);
	};
	auto move = [&](int nx, int ny) {
		x = nx, y = ny;
		zwlr_virtual_pointer_v1_motion_absolute(p, now(), static_cast<uint32_t>(x), static_cast<uint32_t>(y), w, h);
		zwlr_virtual_pointer_v1_frame(p);
	};
	auto button = [&](bool down) {
		zwlr_virtual_pointer_v1_button(p, now(), BTN_LEFT, down ? WL_POINTER_BUTTON_STATE_PRESSED : WL_POINTER_BUTTON_STATE_RELEASED);
		zwlr_virtual_pointer_v1_frame(p);
		pause(60);
	};
	auto key = [&](int code, bool down) {
		if (!kb) kb = make_keyboard();
		zwp_virtual_keyboard_v1_key(kb, now(), static_cast<uint32_t>(code), down);
		if (auto mask = modifier_mask(code)) zwp_virtual_keyboard_v1_modifiers(kb, down ? mask : 0, 0, 0, 0);
		pause(30);
	};
	int i = 1;
	auto number = [&] { return ++i < argc ? atoi(argv[i]) : 0; };
	for (; i < argc; i++) {
		std::string_view c = argv[i];
		if (c == "--size") {
			w = static_cast<uint32_t>(number());
			h = static_cast<uint32_t>(number());
		} else if (c == "move") {
			int nx = number(), ny = number();
			move(nx, ny);
			pause(60);
		} else if (c == "glide") {
			int fx = x, fy = y, nx = number(), ny = number();
			for (int s = 1; s <= 20; s++) {
				move(fx + (nx - fx) * s / 20, fy + (ny - fy) * s / 20);
				pause(16);
			}
		} else if (c == "down" || c == "up") {
			button(c == "down");
		} else if (c == "click") {
			button(true);
			button(false);
		} else if (c == "key") {
			int k = number();
			key(k, true);
			key(k, false);
		} else if (c == "chord") {
			int m = number(), k = number();
			key(m, true);
			key(k, true);
			key(k, false);
			key(m, false);
		} else if (c == "sleep") {
			pause(number());
		} else {
			fprintf(stderr, "unknown command %s\n", argv[i]);
			return 1;
		}
	}
	pause(50);
}
