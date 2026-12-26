// The Flutter engine inside Klara: renderer, task runner, input and
// platform channels.
//
// Rendering uses the engine's software renderer for now: every frame arrives
// as a premultiplied ARGB8888 pixel buffer on the raster thread, is handed to
// the main thread and shown as a wlr_scene_buffer. It works on any wlroots
// renderer (also pixman, e.g. under WSLg). A GL path (Flutter renders into a
// dmabuf, client buffers become external textures) can replace this later
// without changing the Dart side.
#pragma once

#include <expected>
#include <memory>
#include <mutex>
#include <span>
#include <thread>
#include <vector>

#include "flutter_embedder.h"
#include "server.hpp"

namespace klara {

class FlutterHost {
public:
	explicit FlutterHost(Server &server);
	~FlutterHost();

	std::expected<void, std::string> start();
	void stop();

	void send_metrics();
	void send_pointer(FlutterPointerPhase phase, double x, double y, int64_t buttons,
		double scroll_x = 0, double scroll_y = 0);
	void send_key(wlr_keyboard *kb, uint32_t keycode, bool pressed);
	// Method call on the "klara/shell" channel (JSONMethodCodec).
	void invoke(std::string_view method, const Json &args);
	void send(const char *channel, std::span<const uint8_t> message);
	void send(const char *channel, std::string_view message);
	// Alpha (0–255) of Sora's last frame at a logical point.
	int alpha_at(double x, double y) const;

private:
	struct Frame;
	struct PendingTask {
		FlutterTask task;
		uint64_t target;
	};

	void on_present(const void *pixels, size_t row_bytes, size_t height); // raster thread
	void post(FlutterTask task, uint64_t target);                         // any thread
	void wake();
	void run_due_tasks();
	void show_pending_frame();
	void on_message(const FlutterPlatformMessage &message);
	Task<> answer(const FlutterPlatformMessageResponseHandle *handle, Json call);
	void respond(const FlutterPlatformMessageResponseHandle *handle, std::string_view data);

	Server &s_;
	FlutterEngine engine_ = nullptr;
	std::thread::id main_thread_ = std::this_thread::get_id();
	int wake_fd_;
	wl_event_source *wake_source_, *task_timer_;
	bool pointer_added_ = false;
	TaskGroup calls_; // Dart calls that have not been answered yet
	Frame *current_ = nullptr; // on screen; used for hit testing

	std::mutex mutex_; // guards everything below
	std::vector<PendingTask> tasks_;
	std::vector<uint32_t> pixels_;
	int pixels_width_ = 0;
	bool pixels_new_ = false;
};

} // namespace klara
