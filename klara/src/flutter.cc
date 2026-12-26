#include "flutter.h"

#include <algorithm>
#include <array>
#include <cstring>
#include <optional>

#include "clipboard.h"
#include "content.h"
#include "input.h"
#include "json.h"
#include "server.h"
#include "shell.h"

namespace klara {

Flutter::Flutter(Server &server)
	: server_(server),
	  bridge_(std::make_unique<Bridge>(server.loop, wlr_renderer_get_drm_fd(server.renderer), Bridge::Events{
		  .frame = [this](wlr_buffer *b, const pixman_region32_t *damage, bool flipped) { on_frame(b, damage, flipped); },
		  .content_ready = [this](uint32_t id, uint32_t serial, int w, int h) { server_.content->ready(id, serial, w, h); },
		  .content_shown = [this](uint32_t id) { server_.content->shown(id); },
	  })),
	  task_timer_(server.loop, [this] { run_due_tasks(); }),
	  wake_(server.loop) {}

Flutter::~Flutter() {
	stop();
}

// ── frames ────────────────────────────────────────────────────────────────

void Flutter::on_frame(wlr_buffer *buffer, const pixman_region32_t *damage, bool flipped) {
	if (!engine_) return; // stopping
	wlr_scene_buffer *node = server_.flutter_node;
	wlr_scene_buffer_set_transform(node, flipped ? WL_OUTPUT_TRANSFORM_FLIPPED_180 : WL_OUTPUT_TRANSFORM_NORMAL);
	wlr_scene_buffer_set_buffer_with_damage(node, buffer, damage);
	wlr_scene_buffer_set_dest_size(node, server_.width, server_.height);
	// Kept for hit testing (alpha = hole?) until the next one.
	wlr_buffer_lock(buffer);
	if (frame_) wlr_buffer_unlock(frame_);
	frame_ = buffer;
	frames_shown_++;
	server_.shell->frame_shown();
	server_.content->frame_shown();
}

int Flutter::alpha_at(double x, double y) const {
	if (!frame_) return 255;
	return bridge_->alpha(frame_, int(x * frame_->width / std::max(server_.width, 1)),
		int(y * frame_->height / std::max(server_.height, 1)));
}

// ── platform task runner (the main thread) ────────────────────────────────

void Flutter::post_task(FlutterTask task, uint64_t at) {
	{
		std::lock_guard lock(mutex_);
		tasks_.push({task, at, tasks_posted_++});
	}
	wake_.post([this] { run_due_tasks(); });
}

void Flutter::run_due_tasks() {
	if (!engine_) return;
	const uint64_t now = FlutterEngineGetCurrentTime();
	for (;;) {
		FlutterTask task;
		{
			std::lock_guard lock(mutex_);
			if (tasks_.empty()) return;
			const Task &next = tasks_.top();
			if (next.at > now) {
				task_timer_.set(int64_t((next.at - now + 999999) / 1000000));
				return;
			}
			task = next.task;
			tasks_.pop();
		}
		FlutterEngineRunTask(engine_, &task);
	}
}

// ── platform channels ─────────────────────────────────────────────────────

void Flutter::respond(Reply reply, std::string_view data) {
	if (reply && engine_) {
		FlutterEngineSendPlatformMessageResponse(engine_, reply, reinterpret_cast<const uint8_t *>(data.data()), data.size());
	}
}

void Flutter::send(const char *channel, std::string_view json) {
	send_binary(channel, reinterpret_cast<const uint8_t *>(json.data()), json.size());
}

void Flutter::invoke(std::string_view method, std::string_view args_json) {
	if (engine_) send("klara/shell", JsonObject().add("method", method).raw("args", args_json).text());
}

bool Flutter::send_binary(const char *channel, const uint8_t *data, size_t size, std::function<void()> answered) {
	if (!engine_) return false;
	FlutterPlatformMessageResponseHandle *handle = nullptr;
	std::unique_ptr<std::function<void()>> then;
	if (answered) {
		then = std::make_unique<std::function<void()>>(std::move(answered));
		const auto on_answer = [](const uint8_t *, size_t, void *user) {
			const std::unique_ptr<std::function<void()>> run(static_cast<std::function<void()> *>(user));
			(*run)();
		};
		if (FlutterPlatformMessageCreateResponseHandle(engine_, on_answer, then.get(), &handle) != kSuccess) return false;
	}
	const FlutterPlatformMessage message = {
		.struct_size = sizeof(message),
		.channel = channel,
		.message = data,
		.message_size = size,
		.response_handle = handle,
	};
	const bool ok = FlutterEngineSendPlatformMessage(engine_, &message) == kSuccess;
	if (handle) FlutterPlatformMessageReleaseResponseHandle(engine_, handle);
	if (ok) then.release(); // on_answer has it now
	return ok;
}

namespace {

// Tiny reader for the StandardMessageCodec (flutter/mousecursor only).
class StandardReader {
 public:
	StandardReader(const uint8_t *data, size_t size) : p_(data), end_(data + size) {}

