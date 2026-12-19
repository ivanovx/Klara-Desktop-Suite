// The Flutter engine inside Klara: renderer, task runner, input and
// platform channels.
//
// Rendering uses the engine's software renderer for now: every frame arrives
// as a premultiplied ARGB8888 pixel buffer on the raster thread, is handed to
// the main thread and shown as a wlr_scene_buffer. It works on any wlroots
// renderer (also pixman, e.g. under WSLg). Client windows that Sora draws
// reach it as pixels too (content.c). A GL path (Flutter renders into a
// dmabuf we scan out, client buffers become external textures) would save
// these copies.
#define _GNU_SOURCE
#include <drm_fourcc.h>
#include <linux/input-event-codes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <time.h>
#include <unistd.h>
#include <wlr/interfaces/wlr_buffer.h>
#include <wlr/types/wlr_keyboard.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/util/log.h>

#include "server.h"

// ── frame buffer ───────────────────────────────────────────────────────────

static void frame_destroy(struct wlr_buffer *wlr) {
	struct klara_frame *f = wl_container_of(wlr, f, base);
	free(f->data);
	free(f);
}

static bool frame_begin_access(struct wlr_buffer *wlr, uint32_t flags, void **data,
		uint32_t *format, size_t *stride) {
	struct klara_frame *f = wl_container_of(wlr, f, base);
	if (flags & WLR_BUFFER_DATA_PTR_ACCESS_WRITE) return false;
	*data = f->data;
	*format = DRM_FORMAT_ARGB8888;
	*stride = f->stride;
	return true;
}

static void frame_end_access(struct wlr_buffer *wlr) {
	(void)wlr;
}

static const struct wlr_buffer_impl frame_impl = {
	.destroy = frame_destroy,
	.begin_data_ptr_access = frame_begin_access,
	.end_data_ptr_access = frame_end_access,
};

// Raster thread: copy the frame and wake the main loop.
static bool on_present(void *user_data, const void *allocation, size_t row_bytes, size_t height) {
	struct klara_server *s = user_data;
	size_t size = row_bytes * height;
	void *copy = malloc(size);
	if (!copy) return false;
	memcpy(copy, allocation, size);
	pthread_mutex_lock(&s->lock);
	free(s->pending_pixels);
	s->pending_pixels = copy;
	s->pending_w = (int)(row_bytes / 4);
	s->pending_h = (int)height;
	pthread_mutex_unlock(&s->lock);
	uint64_t one = 1;
	if (write(s->wake_fd, &one, sizeof(one)) < 0) { /* loop is awake anyway */ }
	return true;
}

static void show_pending_frame(struct klara_server *s) {
	pthread_mutex_lock(&s->lock);
	void *pixels = s->pending_pixels;
	int w = s->pending_w, h = s->pending_h;
	s->pending_pixels = NULL;
	pthread_mutex_unlock(&s->lock);
	if (!pixels) return;

	struct klara_frame *f = calloc(1, sizeof(*f));
	f->data = pixels;
	f->width = w;
	f->height = h;
	f->stride = (size_t)w * 4;
	wlr_buffer_init(&f->base, &frame_impl, w, h);

	wlr_scene_buffer_set_buffer(s->flutter_node, &f->base);
	wlr_scene_buffer_set_dest_size(s->flutter_node, s->width, s->height);
	// Keep the frame for hit testing (alpha = hole?) until the next one.
	wlr_buffer_lock(&f->base);
	wlr_buffer_drop(&f->base); // we are done producing it
	if (s->current_frame) wlr_buffer_unlock(&s->current_frame->base);
	s->current_frame = f;
	s->frames_shown++;
	shell_frame_shown(s);
}

int flutter_alpha_at(struct klara_server *s, double x, double y) {
	struct klara_frame *f = s->current_frame;
	if (!f) return 255;
	int px = (int)(x * f->width / (s->width ? s->width : 1));
	int py = (int)(y * f->height / (s->height ? s->height : 1));
	if (px < 0 || py < 0 || px >= f->width || py >= f->height) return 255;
	const uint8_t *p = (const uint8_t *)f->data + (size_t)py * f->stride + (size_t)px * 4;
	return p[3]; // ARGB8888 little endian: B G R A
}

// ── platform task runner (the Wayland main thread) ──────────────────────────

static uint64_t now_nanos(void) {
	return FlutterEngineGetCurrentTime();
}

static bool runs_on_current_thread(void *user_data) {
	struct klara_server *s = user_data;
	return pthread_equal(pthread_self(), s->main_thread);
}

