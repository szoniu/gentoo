#!/usr/bin/env bash
# tests/test_compositors.sh — Hyprland and niri: packages, configuration, old presets
#
# Both get the same bar, launcher and terminal. Noctalia and Sway are gone, and a preset
# that still asks for them has to load all the same.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" DRY_RUN=0
: > "${LOG_FILE}"
for f in constants logging utils config portage; do source "${LIB_DIR}/${f}.sh"; done

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

# _install <hyprland|niri> — what is asked of emerge, everything else is a stub
_install() {
    ( export PORTAGE_DIR="${T}/portage.$1" SKEL_DIR="${T}/skel" KEYMAP=pl; unset USERNAME
      try() { shift; echo "$*"; }; eselect() { :; }; setup_guru_repository() { echo "guru ${ENABLE_GURU:-no}"; }
      mkdir -p "${PORTAGE_DIR}"; ENABLE_HYPRLAND=no ENABLE_NIRI=no; unset ENABLE_GURU
      printf -v "ENABLE_${1^^}" yes; "install_${1}_ecosystem" 2>/dev/null )
}
declare -A PLACE=( [hyprland]=hypr/hyprland.lua [niri]=niri/config.kdl )
for name in hyprland niri; do
    echo "=== ${name} ==="
    said=$(_install "${name}"); conf="${T}/skel/.config/${PLACE[${name}]}"
    pkgs=$(grep "gui-wm/${name}" <<< "${said}" | tr ' ' '\n')
    assert_eq "GURU, also when the config file does not have it" "guru yes" "$(grep -m1 '^guru' <<< "${said}")"
    # Everything the configuration calls must be among the packages
    for need in "waybar gui-apps/waybar" "mako gui-apps/mako" "wofi gui-apps/wofi" "foot gui-terms/foot" "brightnessctl app-misc/brightnessctl"; do
        assert_eq "${need% *}: installed and used" "1 yes" "$(grep -cxF "${need#* }" <<< "${pkgs}") $(grep -qw -- "${need% *}" "${conf}" && echo yes || echo no)"
    done
    # …and the other way round: a program of a key that nobody installs does nothing, silently
    for need in "grim gui-apps/grim" "slurp gui-apps/slurp" "wl-copy gui-apps/wl-clipboard" "swaylock gui-apps/swaylock" "hyprlock gui-apps/hyprlock"; do
        if grep -qw -- "${need% *}" "${conf}"; then assert_eq "${need% *} is installed" "1" "$(grep -cxF "${need#* }" <<< "${pkgs}")"; fi
    done
    assert_eq "nothing of a program that is not there" "" "$(grep -oiE 'noctalia|konsole|quickshell|sway(msg|bg)' "${conf}" || true)"
    assert_eq "the volume keys ask PipeWire" "3" "$(grep -c 'XF86Audio.*wpctl' "${conf}")"
    assert_eq "the keyboard of the installation" "yes" "$(grep -qE '(layout "|kb_layout = ")pl"' "${conf}" && echo yes || echo no)"
    before=$(sha256sum < "${conf}"); echo "// mine" >> "${conf}"; mine=$(sha256sum < "${conf}"); _install "${name}" >/dev/null
    assert_eq "the phase runs again: a changed file stays" "yes yes" \
        "$([[ "${before}" != "${mine}" ]] && echo yes) $([[ "$(sha256sum < "${conf}")" == "${mine}" ]] && echo yes)"
done
# Since 0.55 in Lua. The old hyprland.conf is not even looked for: a bare screen came up
assert_eq "Hyprland: no file it does not read" "hyprland.lua" "$(find "${T}/skel/.config/hypr" -type f -printf '%f\n' | paste -sd' ')"
assert_eq "niri runs X11 programs and can be locked" "gui-apps/swaylock gui-apps/xwayland-satellite" \
    "$(_install niri | tr ' ' '\n' | grep -E 'swaylock|xwayland' | sort | paste -sd' ')"
assert_eq "niri and its helpers are ~amd64 in GURU" "app-misc/brightnessctl gui-apps/xwayland-satellite gui-wm/niri" \
    "$(cat "${T}/portage.niri/package.accept_keywords/"* | sed -n 's/ ~amd64$//p' | sort -u | paste -sd' ')"

echo "=== The bar ==="
bar="${T}/skel/.config/waybar/config.jsonc"
assert_eq "is JSON" "yes" "$(python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "${bar}" 2>/dev/null && echo yes || echo no)"
assert_eq "one file for both: workspaces of the one that runs" "hyprland/workspaces niri/workspaces" "$(grep -oE '(hyprland|niri)/workspaces' "${bar}" | sort -u | paste -sd' ')"
for flag in niri network pipewire tray; do
    assert_eq "built with ${flag}, or the module is not there" "2" "$(cat "${T}"/portage.*/package.use/waybar | grep -cw "${flag}")"
done

echo "=== The account that is there already ==="
for name in hyprland niri; do
    mkdir -p "${T}/home.${name}"
    assert_eq "${name}: it gets both files, and every directory is its own" \
        "${PLACE[${name}]}|waybar/config.jsonc -R jan:jan .config/${PLACE[${name}]%/*}|-R jan:jan .config/waybar|jan:jan .config" \
        "$( id() { :; }; getent() { echo "jan:x:1000:1000::${T}/home.${name}:/bin/bash"; }; chown() { echo "$*" >> "${T}/chown.${name}"; }
            export SKEL_DIR="${T}/skel" PORTAGE_DIR="${T}/portage.user" USERNAME=jan KEYMAP=pl; mkdir -p "${PORTAGE_DIR}"
            try() { :; }; eselect() { :; }; setup_guru_repository() { :; }; printf -v "ENABLE_${name^^}" yes
            "install_${name}_ecosystem" >/dev/null 2>&1
            find "${T}/home.${name}/.config" -type f -printf '%P\n' | sort | paste -sd'|' | tr '\n' ' '; sed "s|${T}/home.${name}/||" "${T}/chown.${name}" | LC_ALL=C sort -u | paste -sd'|' )"
done
echo "mine" > "${T}/home.niri/.config/niri/config.kdl"
( id() { :; }; getent() { echo "jan:x:1000:1000::${T}/home.niri:/bin/bash"; }; chown() { :; }
  export SKEL_DIR="${T}/skel" PORTAGE_DIR="${T}/portage.user" USERNAME=jan; try() { :; }; eselect() { :; }; setup_guru_repository() { :; }
  ENABLE_NIRI=yes; install_niri_ecosystem ) >/dev/null 2>&1
assert_eq "what the user has changed stays" "mine" "$(cat "${T}/home.niri/.config/niri/config.kdl")"

( id() { :; }; getent() { echo "jan:x:1000:1000::${T}/home.niri:/bin/bash"; }; chown() { echo "$*" >> "${T}/chown.again"; }
  export SKEL_DIR="${T}/skel" USERNAME=jan; _give_config_to_user niri/config.kdl ) >/dev/null 2>&1
assert_eq "…but it is made theirs again: the power may have gone before that" "1" "$(grep -c "jan:jan ${T}/home.niri/.config/niri$" "${T}/chown.again")"

# Someone set up their dotfiles in the unfinished system: root must not write through the links
_give() { # <home>
    ( theirs="$1"; id() { :; }; getent() { echo "jan:x:1000:1000::${theirs}:/bin/bash"; }; chown() { echo "${*//"${theirs}/"}" >> "${theirs}.chown"; }
      export SKEL_DIR="${T}/skel" USERNAME=jan; _give_config_to_user niri/config.kdl waybar/config.jsonc ) >/dev/null 2>&1 || echo "died "
}
L="${T}/linked"
mkdir -p "${L}1" "${L}1.dotfiles"; ln -s "${L}1.dotfiles" "${L}1/.config"; _give "${L}1"
assert_eq "~/.config is a link: nothing is written there, nothing changes hands" "0 link " \
    "$(find "${L}1.dotfiles" -mindepth 1 | wc -l) $([[ -L "${L}1/.config" ]] && echo link) $(cat "${L}1.chown" 2>/dev/null)"
mkdir -p "${L}2/.config" "${L}2.dotfiles"; ln -s "${L}2.dotfiles" "${L}2/.config/niri"; _give "${L}2"
assert_eq "~/.config/niri is a link: left alone, and Waybar still gets its file" "0 link yes jan:jan .config|-R jan:jan .config/waybar" \
    "$(find "${L}2.dotfiles" -mindepth 1 | wc -l) $([[ -L "${L}2/.config/niri" ]] && echo link) $([[ -s "${L}2/.config/waybar/config.jsonc" ]] && echo yes) $(paste -sd'|' "${L}2.chown")"
mkdir -p "${L}3/.config/niri"; ln -s "${L}3.dotfiles/config.kdl" "${L}3/.config/niri/config.kdl"; _give "${L}3"
assert_eq "the file is a link to what is not there yet: it stays a link" "link" \
    "$([[ -L "${L}3/.config/niri/config.kdl" ]] && echo link)"

echo "=== The power goes while a file is written ==="
# Everything ends half way through cat: what counts is what the next run finds
for name in hyprland niri waybar; do
    ( export SKEL_DIR="${T}/cut.${name}" KEYMAP=pl; cat() { command head -c 40; exit 1; }; "_write_${name}_config" ) >/dev/null 2>&1 || true
    left=$(find "${T}/cut.${name}" \( -name hyprland.lua -o -name config.kdl -o -name config.jsonc \) | wc -l)
    ( export SKEL_DIR="${T}/cut.${name}" KEYMAP=pl; "_write_${name}_config" ) >/dev/null 2>&1
    assert_eq "${name}: no half of a file, and the next run writes all of it" "0 yes" \
        "${left} $([[ "$(find "${T}/cut.${name}" -type f ! -name '*.new' -size +300c | wc -l)" == 1 ]] && echo yes || echo no)"
done

echo "=== Sound ==="
# On OpenRC PipeWire has only an entry for desktops that read /etc/xdg/autostart
_starts_sound() { ( export SKEL_DIR="${T}/sound.$1.$2" KEYMAP=pl INIT_SYSTEM="$2"; "_write_${1}_config" >/dev/null 2>&1; grep -c gentoo-pipewire-launcher "${SKEL_DIR}/.config/${PLACE[$1]}" || true ); }
assert_eq "OpenRC: the session starts it" "1 1" "$(_starts_sound hyprland openrc) $(_starts_sound niri openrc)"
assert_eq "systemd has a service for it" "0 0" "$(_starts_sound hyprland systemd) $(_starts_sound niri systemd)"

echo "=== A preset from before ==="
printf '%s\n' "HOSTNAME='komputer'" "ENABLE_NOCTALIA='yes'" "NOCTALIA_COMPOSITOR='sway'" "ENABLE_HYPRLAND='no'" "USERNAME='jan'" > "${T}/old.conf"
rc=0; ( config_load "${T}/old.conf"; echo "${HOSTNAME} ${USERNAME} [${ENABLE_NOCTALIA:-}${NOCTALIA_COMPOSITOR:-}]" > "${T}/loaded" ) 2> "${T}/said" || rc=$?
assert_eq "it loads, without the choice" "0 komputer jan []" "${rc} $(cat "${T}/loaded")"
assert_eq "…which is said once, with what there is instead" "1 1" \
    "$(grep -c 'Noctalia is no longer installed' "${T}/said") $(grep -c 'Hyprland or niri' "${T}/said")"
assert_eq "…and not as an unknown variable" "0" "$(grep -c 'Unknown variable' "${T}/said" || true)"
sed -i "s/ENABLE_NOCTALIA='yes'/ENABLE_NOCTALIA='no'   # was yes/" "${T}/old.conf"
( config_load "${T}/old.conf" ) 2> "${T}/said"
assert_eq "it was not chosen: nothing to say" "0" "$(grep -ci noctalia "${T}/said" || true)"
config_get() { :; }
( ENABLE_NOCTALIA=yes HOSTNAME=x; export ENABLE_NOCTALIA HOSTNAME; config_save "${T}/new.conf" ) >/dev/null 2>&1
assert_eq "it is not written into a new file" "0" "$(grep -ci noctalia "${T}/new.conf" || true)"
echo "=== The wizard says it in a window ==="
source "${SCRIPT_DIR}/lib/dialog.sh"; source "${SCRIPT_DIR}/lib/preset.sh"; source "${SCRIPT_DIR}/tui/preset_load.sh"
sed -i "s/ENABLE_NOCTALIA='no'.*/ENABLE_NOCTALIA=yes/" "${T}/old.conf"
assert_eq "…and goes on" "window 0" \
    "$( dialog_msgbox() { if [[ "$2" == *"Noctalia is no longer installed"* ]]; then echo -n "window " >&3; fi; }; { _import_or_say "${T}/old.conf" >/dev/null 2>&1; echo "$?" >&3; } 3>&1 )"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
