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
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pty.h>
#include <pwd.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

enum { HIGH = 256 * 1024, FRAME_MAX = 1 << 20 };

struct buf {
	char *data;
	size_t len, cap;
};

static void put(struct buf *b, const void *p, size_t n) {
	if (b->len + n > b->cap) {
		b->cap = (b->len + n) * 2;
		b->data = realloc(b->data, b->cap);
		if (!b->data) abort();
	}
	memcpy(b->data + b->len, p, n);
	b->len += n;
}

static void drop(struct buf *b, size_t n) {
	memmove(b->data, b->data + n, b->len - n);
	b->len -= n;
}

static void frame(struct buf *b, char type, const void *p, uint32_t n) {
	unsigned char h[5] = {(unsigned char)type, n >> 24, n >> 16, n >> 8, n};
	put(b, h, 5);
	put(b, p, n);
}

// Writes what fits. False when the other side is gone.
static bool flush(int fd, struct buf *b) {
	while (b->len) {
		ssize_t n = write(fd, b->data, b->len);
		if (n < 0) return errno == EAGAIN || errno == EINTR;
		drop(b, (size_t)n);
	}
	return true;
}

static int child_pipe[2];

static void on_child(int sig) {
	(void)sig;
	int e = errno;
	if (write(child_pipe[1], "x", 1) < 0) {}
	errno = e;
}

static void nonblock(int fd) { fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK); }

static int connect_sora(void) {
	struct sockaddr_un a = {.sun_family = AF_UNIX};
	const char *path = getenv("SKAL_SOCK"), *run = getenv("XDG_RUNTIME_DIR"), *wl = getenv("WAYLAND_DISPLAY");
	int n = path ? snprintf(a.sun_path, sizeof(a.sun_path), "%s", path)
	             : snprintf(a.sun_path, sizeof(a.sun_path), "%s/klara-skal-%s.sock", run ? run : "", wl ? wl : "");
	if (n < 0 || (size_t)n >= sizeof(a.sun_path)) return -1;
	int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (fd >= 0 && connect(fd, (struct sockaddr *)&a, sizeof(a)) == 0) return fd;
	if (fd >= 0) close(fd);
	return -1;
}

static void run_program(char **cmd) {
	signal(SIGCHLD, SIG_DFL);
	signal(SIGPIPE, SIG_DFL);
	sigset_t none;
	sigemptyset(&none);
	sigprocmask(SIG_SETMASK, &none, NULL);
	setenv("TERM", "xterm-256color", 1);
	setenv("COLORTERM", "truecolor", 1);
	setenv("TERM_PROGRAM", "Skal", 1);
	// What another terminal said about itself does not hold here.
	const char *stale[] = {"TERM_PROGRAM_VERSION", "COLUMNS", "LINES", "VTE_VERSION", "WT_SESSION", "TMUX", "STY", "SKAL_SOCK"};
	for (size_t i = 0; i < sizeof(stale) / sizeof(*stale); i++) unsetenv(stale[i]);
	if (cmd[0]) {
		execvp(cmd[0], cmd);
		fprintf(stderr, "skal: %s: %s\r\n", cmd[0], strerror(errno));
		_exit(127);
	}
	const char *sh = getenv("SHELL");
	if (!sh || !*sh || access(sh, X_OK) != 0) {
		struct passwd *pw = getpwuid(getuid());
		sh = pw && pw->pw_shell && *pw->pw_shell ? pw->pw_shell : "/bin/sh";
	}
	execl(sh, sh, (char *)NULL);
	execl("/bin/sh", "/bin/sh", (char *)NULL);
	_exit(127);
}

