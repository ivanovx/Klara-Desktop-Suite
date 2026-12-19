// The bridge without Flutter and without a compositor.
#include <wayland-server-core.h>

#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <numeric>
#include <thread>
#include <vector>

#include "frames.h"
#include "textures.h"

using namespace klara;

#define CHECK(x) \
	do { \
		if (!(x)) { \
			fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #x); \
			exit(1); \
		} \
	} while (0)

static void pool_does_everything_once() {
	WorkerPool pool(3);
	auto work = [&] {
		for (int round = 0; round < 200; round++) {
			std::vector<std::atomic<int>> hits(97);
			pool.run(hits.size(), [&](size_t i) { hits[i]++; });
			for (auto &h : hits) CHECK(h == 1);
		}
	};
	std::thread a(work), b(work);
	work();
	a.join();
	b.join();
	pool.run(0, [](size_t) { CHECK(false); });
	WorkerPool none(0);
	int n = 0;
	none.run(5, [&](size_t) { n++; });
	CHECK(n == 5);
}

static void tasks_keep_their_order() {
	std::vector<int> seen;
	{
		TaskThread t("test", [&] { seen.push_back(-1); }, [&] { seen.push_back(100); });
		for (int i = 0; i < 100; i++) t.post([&, i] { seen.push_back(i); });
	}
	std::vector<int> want(102);
	std::iota(want.begin(), want.end(), -1);
	CHECK(seen == want);
}

static void loops_answer_each_other() {
	wl_event_loop *loop = wl_event_loop_create();
	{
		LoopQueue main(loop);
		const auto here = std::this_thread::get_id();
		std::vector<int> seen; // only touched here
		int last = 0;
		{
			LoopThread thread("test");
			for (int i = 0; i < 100; i++) {
				thread.post([&, i] {
					CHECK(std::this_thread::get_id() != here);
					main.post([&, i] {
						CHECK(std::this_thread::get_id() == here);
						seen.push_back(i);
					});
				});
			}
			while (seen.size() < 100) wl_event_loop_dispatch(loop, 1000);
			// Posted right before the end, still done.
			thread.post([&] { last = 1; });
		}
		CHECK(last == 1);
		std::vector<int> want(100);
		std::iota(want.begin(), want.end(), 0);
		CHECK(seen == want);
	}
	wl_event_loop_destroy(loop);
}

// What the compositor does with frames.
struct Screen {
	wl_event_loop *loop = wl_event_loop_create();
	LoopQueue main{loop};
	WorkerPool pool{3};
	wlr_buffer *shown = nullptr;
	pixman_box32_t damage = {};
	int count = 0;

	void show(wlr_buffer *b, const Region &d) {
		wlr_buffer_lock(b);
		if (shown) wlr_buffer_unlock(shown);
		shown = b;
		damage = d.extents();
		count++;
	}
	void wait_for(int n) {
		while (count < n) wl_event_loop_dispatch(loop, 1000);
	}
	uint32_t pixel(int x, int y) {
		void *data;
		uint32_t format;
		size_t stride;
		CHECK(wlr_buffer_begin_data_ptr_access(shown, WLR_BUFFER_DATA_PTR_ACCESS_READ, &data, &format, &stride));
		const uint32_t p = static_cast<uint32_t *>(data)[y * stride / 4 + x];
		wlr_buffer_end_data_ptr_access(shown);
		return p;
	}
	bool damaged(int x1, int y1, int x2, int y2) const {
		return damage.x1 == x1 && damage.y1 == y1 && damage.x2 == x2 && damage.y2 == y2;
	}
};

static void frames_of_the_cpu() {
	Screen s;
	{
		Frames frames(nullptr, s.main, s.pool, [&](wlr_buffer *b, const Region &d, bool flipped) {
			CHECK(!flipped);
			s.show(b, d);
		});
		const int w = 300, h = 200;
		std::vector<uint32_t> px(w * h, 0xff102030);
		CHECK(frames.present_pixels(px.data(), w * 4, h));
		s.wait_for(1);
		CHECK(s.damaged(0, 0, w, h));
		// Every frame changes one row; buffers come back with old content.
		for (int i = 0; i < 20; i++) {
			const int y = i * 9 + 3;
			px[y * w + 7] = 0x00000000 + i;
			CHECK(frames.present_pixels(px.data(), w * 4, h));
			s.wait_for(2 + i);
			CHECK(s.damaged(0, y, w, y + 1));
			for (int j = 0; j <= i; j++) CHECK(s.pixel(7, j * 9 + 3) == uint32_t(j));
			CHECK(s.pixel(8, y) == 0xff102030);
			CHECK(frames.alpha(s.shown, 7, y) == 0 && frames.alpha(s.shown, 8, y) == 255);
		}
		// Another size.
		std::vector<uint32_t> small(64 * 64, 0xff00ff00);
		CHECK(frames.present_pixels(small.data(), 64 * 4, 64));
		s.wait_for(22);
		CHECK(s.damaged(0, 0, 64, 64) && s.pixel(63, 63) == 0xff00ff00);
		wlr_buffer_unlock(s.shown);
	}
}

