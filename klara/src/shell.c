// xdg-shell windows and the "klara/shell" channel to Sora.
//
// Compositor → Sora (method calls):
//   map       {id, appId, title, width, height, pid, cgroup, parent, ownTitle,
//              minWidth, minHeight, maxWidth, maxHeight}   0 = none
//   frame     {id, ownTitle}               who draws the title bar changed
//   limits    {id, minWidth, minHeight, maxWidth, maxHeight}
//   unmap     {id}
//   title     {id, title, appId}
//   geometry  {id, width, height}          client committed a new size
//   activate  {id}                         user clicked into the client
//   requestMaximize / requestFullscreen {id, on}
//   requestMinimize {id}
//   requestMove {id} / requestResize {id, x, y}   the client's own title bar or
//              edge was dragged; x, y are -1, 0 or 1. From here on the pointer
//              is Sora's, button held, until it is released.
//   idle      {}                           no input for the time Sora asked for
// Sora → compositor:
//   hello                                  → {width, height}; re-sends map
//   layout    {serial, windows: [{id, x, y, w, h, open: [x, y, w, h, …]}],
//              draw: [{id, slow, hold}]}
//              windows: content rects of the clients on screen, bottom→top.
//              Sora leaves a hole there or, if `open` is given, draws the
//              client itself; `open` are the boxes where it lies uncovered and
//              gets the pointer. draw: clients whose picture Sora needs, now
//              and on each change (see content.c). hold: Sora is about to take
//              over from the hole, the client should not draw on meanwhile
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
#include <wlr/types/wlr_output.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/types/wlr_seat.h>
#include <wlr/types/wlr_server_decoration.h>
#include <wlr/types/wlr_xdg_decoration_v1.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/util/edges.h>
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

// ── who draws the title bar ───────────────────────────────────────────────
//
// Sora does, unless the client says it wants to (GTK header bars, browsers):
// two title bars on one window would be wrong. There are two protocols to say
// so; GTK 3 and 4 speak KDE's, Qt and most others the xdg one.

static struct wlr_server_decoration_manager *kde_decorations;

static bool draws_own_title(struct klara_toplevel *t) {
	if (t->deco) return t->deco->requested_mode == WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE;
	struct wlr_server_decoration *d;
	wl_list_for_each(d, &kde_decorations->decorations, link) {
		if (d->surface == t->xdg->base->surface) return d->mode != WLR_SERVER_DECORATION_MANAGER_MODE_SERVER;
	}
	if (t->mapped && t->width) return t->own_title; // decided when it appeared
	// It said nothing. A shadow around the window means it drew a frame.
	struct wlr_box geo;
	wlr_xdg_surface_get_geometry(t->xdg->base, &geo);
	return geo.x > 0 && geo.y > 0;
}

static void update_frame(struct klara_toplevel *t) {
	bool own = draws_own_title(t);
	if (own == t->own_title) return;
	t->own_title = own;
	if (!t->mapped) return;
	char args[64];
	snprintf(args, sizeof(args), "{\"id\":%u,\"ownTitle\":%s}", t->id, own ? "true" : "false");
	flutter_invoke(t->server, "frame", args);
}

static bool read_limits(struct klara_toplevel *t) {
	const struct wlr_xdg_toplevel_state *c = &t->xdg->current;
	if (t->limits.min_w == c->min_width && t->limits.min_h == c->min_height &&
			t->limits.max_w == c->max_width && t->limits.max_h == c->max_height) return false;
	t->limits.min_w = c->min_width;
	t->limits.min_h = c->min_height;
	t->limits.max_w = c->max_width;
	t->limits.max_h = c->max_height;
	return true;
}

static void print_limits(struct jbuf *b, const struct klara_toplevel *t) {
	jbuf_printf(b, "\"minWidth\":%d,\"minHeight\":%d,\"maxWidth\":%d,\"maxHeight\":%d",
		t->limits.min_w, t->limits.min_h, t->limits.max_w, t->limits.max_h);
}