int main(int argc, char **argv) {
	int at = 1, in = 0, out = 1;
	bool stdio = argc > 1 && !strcmp(argv[1], "--stdio");
	if (stdio) at++;
	else if (argc > 1 && (!strcmp(argv[1], "--help") || !strcmp(argv[1], "-h"))) {
		puts("usage: skal [-e] [command [args...]]   open a Skal window");
		return 0;
	}
	if (at < argc && (!strcmp(argv[at], "-e") || !strcmp(argv[at], "--"))) at++;
	char **cmd = argv + at;
	if (!stdio) {
		in = out = connect_sora();
		if (in < 0) {
			fprintf(stderr, "skal: Skal is part of the Klara desktop, which is not running here\n");
			return 1;
		}
	}
	signal(SIGPIPE, SIG_IGN);
	if (pipe2(child_pipe, O_CLOEXEC | O_NONBLOCK) != 0) return 1;
	struct sigaction sa = {.sa_handler = on_child, .sa_flags = SA_RESTART | SA_NOCLDSTOP};
	sigaction(SIGCHLD, &sa, NULL);

	struct buf to_sora = {0}, from_sora = {0}, to_pty = {0};
	if (cmd[0]) {
		struct buf line = {0};
		for (char **c = cmd; *c; c++) {
			if (c != cmd) put(&line, " ", 1);
			put(&line, *c, strlen(*c));
		}
		frame(&to_sora, 'h', line.data, (uint32_t)(line.len < 4096 ? line.len : 4096));
		free(line.data);
	} else {
		frame(&to_sora, 'h', "", 0);
	}
	nonblock(in);
	nonblock(out);

	int master = -1;
	pid_t pid = 0;
	bool gone = false; // Sora
	int status = -1;   // of the program, once it ended
	char chunk[65536];
	while (!gone) {
		bool started = master >= 0;
		struct pollfd p[4] = {
			{.fd = to_pty.len < HIGH ? in : -1, .events = POLLIN},
			{.fd = to_sora.len ? out : -1, .events = POLLOUT},
			{.fd = started ? master : -1, .events = (short)((to_sora.len < HIGH ? POLLIN : 0) | (to_pty.len ? POLLOUT : 0))},
			{.fd = child_pipe[0], .events = POLLIN},
		};
		// Without a first size the program starts with 80x24.
		int r = poll(p, 4, started ? -1 : 2000);
		if (r < 0 && errno != EINTR) break;
		if (r < 0) continue;

		if (p[0].revents) {
			ssize_t n = read(in, chunk, sizeof(chunk));
			if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) gone = true;
			else if (n > 0) put(&from_sora, chunk, (size_t)n);
		}
		struct winsize ws = {.ws_col = 80, .ws_row = 24};
		bool resize = false;
		size_t used = 0;
		while (from_sora.len - used >= 5) {
			unsigned char *f = (unsigned char *)from_sora.data + used;
			uint32_t n = (uint32_t)f[1] << 24 | f[2] << 16 | f[3] << 8 | f[4];
			if (n > FRAME_MAX) {
				gone = true;
				break;
			}
			if (from_sora.len - used - 5 < n) break;
			if (f[0] == 'd') put(&to_pty, f + 5, n);
			if (f[0] == 'r' && n >= 4) {
				ws.ws_col = (unsigned short)(f[5] << 8 | f[6]);
				ws.ws_row = (unsigned short)(f[7] << 8 | f[8]);
				resize = true;
			}
			used += 5 + n;
		}
		if (used) drop(&from_sora, used);
		if (gone) break;

		if (!started && (resize || r == 0)) {
			pid = forkpty(&master, NULL, NULL, &ws);
			if (pid < 0) return 1;
			if (pid == 0) run_program(cmd);
			fcntl(master, F_SETFD, FD_CLOEXEC);
			nonblock(master);
			char num[16];
			frame(&to_sora, 'p', num, (uint32_t)snprintf(num, sizeof(num), "%d", (int)pid));
		} else if (started && resize) {
			ioctl(master, TIOCSWINSZ, &ws);
		}

		bool child = false;
		if (p[3].revents) {
			while (read(child_pipe[0], chunk, sizeof(chunk)) > 0) {}
			int st;
			if (pid > 0 && waitpid(pid, &st, WNOHANG) == pid) {
				status = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
				child = true;
			}
		}
		if (started && (p[2].revents & (POLLIN | POLLHUP | POLLERR))) {
			ssize_t n = read(master, chunk, sizeof(chunk));
			if (n > 0) frame(&to_sora, 'd', chunk, (uint32_t)n);
			else if (n == 0 || (errno != EAGAIN && errno != EINTR)) {
				// Nobody has the terminal open any more.
				if (status < 0) {
					int st;
					if (waitpid(pid, &st, 0) == pid) status = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
					else status = 0;
				}
				child = true;
			}
		}
		if (child) {
			// The program ended; take its last words. Something it left in
			// the background may hold the terminal open: do not wait for it.
			ssize_t n;
			while (to_sora.len < 16 * HIGH && (n = read(master, chunk, sizeof(chunk))) > 0)
				frame(&to_sora, 'd', chunk, (uint32_t)n);
			unsigned char code = (unsigned char)status;
			frame(&to_sora, 'x', &code, 1);
			fcntl(out, F_SETFL, fcntl(out, F_GETFL) & ~O_NONBLOCK);
			flush(out, &to_sora);
			return status;
		}
		if (master >= 0 && to_pty.len) flush(master, &to_pty);
		if (to_sora.len && !flush(out, &to_sora)) gone = true;
	}
	if (master >= 0) close(master); // SIGHUP for the foreground job
	if (pid > 0 && status < 0) {
		kill(pid, SIGHUP);
		kill(pid, SIGCONT); // stopped jobs would never notice
	}
	return 0;
}
