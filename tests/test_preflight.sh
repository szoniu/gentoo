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

echo "=== Nameservers ==="
# _dns <names resolve> <port 53 of 8.8.8.8 answers> — exit code, then what was written
_dns() {
    local names="$1" raw="$2" rc=0; RESOLV_CONF="${T}/resolv.conf"; rm -f "${RESOLV_CONF}"
    timeout() { if [[ "$2" == getent ]]; then return "${names}"; fi; return "${raw}"; }
    ping() { return 1; }
    ensure_dns > /dev/null 2>&1 || rc=$?
    echo "${rc} $(head -1 "${RESOLV_CONF}" 2>/dev/null)"
}
assert_eq "names resolve, ping dropped: nothing to do" "0 " "$(_dns 0 1)"
assert_eq "names do not resolve, the network is up: nameservers" "0 nameserver 8.8.8.8" "$(_dns 1 0)"
assert_eq "no network: the installer goes on to say so" "0 " "$(_dns 1 1)"
assert_eq "resolv.conf cannot be written: the installer goes on" "0" \
    "$( ( set +e; timeout() { [[ "$2" == bash ]]; }; RESOLV_CONF="${T}/no/such/dir/resolv.conf"; set -e; ensure_dns ) >/dev/null 2>&1; echo $?)"
assert_eq "a dead first nameserver: there is time to ask the second" "yes" \
    "$( ( timeout() { [[ "$1" -gt 10 && "${RES_OPTIONS:-}" == *timeout:2* ]]; }; ensure_dns && [[ ! -s "${T}/none" ]] ) >/dev/null 2>&1 && echo yes || echo no)"

echo "=== The clock ==="
# _clock <what the program does> [the only program there is] — preflight in --non-interactive, where try ends the installation
_clock() {
    local tool="${2:-ntpdate}" bin="${T}/clock-bin"
    rm -rf "${bin}"; mkdir -p "${bin}"; : > "${T}/clock"
    printf '#!/bin/sh\n[ "$1" != --help ] || { echo "%s"; exit 1; }\necho "%s:$(printf " [%%s]" "$@")" >> "%s"\n%s\n' "${3:-}" "${tool}" "${T}/clock" "$1" > "${bin}/${tool}"; chmod +x "${bin}/${tool}"
    ( source "${LIB_DIR}/network.sh"; eval "$(sed -n '/^preflight_checks() {/,/^}/p' "${SCRIPT_DIR}/install.sh")"
      is_root() { :; }; is_efi() { :; }; ensure_dns() { :; }; has_network() { :; }; check_dependencies() { :; }; pgrep() { return 1; }
      command() { if [[ "$1" == -v && " ntpdate sntp chronyd ntpd " == *" $2 "* ]]; then [[ "$2" == "${tool}" ]]; else builtin command "$@"; fi; }
      PATH="${bin}:${PATH}"; NON_INTERACTIVE=1; CLOCK_TIMEOUT=1; preflight_checks; echo WENT-ON ) > "${T}/clock-said" 2>&1 || true
    echo "$(cat "${T}/clock") $(grep -o 'WENT-ON\|could not be set\|Clock set' "${T}/clock-said" | paste -sd' ' - || true)"
}
assert_eq "set, not from port 123, which many networks block" "ntpdate: [-u] [pool.ntp.org] Clock set WENT-ON" "$(_clock true)"
assert_eq "it cannot be set: said, but no reason to stop" "ntpdate: [-u] [pool.ntp.org] could not be set WENT-ON" "$(_clock false)"
assert_eq "…nor with ntpd" "ntpd: [-gq] could not be set WENT-ON" "$(_clock false ntpd)"
assert_eq "chrony waits for its server for ever: not here" "chronyd: [-q] [pool pool.ntp.org iburst] could not be set WENT-ON" "$(_clock "exec sleep 5" chronyd)"

