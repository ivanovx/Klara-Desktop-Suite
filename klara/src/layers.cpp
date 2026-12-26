#include "layers.hpp"

#include "flutter.hpp"
#include "input.hpp"
#include "lock.hpp"
#include "outputs.hpp"
#include "shell.hpp"

namespace klara {

LayerShell::LayerShell(Server &server) : s_(server) {
	auto *shell = wlr_layer_shell_v1_create(s_.display, 4);
	new_surface_.connect<wlr_layer_surface_v1>(shell->events.new_surface, [this](auto *w) { add(w); });
}

void LayerShell::add(wlr_layer_surface_v1 *w) {
	if (!w->output) w->output = s_.outputs->primary();
	if (!w->output || w->pending.layer < ZWLR_LAYER_SHELL_V1_LAYER_TOP) {
		info("refusing layer surface '{}': Sora draws the background itself", w->namespace_ ? w->namespace_ : "");
		wlr_layer_surface_v1_destroy(w);
		return;
	}
	auto tree_for = [this](zwlr_layer_shell_v1_layer l) {
		return l == ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY ? s_.layer_overlay_tree : s_.layer_top_tree;
	};
	auto &y = layers_.emplace_back();
	y.wlr = w;
	y.scene = wlr_scene_layer_surface_v1_create(tree_for(w->pending.layer), w);
	y.popups = wlr_scene_tree_create(s_.popups_tree);
	w->surface->data = y.popups;
	y.map.connect(w->surface->events.map, [this] { changed(); });
	y.unmap.connect(w->surface->events.unmap, [this] { changed(); });
	y.commit.connect(w->surface->events.commit, [this, &y, tree_for] {
		if (!y.wlr->initialized) return;
		uint32_t what = y.wlr->current.committed;
		if (what & WLR_LAYER_SURFACE_V1_STATE_LAYER)
			wlr_scene_node_reparent(&y.scene->tree->node, tree_for(y.wlr->current.layer));
		if (y.wlr->initial_commit || what) changed();
	});
	y.new_popup.connect<wlr_xdg_popup>(w->events.new_popup, [this](auto *p) { s_.shell->add_popup(p); });
	y.destroy.connect(w->events.destroy, [this, &y] { remove(&y); });
}

void LayerShell::remove(Layer *layer) {
	auto *surface = layer->wlr->surface;
	surface->data = nullptr;
	wlr_scene_node_destroy(&layer->popups->node);
	layers_.remove_if([&](Layer &o) { return &o == layer; });
	if (focus_ == surface) set_focus(exclusive());
	arrange();
}

void LayerShell::changed() {
	arrange();
	auto *want = exclusive();
	// Keep an on-demand surface focused while it still wants the keyboard.
	for (auto &y : layers_)
		if (!want && y.wlr->surface == focus_ && focus_->mapped &&
				y.wlr->current.keyboard_interactive != ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE)
			want = focus_;
	set_focus(want);
	s_.input->refresh_pointer();
}

void LayerShell::arrange() {
	wlr_box full{0, 0, s_.width, s_.height};
	wlr_box area = work_.width > 0 && work_.height > 0 ? work_ : full;
	wlr_box usable = area;
	// Exclusive surfaces first, then the ones that fill what is left.
	for (bool exclusive : {true, false}) {
		for (auto &y : layers_) {
			if (!y.wlr->initialized || (y.wlr->current.exclusive_zone > 0) != exclusive) continue;
			wlr_scene_layer_surface_v1_configure(y.scene, &full, &usable);
			int x, top;
			wlr_scene_node_coords(&y.scene->tree->node, &x, &top);
			wlr_scene_node_set_position(&y.popups->node, x, top);
		}
	}
	if (!s_.lock || !s_.lock->locked()) wlr_scene_node_set_enabled(&s_.layer_top_tree->node, !fullscreen_);

	std::array now{usable.x - area.x, usable.y - area.y, area.x + area.width - usable.x - usable.width,
		area.y + area.height - usable.y - usable.height};
	if (std::exchange(reserved_, now) == now) return;
	s_.flutter->invoke("reserved", Json::object({{"left", now[0]}, {"top", now[1]}, {"right", now[2]}, {"bottom", now[3]}}));
}

void LayerShell::set_work_area(wlr_box area, bool fullscreen) {
	work_ = area;
	fullscreen_ = fullscreen;
	arrange();
}

// Newest mapped surface that insists on the keyboard.
wlr_surface *LayerShell::exclusive() const {
	wlr_surface *found = nullptr;
	for (auto &y : layers_)
		if (y.wlr->surface->mapped &&
				y.wlr->current.keyboard_interactive == ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE)
			found = y.wlr->surface;
	return found;
}

void LayerShell::set_focus(wlr_surface *surface) {
	if (std::exchange(focus_, surface) != surface) s_.input->update_focus();
}

void LayerShell::clicked(wlr_surface *surface) {
	auto *want = exclusive();
	auto *root = surface ? wlr_surface_get_root_surface(surface) : nullptr;
	for (auto &y : layers_)
		if (!want && y.wlr->surface == root &&
				y.wlr->current.keyboard_interactive != ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE)
			want = root;
	set_focus(want);
}

} // namespace klara
