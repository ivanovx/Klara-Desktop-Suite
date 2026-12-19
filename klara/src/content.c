// Pictures of client windows for Sora.
//
// A settled window is shown by the compositor itself, through a hole in
// Sora's frame. For everything else (opening, closing, the Dock, Exposé, a
// sliding Space, glass above it) Sora draws the window, and for that it needs
// the pixels. Sora lists the clients it wants in "layout" (see shell.c); each
// of them is rendered into a buffer, with its subsurfaces and without the
// shadow it draws around itself, and sent whenever it changed.
//
// Channel "klara/content", binary, native byte order:
//   u32 id, u32 serial, u32 width, u32 height, u32 scale,
//   u32 reserved[3]
//   width × height × 4 bytes premultiplied BGRA
// `serial` is that of the last layout seen before the picture was taken. Sora
// answers when it has the picture; until then no other is sent for the same
// client, only the newest content after that. A client that is not shown
// otherwise gets its frame callbacks from these answers.
#define _GNU_SOURCE
#include <drm_fourcc.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <wlr/render/allocator.h>
#include <wlr/render/drm_format_set.h>
#include <wlr/render/pass.h>
#include <wlr/render/wlr_renderer.h>
#include <wlr/render/wlr_texture.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_output.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/types/wlr_subcompositor.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/util/log.h>

#include "server.h"

enum { HEADER = 32, MAX_SIDE = 16384 };
// Only the corners of other windows need it: a glimpse is enough.
static const int SLOW_MS = 250;

struct surface_watch {
	struct wl_list link;
	struct klara_toplevel *toplevel;
	struct wlr_surface *surface;
	struct wl_listener commit, new_subsurface, destroy;
};

