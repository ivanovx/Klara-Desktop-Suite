// klara-demo-client: minimal Wayland client for testing Klara without a
// toolkit. Draws a gradient (hue changes per click) and a crosshair at the
// pointer, puts typed text into its title and resizes on configure.
//
// It also exercises the protocols between apps, and prints what happens:
//   * dragging from it offers the text "klara:<app id>"; dropping prints it;
//   * it has a text-input-v3 field: text from an input method is typed;
//   * SIGUSR1 asks for activation without user input (→ attention).
#include <algorithm>
#include <array>
#include <cmath>
#include <csignal>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <memory>
#include <string>
#include <utility>

#include <poll.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "text-input-unstable-v3-client-protocol.h"
#include "xdg-activation-v1-client-protocol.h"
#include "xdg-shell-client-protocol.h"

namespace {

wl_compositor *compositor;
wl_shm *shm;
xdg_wm_base *wm_base;
wl_seat *seat;
wl_data_device_manager *data_manager;
wl_data_device *data_device;
zwp_text_input_manager_v3 *text_manager;
zwp_text_input_v3 *text_input;
xdg_activation_v1 *activation;
wl_surface *surface;
xdg_toplevel *toplevel;
xkb_context *xkb_ctx;
xkb_state *keys;

int width = 640, height = 400, pending_w, pending_h;
double px = -1, py = -1, press_x, press_y;
uint32_t press_serial;
bool pressed, dragging, running = true;
int clicks;
std::string app_id = "klara.demo", typed;
volatile sig_atomic_t want_activation;

// Callback for every event of a listener this client does not care about.
template <class... A> void ignore(A...) {}

[[gnu::format(printf, 1, 2)]] void say(const char *fmt, ...) {
	va_list ap;
	va_start(ap, fmt);
	vprintf(fmt, ap);
	va_end(ap);
	fflush(stdout);
}

std::array<double, 3> hue(double h) {
	h = std::fmod(h, 1.0) * 6;
	auto channel = [&](double shift) { return std::clamp(std::abs(std::fmod(h + shift, 6) - 3) - 1, 0.0, 1.0); };
	return {channel(0), channel(4), channel(2)};
}

// A shm buffer painted by `paint(x, y)`.
template <class F> wl_buffer *make_buffer(int w, int h, F paint) {
	int size = w * h * 4, fd = memfd_create("klara-demo", MFD_CLOEXEC);
	if (fd < 0 || ftruncate(fd, size) < 0) return nullptr;
	auto *px32 = static_cast<uint32_t *>(mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0));
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++) px32[y * w + x] = paint(x, y);
	munmap(px32, size);
	auto *pool = wl_shm_create_pool(shm, fd, size);
	auto *buffer = wl_shm_pool_create_buffer(pool, 0, w, h, w * 4, WL_SHM_FORMAT_ARGB8888);
	wl_shm_pool_destroy(pool);
	close(fd);
	static constexpr wl_buffer_listener listener{.release = [](void *, wl_buffer *b) { wl_buffer_destroy(b); }};
	wl_buffer_add_listener(buffer, &listener, nullptr);
	return buffer;
}

void draw() {
	auto a = hue(clicks * 0.13), b = hue(clicks * 0.13 + 0.25);
	int bar = static_cast<int>(typed.size()) * 12;
	auto *buffer = make_buffer(width, height, [&](int x, int y) -> uint32_t {
		bool cross = px >= 0 && (std::abs(x - static_cast<int>(px)) < 2 || std::abs(y - static_cast<int>(py)) < 2);
		if (cross || (y > height - 24 && x < bar && x % 12 < 9)) return 0xFFFFFFFF;
		double t = static_cast<double>(x + y) / (width + height);
		uint32_t out = 0xFF;
		for (int i = 0; i < 3; i++) out = out << 8 | static_cast<uint32_t>(255 * std::lerp(a[i], b[i], t));
		return out;
	});
	wl_surface_attach(surface, buffer, 0, 0);
	wl_surface_damage_buffer(surface, 0, 0, width, height);
	wl_surface_commit(surface);
}

