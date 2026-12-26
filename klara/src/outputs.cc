#include "outputs.h"

#include <algorithm>
#include <cmath>

#include "content.h"
#include "flutter.h"
#include "input.h"
#include "layers.h"
#include "lock.h"
#include "server.h"
#include "shell.h"

namespace klara {

namespace {

// Commits a state that `fill` has written.
template <typename Fn>
bool commit(wlr_output *output, Fn fill) {
	wlr_output_state state;
	wlr_output_state_init(&state);
	fill(state);
	const bool ok = wlr_output_commit_state(output, &state);
	wlr_output_state_finish(&state);
	return ok;
}

void apply_scale(wlr_output *output, float scale) {
	if (std::abs(output->scale - scale) < 0.001f) return;
	commit(output, [&](wlr_output_state &s) { wlr_output_state_set_scale(&s, scale); });
}

} // namespace

class Outputs::Output {
 public:
	Output(Outputs &all, wlr_output *wlr) : wlr(wlr), all_(all), server_(all.server_) {
		frame_.connect<&Output::on_frame>(wlr->events.frame, this);
		request_state_.connect<&Output::on_request_state>(wlr->events.request_state, this);
		destroy_.connect<&Output::on_destroy>(wlr->events.destroy, this);
		// All screens sit at the origin and look at the same scene.
		scene_output_ = wlr_scene_output_create(server_.scene, wlr);
		wlr_scene_output_layout_add_output(server_.scene_layout, wlr_output_layout_add(server_.output_layout, wlr, 0, 0), scene_output_);
	}

	wlr_output *const wlr;

 private:
	void on_frame() {
		const bool shown = wlr_scene_output_commit(scene_output_, nullptr);
		clock_gettime(CLOCK_MONOTONIC, &now_);
		// As wlr_scene_output_send_frame_done, but not to clients that Sora is
		// just about to draw: the picture it gets should still be what is on
		// screen.
		wlr_scene_output_for_each_buffer(scene_output_, [](wlr_scene_buffer *buffer, int, int, void *data) {
			auto *self = static_cast<Output *>(data);
			if (buffer->primary_output != self->scene_output_) return;
			const wlr_scene_surface *s = wlr_scene_surface_try_from_buffer(buffer);
			const Toplevel *t = s ? self->server_.shell->of(s->surface) : nullptr;
			if (t && t->picture.held && t->placed) return;
			wlr_scene_buffer_send_frame_done(buffer, &self->now_);
		}, this);
		if (shown && all_.primary_ == this) server_.lock->frame_shown();
	}

	void on_request_state(wlr_output_event_request_state *e) {
		wlr_output_commit_state(wlr, e->state);
		if (all_.primary_ == this) all_.update_size();
		else all_.update_mirrors();
	}

	void on_destroy() { all_.remove(this); }

	Outputs &all_;
	Server &server_;
	wlr_scene_output *scene_output_;
	timespec now_ = {};
	Listener frame_, request_state_, destroy_;
};

Outputs::Outputs(Server &server) : server_(server) {
	new_output_.connect<&Outputs::on_new_output>(server.backend->events.new_output, this);
}

Outputs::~Outputs() = default;

wlr_output *Outputs::primary() const {
	return primary_ ? primary_->wlr : nullptr;
}

void Outputs::on_new_output(wlr_output *wlr) {
	wlr_output_init_render(wlr, server_.allocator, server_.renderer);
	const bool ok = commit(wlr, [&](wlr_output_state &s) {
		wlr_output_state_set_enabled(&s, true);
		if (wlr_output_mode *mode = wlr_output_preferred_mode(wlr)) wlr_output_state_set_mode(&s, mode);
		else wlr_output_state_set_custom_mode(&s, server_.options.width, server_.options.height, 0); // nested window
		if (!primary_) wlr_output_state_set_scale(&s, float(server_.scale));
	});
	if (!ok) {
		wlr_log(WLR_ERROR, "klara: cannot enable screen %s", wlr->name);
		return;
	}
	outputs_.push_back(std::make_unique<Output>(*this, wlr));
	if (!primary_) {
		make_primary(outputs_.back().get());
	} else {
		wlr_log(WLR_INFO, "klara: %s mirrors %s", wlr->name, primary_->wlr->name);
		update_mirrors();
	}
}

void Outputs::remove(const Output *output) {
	const bool was_primary = output == primary_;
	if (was_primary) primary_ = nullptr;
	erase_owned(outputs_, output);
	if (was_primary && !outputs_.empty()) make_primary(outputs_.front().get());
}

void Outputs::make_primary(Output *output) {
	primary_ = output;
	wlr_log(WLR_INFO, "klara: %s is the primary screen", output->wlr->name);
	apply_scale(output->wlr, float(server_.scale));
	update_size();
}

void Outputs::update_size() {
	if (!primary_) return;
	int w, h, pw, ph;
	wlr_output_effective_resolution(primary_->wlr, &w, &h);
	wlr_output_transformed_resolution(primary_->wlr, &pw, &ph);
	if (w <= 0 || h <= 0) return;
	if (w == server_.width && h == server_.height && pw == server_.px_width && ph == server_.px_height) return;
	server_.width = w;
	server_.height = h;
	server_.px_width = pw;
	server_.px_height = ph;
	server_.flutter->send_metrics();
	if (server_.layers) server_.layers->arrange();
	if (server_.lock) server_.lock->resize();
	update_mirrors();
}

void Outputs::update_mirrors() {
	if (!server_.width || !server_.height) return;
	for (const auto &o : outputs_) {
		if (o.get() == primary_ || !o->wlr->width) continue;
		// The whole desktop must fit; the rest of the screen stays black.
		apply_scale(o->wlr, std::min(float(o->wlr->width) / float(server_.width), float(o->wlr->height) / float(server_.height)));
	}
}

void Outputs::set_scale(double scale) {
	if (!(scale >= 0.5 && scale <= 4) || !primary_) return;
	server_.scale = scale;
	server_.input->load_cursor_theme();
	apply_scale(primary_->wlr, float(scale));
	update_size();
}

} // namespace klara
