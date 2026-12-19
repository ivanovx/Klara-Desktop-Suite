#include "frames.h"

#include <drm_fourcc.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <ctime>

namespace klara {

int64_t now_us() {
	timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return int64_t{t.tv_sec} * 1000000 + t.tv_nsec / 1000;
}

// ── as a wlr_buffer ───────────────────────────────────────────────────────

static Frame &frame_of(wlr_buffer *b) {
	return *reinterpret_cast<Frame *>(b);
}

const wlr_buffer_impl Frames::impl = {
	.destroy = [](wlr_buffer *) {}, // belongs to its slot
	.get_dmabuf = [](wlr_buffer *b, wlr_dmabuf_attributes *out) {
		Frame &f = frame_of(b);
		if (!f.shared.bo) return false;
		*out = f.shared.dmabuf;
		return true;
	},
	.get_shm = nullptr,
	.begin_data_ptr_access = [](wlr_buffer *b, uint32_t flags, void **data, uint32_t *format, size_t *stride) {
		Frame &f = frame_of(b);
		if (f.pixels.empty() || flags & WLR_BUFFER_DATA_PTR_ACCESS_WRITE) return false;
		*data = f.pixels.data();
		*format = DRM_FORMAT_ARGB8888;
		*stride = static_cast<size_t>(f.width) * 4;
		return true;
	},
	.end_data_ptr_access = [](wlr_buffer *) {},
};

// ── slots ─────────────────────────────────────────────────────────────────

Frames::Frames(Gpu *gpu, LoopQueue &main, WorkerPool &pool, Deliver deliver)
	: gpu_(gpu), main_(main), pool_(pool), deliver_(std::move(deliver)) {
	if (!gpu_) return;
	present_context_ = gpu_->new_context();
	if (gpu_->shares_buffers()) main_context_ = gpu_->new_context();
	present_ = std::make_unique<TaskThread>(
		"klara-present", [this] { gpu_->make_current(present_context_); }, [this] { gpu_->clear_current(); });
}

Frames::~Frames() {
	main_.drain();
	present_.reset();
	main_.drain();
	for (auto &s : slots_) {
		wl_list_remove(&s->release.link);
		wlr_buffer_drop(&s->frame->base);
		if (s->frame->shared.bo) gpu_->free_shared(s->frame->shared);
	}
	// The GL objects go with the contexts.
}

void Frames::on_release(wl_listener *l, void *) {
	Slot *s = wl_container_of(l, s, release);
	s->frame->busy.store(false, std::memory_order_release);
}

Frame *Frames::take(int width, int height) {
	std::lock_guard lock(mutex_);
	Frame *best = nullptr;
	int best_area = 0;
	for (auto &s : slots_) {
		Frame &f = *s->frame;
		if (&f == last_ || f.width != width || f.height != height || f.busy.load(std::memory_order_acquire)) continue;
		// The one that needs least to be drawn again.
		const pixman_box32_t e = f.stale.extents();
		const int area = (e.x2 - e.x1) * (e.y2 - e.y1);
		if (!best || area < best_area) {
			best = &f;
			best_area = area;
		}
	}
	if (best) {
		best->busy.store(true, std::memory_order_relaxed);
		return best;
	}

	auto s = std::make_unique<Slot>();
	s->frame = std::make_unique<Frame>();
	Frame &f = *s->frame;
	f.width = width;
	f.height = height;
	f.busy = true;
	f.stale = Region(0, 0, width, height);
	if (gpu_ && !make_gl(f)) return nullptr;
	if (!gpu_ || !gpu_->shares_buffers()) f.pixels.resize(static_cast<size_t>(width) * height);
	// Nobody else knows this buffer yet, so this is fine away from the main
	// thread; its signals are only used there.
	wlr_buffer_init(&f.base, &impl, width, height);
	s->release.notify = on_release;
	wl_signal_add(&f.base.events.release, &s->release);
	slots_.push_back(std::move(s));
	return &f;
}

bool Frames::make_gl(Frame &f) {
	glGenTextures(1, &f.texture);
	glBindTexture(GL_TEXTURE_2D, f.texture);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
	if (gpu_->shares_buffers()) {
		auto shared = gpu_->new_shared(f.width, f.height);
		if (!shared) return false;
		f.shared = *shared;
		Gpu::bind_image(f.shared.image);
	} else {
		glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, f.width, f.height);
	}
	glBindTexture(GL_TEXTURE_2D, 0);
	glGenRenderbuffers(1, &f.stencil);
	glBindRenderbuffer(GL_RENDERBUFFER, f.stencil);
	glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, f.width, f.height);
	glBindRenderbuffer(GL_RENDERBUFFER, 0);
	glGenFramebuffers(1, &f.draw_fbo);
	glBindFramebuffer(GL_FRAMEBUFFER, f.draw_fbo);
	glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, f.texture, 0);
	glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, f.stencil);
	const bool ok = glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
	glBindFramebuffer(GL_FRAMEBUFFER, 0);
	glFlush(); // the present thread sees the texture
	return ok;
}

