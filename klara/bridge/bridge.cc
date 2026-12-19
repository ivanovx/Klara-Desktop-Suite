#include "bridge.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <set>
#include <thread>

#include "frames.h"
#include "gpu.h"
#include "textures.h"
#include "threads.h"
#include "wlr.h"

namespace klara {

struct Bridge::Impl {
	Impl(wl_event_loop *loop, int drm_fd, Events e);
	~Impl();

	const Events events;
	FLUTTER_API_SYMBOL(FlutterEngine) engine = nullptr;
	FlutterRendererConfig config = {};
	std::set<uint32_t> registered; // textures the engine knows

	std::unique_ptr<Gpu> gpu;
	EGLContext raster = EGL_NO_CONTEXT, resource = EGL_NO_CONTEXT;
	// What uses something is below it, so it goes first.
	std::unique_ptr<LoopQueue> main;
	std::unique_ptr<WorkerPool> pool;
	std::unique_ptr<Frames> frames;
	std::unique_ptr<Textures> textures;
};

namespace {

// The engine hands its callbacks the pointer it was started with, which is
// the compositor's.
Bridge::Impl *the;

void use_gl(FlutterOpenGLRendererConfig &c) {
	c.struct_size = sizeof(c);
	c.make_current = [](void *) { return the->gpu->make_current(the->raster); };
	c.clear_current = [](void *) {
		the->gpu->clear_current();
		return true;
	};
	c.make_resource_current = [](void *) { return the->gpu->make_current(the->resource); };
	c.fbo_with_frame_info_callback = [](void *, const FlutterFrameInfo *info) {
		return uint32_t(the->frames->begin(int(info->size.width), int(info->size.height)));
	};
	c.fbo_reset_after_present = true;
	c.populate_existing_damage = [](void *, const intptr_t fbo, FlutterDamage *out) {
		the->frames->existing_damage(GLuint(fbo), out);
	};
	c.present_with_info = [](void *, const FlutterPresentInfo *info) { return the->frames->present(*info); };
	c.gl_proc_resolver = [](void *, const char *name) { return reinterpret_cast<void *>(eglGetProcAddress(name)); };
	c.gl_external_texture_frame_callback = [](void *, int64_t id, size_t, size_t, FlutterOpenGLTexture *out) {
		return the->textures->frame(id, out);
	};
}

} // namespace

Bridge::Impl::Impl(wl_event_loop *loop, int drm_fd, Events e) : events(std::move(e)) {
	const char *choice = getenv("KLARA_RENDERER");
	if (!choice || strcmp(choice, "software")) gpu = Gpu::open(drm_fd, choice && !strcmp(choice, "gl"));
	if (gpu) {
		raster = gpu->new_context();
		resource = gpu->new_context();
	}
	main = std::make_unique<LoopQueue>(loop);
	const unsigned cores = std::max(1u, std::thread::hardware_concurrency());
	pool = std::make_unique<WorkerPool>(std::min(cores - 1, 8u));
	frames = std::make_unique<Frames>(gpu.get(), *main, *pool, [this](wlr_buffer *b, const Region &damage, bool flipped) {
		events.frame(b, damage.get(), flipped);
	});
	if (gpu) {
		textures = std::make_unique<Textures>(*gpu, *main, Textures::Events{
			.ready = [this](uint32_t id, uint32_t serial, int w, int h) {
				if (!engine || !textures) return;
				if (registered.insert(id).second) FlutterEngineRegisterExternalTexture(engine, id);
				FlutterEngineMarkExternalTextureFrameAvailable(engine, id);
				events.content_ready(id, serial, w, h);
			},
			.shown = [this](uint32_t id) { events.content_shown(id); },
		});
		config.type = kOpenGL;
		use_gl(config.open_gl);
	} else {
		config.type = kSoftware;
		config.software.struct_size = sizeof(config.software);
		config.software.surface_present_callback = [](void *, const void *pixels, size_t row_bytes, size_t height) {
			return the->frames->present_pixels(pixels, row_bytes, int(height));
		};
	}
	wlr_log(WLR_INFO, "bridge: Sora is drawn by %s, %s, %u pool threads", gpu ? gpu->name().c_str() : "the CPU",
		!gpu ? "copied where it changed" : gpu->shares_buffers() ? "shown without copying" : "read back for the compositor",
		pool->workers());
}

Bridge::Impl::~Impl() {
	engine = nullptr;
	textures.reset();
	frames.reset();
	pool.reset();
	main.reset();
}

Bridge::Bridge(wl_event_loop *loop, int drm_fd, Events events)
	: impl_(std::make_unique<Impl>(loop, drm_fd, std::move(events))) {
	the = impl_.get();
}

Bridge::~Bridge() {
	impl_.reset(); // threads still use `the` until then
	the = nullptr;
}

const FlutterRendererConfig &Bridge::renderer() const {
	return impl_->config;
}

void Bridge::set_engine(FLUTTER_API_SYMBOL(FlutterEngine) engine) {
	impl_->engine = engine;
}

bool Bridge::has_textures() const {
	return impl_->textures != nullptr;
}

void Bridge::content(uint32_t id, wlr_buffer *buffer, uint32_t serial) {
	if (impl_->textures) impl_->textures->update(id, buffer, serial);
}

void Bridge::forget(uint32_t id) {
	if (!impl_->textures) return;
	impl_->textures->forget(id);
	if (impl_->registered.erase(id) && impl_->engine) FlutterEngineUnregisterExternalTexture(impl_->engine, id);
}

int Bridge::alpha(wlr_buffer *buffer, int x, int y) const {
	return impl_->frames->alpha(buffer, x, y);
}

} // namespace klara
