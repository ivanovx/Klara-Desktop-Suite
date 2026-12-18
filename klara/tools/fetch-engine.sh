#!/usr/bin/env bash
# Downloads the prebuilt Flutter embedder engine (debug / JIT) that matches
# the Flutter SDK used to build Sora, plus icudtl.dat.
#   usage: tools/fetch-engine.sh <engine-sha>
# The SHA is in <flutter-sdk>/bin/internal/engine.version.
set -euo pipefail
sha="${1:?engine sha}"
here="$(cd "$(dirname "$0")/.." && pwd)"
out="$here/third_party/flutter-engine/$sha"
base="https://storage.googleapis.com/flutter_infra_release/flutter/$sha/linux-x64"
if [[ -f "$out/libflutter_engine.so" && -f "$out/icudtl.dat" ]]; then
  echo "engine $sha already present"; exit 0
fi
mkdir -p "$out"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fL --retry 3 -o "$tmp/embedder.zip" "$base/linux-x64-embedder.zip"
curl -fL --retry 3 -o "$tmp/artifacts.zip" "$base/artifacts.zip"
unzip -o -q "$tmp/embedder.zip" -d "$out"
unzip -o -q -j "$tmp/artifacts.zip" icudtl.dat -d "$out"
ln -sfn "$sha" "$here/third_party/flutter-engine/current"
ls -la "$out"
