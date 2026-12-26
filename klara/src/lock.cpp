#include "lock.hpp"

#include "flutter.hpp"
#include "input.hpp"
#include "layers.hpp"
#include "outputs.hpp"

namespace klara {

SessionLock::SessionLock(Server &server) : s_(server) {
	const float black[4] = {0, 0, 0, 1};
	wlr_scene_rect_create(s_.lock_tree, 16384, 16384, black);
	wlr_scene_node_set_enabled(&s_.lock_tree->node, false);
	auto *manager = wlr_session_lock_manager_v1_create(s_.display);
	new_lock_.connect<wlr_session_lock_v1>(manager->events.new_lock, [this](auto *lock) {
		if (active_) wlr_session_lock_v1_destroy(lock); // one locker at a time
		else begin(lock);
	});
}

void SessionLock::begin(wlr_session_lock_v1 *lock) {
	active_ = lock;
	new_surface_.connect<wlr_session_lock_surface_v1>(lock->events.new_surface, [this](auto *w) { add(w); });
	unlock_.connect(lock->events.unlock, [this] {
		release();
		set_locked(false);
		info("session unlocked");
	});
	destroy_.connect(lock->events.destroy, [this] {
		release();
		error("the locker went away without unlocking; staying locked");
	});
	set_locked(true);
	confirm_task_ = confirm();
	confirm_task_.start();
	info("session locked");
}

// "locked" may be sent only once no unlocked frame is on screen.
Task<> SessionLock::confirm() {
	if (auto *output = s_.outputs->primary(); output && output->enabled) {
		wlr_output_schedule_frame(output);
		co_await s_.outputs->frame_shown.wait_for(500ms);
	}
	wlr_session_lock_v1_send_locked(active_);
}

void SessionLock::release() {
	confirm_task_.cancel();
	new_surface_.disconnect();
	unlock_.disconnect();
	destroy_.disconnect();
	active_ = nullptr;
}

void SessionLock::set_locked(bool on) {
	locked_ = on;
	for (auto *node : {&s_.clients_tree->node, &s_.flutter_node->node, &s_.layer_top_tree->node, &s_.popups_tree->node,
			 &s_.layer_overlay_tree->node, &s_.drag_tree->node})
		wlr_scene_node_set_enabled(node, !on);
	wlr_scene_node_set_enabled(&s_.lock_tree->node, on);
	s_.layers->arrange(); // restores the fullscreen state of the top layer
	s_.input->update_focus();
	s_.input->refresh_pointer();
	s_.flutter->invoke("locked", Json::object({{"locked", on}}));
}

void SessionLock::add(wlr_session_lock_surface_v1 *w) {
	auto &surface = surfaces_.emplace_back();
	surface.wlr = w;
	surface.map.connect(w->surface->events.map, [this] {
		s_.input->update_focus();
		s_.input->refresh_pointer();
	});
	surface.destroy.connect(w->events.destroy, [this, &surface] {
		surfaces_.remove_if([&](Surface &o) { return &o == &surface; });
		s_.input->update_focus();
	});
	auto *tree = wlr_scene_subsurface_tree_create(s_.lock_tree, w->surface);
	// Mirrored screens show the same scene; only the primary's surface counts.
	if (w->output != s_.outputs->primary()) wlr_scene_node_set_enabled(&tree->node, false);
	wlr_session_lock_surface_v1_configure(w, static_cast<uint32_t>(s_.width), static_cast<uint32_t>(s_.height));
}

wlr_surface *SessionLock::focus() const {
	wlr_surface *any = nullptr;
	for (auto &o : surfaces_) {
		if (!o.wlr->surface->mapped) continue;
		if (o.wlr->output == s_.outputs->primary()) return o.wlr->surface;
		any = o.wlr->surface;
	}
	return any;
}

void SessionLock::resize() {
	for (auto &o : surfaces_)
		wlr_session_lock_surface_v1_configure(o.wlr, static_cast<uint32_t>(s_.width), static_cast<uint32_t>(s_.height));
}

} // namespace klara
