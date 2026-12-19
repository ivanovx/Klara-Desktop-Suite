// Pictures of client windows for Sora.
//
// A settled window is shown by the compositor itself, through a hole in
// Sora's frame. For everything else (opening, closing, the Dock, Exposé, a
// sliding Space, glass above it) Sora draws the window, and for that it needs
// its picture. Sora lists the clients it wants in "layout" (see shell.h); each
// of them is rendered into a buffer, with its subsurfaces and without the
// shadow it draws around itself, whenever it changed.
//
// With a GPU the bridge makes a texture of it, whose id is that of the client.
// Without, the pixels go to Sora. Channel "klara/content", binary, native byte
// order:
//   u32 id, u32 serial, u32 width, u32 height, u32 scale (0: as before),
//   u32 kind, u32 reserved[2]
//   kind 0: width × height × 4 bytes premultiplied BGRA
//   kind 1: nothing, it is in the texture. Only sent when something else in
//           the header changed; new content alone needs nothing from Sora
// `serial` is that of the last layout seen before the picture was taken. No
// other is taken until Sora has answered (kind 0) or Flutter has painted the
// texture, only the newest content after that. A client that is not shown
// otherwise gets its frame callbacks at that moment.
//
// Rendering needs the compositor's renderer, so it stays on the main thread.
// Making a message of the pixels does not: each client has one of two threads
// for that, so several windows (Exposé) are copied at the same time.
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>

#include "threads.h"
#include "wayland.h"

namespace klara {

struct Server;
class Toplevel;
class Content;

// What Content keeps for one window.
class Picture {
 public:
	Picture(Content &content, Toplevel &toplevel);
	~Picture();

	// Sora draws it: send each change, if `slow` only a few a second.
	void want(bool slow);
	void unwant();
	void mapped(); // Sora opens the window with a picture
	// Takes the last one, for the window that fades out. The caller drops the
	// buffer. May be null.
	wlr_buffer *unmapped();
	void changed();

	// Sora is about to take over from the hole: until then the client gets no
	// frame callbacks from the scene, so that it does not run ahead.
	bool held = false;

 private:
	friend class Content;
	class Watch;

	void watch(wlr_surface *surface);
	bool render();
	wlr_buffer *free_buffer(int width, int height);
	void drop_buffers();
	int surface_scale() const;
	std::array<uint32_t, 8> header(uint32_t kind) const;
	enum class When { Soon, Now };
	void take(When when);
	void send(const std::byte *message, size_t size, int64_t began_us);
	void no_longer_wanted();
	void shown();

	Content &content_;
	Server &server_;
	Toplevel &toplevel_;
	std::vector<std::unique_ptr<Watch>> watches_; // its surfaces

	bool wanted_ = false, slow_ = false;
	bool in_flight_ = false; // sent, not shown yet
	bool dirty_ = false;     // changed since it was taken
	int64_t taken_ms_ = 0;
	uint32_t taken_ = 0;                  // how many, to know the newest
	std::array<wlr_buffer *, 4> buffers_ = {}; // taken in turns
	wlr_buffer *newest_ = nullptr;             // one of them
	struct Told { // what Sora knows of the texture
		uint32_t serial = 0;
		int width = 0, height = 0;
		bool operator==(const Told &) const = default;
	} told_;
};

class Content {
 public:
	explicit Content(Server &server);
	~Content();

	uint32_t layout_serial = 0; // of the last "layout" from Sora

	void unlocked();
	// Sora paints the last picture of a client no more.
	void forget(uint32_t id);
	// From the bridge: a picture can be painted, and has been.
	void ready(uint32_t id, uint32_t serial, int width, int height);
	void shown(uint32_t id);
	void frame_shown();

 private:
	friend class Picture;
	struct Forget {
		uint32_t id, at; // frame
	};

	bool forgetting(uint32_t id) const;
	void keep(uint32_t id);
	// The timer is for all clients: it fires for the first that needs it.
	void wake_in(int64_t ms);
	void on_timer();
	TaskThread &copier(uint32_t id) { return *copiers_[id % copiers_.size()]; }

	Server &server_;
	Timer timer_;
	int64_t timer_at_ = 0; // ms, 0 = not set
	std::vector<Forget> forgets_; // textures to give back
	std::array<std::unique_ptr<TaskThread>, 2> copiers_; // not with a GPU
};

} // namespace klara
