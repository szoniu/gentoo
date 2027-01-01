#!/usr/bin/env bash
# tests/test_swap_file.sh — the swap file phase, also when it runs a second time
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" DRY_RUN=0
: > "${LOG_FILE}"
for f in constants logging utils swap; do source "${LIB_DIR}/${f}.sh"; done

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}
mkswap() { :; }

# _phase — with the disk of the new system in a directory. The entry itself names /swapfile.
_phase() {
    ( eval "$(declare -f swap_setup_file | sed "s|/etc/fstab|${T}/fstab|g; s|of=\"\${swap_file}\"|of=\"${T}/swapfile\"|; s|chmod 0600 \"\${swap_file}\"|chmod 0600 \"${T}/swapfile\"|")"
      SWAP_SIZE_MIB=1 FILESYSTEM=ext4; swap_setup_file ) >/dev/null 2>&1
}

echo "=== The swap file ==="
printf '%s\n' '# /swapfile in a comment' 'UUID=aaaa / ext4 defaults 0 1' > "${T}/fstab"
_phase
assert_eq "turned on from fstab" "/swapfile none swap sw 0 0" "$(grep '^/swapfile' "${T}/fstab" | tr -s ' ')"
# The power went out after the entry and before the checkpoint
_phase
assert_eq "the phase runs again: still one entry" "1" "$(grep -c '^/swapfile' "${T}/fstab")"
assert_eq "…and the rest of fstab is as it was" "2" "$(grep -vc '^/swapfile' "${T}/fstab")"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
