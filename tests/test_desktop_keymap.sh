#!/usr/bin/env bash
# tests/test_desktop_keymap.sh — the chosen keyboard in the wizard, on the login screen and on the desktop
set -euo pipefail
shopt -s inherit_errexit
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" DRY_RUN=0 NON_INTERACTIVE=1
export SYS_ROOT="${T}"    # never the machine this runs on
: > "${LOG_FILE}"
for f in constants logging utils system portage desktop; do source "${LIB_DIR}/${f}.sh"; done

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

# _write <keymap of the console> — into a new root every time, so there is nothing to clear
_write() {
    SYS_ROOT=$(mktemp -d "${T}/root.XXXXXX")
    KEYMAP="$1"; system_set_desktop_keymap >/dev/null 2>&1
}
X11=etc/X11/xorg.conf.d/00-keyboard.conf
# _layout <keymap of the console> — layout and variant the login screen gets
_layout() { ( _write "$1"; sed -n -E 's/.*"Xkb(Layout|Variant)" "(.*)"/\2/p' "${SYS_ROOT}/${X11}" | paste -sd' ' ); }

echo "=== Every keymap the wizard offers ==="
# Compared with the desktop key by key on a real console: "de" and "fr" have @ [ ] # in other
# places, so a password with them would not pass on the login screen. "br" does not exist.
assert_eq "the list" "us uk de-latin1 fr-latin9 es it pl br-abnt2 ru jp106 custom" \
    "$(sed -n '/"Console Keymap"/,/BACK/s/^ *"\([^" ]*\)" .*/\1/p' "${SCRIPT_DIR}/tui/locale_config.sh" | paste -sd' ')"
for c in us:us uk:gb de-latin1:de fr-latin9:fr es:es it:it pl:pl br-abnt2:br jp106:jp; do assert_eq "${c%%:*}" "${c#*:}" "$(_layout "${c%%:*}")"; done
assert_eq "ru: the Latin one first, or no password could be typed" "us,ru" "$(_layout ru)"
assert_eq "…and a way to switch" "1" "$(_write ru; grep -c 'grp:alt_shift_toggle' "${SYS_ROOT}/${X11}")"

echo "=== Written by hand: where the letters are is a matter of the variant ==="
for c in pl2:pl de:de fr:fr de-latin1-nodeadkeys:"de nodeadkeys" fr_CH-latin1:"ch fr" sg-latin1:ch la-latin1:latam cz-qwertz:cz cz-qwerty:"cz qwerty" lt:"lt us" cz-lat2:us,cz sk-qwerty:us,sk \
         trq:tr trf:"tr f" us-acentos:"us intl" dvorak:"us dvorak" colemak:"us colemak" et:ee sr-cy:us,rs sr-latin:"rs latin"; do
    assert_eq "${c%%:*}" "${c#*:}" "$(_layout "${c%%:*}")"
done
assert_eq "starts as American, a key makes it Czech: the same on the desktop" "1" "$(_write cz-lat2; grep -c 'grp:alt_shift_toggle' "${SYS_ROOT}/${X11}")"
assert_eq "letters that no layout has like that" "us us" "$(_layout sk-qwertz) $(_layout trf-fgGIod)"
assert_eq "not known: the American one, not none" "us us" "$(_layout zz-klingon) $(_layout '')"

echo "=== The console of the installed system ==="
# _console <init> <keymap> — what is written when kbd has only pl and de-latin1
_console() {
    ( SYS_ROOT=$(mktemp -d "${T}/root.XXXXXX"); mkdir -p "${SYS_ROOT}/usr/share/keymaps/i386/qwerty" "${SYS_ROOT}/etc/conf.d"
      touch "${SYS_ROOT}/usr/share/keymaps/i386/qwerty/"{pl,de-latin1}.map.gz
      INIT_SYSTEM="$1" KEYMAP="$2"; system_set_keymap >/dev/null 2>&1
      cat "${SYS_ROOT}/etc/vconsole.conf" "${SYS_ROOT}/etc/conf.d/keymaps" 2>/dev/null | grep -iE '^keymap=' || true )
}
assert_eq "systemd" "KEYMAP=de-latin1" "$(_console systemd de-latin1)"
assert_eq "OpenRC" 'keymap="pl"' "$(_console openrc pl)"
assert_eq "a name that is not there would be a failed service on every start" 'KEYMAP=us keymap="us"' "$(_console systemd br) $(_console openrc pll)"
assert_eq "…and the login screen gets the same as the console" "us" \
    "$( SYS_ROOT=$(mktemp -d "${T}/root.XXXXXX"); mkdir -p "${SYS_ROOT}/usr/share/keymaps" "${SYS_ROOT}/etc"; KEYMAP=br
        { system_set_keymap; system_set_desktop_keymap; } >/dev/null 2>&1; sed -n 's/.*"XkbLayout" "\(.*\)"/\1/p' "${SYS_ROOT}/${X11}" )"

echo "=== Plasma ==="
assert_eq "OpenRC has no localed, so KDE is told by its own file" "LayoutList=pl" \
    "$(INIT_SYSTEM=openrc DESKTOP_TYPE=plasma; _write pl; grep LayoutList "${SYS_ROOT}/etc/xdg/kxkbrc")"
assert_eq "…the variant too" "LayoutList=tr VariantList=f" \
    "$(INIT_SYSTEM=openrc DESKTOP_TYPE=plasma; _write trf; grep List "${SYS_ROOT}/etc/xdg/kxkbrc" | paste -sd' ')"
assert_eq "systemd: not needed" "no" "$(INIT_SYSTEM=systemd DESKTOP_TYPE=plasma; _write pl; [[ -e "${SYS_ROOT}/etc/xdg/kxkbrc" ]] && echo yes || echo no)"

echo "=== The compositors ==="
# _conf <compositor> <file> <keymap> — the lines about the keyboard in its file
_conf() { ( SKEL_DIR=$(mktemp -d "${T}/skel.XXXXXX"); unset USERNAME; KEYMAP="$3"
    eval "$(declare -f _configure_noctalia_autostart | sed "s|/etc/skel|${SKEL_DIR}|g")"; _configure_noctalia_autostart "$1" >/dev/null 2>&1; grep -E 'kb_|xkb_|^ +(layout|variant|options) "' "${SKEL_DIR}/.config/$2" | tr -s ' ' | sed 's/^ //' | paste -sd'|' ); }
assert_eq "niri" 'layout "pl"' "$(_conf niri niri/config.kdl pl)"
assert_eq "niri, Russian: Latin letters for the terminal" 'layout "us,ru"|options "grp:alt_shift_toggle"' "$(_conf niri niri/config.kdl ru)"
assert_eq "Hyprland" 'kb_layout = "gb",|kb_variant = "",|kb_options = "",' "$(_conf hyprland hypr/hyprland.lua uk)"
assert_eq "Hyprland, Turkish F" 'kb_layout = "tr",|kb_variant = "f",|kb_options = "",' "$(_conf hyprland hypr/hyprland.lua trf)"
assert_eq "Sway" 'xkb_layout "us"|xkb_variant "dvorak"' "$(_conf sway sway/config dvorak)"

echo "=== The wizard: passwords are typed with the same keyboard as later ==="
# _now <keymap> <terminal> [loadkeys fails] — what is done to the console, what is said
_now() {
    ( KEYMAP="$1" WHERE="$2" BROKEN="${3:-}"; tty() { echo "${WHERE}"; }
      loadkeys() { echo "loadkeys $1" >&3; [[ -z "${BROKEN}" ]]; }; dialog_msgbox() { echo "told" >&3; }
      _use_keymap_now ) 3>&1 >/dev/null 2>&1 | paste -sd' '
}
assert_eq "on the console: switched at once" "loadkeys de" "$(_now de /dev/tty1)"
assert_eq "over SSH the characters come ready" "" "$(_now de /dev/pts/0)"
assert_eq "it cannot be switched: said" "loadkeys de told" "$(_now de /dev/tty1 broken)"
assert_eq "the login screen would be American: so is the console, also after another choice" "loadkeys us" "$(DESKTOP_TYPE=plasma _now zz-klingon /dev/tty1)"
assert_eq "…no desktop: only the console counts" "loadkeys azerty" "$(DESKTOP_TYPE=none _now azerty /dev/tty1)"
assert_eq "a preset without a keymap" "loadkeys us" "$(_now '' /dev/tty1)"
assert_eq "a dry run leaves the console alone" "" "$(DRY_RUN=1 _now de /dev/tty1)"
# On the screen with the passwords: a preset goes there past the one with the keymap
assert_eq "the wizard does it before the first password" "switched asked" \
    "$( source "${SCRIPT_DIR}/tui/user_config.sh"; dialog_passwordbox() { printf ' asked' >&3; return 1; }
        _use_keymap_now() { printf switched >&3; }; screen_user_config 3>&1 >/dev/null 2>&1 || true )"

echo "=== The phase does it ==="
assert_eq "after the desktop, not before it" "desktop keymap" \
    "$( _install_gpu_drivers() { :; }; _install_pipewire() { :; }; _install_printing() { :; }; try() { :; }; _install_kde_desktop() { printf 'desktop ' >&3; }; system_set_desktop_keymap() { printf keymap >&3; }
        DESKTOP_TYPE=plasma; desktop_install 3>&1 >/dev/null 2>&1 )"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