static uint32_t parent_id(struct klara_toplevel *t) {
	struct klara_toplevel *p;
	wl_list_for_each(p, &t->server->toplevels, link) {
		if (t->xdg->parent && p->xdg == t->xdg->parent) return p->id;
	}
	return 0;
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
	read_limits(t);
	jbuf_printf(&b, ",\"parent\":%u,\"ownTitle\":%s,", parent_id(t), t->own_title ? "true" : "false");
	print_limits(&b, t);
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

struct klara_toplevel *shell_toplevel_of(struct klara_server *s, struct wlr_surface *surface) {
	struct wlr_surface *root = wlr_surface_get_root_surface(surface);
	struct wlr_xdg_surface *xdg = wlr_xdg_surface_try_from_wlr_surface(root);
	while (xdg && xdg->role == WLR_XDG_SURFACE_ROLE_POPUP && xdg->popup->parent) {
		xdg = wlr_xdg_surface_try_from_wlr_surface(wlr_surface_get_root_surface(xdg->popup->parent));
	}
	if (!xdg) return NULL;
	struct klara_toplevel *t;
	wl_list_for_each(t, &s->toplevels, link) {
		if (t->xdg->base == xdg) return t;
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
	t->width = 0; // forget who drew the title bar last time
	t->own_title = draws_own_title(t);
	t->mapped = true;
	t->hide_at = 0;
	// The scene shows it now; it stays hidden until Sora has a place for it.
	wlr_scene_node_set_enabled(&t->tree->node, false);
	send_map(t);
	content_mapped(t);
}

// The last picture of a window that is gone, shown where it was until Sora
// has closed the hole.
struct klara_ghost {
	struct wl_list link;
	uint32_t id, hide_at; // 0 = still in the layout
	struct wlr_scene_buffer *node;
};

static void ghost_destroy(struct klara_ghost *g) {
	wl_list_remove(&g->link);
	wlr_scene_node_destroy(&g->node->node);
	free(g);
}

static void leave_ghost(struct klara_toplevel *t, struct wlr_buffer *picture) {
	struct klara_ghost *g = calloc(1, sizeof(*g));
	g->id = t->id;
	g->node = wlr_scene_buffer_create(t->server->clients_tree, picture);
	wlr_scene_buffer_set_dest_size(g->node, t->width, t->height);
	wlr_scene_node_set_position(&g->node->node, t->x, t->y);
	wlr_scene_node_place_above(&g->node->node, &t->tree->node);
	wl_list_insert(&t->server->ghosts, &g->link);
}

static void on_unmap(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, unmap);
	struct wlr_buffer *picture = content_unmapped(t);
	if (picture && t->placed) leave_ghost(t, picture);
	if (picture) wlr_buffer_drop(picture);
	t->mapped = false;
	t->placed = false;
	t->open_count = 0;
	wlr_scene_node_set_enabled(&t->tree->node, false);
	wlr_scene_node_set_enabled(&t->popup_tree->node, false);
	if (t->server->focused_id == t->id) shell_focus(t->server, 0);
	send_simple(t->server, "unmap", t->id);
}

static void answer_decoration(struct klara_toplevel *t) {
	if (!t->deco || !t->xdg->base->initialized) return;
	wlr_xdg_toplevel_decoration_v1_set_mode(t->deco, draws_own_title(t)
		? WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_CLIENT_SIDE : WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
}

static void on_commit(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, commit);
	if (t->xdg->base->initial_commit) {
		// Let the client pick its size; Sora places it.
		wlr_xdg_toplevel_set_size(t->xdg, 0, 0);
		answer_decoration(t);
		return;
	}
	if (!t->mapped) return;
	if (read_limits(t)) {
		struct jbuf b = {0};
		jbuf_printf(&b, "{\"id\":%u,", t->id);
		print_limits(&b, t);
		jbuf_append(&b, "}");
		flutter_invoke(t->server, "limits", b.data);
		free(b.data);
	}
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

static void send_wish(struct klara_toplevel *t, const char *method, bool on) {
	char args[48];
	snprintf(args, sizeof(args), "{\"id\":%u,\"on\":%s}", t->id, on ? "true" : "false");
	flutter_invoke(t->server, method, args);
}

static void on_request_maximize(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, request_maximize);
	// xdg-shell requires an answer even if nothing changes.
	if (t->xdg->base->initialized) wlr_xdg_surface_schedule_configure(t->xdg->base);
	if (t->mapped) send_wish(t, "requestMaximize", t->xdg->requested.maximized);
}

static void on_request_fullscreen(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, request_fullscreen);
	if (t->xdg->base->initialized) wlr_xdg_surface_schedule_configure(t->xdg->base);
	if (t->mapped) send_wish(t, "requestFullscreen", t->xdg->requested.fullscreen);
}

