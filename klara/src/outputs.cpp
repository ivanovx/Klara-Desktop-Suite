#include "outputs.hpp"

#include <algorithm>

#include "flutter.hpp"
#include "input.hpp"
#include "layers.hpp"
#include "lock.hpp"

namespace klara {
namespace {

// Builds a state, commits it, cleans up.
template <class F> bool commit(wlr_output *output, F &&fill) {
	wlr_output_state state;
	wlr_output_state_init(&state);
	fill(state);
	bool ok = wlr_output_commit_state(output, &state);
	wlr_output_state_finish(&state);
	return ok;
}

void apply_scale(wlr_output *output, float scale) {
	if (std::abs(output->scale - scale) < 0.001f) return;
	commit(output, [&](wlr_output_state &st) { wlr_output_state_set_scale(&st, scale); });
}

} // namespace

Outputs::Outputs(Server &server) : frame_shown(server.loop), s_(server), layout_(wlr_output_layout_create()) {
	scene_layout_ = wlr_scene_attach_output_layout(s_.scene, layout_);
	new_output_.connect<wlr_output>(s_.backend->events.new_output, [this](wlr_output *o) { add(o); });
}

Outputs::~Outputs() {
	outputs_.clear();
	wlr_output_layout_destroy(layout_);
}

void Outputs::add(wlr_output *wlr) {
	wlr_output_init_render(wlr, s_.allocator, s_.renderer);
	bool ok = commit(wlr, [&](wlr_output_state &st) {
		wlr_output_state_set_enabled(&st, true);
		if (auto *mode = wlr_output_preferred_mode(wlr)) wlr_output_state_set_mode(&st, mode);
		else wlr_output_state_set_custom_mode(&st, s_.px_width, s_.px_height, 0); // nested window
		if (!primary_) wlr_output_state_set_scale(&st, static_cast<float>(s_.scale));
	});
	if (!ok) {
		error("cannot enable screen {}", wlr->name);
		return;
	}

	auto &o = outputs_.emplace_back();
	o.wlr = wlr;
	o.frame.connect(wlr->events.frame, [this, &o] {
		auto *so = wlr_scene_get_scene_output(s_.scene, o.wlr);
		if (!so) return;
		bool shown = wlr_scene_output_commit(so, nullptr);
		timespec now;
		clock_gettime(CLOCK_MONOTONIC, &now);
		wlr_scene_output_send_frame_done(so, &now);
		if (shown && &o == primary_) frame_shown.notify();
	});
	o.request_state.connect<wlr_output_event_request_state>(wlr->events.request_state, [this, &o](auto *ev) {
		wlr_output_commit_state(o.wlr, ev->state);
		if (&o == primary_) update_size();
		else update_mirrors();
	});
	o.destroy.connect(wlr->events.destroy, [this, &o] { remove(&o); });

	// All screens sit at the origin and look at the same scene.
	auto *lo = wlr_output_layout_add(layout_, wlr, 0, 0);
	wlr_scene_output_layout_add_output(scene_layout_, lo, wlr_scene_output_create(s_.scene, wlr));
	if (!primary_) {
		s_.width = s_.height = 0; // was only the requested size
		make_primary(&o);
	} else {
		info("{} mirrors {}", wlr->name, primary_->wlr->name);
		update_mirrors();
	}
}

void Outputs::remove(Output *output) {
	bool was_primary = output == primary_;
	outputs_.remove_if([&](Output &o) { return &o == output; });
	if (was_primary) make_primary(outputs_.empty() ? nullptr : &outputs_.front());
}

void Outputs::make_primary(Output *output) {
	primary_ = output;
	if (!output) return;
	info("{} is the primary screen", output->wlr->name);
	apply_scale(output->wlr, static_cast<float>(s_.scale));
	update_size();
}

void Outputs::update_size() {
	if (!primary_) return;
	int w, h, pw, ph;
	wlr_output_effective_resolution(primary_->wlr, &w, &h);
	wlr_output_transformed_resolution(primary_->wlr, &pw, &ph);
	if (w <= 0 || h <= 0) return;
	if (w == s_.width && h == s_.height && pw == s_.px_width && ph == s_.px_height) return;
	s_.width = w;
	s_.height = h;
	s_.px_width = pw;
	s_.px_height = ph;
	if (s_.flutter) s_.flutter->send_metrics();
	if (s_.layers) s_.layers->arrange();
	if (s_.lock) s_.lock->resize();
	update_mirrors();
}

void Outputs::update_mirrors() {
	for (auto &o : outputs_) {
		if (&o == primary_ || !o.wlr->width || !s_.width || !s_.height) continue;
		// The whole desktop must fit; the rest of the screen stays black.
		apply_scale(o.wlr, std::min(static_cast<float>(o.wlr->width) / s_.width,
			static_cast<float>(o.wlr->height) / s_.height));
	}
}

void Outputs::set_scale(double scale) {
	if (scale < 0.5 || scale > 4 || !primary_) return;
	s_.scale = scale;
	s_.input->load_cursor_theme();
	apply_scale(primary_->wlr, static_cast<float>(scale));
	update_size();
}

} // namespace klara
