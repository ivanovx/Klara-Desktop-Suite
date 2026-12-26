// Screens. The first one shows Sora and defines the desktop; every further
// one mirrors it, scaled to fit (Sora is a single Flutter view, so an
// extended desktop needs one view per screen first).
#pragma once

#include <list>

#include "server.hpp"

namespace klara {

class Outputs {
public:
	explicit Outputs(Server &server);
	~Outputs();

	wlr_output *primary() const { return primary_ ? primary_->wlr : nullptr; }
	wlr_output_layout *layout() const { return layout_; }
	void set_scale(double scale);

	Event frame_shown; // a frame of the current scene went to the primary

private:
	struct Output {
		wlr_output *wlr;
		Listener frame, request_state, destroy;
	};

	void add(wlr_output *wlr);
	void remove(Output *output);
	void make_primary(Output *output);
	void update_size();
	void update_mirrors();

	Server &s_;
	wlr_output_layout *layout_;
	wlr_scene_output_layout *scene_layout_;
	std::list<Output> outputs_;
	Output *primary_ = nullptr;
	Listener new_output_;
};

} // namespace klara
