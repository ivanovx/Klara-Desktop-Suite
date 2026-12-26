// A wl_listener that calls a lambda and disconnects itself when destroyed.
#pragma once

#include <functional>
#include <memory>

#include <wayland-server-core.h>

namespace klara {

class Listener {
public:
	Listener() { raw_.self = this; }
	Listener(const Listener &) = delete;
	Listener &operator=(const Listener &) = delete;
	~Listener() { disconnect(); }

	// `fn` takes the event as `T *`, or nothing.
	template <class T = void, class F> void connect(wl_signal &signal, F fn) {
		disconnect();
		fn_ = std::make_shared<std::move_only_function<void(void *)>>([fn = std::move(fn)](void *data) mutable {
			if constexpr (std::is_invocable_v<F &>) fn();
			else fn(static_cast<T *>(data));
		});
		raw_.listener.notify = [](wl_listener *l, void *data) {
			// Keep the lambda alive: it may destroy this Listener.
			auto fn = reinterpret_cast<Raw *>(l)->self->fn_;
			(*fn)(data);
		};
		wl_signal_add(&signal, &raw_.listener);
		connected_ = true;
	}

	void disconnect() {
		if (connected_) wl_list_remove(&raw_.listener.link);
		connected_ = false;
	}

private:
	struct Raw {
		wl_listener listener; // first: the callback casts back
		Listener *self;
	} raw_{};
	std::shared_ptr<std::move_only_function<void(void *)>> fn_;
	bool connected_ = false;
};

} // namespace klara
