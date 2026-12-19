# C only for what wayland-scanner writes.
project('klara', 'c', 'cpp',
  version: '0.1.0',
  default_options: ['c_std=c11', 'cpp_std=c++20', 'warning_level=2', 'werror=false'],
)

add_project_arguments('-DWLR_USE_UNSTABLE', '-Wno-unused-parameter', language: ['c', 'cpp'])

cxx = meson.get_compiler('cpp')
wlroots = dependency('wlroots', version: ['>=0.17', '<0.18'])
wayland_server = dependency('wayland-server')
wayland_client = dependency('wayland-client')
wayland_protos = dependency('wayland-protocols')
xkbcommon = dependency('xkbcommon')
pixman = dependency('pixman-1')
libdrm = dependency('libdrm')
egl = dependency('egl')
glesv2 = dependency('glesv2')
gbm = dependency('gbm')
threads = dependency('threads')

# Prebuilt Flutter embedder engine (tools/fetch-engine.sh).
engine_dir = meson.current_source_dir() / 'third_party/flutter-engine/current'
flutter_engine = declare_dependency(
  include_directories: include_directories('third_party/flutter-engine/current'),
  # Installed, the engine lies in ../lib/klara; that must win over this tree.
  link_args: ['-L' + engine_dir, '-lflutter_engine', '-Wl,-rpath,$ORIGIN/../lib/klara:' + engine_dir],
)

wayland_scanner = find_program('wayland-scanner')
xdg_shell_xml = wayland_protos.get_variable('pkgdatadir') / 'stable/xdg-shell/xdg-shell.xml'
xdg_shell_server_h = custom_target('xdg-shell-protocol.h',
  input: xdg_shell_xml, output: 'xdg-shell-protocol.h',
  command: [wayland_scanner, 'server-header', '@INPUT@', '@OUTPUT@'])
xdg_shell_client_h = custom_target('xdg-shell-client-protocol.h',
  input: xdg_shell_xml, output: 'xdg-shell-client-protocol.h',
  command: [wayland_scanner, 'client-header', '@INPUT@', '@OUTPUT@'])
xdg_shell_c = custom_target('xdg-shell-protocol.c',
  input: xdg_shell_xml, output: 'xdg-shell-protocol.c',
  command: [wayland_scanner, 'private-code', '@INPUT@', '@OUTPUT@'])

# Rendering between Flutter and the compositor (bridge/bridge.h).
bridge = static_library('klara-bridge',
  'bridge/bridge.cc', 'bridge/frames.cc', 'bridge/gpu.cc', 'bridge/textures.cc', 'bridge/threads.cc',
  cpp_args: ['-Wno-missing-field-initializers'],
  override_options: ['cpp_std=c++20'],
  dependencies: [wlroots, wayland_server, pixman, libdrm, egl, glesv2, gbm, threads,
    flutter_engine.partial_dependency(includes: true)],
)
bridge_dep = declare_dependency(link_with: bridge, include_directories: include_directories('bridge'),
  dependencies: [libdrm, egl, glesv2, gbm, threads])

executable('klara',
  'src/main.cc', 'src/server.cc', 'src/flutter.cc', 'src/shell.cc', 'src/content.cc', 'src/input.cc',
  'src/clipboard.cc', 'src/json.cc', xdg_shell_server_h,
  cpp_args: ['-Wno-missing-field-initializers'],
  override_options: ['cpp_std=c++20'], # also in a build folder from before
  dependencies: [wlroots, wayland_server, xkbcommon, pixman, libdrm, threads, bridge_dep, flutter_engine],
  install: true,
)

# Pseudo terminals for the terminal app.
skal = executable('skal', '../skal/skal.cc',
  cpp_args: ['-Wno-missing-field-initializers'], override_options: ['cpp_std=c++20'],
  dependencies: [threads, cxx.find_library('util', required: false)], install: true)
test('skal', find_program('../skal/test_skal.py'), args: [skal])

# Small xdg-shell client used to test Klara (no toolkit needed).
executable('klara-demo-client',
  'tests/demo_client.cc', xdg_shell_client_h, xdg_shell_c,
  cpp_args: ['-Wno-missing-field-initializers'], override_options: ['cpp_std=c++20'],
  dependencies: [wayland_client, xkbcommon, threads],
)

json_test = executable('json-test', 'tests/json_test.cc', 'src/json.cc', override_options: ['cpp_std=c++20'],
  include_directories: include_directories('src'))
test('json', json_test)

test('bridge', executable('bridge-test', 'tests/bridge_test.cc',
  cpp_args: ['-Wno-missing-field-initializers'], override_options: ['cpp_std=c++20'],
  dependencies: [wlroots, wayland_server, pixman, bridge_dep, flutter_engine]))

subdir('styles')