// If the screen got another size: frees what nobody holds of the old one.
void Frames::resized(int width, int height) {
	if (width == width_ && height == height_) return;
	width_ = width;
	height_ = height;
	last_ = nullptr;
	main_.post([this, width, height] {
		std::lock_guard lock(mutex_);
		std::erase_if(slots_, [&](std::unique_ptr<Slot> &s) {
			Frame &f = *s->frame;
			if ((f.width == width && f.height == height) || f.busy.load()) return false;
			wl_list_remove(&s->release.link);
			wlr_buffer_drop(&f.base);
			if (!gpu_) return true;
			// A framebuffer can only be deleted in its own context; what is
			// attached to it lives on until then, so these two are leaked on
			// purpose: a few bytes for each change of the screen.
			present_->post([this, texture = f.texture, stencil = f.stencil, pack = f.pack, shared = f.shared]() mutable {
				glDeleteTextures(1, &texture);
				glDeleteRenderbuffers(1, &stencil);
				if (pack) glDeleteBuffers(1, &pack);
				if (shared.bo) gpu_->free_shared(shared);
			});
			return true;
		});
	});
}

// ── with a GPU ────────────────────────────────────────────────────────────

GLuint Frames::begin(int width, int height) {
	if (drawing_) drawing_->busy = false; // Flutter drew nothing after all
	resized(width, height);
	drawing_ = take(width, height);
	return drawing_ ? drawing_->draw_fbo : 0;
}

void Frames::existing_damage(GLuint, FlutterDamage *out) {
	existing_ = {};
	if (drawing_) {
		const pixman_box32_t e = drawing_->stale.extents();
		existing_ = {double(e.x1), double(e.y1), double(e.x2), double(e.y2)};
	}
	out->struct_size = sizeof(*out);
	out->num_rects = 1;
	out->damage = &existing_;
}

static Region region_of(const FlutterDamage &d, int width, int height) {
	Region r;
	for (size_t i = 0; i < d.num_rects; i++) {
		const FlutterRect &q = d.damage[i];
		const int x = int(std::floor(q.left)), y = int(std::floor(q.top));
		r.add(x, y, int(std::ceil(q.right)) - x, int(std::ceil(q.bottom)) - y);
	}
	r.clip(width, height);
	return r;
}

bool Frames::present(const FlutterPresentInfo &info) {
	Frame *f = drawing_;
	drawing_ = nullptr;
	if (!f) return false;
	const Region damage = region_of(info.frame_damage, f->width, f->height);
	f->unread.add(region_of(info.buffer_damage, f->width, f->height));
	f->stale.clear();
	{
		std::lock_guard lock(mutex_);
		for (auto &s : slots_) {
			if (s->frame.get() != f) s->frame->stale.add(damage);
		}
	}
	GLsync fence = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
	glFlush();
	present_->post([this, f, damage, fence] { finish(f, damage, fence); });
	return true;
}

// Present thread.
void Frames::finish(Frame *f, Region damage, GLsync fence) {
	const int64_t start = now_us();
	if (gpu_->shares_buffers()) {
		glClientWaitSync(fence, GL_SYNC_FLUSH_COMMANDS_BIT, 1000000000);
	} else {
		glWaitSync(fence, 0, GL_TIMEOUT_IGNORED);
		read_back(*f);
	}
	glDeleteSync(fence);
	waited_us_ += now_us() - start;
	hand_over(f, std::move(damage));
}

void Frames::read_back(Frame &f) {
	if (f.unread.empty()) return;
	const pixman_box32_t box = f.unread.extents();
	const int w = box.x2 - box.x1, h = box.y2 - box.y1;
	if (!f.read_fbo) {
		glGenFramebuffers(1, &f.read_fbo);
		glBindFramebuffer(GL_READ_FRAMEBUFFER, f.read_fbo);
		glFramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, f.texture, 0);
		glGenBuffers(1, &f.pack);
		glBindBuffer(GL_PIXEL_PACK_BUFFER, f.pack);
		glBufferData(GL_PIXEL_PACK_BUFFER, GLsizeiptr{f.width} * f.height * 4, nullptr, GL_STREAM_READ);
	}
	glBindFramebuffer(GL_READ_FRAMEBUFFER, f.read_fbo);
	glBindBuffer(GL_PIXEL_PACK_BUFFER, f.pack);
	// GL counts rows from below.
	glReadPixels(box.x1, f.height - box.y2, w, h, GL_BGRA_EXT, GL_UNSIGNED_BYTE, nullptr);
	GLsync done = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
	glClientWaitSync(done, GL_SYNC_FLUSH_COMMANDS_BIT, 1000000000);
	glDeleteSync(done);
	const auto *from = static_cast<const uint32_t *>(
		glMapBufferRange(GL_PIXEL_PACK_BUFFER, 0, GLsizeiptr{w} * h * 4, GL_MAP_READ_BIT));
	if (from) {
		const int64_t start = now_us();
		const int band = std::max(32, (1 << 16) / std::max(w, 1)); // 256 KiB or more each
		pool_.run((h + band - 1) / band, [&](size_t i) {
			const int end = std::min<int>(h, int(i + 1) * band);
			for (int y = int(i) * band; y < end; y++) {
				memcpy(f.pixels.data() + size_t(box.y1 + y) * f.width + box.x1, from + size_t(h - 1 - y) * w, size_t(w) * 4);
			}
		});
		copied_us_ += now_us() - start;
		glUnmapBuffer(GL_PIXEL_PACK_BUFFER);
		f.unread.clear();
	}
	glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
}

