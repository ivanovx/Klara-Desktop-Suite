#!/usr/bin/env bash
# Run Klara as a nested compositor (WSLg or any Wayland/X11 session) with the
# Sora debug bundle. Build first: meson setup klara/build && ninja -C klara/build,
# and in sora/: flutter build bundle --debug. For AppImages also build Pod:
# (cd Pod && go build -o bin/ ./cmd/...); its daemons run as long as Klara does.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
export KLARA_DEMO_CLIENT="${KLARA_DEMO_CLIENT:-$root/klara/build/klara-demo-client}"
# Terminal programs started by others open a window of Skal.
export KLARA_TERMINAL="${KLARA_TERMINAL:-$root/klara/build/skal}"
export KLARA_WALLPAPERS="${KLARA_WALLPAPERS:-$root/wallpapers}"
pids=()
# GTK and Qt programs in the look of the desktop, as long as Klara runs.
style="$root/style" qt_plugins="$root/klara/build"
. "$style/klara-style.sh"
cleanup() { klara_style_end; [ ${#pids[@]} -eq 0 ] || kill "${pids[@]}" 2>/dev/null || true; }
trap cleanup EXIT
klara_style_begin
if [ -x "$root/Pod/bin/ttbusd" ] && [ -x "$root/Pod/bin/appd" ]; then
	# If a session bus already runs, they notice and leave.
	"$root/Pod/bin/ttbusd" & pids+=($!)
	"$root/Pod/bin/appd" & pids+=($!)
	# Lock screen, power and accounts. These are the real ones of this computer.
	[ ! -x "$root/Pod/bin/sessiond" ] || { "$root/Pod/bin/sessiond" & pids+=($!); }
else
	echo "run-nested: Pod is not built, no AppImages" >&2
fi
"$root/klara/build/klara" \
	--assets "$root/sora/build/flutter_assets" \
	--icu "$root/klara/third_party/flutter-engine/current/icudtl.dat" \
	"$@"
