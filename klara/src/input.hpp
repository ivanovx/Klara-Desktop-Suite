// Pointer and keyboard routing between Sora and Wayland clients.
//
// Pointer: a client gets the pointer only where Sora's frame is fully
// transparent (a "hole" Sora left for the client's content), over a client
// popup or a layer-shell surface. Everything else — Pane, Dock, menus,
// window chrome — goes to Flutter. A button press grabs the pointer for
// whoever got it until all buttons are released. Flutter always receives
// hover/motion so its hover state follows the pointer.
//
// Keyboard: Sora decides the focus ("focus" call), unless a lock or layer
// surface takes the keyboard. Shell shortcuts (Ctrl+arrows, F3,
// Ctrl+Shift+T/D) always go to Sora. Modifier keys go to both, so neither
// side sees a modifier stuck down. Super+Space switches the layout.
//
// While locked only the lock surface gets any input.
#pragma once

#include <array>
#include <list>

#include "server.hpp"

namespace klara {

struct KeymapUnref {
	void operator()(xkb_keymap *k) const { xkb_keymap_unref(k); }
};

class Input {
public:
	explicit Input(Server &server);
	~Input();

	wlr_seat *seat() const { return seat_; }
	wlr_cursor *cursor() const { return cursor_; }
	wlr_xcursor_manager *cursor_theme() const { return theme_; }

	void set_cursor(const char *name); // the cursor Sora wants
	void load_cursor_theme();          // after a scale change
	void add_keyboard(wlr_keyboard *kb, bool is_virtual);
	void update_focus();    // give the keyboard to whoever should have it
	void refresh_pointer(); // something under a resting pointer changed

	// "us,bg" / ",phonetic" / "grp:…"; empty = the system's setting.
	bool set_keymap(std::string layout, std::string variant, std::string options);
	void set_layout(uint32_t index);
	void next_layout();
	void send_layouts();

private:
	enum class Grab { none, flutter, client };
	enum class Target : uint8_t { client, flutter, ime, nobody };
	struct Keyboard {
		wlr_keyboard *wlr;
		bool is_virtual; // brings its own keymap
		Listener key, modifiers, destroy;
	};
	struct Hit {
		wlr_surface *surface = nullptr;
		double x = 0, y = 0;
	};

	Hit client_at(double x, double y) const;
	void motion(uint32_t time);
	void button(const wlr_pointer_button_event &ev);
	void axis(const wlr_pointer_axis_event &ev);
	void key(Keyboard &k, const wlr_keyboard_key_event &ev);
	bool switch_vt(wlr_keyboard *kb, uint32_t key);
	void leave_client();
	void update_capabilities();
	Task<> refresh();

	Server &s_;
	wlr_seat *seat_;
	wlr_cursor *cursor_;
	wlr_xcursor_manager *theme_;
	const char *cursor_name_ = "default";
	Listener motion_, motion_absolute_, button_, axis_, frame_, new_input_, request_cursor_, request_selection_;
	Task<> refresh_task_;

	Grab grab_ = Grab::none;
	Hit grabbed_; // surface and its origin, in layout coordinates
	Listener grabbed_destroy_;
	uint32_t buttons_down_ = 0;
	int64_t flutter_buttons_ = 0;

	std::list<Keyboard> keyboards_;
	std::array<Target, KEY_MAX + 1> key_target_{};
	std::unique_ptr<xkb_keymap, KeymapUnref> keymap_; // of every real keyboard
	std::string layout_names_;
	uint32_t layout_ = 0;
};

} // namespace klara
