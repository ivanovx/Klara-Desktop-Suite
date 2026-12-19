// skal — runs a program on a pseudo terminal and passes it to Sora, which
// draws the window.
//
//   skal [-e] [command [args…]]   opens a new Skal window (no command: shell)
//   skal --stdio [command…]       the same on stdin/stdout; Sora's own tabs
//
// Frames in both directions: type (1 byte), length (4 bytes, big endian), data.
//   Sora → skal   d input     r columns,rows (16 bit each, big endian)
//   skal → Sora   h command   p pid    d output    x exit status (1 byte)
// When Sora goes away the program gets SIGHUP, as with any closed terminal.
//
// Three threads, so that neither direction nor a slow reader holds up another:
//   main     Sora → program, sizes, the end of either
//   reader   takes the program's output, as fast as it comes
//   writer   gives it to Sora, as fast as it goes
#include <fcntl.h>
#include <poll.h>
#include <pty.h>
#include <pwd.h>
#include <sys/eventfd.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <condition_variable>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <thread>

namespace {

constexpr size_t HIGH = 256 * 1024;   // output Sora has not taken yet
constexpr size_t FRAME_MAX = 1 << 20;
constexpr size_t LAST_WORDS = 16 * HIGH;
constexpr size_t CHUNK = 64 * 1024;

void put_frame(std::string &to, char type, std::string_view data) {
	const auto n = uint32_t(data.size());
	const char head[5] = {type, char(n >> 24), char(n >> 16), char(n >> 8), char(n)};
	to.append(head, sizeof(head));
	to.append(data);
}

void set_nonblocking(int fd) {
	fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
}

bool try_again() {
	return errno == EAGAIN || errno == EINTR;
}

// Stays readable once it was set. May be set by a signal handler.
class Event {
 public:
	Event() : fd_(eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK)) {}
	~Event() { close(fd_); }
	Event(const Event &) = delete;
	Event &operator=(const Event &) = delete;
	void set() const {
		const uint64_t one = 1;
		if (write(fd_, &one, sizeof(one)) < 0) { /* it is set */ }
	}
	void clear() const {
		uint64_t v;
		if (read(fd_, &v, sizeof(v)) < 0) { /* it was not */ }
	}
	int fd() const { return fd_; }

 private:
	const int fd_;
};

// Frames on their way to Sora, written by a thread of its own. Whole buffers
// change hands: one fills up while the other is written.
class Writer {
 public:
	// `gone` is set when the other side is.
	Writer(int fd, const Event &gone) : fd_(fd), gone_(gone), thread_([this] { run(); }) {}
	~Writer() { // whether all was written or not
		{
			std::lock_guard lock(mutex_);
			closed_ = broken_ = true;
		}
		halt_.set();
		changed_.notify_all();
		if (thread_.joinable()) thread_.join();
	}

	void send(char type, std::string_view data) {
		{
			std::lock_guard lock(mutex_);
			if (!broken_) put_frame(waiting_, type, data);
		}
		changed_.notify_all();
	}

	// Returns when there is room for more. False: nobody reads it any more.
	bool wait_for_room() {
		std::unique_lock lock(mutex_);
		changed_.wait(lock, [this] { return broken_ || waiting_.size() < HIGH; });
		return !broken_;
	}

	// Returns when Sora has it all, or is gone.
	void finish() {
		{
			std::lock_guard lock(mutex_);
			closed_ = true;
		}
		changed_.notify_all();
		thread_.join();
	}

	// For those who wait for room.
	void give_up() {
		{
			std::lock_guard lock(mutex_);
			broken_ = true;
		}
		halt_.set();
		changed_.notify_all();
	}

 private:
	void run() {
		std::string now;
		for (;;) {
			{
				std::unique_lock lock(mutex_);
				changed_.wait(lock, [this] { return broken_ || closed_ || !waiting_.empty(); });
				if (broken_ || waiting_.empty()) return;
				now.clear();
				now.swap(waiting_);
			}
			changed_.notify_all();
			if (write_all(now)) continue;
			{
				std::lock_guard lock(mutex_);
				broken_ = true;
			}
			changed_.notify_all();
			gone_.set();
			return;
		}
	}

	bool write_all(std::string_view data) {
		while (!data.empty()) {
			const ssize_t n = write(fd_, data.data(), data.size());
			if (n >= 0) {
				data.remove_prefix(size_t(n));
				continue;
			}
			if (!try_again()) return false;
			pollfd p[2] = {{.fd = fd_, .events = POLLOUT}, {.fd = halt_.fd(), .events = POLLIN}};
			poll(p, 2, -1);
			if (p[1].revents) return false;
		}
		return true;
	}

	const int fd_;
	const Event &gone_;
	const Event halt_;
	std::mutex mutex_;
	std::condition_variable changed_;
	std::string waiting_;
	bool closed_ = false; // nothing more will come
	bool broken_ = false; // nothing more can go
	std::thread thread_;
};