static void on_request_minimize(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, request_minimize);
	if (t->mapped) send_simple(t->server, "requestMinimize", t->id);
}

// Sora moves and resizes all windows, also when it is the client's own title
// bar or edge that is dragged.
static void on_request_move(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, request_move);
	char args[32];
	snprintf(args, sizeof(args), "{\"id\":%u}", t->id);
	if (t->mapped) input_hand_over(t, "requestMove", args);
}

static void on_request_resize(struct wl_listener *l, void *data) {
	struct klara_toplevel *t = wl_container_of(l, t, request_resize);
	const struct wlr_xdg_toplevel_resize_event *ev = data;
	int x = ev->edges & WLR_EDGE_LEFT ? -1 : ev->edges & WLR_EDGE_RIGHT ? 1 : 0;
	int y = ev->edges & WLR_EDGE_TOP ? -1 : ev->edges & WLR_EDGE_BOTTOM ? 1 : 0;
	char args[64];
	snprintf(args, sizeof(args), "{\"id\":%u,\"x\":%d,\"y\":%d}", t->id, x, y);
	if (t->mapped && (x || y)) input_hand_over(t, "requestResize", args);
}

static void on_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, destroy);
	struct klara_server *s = t->server;
	if (s->focused_id == t->id) s->focused_id = 0;
	content_detach(t);
	free(t->open);
	t->xdg->base->surface->data = NULL;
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
	if (t->deco) {
		wl_list_remove(&t->deco_mode.link);
		wl_list_remove(&t->deco_destroy.link);
	}
	wl_list_remove(&t->link);
	wlr_scene_node_destroy(&t->popup_tree->node);
	send_simple(s, "unmap", t->id);
	free(t);
}

// ── popups ────────────────────────────────────────────────────────────────

// Menus stay on the screen: they flip or slide as the client allows.
static void popup_place(struct klara_popup *p) {
	struct wlr_xdg_surface *top = wlr_xdg_surface_try_from_wlr_surface(p->xdg->parent);
	while (top && top->role == WLR_XDG_SURFACE_ROLE_POPUP)
		top = wlr_xdg_surface_try_from_wlr_surface(top->popup->parent);
	struct klara_toplevel *t;
	wl_list_for_each(t, &p->server->toplevels, link) {
		if (t->xdg->base != top) continue;
		struct wlr_box geo;
		wlr_xdg_surface_get_geometry(top, &geo);
		const struct wlr_box screen = {.x = geo.x - t->x, .y = geo.y - t->y,
			.width = p->server->width, .height = p->server->height};
		wlr_xdg_popup_unconstrain_from_box(p->xdg, &screen);
		return;
	}
}

static void popup_commit(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_popup *p = wl_container_of(l, p, commit);
	if (!p->xdg->base->initial_commit) return;
	popup_place(p);
	wlr_xdg_surface_schedule_configure(p->xdg->base);
}

static void popup_reposition(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_popup *p = wl_container_of(l, p, reposition);
	popup_place(p);
}

static void popup_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_popup *p = wl_container_of(l, p, destroy);
	wl_list_remove(&p->commit.link);
	wl_list_remove(&p->reposition.link);
	wl_list_remove(&p->destroy.link);
	free(p);
}

static void new_popup(struct klara_server *s, struct wlr_xdg_surface *xdg_surface) {
	struct wlr_xdg_popup *popup = xdg_surface->popup;
	struct wlr_xdg_surface *parent = wlr_xdg_surface_try_from_wlr_surface(popup->parent);
	if (!parent || !parent->data) return;
	// Popups (client menus) live in the layer above Sora so they are never
	// covered by it; parent->data is the parent's tree in that layer.
	xdg_surface->data = wlr_scene_xdg_surface_create(parent->data, xdg_surface);
	struct klara_popup *p = calloc(1, sizeof(*p));
	p->server = s;
	p->xdg = popup;
	p->reposition.notify = popup_reposition;
	wl_signal_add(&popup->events.reposition, &p->reposition);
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
	xdg_surface->surface->data = t;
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
	content_attach(t);
}

static struct wl_listener new_decoration, new_kde_decoration;

static void on_deco_mode(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, deco_mode);
	answer_decoration(t);
	update_frame(t);
}

