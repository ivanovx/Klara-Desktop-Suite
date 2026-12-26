// Owners for what wlroots and the event loop call back.
#pragma once

#include <unistd.h>

#include <algorithm>
#include <chrono>
#include <functional>
#include <memory>
#include <type_traits>
#include <utility>
#include <vector>

#include "wlr.h"

namespace klara {

// Calls a member function for a wl_signal, until it goes away:
//   Listener map_;
//   map_.connect<&Toplevel::on_map>(surface->events.map, this);
// The function may take what the signal brings, by its type, or nothing. It
// may destroy the object, and the listener with it.
class Listener {
 public:
	Listener() = default;
	Listener(const Listener &) = delete;
	Listener &operator=(const Listener &) = delete;
	~Listener() { disconnect(); }

	template <auto Method, typename T>
	void connect(wl_signal &signal, T *object) {
		disconnect();
		object_ = object;
		node_.notify = [](wl_listener *node, void *data) {
			// node_ comes first, so this is its Listener.
			call<Method>(static_cast<T *>(reinterpret_cast<Listener *>(node)->object_), data);
		};
		wl_signal_add(&signal, &node_);
		connected_ = true;
	}

	// The same with a function that takes the event as `Event *`, or nothing.
	template <typename Event = void, typename Fn>
	void connect(wl_signal &signal, Fn fn) {
		disconnect();
		fn_ = std::make_shared<std::function<void(void *)>>([fn = std::move(fn)](void *data) mutable {
			if constexpr (std::is_invocable_v<Fn &>) fn();
			else fn(static_cast<Event *>(data));
		});
		node_.notify = [](wl_listener *node, void *data) {
			const auto fn = reinterpret_cast<Listener *>(node)->fn_; // may end the listener
			(*fn)(data);
		};
		wl_signal_add(&signal, &node_);
		connected_ = true;
	}

	void disconnect() {
		if (connected_) wl_list_remove(&node_.link);
		connected_ = false;
	}

 private:
	template <typename T, typename Event>
	static Event event_of(void (T::*)(Event));

	template <auto Method, typename T>
	static void call(T *object, void *data) {
		if constexpr (std::is_invocable_v<decltype(Method), T *>) (object->*Method)();
		else (object->*Method)(static_cast<decltype(event_of(Method))>(data));
	}

	wl_listener node_ = {};
	void *object_ = nullptr;
	std::shared_ptr<std::function<void(void *)>> fn_;
	bool connected_ = false;
};

// Runs a function once, some time after each `set`.
class Timer {
 public:
	Timer(wl_event_loop *loop, std::function<void()> run)
		: run_(std::move(run)), source_(wl_event_loop_add_timer(loop, [](void *self) {
			const auto run = static_cast<Timer *>(self)->run_; // may end the timer
			run();
			return 0;
		}, this)) {}
	Timer(const Timer &) = delete;
	Timer &operator=(const Timer &) = delete;
	~Timer() { wl_event_source_remove(source_); }

	void set(int64_t ms) { wl_event_source_timer_update(source_, int(std::clamp<int64_t>(ms, 1, INT32_MAX))); }
	void stop() { wl_event_source_timer_update(source_, 0); }

 private:
	std::function<void()> run_;
	wl_event_source *source_;
};

// An open file descriptor.
class Fd {
 public:
	explicit Fd(int fd = -1) : fd_(fd) {}
	Fd(Fd &&o) noexcept : fd_(std::exchange(o.fd_, -1)) {}
	Fd &operator=(Fd &&o) noexcept {
		std::swap(fd_, o.fd_);
		return *this;
	}
	~Fd() {
		if (fd_ >= 0) close(fd_);
	}
	int get() const { return fd_; }

 private:
	int fd_;
};

inline int64_t now_ms() {
	return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

// Destroys one of the owned objects.
template <typename T>
void erase_owned(std::vector<std::unique_ptr<T>> &all, const T *one) {
	const auto it = std::find_if(all.begin(), all.end(), [&](const auto &p) { return p.get() == one; });
	if (it == all.end()) return;
	const std::unique_ptr<T> last = std::move(*it); // destroyed when the list is in order again
	all.erase(it);
}

} // namespace klara