// The program's output, read by a thread of its own.
class Reader {
 public:
	// `ended` is set when nobody has the terminal open any more.
	Reader(int master, Writer &writer, const Event &ended) : master_(master), writer_(writer), ended_(ended), thread_([this] { run(); }) {}
	~Reader() { thread_.join(); } // after Writer::give_up or end

	// The program ended: takes its last words. Something it left in the
	// background may hold the terminal open, so this does not wait for that.
	void end() {
		last_ = true;
		wake_.set();
	}
	// Takes nothing more.
	void stop() {
		stop_ = true;
		wake_.set();
	}

 private:
	void run() {
		std::string chunk(CHUNK, '\0');
		size_t since_end = 0;
		while (writer_.wait_for_room() && !stop_) {
			const bool last = last_; // before reading: all it wrote is there then
			const ssize_t n = read(master_, chunk.data(), chunk.size());
			if (n > 0) {
				writer_.send('d', {chunk.data(), size_t(n)});
				if (last && (since_end += size_t(n)) >= LAST_WORDS) return;
			} else if (n == 0 || !try_again()) {
				ended_.set();
				return;
			} else if (last) {
				return;
			} else {
				pollfd p[2] = {{.fd = master_, .events = POLLIN}, {.fd = wake_.fd(), .events = POLLIN}};
				poll(p, 2, -1);
			}
		}
	}

	const int master_;
	Writer &writer_;
	const Event &ended_;
	const Event wake_;
	std::atomic<bool> last_{false}, stop_{false};
	std::thread thread_;
};

int connect_sora() {
	const auto env = [](const char *name) -> std::string {
		const char *v = getenv(name);
		return v ? v : "";
	};
	const char *given = getenv("SKAL_SOCK");
	const std::string path = given ? given : env("XDG_RUNTIME_DIR") + "/klara-skal-" + env("WAYLAND_DISPLAY") + ".sock";
	sockaddr_un a = {.sun_family = AF_UNIX};
	if (path.size() >= sizeof(a.sun_path)) return -1;
	memcpy(a.sun_path, path.c_str(), path.size() + 1);
	const int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (fd >= 0 && connect(fd, reinterpret_cast<sockaddr *>(&a), sizeof(a)) == 0) return fd;
	if (fd >= 0) close(fd);
	return -1;
}

// In the child, which has only this thread: nothing here may need another.
[[noreturn]] void run_program(char **cmd, const char *shell) {
	signal(SIGCHLD, SIG_DFL);
	signal(SIGPIPE, SIG_DFL);
	sigset_t none;
	sigemptyset(&none);
	sigprocmask(SIG_SETMASK, &none, nullptr);
	if (cmd[0]) {
		execvp(cmd[0], cmd);
		dprintf(2, "skal: %s: %s\r\n", cmd[0], strerror(errno));
		_exit(127);
	}
	execl(shell, shell, static_cast<char *>(nullptr));
	execl("/bin/sh", "/bin/sh", static_cast<char *>(nullptr));
	_exit(127);
}

void set_environment() {
	setenv("TERM", "xterm-256color", 1);
	setenv("COLORTERM", "truecolor", 1);
	setenv("TERM_PROGRAM", "Skal", 1);
	// What another terminal said about itself does not hold here.
	for (const char *stale : {"TERM_PROGRAM_VERSION", "COLUMNS", "LINES", "VTE_VERSION", "WT_SESSION", "TMUX", "STY", "SKAL_SOCK"}) {
		unsetenv(stale);
	}
}

std::string users_shell() {
	const char *sh = getenv("SHELL");
	if (sh && *sh && access(sh, X_OK) == 0) return sh;
	const passwd *pw = getpwuid(getuid());
	return pw && pw->pw_shell && *pw->pw_shell ? pw->pw_shell : "/bin/sh";
}

int exit_status(int status) {
	return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}

const Event *child_event; // for the signal handler

// One terminal, from the first frame to the last.
class Session {
 public:
	Session(int in, int out, char **cmd) : in_(in), cmd_(cmd), writer_(out, gone_) {
		child_event = &child_;
		struct sigaction action = {};
		action.sa_handler = [](int) {
			const int e = errno;
			child_event->set();
			errno = e;
		};
		action.sa_flags = SA_RESTART | SA_NOCLDSTOP;
		sigaction(SIGCHLD, &action, nullptr);
	}

	~Session() {
		if (reader_) {
			reader_->stop();
			writer_.give_up();
			reader_.reset();
		}
		if (master_ >= 0) close(master_); // SIGHUP for the foreground job
		if (pid_ > 0 && !status_) {
			kill(pid_, SIGHUP);
			kill(pid_, SIGCONT); // stopped jobs would never notice
		}
	}

