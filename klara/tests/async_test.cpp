#undef NDEBUG
#include "async.hpp"
#include "listener.hpp"

#include <cassert>
#include <cstdio>
#include <string>

using namespace klara;

static std::string trace;

static Task<int> add(EventLoop loop, int a, int b) {
	co_await loop.sleep(5ms);
	co_return a + b;
}

static Task<> outer(EventLoop loop) {
	int v = co_await add(loop, 2, 3);
	trace += std::to_string(v);
	co_await loop.yield();
	trace += 'y';
}

static Task<> waiter(Event &e, char name) {
	bool got = co_await e.wait();
	trace += got ? name : '!';
}

static Task<> timed(Event &e) {
	bool got = co_await e.wait_for(5ms);
	trace += got ? '!' : 't';
}

struct Alive {
	int &n;
	explicit Alive(int &n) : n(n) { n++; }
	~Alive() { n--; }
};

static Task<> forever(EventLoop loop, int &alive) {
	Alive a(alive);
	for (;;) co_await loop.sleep(1ms);
}

static void spin(wl_event_loop *l, int rounds = 20) {
	for (int i = 0; i < rounds; i++) wl_event_loop_dispatch(l, 2);
}

int main() {
	wl_event_loop *raw = wl_event_loop_create();
	{
		EventLoop loop(raw);
		TaskGroup group;
		group.spawn(outer(loop));
		assert(trace.empty()); // suspended, not blocking
		spin(raw);
		assert(trace == "5y");

		trace.clear();
		Event e(loop);
		{
			Task<> cancelled = waiter(e, 'c');
			cancelled.start();
			group.spawn(waiter(e, 'a'));
			group.spawn(waiter(e, 'b'));
		} // cancelled goes away while waiting
		e.notify();
		assert(trace == "ab");
		e.notify(); // nobody left
		assert(trace == "ab");

		trace.clear();
		group.spawn(timed(e));
		spin(raw);
		e.notify();
		assert(trace == "t");

		int alive = 0;
		group.spawn(forever(loop, alive));
		spin(raw, 5);
		assert(alive == 1);
		group.cancel();
		assert(alive == 0);
		spin(raw, 5); // no stale timer fires

		// A listener may destroy itself from its own callback.
		wl_signal signal;
		wl_signal_init(&signal);
		auto l = std::make_unique<Listener>();
		int hits = 0;
		l->connect<int>(signal, [&](int *v) { hits += *v; l.reset(); });
		int three = 3;
		wl_signal_emit_mutable(&signal, &three);
		wl_signal_emit_mutable(&signal, &three);
		assert(hits == 3);
	}
	wl_event_loop_destroy(raw);
	std::puts("async ok");
}
