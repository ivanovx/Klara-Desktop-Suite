// xdg-shell windows and the "klara/shell" channel to Sora.
//
// Compositor → Sora (method calls):
//   map       {id, appId, title, width, height, pid, cgroup}
//   unmap     {id}
//   title     {id, title, appId}
//   geometry  {id, width, height}          client committed a new size
//   activate  {id}                         user clicked into the client
//   requestMaximize / requestFullscreen / requestMinimize {id}
//   idle      {}                           no input for the time Sora asked for
// Sora → compositor:
//   hello                                  → {width, height}; re-sends map
//   layout    {windows: [{id, x, y, w, h}]} visible content rects, bottom→top
//   configure {id, width, height}          ask the client for a new size
//   state     {id, activated, maximized, fullscreen}
//   focus     {id | null}                  keyboard focus (null = Sora)
//   close     {id}
//   lock      {locked}                      hide clients, all input to Sora
//   idle      {seconds}                     when to send idle (0 = never)
//   quit                                   stop the compositor
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/types/wlr_seat.h>
#include <wlr/types/wlr_xdg_decoration_v1.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/util/log.h>

#include "server.h"

static void send_simple(struct klara_server *s, const char *method, uint32_t id) {
	char args[48];
	snprintf(args, sizeof(args), "{\"id\":%u}", id);
	flutter_invoke(s, method, args);
}

// cgroup v2 path of a process, "" if unknown. Pod puts every app in a scope
// named after it, so this identifies a client better than its own app_id.
static void read_cgroup(pid_t pid, char *out, size_t size) {
	char path[40], line[1024];
	out[0] = 0;
	snprintf(path, sizeof(path), "/proc/%d/cgroup", (int)pid);
	FILE *f = pid > 0 ? fopen(path, "re") : NULL;
	if (!f) return;
	while (fgets(line, sizeof(line), f)) {
		if (strncmp(line, "0::", 3) != 0) continue;
		line[strcspn(line, "\n")] = 0;
		snprintf(out, size, "%s", line + 3);
		break;
	}
	fclose(f);
}

static void send_map(struct klara_toplevel *t) {
	struct wlr_box geo;
	wlr_xdg_surface_get_geometry(t->xdg->base, &geo);
	t->width = geo.width;
	t->height = geo.height;
	pid_t pid = 0;
	uid_t uid;
	gid_t gid;
	wl_client_get_credentials(wl_resource_get_client(t->xdg->base->resource), &pid, &uid, &gid);
	struct jbuf b = {0};
	jbuf_printf(&b, "{\"id\":%u,\"appId\":", t->id);
	jbuf_string(&b, t->xdg->app_id ? t->xdg->app_id : "");
	jbuf_append(&b, ",\"title\":");
	jbuf_string(&b, t->xdg->title ? t->xdg->title : "");
	jbuf_printf(&b, ",\"width\":%d,\"height\":%d,\"pid\":%d,\"cgroup\":", geo.width, geo.height, (int)pid);
	char cgroup[1024];
	read_cgroup(pid, cgroup, sizeof(cgroup));
	jbuf_string(&b, cgroup);
	jbuf_append(&b, "}");
	flutter_invoke(t->server, "map", b.data);
	free(b.data);
}

struct klara_toplevel *shell_toplevel_by_id(struct klara_server *s, uint32_t id) {
	struct klara_toplevel *t;
	wl_list_for_each(t, &s->toplevels, link) {
		if (t->id == id) return t;
	}
	return NULL;
}

void shell_focus(struct klara_server *s, uint32_t id) {
	if (s->locked) id = 0;
	struct klara_toplevel *prev = s->focused_id ? shell_toplevel_by_id(s, s->focused_id) : NULL;
	struct klara_toplevel *next = id ? shell_toplevel_by_id(s, id) : NULL;
	if (next && !next->mapped) next = NULL;
	if (prev && prev != next) wlr_xdg_toplevel_set_activated(prev->xdg, false);
	s->focused_id = next ? next->id : 0;
	if (!next) {
		wlr_seat_keyboard_notify_clear_focus(s->seat);
		return;
	}
	wlr_xdg_toplevel_set_activated(next->xdg, true);
	struct wlr_keyboard *kb = wlr_seat_get_keyboard(s->seat);
	if (kb) {
		wlr_seat_keyboard_notify_enter(s->seat, next->xdg->base->surface, kb->keycodes,
			kb->num_keycodes, &kb->modifiers);
	}
}

// ── toplevel events ───────────────────────────────────────────────────────