static void post_task(FlutterTask task, uint64_t target, void *user_data) {
	struct klara_server *s = user_data;
	pthread_mutex_lock(&s->lock);
	if (s->task_count == s->task_cap) {
		s->task_cap = s->task_cap ? s->task_cap * 2 : 64;
		s->tasks = realloc(s->tasks, s->task_cap * sizeof(*s->tasks));
	}
	s->tasks[s->task_count++] = (struct klara_task){task, target};
	pthread_mutex_unlock(&s->lock);
	uint64_t one = 1;
	if (write(s->wake_fd, &one, sizeof(one)) < 0) { /* already signalled */ }
}

static void run_due_tasks(struct klara_server *s) {
	for (;;) {
		uint64_t now = now_nanos();
		struct klara_task due[64];
		size_t n = 0;
		uint64_t next = UINT64_MAX;
		pthread_mutex_lock(&s->lock);
		for (size_t i = 0; i < s->task_count;) {
			if (s->tasks[i].target_nanos <= now && n < 64) {
				due[n++] = s->tasks[i];
				s->tasks[i] = s->tasks[--s->task_count];
			} else {
				if (s->tasks[i].target_nanos < next) next = s->tasks[i].target_nanos;
				i++;
			}
		}
		pthread_mutex_unlock(&s->lock);
		for (size_t i = 0; i < n; i++) FlutterEngineRunTask(s->engine, &due[i].task);
		if (n == 64) continue; // more may be due
		if (next != UINT64_MAX) {
			uint64_t now2 = now_nanos();
			int ms = next > now2 ? (int)((next - now2 + 999999) / 1000000) : 1;
			wl_event_source_timer_update(s->task_timer, ms < 1 ? 1 : ms);
		}
		return;
	}
}

static int on_wake(int fd, uint32_t mask, void *data) {
	(void)mask;
	struct klara_server *s = data;
	uint64_t v;
	if (read(fd, &v, sizeof(v)) < 0) { /* spurious */ }
	if (s->engine) run_due_tasks(s);
	show_pending_frame(s);
	return 0;
}

static int on_task_timer(void *data) {
	struct klara_server *s = data;
	if (s->engine) run_due_tasks(s);
	return 0;
}

// ── platform channels ─────────────────────────────────────────────────────

static void respond(struct klara_server *s, const FlutterPlatformMessageResponseHandle *h,
		const void *data, size_t len) {
	if (h) FlutterEngineSendPlatformMessageResponse(s->engine, h, data, len);
}

static void send_message(struct klara_server *s, const char *channel, const char *json) {
	FlutterPlatformMessage msg = {
		.struct_size = sizeof(FlutterPlatformMessage),
		.channel = channel,
		.message = (const uint8_t *)json,
		.message_size = strlen(json),
		.response_handle = NULL,
	};
	FlutterEngineSendPlatformMessage(s->engine, &msg);
}

void flutter_invoke(struct klara_server *s, const char *method, const char *args_json) {
	if (!s->engine) return;
	struct jbuf b = {0};
	jbuf_append(&b, "{\"method\":");
	jbuf_string(&b, method);
	jbuf_printf(&b, ",\"args\":%s}", args_json ? args_json : "null");
	send_message(s, "klara/shell", b.data);
	free(b.data);
}

bool flutter_send_binary(struct klara_server *s, const char *channel,
		const uint8_t *data, size_t size, FlutterDataCallback answer, void *user_data) {
	if (!s->engine) return false;
	FlutterPlatformMessageResponseHandle *handle = NULL;
	if (FlutterPlatformMessageCreateResponseHandle(s->engine, answer, user_data, &handle) != kSuccess) return false;
	FlutterPlatformMessage msg = {
		.struct_size = sizeof(FlutterPlatformMessage),
		.channel = channel,
		.message = data,
		.message_size = size,
		.response_handle = handle,
	};
	bool ok = FlutterEngineSendPlatformMessage(s->engine, &msg) == kSuccess;
	FlutterPlatformMessageReleaseResponseHandle(s->engine, handle);
	return ok;
}

// Tiny reader for the StandardMessageCodec (flutter/mousecursor only).
struct std_reader {
	const uint8_t *p, *end;
};

