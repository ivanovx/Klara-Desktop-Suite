// EGL without a window: one display, contexts that share their objects.
#pragma once

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "wlr.h"

struct gbm_bo;
struct gbm_device;

namespace klara {

class Gpu {
 public:
	// With a drm_fd: that GPU, buffers shared with the compositor. Without:
	// whatever GPU there is. `allow_cpu` takes GL drawn by the CPU too.
	static std::unique_ptr<Gpu> open(int drm_fd, bool allow_cpu);
	~Gpu();

	EGLContext new_context();
	bool make_current(EGLContext context);
	void clear_current();
	const std::string &name() const { return name_; }

	// Frames can go to the compositor without being copied.
	bool shares_buffers() const { return gbm_ != nullptr; }

	struct Shared { // a buffer both sides see
		gbm_bo *bo = nullptr;
		wlr_dmabuf_attributes dmabuf = {};
		EGLImageKHR image = EGL_NO_IMAGE_KHR;
	};
	std::optional<Shared> new_shared(int width, int height);
	void free_shared(Shared &s);
	EGLImageKHR import(const wlr_dmabuf_attributes &dmabuf);
	void free_image(EGLImageKHR image);
	static void bind_image(EGLImageKHR image); // to the bound GL_TEXTURE_2D

 private:
	Gpu() = default;
	bool start(EGLDisplay display);
	EGLDisplay display_ = EGL_NO_DISPLAY;
	EGLContext first_ = EGL_NO_CONTEXT;
	std::vector<EGLContext> contexts_;
	gbm_device *gbm_ = nullptr;
	int fd_ = -1;
	bool modifiers_ = false;
	std::string name_;
};

} // namespace klara
