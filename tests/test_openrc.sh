#!/usr/bin/env bash
# tests/test_openrc.sh — what systemd does by itself has to be set up with OpenRC
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" DRY_RUN=0
: > "${LOG_FILE}"
for f in constants logging utils system portage; do source "${LIB_DIR}/${f}.sh"; done

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

echo "=== Weekly TRIM (gentoo#16) ==="
try() { shift; echo "$*" >> "${T}/calls"; }
_setup_openrc_trim "${T}" >/dev/null 2>&1
assert_eq "cron is installed and started" "emerge --quiet sys-process/cronie|rc-update add cronie default" "$(paste -sd'|' "${T}/calls")"
assert_eq "the job can be run" "yes" "$([[ -x "${T}/etc/cron.weekly/fstrim" ]] && echo yes)"
mkdir -p "${T}/bin"; printf '#!/bin/sh\necho "fstrim $*"\n' > "${T}/bin/fstrim"; chmod +x "${T}/bin/fstrim"
assert_eq "…and trims what is mounted" "fstrim --all --quiet-unsupported" "$(sed "s|^PATH=|PATH=${T}/bin:|" "${T}/etc/cron.weekly/fstrim" | sh)"
mkdir -p "${T}/other/var/db/pkg/sys-process/fcron-3.4.0"; : > "${T}/calls"
crontab() { if [[ "$1" == "-l" ]]; then echo "5 5 * * * fstrim-report"; echo "0 3 * * 0 /sbin/fstrim --all --quiet-unsupported"; else cat > "${T}/crontab"; fi; }
_setup_openrc_trim "${T}/other" >/dev/null 2>&1
assert_eq "another cron: nothing is installed over it" "" "$(cat "${T}/calls")"
assert_eq "…it gets the line, once, next to what is there" "5 5 * * * fstrim-report|0 3 * * 0 PATH/fstrim --all --quiet-unsupported" "$(sed 's| /[a-z/]*/fstrim | PATH/fstrim |' "${T}/crontab" | paste -sd'|' -)"
unset -f crontab
# system_finalize itself, up to the first thing after the TRIM
: > "${T}/calls"
( _setup_openrc_trim() { echo trim >> "${T}/calls"; exit 0; }; systemctl() { :; }; rc-update() { :; }; INIT_SYSTEM=openrc; system_finalize ) >/dev/null 2>&1 || true
assert_eq "the last phase does it" "trim" "$(grep -x trim "${T}/calls" || true)"

echo "=== The fingerprint reader: what is left to do is written down (gentoo#16) ==="
mkdir -p "${T}/data"; notes="${T}/root/POST-INSTALL-NOTES.txt"
_note_fprintd_openrc "${T}"; _note_fprintd_openrc "${T}"
assert_eq "once, also when the phase runs again" "1" "$(grep -c '=== Fingerprint reader ===' "${notes}")"
assert_eq "nobody else can read the file" "600" "$(stat -c %a "${notes}")"
( _note_fprintd_openrc() { echo note >> "${T}/calls"; }; mkdir() { :; }; install() { :; }; ewarn() { :; }; _install_fprintd_openrc_helper ) >/dev/null 2>&1 || true
assert_eq "it is written where the script is installed" "note" "$(grep -x note "${T}/calls" || true)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