static void on_deco_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct klara_toplevel *t = wl_container_of(l, t, deco_destroy);
	wl_list_remove(&t->deco_mode.link);
	wl_list_remove(&t->deco_destroy.link);
	t->deco = NULL;
}

static void on_new_decoration(struct wl_listener *l, void *data) {
	(void)l;
	struct wlr_xdg_toplevel_decoration_v1 *deco = data;
	struct klara_toplevel *t = deco->toplevel->base->surface->data;
	if (!t || t->deco) return;
	t->deco = deco;
	t->deco_mode.notify = on_deco_mode;
	wl_signal_add(&deco->events.request_mode, &t->deco_mode);
	t->deco_destroy.notify = on_deco_destroy;
	wl_signal_add(&deco->events.destroy, &t->deco_destroy);
	answer_decoration(t);
	update_frame(t);
}

struct kde_decoration {
	struct klara_server *server;
	struct wlr_server_decoration *wlr;
	struct wl_listener mode, destroy;
};

static void on_kde_mode(struct wl_listener *l, void *data) {
	(void)data;
	struct kde_decoration *d = wl_container_of(l, d, mode);
	struct klara_toplevel *t;
	wl_list_for_each(t, &d->server->toplevels, link) {
		if (t->xdg->base->surface == d->wlr->surface) update_frame(t);
	}
}

static void on_kde_destroy(struct wl_listener *l, void *data) {
	(void)data;
	struct kde_decoration *d = wl_container_of(l, d, destroy);
	wl_list_remove(&d->mode.link);
	wl_list_remove(&d->destroy.link);
	free(d);
}

static struct klara_server *kde_server;

static void on_new_kde_decoration(struct wl_listener *l, void *data) {
	(void)l;
	struct kde_decoration *d = calloc(1, sizeof(*d));
	d->server = kde_server;
	d->wlr = data;
	d->mode.notify = on_kde_mode;
	wl_signal_add(&d->wlr->events.mode, &d->mode);
	d->destroy.notify = on_kde_destroy;
	wl_signal_add(&d->wlr->events.destroy, &d->destroy);
}

void shell_init(struct klara_server *s) {
	wl_list_init(&s->toplevels);
	wl_list_init(&s->ghosts);
	content_init(s);
	s->xdg_shell = wlr_xdg_shell_create(s->display, 3);
	s->new_xdg_surface.notify = on_new_xdg_surface;
	wl_signal_add(&s->xdg_shell->events.new_surface, &s->new_xdg_surface);
	struct wlr_xdg_decoration_manager_v1 *deco = wlr_xdg_decoration_manager_v1_create(s->display);
	new_decoration.notify = on_new_decoration;
	wl_signal_add(&deco->events.new_toplevel_decoration, &new_decoration);
	kde_server = s;
	kde_decorations = wlr_server_decoration_manager_create(s->display);
	wlr_server_decoration_manager_set_default_mode(kde_decorations, WLR_SERVER_DECORATION_MANAGER_MODE_SERVER);
	new_kde_decoration.notify = on_new_kde_decoration;
	wl_signal_add(&kde_decorations->events.new_decoration, &new_kde_decoration);
}

// ── calls from Sora ───────────────────────────────────────────────────────

static void read_open(struct klara_toplevel *t, const struct json *list) {
	int n = 0;
	for (const struct json *v = list ? list->child : NULL; v; v = v->next) n++;
	n /= 4;
	if (!n) return;
	struct wlr_box *open = realloc(t->open, n * sizeof(*open));
	if (!open) return;
	t->open = open;
	const struct json *v = list->child;
	for (int i = 0; i < n; i++) {
		int *side[] = {&open[i].x, &open[i].y, &open[i].width, &open[i].height};
		for (int j = 0; j < 4; j++, v = v->next) *side[j] = (int)json_num(v, 0);
	}
	t->open_count = n;
}

static bool is_above(struct wlr_scene_node *node, struct wlr_scene_node *other) {
	struct wlr_scene_node *n;
	wl_list_for_each_reverse(n, &node->parent->children, link) {
		if (n == node) return true;
		if (n == other) return false;
	}
	return false;
}

