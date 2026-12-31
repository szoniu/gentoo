#!/usr/bin/env bash
# tests/test_noctalia.sh — the package and the commands of Noctalia 5
#
# Version 5 is a program, no longer a configuration for quickshell: with the old names
# emerge found no package, and the compositor would have started nothing.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" DRY_RUN=0
: > "${LOG_FILE}"
for f in constants logging utils portage; do source "${LIB_DIR}/${f}.sh"; done

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

# What the panel, volume and brightness keys call: docs/user/ipc of Noctalia 5.8
KNOWN="brightness-down|brightness-up|panel-toggle control-center|panel-toggle launcher|settings-toggle|volume-down|volume-mute|volume-up"

export SKEL_DIR="${T}/skel" KEYMAP=pl
unset USERNAME
for c in "hyprland:hypr/hyprland.lua:hl.on(\"hyprland.start\", function() hl.exec_cmd(\"noctalia\") end)" "niri:niri/config.kdl:spawn-at-startup \"noctalia\"" "sway:sway/config:exec noctalia"; do
    IFS=: read -r name file start <<< "${c}"
    echo "=== ${name} ==="
    _configure_noctalia_autostart "${name}" >/dev/null 2>&1
    conf="${SKEL_DIR}/.config/${file}"
    assert_eq "starts it" "1" "$(grep -cxF "${start}" "${conf}" || true)"
    assert_eq "nothing of version 4 is left" "" "$(grep -E '(^|[ "])qs([ "]|$)|noctalia-shell|noctalia-overview' "${conf}" || true)"
    # The keys call it directly or through $ipc
    # shellcheck disable=SC2016  # $ipc of the compositor, not ours
    called=$(grep -v '^set ' "${conf}" | sed -n -E 's/.*(noctalia msg|\$ipc) ([a-z][a-z -]*[a-z]).*/\2/p' | sort -u | paste -sd'|' -)
    assert_eq "its keys call commands that exist" "${KNOWN}" "${called}"
    assert_eq "the keyboard of the installation" "yes" "$(grep -qE 'layout[ =]+"?pl|xkb_layout "?pl' "${conf}" && echo yes || echo no)"
    _configure_noctalia_autostart "${name}" >/dev/null 2>&1
    assert_eq "the phase runs again: still started once" "1" "$(grep -cxF "${start}" "${conf}" || true)"
done

# Since 0.55 in Lua. The old hyprland.conf is not even looked for: a bare screen came up
assert_eq "Hyprland: no file it does not read" "hyprland.lua" "$(find "${SKEL_DIR}/.config/hypr" -type f -printf '%f\n' | paste -sd' ')"

printf 'bind = SUPER, Q, killactive' > "${T}/open-end"; _add_line "${T}/open-end" "exec-once = noctalia"
assert_eq "a file that does not end its last line" "bind = SUPER, Q, killactive|exec-once = noctalia" "$(paste -sd'|' "${T}/open-end")"

echo "=== The account that is there already ==="
assert_eq ".config is the user's, or Plasma could save nothing in it" "-R jan:jan .config/niri|-R jan:jan .config/noctalia|jan:jan .config" \
    "$( id() { :; }; getent() { echo "jan:x:1000:1000::${T}/home:/bin/bash"; }; chown() { echo "$*" >&3; }
        USERNAME=jan; { _configure_noctalia_autostart niri 3>&1 >/dev/null 2>&1; } | sed "s|${T}/home/||" | LC_ALL=C sort | paste -sd'|' -)"

mkdir -p "${T}/home2"
assert_eq "…and finds the configuration of Hyprland in it" "hyprland.lua" \
    "$( id() { :; }; getent() { echo "jan:x:1000:1000::${T}/home2:/bin/bash"; }; chown() { :; }
        USERNAME=jan; _configure_noctalia_autostart hyprland >/dev/null 2>&1; find "${T}/home2/.config/hypr" -type f -printf '%f\n' | paste -sd' ' )"

echo "=== The package ==="
( try() { shift; echo "$*" >> "${T}/calls"; }; mkdir() { :; }; _install_noctalia_compositor() { :; }; _configure_noctalia_autostart() { echo "configure $1" >> "${T}/calls"; }
  setup_guru_repository() { echo "guru ${ENABLE_GURU}" >> "${T}/calls"; }
  eval "$(declare -f install_noctalia_shell | sed "s|/etc/portage|${T}|g")"
  ENABLE_NOCTALIA=yes NOCTALIA_COMPOSITOR=niri; command mkdir -p "${T}/package.accept_keywords"; install_noctalia_shell ) >/dev/null 2>&1
assert_eq "GURU, also when the config file does not have it, then its name since version 5" \
    "guru yes|emerge --quiet --autounmask-write --autounmask-continue --autounmask-keep-keywords=n gui-apps/noctalia|configure niri" "$(paste -sd'|' "${T}/calls")"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
