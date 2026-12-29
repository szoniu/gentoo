#!/usr/bin/env bash
# tests/test_users.sh — the accounts phase, also when it is run a second time
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" DRY_RUN=0 MOUNTPOINT="${T}/mnt"
mkdir -p "${MOUNTPOINT}/tmp"; : > "${LOG_FILE}"
source "${LIB_DIR}/constants.sh"; source "${LIB_DIR}/logging.sh"; source "${LIB_DIR}/utils.sh"; source "${LIB_DIR}/system.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}
# _phase <is the account there> — what the phase does to it. useradd refuses an
# account that exists, and that opened the recovery menu.
_phase() {
    ( ROOT_PASSWORD_HASH="" USERNAME=jan USER_PASSWORD_HASH=x USER_GROUPS=wheel THERE="$1"
      getent() { :; }; emerge() { :; }; mkdir() { :; }; chmod() { :; }
      id() { [[ "${THERE}" == yes ]]; }
      try() { shift; [[ "$1" != useradd ]] || printf 'useradd ' >&3; }
      _set_password_hash() { printf 'password' >&3; }
      echo() { [[ "$*" == *wheel* ]] || builtin echo "$@"; }
      system_create_users ) 3>&1 >/dev/null 2>&1
}

echo "=== The accounts phase ==="
assert_eq "a new account: made, then its password" "useradd password" "$(_phase no)"
assert_eq "cut off after that and run again: only the password" "password" "$(_phase yes)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