void type(const char *text) {
	typed += text;
	xdg_toplevel_set_title(toplevel, typed.empty() ? "Klara Demo" : ("Klara Demo — " + typed).c_str());
	draw();
}

// ── drag-and-drop ─────────────────────────────────────────────────────────

wl_data_offer *incoming;

void start_drag() {
	dragging = true;
	auto *source = wl_data_device_manager_create_data_source(data_manager);
	static constexpr wl_data_source_listener listener{
		.target = ignore,
		.send = [](void *, wl_data_source *, const char *, int32_t fd) {
			auto text = "klara:" + app_id;
			if (write(fd, text.data(), text.size()) < 0) perror("write");
			close(fd);
		},
		.cancelled = [](void *, wl_data_source *s) { say("drag cancelled\n"); wl_data_source_destroy(s); },
		.dnd_drop_performed = ignore,
		.dnd_finished = [](void *, wl_data_source *s) { say("drag finished\n"); wl_data_source_destroy(s); },
		.action = ignore,
	};
	wl_data_source_add_listener(source, &listener, nullptr);
	wl_data_source_offer(source, "text/plain");
	wl_data_source_set_actions(source, WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
	auto *icon = wl_compositor_create_surface(compositor);
	wl_data_device_start_drag(data_device, source, surface, icon, press_serial);
	wl_surface_attach(icon, make_buffer(48, 48, [](int, int) { return 0xC0FF2D55u; }), 0, 0);
	wl_surface_damage_buffer(icon, 0, 0, 48, 48);
	wl_surface_commit(icon);
	say("drag started\n");
}

constexpr wl_data_device_listener data_listener{
	.data_offer = [](void *, wl_data_device *, wl_data_offer *offer) {
		static constexpr wl_data_offer_listener listener{.offer = ignore, .source_actions = ignore, .action = ignore};
		wl_data_offer_add_listener(offer, &listener, nullptr);
	},
	.enter = [](void *, wl_data_device *, uint32_t serial, wl_surface *, wl_fixed_t, wl_fixed_t, wl_data_offer *offer) {
		incoming = offer;
		if (!offer) return;
		wl_data_offer_accept(offer, serial, "text/plain");
		wl_data_offer_set_actions(offer, WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY, WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
	},
	.leave = [](void *, wl_data_device *) {
		if (incoming) wl_data_offer_destroy(std::exchange(incoming, nullptr));
	},
	.motion = ignore,
	.drop = [](void *d, wl_data_device *) {
		if (!incoming) return;
		int fds[2];
		if (pipe(fds) < 0) return;
		wl_data_offer_receive(incoming, "text/plain", fds[1]);
		close(fds[1]);
		wl_display_flush(static_cast<wl_display *>(d));
		// The source may be this very client: leave the reading to a child.
		if (fork() == 0) {
			char buf[128];
			ssize_t n = read(fds[0], buf, sizeof(buf));
			say("dropped %.*s\n", static_cast<int>(std::max<ssize_t>(n, 0)), buf);
			_exit(0);
		}
		close(fds[0]);
		wl_data_offer_finish(incoming);
		wl_data_offer_destroy(std::exchange(incoming, nullptr));
	},
	.selection = [](void *, wl_data_device *, wl_data_offer *offer) { if (offer) wl_data_offer_destroy(offer); },
};

// ── input ─────────────────────────────────────────────────────────────────

constexpr wl_pointer_listener pointer_listener{
	.enter = [](void *, wl_pointer *, uint32_t, wl_surface *, wl_fixed_t x, wl_fixed_t y) {
		px = wl_fixed_to_double(x), py = wl_fixed_to_double(y);
		draw();
	},
	.leave = [](void *, wl_pointer *, uint32_t, wl_surface *) {
		px = py = -1;
		pressed = false;
		draw();
	},
	.motion = [](void *, wl_pointer *, uint32_t, wl_fixed_t x, wl_fixed_t y) {
		px = wl_fixed_to_double(x), py = wl_fixed_to_double(y);
		if (pressed && !dragging && data_device && std::hypot(px - press_x, py - press_y) > 10) start_drag();
		draw();
	},
	.button = [](void *, wl_pointer *, uint32_t serial, uint32_t, uint32_t, uint32_t state) {
		pressed = state == WL_POINTER_BUTTON_STATE_PRESSED;
		dragging = false;
		if (!pressed) return;
		press_serial = serial, press_x = px, press_y = py;
		say("click %d\n", ++clicks);
		draw();
	},
	.axis = ignore, .frame = ignore, .axis_source = ignore, .axis_stop = ignore, .axis_discrete = ignore,
	.axis_value120 = ignore, .axis_relative_direction = ignore,
};

constexpr wl_keyboard_listener keyboard_listener{
	.keymap = [](void *, wl_keyboard *, uint32_t, int32_t fd, uint32_t size) {
		void *map = mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0);
		close(fd);
		if (map == MAP_FAILED) return;
		auto *km = xkb_keymap_new_from_string(xkb_ctx, static_cast<char *>(map), XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
		munmap(map, size);
		xkb_state_unref(keys);
		keys = xkb_state_new(km);
		xkb_keymap_unref(km);
	},
	.enter = [](void *, wl_keyboard *, uint32_t, wl_surface *, wl_array *) { say("keyboard focus in\n"); },
	.leave = [](void *, wl_keyboard *, uint32_t, wl_surface *) { say("keyboard focus out\n"); },
	.key = [](void *, wl_keyboard *, uint32_t, uint32_t, uint32_t key, uint32_t state) {
		if (state != WL_KEYBOARD_KEY_STATE_PRESSED || !keys) return;
		char buf[8] = {};
		xkb_state_key_get_utf8(keys, key + 8, buf, sizeof(buf));
		say("key %s\n", buf);
		if (static_cast<unsigned char>(buf[0]) >= 0x20) type(buf);
	},
	.modifiers = [](void *, wl_keyboard *, uint32_t, uint32_t dep, uint32_t lat, uint32_t lock, uint32_t group) {
		if (keys) xkb_state_update_mask(keys, dep, lat, lock, 0, 0, group);
	},
	.repeat_info = ignore,
};

constexpr wl_seat_listener seat_listener{
	.capabilities = [](void *, wl_seat *s, uint32_t caps) {
		static wl_pointer *pointer;
		static wl_keyboard *keyboard;
		if ((caps & WL_SEAT_CAPABILITY_POINTER) && !pointer)
			wl_pointer_add_listener(pointer = wl_seat_get_pointer(s), &pointer_listener, nullptr);
		if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !keyboard)
			wl_keyboard_add_listener(keyboard = wl_seat_get_keyboard(s), &keyboard_listener, nullptr);
	},
	.name = ignore,
};

constexpr zwp_text_input_v3_listener text_listener{
	.enter = [](void *, zwp_text_input_v3 *t, wl_surface *) {
		zwp_text_input_v3_enable(t);
		zwp_text_input_v3_set_cursor_rectangle(t, 10, 10, 2, 16);
		zwp_text_input_v3_commit(t);
	},
	.leave = [](void *, zwp_text_input_v3 *t, wl_surface *) {
		zwp_text_input_v3_disable(t);
		zwp_text_input_v3_commit(t);
	},
	.preedit_string = ignore,
	.commit_string = [](void *, zwp_text_input_v3 *, const char *text) {
		if (!text) return;
		say("input method: %s\n", text);
		type(text);
	},
	.delete_surrounding_text = ignore,
	.done = ignore,
};

void request_activation() {
	auto *token = xdg_activation_v1_get_activation_token(activation);
	static constexpr xdg_activation_token_v1_listener listener{.done = [](void *, xdg_activation_token_v1 *t, const char *name) {
		xdg_activation_v1_activate(activation, name, surface);
		xdg_activation_token_v1_destroy(t);
	}};
	xdg_activation_token_v1_add_listener(token, &listener, nullptr);
	xdg_activation_token_v1_commit(token);
}

// ── globals ───────────────────────────────────────────────────────────────

constexpr wl_registry_listener registry_listener{
	.global = [](void *, wl_registry *r, uint32_t name, const char *iface, uint32_t version) {
		auto bind = [&]<class T>(T *&out, const wl_interface &i, uint32_t max) {
			if (!strcmp(iface, i.name)) out = static_cast<T *>(wl_registry_bind(r, name, &i, std::min(version, max)));
		};
		bind(compositor, wl_compositor_interface, 4);
		bind(shm, wl_shm_interface, 1);
		bind(wm_base, xdg_wm_base_interface, 3);
		bind(seat, wl_seat_interface, 5);
		bind(data_manager, wl_data_device_manager_interface, 3);
		bind(text_manager, zwp_text_input_manager_v3_interface, 1);
		bind(activation, xdg_activation_v1_interface, 1);
	},
	.global_remove = ignore,
};

} // namespace