	// Reads one value. Strings come back, anything else as an empty one;
	// nothing if the message is broken.
	std::optional<std::string_view> value(int depth = 0) {
		const uint8_t *type = take(1);
		if (!type || depth > 8) return std::nullopt;
		switch (*type) {
		case 0: case 1: case 2: return std::string_view(); // null, true, false
		case 3: return skip(4);
		case 4: return skip(8);
		// float64 (6) never appears in the messages read here.
		case 7: {
			const size_t n = size();
			const uint8_t *s = take(n);
			if (!s) return std::nullopt;
			return std::string_view(reinterpret_cast<const char *>(s), n);
		}
		case 13: {
			for (size_t i = size() * 2; i > 0; i--) {
				if (!value(depth + 1)) return std::nullopt;
			}
			return std::string_view();
		}
		default: return std::nullopt;
		}
	}

	// Entries of the map that comes next; 0 if none does.
	size_t map() {
		const uint8_t *type = take(1);
		return type && *type == 13 ? size() : 0;
	}

 private:
	const uint8_t *take(size_t n) {
		if (size_t(end_ - p_) < n) return nullptr;
		return std::exchange(p_, p_ + n);
	}

	std::optional<std::string_view> skip(size_t n) {
		return take(n) ? std::optional(std::string_view()) : std::nullopt;
	}

	size_t size() {
		const uint8_t *b = take(1);
		if (!b) return 0;
		if (*b < 254) return *b;
		const int bytes = *b == 254 ? 2 : 4;
		const uint8_t *n = take(size_t(bytes));
		size_t v = 0;
		for (int i = 0; n && i < bytes; i++) v |= size_t(n[i]) << (8 * i);
		return v;
	}

