#include "content.h"

#include <drm_fourcc.h>

#include <algorithm>
#include <cmath>
#include <cstring>

#include "flutter.h"
#include "server.h"
#include "shell.h"

namespace klara {

namespace {

constexpr int MAX_SIDE = 16384;
// Only the corners of other windows need it: a glimpse is enough.
constexpr int64_t SLOW_MS = 250;
// A texture nobody paints (covered, or not in the frame yet) is taken for
// shown after this, so that the client goes on.
constexpr int64_t UNSEEN_MS = 100;

int64_t now_us() {
	return std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

wlr_buffer *new_buffer(wlr_allocator *allocator, int w, int h) {
	// Drivers differ in what they let us render to and read back.
	for (uint64_t modifier : {DRM_FORMAT_MOD_LINEAR, DRM_FORMAT_MOD_INVALID}) {
		wlr_drm_format format = {};
		format.format = DRM_FORMAT_ARGB8888;
		format.len = format.capacity = 1;
		format.modifiers = &modifier;
		if (wlr_buffer *b = wlr_allocator_create_buffer(allocator, w, h, &format)) return b;
	}
	return nullptr;
}

// Calls fn(surface, x, y) for a surface and all below it.
template <typename Fn>
void for_each_surface(wlr_surface *root, Fn fn) {
	wlr_surface_for_each_surface(root, [](wlr_surface *s, int x, int y, void *f) { (*static_cast<Fn *>(f))(s, x, y); }, &fn);
}

} // namespace

// ── rendering ─────────────────────────────────────────────────────────────

// A buffer that nobody reads any more.
wlr_buffer *Picture::free_buffer(int w, int h) {
	wlr_buffer **empty = &buffers_[0];
	for (wlr_buffer *&b : buffers_) {
		if (b && (b->width != w || b->height != h)) wlr_buffer_drop(std::exchange(b, nullptr));
		if (b && !b->n_locks) return b;
		if (!b) empty = &b;
	}
	if (*empty) wlr_buffer_drop(*empty); // lives on until it is unlocked
	return *empty = new_buffer(server_.allocator, w, h);
}

void Picture::drop_buffers() {
	for (wlr_buffer *&b : buffers_) {
		if (b) wlr_buffer_drop(std::exchange(b, nullptr));
	}
	newest_ = nullptr;
}

int Picture::surface_scale() const {
	// Also sharp for clients that scale by fractions.
	return std::max(toplevel_.surface->current.scale, int(std::ceil(server_.scale)));
}

// The window as it is now, in newest_. False if there is nothing.
bool Picture::render() {
	const int scale = surface_scale();
	const wlr_box geo = toplevel_.geometry();
	const int64_t w = int64_t(geo.width) * scale, h = int64_t(geo.height) * scale;
	if (w <= 0 || h <= 0 || w > MAX_SIDE || h > MAX_SIDE) return false;
	newest_ = free_buffer(int(w), int(h));
	if (!newest_) return false;
	wlr_render_pass *pass = wlr_renderer_begin_buffer_pass(server_.renderer, newest_, nullptr);
	if (!pass) return false;
	wlr_render_rect_options clear = {};
	clear.box = {.x = 0, .y = 0, .width = int(w), .height = int(h)};
	clear.blend_mode = WLR_RENDER_BLEND_MODE_NONE;
	wlr_render_pass_add_rect(pass, &clear);
	bool any = false;
	for_each_surface(toplevel_.surface, [&](wlr_surface *surface, int x, int y) {
		wlr_render_texture_options o = {};
		o.texture = wlr_surface_get_texture(surface);
		if (!o.texture) return;
		o.dst_box = {
			.x = (x - geo.x) * scale, .y = (y - geo.y) * scale,
			.width = surface->current.width * scale, .height = surface->current.height * scale,
		};
		o.transform = wlr_output_transform_invert(surface->current.transform);
		wlr_surface_get_buffer_source_box(surface, &o.src_box);
		wlr_render_pass_add_texture(pass, &o);
		any = true;
	});
	return wlr_render_pass_submit(pass) && any;
}

// ── sending ───────────────────────────────────────────────────────────────

std::array<uint32_t, 8> Picture::header(uint32_t kind) const {
	return {toplevel_.id, content_.layout_serial, uint32_t(newest_->width), uint32_t(newest_->height), uint32_t(surface_scale()), kind, 0, 0};
}

void Picture::send(const std::byte *message, size_t size, int64_t began_us) {
	const int64_t sent_us = now_us();
	in_flight_ = server_.flutter->send_binary("klara/content", reinterpret_cast<const uint8_t *>(message), size,
		[&server = server_, id = toplevel_.id, sent_us] {
			wlr_log(WLR_DEBUG, "klara: picture of %u shown after %.1f ms", id, double(now_us() - sent_us) / 1000);
			server.content->shown(id);
		});
	wlr_log(WLR_DEBUG, "klara: picture of %u, %dx%d, sent after %.1f ms", toplevel_.id, newest_->width, newest_->height, double(now_us() - began_us) / 1000);
}

// `Now`: it is sent when this returns. Else it may be copied on another
// thread first.
void Picture::take(When when) {
	const int64_t began = now_us();
	dirty_ = false;
	if (!render()) return;
	const uint32_t id = toplevel_.id, number = ++taken_;
	taken_ms_ = now_ms();
	wlr_buffer *b = newest_;
	if (server_.flutter->bridge().has_textures()) {
		content_.keep(id);
		server_.flutter->bridge().content(id, b, content_.layout_serial);
		in_flight_ = true;
		content_.wake_in(UNSEEN_MS);
		return;
	}

	const auto head = header(0);
	const size_t row = size_t(b->width) * 4, size = sizeof(head) + row * size_t(b->height);
	const std::shared_ptr<std::byte[]> message(new std::byte[size]); // not zeroed
	memcpy(message.get(), head.data(), sizeof(head));
	std::byte *pixels = message.get() + sizeof(head);

	void *data;
	uint32_t format;
	size_t stride;
	if (wlr_buffer_begin_data_ptr_access(b, WLR_BUFFER_DATA_PTR_ACCESS_READ, &data, &format, &stride)) {
		// The memory stays where it is and as it is while the buffer is
		// locked; wlroots only wants to know of one access at a time.
		wlr_buffer_end_data_ptr_access(b);
		if (format == DRM_FORMAT_ARGB8888) {
			const auto copy = [from = static_cast<const std::byte *>(data), stride, pixels, row, height = size_t(b->height)] {
				for (size_t y = 0; y < height; y++) memcpy(pixels + y * row, from + y * stride, row);
			};
			if (when == When::Now) {
				copy();
				send(message.get(), size, began);
				return;
			}
			in_flight_ = true;
			wlr_buffer_lock(b);
			content_.copier(id).post([&server = server_, b, copy, message, size, id, number, began] {
				copy();
				server.main->post([&server, b, message, size, id, number, began] {
					wlr_buffer_unlock(b);
					Toplevel *t = server.shell ? server.shell->by_id(id) : nullptr;
					// A newer one is on its way, or the window is closed.
					if (!t || t->picture.taken_ != number || !t->picture.newest_) return;
					t->picture.send(message.get(), size, began);
				});
			});
			return;
		}
	}
	// In the memory of a GPU that only the compositor has.
	bool ok = wlr_renderer_begin_with_buffer(server_.renderer, b);
	if (ok) {
		ok = wlr_renderer_read_pixels(server_.renderer, DRM_FORMAT_ARGB8888, uint32_t(row), uint32_t(b->width), uint32_t(b->height), 0, 0, 0, 0, pixels);
		wlr_renderer_end(server_.renderer);
	}
	if (ok) {
		send(message.get(), size, began);
		return;
	}
	static bool told;
	if (!told) wlr_log(WLR_ERROR, "klara: this renderer does not give pixels back; windows stay blank in animations");
	told = true;
}

void Picture::shown() {
	in_flight_ = false;
	if (toplevel_.mapped && wanted_ && !toplevel_.placed) {
		timespec now;
		clock_gettime(CLOCK_MONOTONIC, &now);
		for_each_surface(toplevel_.surface, [&](wlr_surface *s, int, int) { wlr_surface_send_frame_done(s, &now); });
	}
	if (dirty_) changed();
}

void Picture::changed() {
	dirty_ = wanted_;
	if (!wanted_ || !toplevel_.mapped || in_flight_ || server_.covered()) return;
	if (slow_) {
		const int64_t wait = taken_ms_ + SLOW_MS - now_ms();
		if (wait > 0) return content_.wake_in(wait);
	}
	take(When::Soon);
}

void Picture::no_longer_wanted() {
	wanted_ = slow_ = dirty_ = in_flight_ = false;
	taken_++; // what is being copied is not wanted either
	told_ = {};
	drop_buffers();
}

void Picture::want(bool slow) {
	const bool news = !wanted_ || (slow_ && !slow);
	wanted_ = true;
	slow_ = slow;
	if (!news) return;
	taken_ms_ = 0;
	// Sora waits for this one. The texture before may never be painted.
	if (server_.flutter->bridge().has_textures()) in_flight_ = false;
	changed();
}

void Picture::unwant() {
	if (wanted_) content_.forget(toplevel_.id);
	no_longer_wanted();
}

void Picture::mapped() {
	wanted_ = true;
	slow_ = false;
	take(When::Now); // after "map", before anything else
}

wlr_buffer *Picture::unmapped() {
	wlr_buffer *last = nullptr;
	// While locked there is none to see.
	if (!server_.covered() && server_.flutter->running() && (toplevel_.placed || wanted_)) {
		take(When::Now); // before "unmap"
		last = newest_;
		for (wlr_buffer *&b : buffers_) {
			if (b == last) b = nullptr;
		}
	}
	no_longer_wanted(); // Sora says when its texture can go
	return last;
}

// ── surfaces of a window ──────────────────────────────────────────────────

class Picture::Watch {
 public:
	Watch(Picture &picture, wlr_surface *surface) : surface(surface), picture_(picture) {
		commit_.connect<&Watch::on_commit>(surface->events.commit, this);
		new_subsurface_.connect<&Watch::on_new_subsurface>(surface->events.new_subsurface, this);
		destroy_.connect<&Watch::on_destroy>(surface->events.destroy, this);
	}

