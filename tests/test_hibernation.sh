#!/usr/bin/env bash
# tests/test_hibernation.sh — A start of the new system leaves the saved session of another one alone
#
# Without resume= the initramfs takes any saved session it finds, on any disk, and the kernel
# erases the one it cannot use (measured 2026-12-31 with dracut 112 and kernel 6.18).
set -euo pipefail
shopt -s inherit_errexit

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data"
export LOG_FILE=/dev/null DRY_RUN=1 NON_INTERACTIVE=1

for lib in constants logging utils dialog config disk bootloader; do
    # shellcheck source=/dev/null
    source "${LIB_DIR}/${lib}.sh"
done

T=$(mktemp -d)
trap 'rm -rf "${T}"' EXIT

PASS=0 FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

# The disks of this computer: /dev/zz3 is our swap, /dev/zz9 a partition without a PARTUUID
blkid() {
    case "$*" in
        "-s UUID -o value /dev/zz2") echo aaaa-02 ;;
        "-s PARTUUID -o value /dev/zz3") echo cccc-03 ;;
        *) return 2 ;;
    esac
}

# _start <SWAP_TYPE> <SWAP_PARTITION> [INIT_SYSTEM] [KERNEL_TYPE] — What the kernel gets, read the way grub-mkconfig does
_start() {
    (
        eval "$(declare -f _configure_grub | sed "s|/etc/default/grub|${T}/grub|g")"
        rm -f "${T}/grub"    # not the answer of the call before
        ROOT_PARTITION=/dev/zz2 SWAP_TYPE="$1" SWAP_PARTITION="$2"
        INIT_SYSTEM="${3:-openrc}" KERNEL_TYPE="${4:-dist-kernel}"
        _configure_grub > /dev/null 2>&1
        unset GRUB_CMDLINE_LINUX
        # shellcheck source=/dev/null
        source "${T}/grub"
        echo "${GRUB_CMDLINE_LINUX}"
    )
}

echo "=== Test: Where the start looks for a saved session ==="
for swap in zram file none ""; do
    assert_eq "swap '${swap}': nowhere" "noresume" "$(_start "${swap}" "")"
done
assert_eq "a swap partition of our own: only there" "resume=PARTUUID=cccc-03" "$(_start partition /dev/zz3)"
assert_eq "a swap partition without a PARTUUID: nowhere" "noresume" "$(_start partition /dev/zz9)"
assert_eq "a swap partition nobody knows: nowhere" "noresume" "$(_start partition "")"
assert_eq "a partition left from an earlier choice, zram now: nowhere" "noresume" "$(_start zram /dev/zz3)"

echo "=== Test: systemd in the initramfs finds its own session, and leaves others alone ==="
# It keeps the place in a UEFI variable. noresume switches that off: hibernation to a swap file
# worked without it and was refused with it, and a foreign session stayed either way (2026-12-31)
for swap in zram file none; do
    assert_eq "swap '${swap}': nothing is said" "" "$(_start "${swap}" "" systemd)"
done
assert_eq "a swap partition: nothing either, so removing it later makes no start wait" "" "$(_start partition /dev/zz3 systemd)"
# All but dist-kernel are built by genkernel, and its initramfs has no systemd to read the variable
for kernel in genkernel surface-kernel surface-genkernel; do
    assert_eq "${kernel}: only our partition" "resume=PARTUUID=cccc-03" "$(_start partition /dev/zz3 systemd "${kernel}")"
    assert_eq "…or nowhere" "noresume" "$(_start file "" systemd "${kernel}")"
done

echo "=== Test: The btrfs safety net keeps it ==="
_start partition /dev/zz3 > /dev/null
_grub_add_btrfs_rootflags "${T}/grub"
assert_eq "both are there" "resume=PARTUUID=cccc-03 rootflags=subvol=@" \
    "$(unset GRUB_CMDLINE_LINUX; source "${T}/grub"; echo "${GRUB_CMDLINE_LINUX}")"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
