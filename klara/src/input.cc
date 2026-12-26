#include "input.h"

#include <algorithm>
#include <cstdlib>

#include "flutter.h"
#include "ime.h"
#include "json.h"
#include "layers.h"
#include "lock.h"
#include "protocols.h"
#include "server.h"
#include "shell.h"

namespace klara {

class Input::Keyboard {
 public:
	Keyboard(Input &input, wlr_keyboard *wlr, bool is_virtual) : wlr(wlr), is_virtual(is_virtual), input_(input) {
		if (!is_virtual) {
			if (const Keymap &keymap = input.keymap()) {
				wlr_keyboard_set_keymap(wlr, keymap.get());
				if (input.group_) wlr_keyboard_notify_modifiers(wlr, 0, 0, 0, input.group_);
			}
			wlr_keyboard_set_repeat_info(wlr, input.rate_, input.delay_);
		}
		modifiers_.connect<&Keyboard::on_modifiers>(wlr->events.modifiers, this);
		key_.connect<&Keyboard::on_key>(wlr->events.key, this);
		destroy_.connect<&Keyboard::on_destroy>(wlr->base.events.destroy, this);
	}

	wlr_keyboard *const wlr;
	const bool is_virtual; // of a program, which brings its own keymap

 private:
	void on_key(wlr_keyboard_key_event *e) { input_.on_key(*this, *e); }

	void on_modifiers() {
		if (input_.syncing_) return;
		if (!is_virtual) input_.group_changed(this, wlr->modifiers.group); // a shortcut such as Super+Space
		wlr_seat_set_keyboard(input_.server_.seat, wlr);
		const Server &s = input_.server_;
		if (s.covered() || !s.ime->modifiers(wlr)) wlr_seat_keyboard_notify_modifiers(s.seat, &wlr->modifiers);
	}

	void on_destroy() {
		if (input_.held_.keyboard == this) input_.hold_key(nullptr, 0);
		Input &input = input_;
		erase_owned(input.keyboards_, this); // ends this
		if (!input.keyboards_.empty()) wlr_seat_set_keyboard(input.server_.seat, input.keyboards_.front()->wlr);
		input.update_capabilities();
	}

