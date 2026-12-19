#include "gpu.h"

#include <drm_fourcc.h>
#include <fcntl.h>
#include <gbm.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#include <xf86drm.h>

#include <cerrno>
#include <csignal>
#include <cstdlib>
#include <cstring>

namespace klara {

namespace {

PFNEGLGETPLATFORMDISPLAYEXTPROC get_platform_display;
PFNEGLCREATEIMAGEKHRPROC create_image;
PFNEGLDESTROYIMAGEKHRPROC destroy_image;
PFNGLEGLIMAGETARGETTEXTURE2DOESPROC image_target_texture;

template <typename T>
void load(T &fn, const char *name) {
	fn = reinterpret_cast<T>(eglGetProcAddress(name));
}

bool has(const char *list, const char *word) {
	if (!list) return false;
	const size_t n = strlen(word);
	for (const char *p = list; (p = strstr(p, word)); p += n) {
		if ((p == list || p[-1] == ' ') && (p[n] == ' ' || !p[n])) return true;
	}
	return false;
}

// Sets a variable while the driver is chosen; programs started later from
// here must not see it.
class ScopedEnv {
 public:
	ScopedEnv(const char *name, const char *value) : name_(name) { setenv(name, value, 1); }
	~ScopedEnv() { unsetenv(name_); }

