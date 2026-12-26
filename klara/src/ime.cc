#include "ime.h"

#include <algorithm>

#include "input.h"
#include "layers.h"
#include "server.h"
#include "shell.h"

namespace klara {

Ime::Ime(Server &server) : s_(server) {
	auto *inputs = wlr_text_input_manager_v3_create(s_.display);
	new_input_.connect<wlr_text_input_v3>(inputs->events.text_input, [this](auto *i) { add(i); });
	auto *methods = wlr_input_method_manager_v2_create(s_.display);
	new_method_.connect<wlr_input_method_v2>(methods->events.input_method, [this](auto *m) {
		if (method_) wlr_input_method_v2_send_unavailable(m);
		else set_method(m);
	});
}

// ── clients' text fields ──────────────────────────────────────────────────

void Ime::add(wlr_text_input_v3 *input) {
	auto &t = inputs_.emplace_back();
	t.wlr = input;
	t.enable.connect(input->events.enable, [this, &t] {
		if (!method_) return;
		wlr_input_method_v2_send_activate(method_);
		send_state(t);
	});
	t.commit.connect(input->events.commit, [this, &t] {
		if (t.wlr->current_enabled) send_state(t);
	});
	t.disable.connect(input->events.disable, [this] { deactivate(); });
	t.destroy.connect(input->events.destroy, [this, &t] {
		bool was_active = t.wlr->current_enabled;
		inputs_.remove_if([&](TextInput &o) { return &o == &t; });
		if (was_active) deactivate();
	});
	focus(s_.seat->keyboard_state.focused_surface);
}

Ime::TextInput *Ime::active() {
	for (auto &t : inputs_)
		if (t.wlr->focused_surface && t.wlr->current_enabled) return &t;
	return nullptr;
}

void Ime::focus(wlr_surface *surface) {
	for (auto &t : inputs_) {
		auto *w = t.wlr;
		if (w->focused_surface && (w->focused_surface != surface || !method_)) {
			if (w->current_enabled) deactivate();
			wlr_text_input_v3_send_leave(w);
		}
		if (surface && method_ && !w->focused_surface &&
				wl_resource_get_client(w->resource) == wl_resource_get_client(surface->resource))
			wlr_text_input_v3_send_enter(w, surface);
	}
}

void Ime::send_state(TextInput &t) {
	if (!method_) return;
	auto *w = t.wlr;
	auto &c = w->current;
	if (w->active_features & WLR_TEXT_INPUT_V3_FEATURE_SURROUNDING_TEXT)
		wlr_input_method_v2_send_surrounding_text(method_, c.surrounding.text ? c.surrounding.text : "",
			c.surrounding.cursor, c.surrounding.anchor);
	wlr_input_method_v2_send_text_change_cause(method_, c.text_change_cause);
	if (w->active_features & WLR_TEXT_INPUT_V3_FEATURE_CONTENT_TYPE)
		wlr_input_method_v2_send_content_type(method_, c.content_type.hint, c.content_type.purpose);
	wlr_input_method_v2_send_done(method_);
	place_popups();
}

void Ime::deactivate() {
	if (!method_ || !method_->active) return;
	wlr_input_method_v2_send_deactivate(method_);
	wlr_input_method_v2_send_done(method_);
	place_popups();
}

// ── the input method ──────────────────────────────────────────────────────

void Ime::set_method(wlr_input_method_v2 *m) {
	method_ = m;
	commit_.connect(m->events.commit, [this] { commit_to_client(); });
	grab_.connect<wlr_input_method_keyboard_grab_v2>(m->events.grab_keyboard, [this](auto *grab) {
		if (auto *kb = wlr_seat_get_keyboard(s_.seat)) wlr_input_method_keyboard_grab_v2_set_keyboard(grab, kb);
	});
	popup_.connect<wlr_input_popup_surface_v2>(m->events.new_popup_surface, [this](auto *p) { add_popup(p); });
	destroy_.connect(m->events.destroy, [this] {
		method_ = nullptr;
		commit_.disconnect();
		grab_.disconnect();
		popup_.disconnect();
		destroy_.disconnect();
		focus(nullptr);
	});
	focus(s_.seat->keyboard_state.focused_surface);
}

void Ime::commit_to_client() {
	auto *t = active();
	if (!t) return;
	auto &c = method_->current;
	if (c.preedit.text)
		wlr_text_input_v3_send_preedit_string(t->wlr, c.preedit.text, c.preedit.cursor_begin, c.preedit.cursor_end);
	if (c.commit_text) wlr_text_input_v3_send_commit_string(t->wlr, c.commit_text);
	if (c.delete_.before_length || c.delete_.after_length)
		wlr_text_input_v3_send_delete_surrounding_text(t->wlr, c.delete_.before_length, c.delete_.after_length);
	wlr_text_input_v3_send_done(t->wlr);
}

void Ime::add_popup(wlr_input_popup_surface_v2 *popup) {
	auto &p = popups_.emplace_back();
	p.wlr = popup;
	p.tree = wlr_scene_tree_create(s_.popups_tree);
	wlr_scene_subsurface_tree_create(p.tree, popup->surface);
	p.commit.connect(popup->surface->events.commit, [this] { place_popups(); });
	p.destroy.connect(popup->events.destroy, [this, &p] {
		wlr_scene_node_destroy(&p.tree->node);
		popups_.remove_if([&](Popup &o) { return &o == &p; });
	});
	place_popups();
}

// Candidate windows go below the text cursor, or above it at the bottom.
void Ime::place_popups() {
	auto *t = active();
	for (auto &p : popups_) {
		wlr_scene_node_set_enabled(&p.tree->node, t != nullptr);
		if (!t) continue;
		auto r = t->wlr->current.cursor_rectangle;
		int x = 0, y = 0;
		if (auto *top = s_.shell->of(t->wlr->focused_surface)) {
			const wlr_box geo = top->geometry(); // the cursor is given from the corner of the surface
			x = top->x - geo.x;
			y = top->y - geo.y;
		} else {
			s_.layers->position(t->wlr->focused_surface, &x, &y);
		}
		int w = p.wlr->surface->current.width, h = p.wlr->surface->current.height;
		int px = std::max(0, std::min(x + r.x, s_.width - w));
		int py = y + r.y + r.height;
		if (py + h > s_.height) py = std::max(0, y + r.y - h);
		wlr_scene_node_set_position(&p.tree->node, px, py);
		wlr_box rel{x + r.x - px, y + r.y - py, r.width, r.height};
		wlr_input_popup_surface_v2_send_text_input_rectangle(p.wlr, &rel);
	}
}

// Keys the input method types itself (virtual keyboard) must not loop back.
wlr_input_method_keyboard_grab_v2 *Ime::grab_for(wlr_keyboard *kb) const {
	if (!method_ || !method_->keyboard_grab) return nullptr;
	auto *vk = wlr_input_device_get_virtual_keyboard(&kb->base);
	if (vk && vk->resource &&
			wl_resource_get_client(vk->resource) == wl_resource_get_client(method_->keyboard_grab->resource))
		return nullptr;
	return method_->keyboard_grab;
}

bool Ime::key(wlr_keyboard *kb, uint32_t time, uint32_t key, uint32_t state) {
	auto *grab = grab_for(kb);
	if (!grab) return false;
	wlr_input_method_keyboard_grab_v2_set_keyboard(grab, kb);
	wlr_input_method_keyboard_grab_v2_send_key(grab, time, key, state);
	return true;
}

bool Ime::modifiers(wlr_keyboard *kb) {
	auto *grab = grab_for(kb);
	if (!grab) return false;
	wlr_input_method_keyboard_grab_v2_set_keyboard(grab, kb);
	wlr_input_method_keyboard_grab_v2_send_modifiers(grab, &kb->modifiers);
	return true;
}

} // namespace klara