static void on_map(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, map);
	t->mapped = true;
	send_map(t);
}

static void on_unmap(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, unmap);
	t->mapped = false;
	t->placed = false;
	wlr_scene_node_set_enabled(&t->tree->node, false);
	wlr_scene_node_set_enabled(&t->popup_tree->node, false);
	if (t->server->focused_id == t->id) shell_focus(t->server, 0);
	send_simple(t->server, "unmap", t->id);
}

static void on_commit(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, commit);
	if (t->xdg->base->initial_commit) {
		// Let the client pick its size; Sora places it.
		wlr_xdg_toplevel_set_size(t->xdg, 0, 0);
		return;
	}
	if (!t->mapped) return;
	struct wlr_box geo;
	wlr_xdg_surface_get_geometry(t->xdg->base, &geo);
	if (geo.width == t->width && geo.height == t->height) return;
	t->width = geo.width;
	t->height = geo.height;
	char args[96];
	snprintf(args, sizeof(args), "{\"id\":%u,\"width\":%d,\"height\":%d}", t->id, geo.width, geo.height);
	flutter_invoke(t->server, "geometry", args);
}

static void on_title(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, set_title);
	if (!t->mapped) return;
	struct jbuf b = {0};
	jbuf_printf(&b, "{\"id\":%u,\"title\":", t->id);
	jbuf_string(&b, t->xdg->title ? t->xdg->title : "");
	jbuf_append(&b, ",\"appId\":");
	jbuf_string(&b, t->xdg->app_id ? t->xdg->app_id : "");
	jbuf_append(&b, "}");
	flutter_invoke(t->server, "title", b.data);
	free(b.data);
}

static void on_app_id(struct wl_listener *l, void *data) {
	struct klara_toplevel *t = wl_container_of(l, t, set_app_id);
	on_title(&t->set_title, data);
}

static void on_request_maximize(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, request_maximize);
	// xdg-shell requires an answer even if nothing changes.
	if (t->xdg->base->initialized) wlr_xdg_surface_schedule_configure(t->xdg->base);
	if (t->mapped) send_simple(t->server, "requestMaximize", t->id);
}

static void on_request_fullscreen(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, request_fullscreen);
	if (t->xdg->base->initialized) wlr_xdg_surface_schedule_configure(t->xdg->base);
	if (t->mapped) send_simple(t->server, "requestFullscreen", t->id);
}

static void on_request_minimize(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, request_minimize);
	if (t->mapped) send_simple(t->server, "requestMinimize", t->id);
}

// Moving and resizing are driven by Sora's own window chrome.
static void on_request_move(struct wl_listener *l, void *data) {
	(void)l;
	(void)data;
}

static void on_request_resize(struct wl_listener *l, void *data) {
	(void)l;
	(void)data;
}

static void on_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, destroy);
	struct klara_server *s = t->server;
	if (s->focused_id == t->id) s->focused_id = 0;
	wl_list_remove(&t->map.link);
	wl_list_remove(&t->unmap.link);
	wl_list_remove(&t->commit.link);
	wl_list_remove(&t->destroy.link);
	wl_list_remove(&t->request_move.link);
	wl_list_remove(&t->request_resize.link);
	wl_list_remove(&t->request_maximize.link);
	wl_list_remove(&t->request_fullscreen.link);
	wl_list_remove(&t->request_minimize.link);
	wl_list_remove(&t->set_title.link);
	wl_list_remove(&t->set_app_id.link);
	wl_list_remove(&t->link);
	wlr_scene_node_destroy(&t->popup_tree->node);
	send_simple(s, "unmap", t->id);
	free(t);
}

// ── popups ────────────────────────────────────────────────────────────────

static void popup_commit(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_popup *p = wl_container_of(l, p, commit);
	if (p->xdg->base->initial_commit) wlr_xdg_surface_schedule_configure(p->xdg->base);
}

static void popup_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_popup *p = wl_container_of(l, p, destroy);
	wl_list_remove(&p->commit.link);
	wl_list_remove(&p->destroy.link);
	free(p);
}

