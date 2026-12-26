// Pointer and keyboard routing between Sora and Wayland clients.
//
// Pointer: a client gets the pointer only where Sora's frame is fully
// transparent (a "hole" Sora left for the client's content), where Sora says
// that it draws the client, over a client popup, or over a panel of another
// program (layer-shell). Everything else — Pane,
// Dock, menus, window chrome — goes to Flutter. A button press grabs the
// pointer for whoever got it until all buttons are released. Flutter always
// receives hover/motion so its hover state follows the pointer.
//
// Keyboard: Sora decides the focus ("focus" call), unless a panel or another
// lock screen takes the keyboard. What goes to a client goes through the input
// method first, if there is one. Shell shortcuts
// (Ctrl+arrows, F3, F4, Super+Ctrl/Shift+Q, Ctrl+Shift+T/D) always go to Sora.
// Modifier keys go to both, so neither side sees a modifier stuck down.
//
// Layouts are compiled on a thread of their own: that takes many milliseconds,
// in which the pointer would stand still.
#pragma once

#include <linux/input-event-codes.h>

#include <array>
#include <cstdint>
#include <functional>
#include <future>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

#include "threads.h"
#include "wayland.h"

namespace klara {

struct Server;
class Toplevel;

// RMLVO names; empty = from the environment, else "us".
struct KeyboardConfig {
	std::string layouts, variants, options;
	bool operator==(const KeyboardConfig &) const = default;
};

class Input {
 public:
	explicit Input(Server &server);
	~Input();

	void set_idle_timeout(int64_t ms); // 0 = never tell
	// Takes pointer and keyboard away from clients.
	void release_clients();
	// Gives a drag that began on a client to Sora, after telling it why.
	void hand_over(Toplevel &t, std::string_view method, std::string_view args);
	void set_cursor(const char *name); // lasting; "" = none
	void load_cursor_theme();          // after a change of the scale
	void update_focus();    // gives the keyboard to whoever should have it
	void refresh_pointer(); // soon: something under a resting pointer changed
	void add_keyboard(wlr_keyboard *wlr, bool is_virtual);

	wlr_cursor *cursor() const { return cursor_; }
	wlr_xcursor_manager *cursor_theme() const { return cursor_theme_; }
	wlr_idle_inhibit_manager_v1 *idle_inhibit() const { return idle_inhibit_; }

	// Layouts and repeat (per second, ms before the first) for all keyboards,
	// now and later. `done` runs on the main thread; not ok and no change when
	// xkb does not know such a layout.
	void set_keyboard(const KeyboardConfig &config, int rate, int delay, std::function<void(bool ok, uint32_t group)> done);
	void set_keyboard_group(uint32_t group);

	// Shortcuts are named by Latin letters: with Cyrillic or Greek active, ⌘C
	// is still the key that has a C. Looked up in the other layouts, else in
	// "us".
	xkb_keysym_t latin_sym(xkb_keymap *keymap, uint32_t code, bool shift);

 private:
	class Keyboard;
	// libxkbcommon counts references without atomics. A keymap is made on the
	// thread, handed over, and only used on the main one from then on.
	using Keymap = std::shared_ptr<xkb_keymap>;
	enum class Grab { None, Flutter, Client };

	static Keymap compile(const KeyboardConfig &config);
	const Keymap &keymap(); // in use; waits for the first

	void activity();
	void on_idle_timer();
	wlr_surface *client_at(double lx, double ly, double *sx, double *sy) const;
	void pointer_to_flutter();
	void process_motion(uint32_t time);
	void on_motion(wlr_pointer_motion_event *e);
	void on_motion_absolute(wlr_pointer_motion_absolute_event *e);
	void on_button(wlr_pointer_button_event *e);
	void on_axis(wlr_pointer_axis_event *e);
	void on_pointer_frame();
	void on_request_cursor(wlr_seat_pointer_request_set_cursor_event *e);
	void on_request_selection(wlr_seat_request_set_selection_event *e);
	void on_new_input(wlr_input_device *device);
	void update_capabilities();
	bool switch_vt(wlr_keyboard *kb, uint32_t key) const;
	void look_under_pointer();

	void on_key(Keyboard &k, const wlr_keyboard_key_event &e);
	void hold_key(Keyboard *k, uint32_t key);
	void on_repeat();
	void apply_keymap(const KeyboardConfig &config, Keymap keymap);
	void sync_group(const Keyboard *from, uint32_t group);
	void group_changed(const Keyboard *from, uint32_t group);
	void tell_client_group();

	Server &server_;
	wlr_cursor *cursor_;
	wlr_xcursor_manager *cursor_theme_;
	const char *cursor_name_ = "default"; // Sora asked for

	// Who owns the pointer while a button is held.
	Grab grab_ = Grab::None;
	wlr_surface *grab_surface_ = nullptr;
	Listener grab_destroy_;
	double grab_x_ = 0, grab_y_ = 0; // origin of that surface
	bool handed_over_ = false;       // the press went to a client, the rest to Sora
	uint32_t buttons_down_ = 0;
	int64_t flutter_buttons_ = 0;

	// All keyboards share one keymap and one layout of it: switching on one
	// switches the others.
	std::vector<std::unique_ptr<Keyboard>> keyboards_;
	KeyboardConfig config_;
	std::future<Keymap> first_keymap_, first_us_;
	Keymap keymap_, us_;
	int compiling_ = 0; // for set_keyboard
	uint32_t group_ = 0;
	bool syncing_ = false;
	int rate_ = 25, delay_ = 500;
	enum class Target : uint8_t { Client, Flutter, InputMethod, Nobody };
	std::array<Target, KEY_MAX + 1> key_target_ = {}; // of the last press

	// Key held down for Sora. Clients repeat keys themselves; Flutter expects
	// the platform to do it.
	struct {
		Keyboard *keyboard = nullptr;
		uint32_t key = 0;
	} held_;
	Timer repeat_timer_;

	// Sora is told once nobody touched anything for idle_ms_.
	int64_t idle_ms_ = 0, last_input_ms_ = 0;
	bool idle_sent_ = false;
	Timer idle_timer_;
	Timer refresh_timer_;
	wlr_idle_inhibit_manager_v1 *idle_inhibit_;

	Listener motion_, motion_absolute_, button_, axis_, frame_, new_input_, request_cursor_, request_selection_;
	TaskThread compiler_{"klara-keymaps"};
};

} // namespace klara
