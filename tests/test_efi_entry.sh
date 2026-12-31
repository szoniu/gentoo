#!/usr/bin/env bash
# tests/test_efi_entry.sh — the firmware has to be told about THIS partition
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" DRY_RUN=0
: > "${LOG_FILE}"
source "${LIB_DIR}/constants.sh"; source "${LIB_DIR}/logging.sh"; source "${LIB_DIR}/utils.sh"; source "${LIB_DIR}/bootloader.sh"; source "${LIB_DIR}/secureboot.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

mkdir -p "${T}/sys/class/block/vdz1"; echo 1 > "${T}/sys/class/block/vdz1/partition"
# _run <function> <what efibootmgr lists> — prints the efibootmgr call that changes anything, or what is said
_run() {
    ( export SYSFS="${T}/sys"; ESP_PARTITION=/dev/vdz1 ENTRIES="$2"
      blkid() { [[ -n "${NO_UUID:-}" ]] || echo "${UUID:-new-uuid}"; }
      whole_disk_of() { echo /dev/vdz; }
      efibootmgr() { if [[ "$*" == "-v" ]]; then printf '%s\n' "${ENTRIES}"; else echo "efibootmgr $*" >&3; fi; }
      try() { shift; "$@"; }
      ewarn() { echo "WARN $*" >&3; }; einfo() { [[ "$*" != *present* ]] || echo "INFO $*" >&3; }; elog() { :; }
      "$1" ) 3>&1 >/dev/null 2>&1
}
OLD='Boot0002* Gentoo	HD(1,GPT,old-uuid,0x800,0x100000)/\EFI\Gentoo\grubx64.efi'
NEW='Boot0002* Gentoo	HD(1,GPT,NEW-UUID,0x800,0x100000)/\EFI\Gentoo\grubx64.efi'
OTHER='Boot0003* debian	HD(1,GPT,new-uuid,0x800,0x100000)/\EFI\debian\shimx64.efi'
ADD='efibootmgr -q -c -d /dev/vdz -p 1 -L Gentoo -l \EFI\Gentoo\grubx64.efi'

echo "=== The entry of the firmware ==="
# GRUB 2.16 looks at the path of the loader only. After an earlier installation on the same
# computer it said "already registered", and the finished system did not start.
assert_eq "left by an earlier installation: one more is added, none deleted" "${ADD}" "$(_run _ensure_efi_entry "${OLD}")"
assert_eq "it is there: nothing to do" "" "$(_run _ensure_efi_entry "${OLD}"$'\n'"${NEW}")"
assert_eq "…switched off: the firmware does not try it" "${ADD}" "$(_run _ensure_efi_entry "${NEW/\* / }")"
assert_eq "…not in the order: the same" "${ADD}" "$(_run _ensure_efi_entry $'BootOrder: 0003,0000\n'"${NEW}")"
assert_eq "…in the order" "" "$(_run _ensure_efi_entry $'BootOrder: 0003,0002\n'"${NEW}")"
# An ESP on a disk with an MBR: blkid and efibootmgr write it each in its own way
MBR='Boot0002* Gentoo	HD(1,MBR,0x1a2b3c4d,0x800,0x100000)/\EFI\Gentoo\grubx64.efi'
assert_eq "on a disk with an MBR it is found as well, not added every time" "" "$(UUID=1a2b3c4d-01 _run _ensure_efi_entry "${MBR}")"
assert_eq "…the one of another partition is not it" "${ADD}" "$(UUID=1a2b3c4d-02 _run _ensure_efi_entry "${MBR}")"
assert_eq "another system on the same ESP is not ours" "${ADD}" "$(_run _ensure_efi_entry "${OTHER}")"
assert_eq "it cannot be checked: a warning, no guessing" "WARN Cannot check" "$(NO_UUID=1 _run _ensure_efi_entry "${OLD}" | cut -c1-17)"

echo "=== The check at the end ==="
assert_eq "an entry of another partition is no entry" "WARN No Gentoo EFI boot entry" "$(_run _verify_efi_entries "${OLD}" | cut -c1-29)"
assert_eq "the right one is" "INFO Gentoo EFI boot entry present" "$(_run _verify_efi_entries "${NEW}")"
assert_eq "it cannot be told: no false alarm" "WARN Cannot check" "$(NO_UUID=1 _run _verify_efi_entries "${NEW}" | cut -c1-17)"
assert_eq "…also when it is the loader of Secure Boot" "INFO Gentoo EFI boot entry present" "$(_run _verify_efi_entries "${NEW/grubx64/shimx64}")"

