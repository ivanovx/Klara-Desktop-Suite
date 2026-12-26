#include "protocols.h"

#include <algorithm>
#include <string_view>

#include "flutter.h"
#include "input.h"
#include "json.h"
#include "outputs.h"
#include "server.h"
#include "shell.h"

namespace klara {

Protocols::Protocols(Server &server) : s_(server) {
	auto *d = s_.display;
	auto *seat = s_.seat;

	security_ = wlr_security_context_manager_v1_create(d);
	wl_display_set_global_filter(d, [](const wl_client *c, const wl_global *g, void *self) {
		return static_cast<Protocols *>(self)->allowed(c, g);
	}, this);

	// Clipboard, primary selection (middle click), drag-and-drop.
	wlr_primary_selection_v1_device_manager_create(d);
	wlr_data_control_manager_v1_create(d);
	primary_.connect<wlr_seat_request_set_primary_selection_event>(seat->events.request_set_primary_selection,
		[seat](auto *ev) { wlr_seat_set_primary_selection(seat, ev->source, ev->serial); });
	request_drag_.connect<wlr_seat_request_start_drag_event>(seat->events.request_start_drag, [seat](auto *ev) {
		if (wlr_seat_validate_pointer_grab_serial(seat, ev->origin, ev->serial))
			wlr_seat_start_pointer_drag(seat, ev->drag, ev->serial);
		else if (ev->drag->source) wlr_data_source_destroy(ev->drag->source);
	});
	start_drag_.connect<wlr_drag>(seat->events.start_drag, [this](wlr_drag *drag) {
		if (drag->icon) wlr_scene_drag_icon_create(s_.drag_tree, drag->icon); // goes away with the drag
		auto *c = s_.input->cursor();
		wlr_scene_node_set_position(&s_.drag_tree->node, static_cast<int>(c->x), static_cast<int>(c->y));
	});

	activation_ = wlr_xdg_activation_v1_create(d);
	activate_.connect<wlr_xdg_activation_v1_request_activate_event>(activation_->events.request_activate, [this](auto *ev) {
		auto *t = s_.shell->of(ev->surface);
		if (!t || !t->mapped) return; // a new window gets focus when it maps
		// Focus only follows the user: the token must come from an input
		// event, or from Sora launching the app. Otherwise the Dock bounces.
		bool by_user = ev->token->seat || ev->token->data == this;
		s_.flutter->invoke(by_user ? "activate" : "attention", JsonObject().add("id", t->id).text());
	});

	idle_ = wlr_idle_notifier_v1_create(d);
	new_inhibitor_.connect<wlr_idle_inhibitor_v1>(s_.input->idle_inhibit()->events.new_inhibitor, [this](auto *i) {
		auto &l = inhibitors_.emplace_back();
		l.template connect<wlr_surface>(i->events.destroy, [this, i, &l](wlr_surface *) {
			update_inhibited(i);
			inhibitors_.remove_if([&](Listener &o) { return &o == &l; });
		});
		update_inhibited();
	});

	// Screens: capture (screenshots, sharing), power, night light.
	wlr_xdg_output_manager_v1_create(d, s_.output_layout);
	wlr_screencopy_manager_v1_create(d);
	wlr_export_dmabuf_manager_v1_create(d);
	auto *power = wlr_output_power_manager_v1_create(d);
	power_.connect<wlr_output_power_v1_set_mode_event>(power->events.set_mode, [](auto *ev) {
		bool on = ev->mode == ZWLR_OUTPUT_POWER_V1_MODE_ON;
		wlr_output_state state;
		wlr_output_state_init(&state);
		wlr_output_state_set_enabled(&state, on);
		wlr_output_commit_state(ev->output, &state);
		wlr_output_state_finish(&state);
		if (on) wlr_output_schedule_frame(ev->output);
	});
	auto *gamma = wlr_gamma_control_manager_v1_create(d);
	gamma_.connect<wlr_gamma_control_manager_v1_set_gamma_event>(gamma->events.set_gamma, [](auto *ev) {
		wlr_output_state state;
		wlr_output_state_init(&state);
		bool ok = wlr_gamma_control_v1_apply(ev->control, &state) && wlr_output_commit_state(ev->output, &state);
		wlr_output_state_finish(&state);
		if (!ok && ev->control) wlr_gamma_control_v1_send_failed_and_destroy(ev->control);
	});

	wlr_viewporter_create(d);
	wlr_fractional_scale_manager_v1_create(d, 1);
	wlr_single_pixel_buffer_manager_v1_create(d);
	if (auto *p = wlr_presentation_create(d, s_.backend)) wlr_scene_set_presentation(s_.scene, p);
	auto *foreign = wlr_xdg_foreign_registry_create(d);
	wlr_xdg_foreign_v1_create(d, foreign);
	wlr_xdg_foreign_v2_create(d, foreign);

	auto *shapes = wlr_cursor_shape_manager_v1_create(d, 1);
	shape_.connect<wlr_cursor_shape_manager_v1_request_set_shape_event>(shapes->events.request_set_shape, [this](auto *ev) {
		if (ev->device_type == WLR_CURSOR_SHAPE_MANAGER_V1_DEVICE_TYPE_POINTER &&
				s_.seat->pointer_state.focused_client == ev->seat_client)
			wlr_cursor_set_xcursor(s_.input->cursor(), s_.input->cursor_theme(), wlr_cursor_shape_v1_name(ev->shape));
	});
	auto *vk = wlr_virtual_keyboard_manager_v1_create(d);
	keyboard_.connect<wlr_virtual_keyboard_v1>(vk->events.new_virtual_keyboard,
		[this](auto *k) { s_.input->add_keyboard(&k->keyboard, true); });
	auto *vp = wlr_virtual_pointer_manager_v1_create(d);
	pointer_.connect<wlr_virtual_pointer_v1_new_pointer_event>(vp->events.new_virtual_pointer,
		[this](auto *ev) { wlr_cursor_attach_input_device(s_.input->cursor(), &ev->new_pointer->pointer.base); });
}

Protocols::~Protocols() { wl_display_set_global_filter(s_.display, nullptr, nullptr); }

// Apps in a security context (Flatpak) do not see the protocols that can
// record the screen, read the clipboard in the background, inject input or
// lock the session. They go through the desktop portals instead.
bool Protocols::allowed(const wl_client *client, const wl_global *global) const {
	if (!wlr_security_context_manager_v1_lookup_client(security_, const_cast<wl_client *>(client))) return true;
	static constexpr std::string_view denied[] = {
		"zwlr_screencopy_manager_v1", "zwlr_export_dmabuf_manager_v1", "zwlr_data_control_manager_v1",
		"zwp_virtual_keyboard_manager_v1", "zwlr_virtual_pointer_manager_v1", "zwp_input_method_manager_v2",
		"ext_session_lock_manager_v1", "zwlr_layer_shell_v1", "zwlr_gamma_control_manager_v1",
		"zwlr_output_power_manager_v1", "wp_security_context_manager_v1",
	};
	return std::ranges::find(denied, std::string_view(wl_global_get_interface(global)->name)) == std::ranges::end(denied);
}

void Protocols::activity() { wlr_idle_notifier_v1_notify_activity(idle_, s_.seat); }

void Protocols::update_inhibited(wlr_idle_inhibitor_v1 *leaving) {
	bool on = false;
	wlr_idle_inhibitor_v1 *i;
	wl_list_for_each(i, &s_.input->idle_inhibit()->inhibitors, link) on |= i != leaving;
	wlr_idle_notifier_v1_set_inhibited(idle_, on);
}

std::string Protocols::activation_token() {
	auto *token = wlr_xdg_activation_token_v1_create(activation_);
	if (!token) return "";
	token->data = this;
	return wlr_xdg_activation_token_v1_get_name(token);
}

} // namespace klara