static size_t std_size(struct std_reader *r) {
	if (r->p >= r->end) return 0;
	uint8_t b = *r->p++;
	if (b < 254) return b;
	if (b == 254 && r->p + 2 <= r->end) { size_t v = r->p[0] | r->p[1] << 8; r->p += 2; return v; }
	if (r->p + 4 <= r->end) { size_t v = r->p[0] | r->p[1] << 8 | r->p[2] << 16 | (size_t)r->p[3] << 24; r->p += 4; return v; }
	return 0;
}

// Reads one value; strings are returned in `str` (not NUL-terminated).
static bool std_skip_or_string(struct std_reader *r, const char **str, size_t *len) {
	if (r->p >= r->end) return false;
	uint8_t t = *r->p++;
	*str = NULL;
	switch (t) {
	case 0: case 1: case 2: return true;
	case 3: r->p += 4; return r->p <= r->end;
	case 4: r->p += 8; return r->p <= r->end;
	// float64 (6) never appears in the messages read here.
	case 7: {
		size_t n = std_size(r);
		if (r->p + n > r->end) return false;
		*str = (const char *)r->p;
		*len = n;
		r->p += n;
		return true;
	}
	case 13: {
		size_t n = std_size(r);
		for (size_t i = 0; i < n * 2; i++) {
			const char *s; size_t l;
			if (!std_skip_or_string(r, &s, &l)) return false;
		}
		return true;
	}
	default: return false;
	}
}

static void handle_mouse_cursor(struct klara_server *s, const FlutterPlatformMessage *m) {
	struct std_reader r = {m->message, m->message + m->message_size};
	const char *method; size_t mlen;
	if (!std_skip_or_string(&r, &method, &mlen) || !method) return;
	if (mlen != strlen("activateSystemCursor") || memcmp(method, "activateSystemCursor", mlen)) return;
	// args: {"device": int, "kind": string}
	if (r.p >= r.end || *r.p++ != 13) return;
	size_t n = std_size(&r);
	for (size_t i = 0; i < n; i++) {
		const char *k, *v; size_t kl, vl;
		if (!std_skip_or_string(&r, &k, &kl)) return;
		if (!std_skip_or_string(&r, &v, &vl)) return;
		if (k && kl == 4 && !memcmp(k, "kind", 4) && v) {
			char kind[64];
			size_t l = vl < sizeof(kind) - 1 ? vl : sizeof(kind) - 1;
			memcpy(kind, v, l);
			kind[l] = 0;
			static const struct { const char *flutter, *xcursor; } map[] = {
				{"basic", "default"}, {"click", "pointer"}, {"text", "text"},
				{"forbidden", "not-allowed"}, {"grab", "grab"}, {"grabbing", "grabbing"},
				{"resizeLeftRight", "ew-resize"}, {"resizeUpDown", "ns-resize"},
				{"resizeUpLeftDownRight", "nwse-resize"}, {"resizeUpRightDownLeft", "nesw-resize"},
				{"resizeLeft", "w-resize"}, {"resizeRight", "e-resize"}, {"resizeUp", "n-resize"},
				{"resizeDown", "s-resize"}, {"resizeColumn", "col-resize"}, {"resizeRow", "row-resize"},
				{"wait", "wait"}, {"progress", "progress"}, {"move", "move"}, {"precise", "crosshair"},
				{"help", "help"}, {"none", ""}, {"allScroll", "all-scroll"}, {"zoomIn", "zoom-in"},
				{"zoomOut", "zoom-out"}, {"contextMenu", "context-menu"}, {"copy", "copy"}, {"alias", "alias"},
			};
			const char *name = "default";
			for (size_t j = 0; j < sizeof(map) / sizeof(map[0]); j++)
				if (!strcmp(map[j].flutter, kind)) name = map[j].xcursor;
			input_set_cursor(s, name);
		}
	}
}

static void on_platform_message(const FlutterPlatformMessage *m, void *user_data) {
	struct klara_server *s = user_data;
	if (!strcmp(m->channel, "klara/shell")) {
		struct json *call = json_parse((const char *)m->message, m->message_size);
		const char *method = json_str(json_get(call, "method"));
		char *result = NULL;
		if (method) shell_handle_call(s, method, json_get(call, "args"), &result);
		struct jbuf b = {0};
		jbuf_printf(&b, "[%s]", result ? result : "null");
		respond(s, m->response_handle, b.data, b.len);
		free(b.data);
		free(result);
		json_free(call);
		return;
	}
	if (!strcmp(m->channel, "flutter/mousecursor")) {
		handle_mouse_cursor(s, m);
		static const uint8_t ok_null[] = {0, 0}; // success envelope, null
		respond(s, m->response_handle, ok_null, sizeof(ok_null));
		return;
	}
	if (!strcmp(m->channel, "flutter/platform")) {
		struct json *call = json_parse((const char *)m->message, m->message_size);
		const char *method = json_str(json_get(call, "method"));
		bool done = method && clipboard_handle_call(s, method, json_get(call, "args"), m->response_handle);
		json_free(call);
		if (done) return;
	}
	// Not implemented here: an empty reply tells Dart "no handler".
	respond(s, m->response_handle, NULL, 0);
}