 private:
	const char *name_;
};

// One triangle, and whether it arrived. Drivers may only begin to compile
// shaders at the first one.
bool draws() {
	const auto shader = [](GLenum type, const char *source) {
		const GLuint s = glCreateShader(type);
		glShaderSource(s, 1, &source, nullptr);
		glCompileShader(s);
		return s;
	};
	GLuint texture, fbo;
	glGenTextures(1, &texture);
	glBindTexture(GL_TEXTURE_2D, texture);
	glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, 16, 16);
	glGenFramebuffers(1, &fbo);
	glBindFramebuffer(GL_FRAMEBUFFER, fbo);
	glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);
	const GLuint program = glCreateProgram();
	glAttachShader(program, shader(GL_VERTEX_SHADER, "#version 300 es\nvoid main() {"
		"vec2 v = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2); gl_Position = vec4(v * 2. - 1., 0, 1); }"));
	glAttachShader(program, shader(GL_FRAGMENT_SHADER, "#version 300 es\nprecision mediump float;"
		"out vec4 colour; void main() { colour = vec4(1, 0, 1, 1); }"));
	glLinkProgram(program);
	glUseProgram(program);
	glViewport(0, 0, 16, 16);
	glDrawArrays(GL_TRIANGLES, 0, 3);
	uint8_t pixel[4] = {};
	glReadPixels(8, 8, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
	return pixel[0] == 255 && pixel[1] == 0 && pixel[2] == 255 && pixel[3] == 255;
}

// Runs it in another process: a driver that crashes must not take the whole
// session along. Only before there are threads.
template <typename F>
bool survives(F &&test) {
	const pid_t pid = fork();
	if (pid < 0) return false;
	if (pid == 0) {
		const rlimit none = {0, 0};
		setrlimit(RLIMIT_CORE, &none);
		signal(SIGALRM, SIG_DFL);
		alarm(5); // nor may it hang
		_exit(test() ? 0 : 1);
	}
	int status = 0;
	while (waitpid(pid, &status, 0) < 0) {
		if (errno != EINTR) return false;
	}
	if (WIFSIGNALED(status)) wlr_log(WLR_ERROR, "bridge: the GPU driver of WSL crashes when it draws (signal %d); an update of the graphics driver in Windows may help", WTERMSIG(status));
	return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

} // namespace

std::unique_ptr<Gpu> Gpu::open(int drm_fd, bool allow_cpu) {
	load(get_platform_display, "eglGetPlatformDisplayEXT");
	load(create_image, "eglCreateImageKHR");
	load(destroy_image, "eglDestroyImageKHR");
	load(image_target_texture, "glEGLImageTargetTexture2DOES");
	if (!get_platform_display) return nullptr;

	if (drm_fd >= 0) {
		std::unique_ptr<Gpu> g(new Gpu);
		char *node = drmGetRenderDeviceNameFromFd(drm_fd);
		g->fd_ = node ? ::open(node, O_RDWR | O_CLOEXEC) : -1;
		free(node);
		if (g->fd_ >= 0) g->gbm_ = gbm_create_device(g->fd_);
		if (g->gbm_ && create_image && image_target_texture &&
				g->start(get_platform_display(EGL_PLATFORM_GBM_KHR, g->gbm_, nullptr))) {
			// Find out now whether it works, not at the first frame.
			if (auto s = g->new_shared(64, 64)) {
				g->free_shared(*s);
				return g;
			}
			wlr_log(WLR_ERROR, "bridge: no buffers shared with the compositor; frames are copied");
		}
	}

	// No window and no device named: Mesa takes what it finds.
	const auto any = [] { return get_platform_display(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, nullptr); };
	if (access("/dev/dxg", R_OK | W_OK) == 0 && !getenv("GALLIUM_DRIVER")) {
		// WSL: the GPU of Windows. Mesa does not look there by itself.
		ScopedEnv driver("GALLIUM_DRIVER", "d3d12");
		const auto start = [&]() -> std::unique_ptr<Gpu> {
			std::unique_ptr<Gpu> g(new Gpu);
			if (g->start(any()) && g->name_.rfind("D3D12", 0) == 0 && g->name_.find("Basic Render") == std::string::npos) return g;
			return nullptr;
		};
		const bool works = survives([&] {
			auto g = start();
			return g && g->make_current(g->first_) && draws();
		});
		if (works) {
			if (auto g = start()) return g;
		}
	}
	std::unique_ptr<Gpu> g(new Gpu);
	if (!g->start(any())) return nullptr;
	const bool cpu = g->name_.find("llvmpipe") != std::string::npos || g->name_.find("softpipe") != std::string::npos;
	if (cpu && !allow_cpu) return nullptr;
	return g;
}

bool Gpu::start(EGLDisplay display) {
	if (display == EGL_NO_DISPLAY || !eglInitialize(display, nullptr, nullptr)) return false;
	display_ = display;
	const char *ext = eglQueryString(display, EGL_EXTENSIONS);
	if (!has(ext, "EGL_KHR_no_config_context") && !has(ext, "EGL_MESA_configless_context")) return false;
	if (!has(ext, "EGL_KHR_surfaceless_context")) return false;
	if (gbm_ && !has(ext, "EGL_EXT_image_dma_buf_import")) return false;
	modifiers_ = has(ext, "EGL_EXT_image_dma_buf_import_modifiers");
	if (!eglBindAPI(EGL_OPENGL_ES_API)) return false;
	first_ = new_context();
	if (first_ == EGL_NO_CONTEXT || !make_current(first_)) return false;
	name_ = reinterpret_cast<const char *>(glGetString(GL_RENDERER));
	const char *gl = reinterpret_cast<const char *>(glGetString(GL_EXTENSIONS));
	const bool ok = has(gl, "GL_EXT_texture_format_BGRA8888") && has(gl, "GL_EXT_read_format_bgra");
	if (!ok) wlr_log(WLR_ERROR, "bridge: %s lacks BGRA textures", name_.c_str());
	clear_current();
	return ok;
}

Gpu::~Gpu() {
	if (display_ != EGL_NO_DISPLAY) {
		clear_current();
		for (EGLContext c : contexts_) eglDestroyContext(display_, c);
		// Not eglTerminate: wlroots may use the same display.
	}
	if (gbm_) gbm_device_destroy(gbm_);
	if (fd_ >= 0) close(fd_);
}

EGLContext Gpu::new_context() {
	const EGLint attribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
	EGLContext c = eglCreateContext(display_, EGL_NO_CONFIG_KHR, first_, attribs);
	if (c != EGL_NO_CONTEXT) contexts_.push_back(c);
	return c;
}

bool Gpu::make_current(EGLContext context) {
	eglBindAPI(EGL_OPENGL_ES_API); // is per thread
	return eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, context);
}

void Gpu::clear_current() {
	eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
}

