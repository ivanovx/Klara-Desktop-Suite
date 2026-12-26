# Shared by klara-session and klara-greeter (sourced, not run).
here="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
share="$(dirname "$here")/share/klara"
export KLARA_WALLPAPERS="${KLARA_WALLPAPERS:-$share/wallpapers}"

# The layout chosen for the whole computer, unless the person set their own.
if [ -r /etc/default/keyboard ] && [ -z "${XKB_DEFAULT_LAYOUT:-}" ]; then
	. /etc/default/keyboard
	export XKB_DEFAULT_MODEL="${XKBMODEL:-}" XKB_DEFAULT_LAYOUT="${XKBLAYOUT:-us}"
	export XKB_DEFAULT_VARIANT="${XKBVARIANT:-}" XKB_DEFAULT_OPTIONS="${XKBOPTIONS:-}"
fi

# No VM service: it would let any program of this person into the shell, and
# past the lock screen.
run_klara() { # last command of the script, or in the background
	exec "$here/klara" --no-vm-service --assets "$share/flutter_assets" --icu "$share/icudtl.dat" "$@"
}
