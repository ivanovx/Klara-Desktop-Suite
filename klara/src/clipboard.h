// The clipboard for Sora: the "flutter/platform" calls Clipboard.setData,
// getData and hasStrings, backed by the Wayland selection, so text travels
// between the shell and its clients in both directions.
//
// Reading and writing go through pipes with a program at the other end, which
// may be slow, and the text may be large. So this has a thread of its own
// with an event loop for all pipes at once; it also turns the text into JSON.
// Only the selection itself is for the main thread.
#pragma once

#include <memory>
#include <string>
#include <string_view>
#include <vector>

#include "flutter_embedder.h"
#include "json.h"
#include "threads.h"

struct wlr_data_source;

namespace klara {

struct Server;

class Clipboard {
 public:
	using Reply = const FlutterPlatformMessageResponseHandle *;
	using Text = std::shared_ptr<const std::string>;

	explicit Clipboard(Server &server);
	~Clipboard();

	// False: not a clipboard call.
	bool call(std::string_view method, const Json &args, Reply reply);

 private:
	class Transfer;
	class Source;

	void set_text(std::string text);
	void get_text(Reply reply);
	// On the thread.
	template <typename What>
	void start(int fd, What what);
	// No text: null.
	void answer(Reply reply, const std::string *text);

	Server &server_;
	std::vector<std::unique_ptr<Transfer>> transfers_; // of the thread
	LoopThread thread_{"klara-clipboard"}; // last, so that it ends first
};

} // namespace klara
