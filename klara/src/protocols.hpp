// Protocols that need little more than being switched on: clipboard and
// primary selection, drag-and-drop, activation, idle, screen capture,
// screen power, gamma, virtual input, fractional scale.
#pragma once

#include <list>

#include "server.hpp"

namespace klara {

class Protocols {
public:
	explicit Protocols(Server &server);
	~Protocols();
	void activity(); // the user did something
	std::string activation_token(); // for an app Sora is about to start

private:
	void update_inhibited(wlr_idle_inhibitor_v1 *leaving = nullptr);
	bool allowed(const wl_client *client, const wl_global *global) const;

	Server &s_;
	wlr_xdg_activation_v1 *activation_;
	wlr_idle_notifier_v1 *idle_;
	wlr_idle_inhibit_manager_v1 *inhibit_;
	wlr_security_context_manager_v1 *security_;
	std::list<Listener> inhibitors_;
	Listener primary_, request_drag_, start_drag_, activate_, new_inhibitor_, power_, gamma_, keyboard_, pointer_, shape_;
};

} // namespace klara