	wlr_surface *const surface;

 private:
	void on_commit() {
		if (!picture_.wanted_) return;
		// On screen the scene paces it; otherwise the answer does, so it gets one.
		if (picture_.toplevel_.placed && !pixman_region32_not_empty(&surface->buffer_damage)) return;
		picture_.changed();
	}

	void on_new_subsurface(wlr_subsurface *sub) { picture_.watch(sub->surface); }

	void on_destroy() {
		Picture &picture = picture_;
		erase_owned(picture.watches_, this);
		picture.changed();
	}

	Picture &picture_;
	Listener commit_, new_subsurface_, destroy_;
};

void Picture::watch(wlr_surface *surface) {
	if (std::any_of(watches_.begin(), watches_.end(), [&](const auto &w) { return w->surface == surface; })) return;
	watches_.push_back(std::make_unique<Watch>(*this, surface));
	wlr_subsurface *sub;
	wl_list_for_each(sub, &surface->current.subsurfaces_below, current.link) watch(sub->surface);
	wl_list_for_each(sub, &surface->current.subsurfaces_above, current.link) watch(sub->surface);
}

Picture::Picture(Content &content, Toplevel &toplevel) : content_(content), server_(content.server_), toplevel_(toplevel) {
	watch(toplevel.surface);
}

Picture::~Picture() {
	drop_buffers();
}

// ── all windows ───────────────────────────────────────────────────────────

Content::Content(Server &server) : server_(server), timer_(server.loop, [this] { on_timer(); }) {
	if (server.flutter->bridge().has_textures()) return;
	for (auto &c : copiers_) c = std::make_unique<TaskThread>("klara-pictures");
}

Content::~Content() = default;

void Content::wake_in(int64_t ms) {
	const int64_t at = now_ms() + std::max<int64_t>(ms, 0) + 1;
	if (timer_at_ && timer_at_ <= at) return;
	timer_at_ = at;
	timer_.set(at - now_ms());
}

void Content::on_timer() {
	timer_at_ = 0;
	const bool textures = server_.flutter->bridge().has_textures();
	for (const auto &t : server_.shell->toplevels()) {
		Picture &p = t->picture;
		if (p.in_flight_ && textures) {
			const int64_t wait = p.taken_ms_ + UNSEEN_MS - now_ms();
			if (wait > 0) wake_in(wait);
			else p.shown();
		} else if (p.dirty_) {
			p.changed();
		}
	}
}

void Content::unlocked() {
	on_timer();
}

// Sora stops painting a texture with the frame it draws now; one begun before
// may still come first. So it goes two frames later.
void Content::forget(uint32_t id) {
	if (!server_.flutter->bridge().has_textures() || forgetting(id)) return;
	forgets_.push_back({id, server_.flutter->frames_shown() + 2});
}

bool Content::forgetting(uint32_t id) const {
	return std::any_of(forgets_.begin(), forgets_.end(), [&](const Forget &f) { return f.id == id; });
}

void Content::keep(uint32_t id) {
	std::erase_if(forgets_, [&](const Forget &f) { return f.id == id; });
}

void Content::frame_shown() {
	std::erase_if(forgets_, [this](const Forget &f) {
		if (int32_t(server_.flutter->frames_shown() - f.at) < 0) return false;
		server_.flutter->bridge().forget(f.id);
		return true;
	});
}

void Content::ready(uint32_t id, uint32_t serial, int width, int height) {
	if (forgetting(id)) return;
	uint32_t scale = 0;
	if (Toplevel *t = server_.shell->by_id(id)) {
		const Picture::Told news = {serial, width, height};
		if (t->picture.told_ == news) return;
		t->picture.told_ = news;
		scale = uint32_t(t->picture.surface_scale());
	}
	const std::array<uint32_t, 8> head = {id, serial, uint32_t(width), uint32_t(height), scale, 1, 0, 0};
	server_.flutter->send_binary("klara/content", reinterpret_cast<const uint8_t *>(head.data()), sizeof(head));
}

void Content::shown(uint32_t id) {
	Toplevel *t = server_.shell->by_id(id);
	if (t && t->picture.in_flight_) t->picture.shown();
}

} // namespace klara
