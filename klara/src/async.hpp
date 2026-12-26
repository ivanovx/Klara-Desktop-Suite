// Coroutines on the Wayland event loop. Everything runs on the main thread.
//
//   Task<> blink(EventLoop loop) {
//       for (;;) { toggle(); co_await loop.sleep(500ms); }
//   }
//
// A Task owns its coroutine. It is lazy: start() it, or co_await it from
// another coroutine. Destroying a Task cancels it: every awaitable here
// unregisters itself in its destructor, so nothing resumes a dead coroutine.
// A coroutine must not destroy its own Task.
#pragma once

#include <chrono>
#include <coroutine>
#include <exception>
#include <list>
#include <optional>
#include <utility>

#include <wayland-server-core.h>

namespace klara {

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
using Millis = std::chrono::milliseconds;

template <class T = void> class Task;

namespace detail {

struct PromiseBase {
	std::coroutine_handle<> continuation;

	struct Final {
		bool await_ready() noexcept { return false; }
		template <class P> std::coroutine_handle<> await_suspend(std::coroutine_handle<P> h) noexcept {
			auto next = h.promise().continuation;
			return next ? next : std::noop_coroutine();
		}
		void await_resume() noexcept {}
	};

	std::suspend_always initial_suspend() noexcept { return {}; }
	Final final_suspend() noexcept { return {}; }
	void unhandled_exception() noexcept { std::terminate(); }
};

template <class T> struct Promise : PromiseBase {
	std::optional<T> value;
	Task<T> get_return_object();
	void return_value(T v) { value = std::move(v); }
	T take() { return std::move(*value); }
};

template <> struct Promise<void> : PromiseBase {
	Task<void> get_return_object();
	void return_void() {}
	void take() {}
};

} // namespace detail

template <class T> class [[nodiscard]] Task {
public:
	using promise_type = detail::Promise<T>;
	using Handle = std::coroutine_handle<promise_type>;

	Task() = default;
	explicit Task(Handle h) : h_(h) {}
	Task(Task &&o) noexcept : h_(std::exchange(o.h_, {})) {}
	Task &operator=(Task &&o) noexcept {
		if (this != &o) {
			cancel();
			h_ = std::exchange(o.h_, {});
		}
		return *this;
	}
	~Task() { cancel(); }

	void start() { h_.resume(); }
	void cancel() {
		if (h_) std::exchange(h_, {}).destroy();
	}
	bool done() const { return !h_ || h_.done(); }

	auto operator co_await() && noexcept {
		struct Awaiter {
			Handle h;
			bool await_ready() noexcept { return false; }
			std::coroutine_handle<> await_suspend(std::coroutine_handle<> caller) noexcept {
				h.promise().continuation = caller;
				return h;
			}
			T await_resume() { return h.promise().take(); }
		};
		return Awaiter{h_};
	}

private:
	Handle h_;
};

namespace detail {
template <class T> Task<T> Promise<T>::get_return_object() {
	return Task<T>(std::coroutine_handle<Promise<T>>::from_promise(*this));
}
inline Task<void> Promise<void>::get_return_object() {
	return Task<void>(std::coroutine_handle<Promise<void>>::from_promise(*this));
}
} // namespace detail

// Runs detached tasks; whatever is unfinished is cancelled with the group.
class TaskGroup {
public:
	void spawn(Task<> task) {
		tasks_.remove_if([](const Task<> &t) { return t.done(); });
		tasks_.push_back(std::move(task));
		tasks_.back().start();
	}
	void cancel() { tasks_.clear(); }

private:
	std::list<Task<>> tasks_;
};

class Sleep {
public:
	Sleep(wl_event_loop *loop, Millis d) : loop_(loop), delay_(d) {}
	Sleep(const Sleep &) = delete;
	~Sleep() {
		if (source_) wl_event_source_remove(source_);
	}
	bool await_ready() const noexcept { return false; }
	void await_suspend(std::coroutine_handle<> h) {
		handle_ = h;
		source_ = wl_event_loop_add_timer(loop_, [](void *d) {
			static_cast<Sleep *>(d)->handle_.resume(); // *this is gone after this
			return 0;
		}, this);
		wl_event_source_timer_update(source_, delay_.count() < 1 ? 1 : static_cast<int>(delay_.count()));
	}
	void await_resume() const noexcept {}

private:
	wl_event_loop *loop_;
	Millis delay_;
	wl_event_source *source_ = nullptr;
	std::coroutine_handle<> handle_;
};

// Continues once the current event has been handled completely.
class Yield {
public:
	explicit Yield(wl_event_loop *loop) : loop_(loop) {}
	Yield(const Yield &) = delete;
	~Yield() {
		if (source_) wl_event_source_remove(source_);
	}
	bool await_ready() const noexcept { return false; }
	void await_suspend(std::coroutine_handle<> h) {
		handle_ = h;
		source_ = wl_event_loop_add_idle(loop_, [](void *d) {
			auto *self = static_cast<Yield *>(d);
			self->source_ = nullptr; // idle sources free themselves
			self->handle_.resume();
		}, this);
	}
	void await_resume() const noexcept {}

private:
	wl_event_loop *loop_;
	wl_event_source *source_ = nullptr;
	std::coroutine_handle<> handle_;
};

class EventLoop {
public:
	EventLoop(wl_event_loop *loop = nullptr) : loop_(loop) {}
	Sleep sleep(Millis d) const { return Sleep(loop_, d); }
	Yield yield() const { return Yield(loop_); }
	wl_event_loop *raw() const { return loop_; }

private:
	wl_event_loop *loop_;
};

// Something coroutines can wait for. notify() resumes all current waiters.
class Event {
public:
	explicit Event(EventLoop loop) : loop_(loop.raw()) { wl_list_init(&waiters_); }
	Event(const Event &) = delete;