echo "=== The entry for shim (gentoo#11) ==="
# _shim <ESP> <what efibootmgr lists> — the calls that change anything, then what is said.
# This efibootmgr remembers: an entry it has made is on its list the next time.
_shim() {
    ( local n="${1##*/}"; mkdir -p "${T}/sys/class/block/${n}"; if [[ -z "${NO_NUMBER:-}" ]]; then echo "${n##*[!0-9]}" > "${T}/sys/class/block/${n}/partition"; else rm -f "${T}/sys/class/block/${n}/partition"; fi
      export SYSFS="${T}/sys"; ESP_PARTITION="$1"; printf '%s\n' "$2" > "${T}/entries"; : > "${SKIPPED_LOG}"
      readlink() { echo "$2"; }; lsblk() { return 1; }; blkid() { [[ -n "${NO_UUID:-}" ]] || echo new-uuid; }; ewarn() { echo "WARN $*" >&3; }
      efibootmgr() {
          if [[ "$*" == "-v" ]]; then cat "${T}/entries"; return 0; fi
          echo "efibootmgr $*" >&3
          if [[ -n "${BROKEN:-}" ]]; then return 1; fi
          if [[ "$2" == "-b" ]]; then sed -i "/^Boot$3/d" "${T}/entries"
          else printf 'Boot0009* Gentoo (Secure Boot)\tHD(1,GPT,new-uuid,0x800,0x100000)/%s\n' "${*: -1}" >> "${T}/entries"; fi
      }
      try() { shift; "$@" || true; }
      eerror() { echo "ERROR ${1%%:*}" >&3; }; einfo() { [[ "$*" != *present* ]] || echo "INFO $*" >&3; }
      [[ -n "${NO_SHIM:-}" ]] || _ensure_shim_entry; _verify_shim_entry; [[ ! -s "${SKIPPED_LOG}" ]] || echo "in the last window" >&3 ) 3>&1 >/dev/null 2>&1
}
_add() { printf 'efibootmgr -q -c -d %s -p %s -L Gentoo (Secure Boot) -l \\EFI\\gentoo\\shimx64.efi\nINFO Gentoo (Secure Boot) EFI entry present' "$1" "$2"; }
assert_eq "ESP on eMMC" "$(_add /dev/mmcblk0 1)" "$(_shim /dev/mmcblk0p1 "${NEW}")"
assert_eq "…on NVMe" "$(_add /dev/nvme0n1 2)" "$(_shim /dev/nvme0n1p2 "${NEW}")"
assert_eq "…on SATA" "$(_add /dev/sda 1)" "$(_shim /dev/sda1 "${NEW}")"
OURS='Boot0004* Gentoo (Secure Boot)	HD(1,GPT,new-uuid,0x800,0x100000)/\EFI\gentoo\shimx64.efi'
THEIRS='Boot0005* Gentoo (Secure Boot)	HD(1,GPT,other-uuid,0x800,0x100000)/\EFI\gentoo\shimx64.efi'
assert_eq "run again: ours is made anew, to be the first one; that of another disk stays" \
    "$(_add /dev/sda 1 | head -1)"$'\n'"efibootmgr -q -b 0004 -B"$'\n'"$(_add /dev/sda 1 | tail -1)" "$(_shim /dev/sda1 "${OURS}"$'\n'"${THEIRS}")"
assert_eq "…and stays when the firmware takes no new one" "INFO Gentoo (Secure Boot) EFI entry present" "$(BROKEN=1 _shim /dev/sda1 "${OURS}" | tail -1)"
assert_eq "the number of the partition is not known: said aloud, and again at the end" "ERROR There is no UEFI boot entry for shim
ERROR Leave Secure Boot off until you have added it
in the last window" "$(NO_NUMBER=1 _shim /dev/mmcblk0p1 "${NEW}")"
assert_eq "the firmware does not take it: the same" "in the last window" "$(BROKEN=1 _shim /dev/sda1 "${NEW}" | tail -1)"
assert_eq "it cannot be checked: a warning, no alarm" "WARN Cannot check" "$(NO_UUID=1 _shim /dev/sda1 "${NEW}" | tail -1 | cut -c1-17)"
assert_eq "no shim was found, so there is no entry: the same" "in the last window" "$(NO_SHIM=1 _shim /dev/sda1 "${NEW}" | tail -1)"
# The bootloader phase comes first, so it always said that this entry was missing
assert_eq "the check of the bootloader phase says nothing about it" "INFO Gentoo EFI boot entry present" \
    "$(export ENABLE_SECUREBOOT=yes; _run _verify_efi_entries "${NEW}")"

echo "=== shim and GRUB as the packages of Gentoo have them ==="
# _shim_at <files under the root> — which of them is taken for shim
_shim_at() {
    ( export SYS_ROOT="${T}/pkg"; rm -rf "${SYS_ROOT}"; local f
      for f in "$@"; do mkdir -p "${SYS_ROOT}${f%/*}"; echo x > "${SYS_ROOT}${f}"; done
      f=$(_find_shim); echo "${f#"${SYS_ROOT}"}" )
}
assert_eq "sys-boot/shim 15.8 and 16.1" "/usr/share/shim/BOOTX64.EFI" \
    "$(_shim_at /usr/share/shim/BOOTIA32.EFI /usr/share/shim/mmia32.efi /usr/share/shim/BOOTX64.EFI /usr/share/shim/mmx64.efi)"
