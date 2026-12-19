// Sora's frames on their way from Flutter to the compositor.
#pragma once

#include <atomic>
#include <functional>
#include <memory>
#include <mutex>
#include <vector>

#include "flutter_embedder.h"
#include "gpu.h"
#include "region.h"
#include "threads.h"

namespace klara {

// One picture of the whole screen. Goes around: free → drawn into by Flutter's
// raster thread → handed over by the present thread → held by the compositor
// until it releases it → free.
struct Frame {
	wlr_buffer base; // first, so that a wlr_buffer is a Frame
	int width = 0, height = 0;
	std::atomic<bool> busy{false};

	// Read and written by the raster thread: what changed on screen since
	// Flutter last drew into this one.
	Region stale;

	// With a GPU.
	GLuint texture = 0, stencil = 0;
	GLuint draw_fbo = 0, read_fbo = 0; // of the raster and the present context
	GLuint pack = 0;                   // pixel buffer for reading back
	Gpu::Shared shared;

	// Without sharing: the pixels, top row first. Present thread, and whoever
	// has the buffer.
	std::vector<uint32_t> pixels;
	Region unread; // drawn but not in `pixels` yet
};

class Frames {
 public:
	using Deliver = std::function<void(wlr_buffer *, const Region &damage, bool flipped)>;

	// `gpu` may be null: Flutter then brings its frames as pixels.
	Frames(Gpu *gpu, LoopQueue &main, WorkerPool &pool, Deliver deliver);
	~Frames(); // engine and compositor are done with them

	// Raster thread, GPU.
	GLuint begin(int width, int height);
	void existing_damage(GLuint fbo, FlutterDamage *out);
	bool present(const FlutterPresentInfo &info);

	// Raster thread, CPU.
	bool present_pixels(const void *pixels, size_t row_bytes, int height);

	// Main thread.
	int alpha(wlr_buffer *buffer, int x, int y);
	static const wlr_buffer_impl impl;

 private:
	Frame *take(int width, int height);
	bool make_gl(Frame &f);
	void resized(int width, int height);
	void finish(Frame *f, Region damage, GLsync fence);
	void read_back(Frame &f);
	void hand_over(Frame *f, Region damage);
	static void on_release(wl_listener *l, void *data);

	struct Slot {
		std::unique_ptr<Frame> frame;
		wl_listener release;
	};

	Gpu *const gpu_;
	LoopQueue &main_;
	WorkerPool &pool_;
	const Deliver deliver_;

	std::mutex mutex_; // of slots_, the vector itself
	std::vector<std::unique_ptr<Slot>> slots_;
	Frame *drawing_ = nullptr; // raster thread
	Frame *last_ = nullptr;    // raster thread, CPU: what was presented before
	int width_ = 0, height_ = 0; // raster thread
	FlutterRect existing_ = {};

	EGLContext present_context_ = EGL_NO_CONTEXT, main_context_ = EGL_NO_CONTEXT;
	GLuint main_fbo_ = 0;
	std::unique_ptr<TaskThread> present_;

	// For the log.
	std::atomic<int64_t> waited_us_{0}, copied_us_{0};
	std::atomic<int> shown_{0};
	int64_t log_at_ = 0;
};

int64_t now_us();

} // namespace klara
