// The rendering bridge between Flutter and the compositor. Everything that
// moves pixels happens here, on threads of its own, so that the Wayland thread
// only handles events.
//
//   raster   (Flutter's)  draws Sora with the GPU, only what changed, into one
//                         of a few buffers; takes the clients' textures
//   resource (Flutter's)  uploads images
//   present               waits for the GPU and hands the finished frame over.
//                         Without copying where the compositor renders on the
//                         same GPU (dmabuf); else it reads it back
//   upload ×2             turns client buffers into textures
//   pool                  one per remaining core: copies and comparisons
//   main     (Wayland)    everything declared below, and all events
//
// The GPU is the one wlroots uses; without any the one WSL lends; without that
// too, Flutter draws with the CPU. KLARA_RENDERER=gl|software decides instead.
#pragma once

#include <pixman.h>

#include <cstdint>
#include <functional>
#include <memory>

#include "flutter_embedder.h"

struct wl_event_loop;
struct wlr_buffer;

namespace klara {

// There is one bridge per process, as there is one engine. To be used on the
// main thread.
class Bridge {
 public:
	struct Events {
		// A new frame of Sora. Lock the buffer as long as it is needed.
		// `flipped`: its first row is the lowest one.
		std::function<void(wlr_buffer *, const pixman_region32_t *damage, bool flipped)> frame;
		// The content given for a client can be painted from now on …
		std::function<void(uint32_t id, uint32_t serial, int width, int height)> content_ready;
		// … and has been.
		std::function<void(uint32_t id)> content_shown;
	};

	// `drm_fd` is that of the compositor's renderer, -1 if it uses the CPU.
	// Must come before anything else starts threads: it may try a driver in a
	// forked process.
	Bridge(wl_event_loop *loop, int drm_fd, Events events);
	~Bridge(); // after the engine was shut down

	const FlutterRendererConfig &renderer() const;
	void set_engine(FLUTTER_API_SYMBOL(FlutterEngine) engine);

	// Whether clients can be textures. If not, Sora needs their pixels.
	bool has_textures() const;
	// New content of a client; its texture has the client's id. The bridge
	// keeps the buffer locked until it needs it no more.
	void content(uint32_t id, wlr_buffer *buffer, uint32_t serial);
	void forget(uint32_t id);

	// Alpha of a pixel in a frame received with `frame`.
	int alpha(wlr_buffer *buffer, int x, int y) const;

	struct Impl; // of bridge.cc

 private:
	std::unique_ptr<Impl> impl_;
};

} // namespace klara