void Frames::hand_over(Frame *f, Region damage) {
	main_.post([this, f, damage = std::move(damage)] {
		const bool flipped = f->shared.bo != nullptr;
		wlr_buffer_lock(&f->base); // its release makes the frame free again
		deliver_(&f->base, damage, flipped);
		wlr_buffer_unlock(&f->base);
		shown_++;
		const int64_t now = now_us();
		if (now - log_at_ < 1000000) return;
		const int n = shown_.exchange(0);
		wlr_log(WLR_DEBUG, "bridge: %d frames, %.1f ms each until handed over, %.1f ms of it copying", n,
			waited_us_.exchange(0) / 1000.0 / n, copied_us_.exchange(0) / 1000.0 / n);
		log_at_ = now;
	});
}

int Frames::alpha(wlr_buffer *buffer, int x, int y) {
	Frame &f = frame_of(buffer);
	if (x < 0 || y < 0 || x >= f.width || y >= f.height) return 255;
	if (!f.pixels.empty()) return int(f.pixels[size_t(y) * f.width + x] >> 24);
	// The frame is finished, so this is one small read. The compositor has a
	// context of its own on this thread.
	const EGLDisplay display = eglGetCurrentDisplay();
	const EGLContext context = eglGetCurrentContext();
	const EGLSurface draw = eglGetCurrentSurface(EGL_DRAW), read = eglGetCurrentSurface(EGL_READ);
	if (!gpu_->make_current(main_context_)) return 255;
	if (!main_fbo_) glGenFramebuffers(1, &main_fbo_);
	glBindFramebuffer(GL_READ_FRAMEBUFFER, main_fbo_);
	glFramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, f.texture, 0);
	uint8_t pixel[4] = {0, 0, 0, 255};
	glReadPixels(x, f.height - 1 - y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
	glFramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, 0, 0);
	if (context != EGL_NO_CONTEXT) eglMakeCurrent(display, draw, read, context);
	else gpu_->clear_current();
	return pixel[3];
}

// ── without ───────────────────────────────────────────────────────────────

// Flutter always brings the whole screen. The cores compare it with the frame
// before, band by band: only what differs is copied and shown anew.
bool Frames::present_pixels(const void *pixels, size_t row_bytes, int height) {
	const int64_t start = now_us();
	const int width = int(row_bytes / 4);
	resized(width, height);
	Frame *f = take(width, height);
	if (!f) return false;
	const auto *now = static_cast<const uint32_t *>(pixels);
	const uint32_t *before = last_ ? last_->pixels.data() : nullptr;
	constexpr int band = 32;
	struct Span { int top = 0, bottom = 0; };
	std::vector<Span> changed((height + band - 1) / band);
	pool_.run(changed.size(), [&](size_t i) {
		const int top = int(i) * band, bottom = std::min(height, top + band);
		Span s;
		for (int y = top; y < bottom; y++) {
			if (before && !memcmp(now + size_t(y) * width, before + size_t(y) * width, row_bytes)) continue;
			if (s.bottom == 0) s.top = y;
			s.bottom = y + 1;
		}
		changed[i] = s;
	});
	Region damage;
	for (const Span &s : changed) damage.add(0, s.top, width, s.bottom - s.top);
	f->stale.add(damage);
	const pixman_box32_t e = f->stale.extents();
	const int rows = e.y2 - e.y1;
	pool_.run((rows + band - 1) / band, [&](size_t i) {
		const int top = e.y1 + int(i) * band, bottom = std::min(e.y2, top + band);
		memcpy(f->pixels.data() + size_t(top) * width, now + size_t(top) * width, size_t(bottom - top) * row_bytes);
	});
	{
		std::lock_guard lock(mutex_);
		for (auto &s : slots_) {
			if (s->frame.get() != f) s->frame->stale.add(damage);
		}
	}
	f->stale.clear();
	last_ = f;
	const int64_t took = now_us() - start;
	waited_us_ += took;
	copied_us_ += took;
	hand_over(f, std::move(damage));
	return true;
}

} // namespace klara
