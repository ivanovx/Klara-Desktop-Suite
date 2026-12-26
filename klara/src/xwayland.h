// X11 apps through Xwayland. A normal X11 window becomes a Toplevel like any
// xdg window; override-redirect ones (menus, tooltips) are shown where they
// ask, in the popup layer. Without Xwayland support this does nothing.
#pragma once

#include "wayland.h"

namespace klara {

struct Server;

class XWayland {
 public:
	explicit XWayland(Server &server);
	~XWayland();
	void start();
	void stop();

 private:
	Server &s_;
	wlr_xwayland *wlr_ = nullptr;
	Listener ready_, new_surface_;
};

} // namespace klara