static void apply_layout(struct klara_server *s, const struct json *args) {
	struct klara_toplevel *t;
	struct klara_ghost *g;
	s->layout_serial = (uint32_t)json_num(json_get(args, "serial"), 0);
	wl_list_for_each(t, &s->toplevels, link) {
		t->placed = false;
		t->open_count = 0;
	}
	// Gone from the layout means gone from the frame Sora draws now. One that
	// was begun before may still come first, with the hole.
	const uint32_t hide_at = s->frames_shown + 2;
	wl_list_for_each(g, &s->ghosts, link) {
		if (!g->hide_at) g->hide_at = hide_at;
	}
	const struct json *wins = json_get(args, "windows");
	struct klara_toplevel *below = NULL;
	for (const struct json *w = wins ? wins->child : NULL; w; w = w->next) {
		uint32_t id = (uint32_t)json_num(json_get(w, "id"), 0);
		wl_list_for_each(g, &s->ghosts, link) {
			if (g->id == id) g->hide_at = 0;
		}
		t = shell_toplevel_by_id(s, id);
		if (!t || !t->mapped) continue;
		// This is the window proper: the scene itself puts a shadow the client
		// draws outside of it.
		t->x = (int)json_num(json_get(w, "x"), 0);
		t->y = (int)json_num(json_get(w, "y"), 0);
		wlr_scene_node_set_position(&t->tree->node, t->x, t->y);
		wlr_scene_node_set_position(&t->popup_tree->node, t->x, t->y);
		// Order follows the list: later entries are higher. Those that are
		// right stay where they are, so that a window which is about to be
		// hidden keeps its place among them until then.
		if (below && !is_above(&t->tree->node, &below->tree->node)) {
			wlr_scene_node_place_above(&t->tree->node, &below->tree->node);
		}
		wlr_scene_node_raise_to_top(&t->popup_tree->node);
		below = t;
		t->placed = true;
		read_open(t, json_get(w, "open"));
	}
	wl_list_for_each(t, &s->toplevels, link) {
		if (t->placed) wlr_scene_node_set_enabled(&t->tree->node, true);
		else if (t->tree->node.enabled && !t->hide_at) t->hide_at = hide_at;
		if (t->placed) t->hide_at = 0;
		wlr_scene_node_set_enabled(&t->popup_tree->node, t->placed);
		const struct json *d = json_get(args, "draw");
		for (d = d ? d->child : NULL; d; d = d->next) {
			if ((uint32_t)json_num(json_get(d, "id"), 0) == t->id) break;
		}
		const struct json *slow = d ? json_get(d, "slow") : NULL;
		const struct json *hold = d ? json_get(d, "hold") : NULL;
		content_want(t, d != NULL, slow && slow->type == JSON_BOOL && slow->boolean);
		const bool held = hold && hold->type == JSON_BOOL && hold->boolean;
		if (t->content.held && !held) {
			struct wlr_scene_output *so; // nothing else may ask for a frame
			wl_list_for_each(so, &s->scene->outputs, link) wlr_output_schedule_frame(so->output);
		}
		t->content.held = held;
	}
}

void shell_frame_shown(struct klara_server *s) {
	struct klara_toplevel *t;
	wl_list_for_each(t, &s->toplevels, link) {
		if (!t->hide_at || (int32_t)(s->frames_shown - t->hide_at) < 0) continue;
		t->hide_at = 0;
		wlr_scene_node_set_enabled(&t->tree->node, false);
	}
	struct klara_ghost *g, *tmp;
	wl_list_for_each_safe(g, tmp, &s->ghosts, link) {
		if (g->hide_at && (int32_t)(s->frames_shown - g->hide_at) >= 0) ghost_destroy(g);
	}
}

struct klara_toplevel *shell_drawn_at(struct klara_server *s, double x, double y) {
	struct klara_toplevel *t;
	wl_list_for_each(t, &s->toplevels, link) {
		if (!t->placed) continue;
		for (int i = 0; i < t->open_count; i++) {
			if (wlr_box_contains_point(&t->open[i], x, y)) return t;
		}
	}
	return NULL;
}

void shell_set_locked(struct klara_server *s, bool locked) {
	s->locked = locked;
	wlr_scene_node_set_enabled(&s->clients_tree->node, !locked);
	wlr_scene_node_set_enabled(&s->popups_tree->node, !locked);
	if (locked) {
		shell_focus(s, 0);
		input_release_clients(s);
	} else content_unlocked(s); // Sora sends the new focus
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
