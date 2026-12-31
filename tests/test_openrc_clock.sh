#!/usr/bin/env bash
# tests/test_openrc_clock.sh — which services set the clock of the installed system
set -euo pipefail
shopt -s inherit_errexit
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" DRY_RUN=0 NON_INTERACTIVE=1
: > "${LOG_FILE}"
source "${LIB_DIR}/constants.sh"; source "${LIB_DIR}/logging.sh"; source "${LIB_DIR}/utils.sh"; source "${LIB_DIR}/system.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

mkdir -p "${T}/bin"
for c in emerge rc-update; do printf '#!/bin/sh\necho "%s $*" >> "%s/did"\n' "${c}" "${T}" > "${T}/bin/${c}"; done
chmod +x "${T}/bin/"*
export PATH="${T}/bin:${PATH}"

_did() {
    local rc=0
    : > "${T}/did"
    set +e; ( set -e; INIT_SYSTEM="$1"; _setup_openrc_clock ) >/dev/null 2>&1; rc=$?; set -e
    echo "${rc} $(paste -sd, "${T}/did")"
}

echo "=== The clock on the first start ==="
assert_eq "OpenRC: chrony, and no swclock, which would undo the hardware clock, not even from an earlier try" \
    "0 rc-update del swclock boot,emerge --quiet net-misc/chrony,rc-update add chronyd default" "$(_did openrc)"
assert_eq "systemd has its own: nothing to do" "0 " "$(_did systemd)"
# system_finalize cannot be run here: it empties /var/cache/distfiles of the host
assert_eq "it is a part of the last phase" "1" "$(sed -n '/^system_finalize()/,/^}/p' "${LIB_DIR}/system.sh" | grep -c '^    _setup_openrc_clock$')"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
