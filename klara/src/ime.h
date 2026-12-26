// Input methods (fcitx5, ibus, on-screen keyboards): relays between the
// focused client's text-input-v3 and the input-method-v2 client.
#pragma once

#include <list>

#include "wayland.h"

namespace klara {

struct Server;

class Ime {
 public:
	explicit Ime(Server &server);

	void focus(wlr_surface *surface);
	// True when the input method took the event.
	bool key(wlr_keyboard *kb, uint32_t time, uint32_t key, uint32_t state);
	bool modifiers(wlr_keyboard *kb);

 private:
	struct TextInput {
		wlr_text_input_v3 *wlr;
		Listener enable, commit, disable, destroy;
	};
	struct Popup {
		wlr_input_popup_surface_v2 *wlr;
		wlr_scene_tree *tree;
		Listener commit, destroy;
	};

	void add(wlr_text_input_v3 *input);
	void set_method(wlr_input_method_v2 *method);
	void add_popup(wlr_input_popup_surface_v2 *popup);
	TextInput *active();
	void send_state(TextInput &t);
	void commit_to_client();
	void deactivate();
	void place_popups();
	wlr_input_method_keyboard_grab_v2 *grab_for(wlr_keyboard *kb) const;

	Server &s_;
	std::list<TextInput> inputs_;
	std::list<Popup> popups_;
	wlr_input_method_v2 *method_ = nullptr;
	Listener new_input_, new_method_, commit_, grab_, popup_, destroy_;
};

} // namespace klara
