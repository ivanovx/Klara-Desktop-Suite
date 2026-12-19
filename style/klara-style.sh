# The macOS look for GTK and Qt programs that run in Klara. Sourced by
# klara-session and run-nested.sh with $style set to this folder:
#   klara_style_begin    before anything is started
#   klara_style_end      when the session is over
# Only programs started from here see it; other desktops of the same person,
# and the settings they chose there, stay as they are.

# Programs using libadwaita read nothing but ~/.config/gtk-4.0/gtk.css.
_klara_gtk4_css="${XDG_CONFIG_HOME:-$HOME/.config}/gtk-4.0/gtk.css"
_klara_gtk4_mark='/* Written by Klara for the time it runs; removed at log out. */'

klara_style_begin() {
	export XDG_DATA_DIRS="$style/data:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
	export XDG_CONFIG_DIRS="$style/xdg:${XDG_CONFIG_DIRS:-/etc/xdg}"

	# GTK takes theme and title bar buttons from dconf. Ours lie beneath the
	# person's own settings, but those two are locked: they cannot be changed
	# in Klara, and what was chosen for another desktop does not show here.
	if [ -z "${DCONF_PROFILE:-}" ] && [ -n "${XDG_RUNTIME_DIR:-}" ] && mkdir -p "$XDG_RUNTIME_DIR/klara"; then
		{
			echo "user-db:user"
			echo "file-db:$style/dconf/klara.db"
			[ ! -r /etc/dconf/profile/user ] || grep -v '^user-db:' /etc/dconf/profile/user
		} >"$XDG_RUNTIME_DIR/klara/dconf-profile" && export DCONF_PROFILE="$XDG_RUNTIME_DIR/klara/dconf-profile"
	fi

	if [ ! -e "$_klara_gtk4_css" ] || _klara_gtk4_ours; then
		mkdir -p "$(dirname "$_klara_gtk4_css")" &&
			printf '%s\n@import url("file://%s/libadwaita.css");\n' "$_klara_gtk4_mark" "$style" >"$_klara_gtk4_css"
	else
		echo "klara-style: $_klara_gtk4_css is yours; libadwaita programs keep their own look" >&2
	fi

	# Only where the plugin was built; Qt would complain otherwise.
	if compgen -G "$qt_plugins/styles/libklarastyle*.so" >/dev/null; then
		export QT_PLUGIN_PATH="$qt_plugins${QT_PLUGIN_PATH:+:$QT_PLUGIN_PATH}" QT_STYLE_OVERRIDE=klara
	fi
	# Wayland first; programs built without it may still find an X server.
	export QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-wayland;xcb}" MOZ_ENABLE_WAYLAND=1
}

_klara_gtk4_ours() { [ -f "$_klara_gtk4_css" ] && [ "$(head -n1 "$_klara_gtk4_css")" = "$_klara_gtk4_mark" ]; }

klara_style_end() {
	! _klara_gtk4_ours || rm -f "$_klara_gtk4_css"
}