	Input &input_;
	Listener modifiers_, key_, destroy_;
};

// ── idle ──────────────────────────────────────────────────────────────────

void Input::activity() {
	last_input_ms_ = now_ms();
	server_.protocols->activity(); // for other programs that wait for it
	if (std::exchange(idle_sent_, false) && idle_ms_) idle_timer_.set(idle_ms_);
}

// Input only stamps the time; the timer catches up when it fires.
void Input::on_idle_timer() {
	if (!idle_ms_) return;
	// A client showing a video keeps the screen awake.
	if (!server_.locked && !wl_list_empty(&idle_inhibit_->inhibitors)) last_input_ms_ = now_ms();
	const int64_t left = last_input_ms_ + idle_ms_ - now_ms();
	if (left > 0) {
		idle_timer_.set(left);
	} else {
		idle_sent_ = true;
		server_.flutter->invoke("idle");
	}
}

void Input::set_idle_timeout(int64_t ms) {
	idle_ms_ = ms;
	idle_sent_ = false;
	last_input_ms_ = now_ms();
	if (ms) idle_timer_.set(ms);
	else idle_timer_.stop();
}

// ── pointer ───────────────────────────────────────────────────────────────

void Input::release_clients() {
	if (grab_ == Grab::Client) {
		grab_ = Grab::None;
		grab_surface_ = nullptr;
		grab_destroy_.disconnect();
	}
	wlr_seat_pointer_clear_focus(server_.seat);
	wlr_seat_keyboard_clear_focus(server_.seat);
}

void Input::set_cursor(const char *name) {
	cursor_name_ = name;
	if (server_.seat->pointer_state.focused_surface) return; // client owns the image
	if (!*name) wlr_cursor_unset_image(cursor_);
	else wlr_cursor_set_xcursor(cursor_, cursor_theme_, name);
}

// Client surface under a layout point, honouring Sora's holes.
wlr_surface *Input::client_at(double lx, double ly, double *sx, double *sy) const {
	wlr_scene_node *node = nullptr;
	if (server_.lock->locked()) {
		node = wlr_scene_node_at(&server_.lock_tree->node, lx, ly, sx, sy);
		wlr_scene_surface *s = node && node->type == WLR_SCENE_NODE_BUFFER ? wlr_scene_surface_try_from_buffer(wlr_scene_buffer_from_node(node)) : nullptr;
		return s ? s->surface : nullptr;
	}
	if (server_.locked) return nullptr;
	for (wlr_scene_tree *above : {server_.layer_overlay_tree, server_.popups_tree, server_.layer_top_tree}) {
		if (!node && above->node.enabled) node = wlr_scene_node_at(&above->node, lx, ly, sx, sy);
	}
	if (!node && server_.flutter->alpha_at(lx, ly) == 0) {
		node = wlr_scene_node_at(&server_.clients_tree->node, lx, ly, sx, sy);
	}
	if (!node) {
		// No hole, but it may be a window that Sora draws.
		if (const Toplevel *t = server_.shell->drawn_at(lx, ly)) node = wlr_scene_node_at(&t->tree->node, lx, ly, sx, sy);
	}
	if (!node || node->type != WLR_SCENE_NODE_BUFFER) return nullptr;
	wlr_scene_surface *s = wlr_scene_surface_try_from_buffer(wlr_scene_buffer_from_node(node));
	return s ? s->surface : nullptr;
}

void Input::pointer_to_flutter() {
	if (!server_.seat->pointer_state.focused_surface) return;
	wlr_seat_pointer_clear_focus(server_.seat);
	set_cursor(cursor_name_);
}

// The client wants its window moved or resized: Sora carries on with the
// button that is held. Only for the window that was pressed.
void Input::hand_over(Toplevel &t, std::string_view method, std::string_view args) {
	if (grab_ != Grab::Client || !grab_surface_ || server_.shell->of(grab_surface_) != &t) return;
	grab_ = Grab::Flutter;
	grab_surface_ = nullptr;
	grab_destroy_.disconnect();
	handed_over_ = true;
	pointer_to_flutter();
	server_.flutter->invoke(method, args);
	flutter_buttons_ = kFlutterPointerButtonMousePrimary;
	server_.flutter->send_pointer(kDown, cursor_->x, cursor_->y, flutter_buttons_);
}

void Input::process_motion(uint32_t time) {
	const double x = cursor_->x, y = cursor_->y;
	if (server_.seat->drag) {
		// Drag-and-drop: the target is whatever client is below the icon.
		wlr_scene_node_set_position(&server_.drag_tree->node, int(x), int(y));
		double sx, sy;
		if (wlr_surface *surface = client_at(x, y, &sx, &sy)) {
			wlr_seat_pointer_notify_enter(server_.seat, surface, sx, sy);
			wlr_seat_pointer_notify_motion(server_.seat, time, sx, sy);
		} else {
			wlr_seat_pointer_notify_clear_focus(server_.seat);
		}
		return;
	}
	if (grab_ == Grab::Client && grab_surface_) {
		wlr_seat_pointer_notify_motion(server_.seat, time, x - grab_x_, y - grab_y_);
	} else if (grab_ == Grab::None) {
		double sx, sy;
		if (wlr_surface *surface = client_at(x, y, &sx, &sy)) {
			wlr_seat_pointer_notify_enter(server_.seat, surface, sx, sy);
			wlr_seat_pointer_notify_motion(server_.seat, time, sx, sy);
		} else {
			pointer_to_flutter();
		}
	}
	if (!server_.lock->locked()) server_.flutter->send_pointer(flutter_buttons_ ? kMove : kHover, x, y, flutter_buttons_);
}

// Later: callers are often in the middle of tearing a window down.
void Input::refresh_pointer() {
	refresh_timer_.set(1);
}

// Only for the clients: Flutter tracks its own widgets.
void Input::look_under_pointer() {
	if (grab_ != Grab::None || server_.seat->drag) return;
	double sx, sy;
	if (wlr_surface *surface = client_at(cursor_->x, cursor_->y, &sx, &sy)) wlr_seat_pointer_notify_enter(server_.seat, surface, sx, sy);
	else pointer_to_flutter();
}

void Input::load_cursor_theme() {
	wlr_xcursor_manager_load(cursor_theme_, float(server_.scale));
}

void Input::on_motion(wlr_pointer_motion_event *e) {
	activity();
	wlr_cursor_move(cursor_, &e->pointer->base, e->delta_x, e->delta_y);
	process_motion(e->time_msec);
}

void Input::on_motion_absolute(wlr_pointer_motion_absolute_event *e) {
	activity();
	wlr_cursor_warp_absolute(cursor_, &e->pointer->base, e->x, e->y);
	process_motion(e->time_msec);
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

void Input::on_button(wlr_pointer_button_event *e) {
	wlr_seat *seat = server_.seat;
	const double x = cursor_->x, y = cursor_->y;
	const bool pressed = e->state == WLR_BUTTON_PRESSED;
	activity();

	wlr_log(WLR_DEBUG, "klara: button %u %s at %.0f,%.0f (down %u, grab %d, alpha %d)", e->button,
		pressed ? "press" : "release", x, y, buttons_down_, int(grab_), server_.flutter->alpha_at(x, y));
	if (pressed && buttons_down_ == 0) {
		double sx, sy;
		wlr_surface *surface = client_at(x, y, &sx, &sy);
		if (!server_.covered()) server_.layers->clicked(surface);
		if (surface) {
			grab_ = Grab::Client;
			grab_surface_ = surface;
			grab_destroy_.connect(surface->events.destroy, [this] {
				grab_surface_ = nullptr;
				grab_destroy_.disconnect();
			});
			grab_x_ = x - sx;
			grab_y_ = y - sy;
			wlr_seat_pointer_notify_enter(seat, surface, sx, sy);
			if (const Toplevel *t = server_.shell->of(surface)) {
				server_.flutter->invoke("activate", JsonObject().add("id", t->id).text());
				server_.shell->focus(t->id); // Sora confirms with "focus"
			}
		} else {
			grab_ = Grab::Flutter;
			// A click beside a client's menu closes it.
			if (wlr_seat_pointer_has_grab(seat)) wlr_seat_pointer_end_grab(seat);
			pointer_to_flutter();
		}
	}
	if (pressed) buttons_down_++;
	else if (buttons_down_) buttons_down_--;

	if (grab_ == Grab::Client || seat->drag) {
		wlr_seat_pointer_notify_button(seat, e->time_msec, e->button, e->state);
	} else if (!server_.lock->locked() || flutter_buttons_) {
		// Nobody gets this one, but the seat counts the buttons that are down.
		if (handed_over_) wlr_seat_pointer_notify_button(seat, e->time_msec, e->button, e->state);
		const int64_t before = flutter_buttons_, bit = flutter_button(e->button);
		flutter_buttons_ = pressed ? before | bit : before & ~bit;
		const FlutterPointerPhase phase = !before && flutter_buttons_ ? kDown : before && !flutter_buttons_ ? kUp : kMove;
		server_.flutter->send_pointer(phase, x, y, flutter_buttons_);
	}
	if (buttons_down_ == 0) {
		handed_over_ = false;
		grab_ = Grab::None;
		grab_surface_ = nullptr;
		grab_destroy_.disconnect();
		process_motion(e->time_msec); // re-evaluate what is under the pointer
	}
}

void Input::on_axis(wlr_pointer_axis_event *e) {
	activity();
	double sx, sy;
	wlr_surface *surface = grab_ == Grab::Client ? grab_surface_
		: grab_ == Grab::Flutter ? nullptr : client_at(cursor_->x, cursor_->y, &sx, &sy);
	if (surface) {
		wlr_seat_pointer_notify_axis(server_.seat, e->time_msec, e->orientation, e->delta, e->delta_discrete, e->source);
		return;
	}
	if (server_.lock->locked()) return;
	const bool vertical = e->orientation == WLR_AXIS_ORIENTATION_VERTICAL;
	// wlroots reports ~15 per wheel notch; Flutter wants pixels.
	const double d = e->delta * 3.0;
	server_.flutter->send_pointer(flutter_buttons_ ? kMove : kHover, cursor_->x, cursor_->y, flutter_buttons_, vertical ? 0 : d, vertical ? d : 0);
}

void Input::on_pointer_frame() {
	wlr_seat_pointer_notify_frame(server_.seat);
}

void Input::on_request_cursor(wlr_seat_pointer_request_set_cursor_event *e) {
	if (server_.seat->pointer_state.focused_client == e->seat_client) {
		wlr_cursor_set_surface(cursor_, e->surface, e->hotspot_x, e->hotspot_y);
	}
}

void Input::on_request_selection(wlr_seat_request_set_selection_event *e) {
	wlr_seat_set_selection(server_.seat, e->source, e->serial);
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

static bool is_shell_shortcut(uint32_t mods, uint32_t key) {
	const bool ctrl = mods & WLR_MODIFIER_CTRL, shift = mods & WLR_MODIFIER_SHIFT;
	switch (key) {
	case KEY_F3: case KEY_F4:
		return true;
	case KEY_LEFT: case KEY_RIGHT: case KEY_UP: case KEY_DOWN:
		return ctrl;
	case KEY_Q: // lock, log out
		return (mods & WLR_MODIFIER_LOGO) && (ctrl || shift);
	case KEY_T: case KEY_D:
		return ctrl && shift;
	case KEY_MUTE: case KEY_VOLUMEDOWN: case KEY_VOLUMEUP: case KEY_MICMUTE:
	case KEY_BRIGHTNESSDOWN: case KEY_BRIGHTNESSUP: // belong to the desktop
		return true;
	default:
		return false;
	}
}

void Input::on_repeat() {
	if (!held_.keyboard || !rate_) return;
	server_.flutter->send_key(held_.keyboard->wlr, held_.key, true);
	repeat_timer_.set(1000 / rate_);
}

void Input::hold_key(Keyboard *k, uint32_t key) {
	held_ = {k, key};
	if (k && rate_) repeat_timer_.set(delay_);
	else repeat_timer_.stop();
}

void Input::on_key(Keyboard &k, const wlr_keyboard_key_event &e) {
	const bool pressed = e.state == WL_KEYBOARD_KEY_STATE_PRESSED;
	const uint32_t key = e.keycode, mods = wlr_keyboard_get_modifiers(k.wlr);
	activity();

	// Emergency exit: Ctrl+Alt+Backspace. Not while locked, when somebody
	// else could end the session and lose the owner's work.
	if (!server_.covered() && pressed && key == KEY_BACKSPACE && (mods & WLR_MODIFIER_CTRL) && (mods & WLR_MODIFIER_ALT)) {
		wl_display_terminate(server_.display);
		return;
	}

	wlr_seat_set_keyboard(server_.seat, k.wlr);
	const bool other_lock = server_.lock->locked();
	const bool client = (other_lock || !server_.locked) && server_.seat->keyboard_state.focused_surface;
	const auto to_input_method = [&] { return !server_.covered() && server_.ime->key(k.wlr, e.time_msec, key, e.state); };
	const auto to_client = [&] {
		if (client) wlr_seat_keyboard_notify_key(server_.seat, e.time_msec, key, e.state);
	};
	if (is_modifier(key)) {
		if (!other_lock) server_.flutter->send_key(k.wlr, key, pressed);
		if (!to_input_method()) to_client();
		return;
	}

	Target target = client ? Target::Client : other_lock ? Target::Nobody : Target::Flutter;
	const bool known = key < key_target_.size();
	if (!pressed) {
		if (known) target = key_target_[key]; // a release goes where its press went
	} else if (switch_vt(k.wlr, key)) {
		target = Target::Nobody;
	} else if (!other_lock && is_shell_shortcut(mods, key)) {
		target = Target::Flutter;
	} else if (target == Target::Client && to_input_method()) {
		target = Target::InputMethod;
	}
	if (pressed && known) key_target_[key] = target;

	if (target == Target::Flutter && !other_lock) server_.flutter->send_key(k.wlr, key, pressed);
	if (pressed) hold_key(target == Target::Flutter ? &k : nullptr, key);
	else if (key == held_.key) hold_key(nullptr, 0);
	if (target == Target::Client) to_client();
	else if (target == Target::InputMethod && !pressed) to_input_method();
}

// Ctrl+Alt+F1…F12: another terminal of the computer.
bool Input::switch_vt(wlr_keyboard *kb, uint32_t key) const {
	if (!server_.session || !kb->xkb_state) return false;
	const xkb_keysym_t *syms;
	const int n = xkb_state_key_get_syms(kb->xkb_state, key + 8, &syms);
	for (int i = 0; i < n; i++) {
		if (syms[i] < XKB_KEY_XF86Switch_VT_1 || syms[i] > XKB_KEY_XF86Switch_VT_12) continue;
		wlr_session_change_vt(server_.session, syms[i] - XKB_KEY_XF86Switch_VT_1 + 1);
		return true;
	}
	return false;
}

void Input::update_focus() {
	if (!server_.ime) return; // starting
	wlr_surface *want = nullptr;
	if (server_.lock->locked()) want = server_.lock->focus();
	else if (server_.locked) want = nullptr;
	else if (server_.layers->focus()) want = server_.layers->focus();
	else if (const Toplevel *t = server_.shell->by_id(server_.shell->focused()); t && t->mapped) want = t->surface;

	wlr_seat *seat = server_.seat;
	if (want != seat->keyboard_state.focused_surface) {
		const wlr_keyboard *kb = wlr_seat_get_keyboard(seat);
		if (!want) wlr_seat_keyboard_notify_clear_focus(seat);
		else if (kb) wlr_seat_keyboard_notify_enter(seat, want, kb->keycodes, kb->num_keycodes, &kb->modifiers);
		else wlr_seat_keyboard_notify_enter(seat, want, nullptr, 0, nullptr);
	}
	server_.ime->focus(want);
}

// ── layouts ───────────────────────────────────────────────────────────────

void Input::sync_group(const Keyboard *from, uint32_t group) {
	syncing_ = true;
	for (const auto &k : keyboards_) {
		const wlr_keyboard_modifiers m = k->wlr->modifiers;
		if (k.get() != from && !k->is_virtual && m.group != group) wlr_keyboard_notify_modifiers(k->wlr, m.depressed, m.latched, m.locked, group);
	}
	syncing_ = false;
}

void Input::group_changed(const Keyboard *from, uint32_t group) {
	if (group == group_) return;
	group_ = group;
	sync_group(from, group);
	server_.flutter->invoke("keyboardGroup", JsonObject().add("group", group).text());
}

void Input::tell_client_group() {
	if (wlr_keyboard *kb = wlr_seat_get_keyboard(server_.seat)) wlr_seat_keyboard_notify_modifiers(server_.seat, &kb->modifiers);
}

void Input::set_keyboard_group(uint32_t group) {
	for (const auto &k : keyboards_) {
		if (!k->is_virtual && k->wlr->keymap && group >= xkb_keymap_num_layouts(k->wlr->keymap)) return;
	}
	group_ = group;
	sync_group(nullptr, group);
	tell_client_group();
}

Input::Keymap Input::compile(const KeyboardConfig &config) {
	const auto or_null = [](const std::string &s) { return s.empty() ? nullptr : s.c_str(); };
	const xkb_rule_names names = {
		.rules = nullptr,
		.model = nullptr,
		.layout = or_null(config.layouts),
		// Empty is something else than unset: that takes it from the environment.
		.variant = config.layouts.empty() ? nullptr : config.variants.c_str(),
		.options = config.layouts.empty() ? nullptr : config.options.c_str(),
	};
	xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	xkb_keymap *keymap = xkb_keymap_new_from_names(context, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
	xkb_context_unref(context);
	return Keymap(keymap, xkb_keymap_unref);
}

const Input::Keymap &Input::keymap() {
	if (first_keymap_.valid()) keymap_ = first_keymap_.get();
	return keymap_;
}

xkb_keysym_t Input::latin_sym(xkb_keymap *keymap, uint32_t code, bool shift) {
	if (first_us_.valid()) us_ = first_us_.get();
	for (xkb_keymap *map : {keymap, us_.get()}) {
		if (!map) continue;
		for (xkb_layout_index_t i = 0; i < xkb_keymap_num_layouts_for_key(map, code); i++) {
			const xkb_keysym_t *syms;
			if (xkb_keymap_key_get_syms_by_level(map, code, i, shift ? 1 : 0, &syms) != 1) continue;
			const uint32_t c = xkb_keysym_to_utf32(syms[0]);
			if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) return syms[0];
		}
	}
	return XKB_KEY_NoSymbol;
}

void Input::apply_keymap(const KeyboardConfig &config, Keymap new_keymap) {
	keymap(); // the first one is not to come after this
	keymap_ = std::move(new_keymap);
	config_ = config;
	group_ = 0;
	hold_key(nullptr, 0);
	syncing_ = true;
	for (const auto &k : keyboards_) {
		if (!k->is_virtual) wlr_keyboard_set_keymap(k->wlr, keymap_.get());
	}
	syncing_ = false;
	sync_group(nullptr, 0);
	tell_client_group();
}

void Input::set_keyboard(const KeyboardConfig &config, int rate, int delay, std::function<void(bool, uint32_t)> done) {
	rate_ = std::clamp(rate, 0, 100);
	delay_ = std::clamp(delay, 100, 5000);
	for (const auto &k : keyboards_) {
		if (!k->is_virtual) wlr_keyboard_set_repeat_info(k->wlr, rate_, delay_);
	}
	if (!compiling_ && config == config_) return done(true, group_);
	compiling_++;
	// The thread takes one after the other, so the last one called wins.
	compiler_.post([this, config, done = std::move(done)] {
		auto made = std::make_shared<Keymap>(compile(config));
		server_.main->post([&server = server_, this, config, done, made] {
			if (!server.input) return; // stopped meanwhile
			compiling_--;
			// A new keymap forgets Caps Lock and held keys: only when it differs.
			const bool ok = config == config_ || *made;
			if (!ok) wlr_log(WLR_ERROR, "klara: no keymap for %s (%s)", config.layouts.c_str(), config.variants.c_str());
			else if (config != config_) apply_keymap(config, std::move(*made));
			done(ok, group_);
		});
	});
}

// ── devices ───────────────────────────────────────────────────────────────

void Input::add_keyboard(wlr_keyboard *wlr, bool is_virtual) {
	keyboards_.push_back(std::make_unique<Keyboard>(*this, wlr, is_virtual));
	if (!is_virtual || !wlr_seat_get_keyboard(server_.seat)) wlr_seat_set_keyboard(server_.seat, wlr);
	update_capabilities();
	update_focus();
}

void Input::on_new_input(wlr_input_device *device) {
	if (device->type == WLR_INPUT_DEVICE_KEYBOARD) {
		add_keyboard(wlr_keyboard_from_input_device(device), false);
	} else if (device->type == WLR_INPUT_DEVICE_POINTER) {
		wlr_cursor_attach_input_device(cursor_, device);
	}
}

void Input::update_capabilities() {
	uint32_t caps = WL_SEAT_CAPABILITY_POINTER;
	if (!keyboards_.empty()) caps |= WL_SEAT_CAPABILITY_KEYBOARD;
	wlr_seat_set_capabilities(server_.seat, caps);
}

Input::Input(Server &server)
	: server_(server),
	  cursor_(wlr_cursor_create()),
	  cursor_theme_(wlr_xcursor_manager_create(getenv("XCURSOR_THEME"), uint32_t(std::max(atoi(getenv("XCURSOR_SIZE") ? getenv("XCURSOR_SIZE") : ""), 0)) ?: 24)),
	  repeat_timer_(server.loop, [this] { on_repeat(); }),
	  idle_timer_(server.loop, [this] { on_idle_timer(); }),
	  refresh_timer_(server.loop, [this] { look_under_pointer(); }),
	  idle_inhibit_(wlr_idle_inhibit_v1_create(server.display)) {
	// Both will be needed; by then they are there.
	const auto soon = [this](const KeyboardConfig &config) {
		auto result = std::make_shared<std::promise<Keymap>>();
		compiler_.post([result, config] { result->set_value(compile(config)); });
		return result->get_future();
	};
	first_keymap_ = soon({});
	first_us_ = soon({"us", "", ""});

	wlr_cursor_attach_output_layout(cursor_, server.output_layout);
	load_cursor_theme();
	update_capabilities();
	motion_.connect<&Input::on_motion>(cursor_->events.motion, this);
	motion_absolute_.connect<&Input::on_motion_absolute>(cursor_->events.motion_absolute, this);
	button_.connect<&Input::on_button>(cursor_->events.button, this);
	axis_.connect<&Input::on_axis>(cursor_->events.axis, this);
	frame_.connect<&Input::on_pointer_frame>(cursor_->events.frame, this);
	new_input_.connect<&Input::on_new_input>(server.backend->events.new_input, this);
	request_cursor_.connect<&Input::on_request_cursor>(server.seat->events.request_set_cursor, this);
	request_selection_.connect<&Input::on_request_selection>(server.seat->events.request_set_selection, this);
}

Input::~Input() {
	for (Listener *l : {&motion_, &motion_absolute_, &button_, &axis_, &frame_}) l->disconnect();
	keyboards_.clear();
	wlr_xcursor_manager_destroy(cursor_theme_);
	wlr_cursor_destroy(cursor_);
}

} // namespace klara
