// The clipboard for Sora: the "flutter/platform" calls Clipboard.setData,
// getData and hasStrings, backed by the Wayland selection, so text travels
// between the shell and its clients in both directions.
//
// Reading and writing go through pipes with a program at the other end, so
// neither may block the compositor.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <wlr/types/wlr_data_device.h>
#include <wlr/types/wlr_seat.h>
#include <wlr/util/log.h>

#include "server.h"

enum { TIMEOUT_MS = 2000, TEXT_MAX = 16 << 20 };

static const char *const text_types[] = {
	"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING",
};
enum { TEXT_TYPES = sizeof(text_types) / sizeof(*text_types) };

// One pipe being read or written.
struct transfer {
	struct klara_server *server;
	int fd;
	struct wl_event_source *io, *timer;
	char *data;
	size_t len, cap, done;
	const FlutterPlatformMessageResponseHandle *reply; // reading only
};

static void reply_text(struct klara_server *s, const FlutterPlatformMessageResponseHandle *h, const char *text) {
	struct jbuf b = {0};
	if (text) {
		jbuf_append(&b, "[{\"text\":");
		jbuf_string(&b, text);
		jbuf_append(&b, "}]");
	} else {
		jbuf_append(&b, "[null]");
	}
	if (h && s->engine) FlutterEngineSendPlatformMessageResponse(s->engine, h, (const uint8_t *)b.data, b.len);
	free(b.data);
}

static void finish(struct transfer *t) {
	wl_event_source_remove(t->io);
	wl_event_source_remove(t->timer);
	close(t->fd);
	if (t->reply) {
		if (t->data) t->data[t->len] = 0;
		// A NUL would end the text early for everyone else too.
		reply_text(t->server, t->reply, t->data);
	}
	free(t->data);
	free(t);
}

static int on_timeout(void *data) {
	struct transfer *t = data;
	// Half a text is worse than none.
	free(t->data);
	t->data = NULL;
	finish(t);
	return 0;
}

static bool start(struct transfer *t, uint32_t mask, wl_event_loop_fd_func_t on_io) {
	fcntl(t->fd, F_SETFL, fcntl(t->fd, F_GETFL) | O_NONBLOCK);
	fcntl(t->fd, F_SETFD, FD_CLOEXEC);
	t->io = wl_event_loop_add_fd(t->server->loop, t->fd, mask, on_io, t);
	t->timer = wl_event_loop_add_timer(t->server->loop, on_timeout, t);
	if (!t->io || !t->timer) return false;
	wl_event_source_timer_update(t->timer, TIMEOUT_MS);
	return true;
}

// ── Sora's text, offered to clients ───────────────────────────────────────

struct text_source {
	struct wlr_data_source base;
	struct klara_server *server;
	char *text;
};

static int on_writable(int fd, uint32_t mask, void *data) {
	struct transfer *t = data;
	ssize_t n = write(fd, t->data + t->done, t->len - t->done);
	if (n < 0 && (errno == EAGAIN || errno == EINTR)) return 0;
	if (n > 0) {
		t->done += (size_t)n;
		wl_event_source_timer_update(t->timer, TIMEOUT_MS);
	}
	if (n <= 0 || t->done == t->len) finish(t);
	return 0;
}

static void source_send(struct wlr_data_source *base, const char *mime, int32_t fd) {
	struct text_source *src = wl_container_of(base, src, base);
	struct transfer *t = calloc(1, sizeof(*t));
	if (!t) { close(fd); return; }
	t->server = src->server;
	t->fd = fd;
	// Its own copy: the clipboard may change meanwhile.
	t->data = strdup(src->text);
	t->len = t->data ? strlen(t->data) : 0;
	if (!t->len || !start(t, WL_EVENT_WRITABLE, on_writable)) {
		if (t->io) wl_event_source_remove(t->io);
		if (t->timer) wl_event_source_remove(t->timer);
		close(fd);
		free(t->data);
		free(t);
	}
}

static void source_destroy(struct wlr_data_source *base) {
	struct text_source *src = wl_container_of(base, src, base);
	free(src->text);
	free(src);
}

static const struct wlr_data_source_impl source_impl = {
	.send = source_send,
	.destroy = source_destroy,
};

static void set_text(struct klara_server *s, const char *text) {
	struct text_source *src = calloc(1, sizeof(*src));
	if (!src) return;
	wlr_data_source_init(&src->base, &source_impl);
	src->server = s;
	src->text = strdup(text ? text : "");
	for (size_t i = 0; i < TEXT_TYPES; i++) {
		char **p = wl_array_add(&src->base.mime_types, sizeof(*p));
		if (p) *p = strdup(text_types[i]);
	}
	wlr_seat_set_selection(s->seat, &src->base, wl_display_next_serial(s->display));
}

// ── what a client copied ──────────────────────────────────────────────────

static const char *text_type_of(struct wlr_data_source *src) {
	for (size_t i = 0; src && i < TEXT_TYPES; i++) {
		char **p;
		wl_array_for_each(p, &src->mime_types) {
			if (!strcmp(*p, text_types[i])) return text_types[i];
		}
	}
	return NULL;
}

static int on_readable(int fd, uint32_t mask, void *data) {
	struct transfer *t = data;
	if (t->cap - t->len < 4097) {
		size_t cap = t->cap ? t->cap * 2 : 16384;
		char *p = cap > TEXT_MAX ? NULL : realloc(t->data, cap);
		if (!p) return on_timeout(t);
		t->data = p;
		t->cap = cap;
	}
	ssize_t n = read(fd, t->data + t->len, t->cap - t->len - 1);
	if (n > 0) {
		t->len += (size_t)n;
		wl_event_source_timer_update(t->timer, TIMEOUT_MS);
	} else if (n == 0 || (errno != EAGAIN && errno != EINTR)) {
		finish(t);
	}
	return 0;
}

static void get_text(struct klara_server *s, const FlutterPlatformMessageResponseHandle *h) {
	struct wlr_data_source *src = s->seat->selection_source;
	if (src && src->impl == &source_impl) {
		struct text_source *own = wl_container_of(src, own, base);
		reply_text(s, h, own->text);
		return;
	}
	const char *type = text_type_of(src);
	int fds[2];
	if (!type || pipe2(fds, O_CLOEXEC) < 0) {
		reply_text(s, h, NULL);
		return;
	}
	struct transfer *t = calloc(1, sizeof(*t));
	if (!t) abort();
	t->server = s;
	t->fd = fds[0];
	t->reply = h;
	if (!start(t, WL_EVENT_READABLE, on_readable)) abort();
	wlr_data_source_send(src, type, fds[1]); // closes its end
}

bool clipboard_handle_call(struct klara_server *s, const char *method, const struct json *args,
		const FlutterPlatformMessageResponseHandle *h) {
	if (!strcmp(method, "Clipboard.setData")) {
		// While locked nobody should find out or change what was copied.
		if (!s->locked) set_text(s, json_str(json_get(args, "text")));
		reply_text(s, h, NULL);
	} else if (!strcmp(method, "Clipboard.getData")) {
		if (s->locked) reply_text(s, h, NULL);
		else get_text(s, h);
	} else if (!strcmp(method, "Clipboard.hasStrings")) {
		const char *r = !s->locked && text_type_of(s->seat->selection_source)
			? "[{\"value\":true}]" : "[{\"value\":false}]";
		if (h) FlutterEngineSendPlatformMessageResponse(s->engine, h, (const uint8_t *)r, strlen(r));
	} else {
		return false;
	}
	return true;
}
