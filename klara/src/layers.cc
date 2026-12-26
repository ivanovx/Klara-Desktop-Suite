#include "layers.h"

#include "flutter.h"
#include "input.h"
#include "json.h"
#include "outputs.h"
#include "server.h"
#include "shell.h"

namespace klara {

class LayerShell::Layer {
 public:
	Layer(LayerShell &shell, wlr_layer_surface_v1 *wlr)
		: wlr(wlr), scene(wlr_scene_layer_surface_v1_create(tree_for(shell.server_, wlr->pending.layer), wlr)),
		  popups(wlr_scene_tree_create(shell.server_.popups_tree)), shell_(shell) {
		map_.connect<&LayerShell::changed>(wlr->surface->events.map, &shell);
		unmap_.connect<&LayerShell::changed>(wlr->surface->events.unmap, &shell);
		commit_.connect<&Layer::on_commit>(wlr->surface->events.commit, this);
		new_popup_.connect<&Layer::on_new_popup>(wlr->events.new_popup, this);
		destroy_.connect<&Layer::on_destroy>(wlr->events.destroy, this);
	}
	~Layer() { wlr_scene_node_destroy(&popups->node); }

	wlr_layer_surface_v1 *const wlr;
	wlr_scene_layer_surface_v1 *const scene; // goes away with the surface
	wlr_scene_tree *const popups;            // in popups_tree, follows the surface

 private:
	static wlr_scene_tree *tree_for(const Server &s, zwlr_layer_shell_v1_layer layer) {
		return layer == ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY ? s.layer_overlay_tree : s.layer_top_tree;
	}

	void on_commit() {
		if (!wlr->initialized) return;
		const uint32_t what = wlr->current.committed;
		if (what & WLR_LAYER_SURFACE_V1_STATE_LAYER) wlr_scene_node_reparent(&scene->tree->node, tree_for(shell_.server_, wlr->current.layer));
		if (wlr->initial_commit || what) shell_.changed();
	}

	void on_new_popup(wlr_xdg_popup *popup) { shell_.server_.shell->add_popup(popup, popups); }

	void on_destroy() {
		LayerShell &shell = shell_;
		const wlr_surface *surface = wlr->surface;
		erase_owned(shell.layers_, this);
		if (shell.focus_ == surface) shell.set_focus(shell.exclusive());
		shell.arrange();
	}

	LayerShell &shell_;
	Listener map_, unmap_, commit_, new_popup_, destroy_;
};

LayerShell::LayerShell(Server &server) : server_(server) {
	new_surface_.connect<&LayerShell::on_new_surface>(wlr_layer_shell_v1_create(server.display, 4)->events.new_surface, this);
}

LayerShell::~LayerShell() = default;

void LayerShell::on_new_surface(wlr_layer_surface_v1 *w) {
	if (!w->output) w->output = server_.outputs->primary();
	if (!w->output || w->pending.layer < ZWLR_LAYER_SHELL_V1_LAYER_TOP) {
		wlr_log(WLR_INFO, "klara: refusing layer surface '%s': Sora draws the background itself", w->namespace_ ? w->namespace_ : "");
		wlr_layer_surface_v1_destroy(w);
		return;
	}
	layers_.push_back(std::make_unique<Layer>(*this, w));
}

void LayerShell::changed() {
	arrange();
	wlr_surface *want = exclusive();
	// Keep an on-demand surface focused while it still wants the keyboard.
	for (const auto &l : layers_) {
		if (!want && l->wlr->surface == focus_ && focus_->mapped &&
				l->wlr->current.keyboard_interactive != ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE) {
			want = focus_;
		}
	}
	set_focus(want);
	server_.input->refresh_pointer();
}

void LayerShell::arrange() {
	const wlr_box full = {.x = 0, .y = 0, .width = server_.width, .height = server_.height};
	const wlr_box area = work_.width > 0 && work_.height > 0 ? work_ : full;
	wlr_box usable = area;
	// Exclusive surfaces first, then the ones that fill what is left.
	for (const bool exclusive : {true, false}) {
		for (const auto &l : layers_) {
			if (!l->wlr->initialized || (l->wlr->current.exclusive_zone > 0) != exclusive) continue;
			wlr_scene_layer_surface_v1_configure(l->scene, &full, &usable);
			int x, y;
			wlr_scene_node_coords(&l->scene->tree->node, &x, &y);
			wlr_scene_node_set_position(&l->popups->node, x, y);
		}
	}

	const std::array now = {usable.x - area.x, usable.y - area.y, area.x + area.width - usable.x - usable.width,
		area.y + area.height - usable.y - usable.height};
	if (std::exchange(reserved_, now) == now) return;
	server_.flutter->invoke("reserved",
		JsonObject().add("left", now[0]).add("top", now[1]).add("right", now[2]).add("bottom", now[3]).text());
}

void LayerShell::set_work_area(const wlr_box &area, bool fullscreen) {
	work_ = area;
	fullscreen_ = fullscreen;
	arrange();
	server_.show_trees();
}

// Newest mapped surface that insists on the keyboard.
wlr_surface *LayerShell::exclusive() const {
	wlr_surface *found = nullptr;
	for (const auto &l : layers_) {
		if (l->wlr->surface->mapped && l->wlr->current.keyboard_interactive == ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE) {
			found = l->wlr->surface;
		}
	}
	return found;
}

void LayerShell::set_focus(wlr_surface *surface) {
	if (std::exchange(focus_, surface) != surface) server_.input->update_focus();
}

void LayerShell::clicked(wlr_surface *surface) {
	wlr_surface *want = exclusive();
	wlr_surface *root = surface ? Shell::root_of(surface) : nullptr;
	for (const auto &l : layers_) {
		if (!want && l->wlr->surface == root &&
				l->wlr->current.keyboard_interactive != ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE) {
			want = root;
		}
	}
	set_focus(want);
}

bool LayerShell::position(const wlr_surface *surface, int *x, int *y) const {
	for (const auto &l : layers_) {
		if (l->wlr->surface == surface) {
			wlr_scene_node_coords(&l->scene->tree->node, x, y);
			return true;
		}
	}
	return false;
}

} // namespace klara
