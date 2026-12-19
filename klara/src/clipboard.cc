#include "clipboard.h"

#include <fcntl.h>

#include <array>
#include <cerrno>
#include <cstring>

#include "flutter.h"
#include "server.h"
#include "wayland.h"

namespace klara {

namespace {

constexpr int64_t TIMEOUT_MS = 2000; // without any progress
constexpr size_t TEXT_MAX = 16 << 20;

constexpr std::array TEXT_TYPES = {
	"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING",
};

const char *text_type_of(wlr_data_source *source) {
	if (!source) return nullptr;
	const auto *begin = static_cast<char **>(source->mime_types.data);
	const auto *end = begin + source->mime_types.size / sizeof(char *);
	for (const char *type : TEXT_TYPES) {
		if (std::any_of(begin, end, [&](const char *offered) { return !strcmp(offered, type); })) return type;
	}
	return nullptr;
}

} // namespace

// One pipe being read or written, on the thread.
class Clipboard::Transfer {
 public:
	Transfer(Clipboard &owner, Fd fd, Text write) : Transfer(owner, std::move(fd), WL_EVENT_WRITABLE) { write_ = std::move(write); }
	Transfer(Clipboard &owner, Fd fd, Reply reply) : Transfer(owner, std::move(fd), WL_EVENT_READABLE) { reply_ = reply; }
	~Transfer() {
		if (io_) wl_event_source_remove(io_);
	}

	// Not if it is a plain file.
	bool works() const { return io_; }

	void finish(bool complete) {
		if (reply_) {
			// A NUL would end the text early for everyone else too.
			read_.resize(std::min(read_.find('\0'), read_.size()));
			// Half a text is worse than none.
			owner_.answer(reply_, complete ? &read_ : nullptr);
		}
		erase_owned(owner_.transfers_, this);
	}

 private:
	Transfer(Clipboard &owner, Fd fd, uint32_t mask)
		: owner_(owner), fd_(std::move(fd)), timer_(owner.thread_.loop(), [this] { finish(false); }) {
		fcntl(fd_.get(), F_SETFL, fcntl(fd_.get(), F_GETFL) | O_NONBLOCK);
		fcntl(fd_.get(), F_SETFD, FD_CLOEXEC);
		io_ = wl_event_loop_add_fd(owner.thread_.loop(), fd_.get(), mask, [](int, uint32_t, void *self) {
			auto *t = static_cast<Transfer *>(self);
			if (t->write_) t->write();
			else t->read();
			return 0;
		}, this);
		timer_.set(TIMEOUT_MS);
	}

	void write() {
		const ssize_t n = ::write(fd_.get(), write_->data() + done_, write_->size() - done_);
		if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
		if (n <= 0) return finish(false);
		done_ += size_t(n);
		if (done_ == write_->size()) finish(true);
		else timer_.set(TIMEOUT_MS);
	}

	void read() {
		const size_t had = read_.size();
		read_.resize(had + (64 << 10));
		const ssize_t n = ::read(fd_.get(), read_.data() + had, read_.size() - had);
		const int error = errno;
		read_.resize(had + size_t(std::max<ssize_t>(n, 0)));
		if (n < 0 && (error == EAGAIN || error == EINTR)) return;
		if (n <= 0) return finish(true);
		if (read_.size() > TEXT_MAX) return finish(false);
		timer_.set(TIMEOUT_MS);
	}

	Clipboard &owner_;
	Fd fd_;
	Timer timer_;
	wl_event_source *io_;
	Text write_;
	size_t done_ = 0;
	std::string read_;
	Reply reply_ = nullptr;
};

template <typename What>
void Clipboard::start(int fd, What what) {
	Transfer &t = *transfers_.emplace_back(std::make_unique<Transfer>(*this, Fd(fd), std::move(what)));
	if (!t.works()) t.finish(false);
}

// ── Sora's text, offered to clients ───────────────────────────────────────

class Clipboard::Source {
 public:
	Source(Clipboard &owner, std::string text) : owner_(owner), text_(std::make_shared<const std::string>(std::move(text))) {
		wlr_data_source_init(&base_, &impl);
		for (const char *type : TEXT_TYPES) {
			if (auto *p = static_cast<char **>(wl_array_add(&base_.mime_types, sizeof(char *)))) *p = strdup(type);
		}
	}

	static Source *of(wlr_data_source *base) {
		return base && base->impl == &impl ? reinterpret_cast<Source *>(base) : nullptr;
	}

	wlr_data_source *base() { return &base_; }
	const Text &text() const { return text_; }

 private:
	void send(int fd) {
		// The thread shares the text: the clipboard may change meanwhile.
		owner_.thread_.post([&owner = owner_, text = text_, fd] { owner.start(fd, text); });
	}

	static const wlr_data_source_impl impl;
	wlr_data_source base_ = {}; // first, so that this is one
	Clipboard &owner_;
	const Text text_;
};

const wlr_data_source_impl Clipboard::Source::impl = {
	.send = [](wlr_data_source *base, const char *, int32_t fd) { of(base)->send(fd); },
	.accept = nullptr,
	.destroy = [](wlr_data_source *base) { delete of(base); }, // the seat owns it
	.dnd_drop = nullptr,
	.dnd_finish = nullptr,
	.dnd_action = nullptr,
};

void Clipboard::set_text(std::string text) {
	wlr_seat_set_selection(server_.seat, (new Source(*this, std::move(text)))->base(), wl_display_next_serial(server_.display));
}

// ── what was copied ───────────────────────────────────────────────────────

void Clipboard::answer(Reply reply, const std::string *text) {
	std::string json = "[null]";
	if (text) {
		json = "[{\"text\":";
		json_quote(json, *text);
		json += "}]";
	}
	server_.main->post([&server = server_, reply, json = std::move(json)] { server.flutter->respond(reply, json); });
}

void Clipboard::get_text(Reply reply) {
	wlr_data_source *source = server_.seat->selection_source;
	if (const Source *own = Source::of(source)) {
		thread_.post([this, reply, text = own->text()] { answer(reply, text.get()); });
		return;
	}
	const char *type = text_type_of(source);
	int fds[2];
	if (!type || pipe2(fds, O_CLOEXEC) < 0) {
		server_.flutter->respond(reply, "[null]");
		return;
	}
	thread_.post([this, reply, fd = fds[0]] { start(fd, reply); });
	wlr_data_source_send(source, type, fds[1]); // closes its end
}

bool Clipboard::call(std::string_view method, const Json &args, Reply reply) {
	// While locked nobody should find out or change what was copied.
	const bool locked = server_.locked;
	if (method == "Clipboard.setData") {
		if (!locked) set_text(args["text"].text());
		server_.flutter->respond(reply, "[null]");
	} else if (method == "Clipboard.getData") {
		if (locked) server_.flutter->respond(reply, "[null]");
		else get_text(reply);
	} else if (method == "Clipboard.hasStrings") {
		const bool any = !locked && text_type_of(server_.seat->selection_source);
		server_.flutter->respond(reply, any ? "[{\"value\":true}]" : "[{\"value\":false}]");
	} else {
		return false;
	}
	return true;
}

Clipboard::Clipboard(Server &server) : server_(server) {}

Clipboard::~Clipboard() {
	thread_.post([this] { transfers_.clear(); });
}

} // namespace klara