// ── input → Flutter ────────────────────────────────────────────────────────

void flutter_send_pointer(struct klara_server *s, FlutterPointerPhase phase, double x, double y,
		int64_t buttons, double scroll_x, double scroll_y) {
	if (!s->engine) return;
	FlutterPointerEvent ev[2];
	size_t n = 0;
	if (!s->flutter_pointer_added) {
		ev[n++] = (FlutterPointerEvent){
			.struct_size = sizeof(FlutterPointerEvent),
			.phase = kAdd,
			.timestamp = (size_t)(FlutterEngineGetCurrentTime() / 1000),
			.x = x * s->scale, .y = y * s->scale,
			.device_kind = kFlutterPointerDeviceKindMouse,
		};
		s->flutter_pointer_added = true;
	}
	ev[n++] = (FlutterPointerEvent){
		.struct_size = sizeof(FlutterPointerEvent),
		.phase = phase,
		.timestamp = (size_t)(FlutterEngineGetCurrentTime() / 1000),
		.x = x * s->scale,
		.y = y * s->scale,
		.signal_kind = (scroll_x != 0 || scroll_y != 0) ? kFlutterPointerSignalKindScroll : kFlutterPointerSignalKindNone,
		.scroll_delta_x = scroll_x * s->scale,
		.scroll_delta_y = scroll_y * s->scale,
		.device_kind = kFlutterPointerDeviceKindMouse,
		.buttons = buttons,
	};
	FlutterEngineSendPointerEvent(s->engine, ev, n);
}

// Keys go to Flutter as GTK-style raw key messages ("flutter/keyevent");
// the framework derives physical keys from the XKB keycode and logical keys
// from the keysym, exactly as with Flutter's own Linux embedder.
// Shortcuts are named by Latin letters: with Cyrillic or Greek active, ⌘C is
// still the key that has a C. Looked up in the other layouts, else in "us".
static xkb_keysym_t latin_sym(struct xkb_keymap *keymap, uint32_t code, bool shift) {
	static struct xkb_keymap *us;
	if (!us) {
		struct xkb_context *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
		us = xkb_keymap_new_from_names(ctx, &(struct xkb_rule_names){.layout = "us"}, XKB_KEYMAP_COMPILE_NO_FLAGS);
		xkb_context_unref(ctx);
	}
	struct xkb_keymap *maps[] = {keymap, us};
	for (int m = 0; m < 2; m++) {
		if (!maps[m]) continue;
		for (xkb_layout_index_t i = 0; i < xkb_keymap_num_layouts_for_key(maps[m], code); i++) {
			const xkb_keysym_t *syms;
			if (xkb_keymap_key_get_syms_by_level(maps[m], code, i, shift ? 1 : 0, &syms) != 1) continue;
			uint32_t c = xkb_keysym_to_utf32(syms[0]);
			if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) return syms[0];
		}
	}
	return XKB_KEY_NoSymbol;
}

