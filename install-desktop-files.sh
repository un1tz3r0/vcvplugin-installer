#!/usr/bin/env bash
# Build and install vcvplugin-install / vcvplugin-gui for the current user with Meson,
# and register the GUI as the default handler for *.vcvplugin files.
#   ./install-desktop-files.sh              install or update
#   ./install-desktop-files.sh --uninstall  remove everything this script installed
# Environment: PREFIX (default ~/.local)
set -euo pipefail

# --- helpers for apt ---

# Distro-aware package checks/installs for apt (Debian/Ubuntu), dnf (Fedora/RHEL) and pacman (Arch).
#
#   ensure_pkgs zenity unzip \
#     debian: 'libjack0>=1.9' \
#     fedora: jack-audio-connection-kit \
#     arch:   jack2
#
# Specs before any section, or under "all:", apply everywhere. A section "a,b:" applies when
# a or b is this system's ID or one of its ID_LIKE entries from /etc/os-release, so "debian:"
# also covers Ubuntu and Mint, and "arch:" covers Manjaro and EndeavourOS.

_os_ids=($( . /etc/os-release 2>/dev/null; echo "${ID-} ${ID_LIKE-}" ))

_have() { command -v "$1" >/dev/null; }
_root() { if ((EUID)); then sudo "$@"; else "$@"; fi; }

if _have dpkg-query && _have apt-get; then
  _pkg_vers()    { dpkg-query -W -f='${db:Status-Status} ${Version}\n' "$1" 2>/dev/null | sed -n 's/^installed //p'; }
  _pkg_ge()      { dpkg --compare-versions "$1" ge "$2"; }
  _pkg_install() { _root apt-get update -qq && _root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@"; }
elif _have rpm && _have dnf; then
  _pkg_vers()    { rpm -q --quiet "$1" && rpm -q --qf '%|EPOCH?{%{EPOCH}:}:{}|%{VERSION}-%{RELEASE}\n' "$1"; }
  _pkg_ge()      { (( $(rpm --eval "%{lua:print(rpm.vercmp('$1', '$2'))}") >= 0 )); }
  _pkg_install() { _root dnf install -y -q "$@"; }
elif _have pacman; then
  _pkg_vers()    { pacman -Q "$1" 2>/dev/null | cut -d' ' -f2; }
  _pkg_ge()      { (( $(vercmp "$1" "$2") >= 0 )); }
  _pkg_install() { _root pacman -S --needed --noconfirm "$@"; }
else
  _pkg_vers()    { return 1; }
  _pkg_install() { echo "no supported package manager (apt, dnf, pacman)" >&2; return 1; }
fi

# has_pkg NAME [MINVER]: true if NAME is installed and, if MINVER is given, its version is >= MINVER
has_pkg() {
  local v
  while read -r v; do
    [[ -z ${2-} ]] || _pkg_ge "$v" "$2" && return 0
  done < <(_pkg_vers "$1")
  return 1
}

# pkg_ok SPEC: has_pkg for a "name" or "name>=minver" spec
pkg_ok() { if [[ $1 == *'>='* ]]; then has_pkg "${1%%>=*}" "${1#*>=}"; else has_pkg "$1"; fi; }

# ensure_pkgs [SECTION:] SPEC...: install whatever this distro's specs are missing; fail listing what's still unsatisfied
ensure_pkgs() {
  local s id on=1 specs=() missing=() failed=()
  for s; do
    if [[ $s == *: ]]; then
      on=
      for id in all "${_os_ids[@]}"; do [[ ,${s%:}, == *,$id,* ]] && on=1; done
    elif [[ $on ]]; then
      specs+=("$s")
    fi
  done
  for s in "${specs[@]}"; do pkg_ok "$s" || missing+=("${s%%>=*}"); done
  ((${#missing[@]})) || return 0
  _pkg_install "${missing[@]}" || true
  for s in "${specs[@]}"; do pkg_ok "$s" || failed+=("$s"); done
  ((${#failed[@]})) || return 0
  echo "unsatisfied: ${failed[*]}" >&2
  return 1
}

# --- build and install ---

APP_ID=io.github.un1tz3r0.VcvPluginInstaller
MIME=application/x-vcvplugin
SRC=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
BUILD=$SRC/_build
PREFIX=${PREFIX:-$HOME/.local}

have() { command -v "$1" >/dev/null; }

# be sure we have required packages from distro's package manager
ensure_pkgs gettext meson zstd \
  debian: python3-gi gir1.2-gtk-4.0 gir1.2-adw-1 \
  fedora: python3-gobject gtk4 libadwaita \
  arch: python-gobject gtk4 libadwaita

if [[ ${1:-} == --uninstall ]]; then
  ninja -C "$BUILD" uninstall
  # Meson refreshes these caches after installing, but not after uninstalling.
  have update-mime-database && update-mime-database "$PREFIX/share/mime"
  have update-desktop-database && update-desktop-database -q "$PREFIX/share/applications"
  have gtk-update-icon-cache && gtk-update-icon-cache -qtf "$PREFIX/share/icons/hicolor" 2>/dev/null || true
  exit
fi

have meson || { echo "meson not found; install meson (it brings ninja), e.g. sudo apt install meson" >&2; exit 1; }
have msgfmt || { echo "msgfmt not found; install gettext, e.g. sudo apt install gettext" >&2; exit 1; }
python3 - <<'EOF'
import sys
if sys.version_info < (3, 11):
    sys.exit(f"Python 3.11+ required, found {sys.version.split()[0]}")
try:
    import gi
    gi.require_version("Gtk", "4.0")
    gi.require_version("Adw", "1")
    from gi.repository import Adw, Gtk
except (ImportError, ValueError) as e:
    sys.exit(f"{e}\nInstall PyGObject with GTK 4 and libadwaita, for example:\n"
             "  Debian/Ubuntu: sudo apt install python3-gi gir1.2-gtk-4.0 gir1.2-adw-1\n"
             "  Fedora:        sudo dnf install python3-gobject gtk4 libadwaita\n"
             "  Arch:          sudo pacman -S python-gobject gtk4 libadwaita")
EOF
python3 -c 'import compression.zstd' 2>/dev/null || python3 -c 'import zstandard' 2>/dev/null || have zstd ||
  echo "warning: no zstd decoder found and Rack 2 packages are tar.zst; install the zstd package" >&2

meson setup $([[ -d $BUILD/meson-private ]] && echo --reconfigure) --prefix "$PREFIX" "$BUILD" "$SRC"
meson install -C "$BUILD"
have xdg-mime && xdg-mime default "$APP_ID.desktop" "$MIME"

echo "default handler for *.vcvplugin: $(have xdg-mime && xdg-mime query default "$MIME" || echo '(xdg-mime missing)')"
[[ :$PATH: == *":$PREFIX/bin:"* ]] || echo "note: $PREFIX/bin is not on PATH" >&2
