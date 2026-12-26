#include "flutter.hpp"

#include <array>
#include <optional>

#include <sys/eventfd.h>
#include <unistd.h>

#include "input.hpp"
#include "shell.hpp"

namespace klara {

// ── frame buffer ───────────────────────────────────────────────────────────

struct FlutterHost::Frame {
	wlr_buffer base; // first: wlroots hands this pointer back
	std::vector<uint32_t> pixels;

	Frame(std::vector<uint32_t> px, int width) : pixels(std::move(px)) {
		static const wlr_buffer_impl impl = {
			.destroy = [](wlr_buffer *b) { delete reinterpret_cast<Frame *>(b); },
			.get_dmabuf = nullptr,
			.get_shm = nullptr,
			.begin_data_ptr_access = [](wlr_buffer *b, uint32_t flags, void **data, uint32_t *format, size_t *stride) {
				if (flags & WLR_BUFFER_DATA_PTR_ACCESS_WRITE) return false;
				*data = reinterpret_cast<Frame *>(b)->pixels.data();
				*format = DRM_FORMAT_ARGB8888;
				*stride = static_cast<size_t>(b->width) * 4;
				return true;
			},
			.end_data_ptr_access = [](wlr_buffer *) {},
		};
		wlr_buffer_init(&base, &impl, width, static_cast<int>(pixels.size() / static_cast<size_t>(width)));
	}
};

void FlutterHost::on_present(const void *data, size_t row_bytes, size_t height) {
	auto *px = static_cast<const uint32_t *>(data);
	std::vector<uint32_t> copy(px, px + row_bytes / 4 * height);
	{
		std::scoped_lock lock(mutex_);
		pixels_.swap(copy);
		pixels_width_ = static_cast<int>(row_bytes / 4);
		pixels_new_ = true;
	}
	wake();
}

void FlutterHost::show_pending_frame() {
	std::vector<uint32_t> pixels;
	int width;
	{
		std::scoped_lock lock(mutex_);
		if (!std::exchange(pixels_new_, false)) return;
		pixels = std::move(pixels_);
		width = pixels_width_;
	}
	if (pixels.empty() || width <= 0) return;
	auto *f = new Frame(std::move(pixels), width); // freed by wlr_buffer refcount
	wlr_scene_buffer_set_buffer(s_.flutter_node, &f->base);
	wlr_scene_buffer_set_dest_size(s_.flutter_node, s_.width, s_.height);
	// Keep the frame for hit testing (alpha 0 = hole) until the next one.
	wlr_buffer_lock(&f->base);
	wlr_buffer_drop(&f->base);
	if (current_) wlr_buffer_unlock(&current_->base);
	current_ = f;
	s_.input->refresh_pointer(); // holes may have moved
}

int FlutterHost::alpha_at(double x, double y) const {
	if (!current_ || !s_.width || !s_.height) return 255;
	int w = current_->base.width, h = current_->base.height;
	int px = static_cast<int>(x * w / s_.width), py = static_cast<int>(y * h / s_.height);
	if (px < 0 || py < 0 || px >= w || py >= h) return 255;
	return static_cast<int>(current_->pixels[static_cast<size_t>(py) * static_cast<size_t>(w) + static_cast<size_t>(px)] >> 24);
}

// ── platform task runner (the Wayland main thread) ──────────────────────────

void FlutterHost::wake() {
	uint64_t one = 1;
	if (write(wake_fd_, &one, sizeof(one)) < 0) { /* already signalled */ }
}

void FlutterHost::post(FlutterTask task, uint64_t target) {
	{
		std::scoped_lock lock(mutex_);
		tasks_.push_back({task, target});
	}
	wake();
}

void FlutterHost::run_due_tasks() {
	if (!engine_) return;
	std::vector<PendingTask> due;
	{
		std::scoped_lock lock(mutex_);
		uint64_t now = FlutterEngineGetCurrentTime();
		std::erase_if(tasks_, [&](const PendingTask &t) {
			if (t.target > now) return false;
			due.push_back(t);
			return true;
		});
	}
	for (auto &t : due) FlutterEngineRunTask(engine_, &t.task);

	std::optional<uint64_t> next;
	{
		std::scoped_lock lock(mutex_);
		for (auto &t : tasks_) next = std::min(next.value_or(t.target), t.target);
	}
	if (!next) return;
	uint64_t now = FlutterEngineGetCurrentTime();
	int ms = *next > now ? static_cast<int>((*next - now + 999'999) / 1'000'000) : 1;
	wl_event_source_timer_update(task_timer_, std::max(ms, 1));
}

// ── platform channels ─────────────────────────────────────────────────────

void FlutterHost::send(const char *channel, std::span<const uint8_t> message) {
	if (!engine_) return;
	FlutterPlatformMessage m{};
	m.struct_size = sizeof(m);
	m.channel = channel;
	m.message = message.data();
	m.message_size = message.size();
	FlutterEngineSendPlatformMessage(engine_, &m);
}

void FlutterHost::send(const char *channel, std::string_view message) {
	send(channel, std::span(reinterpret_cast<const uint8_t *>(message.data()), message.size()));
}

void FlutterHost::invoke(std::string_view method, const Json &args) {
	send("klara/shell", Json::object({{"method", method}, {"args", args}}).dump());
}

void FlutterHost::respond(const FlutterPlatformMessageResponseHandle *h, std::string_view data) {
	if (h && engine_)
		FlutterEngineSendPlatformMessageResponse(engine_, h, reinterpret_cast<const uint8_t *>(data.data()), data.size());
}

// Every Dart call is a coroutine, so the shell may take its time to answer.
Task<> FlutterHost::answer(const FlutterPlatformMessageResponseHandle *handle, Json call) {
	Json result = co_await s_.shell->handle_call(std::string(call["method"].str()), call["args"]);
	respond(handle, Json(Json::Array{std::move(result)}).dump());
}

namespace {

// Reader for the parts of StandardMessageCodec flutter/mousecursor uses.
class StandardReader {
public:
	explicit StandardReader(std::span<const uint8_t> d) : d_(d) {}

	int byte() { return pos_ < d_.size() ? d_[pos_++] : -1; }

	size_t size() {
		int b = byte();
		if (b < 0) return 0;
		if (b < 254) return static_cast<size_t>(b);
		size_t v = 0;
		for (int i = 0, n = b == 254 ? 2 : 4; i < n; i++) v |= static_cast<size_t>(std::max(byte(), 0)) << (8 * i);
		return v;
	}

	// One value: its text if it is a string, "" for other known types.
	std::optional<std::string_view> value() {
		switch (byte()) {
		case 0: case 1: case 2: return "";
		case 3: return skip(4);
		case 4: return skip(8);
		case 7: {
			size_t n = size();
			if (n > d_.size() - pos_) return {};
			std::string_view s(reinterpret_cast<const char *>(d_.data() + pos_), n);
			pos_ += n;
			return s;
		}
		default: return {};
		}
	}

private:
	std::optional<std::string_view> skip(size_t n) {
		if (n > d_.size() - pos_) return {};
		pos_ += n;
		return "";
	}
	std::span<const uint8_t> d_;
	size_t pos_ = 0;
};

const char *xcursor_name(std::string_view kind) {
	static constexpr std::array<std::pair<std::string_view, const char *>, 28> map{{
		{"basic", "default"}, {"click", "pointer"}, {"text", "text"}, {"forbidden", "not-allowed"},
		{"grab", "grab"}, {"grabbing", "grabbing"}, {"resizeLeftRight", "ew-resize"},
		{"resizeUpDown", "ns-resize"}, {"resizeUpLeftDownRight", "nwse-resize"},
		{"resizeUpRightDownLeft", "nesw-resize"}, {"resizeLeft", "w-resize"}, {"resizeRight", "e-resize"},
		{"resizeUp", "n-resize"}, {"resizeDown", "s-resize"}, {"resizeColumn", "col-resize"},
		{"resizeRow", "row-resize"}, {"wait", "wait"}, {"progress", "progress"}, {"move", "move"},
		{"precise", "crosshair"}, {"help", "help"}, {"none", ""}, {"allScroll", "all-scroll"},
		{"zoomIn", "zoom-in"}, {"zoomOut", "zoom-out"}, {"contextMenu", "context-menu"},
		{"copy", "copy"}, {"alias", "alias"},
	}};
	for (auto &[flutter, xcursor] : map)
		if (flutter == kind) return xcursor;
	return "default";
}

// activateSystemCursor {device: int, kind: string}
std::optional<const char *> requested_cursor(std::span<const uint8_t> message) {
	StandardReader r(message);
	if (r.value() != "activateSystemCursor" || r.byte() != 13) return {};
	for (size_t i = 0, n = r.size(); i < n; i++) {
		auto key = r.value(), value = r.value();
		if (!key || !value) return {};
		if (*key == "kind") return xcursor_name(*value);
	}
	return {};
}

} // namespace

void FlutterHost::on_message(const FlutterPlatformMessage &m) {
	std::string_view channel = m.channel;
	std::span data(m.message, m.message_size);
	if (channel == "klara/shell") {
		auto call = Json::parse({reinterpret_cast<const char *>(data.data()), data.size()});
		if (call) {
			calls_.spawn(answer(m.response_handle, std::move(*call)));
			return;
		}
		error("klara/shell: {}", call.error());
	} else if (channel == "flutter/mousecursor") {
		if (auto name = requested_cursor(data)) s_.input->set_cursor(*name);
		respond(m.response_handle, std::string_view("\0\0", 2)); // success, null
		return;
	}
	// Not implemented here: an empty reply tells Dart "no handler".
	respond(m.response_handle, {});
}

// ── input → Flutter ────────────────────────────────────────────────────────

void FlutterHost::send_pointer(FlutterPointerPhase phase, double x, double y, int64_t buttons,
		double scroll_x, double scroll_y) {
	if (!engine_) return;
	// Logical → Flutter's physical pixels.
	double kx = s_.width ? static_cast<double>(s_.px_width) / s_.width : 1;
	double ky = s_.height ? static_cast<double>(s_.px_height) / s_.height : 1;
	auto event = [&](FlutterPointerPhase p) {
		FlutterPointerEvent e{};
		e.struct_size = sizeof(e);
		e.phase = p;
		e.timestamp = static_cast<size_t>(FlutterEngineGetCurrentTime() / 1000);
		e.x = x * kx;
		e.y = y * ky;
		e.device_kind = kFlutterPointerDeviceKindMouse;
		return e;
	};
	if (!std::exchange(pointer_added_, true)) {
		auto add = event(kAdd);
		FlutterEngineSendPointerEvent(engine_, &add, 1);
	}
	auto e = event(phase);
	e.buttons = buttons;
	if (scroll_x != 0 || scroll_y != 0) e.signal_kind = kFlutterPointerSignalKindScroll;
	e.scroll_delta_x = scroll_x * kx;
	e.scroll_delta_y = scroll_y * ky;
	FlutterEngineSendPointerEvent(engine_, &e, 1);
}

// Keys go to Flutter as GTK-style raw key messages ("flutter/keyevent");
// the framework derives physical keys from the XKB keycode and logical keys
// from the keysym, exactly as with Flutter's own Linux embedder.
void FlutterHost::send_key(wlr_keyboard *kb, uint32_t keycode, bool pressed) {
	if (!engine_ || !kb->xkb_state) return;
	uint32_t code = keycode + 8;
	uint32_t cp = xkb_state_key_get_utf32(kb->xkb_state, code);
	if (cp < 0x20 || cp == 0x7f) cp = 0;
	// GTK modifier mask, state *before* this event (wlroots updates the
	// XKB state after emitting the key signal).
	static constexpr std::pair<const char *, int> mods[] = {
		{XKB_MOD_NAME_SHIFT, 1 << 0}, {XKB_MOD_NAME_CAPS, 1 << 1}, {XKB_MOD_NAME_CTRL, 1 << 2},
		{XKB_MOD_NAME_ALT, 1 << 3}, {XKB_MOD_NAME_NUM, 1 << 4}, {XKB_MOD_NAME_LOGO, 1 << 26},
	};
	int mask = 0;
	for (auto [name, bit] : mods)
		if (xkb_state_mod_name_is_active(kb->xkb_state, name, XKB_STATE_MODS_EFFECTIVE) > 0) mask |= bit;
	send("flutter/keyevent", Json::object({
		{"type", pressed ? "keydown" : "keyup"}, {"keymap", "linux"}, {"toolkit", "gtk"},
		{"scanCode", code}, {"keyCode", xkb_state_key_get_one_sym(kb->xkb_state, code)},
		{"modifiers", mask}, {"unicodeScalarValues", cp},
	}).dump());
}

void FlutterHost::send_metrics() {
	if (!engine_) return;
	FlutterWindowMetricsEvent e{};
	e.struct_size = sizeof(e);
	e.width = static_cast<size_t>(s_.px_width);
	e.height = static_cast<size_t>(s_.px_height);
	e.pixel_ratio = s_.scale;
	FlutterEngineSendWindowMetricsEvent(engine_, &e);
}

// ── lifecycle ─────────────────────────────────────────────────────────────

FlutterHost::FlutterHost(Server &server) : s_(server), wake_fd_(eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK)) {
	wake_source_ = wl_event_loop_add_fd(s_.loop.raw(), wake_fd_, WL_EVENT_READABLE, [](int fd, uint32_t, void *d) {
		uint64_t v;
		if (read(fd, &v, sizeof(v)) < 0) { /* spurious */ }
		auto *self = static_cast<FlutterHost *>(d);
		self->run_due_tasks();
		self->show_pending_frame();
		return 0;
	}, this);
	task_timer_ = wl_event_loop_add_timer(s_.loop.raw(), [](void *d) {
		static_cast<FlutterHost *>(d)->run_due_tasks();
		return 0;
	}, this);
}

std::expected<void, std::string> FlutterHost::start() {
	FlutterTaskRunnerDescription platform{};
	platform.struct_size = sizeof(platform);
	platform.user_data = this;
	platform.runs_task_on_current_thread_callback = [](void *d) {
		return std::this_thread::get_id() == static_cast<FlutterHost *>(d)->main_thread_;
	};
	platform.post_task_callback = [](FlutterTask task, uint64_t target, void *d) {
		static_cast<FlutterHost *>(d)->post(task, target);
	};
	platform.identifier = 1;
	FlutterCustomTaskRunners runners{};
	runners.struct_size = sizeof(runners);
	runners.platform_task_runner = &platform;

	FlutterRendererConfig renderer{};
	renderer.type = kSoftware;
	renderer.software.struct_size = sizeof(renderer.software);
	renderer.software.surface_present_callback = [](void *d, const void *px, size_t row, size_t h) {
		static_cast<FlutterHost *>(d)->on_present(px, row, h);
		return true;
	};
	FlutterProjectArgs args{};
	args.struct_size = sizeof(args);
	args.assets_path = s_.options.assets.c_str();
	args.icu_data_path = s_.options.icu.c_str();
	args.platform_message_callback = [](const FlutterPlatformMessage *m, void *d) {
		static_cast<FlutterHost *>(d)->on_message(*m);
	};
	args.custom_task_runners = &runners;

	auto r = FlutterEngineRun(FLUTTER_ENGINE_VERSION, &renderer, &args, this, &engine_);
	if (r != kSuccess || !engine_) {
		engine_ = nullptr;
		return std::unexpected(std::format("FlutterEngineRun failed: {} (assets {}, icu {})", static_cast<int>(r),
			s_.options.assets, s_.options.icu));
	}
	send_metrics();
	send("flutter/settings", Json::object({
		{"textScaleFactor", 1.0}, {"alwaysUse24HourFormat", true}, {"platformBrightness", "light"},
	}).dump());
	run_due_tasks();
	return {};
}

void FlutterHost::stop() {
	calls_.cancel();
	if (engine_) FlutterEngineShutdown(std::exchange(engine_, nullptr));
}

FlutterHost::~FlutterHost() {
	stop();
	if (current_) wlr_buffer_unlock(&current_->base);
	wl_event_source_remove(wake_source_);
	wl_event_source_remove(task_timer_);
	close(wake_fd_);
}

} // namespace klara
