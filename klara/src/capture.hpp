// Pictures of clients for Sora.
//
// Sora normally shows a client through a hole in its own frame. Where that
// is impossible (Exposé, Genie, opening, Space slides, Dock thumbnails) it
// draws a picture instead, sent on the "klara/frames" channel:
//   u32 id, u32 width, u32 height (little endian), then premultiplied BGRA.
//
// A window that changed is captured at most once a second, so a recent
// picture is at hand when an animation starts; windows Sora "watches" (it is
// drawing the picture right now) refresh at ~30 fps. Watched windows are
// hidden in the scene, so frame callbacks are sent from here to keep them
// drawing.
#pragma once

#include "server.hpp"

namespace klara {

class Toplevel;

struct BufferDrop {
	void operator()(wlr_buffer *b) const { wlr_buffer_drop(b); }
};
using BufferPtr = std::unique_ptr<wlr_buffer, BufferDrop>;

// Per-window state, kept inside Toplevel.
struct CaptureState {
	bool dirty = false, watched = false;
	Clock::time_point captured_at{};
	BufferPtr buffer;
};

class Capture {
public:
	explicit Capture(Server &server);
	void stop() { loop_task_.cancel(); }
	void committed(Toplevel &t);
	void watch(const Json &ids);

private:
	Task<> run();
	void capture(Toplevel &t);

	Server &s_;
	Event changed_;
	Task<> loop_task_;
};

} // namespace klara
