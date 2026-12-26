// Screens. The first one shows Sora and defines the desktop; every further
// one mirrors it, scaled to fit (Sora is a single Flutter view, so an extended
// desktop needs one view per screen first).
#pragma once

#include <memory>
#include <vector>

#include "wayland.h"

namespace klara {

struct Server;

class Outputs {
 public:
	explicit Outputs(Server &server);
	~Outputs();

	wlr_output *primary() const;
	void set_scale(double scale);

 private:
	class Output;

	void on_new_output(wlr_output *wlr);
	void remove(const Output *output);
	void make_primary(Output *output);
	void update_size();
	void update_mirrors();

	Server &server_;
	std::vector<std::unique_ptr<Output>> outputs_;
	Output *primary_ = nullptr;
	Listener new_output_;
};

} // namespace klara
