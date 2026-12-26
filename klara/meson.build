# C++23 (GCC 13+ / Clang 17+). C is only used for generated protocol code.
project('klara', 'cpp', 'c',
  version: '0.2.0',
  meson_version: '>=1.1',
  default_options: ['cpp_std=c++23', 'c_std=c11', 'warning_level=2', 'werror=false'],
)

add_project_arguments('-DWLR_USE_UNSTABLE', language: 'cpp')

cxx = meson.get_compiler('cpp')
wlroots = dependency('wlroots', version: ['>=0.17', '<0.18'])
wayland_server = dependency('wayland-server')
wayland_client = dependency('wayland-client')
wayland_protos = dependency('wayland-protocols')
xkbcommon = dependency('xkbcommon')
libdrm = dependency('libdrm').partial_dependency(compile_args: true, includes: true)
threads = dependency('threads')

# Prebuilt Flutter embedder engine (tools/fetch-engine.sh).
engine_dir = meson.current_source_dir() / 'third_party/flutter-engine/current'
flutter_engine = declare_dependency(
  include_directories: include_directories('third_party/flutter-engine/current'),
  link_args: ['-L' + engine_dir, '-lflutter_engine', '-Wl,-rpath,' + engine_dir],
)

wayland_scanner = find_program('wayland-scanner')
wp_dir = wayland_protos.get_variable('pkgdatadir')
xdg_shell_server_h = custom_target('xdg-shell-protocol.h',
  input: wp_dir / 'stable/xdg-shell/xdg-shell.xml', output: 'xdg-shell-protocol.h',
  command: [wayland_scanner, 'server-header', '@INPUT@', '@OUTPUT@'])

# Protocol headers that wlroots' own headers include.
server_protocols = []
foreach p : [
  wp_dir / 'staging/cursor-shape/cursor-shape-v1.xml',
  'protocols/wlr-layer-shell-unstable-v1.xml',
  'protocols/wlr-output-power-management-unstable-v1.xml',
]
  server_protocols += custom_target(input: p, output: '@BASENAME@-protocol.h',
    command: [wayland_scanner, 'server-header', '@INPUT@', '@OUTPUT@'])
endforeach

datadir = get_option('prefix') / get_option('datadir') / 'klara'
engine_libdir = get_option('prefix') / get_option('libdir') / 'klara'
klara_deps = [wlroots, wayland_server, xkbcommon, libdrm, threads, flutter_engine, cxx.find_library('m')]
klara_args = ['-DKLARA_DATADIR="' + datadir + '"']

# X11 apps: needs a wlroots built with Xwayland and the xcb headers.
xcb = dependency('xcb', required: get_option('xwayland'))
xcb_icccm = dependency('xcb-icccm', required: get_option('xwayland'))
xcb_ewmh = dependency('xcb-ewmh', required: get_option('xwayland'))
have_xwayland = xcb.found() and xcb_icccm.found() and xcb_ewmh.found() and wlroots.get_variable('have_xwayland', default_value: 'false') == 'true'
if have_xwayland
  klara_args += '-DKLARA_XWAYLAND'
  klara_deps += [xcb, xcb_icccm, xcb_ewmh]
endif
summary('Xwayland', have_xwayland, bool_yn: true)

executable('klara',
  'src/main.cpp', 'src/flutter.cpp', 'src/shell.cpp', 'src/input.cpp', 'src/json.cpp', 'src/outputs.cpp',
  'src/protocols.cpp', 'src/layers.cpp', 'src/lock.cpp', 'src/ime.cpp', 'src/capture.cpp', 'src/xwayland.cpp',
  xdg_shell_server_h, server_protocols,
  cpp_args: klara_args,
  dependencies: klara_deps,
  install: true,
  install_rpath: engine_libdir,
)

# Session: engine, Sora's assets, the login-screen entry and portal choices.
fs = import('fs')
engine_real = 'third_party/flutter-engine/current'
if fs.exists(engine_real / 'libflutter_engine.so')
  install_data(engine_real / 'libflutter_engine.so', install_dir: engine_libdir)
  install_data(engine_real / 'icudtl.dat', install_dir: datadir)
endif
sora_assets = meson.current_source_dir() / '../sora/build/flutter_assets'
if fs.is_dir(sora_assets)
  install_subdir('../sora/build/flutter_assets', install_dir: datadir)
endif
install_data('data/klara-session', install_dir: get_option('bindir'), install_mode: 'rwxr-xr-x')
install_data('data/klara.desktop', install_dir: get_option('datadir') / 'wayland-sessions')
install_data('data/klara-portals.conf', install_dir: get_option('datadir') / 'xdg-desktop-portal')

# Test programs: a client without a toolkit, and a stand-in for the user.
client_protocols = {
  'xdg-shell': wp_dir / 'stable/xdg-shell/xdg-shell.xml',
  'xdg-activation-v1': wp_dir / 'staging/xdg-activation/xdg-activation-v1.xml',
  'ext-session-lock-v1': wp_dir / 'staging/ext-session-lock/ext-session-lock-v1.xml',
  'ext-idle-notify-v1': wp_dir / 'staging/ext-idle-notify/ext-idle-notify-v1.xml',
  'wlr-layer-shell-unstable-v1': files('protocols/wlr-layer-shell-unstable-v1.xml')[0],
  'text-input-unstable-v3': wp_dir / 'unstable/text-input/text-input-unstable-v3.xml',
  'input-method-unstable-v2': files('protocols/input-method-unstable-v2.xml')[0],
  'virtual-keyboard-unstable-v1': files('protocols/virtual-keyboard-unstable-v1.xml')[0],
  'wlr-virtual-pointer-unstable-v1': files('protocols/wlr-virtual-pointer-unstable-v1.xml')[0],
}
client_code = {}
foreach name, xml : client_protocols
  client_code += {name: [
    custom_target(input: xml, output: name + '-client-protocol.h',
      command: [wayland_scanner, 'client-header', '@INPUT@', '@OUTPUT@']),
    custom_target(input: xml, output: name + '-protocol.c',
      command: [wayland_scanner, 'private-code', '@INPUT@', '@OUTPUT@']),
  ]}
endforeach
executable('klara-demo-client', 'tests/demo_client.cpp',
  client_code['xdg-shell'], client_code['xdg-activation-v1'], client_code['text-input-unstable-v3'],
  dependencies: [wayland_client, xkbcommon])
executable('klara-drive', 'tests/drive.cpp',
  client_code['input-method-unstable-v2'], client_code['virtual-keyboard-unstable-v1'],
  client_code['wlr-virtual-pointer-unstable-v1'], client_code['text-input-unstable-v3'],
  client_code['ext-session-lock-v1'], client_code['ext-idle-notify-v1'],
  client_code['wlr-layer-shell-unstable-v1'], client_code['xdg-shell'],
  dependencies: [wayland_client, xkbcommon])

src_inc = include_directories('src')
test('json', executable('json-test', 'tests/json_test.cpp', 'src/json.cpp', include_directories: src_inc))
test('async', executable('async-test', 'tests/async_test.cpp', include_directories: src_inc,
  dependencies: wayland_server))
