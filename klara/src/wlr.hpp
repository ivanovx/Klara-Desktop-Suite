// All C headers in one place. wlroots is a C library whose headers use C++
// keywords as names and C99 "[static N]" parameters; the macros below adapt
// them. Everything that must not see the macros is included first.
#pragma once

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>

#include <drm_fourcc.h>
#include <libudev.h>
#include <linux/input-event-codes.h>
#include <pixman.h>
#include <wayland-server.h>
#include <xkbcommon/xkbcommon.h>
#ifdef KLARA_XWAYLAND
#include <xcb/xcb.h>
#include <xcb/xcb_ewmh.h>
#include <xcb/xcb_icccm.h>
#endif

extern "C" {
#define static
#define namespace namespace_
#define class class_
#define delete delete_
#include <wlr/backend.h>
#include <wlr/backend/session.h>
#include <wlr/interfaces/wlr_buffer.h>
#include <wlr/interfaces/wlr_keyboard.h>
#include <wlr/render/allocator.h>
#include <wlr/render/drm_format_set.h>
#include <wlr/render/pass.h>
#include <wlr/render/wlr_renderer.h>
#include <wlr/render/wlr_texture.h>
#include <wlr/types/wlr_buffer.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_cursor_shape_v1.h>
#include <wlr/types/wlr_data_control_v1.h>
#include <wlr/types/wlr_data_device.h>
#include <wlr/types/wlr_export_dmabuf_v1.h>
#include <wlr/types/wlr_fractional_scale_v1.h>
#include <wlr/types/wlr_gamma_control_v1.h>
#include <wlr/types/wlr_idle_inhibit_v1.h>
#include <wlr/types/wlr_idle_notify_v1.h>
#include <wlr/types/wlr_input_device.h>
#include <wlr/types/wlr_input_method_v2.h>
#include <wlr/types/wlr_keyboard.h>
#include <wlr/types/wlr_layer_shell_v1.h>
#include <wlr/types/wlr_output.h>
#include <wlr/types/wlr_output_layout.h>
#include <wlr/types/wlr_output_power_management_v1.h>
#include <wlr/types/wlr_pointer.h>
#include <wlr/types/wlr_presentation_time.h>
#include <wlr/types/wlr_primary_selection.h>
#include <wlr/types/wlr_primary_selection_v1.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/types/wlr_screencopy_v1.h>
#include <wlr/types/wlr_seat.h>
#include <wlr/types/wlr_security_context_v1.h>
#include <wlr/types/wlr_session_lock_v1.h>
#include <wlr/types/wlr_single_pixel_buffer_v1.h>
#include <wlr/types/wlr_subcompositor.h>
#include <wlr/types/wlr_text_input_v3.h>
#include <wlr/types/wlr_viewporter.h>
#include <wlr/types/wlr_virtual_keyboard_v1.h>
#include <wlr/types/wlr_virtual_pointer_v1.h>
#include <wlr/types/wlr_xcursor_manager.h>
#include <wlr/types/wlr_xdg_activation_v1.h>
#include <wlr/types/wlr_xdg_decoration_v1.h>
#include <wlr/types/wlr_xdg_foreign_registry.h>
#include <wlr/types/wlr_xdg_foreign_v1.h>
#include <wlr/types/wlr_xdg_foreign_v2.h>
#include <wlr/types/wlr_xdg_output_v1.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/util/log.h>
#ifdef KLARA_XWAYLAND
#include <wlr/xwayland.h>
#endif
#undef static
#undef namespace
#undef class
#undef delete
}

#include <format>
#include <string>

namespace klara {

template <class... A>
void log(wlr_log_importance level, std::format_string<A...> fmt, A &&...args) {
	_wlr_log(level, "[klara] %s", std::format(fmt, std::forward<A>(args)...).c_str());
}
template <class... A> void info(std::format_string<A...> f, A &&...a) { log(WLR_INFO, f, std::forward<A>(a)...); }
template <class... A> void error(std::format_string<A...> f, A &&...a) { log(WLR_ERROR, f, std::forward<A>(a)...); }
template <class... A> void debug(std::format_string<A...> f, A &&...a) { log(WLR_DEBUG, f, std::forward<A>(a)...); }

// wl_list as a range, via the link member: for (auto *k : list_of<&T::link>(head)).
template <auto Link> struct list_of;
template <class T, wl_list T::*Link> struct list_of<Link> {
	explicit list_of(wl_list &head) : head(&head) {}
	struct iterator {
		wl_list *pos, *next;
		T *operator*() const {
			alignas(T) static char probe[sizeof(T)];
			auto *base = reinterpret_cast<T *>(probe);
			auto offset = reinterpret_cast<char *>(&(base->*Link)) - probe;
			return reinterpret_cast<T *>(reinterpret_cast<char *>(pos) - offset);
		}
		iterator &operator++() { pos = next; next = pos->next; return *this; } // safe against removal
		bool operator!=(const iterator &o) const { return pos != o.pos; }
	};
	iterator begin() const { return {head->next, head->next->next}; }
	iterator end() const { return {head, head->next}; }
	wl_list *head;
};

} // namespace klara
