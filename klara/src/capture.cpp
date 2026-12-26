#include "capture.hpp"

#include <algorithm>
#include <optional>
#include <ranges>
#include <vector>

#include "flutter.hpp"
#include "shell.hpp"

namespace klara {
namespace {

constexpr auto kLive = 1000ms, kWatched = 33ms;
constexpr size_t kHeader = 12;

Clock::time_point due(const CaptureState &c) { return c.captured_at + (c.watched ? kWatched : kLive); }

struct Painter {
	wlr_render_pass *pass;
	wlr_box geo;
	double scale;

	void paint(wlr_surface *surface, int sx, int sy) const {
		auto *texture = wlr_surface_get_texture(surface);
		if (!texture) return;
		auto px = [&](int v) { return static_cast<int>(std::lround(v * scale)); };
		wlr_render_texture_options o{};
		o.texture = texture;
		o.transform = surface->current.transform;
		o.dst_box = {px(sx - geo.x), px(sy - geo.y), px(surface->current.width), px(surface->current.height)};
		wlr_surface_get_buffer_source_box(surface, &o.src_box);
		wlr_render_pass_add_texture(pass, &o);
	}
};

} // namespace

Capture::Capture(Server &server) : s_(server), changed_(server.loop), loop_task_(run()) { loop_task_.start(); }

void Capture::committed(Toplevel &t) {
	if (!std::exchange(t.capture.dirty, true)) changed_.notify();
}

void Capture::watch(const Json &ids) {
	for (auto &t : s_.shell->toplevels())
		t->capture.watched = std::ranges::any_of(ids.items(), [&](const Json &i) { return i.integer() == static_cast<int>(t->id); });
	changed_.notify();
}

Task<> Capture::run() {
	for (;;) {
		// When does the next window need attention?
		std::optional<Clock::time_point> next;
		for (auto &t : s_.shell->toplevels()) {
			if (!t->mapped || !(t->capture.dirty || t->capture.watched)) continue;
			auto at = t->capture.watched && !t->capture.dirty ? Clock::now() + kWatched : due(t->capture);
			next = std::min(next.value_or(at), at);
		}
		if (!next) {
			co_await changed_.wait();
			co_await s_.loop.yield(); // out of the client's commit
			continue;
		}
		auto delay = std::chrono::ceil<Millis>(*next - Clock::now());
		if (delay > 0ms && co_await changed_.wait_for(delay)) {
			co_await s_.loop.yield();
			continue; // something changed: plan again
		}

		auto now = Clock::now();
		timespec ts;
		clock_gettime(CLOCK_MONOTONIC, &ts);
		for (auto &t : s_.shell->toplevels()) {
			if (!t->mapped) continue;
			if (t->capture.dirty && due(t->capture) <= now) capture(*t);
			if (t->capture.watched)
				wlr_surface_for_each_surface(t->surface(), [](wlr_surface *surface, int, int, void *when) {
					wlr_surface_send_frame_done(surface, static_cast<timespec *>(when));
				}, &ts);
		}
		// Never spin, even if a capture was late.
		co_await s_.loop.sleep(1ms);
	}
}

void Capture::capture(Toplevel &t) {
	auto &c = t.capture;
	c.dirty = false;
	c.captured_at = Clock::now();
	Painter p{nullptr, t.geometry(), s_.scale};
	int w = static_cast<int>(std::ceil(p.geo.width * p.scale)), h = static_cast<int>(std::ceil(p.geo.height * p.scale));
	if (!t.surface() || w <= 0 || h <= 0 || w > 16384 || h > 16384) return;

	if (!c.buffer || c.buffer->width != w || c.buffer->height != h) {
		uint64_t modifiers[] = {DRM_FORMAT_MOD_LINEAR, DRM_FORMAT_MOD_INVALID};
		wlr_drm_format format{.format = DRM_FORMAT_ARGB8888, .len = 2, .capacity = 2, .modifiers = modifiers};
		c.buffer.reset(wlr_allocator_create_buffer(s_.allocator, w, h, &format));
		if (!c.buffer) return;
	}
	p.pass = wlr_renderer_begin_buffer_pass(s_.renderer, c.buffer.get(), nullptr);
	if (!p.pass) return;
	wlr_render_rect_options clear{};
	clear.box = {0, 0, w, h};
	clear.blend_mode = WLR_RENDER_BLEND_MODE_NONE;
	wlr_render_pass_add_rect(p.pass, &clear);
	wlr_surface_for_each_surface(t.surface(), [](wlr_surface *surface, int sx, int sy, void *d) {
		static_cast<Painter *>(d)->paint(surface, sx, sy);
	}, &p);
	if (!wlr_render_pass_submit(p.pass)) return;

	auto uw = static_cast<uint32_t>(w), uh = static_cast<uint32_t>(h);
	std::vector<uint8_t> message(kHeader + static_cast<size_t>(uw) * uh * 4);
	const uint32_t head[3] = {t.id, uw, uh};
	std::memcpy(message.data(), head, kHeader);
	bool ok = false;
	if (wlr_renderer_begin_with_buffer(s_.renderer, c.buffer.get())) {
		ok = wlr_renderer_read_pixels(s_.renderer, DRM_FORMAT_ARGB8888, uw * 4, uw, uh, 0, 0, 0, 0,
			message.data() + kHeader);
		wlr_renderer_end(s_.renderer);
	}
	if (ok) s_.flutter->send("klara/frames", message);
	else error("cannot read back window {}", t.id);
}

} // namespace klara
