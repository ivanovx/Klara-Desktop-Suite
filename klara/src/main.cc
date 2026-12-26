// klara — Wayland compositor whose whole UI is the Flutter app Sora.
//
//   klara --assets <sora/build/flutter_assets> --icu <icudtl.dat>
//         [--size 1440x900] [--scale 1.25] [-s "startup command"]
//
// KLARA_SCALE is the scale if none is given, KLARA_NO_XWAYLAND leaves X11
// programs out.
//
// Nested inside another Wayland session (e.g. WSLg) it opens a window;
// started from a TTY it takes over the display through DRM/KMS.
#include <fcntl.h>
#include <getopt.h>
#include <unistd.h>

#include <csignal>
#include <cstdio>
#include <cstdlib>

#include "server.h"

// SIGTERM and SIGINT end the session cleanly. A pipe instead of signalfd: that
// would leave the signals blocked in every program Sora starts.
static int signal_pipe[2];

static void end_on_signals(klara::Server &server) {
	if (pipe2(signal_pipe, O_CLOEXEC | O_NONBLOCK) < 0) return;
	wl_event_loop_add_fd(server.loop, signal_pipe[0], WL_EVENT_READABLE, [](int, uint32_t, void *display) {
		wl_display_terminate(static_cast<wl_display *>(display));
		return 0;
	}, server.display);
	struct sigaction action = {};
	action.sa_handler = [](int) {
		if (write(signal_pipe[1], "", 1) < 0) { /* already pending */ }
	};
	action.sa_flags = SA_RESTART;
	sigaction(SIGTERM, &action, nullptr);
	sigaction(SIGINT, &action, nullptr);
}

int main(int argc, char *argv[]) {
	wlr_log_init(getenv("KLARA_DEBUG") ? WLR_DEBUG : WLR_INFO, nullptr);
	klara::Options o;
	if (const char *scale = getenv("KLARA_SCALE")) o.scale = atof(scale);
	static const option options[] = {
		{"assets", required_argument, nullptr, 'a'},
		{"icu", required_argument, nullptr, 'i'},
		{"size", required_argument, nullptr, 'z'},
		{"scale", required_argument, nullptr, 'c'},
		{"startup", required_argument, nullptr, 's'},
		{"no-vm-service", no_argument, nullptr, 'n'},
		{},
	};
	for (int c; (c = getopt_long(argc, argv, "s:", options, nullptr)) != -1;) {
		switch (c) {
		case 'a': o.assets = optarg; break;
		case 'i': o.icu = optarg; break;
		case 'z': sscanf(optarg, "%dx%d", &o.width, &o.height); break;
		case 'c': o.scale = atof(optarg); break;
		case 's': o.startup = optarg; break;
		case 'n': o.no_vm_service = true; break;
		default:
			fprintf(stderr, "usage: %s --assets DIR --icu FILE [--size WxH] [--scale S] [--no-vm-service] [-s CMD]\n", argv[0]);
			return 1;
		}
	}
	if (o.assets.empty() || o.icu.empty()) {
		fprintf(stderr, "klara: --assets and --icu are required\n");
		return 1;
	}
	// A program may close the pipe it pastes from. Caught, not ignored: what
	// the shell starts gets the default back.
	signal(SIGPIPE, [](int) {});

	klara::Server server(o);
	if (!server.start()) return 1;
	end_on_signals(server);
	server.run();
	return 0;
}