	const uint8_t *p_, *const end_;
};

struct CursorName {
	std::string_view flutter;
	const char *xcursor;
};

constexpr std::array CURSORS = std::to_array<CursorName>({
	{"basic", "default"}, {"click", "pointer"}, {"text", "text"},
	{"forbidden", "not-allowed"}, {"grab", "grab"}, {"grabbing", "grabbing"},
	{"resizeLeftRight", "ew-resize"}, {"resizeUpDown", "ns-resize"},
	{"resizeUpLeftDownRight", "nwse-resize"}, {"resizeUpRightDownLeft", "nesw-resize"},
	{"resizeLeft", "w-resize"}, {"resizeRight", "e-resize"}, {"resizeUp", "n-resize"},
	{"resizeDown", "s-resize"}, {"resizeColumn", "col-resize"}, {"resizeRow", "row-resize"},
	{"wait", "wait"}, {"progress", "progress"}, {"move", "move"}, {"precise", "crosshair"},
	{"help", "help"}, {"none", ""}, {"allScroll", "all-scroll"}, {"zoomIn", "zoom-in"},
	{"zoomOut", "zoom-out"}, {"contextMenu", "context-menu"}, {"copy", "copy"}, {"alias", "alias"},
});

} // namespace

void Flutter::on_mouse_cursor(const FlutterPlatformMessage &m) {
	StandardReader r(m.message, m.message_size);
	if (r.value() != "activateSystemCursor") return;
	// args: {"device": int, "kind": string}
	for (size_t n = r.map(); n > 0; n--) {
		const auto key = r.value(), value = r.value();
		if (!key || !value) return;
		if (*key != "kind" || value->empty()) continue;
		const auto it = std::find_if(CURSORS.begin(), CURSORS.end(), [&](const CursorName &c) { return c.flutter == *value; });
		server_.input->set_cursor(it == CURSORS.end() ? "default" : it->xcursor);
	}
}

void Flutter::on_message(const FlutterPlatformMessage &m) {
	const std::string_view channel = m.channel;
	const auto call = [&] {
		return Json::parse({reinterpret_cast<const char *>(m.message), m.message_size}).value_or(Json());
	};
	if (channel == "klara/shell") {
		const Json c = call();
		server_.shell->call(c["method"].text(), c["args"], [this, reply = m.response_handle](std::string_view result) {
			respond(reply, "[" + std::string(result) + "]");
		});
		return;
	}
	if (channel == "flutter/mousecursor") {
		on_mouse_cursor(m);
		respond(m.response_handle, std::string_view("\0\0", 2)); // success envelope, null
		return;
	}
	if (channel == "flutter/platform") {
		const Json c = call();
		if (server_.clipboard->call(c["method"].text(), c["args"], m.response_handle)) return;
	}
	// Not implemented here: an empty reply tells Dart "no handler".
	respond(m.response_handle, {});
}

// ── input → Flutter ───────────────────────────────────────────────────────

void Flutter::send_pointer(FlutterPointerPhase phase, double x, double y, int64_t buttons, double scroll_x, double scroll_y) {
	if (!engine_) return;
	// Logical → physical px. Not the scale itself: the size is rounded.
	const double kx = server_.width ? double(server_.px_width) / server_.width : 1;
	const double ky = server_.height ? double(server_.px_height) / server_.height : 1;
	FlutterPointerEvent e = {
		.struct_size = sizeof(e),
		.phase = kAdd,
		.timestamp = size_t(FlutterEngineGetCurrentTime() / 1000),
		.x = x * kx,
		.y = y * ky,
		.device_kind = kFlutterPointerDeviceKindMouse,
	};
	if (!pointer_added_) FlutterEngineSendPointerEvent(engine_, &e, 1);
	pointer_added_ = true;
	e.phase = phase;
	e.buttons = buttons;
	if (scroll_x != 0 || scroll_y != 0) {
		e.signal_kind = kFlutterPointerSignalKindScroll;
		e.scroll_delta_x = scroll_x * kx;
		e.scroll_delta_y = scroll_y * ky;
	}
	FlutterEngineSendPointerEvent(engine_, &e, 1);
}

// Keys go to Flutter as GTK-style raw key messages ("flutter/keyevent");
// the framework derives physical keys from the XKB keycode and logical keys
// from the keysym, exactly as with Flutter's own Linux embedder.
void Flutter::send_key(wlr_keyboard *kb, uint32_t keycode, bool pressed) {
	if (!engine_ || !kb->xkb_state) return;
	const uint32_t code = keycode + 8;
	xkb_keysym_t sym = xkb_state_key_get_one_sym(kb->xkb_state, code);
	// GTK modifier mask, state *before* this event (wlroots updates the
	// XKB state after emitting the key signal).
	constexpr int SHIFT = 1 << 0, CAPS = 1 << 1, CTRL = 1 << 2, ALT = 1 << 3, NUM = 1 << 4, LOGO = 1 << 26;
	constexpr std::pair<const char *, int> mods[] = {
		{XKB_MOD_NAME_SHIFT, SHIFT}, {XKB_MOD_NAME_CAPS, CAPS}, {XKB_MOD_NAME_CTRL, CTRL},
		{XKB_MOD_NAME_ALT, ALT}, {XKB_MOD_NAME_NUM, NUM}, {XKB_MOD_NAME_LOGO, LOGO},
	};
	int mask = 0;
	for (const auto &[name, bit] : mods) {
		if (xkb_state_mod_name_is_active(kb->xkb_state, name, XKB_STATE_MODS_EFFECTIVE) > 0) mask |= bit;
	}
	if ((mask & (CTRL | ALT | LOGO)) && xkb_keysym_to_utf32(sym) >= 0x80) {
		const xkb_keysym_t latin = server_.input->latin_sym(kb->keymap, code, mask & SHIFT);
		if (latin != XKB_KEY_NoSymbol) sym = latin;
	}
	// The character of the key itself, not the control character Ctrl makes
	// of it: Flutter knows letter keys by it.
	uint32_t cp = xkb_keysym_to_utf32(sym);
	if (cp < 0x20 || cp == 0x7f) cp = 0;
	JsonObject message;
	message.add("type", pressed ? "keydown" : "keyup")
		.add("keymap", "linux")
		.add("toolkit", "gtk")
		.add("scanCode", code)
		.add("keyCode", sym)
		.add("modifiers", mask)
		.add("unicodeScalarValues", cp);
	// With Shift it is still the same key: Flutter would take "V" for another
	// one than "v", and Ctrl+Shift+V would be nobody's shortcut.
	const uint32_t lower = cp ? xkb_keysym_to_utf32(xkb_keysym_to_lower(sym)) : 0;
	if (lower != cp) message.add("specifiedLogicalKey", lower);
	send("flutter/keyevent", message.text());
}

void Flutter::send_metrics() {
	if (!engine_) return;
	const FlutterWindowMetricsEvent e = {
		.struct_size = sizeof(e),
		.width = size_t(server_.px_width),
		.height = size_t(server_.px_height),
		.pixel_ratio = server_.scale,
	};
	FlutterEngineSendWindowMetricsEvent(engine_, &e);
}

// ── lifecycle ─────────────────────────────────────────────────────────────

bool Flutter::start() {
	const FlutterTaskRunnerDescription runner = {
		.struct_size = sizeof(runner),
		.user_data = this,
		.runs_task_on_current_thread_callback = [](void *self) {
			return std::this_thread::get_id() == static_cast<Flutter *>(self)->main_thread_;
		},
		.post_task_callback = [](FlutterTask task, uint64_t at, void *self) { static_cast<Flutter *>(self)->post_task(task, at); },
		.identifier = 1,
	};
	const FlutterCustomTaskRunners runners = {.struct_size = sizeof(runners), .platform_task_runner = &runner};
	// The debugger port of a debug bundle has no place on a login screen.
	static const char *const argv[] = {"klara", "--disable-vm-service"};
	const FlutterProjectArgs args = {
		.struct_size = sizeof(args),
		.assets_path = server_.options.assets.c_str(),
		.icu_data_path = server_.options.icu.c_str(),
		.command_line_argc = server_.options.no_vm_service ? 2 : 1,
		.command_line_argv = argv,
		.platform_message_callback = [](const FlutterPlatformMessage *m, void *self) { static_cast<Flutter *>(self)->on_message(*m); },
		.custom_task_runners = &runners,
	};
	const FlutterEngineResult r = FlutterEngineRun(FLUTTER_ENGINE_VERSION, &bridge_->renderer(), &args, this, &engine_);
	if (r != kSuccess || !engine_) {
		wlr_log(WLR_ERROR, "FlutterEngineRun failed: %d (assets %s, icu %s)", r, server_.options.assets.c_str(), server_.options.icu.c_str());
		engine_ = nullptr;
		return false;
	}
	bridge_->set_engine(engine_);
	send_metrics();
	send("flutter/settings", JsonObject()
		.raw("textScaleFactor", "1.0")
		.add("alwaysUse24HourFormat", true)
		.add("platformBrightness", "light")
		.text());
	run_due_tasks();
	return true;
}

void Flutter::stop() {
	if (!engine_) return;
	FlutterEngineShutdown(engine_);
	engine_ = nullptr;
	// The bridge owns the frames, so nobody may hold one when it goes. It
	// stays until then: clients that go now still ask it things.
	wlr_scene_buffer_set_buffer(server_.flutter_node, nullptr);
	if (frame_) wlr_buffer_unlock(frame_);
	frame_ = nullptr;
}

} // namespace klara
