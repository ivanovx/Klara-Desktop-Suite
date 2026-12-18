#!/usr/bin/env bash
# Run Klara as a nested compositor (WSLg or any Wayland/X11 session) with the
# Sora debug bundle. Build first: meson setup klara/build && ninja -C klara/build,
# and in sora/: flutter build bundle --debug.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
export KLARA_DEMO_CLIENT="${KLARA_DEMO_CLIENT:-$root/klara/build/klara-demo-client}"
exec "$root/klara/build/klara" \
	--assets "$root/sora/build/flutter_assets" \
	--icu "$root/klara/third_party/flutter-engine/current/icudtl.dat" \
	"$@"