static int64_t now_us(void) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (int64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

static int64_t now_ms(void) {
	return now_us() / 1000;
}

// ── rendering ─────────────────────────────────────────────────────────────

struct paint {
	struct wlr_render_pass *pass;
	struct wlr_box geo;
	int scale;
	bool any;
};

static void paint_surface(struct wlr_surface *surface, int sx, int sy, void *data) {
	struct paint *p = data;
	struct wlr_texture *texture = wlr_surface_get_texture(surface);
	if (!texture) return;
	struct wlr_render_texture_options o = {
		.texture = texture,
		.dst_box = {
			.x = (sx - p->geo.x) * p->scale, .y = (sy - p->geo.y) * p->scale,
			.width = surface->current.width * p->scale, .height = surface->current.height * p->scale,
		},
		.transform = wlr_output_transform_invert(surface->current.transform),
	};
	wlr_surface_get_buffer_source_box(surface, &o.src_box);
	wlr_render_pass_add_texture(p->pass, &o);
	p->any = true;
}

static struct wlr_buffer *new_buffer(struct klara_server *s, int w, int h) {
	// Drivers differ in what they let us render to and read back.
	uint64_t modifiers[] = {DRM_FORMAT_MOD_LINEAR, DRM_FORMAT_MOD_INVALID};
	for (int i = 0; i < 2; i++) {
		const struct wlr_drm_format format = {
			.format = DRM_FORMAT_ARGB8888, .len = 1, .capacity = 1, .modifiers = &modifiers[i],
		};
		struct wlr_buffer *b = wlr_allocator_create_buffer(s->allocator, w, h, &format);
		if (b) return b;
	}
	return NULL;
}

// The window as it is now, in t->content.buffer. False if there is nothing.
static bool render(struct klara_toplevel *t) {
	struct klara_server *s = t->server;
	struct wlr_surface *root = t->xdg->base->surface;
	struct paint p = {.scale = root->current.scale > 0 ? root->current.scale : 1};
	wlr_xdg_surface_get_geometry(t->xdg->base, &p.geo);
	int w = p.geo.width * p.scale, h = p.geo.height * p.scale;
	if (w <= 0 || h <= 0 || w > MAX_SIDE || h > MAX_SIDE) return false;
	struct wlr_buffer *b = t->content.buffer;
	if (!b || b->width != w || b->height != h) {
		if (b) wlr_buffer_drop(b);
		t->content.buffer = b = new_buffer(s, w, h);
		if (!b) return false;
	}
	p.pass = wlr_renderer_begin_buffer_pass(s->renderer, b, NULL);
	if (!p.pass) return false;
	wlr_render_pass_add_rect(p.pass, &(struct wlr_render_rect_options){
		.box = {.width = w, .height = h}, .blend_mode = WLR_RENDER_BLEND_MODE_NONE});
	wlr_surface_for_each_surface(root, paint_surface, &p);
	return wlr_render_pass_submit(p.pass) && p.any;
}

// ── sending ───────────────────────────────────────────────────────────────

struct answer {
	struct klara_server *server;
	uint32_t id;
	int64_t sent_us;
};

static void send_done(struct wlr_surface *surface, int sx, int sy, void *data) {
	(void)sx; (void)sy;
	wlr_surface_send_frame_done(surface, data);
}

static void on_answer(const uint8_t *data, size_t size, void *user_data) {
	(void)data; (void)size;
	struct answer *a = user_data;
	struct klara_toplevel *t = shell_toplevel_by_id(a->server, a->id);
	wlr_log(WLR_DEBUG, "klara: picture of %u shown after %.1f ms", a->id, (now_us() - a->sent_us) / 1000.0);
	free(a);
	if (!t) return;
	t->content.in_flight = false;
	if (t->mapped && t->content.wanted && !t->placed) {
		struct timespec now;
		clock_gettime(CLOCK_MONOTONIC, &now);
		wlr_surface_for_each_surface(t->xdg->base->surface, send_done, &now);
	}
	if (t->content.dirty) content_changed(t);
}

static void send_picture(struct klara_toplevel *t) {
	struct klara_server *s = t->server;
	const int64_t start = now_us();
	t->content.dirty = false;
	if (!render(t)) return;
	struct wlr_buffer *b = t->content.buffer;
	size_t stride = (size_t)b->width * 4, size = HEADER + stride * b->height;
	uint8_t *msg = calloc(1, size);
	if (!msg) return;
	const int scale = t->xdg->base->surface->current.scale;
	const uint32_t head[] = {t->id, s->layout_serial, (uint32_t)b->width, (uint32_t)b->height,
		scale > 0 ? (uint32_t)scale : 1};
	memcpy(msg, head, sizeof(head));
	bool ok = wlr_renderer_begin_with_buffer(s->renderer, b);
	if (ok) {
		ok = wlr_renderer_read_pixels(s->renderer, DRM_FORMAT_ARGB8888, stride, b->width, b->height,
			0, 0, 0, 0, msg + HEADER);
		wlr_renderer_end(s->renderer);
	}
	if (ok) {
		struct answer *a = calloc(1, sizeof(*a));
		*a = (struct answer){s, t->id, now_us()};
		t->content.in_flight = flutter_send_binary(s, "klara/content", msg, size, on_answer, a);
		if (!t->content.in_flight) free(a);
		t->content.sent_ms = now_ms();
		wlr_log(WLR_DEBUG, "klara: picture of %u, %dx%d, took %.1f ms", t->id, b->width, b->height, (now_us() - start) / 1000.0);
	} else {
		static bool told;
		if (!told) wlr_log(WLR_ERROR, "klara: this renderer does not give pixels back; windows stay blank in animations");
		told = true;
	}
	free(msg);
}

static int on_slow_timer(void *data) {
	struct klara_server *s = data;
	struct klara_toplevel *t;
	wl_list_for_each(t, &s->toplevels, link) {
		if (t->content.dirty) content_changed(t);
	}
	return 0;
}

void content_changed(struct klara_toplevel *t) {
	struct klara_server *s = t->server;
	t->content.dirty = t->content.wanted;
	if (!t->content.wanted || !t->mapped || t->content.in_flight || s->locked) return;
	if (t->content.slow) {
		int64_t wait = t->content.sent_ms + SLOW_MS - now_ms();
		if (wait > 0) {
			wl_event_source_timer_update(s->content_timer, (int)wait + 1);
			return;
		}
	}
	send_picture(t);
}

void content_want(struct klara_toplevel *t, bool wanted, bool slow) {
	bool news = wanted && (!t->content.wanted || (t->content.slow && !slow));
	t->content.wanted = wanted;
	t->content.slow = slow;
	if (!wanted) {
		t->content.dirty = false;
		if (t->content.buffer) wlr_buffer_drop(t->content.buffer);
		t->content.buffer = NULL;
	}
	if (news) {
		t->content.sent_ms = 0;
		content_changed(t);
	}
}

void content_mapped(struct klara_toplevel *t) {
	t->content.wanted = true;
	t->content.slow = false;
	send_picture(t); // Sora opens the window with it
}

struct wlr_buffer *content_unmapped(struct klara_toplevel *t) {
	// The last picture is for the window that fades out. While locked there
	// is none to see.
	struct wlr_buffer *b = NULL;
	if (!t->server->locked && (t->placed || t->content.wanted)) {
		send_picture(t);
		b = t->content.buffer;
		t->content.buffer = NULL;
	}
	content_want(t, false, false);
	return b;
}

// ── surfaces of a window ──────────────────────────────────────────────────

static void watch(struct klara_toplevel *t, struct wlr_surface *surface);

static void on_commit(struct wl_listener *l, void *data) {
	(void)data;
	struct surface_watch *w = wl_container_of(l, w, commit);
	struct klara_toplevel *t = w->toplevel;
	if (!t->content.wanted) return;
	// On screen the scene paces it; otherwise the answer does, so it gets one.
	if (t->placed && !pixman_region32_not_empty(&w->surface->buffer_damage)) return;
	content_changed(t);
}

static void on_new_subsurface(struct wl_listener *l, void *data) {
	struct surface_watch *w = wl_container_of(l, w, new_subsurface);
	struct wlr_subsurface *sub = data;
	watch(w->toplevel, sub->surface);
}

static void unwatch(struct surface_watch *w) {
	wl_list_remove(&w->link);
	wl_list_remove(&w->commit.link);
	wl_list_remove(&w->new_subsurface.link);
	wl_list_remove(&w->destroy.link);
	free(w);
}

static void on_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct surface_watch *w = wl_container_of(l, w, destroy);
	struct klara_toplevel *t = w->toplevel;
	unwatch(w);
	content_changed(t);
}