echo "=== The Portage tree, when a server has a bad one ==="
# _sync <which --sync is good, 9 for none> [days since the snapshot was made, none for no tree] —
# what was asked for, and how it ended. In --non-interactive a command that fails in try ends
# the installation: that stands for the menu
_sync() {
    local bin="${T}/sync-bin" age="${2:-0}"
    export PORTAGE_TREE="${T}/tree"
    rm -rf "${bin}" "${PORTAGE_TREE}"; mkdir -p "${bin}" "${PORTAGE_TREE}/metadata"; : > "${T}/sync"
    if [[ "${age}" != none ]]; then echo "$(( $(date +%s) - age * 86400 )) some day" > "${PORTAGE_TREE}/metadata/timestamp.x"; fi
    printf '#!/bin/sh\necho webrsync >> "%s"\n' "${T}/sync" > "${bin}/emerge-webrsync"
    printf '#!/bin/sh\necho "$*" >> "%s"\n[ "$(grep -c ^--sync "%s")" -ge %s ]\n' "${T}/sync" "${T}/sync" "$1" > "${bin}/emerge"
    chmod +x "${bin}"/*
    ( source "${LIB_DIR}/portage.sh"; PATH="${bin}:${PATH}"; NON_INTERACTIVE=1; SYNC_WAIT=0; portage_sync; echo WENT-ON ) > "${T}/sync-said" 2>&1 || true
    echo "$(paste -sd' ' "${T}/sync") $(grep -oE 'WENT-ON|is from [0-9-]+|aborting' "${T}/sync-said" | paste -sd' ' - || true)"
}
assert_eq "the first server is good: asked once" "webrsync --sync WENT-ON" "$(_sync 1)"
assert_eq "the second one is" "webrsync --sync --sync WENT-ON" "$(_sync 2)"
assert_eq "none is, the snapshot is new: on with it, and its date is said" \
    "webrsync --sync --sync --sync is from $(date -d '2 days ago' +%F) WENT-ON" "$(_sync 9 2)"
# emerge-webrsync takes one of up to 40 days ago when the mirror has nothing newer
assert_eq "none is, the snapshot is old: the menu" "webrsync --sync --sync --sync --sync aborting" "$(_sync 9 20)"
assert_eq "none is, and no snapshot (skipped at the menu): the menu" "webrsync --sync --sync --sync --sync aborting" "$(_sync 9 none)"
assert_eq "a date in the future says nothing" "webrsync --sync --sync --sync --sync aborting" "$(_sync 9 -20)"
assert_eq "at the menu, a server that is good again is enough" "webrsync --sync --sync --sync --sync WENT-ON" "$(_sync 4 none)"

echo "=== NetworkManager without a desktop ==="
# USE=dbus is global only with a desktop. Without one emerge refused to build
# NetworkManager: it needs wpa_supplicant with dbus.
_nm() {
    ( export PORTAGE_CONFIGROOT="${T}/root" INIT_SYSTEM=systemd
      try() { shift; if [[ "$1" == emerge ]]; then echo "emerge with: $(cat "${T}"/root/etc/portage/package.use/* 2>/dev/null)"; fi; }
      source "${LIB_DIR}/network.sh"; install_network_manager 2>/dev/null )
}
assert_eq "the flag is there before emerge starts" "emerge with: net-wireless/wpa_supplicant dbus" "$(_nm)"
assert_eq "written once, also when the phase runs again" "emerge with: net-wireless/wpa_supplicant dbus" "$(_nm)"

echo "=== A computer the finished system would never start on (gentoo#11) ==="
# _efi <fw_platform_size, "none" = an old kernel, "bios"> — what the two checks say
_efi() {
    ( export EFI_SYSFS="${T}/efi"; rm -rf "${EFI_SYSFS}"
      if [[ "$1" != bios ]]; then mkdir -p "${EFI_SYSFS}"; fi
      if [[ "$1" =~ ^[0-9]+$ ]]; then echo "$1" > "${EFI_SYSFS}/fw_platform_size"; fi
      is_efi && printf efi || printf bios
      is_efi_32bit && echo " 32" || echo " ok" )
}
assert_eq "64-bit firmware" "efi ok" "$(_efi 64)"
assert_eq "32-bit firmware" "efi 32" "$(_efi 32)"
assert_eq "an old kernel without fw_platform_size is not a refusal" "efi ok" "$(_efi none)"
assert_eq "BIOS" "bios ok" "$(_efi bios)"

# _refuses <what is wrong> — preflight_checks of install.sh: the reason, or GOES ON
_refuses() {
    ( eval "$(sed -n '/^preflight_checks() {/,/^}/p' "${SCRIPT_DIR}/install.sh")"
      check_dependencies() { :; }; is_root() { :; }; is_supported_arch() { :; }; is_efi() { :; }; is_efi_32bit() { return 1; }
      ensure_dns() { echo "GOES ON"; exit 0; }
      eval "$1"; DRY_RUN=0 FORCE=1; preflight_checks 2>&1 | grep -oE 'GOES ON|32-bit UEFI|Only x86_64|UEFI boot mode required' ) || true
}
assert_eq "--install stops before the disk: 32-bit firmware" "32-bit UEFI" "$(_refuses 'is_efi_32bit() { return 0; }')"
assert_eq "…another architecture" "Only x86_64" "$(_refuses 'is_supported_arch() { return 1; }')"
assert_eq "…no UEFI" "UEFI boot mode required" "$(_refuses 'is_efi() { return 1; }')"
assert_eq "…and an ordinary computer goes on" "GOES ON" "$(_refuses ':')"

# _welcome <fw_platform_size> — exit code of the first screen and the title of its last window
_welcome() {
    ( export EFI_SYSFS="${T}/efi"; rm -rf "${EFI_SYSFS}"; mkdir -p "${EFI_SYSFS}"; echo "$1" > "${EFI_SYSFS}/fw_platform_size"
      FORCE=1 DIALOG_CMD=x
      dialog_msgbox() { echo "$1" > "${T}/window"; }; dialog_yesno() { echo "$1" > "${T}/window"; }
      is_root() { :; }; has_network() { :; }; is_supported_arch() { :; }
      source "${SCRIPT_DIR}/tui/welcome.sh"; rc=0; screen_welcome >/dev/null 2>&1 || rc=$?
      echo "${rc} $(cat "${T}/window")" )
}
assert_eq "the wizard: the first screen ends it, also with --force" "2 Unsupported firmware" "$(_welcome 32)"
assert_eq "…and lets a 64-bit one through" "0 Prerequisites — OK" "$(_welcome 64)"

echo "=== What the live medium has to have (gentoo#14) ==="
# _deps <programs that are missing> [settings] — exit code and what is named
_deps() {
    ( MISSING=" $1 "; FILESYSTEM=ext4 PARTITION_SCHEME=auto CHECKPOINT_DIR="${T}/none"; eval "${2:-}"
      command() { if [[ "$1" == -v ]]; then [[ "${MISSING}" != *" $2 "* ]]; else builtin command "$@"; fi; }
      rc=0; check_dependencies > "${T}/deps" 2>&1 || rc=$?; echo "${rc} $(sed -n 's/.*  - //p' "${T}/deps" | paste -sd, -)" )
}
assert_eq "all there" "0 " "$(_deps "")"
assert_eq "no dialog and no whiptail: gum comes with the installer and has just drawn the wizard" "0 " "$(_deps "dialog whiptail")"
assert_eq "no wget, but curl (Arch)" "0 " "$(_deps wget)"
assert_eq "neither" "1 wget or curl" "$(_deps "wget curl")"
assert_eq "XFS chosen and no mkfs.xfs: said before the disk is touched" "1 mkfs.xfs (XFS was chosen)" "$(_deps mkfs.xfs FILESYSTEM=xfs)"
assert_eq "…of no interest with ext4" "0 " "$(_deps mkfs.xfs)"
assert_eq "btrfs: also the program that makes the subvolumes" "1 mkfs.btrfs (btrfs was chosen),btrfs (btrfs was chosen)" "$(_deps "mkfs.btrfs btrfs" FILESYSTEM=btrfs)"
assert_eq "manual: the installer formats nothing" "0 " "$(_deps mkfs.xfs "FILESYSTEM=xfs PARTITION_SCHEME=manual")"
assert_eq "…but makes the subvolumes of a btrfs" "1 btrfs (btrfs was chosen)" "$(_deps "mkfs.btrfs btrfs" "FILESYSTEM=btrfs PARTITION_SCHEME=manual")"
assert_eq "no mkfs.ext4, and XFS chosen: of no interest" "0 " "$(_deps mkfs.ext4 FILESYSTEM=xfs)"
assert_eq "no mkfs.ext4 and nothing chosen: named once" "1 mkfs.ext4 (ext4 was chosen)" "$(_deps mkfs.ext4 "unset FILESYSTEM")"
assert_eq "--resume never formats, also when the checkpoint is lost" "0 " "$(_deps mkfs.xfs "FILESYSTEM=xfs _KEEP_DISK=1")"
mkdir -p "${T}/cp"; touch "${T}/cp/disks"
assert_eq "--resume after the disk was formatted: not needed any more" "0 " "$(_deps mkfs.xfs "FILESYSTEM=xfs CHECKPOINT_DIR='${T}/cp'")"

# _offered <programs that are missing> <FILESYSTEM before> — what is on the list, "*" is selected
_offered() {
    ( export TUI_DIR="${SCRIPT_DIR}/tui"; source "${TUI_DIR}/filesystem_select.sh"; MISSING=" $1 " FILESYSTEM="$2" PARTITION_SCHEME=auto
      command() { if [[ "$1" == -v ]]; then [[ "${MISSING}" != *" $2 "* ]]; else builtin command "$@"; fi; }
      dialog_radiolist() { shift; while [[ $# -gt 0 ]]; do echo "$1$([[ "$3" == on ]] && echo '*')"; shift 3; done > "${T}/list"; return 1; }
      dialog_msgbox() { echo "$2" > "${T}/box"; }; rm -f "${T}/box"
      screen_filesystem_select > /dev/null 2>&1 || true; paste -sd' ' "${T}/list" )
}
assert_eq "the wizard offers all three" "ext4* btrfs xfs" "$(_offered "" "")"
assert_eq "…only what can be made" "ext4* btrfs" "$(_offered mkfs.xfs ext4)"
assert_eq "…btrfs needs both programs" "ext4 xfs*" "$(_offered btrfs xfs)"
assert_eq "a preset asks for what cannot be made: ext4 is selected" "ext4* btrfs" "$(_offered mkfs.xfs xfs)"
assert_eq "none of them: stops with the reason, instead of going round" "1" "$(_offered "mkfs.ext4 mkfs.btrfs btrfs mkfs.xfs" "" >/dev/null 2>&1; grep -c 'mkfs.ext4' "${T}/box" 2>/dev/null || true)"
assert_eq "…and it is said why" "1" "$(_offered mkfs.xfs xfs >/dev/null; grep -c 'mkfs.xfs' "${T}/box" 2>/dev/null || true)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