	class Waiter {
	public:
		Waiter(Event &e, std::optional<Millis> timeout) : event_(e), timeout_(timeout) { wl_list_init(&node_.link); }
		Waiter(const Waiter &) = delete;
		~Waiter() {
			wl_list_remove(&node_.link);
			if (timer_) wl_event_source_remove(timer_);
		}
		bool await_ready() const noexcept { return false; }
		void await_suspend(std::coroutine_handle<> h) {
			handle_ = h;
			node_.self = this;
			wl_list_insert(event_.waiters_.prev, &node_.link);
			if (!timeout_) return;
			timer_ = wl_event_loop_add_timer(event_.loop_, [](void *d) {
				static_cast<Waiter *>(d)->handle_.resume();
				return 0;
			}, this);
			wl_event_source_timer_update(timer_, timeout_->count() < 1 ? 1 : static_cast<int>(timeout_->count()));
		}
		// False when the timeout came first.
		bool await_resume() const noexcept { return notified_; }

	private:
		friend class Event;
		struct Node {
			wl_list link; // first: notify() casts back
			Waiter *self;
		} node_{};
		Event &event_;
		std::optional<Millis> timeout_;
		wl_event_source *timer_ = nullptr;
		std::coroutine_handle<> handle_;
		bool notified_ = false;
	};

	Waiter wait() { return Waiter(*this, std::nullopt); }
	Waiter wait_for(Millis timeout) { return Waiter(*this, timeout); }

	void notify() {
		// A resumed coroutine may wait again or cancel others: detach first.
		wl_list ready;
		wl_list_init(&ready);
		wl_list_insert_list(&ready, &waiters_);
		wl_list_init(&waiters_);
		while (!wl_list_empty(&ready)) {
			auto *node = reinterpret_cast<Waiter::Node *>(ready.next);
			wl_list_remove(&node->link);
			wl_list_init(&node->link);
			node->self->notified_ = true;
			node->self->handle_.resume();
		}
	}

private:
	wl_event_loop *loop_;
	wl_list waiters_;
};

} // namespace klara