static void watch(struct klara_toplevel *t, struct wlr_surface *surface) {
	struct surface_watch *w;
	wl_list_for_each(w, &t->content.surfaces, link) {
		if (w->surface == surface) return;
	}
	w = calloc(1, sizeof(*w));
	w->toplevel = t;
	w->surface = surface;
	w->commit.notify = on_commit;
	wl_signal_add(&surface->events.commit, &w->commit);
	w->new_subsurface.notify = on_new_subsurface;
	wl_signal_add(&surface->events.new_subsurface, &w->new_subsurface);
	w->destroy.notify = on_destroy;
	wl_signal_add(&surface->events.destroy, &w->destroy);
	wl_list_insert(&t->content.surfaces, &w->link);
	struct wlr_subsurface *sub;
	wl_list_for_each(sub, &surface->current.subsurfaces_below, current.link) watch(t, sub->surface);
	wl_list_for_each(sub, &surface->current.subsurfaces_above, current.link) watch(t, sub->surface);
}

void content_attach(struct klara_toplevel *t) {
	wl_list_init(&t->content.surfaces);
	watch(t, t->xdg->base->surface);
}

void content_detach(struct klara_toplevel *t) {
	struct surface_watch *w, *tmp;
	wl_list_for_each_safe(w, tmp, &t->content.surfaces, link) unwatch(w);
	if (t->content.buffer) wlr_buffer_drop(t->content.buffer);
	t->content.buffer = NULL;
}

void content_unlocked(struct klara_server *s) {
	on_slow_timer(s);
}

void content_init(struct klara_server *s) {
	s->content_timer = wl_event_loop_add_timer(s->loop, on_slow_timer, s);
}
