# C only for what wayland-scanner writes.
project('klara', 'c', 'cpp',
  version: '0.2.0',
  meson_version: '>=1.1',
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
wp_dir = wayland_protos.get_variable('pkgdatadir')
xdg_shell_server_h = custom_target('xdg-shell-protocol.h',
  input: wp_dir / 'stable/xdg-shell/xdg-shell.xml', output: 'xdg-shell-protocol.h',
  command: [wayland_scanner, 'server-header', '@INPUT@', '@OUTPUT@'])
# Protocol headers that those of wlroots include.
server_protocols = [xdg_shell_server_h]
foreach p : [
  wp_dir / 'staging/cursor-shape/cursor-shape-v1.xml',
  'protocols/wlr-layer-shell-unstable-v1.xml',
  'protocols/wlr-output-power-management-unstable-v1.xml',
]
  server_protocols += custom_target(input: p, output: '@BASENAME@-protocol.h',
    command: [wayland_scanner, 'server-header', '@INPUT@', '@OUTPUT@'])
endforeach

# X11 programs: needs a wlroots built with Xwayland and the xcb headers.
xcb = [dependency('xcb', required: get_option('xwayland')),
  dependency('xcb-icccm', required: get_option('xwayland')),
  dependency('xcb-ewmh', required: get_option('xwayland'))]
have_xwayland = (xcb[0].found() and xcb[1].found() and xcb[2].found()
  and wlroots.get_variable('have_xwayland', default_value: 'false') == 'true')
summary('Xwayland', have_xwayland, bool_yn: true)
klara_args = ['-Wno-missing-field-initializers']
if have_xwayland
  klara_args += '-DKLARA_XWAYLAND'
endif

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
  'src/clipboard.cc', 'src/json.cc', 'src/outputs.cc', 'src/protocols.cc', 'src/layers.cc', 'src/lock.cc',
  'src/ime.cc', 'src/xwayland.cc', server_protocols,
  cpp_args: klara_args,
  override_options: ['cpp_std=c++20'], # also in a build folder from before
  dependencies: [wlroots, wayland_server, xkbcommon, pixman, libdrm, threads, bridge_dep, flutter_engine] + (have_xwayland ? xcb : []),
  install: true,
)

# Pseudo terminals for the terminal app.
skal = executable('skal', '../skal/skal.cc',
  cpp_args: ['-Wno-missing-field-initializers'], override_options: ['cpp_std=c++20'],
  dependencies: [threads, cxx.find_library('util', required: false)], install: true)
test('skal', find_program('../skal/test_skal.py'), args: [skal])

# Test programs: a client without a toolkit, and a stand-in for the user.
client_code = {}
foreach name, xml : {
  'xdg-shell': wp_dir / 'stable/xdg-shell/xdg-shell.xml',
  'xdg-activation-v1': wp_dir / 'staging/xdg-activation/xdg-activation-v1.xml',
  'ext-session-lock-v1': wp_dir / 'staging/ext-session-lock/ext-session-lock-v1.xml',
  'ext-idle-notify-v1': wp_dir / 'staging/ext-idle-notify/ext-idle-notify-v1.xml',
  'text-input-unstable-v3': wp_dir / 'unstable/text-input/text-input-unstable-v3.xml',
  'wlr-layer-shell-unstable-v1': files('protocols/wlr-layer-shell-unstable-v1.xml')[0],
  'input-method-unstable-v2': files('protocols/input-method-unstable-v2.xml')[0],
  'virtual-keyboard-unstable-v1': files('protocols/virtual-keyboard-unstable-v1.xml')[0],
  'wlr-virtual-pointer-unstable-v1': files('protocols/wlr-virtual-pointer-unstable-v1.xml')[0],
}
  client_code += {name: [
    custom_target(input: xml, output: name + '-client-protocol.h',
      command: [wayland_scanner, 'client-header', '@INPUT@', '@OUTPUT@']),
    custom_target(input: xml, output: name + '-protocol.c',
      command: [wayland_scanner, 'private-code', '@INPUT@', '@OUTPUT@']),
  ]}
endforeach
executable('klara-drive', 'tests/drive.cc',
  client_code['input-method-unstable-v2'], client_code['virtual-keyboard-unstable-v1'],
  client_code['wlr-virtual-pointer-unstable-v1'], client_code['text-input-unstable-v3'],
  client_code['ext-session-lock-v1'], client_code['ext-idle-notify-v1'],
  client_code['wlr-layer-shell-unstable-v1'], client_code['xdg-shell'],
  cpp_args: ['-Wno-missing-field-initializers'], override_options: ['cpp_std=c++20'],
  dependencies: [wayland_client, xkbcommon],
)
executable('klara-demo-client',
  'tests/demo_client.cc', client_code['xdg-shell'], client_code['xdg-activation-v1'], client_code['text-input-unstable-v3'],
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
