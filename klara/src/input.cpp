#include "input.hpp"

#include <fstream>
#include <ranges>

#include "flutter.hpp"
#include "ime.hpp"
#include "layers.hpp"
#include "lock.hpp"
#include "outputs.hpp"
#include "protocols.hpp"
#include "shell.hpp"

namespace klara {

Input::Input(Server &server) : s_(server), seat_(wlr_seat_create(server.display, "seat0")), cursor_(wlr_cursor_create()) {
	wlr_cursor_attach_output_layout(cursor_, s_.outputs->layout());
	const char *theme = getenv("XCURSOR_THEME"), *size = getenv("XCURSOR_SIZE");
	int px = size ? atoi(size) : 0;
	theme_ = wlr_xcursor_manager_create(theme, px > 0 ? static_cast<uint32_t>(px) : 24);
	load_cursor_theme();

	motion_.connect<wlr_pointer_motion_event>(cursor_->events.motion, [this](auto *ev) {
		wlr_cursor_move(cursor_, &ev->pointer->base, ev->delta_x, ev->delta_y);
		s_.protocols->activity();
		motion(ev->time_msec);
	});
	motion_absolute_.connect<wlr_pointer_motion_absolute_event>(cursor_->events.motion_absolute, [this](auto *ev) {
		wlr_cursor_warp_absolute(cursor_, &ev->pointer->base, ev->x, ev->y);
		s_.protocols->activity();
		motion(ev->time_msec);
	});
	button_.connect<wlr_pointer_button_event>(cursor_->events.button, [this](auto *ev) { button(*ev); });
	axis_.connect<wlr_pointer_axis_event>(cursor_->events.axis, [this](auto *ev) { axis(*ev); });
	frame_.connect(cursor_->events.frame, [this] { wlr_seat_pointer_notify_frame(seat_); });
	new_input_.connect<wlr_input_device>(s_.backend->events.new_input, [this](wlr_input_device *d) {
		if (d->type == WLR_INPUT_DEVICE_KEYBOARD) add_keyboard(wlr_keyboard_from_input_device(d), false);
		else if (d->type == WLR_INPUT_DEVICE_POINTER) wlr_cursor_attach_input_device(cursor_, d);
	});
	request_cursor_.connect<wlr_seat_pointer_request_set_cursor_event>(seat_->events.request_set_cursor, [this](auto *ev) {
		if (seat_->pointer_state.focused_client == ev->seat_client)
			wlr_cursor_set_surface(cursor_, ev->surface, ev->hotspot_x, ev->hotspot_y);
	});
	request_selection_.connect<wlr_seat_request_set_selection_event>(seat_->events.request_set_selection,
		[this](auto *ev) { wlr_seat_set_selection(seat_, ev->source, ev->serial); });
	set_keymap("", "", "");
	update_capabilities();
}

Input::~Input() {
	wlr_xcursor_manager_destroy(theme_);
	wlr_cursor_destroy(cursor_);
}

void Input::update_capabilities() {
	uint32_t caps = WL_SEAT_CAPABILITY_POINTER;
	if (!keyboards_.empty()) caps |= WL_SEAT_CAPABILITY_KEYBOARD;
	wlr_seat_set_capabilities(seat_, caps);
}

// ── pointer ───────────────────────────────────────────────────────────────

void Input::load_cursor_theme() { wlr_xcursor_manager_load(theme_, static_cast<float>(s_.scale)); }

void Input::set_cursor(const char *name) {
	cursor_name_ = name;
	if (seat_->pointer_state.focused_surface) return; // client owns the image
	if (!*name) wlr_cursor_unset_image(cursor_);
	else wlr_cursor_set_xcursor(cursor_, theme_, name);
}

// Client surface under a layout point, honouring Sora's holes.
Input::Hit Input::client_at(double x, double y) const {
	auto in = [&](wlr_scene_tree *tree) -> Hit {
		if (!tree->node.enabled) return {};
		Hit h;
		auto *node = wlr_scene_node_at(&tree->node, x, y, &h.x, &h.y);
		if (!node || node->type != WLR_SCENE_NODE_BUFFER) return {};
		auto *ss = wlr_scene_surface_try_from_buffer(wlr_scene_buffer_from_node(node));
		if (!ss) return {};
		h.surface = ss->surface;
		return h;
	};
	if (s_.lock->locked()) return in(s_.lock_tree);
	for (auto *tree : {s_.layer_overlay_tree, s_.popups_tree, s_.layer_top_tree})
		if (auto h = in(tree); h.surface) return h;
	return s_.flutter->alpha_at(x, y) == 0 ? in(s_.clients_tree) : Hit{};
}

void Input::leave_client() {
	if (!seat_->pointer_state.focused_surface) return;
	wlr_seat_pointer_clear_focus(seat_);
	set_cursor(cursor_name_);
}

void Input::motion(uint32_t time) {
	double x = cursor_->x, y = cursor_->y;
	if (seat_->drag) {
		// Drag-and-drop: the target is whatever client is below the icon.
		wlr_scene_node_set_position(&s_.drag_tree->node, static_cast<int>(x), static_cast<int>(y));
		if (auto h = client_at(x, y); h.surface) {
			wlr_seat_pointer_notify_enter(seat_, h.surface, h.x, h.y);
			wlr_seat_pointer_notify_motion(seat_, time, h.x, h.y);
		} else {
			wlr_seat_pointer_notify_clear_focus(seat_);
		}
		return;
	}
	if (grab_ == Grab::client) {
		if (grabbed_.surface) wlr_seat_pointer_notify_motion(seat_, time, x - grabbed_.x, y - grabbed_.y);
	} else if (grab_ == Grab::none) {
		if (auto h = client_at(x, y); h.surface) {
			wlr_seat_pointer_notify_enter(seat_, h.surface, h.x, h.y);
			wlr_seat_pointer_notify_motion(seat_, time, h.x, h.y);
		} else {
			leave_client();
		}
	}
	if (!s_.lock->locked()) s_.flutter->send_pointer(flutter_buttons_ ? kMove : kHover, x, y, flutter_buttons_);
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

void Input::button(const wlr_pointer_button_event &ev) {
	s_.protocols->activity();
	double x = cursor_->x, y = cursor_->y;
	bool pressed = ev.state == WLR_BUTTON_PRESSED, locked = s_.lock->locked();

	if (pressed && buttons_down_ == 0) {
		auto h = client_at(x, y);
		if (!locked) s_.layers->clicked(h.surface);
		if (h.surface) {
			grab_ = Grab::client;
			grabbed_ = {h.surface, x - h.x, y - h.y};
			grabbed_destroy_.connect(h.surface->events.destroy, [this] {
				grabbed_ = {};
				grabbed_destroy_.disconnect();
			});
			wlr_seat_pointer_notify_enter(seat_, h.surface, h.x, h.y);
			if (auto *t = locked ? nullptr : s_.shell->of(h.surface)) {
				s_.shell->send("activate", t->id);
				s_.shell->focus(t->id); // Sora confirms with "focus"
			}
		} else {
			grab_ = Grab::flutter;
			// A click on the desktop closes an open client menu.
			if (wlr_seat_pointer_has_grab(seat_)) wlr_seat_pointer_end_grab(seat_);
			leave_client();
		}
	}
	if (pressed) buttons_down_++;
	else if (buttons_down_) buttons_down_--;

	if (grab_ == Grab::client || seat_->drag) {
		wlr_seat_pointer_notify_button(seat_, ev.time_msec, ev.button, ev.state);
	} else if (!locked || flutter_buttons_) {
		int64_t before = flutter_buttons_, bit = flutter_button(ev.button);
		flutter_buttons_ = pressed ? before | bit : before & ~bit;
		auto phase = !before && flutter_buttons_ ? kDown : before && !flutter_buttons_ ? kUp : kMove;
		s_.flutter->send_pointer(phase, x, y, flutter_buttons_);
	}
	if (buttons_down_ == 0) {
		grab_ = Grab::none;
		grabbed_ = {};
		grabbed_destroy_.disconnect();
		motion(ev.time_msec); // re-evaluate what is under the pointer
	}
}

void Input::axis(const wlr_pointer_axis_event &ev) {
	s_.protocols->activity();
	bool to_client = grab_ == Grab::client || (grab_ == Grab::none && client_at(cursor_->x, cursor_->y).surface);
	if (to_client) {
		wlr_seat_pointer_notify_axis(seat_, ev.time_msec, ev.orientation, ev.delta, ev.delta_discrete, ev.source);
		return;
	}
	if (s_.lock->locked()) return;
	bool vertical = ev.orientation == WLR_AXIS_ORIENTATION_VERTICAL;
	double d = ev.delta * 3.0; // wlroots reports ~15 per notch; Flutter wants pixels
	s_.flutter->send_pointer(flutter_buttons_ ? kMove : kHover, cursor_->x, cursor_->y, flutter_buttons_,
		vertical ? 0 : d, vertical ? d : 0);
}

// Deferred: callers are often in the middle of tearing a window down.
void Input::refresh_pointer() {
	if (!refresh_task_.done()) return;
	refresh_task_ = refresh();
	refresh_task_.start();
}

Task<> Input::refresh() {
	co_await s_.loop.yield();
	if (grab_ != Grab::none || seat_->drag) co_return;
	// Only the client side: Flutter tracks its own widgets.
	auto h = client_at(cursor_->x, cursor_->y);
	if (h.surface) wlr_seat_pointer_notify_enter(seat_, h.surface, h.x, h.y);
	else leave_client();
}

// ── keyboard focus ────────────────────────────────────────────────────────

void Input::update_focus() {
	wlr_surface *want = nullptr;
	if (s_.lock->locked()) want = s_.lock->focus();
	else if (s_.layers->focus()) want = s_.layers->focus();
	else if (auto *t = s_.shell->focused(); t && t->mapped) want = t->surface();

	if (want != seat_->keyboard_state.focused_surface) {
		auto *kb = wlr_seat_get_keyboard(seat_);
		if (!want) wlr_seat_keyboard_notify_clear_focus(seat_);
		else if (kb) wlr_seat_keyboard_notify_enter(seat_, want, kb->keycodes, kb->num_keycodes, &kb->modifiers);
		else wlr_seat_keyboard_notify_enter(seat_, want, nullptr, 0, nullptr);
	}
	s_.ime->focus(want);
}

// ── keys ──────────────────────────────────────────────────────────────────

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

static bool is_shell_shortcut(uint32_t mods, uint32_t key) {
	bool ctrl = mods & WLR_MODIFIER_CTRL, shift = mods & WLR_MODIFIER_SHIFT;
	if (key == KEY_F3) return true;
	if (ctrl && (key == KEY_LEFT || key == KEY_RIGHT || key == KEY_UP || key == KEY_DOWN)) return true;
	return ctrl && shift && (key == KEY_T || key == KEY_D);
}

bool Input::switch_vt(wlr_keyboard *kb, uint32_t key) {
	if (!s_.session) return false;
	const xkb_keysym_t *syms;
	int n = xkb_state_key_get_syms(kb->xkb_state, key + 8, &syms);
	for (int i = 0; i < n; i++) {
		if (syms[i] < XKB_KEY_XF86Switch_VT_1 || syms[i] > XKB_KEY_XF86Switch_VT_12) continue;
		wlr_session_change_vt(s_.session, syms[i] - XKB_KEY_XF86Switch_VT_1 + 1);
		return true;
	}
	return false;
}

void Input::key(Keyboard &k, const wlr_keyboard_key_event &ev) {
	s_.protocols->activity();
	bool pressed = ev.state == WL_KEYBOARD_KEY_STATE_PRESSED, locked = s_.lock->locked();
	uint32_t code = ev.keycode, mods = wlr_keyboard_get_modifiers(k.wlr);

	// Emergency exit: Ctrl+Alt+Backspace. Not while locked: it would leave
	// whoever pressed it in the shell Klara was started from.
	if (pressed && !locked && code == KEY_BACKSPACE && (mods & WLR_MODIFIER_CTRL) && (mods & WLR_MODIFIER_ALT)) {
		s_.quit();
		return;
	}

	wlr_seat_set_keyboard(seat_, k.wlr);
	bool client = seat_->keyboard_state.focused_surface;
	auto to_ime = [&] { return !locked && s_.ime->key(k.wlr, ev.time_msec, code, ev.state); };
	if (is_modifier(code)) {
		if (!locked) s_.flutter->send_key(k.wlr, code, pressed);
		if (!to_ime() && client) wlr_seat_keyboard_notify_key(seat_, ev.time_msec, code, ev.state);
		return;
	}

	// A release goes where its press went.
	auto target = client ? Target::client : locked ? Target::nobody : Target::flutter;
	bool known = code < key_target_.size();
	if (!pressed) {
		if (known) target = key_target_[code];
	} else if (switch_vt(k.wlr, code)) {
		target = Target::nobody;
	} else if (code == KEY_SPACE && (mods & WLR_MODIFIER_LOGO)) {
		next_layout();
		target = Target::nobody;
	} else if (!locked && is_shell_shortcut(mods, code)) {
		target = Target::flutter;
	} else if (target == Target::client && to_ime()) {
		target = Target::ime;
	}
	if (pressed && known) key_target_[code] = target;

	if (target == Target::ime && !pressed) to_ime();
	else if (target == Target::flutter && !locked) s_.flutter->send_key(k.wlr, code, pressed);
	else if (target == Target::client && client) wlr_seat_keyboard_notify_key(seat_, ev.time_msec, code, ev.state);
}

void Input::add_keyboard(wlr_keyboard *kb, bool is_virtual) {
	auto &k = keyboards_.emplace_back();
	k.wlr = kb;
	k.is_virtual = is_virtual;
	if (!is_virtual) {
		wlr_keyboard_set_keymap(kb, keymap_.get());
		wlr_keyboard_set_repeat_info(kb, 25, 600);
		if (layout_) wlr_keyboard_notify_modifiers(kb, 0, 0, 0, layout_);
	}
	k.key.connect<wlr_keyboard_key_event>(kb->events.key, [this, &k](auto *ev) { key(k, *ev); });
	k.modifiers.connect(kb->events.modifiers, [this, &k] {
		wlr_seat_set_keyboard(seat_, k.wlr);
		if (s_.lock->locked() || !s_.ime->modifiers(k.wlr)) wlr_seat_keyboard_notify_modifiers(seat_, &k.wlr->modifiers);
		// The layout may also change through XKB options such as
		// grp:alt_shift_toggle: keep all keyboards and the Pane in step.
		if (!k.is_virtual && k.wlr->modifiers.group != layout_) set_layout(k.wlr->modifiers.group);
	});
	k.destroy.connect(kb->base.events.destroy, [this, &k] {
		bool current = wlr_seat_get_keyboard(seat_) == k.wlr;
		keyboards_.remove_if([&](Keyboard &o) { return &o == &k; });
		if (current) wlr_seat_set_keyboard(seat_, keyboards_.empty() ? nullptr : keyboards_.front().wlr);
		update_capabilities();
	});
	if (!is_virtual || !wlr_seat_get_keyboard(seat_)) wlr_seat_set_keyboard(seat_, kb);
	update_capabilities();
	// Before the backend starts nobody can have focus yet.
	if (s_.ime) update_focus();
}

// ── layouts ───────────────────────────────────────────────────────────────

namespace {

struct Names {
	std::string layout, variant, options;
};

// Debian's /etc/default/keyboard, else the file systemd-localed writes.
Names system_names() {
	Names n;
	struct Source {
		const char *file, *layout, *variant, *options;
	};
	for (auto &src : {Source{"/etc/default/keyboard", "XKBLAYOUT=", "XKBVARIANT=", "XKBOPTIONS="},
			 Source{"/etc/X11/xorg.conf.d/00-keyboard.conf", "\"XkbLayout\"", "\"XkbVariant\"", "\"XkbOptions\""}}) {
		std::ifstream in(src.file);
		for (std::string line; std::getline(in, line);) {
			auto start = line.find_first_not_of(" \t");
			if (start == std::string::npos || line[start] == '#') continue;
			for (auto [key, out] : {std::pair{src.layout, &n.layout}, {src.variant, &n.variant}, {src.options, &n.options}}) {
				auto at = line.find(key);
				if (at == std::string::npos) continue;
				auto value = line.substr(at + std::strlen(key));
				value.erase(0, value.find_first_not_of(" \t\""));
				value.erase(std::min(value.find_first_of("\"\r"), value.size()));
				*out = value;
			}
		}
		if (!n.layout.empty()) break;
	}
	return n;
}

std::string env(const char *name) {
	const char *v = getenv(name);
	return v ? v : "";
}

} // namespace

bool Input::set_keymap(std::string layout, std::string variant, std::string options) {
	Names n{std::move(layout), std::move(variant), std::move(options)};
	if (n.layout.empty()) n = {env("XKB_DEFAULT_LAYOUT"), env("XKB_DEFAULT_VARIANT"), env("XKB_DEFAULT_OPTIONS")};
	if (n.layout.empty()) n = system_names();
	if (n.layout.empty()) n.layout = "us";

	auto compile = [](const Names &n) {
		auto *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
		xkb_rule_names rules{};
		rules.layout = n.layout.c_str();
		rules.variant = n.variant.c_str();
		rules.options = n.options.c_str();
		std::unique_ptr<xkb_keymap, KeymapUnref> map(xkb_keymap_new_from_names(ctx, &rules, XKB_KEYMAP_COMPILE_NO_FLAGS));
		xkb_context_unref(ctx);
		return map;
	};
	auto next = compile(n);
	bool ok = next != nullptr;
	if (!ok) {
		error("bad keyboard layout '{}' variant '{}' options '{}'", n.layout, n.variant, n.options);
		if (keymap_) return false;
		n = {"us", "", ""};
		next = compile(n);
		if (!next) return false;
	}
	keymap_ = std::move(next);
	layout_names_ = n.layout;
	layout_ = 0;
	for (auto &k : keyboards_)
		if (!k.is_virtual) wlr_keyboard_set_keymap(k.wlr, keymap_.get());
	send_layouts();
	return ok;
}

void Input::send_layouts() {
	if (!keymap_) return;
	Json::Array list;
	auto codes = layout_names_ | std::views::split(',');
	auto code = codes.begin();
	for (xkb_layout_index_t i = 0; i < xkb_keymap_num_layouts(keymap_.get()); i++) {
		std::string shorthand;
		if (code != codes.end()) shorthand = std::string(std::string_view(*code++));
		list.push_back(Json::object({{"name", xkb_keymap_layout_get_name(keymap_.get(), i)}, {"short", shorthand}}));
	}
	s_.flutter->invoke("keyboard", Json::object({{"layouts", std::move(list)}, {"active", layout_}}));
}

void Input::next_layout() {
	if (auto n = xkb_keymap_num_layouts(keymap_.get())) set_layout((layout_ + 1) % n);
}

void Input::set_layout(uint32_t index) {
	if (index >= xkb_keymap_num_layouts(keymap_.get())) return;
	layout_ = index; // first: the calls below come back through `modifiers`
	for (auto &k : keyboards_) {
		auto &m = k.wlr->modifiers;
		if (!k.is_virtual && m.group != index)
			wlr_keyboard_notify_modifiers(k.wlr, m.depressed, m.latched, m.locked, index);
	}
	send_layouts();
}

} // namespace klara