	int run() {
		std::string line;
		for (char **c = cmd_; *c; c++) line += (c == cmd_ ? "" : " ") + std::string(*c);
		writer_.send('h', std::string_view(line).substr(0, 4096));

		std::string chunk(CHUNK, '\0');
		for (;;) {
			const bool started = master_ >= 0;
			pollfd p[] = {
				{.fd = to_program_.size() < HIGH ? in_ : -1, .events = POLLIN},
				{.fd = started && !to_program_.empty() ? master_ : -1, .events = POLLOUT},
				{.fd = child_.fd(), .events = POLLIN},
				{.fd = ended_.fd(), .events = POLLIN},
				{.fd = gone_.fd(), .events = POLLIN},
			};
			// Without a first size the program starts with 80x24.
			const int r = poll(p, std::size(p), started ? -1 : 2000);
			if (r < 0 && errno != EINTR) return 0;
			if (r < 0) continue;
			if (p[4].revents) return 0;

			if (p[0].revents) {
				const ssize_t n = read(in_, chunk.data(), chunk.size());
				if (n == 0 || (n < 0 && !try_again())) return 0;
				if (n > 0) from_sora_.append(chunk, 0, size_t(n));
			}
			std::optional<winsize> size;
			if (!take_frames(size)) return 0;
			if (!started && (size || r == 0)) {
				if (!start(size.value_or(winsize{.ws_row = 24, .ws_col = 80}))) return 1;
			} else if (started && size) {
				ioctl(master_, TIOCSWINSZ, &*size);
			}

			if (p[2].revents) {
				child_.clear();
				int status;
				if (pid_ > 0 && waitpid(pid_, &status, WNOHANG) == pid_) status_ = exit_status(status);
			}
			if (p[3].revents && !status_) {
				int status;
				status_ = waitpid(pid_, &status, 0) == pid_ ? exit_status(status) : 0;
			}
			if (status_) {
				reader_->end();
				reader_.reset();
				const char code = char(*status_);
				writer_.send('x', {&code, 1});
				writer_.finish();
				return *status_;
			}
			write_to_program();
		}
	}

 private:
	// False: this is not Sora.
	bool take_frames(std::optional<winsize> &size) {
		size_t used = 0;
		while (from_sora_.size() - used >= 5) {
			const auto *f = reinterpret_cast<const unsigned char *>(from_sora_.data()) + used;
			const uint32_t n = uint32_t(f[1]) << 24 | uint32_t(f[2]) << 16 | uint32_t(f[3]) << 8 | f[4];
			if (n > FRAME_MAX) return false;
			if (from_sora_.size() - used - 5 < n) break;
			if (f[0] == 'd') to_program_.append(from_sora_, used + 5, n);
			if (f[0] == 'r' && n >= 4) {
				size = winsize{.ws_row = static_cast<unsigned short>(f[7] << 8 | f[8]), .ws_col = static_cast<unsigned short>(f[5] << 8 | f[6])};
			}
			used += 5 + n;
		}
		from_sora_.erase(0, used);
		return true;
	}

	bool start(winsize size) {
		// Before the fork: the child must not need memory or locks that
		// another thread may have at that moment.
		set_environment();
		const std::string shell = users_shell();
		pid_ = forkpty(&master_, nullptr, nullptr, &size);
		if (pid_ < 0) return false;
		if (pid_ == 0) run_program(cmd_, shell.c_str());
		fcntl(master_, F_SETFD, FD_CLOEXEC);
		set_nonblocking(master_);
		writer_.send('p', std::to_string(pid_));
		reader_.emplace(master_, writer_, ended_);
		return true;
	}

	void write_to_program() {
		size_t done = 0;
		while (master_ >= 0 && done < to_program_.size()) {
			const ssize_t n = write(master_, to_program_.data() + done, to_program_.size() - done);
			if (n <= 0) break; // later, or never: then the reader notices
			done += size_t(n);
		}
		to_program_.erase(0, done);
	}

	const int in_;
	char **const cmd_;
	const Event child_, ended_, gone_; // SIGCHLD, terminal closed, Sora gone
	std::string from_sora_, to_program_;
	int master_ = -1;
	pid_t pid_ = 0;
	std::optional<int> status_; // of the program, once it ended
	Writer writer_;
	std::optional<Reader> reader_;
};

} // namespace

int main(int argc, char **argv) {
	const std::string_view first = argc > 1 ? argv[1] : "";
	if (first == "--help" || first == "-h") {
		puts("usage: skal [-e] [command [args...]]   open a Skal window");
		return 0;
	}
	const bool stdio = first == "--stdio";
	int at = stdio ? 2 : 1, in = STDIN_FILENO, out = STDOUT_FILENO;
	if (at < argc && (argv[at] == std::string_view("-e") || argv[at] == std::string_view("--"))) at++;
	if (!stdio) {
		in = out = connect_sora();
		if (in < 0) {
			fprintf(stderr, "skal: Skal is part of the Klara desktop, which is not running here\n");
			return 1;
		}
	}
	signal(SIGPIPE, SIG_IGN);
	set_nonblocking(in);
	set_nonblocking(out);
	return Session(in, out, argv + at).run();
}
