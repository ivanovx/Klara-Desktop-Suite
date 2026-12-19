// Threads of the bridge.
#pragma once

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

struct wl_event_loop;
struct wl_event_source;

namespace klara {

// A thread that runs what it is given, in order.
class TaskThread {
 public:
	// `setup` runs first on the new thread, `teardown` last.
	explicit TaskThread(const char *name, std::function<void()> setup = nullptr, std::function<void()> teardown = nullptr);
	~TaskThread(); // runs what was posted, then ends
	void post(std::function<void()> task);

 private:
	std::mutex mutex_;
	std::condition_variable wake_;
	std::deque<std::function<void()>> tasks_;
	bool stop_ = false;
	std::thread thread_;
};

// Splits work over the cores. The caller works along, so it is never slower
// than a loop by more than waking the others.
class WorkerPool {
 public:
	explicit WorkerPool(unsigned workers);
	~WorkerPool();
	// Calls fn(i) for 0 ≤ i < count, in any order, at the same time. May be
	// called from several threads at once.
	void run(size_t count, const std::function<void(size_t)> &fn);
	unsigned workers() const { return static_cast<unsigned>(threads_.size()); }

 private:
	struct Job {
		const std::function<void(size_t)> *fn;
		size_t count;
		std::atomic<size_t> next{0}, done{0};
		std::mutex mutex;
		std::condition_variable finished;
		void work();
	};
	std::mutex mutex_;
	std::condition_variable wake_;
	std::deque<std::shared_ptr<Job>> jobs_;
	bool stop_ = false;
	std::vector<std::thread> threads_;
};

// Runs things on the thread of a wl_event_loop.
class LoopQueue {
 public:
	explicit LoopQueue(wl_event_loop *loop);
	~LoopQueue(); // runs what is left
	void post(std::function<void()> task);
	void drain(); // does now what was posted; on that thread

 private:
	static int dispatch(int fd, uint32_t mask, void *data);
	int fd_;
	wl_event_source *source_;
	std::mutex mutex_;
	std::vector<std::function<void()>> tasks_;
};

// A thread with an event loop of its own, for many things that mostly wait.
class LoopThread {
 public:
	explicit LoopThread(const char *name);
	~LoopThread(); // runs what was posted, then ends
	void post(std::function<void()> task) { queue_->post(std::move(task)); }
	wl_event_loop *loop() const { return loop_; } // only to be used on the thread

 private:
	wl_event_loop *loop_;
	std::unique_ptr<LoopQueue> queue_;
	bool stop_ = false; // on the thread
	std::thread thread_;
};

} // namespace klara
