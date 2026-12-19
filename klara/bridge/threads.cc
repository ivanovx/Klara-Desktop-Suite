#include "threads.h"

#include <pthread.h>
#include <sys/eventfd.h>
#include <unistd.h>
#include <wayland-server-core.h>

namespace klara {

TaskThread::TaskThread(const char *name, std::function<void()> setup, std::function<void()> teardown)
	: thread_([this, name, setup = std::move(setup), teardown = std::move(teardown)] {
		pthread_setname_np(pthread_self(), name);
		if (setup) setup();
		std::unique_lock lock(mutex_);
		for (;;) {
			wake_.wait(lock, [this] { return stop_ || !tasks_.empty(); });
			if (tasks_.empty()) break;
			auto task = std::move(tasks_.front());
			tasks_.pop_front();
			lock.unlock();
			task();
			task = nullptr; // what it holds goes on this thread, unlocked
			lock.lock();
		}
		lock.unlock();
		if (teardown) teardown();
	}) {}

TaskThread::~TaskThread() {
	{
		std::lock_guard lock(mutex_);
		stop_ = true;
	}
	wake_.notify_one();
	thread_.join();
}

void TaskThread::post(std::function<void()> task) {
	{
		std::lock_guard lock(mutex_);
		tasks_.push_back(std::move(task));
	}
	wake_.notify_one();
}

void WorkerPool::Job::work() {
	for (size_t i; (i = next.fetch_add(1)) < count;) {
		(*fn)(i);
		if (done.fetch_add(1) + 1 == count) {
			std::lock_guard lock(mutex); // the waiter is asleep or has not looked yet
			finished.notify_all();
		}
	}
}

WorkerPool::WorkerPool(unsigned workers) {
	for (unsigned i = 0; i < workers; i++) {
		threads_.emplace_back([this] {
			pthread_setname_np(pthread_self(), "klara-pool");
			std::unique_lock lock(mutex_);
			for (;;) {
				wake_.wait(lock, [this] { return stop_ || !jobs_.empty(); });
				if (jobs_.empty()) return;
				auto job = jobs_.front();
				if (job->next.load() >= job->count) { // nothing left to take
					jobs_.pop_front();
					continue;
				}
				lock.unlock();
				job->work();
				lock.lock();
			}
		});
	}
}

WorkerPool::~WorkerPool() {
	{
		std::lock_guard lock(mutex_);
		stop_ = true;
	}
	wake_.notify_all();
	for (auto &t : threads_) t.join();
}

void WorkerPool::run(size_t count, const std::function<void(size_t)> &fn) {
	if (count == 0) return;
	if (count == 1 || threads_.empty()) {
		for (size_t i = 0; i < count; i++) fn(i);
		return;
	}
	auto job = std::make_shared<Job>();
	job->fn = &fn;
	job->count = count;
	{
		std::lock_guard lock(mutex_);
		jobs_.push_back(job);
	}
	wake_.notify_all();
	job->work();
	std::unique_lock lock(job->mutex);
	job->finished.wait(lock, [&] { return job->done.load() == count; });
}

LoopQueue::LoopQueue(wl_event_loop *loop) : fd_(eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK)) {
	source_ = wl_event_loop_add_fd(loop, fd_, WL_EVENT_READABLE, dispatch, this);
}

LoopQueue::~LoopQueue() {
	drain();
	wl_event_source_remove(source_);
	close(fd_);
}

void LoopQueue::post(std::function<void()> task) {
	{
		std::lock_guard lock(mutex_);
		tasks_.push_back(std::move(task));
	}
	uint64_t one = 1;
	if (write(fd_, &one, sizeof(one)) < 0) { /* it is awake already */ }
}

void LoopQueue::drain() {
	for (;;) {
		std::vector<std::function<void()>> tasks;
		{
			std::lock_guard lock(mutex_);
			tasks.swap(tasks_);
		}
		if (tasks.empty()) return;
		for (auto &t : tasks) t();
	}
}

int LoopQueue::dispatch(int fd, uint32_t, void *data) {
	uint64_t v;
	if (read(fd, &v, sizeof(v)) < 0) { /* drained already */ }
	static_cast<LoopQueue *>(data)->drain();
	return 0;
}

LoopThread::LoopThread(const char *name)
	: loop_(wl_event_loop_create()), queue_(std::make_unique<LoopQueue>(loop_)), thread_([this, name] {
		pthread_setname_np(pthread_self(), name);
		while (!stop_) wl_event_loop_dispatch(loop_, -1);
	}) {}

LoopThread::~LoopThread() {
	post([this] { stop_ = true; });
	thread_.join();
	queue_.reset();
	wl_event_loop_destroy(loop_);
}

} // namespace klara