assert_eq "a package that keeps its own name" "/usr/lib/shim/15.8/shimx64.efi" "$(_shim_at /usr/lib/shim/15.8/shimx64.efi)"
assert_eq "a link is good as well" "/usr/share/shim/shimx64.efi" \
    "$(export SYS_ROOT="${T}/pkg"; rm -rf "${SYS_ROOT}"; mkdir -p "${SYS_ROOT}/usr/share/shim"; echo x > "${SYS_ROOT}/usr/share/shim/shim.efi"; ln -s shim.efi "${SYS_ROOT}/usr/share/shim/shimx64.efi"; f=$(_find_shim); echo "${f#"${SYS_ROOT}"}")"
assert_eq "…one that leads nowhere is not: copying it would end the phase" "" \
    "$(export SYS_ROOT="${T}/pkg2"; mkdir -p "${SYS_ROOT}/usr/share/shim"; ln -s gone.efi "${SYS_ROOT}/usr/share/shim/shimx64.efi"; _find_shim)"
assert_eq "for 32 bits only: that is not it" "" "$(_shim_at /usr/share/shim/BOOTIA32.EFI)"
assert_eq "no package" "" "$(_shim_at)"
# _sbat <the file that came with GRUB> — what the GRUB made for shim says about itself
_sbat() {
    ( export SYS_ROOT="${T}/pkg"; rm -rf "${SYS_ROOT}"; mkdir -p "${SYS_ROOT}/usr/lib/grub/x86_64-efi"
      if [[ -n "$1" ]]; then echo "$1" > "${SYS_ROOT}/usr/lib/grub/x86_64-efi/sbat.csv"; fi
      get_uuid() { echo uuid; }; btrfs_root_on_subvolume() { return 1; }; mkdir() { :; }; cp() { :; }; ROOT_PARTITION=/dev/vdz2
      try() { local a; for a in "$@"; do if [[ "${a}" == --sbat=* ]]; then grep '^grub,' "${a#--sbat=}" >&3; fi; done; }
      _rebuild_grub_with_sbat /keys ) 3>&1 >/dev/null 2>&1 | cut -d, -f1-2
}
assert_eq "the level is that of the installed GRUB" "grub,6" "$(_sbat "grub,6,Free Software Foundation,grub,2.16,x")"
assert_eq "…or the old one, when it does not say, and not in silence" "grub,4 said" \
    "$(ewarn() { [[ "$*" != *"SBAT level"* ]] || echo said > "${T}/said"; }; _sbat "" | tr '\n' ' '; cat "${T}/said")"

# With Secure Boot on, no module comes from the disk. These are the ones that grub.cfg of a
# real installation loads, with a theme and an entry of Windows (GRUB 2.16).
_built_in() {
    ( export SYS_ROOT="${T}/pkg"; get_uuid() { echo uuid; }; btrfs_root_on_subvolume() { return 1; }; mkdir() { :; }; cp() { :; }; ROOT_PARTITION=/dev/vdz2
      try() { local a; for a in "$@"; do if [[ "${a}" == --modules=* ]]; then printf '%s' "${a#--modules=}" >&3; fi; done; }
      _rebuild_grub_with_sbat /keys ) 3>&1 >/dev/null 2>&1
}
_missing=""; _have=" $(_built_in) "
for _m in part_gpt fat xfs btrfs ext2 gzio all_video efi_gop gfxterm gfxmenu png jpeg tga bli loadenv chain efifwsetup; do
    if [[ "${_have}" != *" ${_m} "* ]]; then _missing+=" ${_m}"; fi
done
assert_eq "every module that grub.cfg asks for is built in" "" "${_missing}"

echo "=== A command to copy arrives as it is ==="
# On a terminal only: the log file never had this
_on_terminal() { script -qec "bash -c 'export _GENTOO_INSTALLER=1 LIB_DIR=\"${LIB_DIR}\" LOG_FILE=\"${T}/log\"; source \"${LIB_DIR}/logging.sh\"; eerror \"\$1\"' _ '$1'" /dev/null 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*m//g'; }
if command -v script >/dev/null 2>&1 && script --version 2>&1 | grep util-linux >/dev/null; then
    assert_eq "the path of a loader" '[ERROR] -l \EFI\gentoo\shimx64.efi' "$(_on_terminal '-l \EFI\gentoo\shimx64.efi')"
    assert_eq "…and a line break is still one" $'[ERROR] one\ntwo' "$(_on_terminal 'one\ntwo')"
fi

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
