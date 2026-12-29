#!/usr/bin/env bash
# tests/test_preflight.sh — is there a network, also when it drops ping
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" DRY_RUN=0
: > "${LOG_FILE}"
source "${LIB_DIR}/constants.sh"; source "${LIB_DIR}/logging.sh"; source "${LIB_DIR}/utils.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}
# _net <ping> <https> <curl|wget> — 0 works, 1 does not; the last one is the only client there is
_net() {
    mkdir -p "${T}/bin-$3"; rm -f "${T}/asked"
    printf '#!/bin/sh\nexit %s\n' "$1" > "${T}/bin-$3/ping"
    printf '#!/bin/sh\necho "$*" > "%s"\nexit %s\n' "${T}/asked" "$2" > "${T}/bin-$3/$3"
    chmod +x "${T}/bin-$3/ping" "${T}/bin-$3/$3"
    local rc=0
    PATH="${T}/bin-$3" has_network || rc=1
    echo "${rc}"
}
echo "=== A network that drops ping ==="
assert_eq "ping works" 0 "$(_net 0 1 curl)"
assert_eq "ping dropped, curl gets through" 0 "$(_net 1 0 curl)"
assert_eq "…it was not left without a time limit" yes "$([[ "$(cat "${T}/asked")" == *--max-time*https://* ]] && echo yes || echo no)"
assert_eq "ping dropped, there is only wget" 0 "$(_net 1 0 wget)"
assert_eq "…with a time limit too" yes "$([[ "$(cat "${T}/asked")" == *"-T 5"*https://* ]] && echo yes || echo no)"
assert_eq "nothing works" 1 "$(_net 1 1 curl)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
