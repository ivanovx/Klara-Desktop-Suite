// ext-session-lock-v1: a locker (swaylock, gtklock…) covers the screen.
// While locked every other layer is off and only the lock surface gets
// input. If the locker dies the screen stays locked (and black) until a new
// locker connects and unlocks.
#pragma once

#include <list>

#include "server.hpp"

namespace klara {

class SessionLock {
public:
	explicit SessionLock(Server &server);
	bool locked() const { return locked_; }
	wlr_surface *focus() const;
	void resize();

private:
	struct Surface {
		wlr_session_lock_surface_v1 *wlr;
		Listener map, destroy;
	};

	void begin(wlr_session_lock_v1 *lock);
	void add(wlr_session_lock_surface_v1 *surface);
	void release();
	void set_locked(bool on);
	Task<> confirm();

	Server &s_;
	bool locked_ = false;
	wlr_session_lock_v1 *active_ = nullptr; // null while locked: the locker died
	std::list<Surface> surfaces_;
	Task<> confirm_task_;
	Listener new_lock_, new_surface_, unlock_, destroy_;
};

} // namespace klara