int main(int argc, char **argv) {
	if (argc > 1) app_id = argv[1];
	auto *dpy = wl_display_connect(nullptr);
	if (!dpy) {
		perror("cannot connect");
		return 1;
	}
	xkb_ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	wl_registry_add_listener(wl_display_get_registry(dpy), &registry_listener, nullptr);
	wl_display_roundtrip(dpy);
	if (!compositor || !shm || !wm_base || !seat) {
		fputs("missing globals\n", stderr);
		return 1;
	}
	static constexpr xdg_wm_base_listener wm_listener{.ping = [](void *, xdg_wm_base *b, uint32_t s) { xdg_wm_base_pong(b, s); }};
	xdg_wm_base_add_listener(wm_base, &wm_listener, nullptr);

	surface = wl_compositor_create_surface(compositor);
	auto *xs = xdg_wm_base_get_xdg_surface(wm_base, surface);
	static constexpr xdg_surface_listener surface_listener{.configure = [](void *, xdg_surface *x, uint32_t serial) {
		xdg_surface_ack_configure(x, serial);
		if (pending_w > 0 && pending_h > 0) width = pending_w, height = pending_h;
		draw();
	}};
	xdg_surface_add_listener(xs, &surface_listener, nullptr);
	toplevel = xdg_surface_get_toplevel(xs);
	static constexpr xdg_toplevel_listener top_listener{
		.configure = [](void *, xdg_toplevel *, int32_t w, int32_t h, wl_array *) { pending_w = w, pending_h = h; },
		.close = [](void *, xdg_toplevel *) { running = false; },
		.configure_bounds = ignore,
		.wm_capabilities = ignore,
	};
	xdg_toplevel_add_listener(toplevel, &top_listener, nullptr);
	xdg_toplevel_set_app_id(toplevel, app_id.c_str());
	xdg_toplevel_set_title(toplevel, "Klara Demo");

	wl_seat_add_listener(seat, &seat_listener, nullptr);
	if (data_manager) {
		data_device = wl_data_device_manager_get_data_device(data_manager, seat);
		wl_data_device_add_listener(data_device, &data_listener, dpy);
	}
	if (text_manager) {
		text_input = zwp_text_input_manager_v3_get_text_input(text_manager, seat);
		zwp_text_input_v3_add_listener(text_input, &text_listener, nullptr);
	}
	struct sigaction action{};
	action.sa_handler = [](int) { want_activation = 1; };
	sigaction(SIGUSR1, &action, nullptr);
	signal(SIGCHLD, SIG_IGN);

	wl_surface_commit(surface);
	while (running) {
		if (wl_display_dispatch_pending(dpy) < 0 || wl_display_flush(dpy) < 0) break;
		pollfd p{wl_display_get_fd(dpy), POLLIN, 0};
		int n = poll(&p, 1, 200);
		if (std::exchange(want_activation, 0) && activation) request_activation();
		if (n > 0 && wl_display_dispatch(dpy) < 0) break;
	}
}
