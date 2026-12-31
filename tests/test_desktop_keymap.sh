#!/usr/bin/env bash
# tests/test_desktop_keymap.sh — the chosen keyboard on the login screen and on the desktop
set -euo pipefail
shopt -s inherit_errexit
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" DRY_RUN=0 NON_INTERACTIVE=1
export SYS_ROOT="${T}"    # never the machine this runs on
: > "${LOG_FILE}"
source "${LIB_DIR}/constants.sh"; source "${LIB_DIR}/logging.sh"; source "${LIB_DIR}/utils.sh"; source "${LIB_DIR}/system.sh"; source "${LIB_DIR}/desktop.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}
mkdir -p "${T}/symbols"
for l in us gb de fr es it pl br ru jp latam ca se ch cz tr ua; do : > "${T}/symbols/${l}"; done

# _write <keymap of the console> — into a new root every time, so there is nothing to clear
_write() {
    SYS_ROOT=$(mktemp -d "${T}/root.XXXXXX")
    mkdir -p "${SYS_ROOT}/usr/share/X11/xkb"; cp -R "${T}/symbols" "${SYS_ROOT}/usr/share/X11/xkb/"
    KEYMAP="$1"; system_set_desktop_keymap >/dev/null 2>&1
}
X11=etc/X11/xorg.conf.d/00-keyboard.conf
# _layout <keymap of the console> — what the login screen gets
_layout() { ( _write "$1"; sed -n 's/.*"XkbLayout" "\(.*\)"/\1/p' "${SYS_ROOT}/${X11}" ); }

echo "=== Every keymap the wizard offers ==="
for c in us:us uk:gb de:de fr:fr es:es it:it pl:pl br:br jp106:jp; do assert_eq "${c%%:*}" "${c#*:}" "$(_layout "${c%%:*}")"; done
assert_eq "ru: the Latin one first, or no password could be typed" "us,ru" "$(_layout ru)"
assert_eq "…and a way to switch" "1" "$(_write ru; grep -c 'grp:alt_shift_toggle' "${SYS_ROOT}/${X11}")"

echo "=== Written by hand ==="
for c in pl2:pl de-latin1-nodeadkeys:de br-abnt2:br fr_CH-latin1:ch la-latin1:latam cz-qwertz:cz trq:tr us-acentos:us dvorak:us; do assert_eq "${c%%:*}" "${c#*:}" "$(_layout "${c%%:*}")"; done
assert_eq "xkb does not know it: the American one, not none" "us us" "$(_layout zz-klingon) $(_layout '')"

echo "=== Plasma ==="
assert_eq "OpenRC has no localed, so KDE is told by its own file" "LayoutList=pl" \
    "$(INIT_SYSTEM=openrc DESKTOP_TYPE=plasma; _write pl; grep LayoutList "${SYS_ROOT}/etc/xdg/kxkbrc")"
assert_eq "systemd: not needed" "no" "$(INIT_SYSTEM=systemd DESKTOP_TYPE=plasma; _write pl; [[ -e "${SYS_ROOT}/etc/xdg/kxkbrc" ]] && echo yes || echo no)"

echo "=== The phase does it ==="
assert_eq "after the desktop, not before it" "desktop keymap" \
    "$( _install_gpu_drivers() { :; }; _install_pipewire() { :; }; _install_printing() { :; }; try() { :; }; _install_kde_desktop() { printf 'desktop ' >&3; }; system_set_desktop_keymap() { printf keymap >&3; }
        DESKTOP_TYPE=plasma; desktop_install 3>&1 >/dev/null 2>&1 )"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