static void new_popup(struct klara_server *s, struct wlr_xdg_surface *xdg_surface) {
	(void)s;
	struct wlr_xdg_popup *popup = xdg_surface->popup;
	struct wlr_xdg_surface *parent = wlr_xdg_surface_try_from_wlr_surface(popup->parent);
	if (!parent || !parent->data) return;
	// Popups (client menus) live in the layer above Sora so they are never
	// covered by it; parent->data is the parent's tree in that layer.
	xdg_surface->data = wlr_scene_xdg_surface_create(parent->data, xdg_surface);
	struct klara_popup *p = calloc(1, sizeof(*p));
	p->xdg = popup;
	p->commit.notify = popup_commit;
	wl_signal_add(&xdg_surface->surface->events.commit, &p->commit);
	p->destroy.notify = popup_destroy;
	wl_signal_add(&xdg_surface->events.destroy, &p->destroy);
}

// ── new surfaces ──────────────────────────────────────────────────────────

static void on_new_xdg_surface(struct wl_listener *l, void *data) {
	struct klara_server *s = wl_container_of(l, s, new_xdg_surface);
	struct wlr_xdg_surface *xdg_surface = data;
	if (xdg_surface->role == WLR_XDG_SURFACE_ROLE_POPUP) {
		new_popup(s, xdg_surface);
		return;
	}
	if (xdg_surface->role != WLR_XDG_SURFACE_ROLE_TOPLEVEL) return;

	struct klara_toplevel *t = calloc(1, sizeof(*t));
	t->server = s;
	t->id = ++s->next_toplevel_id;
	t->xdg = xdg_surface->toplevel;
	t->tree = wlr_scene_xdg_surface_create(s->clients_tree, xdg_surface);
	t->popup_tree = wlr_scene_tree_create(s->popups_tree);
	wlr_scene_node_set_enabled(&t->tree->node, false);
	wlr_scene_node_set_enabled(&t->popup_tree->node, false);
	t->tree->node.data = t;
	xdg_surface->data = t->popup_tree;

	t->map.notify = on_map;
	wl_signal_add(&xdg_surface->surface->events.map, &t->map);
	t->unmap.notify = on_unmap;
	wl_signal_add(&xdg_surface->surface->events.unmap, &t->unmap);
	t->commit.notify = on_commit;
	wl_signal_add(&xdg_surface->surface->events.commit, &t->commit);
	t->destroy.notify = on_destroy;
	wl_signal_add(&xdg_surface->events.destroy, &t->destroy);
	t->request_move.notify = on_request_move;
	wl_signal_add(&t->xdg->events.request_move, &t->request_move);
	t->request_resize.notify = on_request_resize;
	wl_signal_add(&t->xdg->events.request_resize, &t->request_resize);
	t->request_maximize.notify = on_request_maximize;
	wl_signal_add(&t->xdg->events.request_maximize, &t->request_maximize);
	t->request_fullscreen.notify = on_request_fullscreen;
	wl_signal_add(&t->xdg->events.request_fullscreen, &t->request_fullscreen);
	t->request_minimize.notify = on_request_minimize;
	wl_signal_add(&t->xdg->events.request_minimize, &t->request_minimize);
	t->set_title.notify = on_title;
	wl_signal_add(&t->xdg->events.set_title, &t->set_title);
	t->set_app_id.notify = on_app_id;
	wl_signal_add(&t->xdg->events.set_app_id, &t->set_app_id);
	wl_list_insert(&s->toplevels, &t->link);
}

// Ask clients that support it to leave decorations to us: Sora draws the
// title bar and traffic lights.
static struct wl_listener new_decoration;