static bool frames_of_the_gpu() {
	auto gpu = Gpu::open(-1, true);
	if (!gpu) return false;
	printf("GPU: %s\n", gpu->name().c_str());
	Screen s;
	const EGLContext raster = gpu->new_context();
	{
		Frames frames(gpu.get(), s.main, s.pool, [&](wlr_buffer *b, const Region &d, bool) { s.show(b, d); });
		CHECK(gpu->make_current(raster));
		const int w = 320, h = 240;
		for (int i = 0; i < 12; i++) {
			const GLuint fbo = frames.begin(w, h);
			CHECK(fbo != 0);
			FlutterDamage old;
			frames.existing_damage(fbo, &old);
			FlutterRect stale = old.damage[0];
			glBindFramebuffer(GL_FRAMEBUFFER, fbo);
			glEnable(GL_SCISSOR_TEST);
			if (stale.right > stale.left) { // as Flutter: all that is old, anew
				glScissor(int(stale.left), h - int(stale.bottom), int(stale.right - stale.left), int(stale.bottom - stale.top));
				glClearColor(0, 0, 1, 1);
				glClear(GL_COLOR_BUFFER_BIT);
				for (int j = 0; j < i; j++) {
					glScissor(10, h - (j * 10 + 5), 4, 4);
					glClearColor(1, 0, 0, 0);
					glClear(GL_COLOR_BUFFER_BIT);
				}
			}
			const int y = i * 10 + 1;
			glScissor(10, h - (y + 4), 4, 4);
			glClearColor(1, 0, 0, 0);
			glClear(GL_COLOR_BUFFER_BIT);
			FlutterRect changed = i ? FlutterRect{10, double(y), 14, double(y + 4)} : FlutterRect{0, 0, double(w), double(h)};
			FlutterRect drawn = changed;
			if (stale.right > stale.left) drawn = {0, 0, double(w), double(h)};
			const FlutterPresentInfo info = {
				.struct_size = sizeof(info), .fbo_id = fbo,
				.frame_damage = {sizeof(FlutterDamage), 1, &changed}, .buffer_damage = {sizeof(FlutterDamage), 1, &drawn},
			};
			CHECK(frames.present(info));
			s.wait_for(i + 1);
			for (int j = 0; j <= i; j++) {
				CHECK(s.pixel(11, j * 10 + 2) == 0x00ff0000);
				CHECK(frames.alpha(s.shown, 11, j * 10 + 2) == 0);
				CHECK(s.pixel(11, j * 10 + 7) == 0xff0000ff);
			}
			if (i) CHECK(s.damaged(10, y, 14, y + 4));
		}
		wlr_buffer_unlock(s.shown);
		gpu->clear_current();
	}
	return true;
}

// Pixels as a client buffer.
struct Picture {
	wlr_buffer base;
	std::vector<uint32_t> px;
	Picture(int w, int h, uint32_t colour) : px(w * h, colour) {
		static const wlr_buffer_impl impl = {
			.destroy = [](wlr_buffer *) {},
			.begin_data_ptr_access = [](wlr_buffer *b, uint32_t, void **data, uint32_t *format, size_t *stride) {
				*data = reinterpret_cast<Picture *>(b)->px.data();
				*format = 0x34325241; // AR24
				*stride = size_t(b->width) * 4;
				return true;
			},
			.end_data_ptr_access = [](wlr_buffer *) {},
		};
		wlr_buffer_init(&base, &impl, w, h);
	}
};

static void clients_as_textures() {
	auto gpu = Gpu::open(-1, true);
	if (!gpu) return;
	Screen s;
	int ready = 0, shown = 0;
	const EGLContext raster = gpu->new_context();
	Textures textures(*gpu, s.main, {
		.ready = [&](uint32_t id, uint32_t serial, int w, int h) {
			CHECK(id == 5 && serial == uint32_t(ready) && w == 40 + ready % 2 && h == 30);
			ready++;
		},
		.shown = [&](uint32_t) { shown++; },
	});
	CHECK(gpu->make_current(raster));
	GLuint fbo;
	glGenFramebuffers(1, &fbo);
	glBindFramebuffer(GL_FRAMEBUFFER, fbo);
	FlutterOpenGLTexture held = {};
	CHECK(!textures.frame(5, &held));
	for (int i = 0; i < 10; i++) {
		Picture p(40 + i % 2, 30, 0xff000000 | (i * 20) << 16 | 0x55);
		textures.update(5, &p.base, uint32_t(i));
		while (ready <= i || p.base.n_locks) wl_event_loop_dispatch(s.loop, 1000);
		FlutterOpenGLTexture t = {};
		CHECK(textures.frame(5, &t));
		if (held.name) held.destruction_callback(held.user_data); // Flutter lets go of the one before late
		held = t;
		glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t.name, 0);
		uint8_t px[4];
		glReadPixels(39, 29, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
		CHECK(px[0] == i * 20 && px[1] == 0 && px[2] == 0x55 && px[3] == 255);
		while (shown <= i) wl_event_loop_dispatch(s.loop, 1000);
	}
	textures.forget(5);
	FlutterOpenGLTexture none = {};
	CHECK(!textures.frame(5, &none));
	held.destruction_callback(held.user_data);
	gpu->clear_current();
}

int main() {
	pool_does_everything_once();
	tasks_keep_their_order();
	loops_answer_each_other();
	frames_of_the_cpu();
	if (frames_of_the_gpu()) clients_as_textures();
	else printf("no GL here, that part was skipped\n");
}