void flutter_send_key(struct klara_server *s, struct wlr_keyboard *kb, uint32_t keycode, bool pressed) {
	if (!s->engine || !kb->xkb_state) return;
	uint32_t xkb_code = keycode + 8;
	xkb_keysym_t sym = xkb_state_key_get_one_sym(kb->xkb_state, xkb_code);
	// GTK modifier mask, state *before* this event (wlroots updates the
	// XKB state after emitting the key signal).
	struct { const char *name; int bit; } mods[] = {
		{XKB_MOD_NAME_SHIFT, 1 << 0}, {XKB_MOD_NAME_CAPS, 1 << 1}, {XKB_MOD_NAME_CTRL, 1 << 2},
		{XKB_MOD_NAME_ALT, 1 << 3}, {XKB_MOD_NAME_NUM, 1 << 4}, {XKB_MOD_NAME_LOGO, 1 << 26},
	};
	int mask = 0;
	for (size_t i = 0; i < sizeof(mods) / sizeof(mods[0]); i++)
		if (xkb_state_mod_name_is_active(kb->xkb_state, mods[i].name, XKB_STATE_MODS_EFFECTIVE) > 0)
			mask |= mods[i].bit;
	if ((mask & (1 << 2 | 1 << 3 | 1 << 26)) && xkb_keysym_to_utf32(sym) >= 0x80) {
		xkb_keysym_t latin = latin_sym(kb->keymap, xkb_code, mask & 1);
		if (latin) sym = latin;
	}
	// The character of the key itself, not the control character Ctrl makes
	// of it: Flutter knows letter keys by it.
	uint32_t cp = xkb_keysym_to_utf32(sym);
	if (cp < 0x20 || cp == 0x7f) cp = 0;
	struct jbuf b = {0};
	jbuf_printf(&b,
		"{\"type\":\"%s\",\"keymap\":\"linux\",\"toolkit\":\"gtk\",\"scanCode\":%u,"
		"\"keyCode\":%u,\"modifiers\":%d,\"unicodeScalarValues\":%u}",
		pressed ? "keydown" : "keyup", xkb_code, sym, mask, cp);
	send_message(s, "flutter/keyevent", b.data);
	free(b.data);
}

void flutter_send_metrics(struct klara_server *s) {
	if (!s->engine) return;
	FlutterWindowMetricsEvent ev = {
		.struct_size = sizeof(FlutterWindowMetricsEvent),
		.width = (size_t)(s->width * s->scale),
		.height = (size_t)(s->height * s->scale),
		.pixel_ratio = s->scale,
	};
	FlutterEngineSendWindowMetricsEvent(s->engine, &ev);
}

// ── lifecycle ─────────────────────────────────────────────────────────────

bool flutter_start(struct klara_server *s) {
	s->main_thread = pthread_self();
	pthread_mutex_init(&s->lock, NULL);
	s->wake_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
	s->wake_source = wl_event_loop_add_fd(s->loop, s->wake_fd, WL_EVENT_READABLE, on_wake, s);
	s->task_timer = wl_event_loop_add_timer(s->loop, on_task_timer, s);

	static FlutterTaskRunnerDescription platform_runner;
	platform_runner = (FlutterTaskRunnerDescription){
		.struct_size = sizeof(FlutterTaskRunnerDescription),
		.user_data = s,
		.runs_task_on_current_thread_callback = runs_on_current_thread,
		.post_task_callback = post_task,
		.identifier = 1,
	};
	static FlutterCustomTaskRunners runners;
	runners = (FlutterCustomTaskRunners){
		.struct_size = sizeof(FlutterCustomTaskRunners),
		.platform_task_runner = &platform_runner,
	};

	FlutterRendererConfig renderer = {
		.type = kSoftware,
		.software = {
			.struct_size = sizeof(FlutterSoftwareRendererConfig),
			.surface_present_callback = on_present,
		},
	};
	// The debugger port of a debug bundle has no place on a login screen.
	static const char *const engine_argv[] = {"klara", "--disable-vm-service"};
	FlutterProjectArgs args = {
		.struct_size = sizeof(FlutterProjectArgs),
		.assets_path = s->assets_path,
		.icu_data_path = s->icu_path,
		.platform_message_callback = on_platform_message,
		.custom_task_runners = &runners,
		.command_line_argc = s->no_vm_service ? 2 : 1,
		.command_line_argv = engine_argv,
	};
	FlutterEngineResult r = FlutterEngineRun(FLUTTER_ENGINE_VERSION, &renderer, &args, s, &s->engine);
	if (r != kSuccess || !s->engine) {
		wlr_log(WLR_ERROR, "FlutterEngineRun failed: %d (assets %s, icu %s)", r, s->assets_path, s->icu_path);
		s->engine = NULL;
		return false;
	}
	flutter_send_metrics(s);
	send_message(s, "flutter/settings",
		"{\"textScaleFactor\":1.0,\"alwaysUse24HourFormat\":true,\"platformBrightness\":\"light\"}");
	run_due_tasks(s);
	return true;
}

void flutter_stop(struct klara_server *s) {
	if (s->engine) FlutterEngineShutdown(s->engine);
	s->engine = NULL;
	if (s->current_frame) wlr_buffer_unlock(&s->current_frame->base);
	s->current_frame = NULL;
	free(s->pending_pixels);
	free(s->tasks);
	if (s->wake_source) wl_event_source_remove(s->wake_source);
	if (s->task_timer) wl_event_source_remove(s->task_timer);
	close(s->wake_fd);
}
