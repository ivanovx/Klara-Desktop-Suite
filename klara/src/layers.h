// wlr-layer-shell: panels, launchers, OSDs and notification daemons.
//
// "top" and "overlay" surfaces are drawn above Sora, inside the area Sora
// leaves between Pane and Dock. Room taken by exclusive zones is reported back
// ("reserved") so zoomed windows avoid it. "background" and "bottom" are
// refused: they would be hidden behind Sora's own opaque wallpaper.
#pragma once

#include <array>
#include <memory>
#include <vector>

#include "wayland.h"

namespace klara {

struct Server;

class LayerShell {
 public:
	explicit LayerShell(Server &server);
	~LayerShell();

	void arrange();
	void set_work_area(const wlr_box &area, bool fullscreen);
	bool fullscreen() const { return fullscreen_; }
	// Surface that holds the keyboard, or null.
	wlr_surface *focus() const { return focus_; }
	// A click on `surface` (null: elsewhere) may move the keyboard.
	void clicked(wlr_surface *surface);
	// Where the layer surface is on the screen. False if it is none.
	bool position(const wlr_surface *surface, int *x, int *y) const;

 private:
	class Layer;

	void on_new_surface(wlr_layer_surface_v1 *wlr);
	void changed();
	wlr_surface *exclusive() const;
	void set_focus(wlr_surface *surface);

	Server &server_;
	std::vector<std::unique_ptr<Layer>> layers_; // oldest first
	wlr_box work_ = {};
	bool fullscreen_ = false;
	std::array<int, 4> reserved_ = {}; // left, top, right, bottom, as last sent
	wlr_surface *focus_ = nullptr;
	Listener new_surface_;
};

} // namespace klara
