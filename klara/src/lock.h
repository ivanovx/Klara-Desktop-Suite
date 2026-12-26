// ext-session-lock-v1: another program (swaylock, gtklock…) locks the screen.
// Sora has a lock screen of its own ("lock" in shell.h); this is for those who
// prefer another. While locked every other layer is off and only the lock
// surface gets input. If the locker dies the screen stays locked (and black)
// until a new locker connects and unlocks.
#pragma once

#include <memory>
#include <vector>

#include "wayland.h"

namespace klara {

struct Server;

class SessionLock {
 public:
	explicit SessionLock(Server &server);
	~SessionLock();

	bool locked() const { return locked_; }
	wlr_surface *focus() const;
	void resize();
	void frame_shown(); // on the primary screen

 private:
	class Surface;

	void on_new_lock(wlr_session_lock_v1 *lock);
	void on_new_surface(wlr_session_lock_surface_v1 *surface);
	void on_unlock();
	void on_destroy();
	void release();
	void set_locked(bool on);

	Server &server_;
	bool locked_ = false;
	bool confirming_ = false;               // "locked" is not sent yet
	wlr_session_lock_v1 *active_ = nullptr; // null while locked: the locker died
	std::vector<std::unique_ptr<Surface>> surfaces_;
	Timer confirm_;
	Listener new_lock_, new_surface_, unlock_, destroy_;
};

} // namespace klara
