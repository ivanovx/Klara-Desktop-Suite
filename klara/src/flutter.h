// The Flutter engine inside Klara: frames, task runner, input and platform
// channels. Everything here is for the main thread.
#pragma once

#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <queue>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include "bridge.h"
#include "flutter_embedder.h"
#include "threads.h"
#include "wayland.h"

namespace klara {

struct Server;

class Flutter {
 public:
	using Reply = const FlutterPlatformMessageResponseHandle *;

	// Opens the GPU, so it must come before there are other threads.
	explicit Flutter(Server &server);
	~Flutter();
	bool start();
	void stop(); // calls below do nothing from here on
	bool running() const { return engine_ != nullptr; }

	// Sends a method call on the "klara/shell" channel (JSONMethodCodec).
	void invoke(std::string_view method, std::string_view args_json = "{}");
	// Sends bytes; `answered` runs when Sora has replied. False if nothing was
	// sent (and nothing will be answered).
	bool send_binary(const char *channel, const uint8_t *data, size_t size, std::function<void()> answered = nullptr);
	// Every platform message needs exactly one.
	void respond(Reply reply, std::string_view data);

	void send_metrics();
	void send_pointer(FlutterPointerPhase phase, double x, double y, int64_t buttons, double scroll_x = 0, double scroll_y = 0);
	void send_key(wlr_keyboard *keyboard, uint32_t keycode, bool pressed);

	// Alpha (0–255) of Sora's last frame at a logical point.
	int alpha_at(double x, double y) const;
	uint32_t frames_shown() const { return frames_shown_; }
	Bridge &bridge() { return *bridge_; }

 private:
	struct Task {
		FlutterTask task;
		uint64_t at;    // ns
		uint64_t order; // among those of the same time
		bool operator>(const Task &o) const { return at != o.at ? at > o.at : order > o.order; }
	};

	void on_frame(wlr_buffer *buffer, const pixman_region32_t *damage, bool flipped);
	void post_task(FlutterTask task, uint64_t at); // any thread
	void run_due_tasks();
	void on_message(const FlutterPlatformMessage &message);
	void on_mouse_cursor(const FlutterPlatformMessage &message);
	void send(const char *channel, std::string_view json);

	Server &server_;
	const std::thread::id main_thread_ = std::this_thread::get_id();
	std::unique_ptr<Bridge> bridge_;
	FLUTTER_API_SYMBOL(FlutterEngine) engine_ = nullptr;
	wlr_buffer *frame_ = nullptr; // on screen, used for hit testing
	uint32_t frames_shown_ = 0;
	bool pointer_added_ = false;

	std::mutex mutex_; // of the two below
	std::priority_queue<Task, std::vector<Task>, std::greater<>> tasks_;
	uint64_t tasks_posted_ = 0;
	Timer task_timer_;
	LoopQueue wake_; // when a task is due at once
};

} // namespace klara
