// klara — Wayland compositor whose whole UI is the Flutter app Sora.
//
//   klara --assets <sora/build/flutter_assets> --icu <icudtl.dat>
//         [--size 1440x900] [--scale 1.25] [-s "startup command"]
//
// An installed Klara finds the assets and icudtl.dat by itself. KLARA_SCALE,
// XKB_DEFAULT_LAYOUT/VARIANT/OPTIONS and KLARA_NO_XWAYLAND are honoured.
//
// Nested inside another Wayland session (e.g. WSLg) it opens a window;
// started from a TTY it takes over the display through DRM/KMS.
#include <expected>
#include <filesystem>

#include <csignal>

#include <fcntl.h>
#include <getopt.h>
#include <unistd.h>

#include "capture.hpp"
#include "flutter.hpp"
#include "ime.hpp"
#include "input.hpp"
#include "layers.hpp"
#include "lock.hpp"
#include "outputs.hpp"
#include "protocols.hpp"
#include "server.hpp"
#include "shell.hpp"
#include "xwayland.hpp"

namespace klara {

Server::Server(Options o)
	: options(std::move(o)), display(wl_display_create()), loop(wl_display_get_event_loop(display)),
	  width(options.width), height(options.height), px_width(options.width), px_height(options.height),
	  scale(options.scale) {}

bool Server::start() {
	backend = wlr_backend_autocreate(display, &session);
	if (!backend) return false;
	renderer = wlr_renderer_autocreate(backend);
	if (!renderer) return false;
	wlr_renderer_init_wl_display(renderer, display);
	allocator = wlr_allocator_autocreate(backend, renderer);
	if (!allocator) return false;
	compositor = wlr_compositor_create(display, 5, renderer);
	wlr_subcompositor_create(display);
	wlr_data_device_manager_create(display);

	scene = wlr_scene_create();
	const float black[4] = {0, 0, 0, 1};
	wlr_scene_rect_create(&scene->tree, 16384, 16384, black);
	clients_tree = wlr_scene_tree_create(&scene->tree);
	flutter_node = wlr_scene_buffer_create(&scene->tree, nullptr);
	for (auto *tree : {&layer_top_tree, &popups_tree, &layer_overlay_tree, &drag_tree, &lock_tree})
		*tree = wlr_scene_tree_create(&scene->tree);

	outputs = std::make_unique<Outputs>(*this);
	flutter = std::make_unique<FlutterHost>(*this);
	shell = std::make_unique<Shell>(*this);
	input = std::make_unique<Input>(*this);
	capture = std::make_unique<Capture>(*this);
	protocols = std::make_unique<Protocols>(*this);
	layers = std::make_unique<LayerShell>(*this);
	lock = std::make_unique<SessionLock>(*this);
	ime = std::make_unique<Ime>(*this);
	xwayland = std::make_unique<XWayland>(*this);

	const char *socket = wl_display_add_socket_auto(display);
	if (!socket || !wlr_backend_start(backend)) return false;
	// Children (and Sora's Process.start) connect to us.
	setenv("WAYLAND_DISPLAY", socket, true);
	setenv("KLARA_COMPOSITOR", "1", true);
	xwayland->start(); // sets DISPLAY

	if (auto ok = flutter->start(); !ok) {
		error("{}", ok.error());
		return false;
	}
	info("running on WAYLAND_DISPLAY={} ({}x{})", socket, width, height);

	if (!options.startup.empty() && fork() == 0) {
		execl("/bin/sh", "/bin/sh", "-c", options.startup.c_str(), static_cast<char *>(nullptr));
		_exit(127);
	}
	return true;
}

Server::~Server() {
	// Coroutines and Dart calls first, then clients (their windows report to
	// the objects below), then those objects, then what they listen to.
	if (flutter) flutter->stop();
	if (capture) capture->stop();
	if (xwayland) xwayland->stop();
	wl_display_destroy_clients(display);
	xwayland.reset();
	ime.reset();
	lock.reset();
	layers.reset();
	protocols.reset();
	capture.reset();
	input.reset();
	shell.reset();
	flutter.reset();
	outputs.reset();
	if (scene) wlr_scene_node_destroy(&scene->tree.node);
	if (allocator) wlr_allocator_destroy(allocator);
	if (renderer) wlr_renderer_destroy(renderer);
	if (backend) wlr_backend_destroy(backend);
	wl_display_destroy(display);
}

static std::expected<Options, std::string> parse_options(int argc, char *argv[]) {
	Options o;
	if (const char *s = getenv("KLARA_SCALE")) o.scale = atof(s);
#ifdef KLARA_DATADIR
	namespace fs = std::filesystem;
	std::error_code ec;
	if (fs::exists(KLARA_DATADIR "/flutter_assets", ec)) o.assets = KLARA_DATADIR "/flutter_assets";
	if (fs::exists(KLARA_DATADIR "/icudtl.dat", ec)) o.icu = KLARA_DATADIR "/icudtl.dat";
#endif
	static const option longs[] = {
		{"assets", required_argument, nullptr, 'a'}, {"icu", required_argument, nullptr, 'i'},
		{"size", required_argument, nullptr, 'z'},   {"scale", required_argument, nullptr, 'c'},
		{"startup", required_argument, nullptr, 's'}, {nullptr, 0, nullptr, 0},
	};
	for (int c; (c = getopt_long(argc, argv, "s:", longs, nullptr)) != -1;) {
		switch (c) {
		case 'a': o.assets = optarg; break;
		case 'i': o.icu = optarg; break;
		case 'z':
			if (sscanf(optarg, "%dx%d", &o.width, &o.height) != 2 || o.width <= 0 || o.height <= 0)
				return std::unexpected("--size wants WIDTHxHEIGHT");
			break;
		case 'c': o.scale = atof(optarg); break;
		case 's': o.startup = optarg; break;
		default:
			return std::unexpected(std::format(
				"usage: {} --assets DIR --icu FILE [--size WxH] [--scale S] [-s CMD]", argv[0]));
		}
	}
	if (o.assets.empty() || o.icu.empty()) return std::unexpected("klara: --assets and --icu are required");
	if (o.scale < 0.5 || o.scale > 4) o.scale = 1;
	return o;
}

} // namespace klara

// SIGTERM / SIGINT end the session cleanly. A pipe instead of signalfd: that
// would leave the signals blocked in every app Sora starts.
static int signal_pipe[2];

int main(int argc, char *argv[]) {
	wlr_log_init(getenv("KLARA_DEBUG") ? WLR_DEBUG : WLR_INFO, nullptr);
	auto options = klara::parse_options(argc, argv);
	if (!options) {
		std::fprintf(stderr, "%s\n", options.error().c_str());
		return 1;
	}
	klara::Server server(std::move(*options));
	if (pipe2(signal_pipe, O_CLOEXEC | O_NONBLOCK) == 0) {
		wl_event_loop_add_fd(server.loop.raw(), signal_pipe[0], WL_EVENT_READABLE, [](int, uint32_t, void *d) {
			static_cast<klara::Server *>(d)->quit();
			return 0;
		}, &server);
		struct sigaction action{};
		action.sa_handler = [](int) {
			if (write(signal_pipe[1], "", 1) < 0) { /* already pending */ }
		};
		action.sa_flags = SA_RESTART;
		sigaction(SIGTERM, &action, nullptr);
		sigaction(SIGINT, &action, nullptr);
	}
	if (!server.start()) return 1;
	server.run();
	return 0;
}