std::optional<Gpu::Shared> Gpu::new_shared(int width, int height) {
	Shared s;
	// Tiled as the driver likes it; its modifier goes along in the dmabuf.
	s.bo = gbm_bo_create(gbm_, width, height, GBM_FORMAT_ARGB8888, GBM_BO_USE_RENDERING);
	if (!s.bo) return std::nullopt;
	wlr_dmabuf_attributes &d = s.dmabuf;
	d.width = width;
	d.height = height;
	d.format = DRM_FORMAT_ARGB8888;
	d.modifier = gbm_bo_get_modifier(s.bo);
	const int planes = gbm_bo_get_plane_count(s.bo);
	bool ok = planes > 0 && planes <= WLR_DMABUF_MAX_PLANES;
	for (int i = 0; ok && i < planes; i++) {
		d.fd[i] = gbm_bo_get_fd_for_plane(s.bo, i);
		if (d.fd[i] < 0) {
			ok = false;
			break;
		}
		d.n_planes = i + 1;
		d.offset[i] = gbm_bo_get_offset(s.bo, i);
		d.stride[i] = gbm_bo_get_stride_for_plane(s.bo, i);
	}
	if (ok) s.image = import(d);
	if (s.image == EGL_NO_IMAGE_KHR) {
		free_shared(s);
		return std::nullopt;
	}
	return s;
}

void Gpu::free_shared(Shared &s) {
	if (s.image != EGL_NO_IMAGE_KHR) free_image(s.image);
	for (int i = 0; i < s.dmabuf.n_planes; i++) close(s.dmabuf.fd[i]);
	if (s.bo) gbm_bo_destroy(s.bo);
	s = {};
}

EGLImageKHR Gpu::import(const wlr_dmabuf_attributes &d) {
	if (!create_image) return EGL_NO_IMAGE_KHR;
	static const EGLint keys[WLR_DMABUF_MAX_PLANES][5] = {
		{EGL_DMA_BUF_PLANE0_FD_EXT, EGL_DMA_BUF_PLANE0_OFFSET_EXT, EGL_DMA_BUF_PLANE0_PITCH_EXT,
			EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT},
		{EGL_DMA_BUF_PLANE1_FD_EXT, EGL_DMA_BUF_PLANE1_OFFSET_EXT, EGL_DMA_BUF_PLANE1_PITCH_EXT,
			EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT, EGL_DMA_BUF_PLANE1_MODIFIER_HI_EXT},
		{EGL_DMA_BUF_PLANE2_FD_EXT, EGL_DMA_BUF_PLANE2_OFFSET_EXT, EGL_DMA_BUF_PLANE2_PITCH_EXT,
			EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT, EGL_DMA_BUF_PLANE2_MODIFIER_HI_EXT},
		{EGL_DMA_BUF_PLANE3_FD_EXT, EGL_DMA_BUF_PLANE3_OFFSET_EXT, EGL_DMA_BUF_PLANE3_PITCH_EXT,
			EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT, EGL_DMA_BUF_PLANE3_MODIFIER_HI_EXT},
	};
	std::vector<EGLint> a = {
		EGL_WIDTH, d.width, EGL_HEIGHT, d.height,
		EGL_LINUX_DRM_FOURCC_EXT, static_cast<EGLint>(d.format), EGL_IMAGE_PRESERVED_KHR, EGL_TRUE,
	};
	for (int i = 0; i < d.n_planes; i++) {
		const EGLint *k = keys[i];
		a.insert(a.end(), {k[0], d.fd[i], k[1], static_cast<EGLint>(d.offset[i]), k[2], static_cast<EGLint>(d.stride[i])});
		if (modifiers_ && d.modifier != DRM_FORMAT_MOD_INVALID) {
			a.insert(a.end(), {k[3], static_cast<EGLint>(d.modifier & 0xffffffff), k[4], static_cast<EGLint>(d.modifier >> 32)});
		}
	}
	a.push_back(EGL_NONE);
	return create_image(display_, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, a.data());
}

void Gpu::free_image(EGLImageKHR image) {
	destroy_image(display_, image);
}

void Gpu::bind_image(EGLImageKHR image) {
	image_target_texture(GL_TEXTURE_2D, image);
}

} // namespace klara
