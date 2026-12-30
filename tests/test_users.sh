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
    ( rm -rf "${T:?}/home"; [[ -z "${HOME_THERE:-}" ]] || command mkdir -p "${T}/home/jan"
      ROOT_PASSWORD_HASH="" USERNAME=jan USER_PASSWORD_HASH=x USER_GROUPS=wheel THERE="$1"
      emerge() { :; }; chmod() { :; }
      export SYS_ROOT="${T}/root"    # never the accounts of the machine this runs on
      SUDOERS_DIR="${T}/sudoers"; command mkdir -p "${SUDOERS_DIR}"
      id() { case "${THERE}" in no) return 1 ;; system) echo 33 ;; nobody) echo 65534 ;; *) echo 1000 ;; esac; }
      usermod() { printf 'groups:%s ' "$4" >&3; }; getent() { if [[ "$1" == group ]]; then [[ "$2" != 1000 || -z "${NO_GROUP:-}" ]]; else echo "jan:x:1000:1000::${T}/home/jan:/bin/bash"; fi; }
      groupadd() { printf 'group:%s:%s ' "$2" "$3" >&3; }
      chown() { printf 'owner ' >&3; }
      try() { shift; case "$1" in useradd) printf 'useradd ' >&3 ;; _complete_user|rm) "$@" ;; esac; }
      _set_password_hash() { printf 'password' >&3; }
      system_create_users ) 3>&1 >/dev/null 2>&1
}

echo "=== The accounts phase ==="
assert_eq "a new account: made, then its password" "useradd password" "$(_phase no)"
assert_eq "cut off after that and run again: groups made sure of, then the password" "groups:wheel owner password" "$(HOME_THERE=1 _phase yes)"
assert_eq "cut off inside useradd: the home directory too" "groups:wheel owner password yes" "$(_phase yes) $([[ -d "${T}/home/jan" ]] && echo yes)"
assert_eq "…and the group, which useradd writes after /etc/passwd" "group:1000:jan groups:wheel owner password" "$(NO_GROUP=1 _phase yes)"
mkdir -p "${T}/root/etc"; touch "${T}"/root/etc/{shadow.ciomTZntL,passwd.cioABCDEF,shadow+,gshadow.lock,passwd.812,passwd.20261230,shadow.1.bak,passwd,passwd-,shadow.new,shadow.cio}
_phase no >/dev/null
assert_eq "copies of the hashes and locks of an interrupted useradd or chpasswd go, nothing else does" "passwd passwd- passwd.20261230 shadow.1.bak shadow.cio shadow.new" \
    "$(find "${T}/root/etc" -mindepth 1 -printf '%f\n' | LC_ALL=C sort | paste -sd' ' -)"
assert_eq "nobody is not one of ours, whatever its number" "useradd password" "$(_phase nobody)"
assert_eq "an account of the system by that name: useradd is to refuse it" "useradd password" "$(_phase system)"
assert_eq "sudo for wheel, and nothing outside the test is written" "%wheel ALL=(ALL:ALL) ALL" "$(cat "${T}/sudoers/wheel")"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
