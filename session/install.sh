#!/usr/bin/env bash
# Installs Klara as a session: sudo session/install.sh
# Build first (see README.md). It does not touch your login manager; what to
# change is printed at the end. DESTDIR and PREFIX work as usual.
# Remove: sudo session/install.sh --uninstall
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX="${PREFIX:-/usr/local}"
D="${DESTDIR:-}"
bin="$PREFIX/bin" share="$PREFIX/share/klara" lib="$PREFIX/lib/klara"
programs=(klara skal klara-session klara-greeter ttbusd appd sessiond podctl)

if [ "${1:-}" = --uninstall ]; then
	if grep -qs "$bin/klara-greeter" "$D/etc/greetd/config.toml"; then
		echo "greetd still uses klara-greeter; change $D/etc/greetd/config.toml first, or nobody can log in" >&2
		exit 1
	fi
	for p in "${programs[@]}"; do rm -f "$D$bin/$p"; done
	rm -rf "$D$share" "$D$lib"
	rm -f "$D$PREFIX/share/themes/Klara"
	rm -f "$D/usr/share/xdg-desktop-portal/klara-portals.conf"
	rm -f "$D/usr/share/wayland-sessions/klara.desktop" "$D/etc/pam.d/klara" "$D/etc/greetd/klara.toml"
	echo "Klara is removed. People's files and settings stay."
	exit 0
fi

need() { [ -e "$1" ] || { echo "missing $1; build it: $2" >&2; exit 1; }; }
engine="$root/klara/third_party/flutter-engine/current"
need "$root/klara/build/klara" "ninja -C klara/build"
need "$root/klara/build/skal" "ninja -C klara/build"
need "$engine/libflutter_engine.so" "klara/tools/fetch-engine.sh"
need "$root/sora/build/flutter_assets/kernel_blob.bin" "(cd sora && flutter build bundle --debug)"
for p in ttbusd appd sessiond podctl; do need "$root/Pod/bin/$p" "(cd Pod && go build -o bin/ ./cmd/...)"; done
if [ -z "$D" ] && [ "$(id -u)" != 0 ]; then
	echo "run it with sudo (or set DESTDIR)" >&2
	exit 1
fi

install -d "$D$bin" "$D$share" "$D$lib" "$D/usr/share/wayland-sessions" "$D/usr/share/xdg-desktop-portal" "$D/etc/pam.d" "$D/etc/greetd"
# install(1) unlinks first, so a running Klara keeps its old files.
install -m755 "$root/klara/build/klara" "$root/klara/build/skal" "$root/session/klara-session" "$root/session/klara-greeter" \
	"$root"/Pod/bin/{ttbusd,appd,sessiond,podctl} "$D$bin/"
install -m644 "$engine/libflutter_engine.so" "$D$lib/"
install -m644 "$engine/icudtl.dat" "$root/session/klara-env.sh" "$D$share/"
# The look of GTK and Qt programs.
rm -rf "$D$share/style" "$D$lib/qt"
cp -r "$root/style" "$D$share/style"
chmod -R u=rwX,go=rX "$D$share/style"
[ -n "$D" ] || chown -R root:root "$share/style"
install -d "$D$PREFIX/share/themes"
ln -sfn "$share/style/data/themes/Klara" "$D$PREFIX/share/themes/Klara"
if compgen -G "$root/klara/build/styles/libklarastyle*.so" >/dev/null; then
	install -d "$D$lib/qt/styles"
	install -m755 "$root"/klara/build/styles/libklarastyle*.so "$D$lib/qt/styles/"
else
	echo "no Qt look: install qt6-base-dev (and qtbase5-dev) and build Klara again if you want it" >&2
fi
rm -rf "$D$share/wallpapers"
install -d "$D$share/wallpapers"
install -m644 "$root"/wallpapers/*.jpg "$D$share/wallpapers/"
rm -rf "$D$share/flutter_assets.new"
cp -r "$root/sora/build/flutter_assets" "$D$share/flutter_assets.new"
chmod -R u=rwX,go=rX "$D$share/flutter_assets.new"
[ -n "$D" ] || chown -R root:root "$share/flutter_assets.new"
rm -rf "$D$share/flutter_assets"
mv "$D$share/flutter_assets.new" "$D$share/flutter_assets"

greeter=_greetd
getent passwd _greetd >/dev/null || ! getent passwd greeter >/dev/null || greeter=greeter
fill() { sed -e "s|@BIN@|$bin|g" -e "s|@GREETER@|$greeter|g" "$1" >"$2"; chmod 644 "$2"; }
fill "$root/session/klara.desktop.in" "$D/usr/share/wayland-sessions/klara.desktop"
# Which portals serve Klara: screenshots and screen sharing need the wlr one.
install -m644 "$root/session/klara-portals.conf" "$D/usr/share/xdg-desktop-portal/"
fill "$root/session/greetd.toml.in" "$D/etc/greetd/klara.toml"
if [ -e "$D/etc/pam.d/klara" ]; then
	echo "kept $D/etc/pam.d/klara"
elif [ -e /etc/pam.d/common-auth ]; then
	install -m644 "$root/session/pam-debian" "$D/etc/pam.d/klara"
elif [ -e /etc/pam.d/system-auth ]; then
	install -m644 "$root/session/pam-system-auth" "$D/etc/pam.d/klara"
else
	echo "no known PAM setup: the lock screen will use /etc/pam.d/login" >&2
fi
if [ -z "$D" ] && getent passwd "$greeter" >/dev/null; then
	install -d -m755 -o "$greeter" /var/cache/klara-greeter
fi

echo "Installed in $D$PREFIX."
echo "Any login manager now offers “Klara”."
echo "For Klara's own login screen see session/README.md."