static void on_new_decoration(struct wl_listener *l, void *data) {
	(void)l;
	struct wlr_xdg_toplevel_decoration_v1 *deco = data;
	wlr_xdg_toplevel_decoration_v1_set_mode(deco, WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
}

void shell_init(struct klara_server *s) {
	wl_list_init(&s->toplevels);
	s->xdg_shell = wlr_xdg_shell_create(s->display, 3);
	s->new_xdg_surface.notify = on_new_xdg_surface;
	wl_signal_add(&s->xdg_shell->events.new_surface, &s->new_xdg_surface);
	struct wlr_xdg_decoration_manager_v1 *deco = wlr_xdg_decoration_manager_v1_create(s->display);
	new_decoration.notify = on_new_decoration;
	wl_signal_add(&deco->events.new_toplevel_decoration, &new_decoration);
}

// ── calls from Sora ───────────────────────────────────────────────────────

static void apply_layout(struct klara_server *s, const struct json *args) {
	struct klara_toplevel *t;
	wl_list_for_each(t, &s->toplevels, link) {
		t->placed = false;
	}
	const struct json *wins = json_get(args, "windows");
	for (const struct json *w = wins ? wins->child : NULL; w; w = w->next) {
		t = shell_toplevel_by_id(s, (uint32_t)json_num(json_get(w, "id"), 0));
		if (!t || !t->mapped) continue;
		// Sora places the window geometry; CSD shadows lie outside it.
		struct wlr_box geo;
		wlr_xdg_surface_get_geometry(t->xdg->base, &geo);
		int x = (int)json_num(json_get(w, "x"), 0) - geo.x, y = (int)json_num(json_get(w, "y"), 0) - geo.y;
		wlr_scene_node_set_position(&t->tree->node, x, y);
		wlr_scene_node_set_position(&t->popup_tree->node, x, y);
		// Order follows the list: later entries are higher.
		wlr_scene_node_raise_to_top(&t->tree->node);
		wlr_scene_node_raise_to_top(&t->popup_tree->node);
		t->placed = true;
	}
	wl_list_for_each(t, &s->toplevels, link) {
		wlr_scene_node_set_enabled(&t->tree->node, t->placed);
		wlr_scene_node_set_enabled(&t->popup_tree->node, t->placed);
	}
}

void shell_set_locked(struct klara_server *s, bool locked) {
	s->locked = locked;
	wlr_scene_node_set_enabled(&s->clients_tree->node, !locked);
	wlr_scene_node_set_enabled(&s->popups_tree->node, !locked);
	if (locked) {
		shell_focus(s, 0);
		input_release_clients(s);
	} // unlocked: Sora sends the new focus
}

void shell_handle_call(struct klara_server *s, const char *method, const struct json *args, char **result) {
	uint32_t id = (uint32_t)json_num(json_get(args, "id"), 0);
	struct klara_toplevel *t = id ? shell_toplevel_by_id(s, id) : NULL;
	if (!strcmp(method, "hello")) {
		struct jbuf b = {0};
		jbuf_printf(&b, "{\"width\":%d,\"height\":%d,\"scale\":%g}", s->width, s->height, s->scale);
		*result = b.data;
		wl_list_for_each_reverse(t, &s->toplevels, link) {
			if (t->mapped) send_map(t);
		}
	} else if (!strcmp(method, "layout")) {
		apply_layout(s, args);
	} else if (!strcmp(method, "configure") && t) {
		int w = (int)json_num(json_get(args, "width"), 0), h = (int)json_num(json_get(args, "height"), 0);
		if (w > 0 && h > 0) wlr_xdg_toplevel_set_size(t->xdg, w, h);
	} else if (!strcmp(method, "state") && t) {
		const struct json *v;
		if ((v = json_get(args, "maximized")) && v->type == JSON_BOOL) wlr_xdg_toplevel_set_maximized(t->xdg, v->boolean);
		if ((v = json_get(args, "fullscreen")) && v->type == JSON_BOOL) wlr_xdg_toplevel_set_fullscreen(t->xdg, v->boolean);
	} else if (!strcmp(method, "focus")) {
		shell_focus(s, json_is_null(json_get(args, "id")) ? 0 : id);
	} else if (!strcmp(method, "close") && t) {
		wlr_xdg_toplevel_send_close(t->xdg);
	} else if (!strcmp(method, "lock")) {
		const struct json *v = json_get(args, "locked");
		// Anything but a clear "false" keeps the screen locked.
		shell_set_locked(s, !(v && v->type == JSON_BOOL && !v->boolean));
	} else if (!strcmp(method, "idle")) {
		double secs = json_num(json_get(args, "seconds"), 0);
		input_set_idle_timeout(s, secs > 0 && secs < 86400 ? (int64_t)(secs * 1000) : 0);
	} else if (!strcmp(method, "keyboard")) {
		const char *layouts = json_str(json_get(args, "layouts")), *variants = json_str(json_get(args, "variants")),
			*options = json_str(json_get(args, "options"));
		bool ok = input_set_keyboard(s, layouts ? layouts : "us", variants ? variants : "", options ? options : "",
			(int)json_num(json_get(args, "rate"), 25), (int)json_num(json_get(args, "delay"), 500));
		struct jbuf b = {0};
		jbuf_printf(&b, "{\"ok\":%s,\"group\":%u}", ok ? "true" : "false", s->kb_group);
		*result = b.data;
	} else if (!strcmp(method, "keyboardGroup")) {
		input_set_keyboard_group(s, (uint32_t)json_num(json_get(args, "group"), 0));
	} else if (!strcmp(method, "quit")) {
		wl_display_terminate(s->display);
	} else {
		wlr_log(WLR_DEBUG, "klara/shell: unhandled %s", method);
	}
}
