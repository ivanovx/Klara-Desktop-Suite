project('klara', 'c',
  version: '0.1.0',
  default_options: ['c_std=c11', 'warning_level=2', 'werror=false'],
)

add_project_arguments('-DWLR_USE_UNSTABLE', '-Wno-unused-parameter', language: 'c')

cc = meson.get_compiler('c')
wlroots = dependency('wlroots', version: ['>=0.17', '<0.18'])
wayland_server = dependency('wayland-server')
wayland_client = dependency('wayland-client')
wayland_protos = dependency('wayland-protocols')
xkbcommon = dependency('xkbcommon')
pixman = dependency('pixman-1')
libdrm = dependency('libdrm').partial_dependency(compile_args: true, includes: true)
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

executable('klara',
  'src/main.c', 'src/flutter.c', 'src/shell.c', 'src/content.c', 'src/input.c', 'src/clipboard.c', 'src/json.c',
  xdg_shell_server_h,
  dependencies: [wlroots, wayland_server, xkbcommon, pixman, libdrm, threads, flutter_engine],
  install: true,
)

# Pseudo terminals for the terminal app.
skal = executable('skal', '../skal/skal.c', dependencies: [cc.find_library('util', required: false)], install: true)
test('skal', find_program('../skal/test_skal.py'), args: [skal])

# Small xdg-shell client used to test Klara (no toolkit needed).
executable('klara-demo-client',
  'tests/demo_client.c', xdg_shell_client_h, xdg_shell_c,
  dependencies: [wayland_client, xkbcommon, cc.find_library('m')],
)

json_test = executable('json-test', 'tests/json_test.c', 'src/json.c',
  include_directories: include_directories('src'))
test('json', json_test)

if add_languages('cpp', native: false, required: false)
  subdir('styles')
endif
