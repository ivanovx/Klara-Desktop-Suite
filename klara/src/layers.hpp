// wlr-layer-shell: panels, launchers, OSDs and notification daemons.
//
// "top" and "overlay" surfaces are drawn above Sora, inside the area Sora
// leaves between Pane and Dock. Room taken by exclusive zones is reported
// back ("reserved") so zoomed windows avoid it. "background" and "bottom"
// are refused: they would be hidden behind Sora's own opaque wallpaper.
#pragma once

#include <array>
#include <list>

#include "server.hpp"

namespace klara {

class LayerShell {
public:
	explicit LayerShell(Server &server);

	void arrange();
	void set_work_area(wlr_box area, bool fullscreen);
	// Surface that holds the keyboard, or null.
	wlr_surface *focus() const { return focus_; }
	// A click on `surface` (null: elsewhere) may move the keyboard.
	void clicked(wlr_surface *surface);

private:
	struct Layer {
		wlr_layer_surface_v1 *wlr;
		wlr_scene_layer_surface_v1 *scene;
		wlr_scene_tree *popups; // in popups_tree, follows the surface
		Listener map, unmap, commit, destroy, new_popup;
	};

	void add(wlr_layer_surface_v1 *wlr);
	void remove(Layer *layer);
	void changed();
	wlr_surface *exclusive() const;
	void set_focus(wlr_surface *surface);

	Server &s_;
	std::list<Layer> layers_; // oldest first
	wlr_box work_{};
	bool fullscreen_ = false;
	std::array<int, 4> reserved_{}; // left, top, right, bottom, as last sent
	wlr_surface *focus_ = nullptr;
	Listener new_surface_;
};

} // namespace klara
