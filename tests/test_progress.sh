#!/usr/bin/env bash
# tests/test_progress.sh — when the disk may be partitioned, and when never
#
# The real screen_progress. Only the steps that touch a disk are stubbed; each
# leaves a trace, so the assertions are about what would have happened, in order.
set -Eeuo pipefail
shopt -s inherit_errexit   # as in install.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

export _GENTOO_INSTALLER=1
export SCRIPT_DIR
export LIB_DIR="${SCRIPT_DIR}/lib" TUI_DIR="${SCRIPT_DIR}/tui" DATA_DIR="${SCRIPT_DIR}/data"
export LOG_FILE="${T}/test.log" SKIPPED_LOG="${T}/skipped.log" CONFIG_FILE="${T}/config.conf"
export CHECKPOINT_DIR="${T}/cp" MOUNTPOINT="${T}/mnt" DRY_RUN=0 NON_INTERACTIVE=0
: > "${LOG_FILE}"
for _m in constants logging utils resume dialog config hardware disk swap chroot hooks preset; do
    source "${LIB_DIR}/${_m}.sh"
done
source "${TUI_DIR}/progress.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then
        echo "  PASS: $1"; (( PASS++ )) || true
    else
        echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true
    fi
}
assert_contains() {
    if [[ "$3" == *"$2"* ]]; then
        echo "  PASS: $1"; (( PASS++ )) || true
    else
        echo "  FAIL: $1 — '$2' not in: ${3:0:300}"; (( FAIL++ )) || true
    fi
}

# The code checks [[ -b ]], so it takes a real device node. Nothing opens it:
# mounting and partitioning are stubbed.
R=$(lsblk -dnpo NAME 2>/dev/null | head -1) || true
if [[ ! -b "${R:-}" ]]; then
    echo "  FAIL: this test needs a machine with a block device"; exit 1
fi

# _go <mode> <checkpoints> <root in the config> <what mounting gives: root|other|nothing> <answer to "Resume?"> [VAR=value...]
_go() {
    (
        MODE="$1" ROOT_PARTITION="$3" ESP_PARTITION=/dev/x1 TARGET_DISK=/dev/x PARTITION_SCHEME=auto
        local gives="$4" answer="$5" c v
        RESUME_FOUND_PARTITION=""; if [[ "${MODE}" == resume ]]; then RESUME_FOUND_PARTITION="$3"; fi
        # LEFT: an earlier attempt in this session, still mounted from this device
        LEFT=""
        rm -rf "${T}/cp" "${MOUNTPOINT}"; mkdir -p "${T}/cp" "${MOUNTPOINT}"
        for c in $2; do touch "${T}/cp/${c}"; done
        : > "${T}/trace"
        shift 5; for v in "$@"; do printf -v "${v%%=*}" '%s' "${v#*=}"; done
        _t() { echo "$1" >> "${T}/trace"; }
        if [[ -n "${LEFT}" ]]; then
            mkdir -p "${MOUNTPOINT}${CHECKPOINT_DIR_SUFFIX}"
            for c in ${LEFT_CPS:-preflight disks stage3_extract}; do touch "${MOUNTPOINT}${CHECKPOINT_DIR_SUFFIX}/${c}"; done
        fi

        disk_execute_plan() {
            _t FORMAT; gives=root; ROOT_PARTITION="${R}"
            # The real one unmounts what was left there; this is where it goes
            if [[ -n "${LEFT}" ]]; then rm -rf "${T}/old"; mv "${MOUNTPOINT}" "${T}/old"; mkdir "${MOUNTPOINT}"; LEFT=""; fi
        }
        mount_filesystems() { local c; _t mount; for c in ${APPEARS:-}; do mkdir -p "${MOUNTPOINT}${CHECKPOINT_DIR_SUFFIX}"; touch "${MOUNTPOINT}${CHECKPOINT_DIR_SUFFIX}/${c}"; done; }
        lsblk() { case "$*" in "-nrpo NAME,FSTYPE "*) if [[ "${ON_DISK:-}" == broken ]]; then return 1; fi; echo "/dev/x"; echo "/dev/x2 ${ON_DISK:-ext4}" ;; "-nrpo NAME /dev/x2") echo /dev/x2 ;; "-nsrpo NAME,TYPE /dev/x"*) echo "/dev/x disk" ;; "-nsrpo NAME,TYPE"*) echo "/dev/y disk" ;; esac; }
        _mounted_root_device() {
            if [[ -n "${LEFT}" ]]; then echo "${LEFT}"; return 0; fi
            grep -q mount "${T}/trace" || return 0
            case "${gives}" in root) echo "${ROOT_PARTITION}" ;; other) echo /dev/other2 ;; esac
        }
        mountpoint() { [[ -n "$(_mounted_root_device)" ]]; }
        get_uuid() { echo "uuid-of-$1"; }
        # What lies on the disk while it is not mounted: ON_DISK its kind, HAS the checkpoints
        with_installed_root() { local c d="${T}/used"; [[ -z "${UNMOUNTABLE:-}" ]] || return 32; rm -rf "${d}"; mkdir -p "${d}${CHECKPOINT_DIR_SUFFIX}" "${d}/lost+found" "${d}/home"; touch "${d}/lost+found/x"
            if [[ -n "${LEFT}" ]]; then d="${MOUNTPOINT}"; fi
            for c in ${HAS:-}; do touch "${d}${CHECKPOINT_DIR_SUFFIX}/${c}"; done; [[ -z "${OS:-}" ]] || { mkdir -p "${d}/${OS%/*}"; ln -s /gone "${d}/${OS}"; }; "${@:3}" "${d}"; }
        dialog_inputbox() { echo "${TYPED:-}"; }
        journal_knows_more() { [[ -n "${DIRTY:-}" ]]; }; fstype_on() { echo "${2:-}"; }
        preflight_checks() { :; }
        stage3_download() { _t stage3; }; stage3_verify() { :; }; stage3_extract() { :; }
        generate_make_conf() { :; }; ensure_build_swap() { :; }; cleanup_build_swap() { :; }
        mount() { :; }; sleep() { :; }; stty() { :; }; dd() { :; }
        copy_dns_info() { :; }; copy_installer_to_chroot() { :; }; chroot_setup() { :; }
        chroot_teardown() { :; }; run_chroot_phase() { _t chroot; }
        dialog_infobox() { :; }; dialog_msgbox() { :; }
        dialog_yesno() { [[ "${answer}" == yes ]]; }
        screen_progress
    ) >/dev/null 2>"${T}/err" || echo "STOP" >> "${T}/trace"
    paste -sd' ' "${T}/trace"
}

echo "=== New installation ==="
assert_eq "partitions once, then the rest" "FORMAT mount stage3 chroot" "$(_go full "" "" root yes)"

echo "=== --resume never partitions (gentoo#24) ==="
# The first mount is for looking at the checkpoints, the second is the disks phase
assert_eq "the disks checkpoint is there" "mount mount stage3 chroot" "$(_go resume disks "${R}" root yes)"
assert_eq "it is missing, the installation is not" "mount mount stage3 chroot" "$(_go resume users "${R}" root yes)"
assert_eq "no checkpoint that would prove anything: still only mounts" "mount mount stage3 chroot" "$(_go resume preflight "${R}" root yes)"
assert_eq "the partition cannot be mounted: stop" "mount STOP" "$(_go resume "disks users" "${R}" nothing yes)"
assert_contains "…with a reason" "cannot be mounted" "$(cat "${T}/err")"
# Dropping them would run every phase again over a finished system
assert_eq "…and the checkpoints stay" "disks users" "$(command ls "${T}/cp" | paste -sd' ' -)"
assert_eq "something else is mounted there: stop" "mount STOP" "$(_go resume disks "${R}" other yes)"
assert_eq "no such partition: stop" "STOP" "$(_go resume disks /dev/none2 root yes)"
assert_eq "unattended: the same" "mount STOP" "$(_go resume disks "${R}" nothing yes NON_INTERACTIVE=1)"
assert_eq "answer No: stop, a new installation goes through the wizard" "mount STOP" "$(_go resume disks "${R}" root no)"
assert_contains "…with a reason" "Nothing was changed" "$(cat "${T}/err")"

echo "=== The next run in the same session ==="
_left() { command ls "${T}/old${CHECKPOINT_DIR_SUFFIX}" 2>/dev/null | paste -sd' ' -; }
assert_eq "stopped before partitioning: partitions" "FORMAT mount stage3 chroot" "$(_go install preflight "" root yes)"
# A copy left in /tmp says nothing about the disk chosen now
assert_eq "checkpoints of another disk in /tmp are not ours" "FORMAT mount stage3 chroot" "$(_go full "disks users" "" root yes)"
assert_eq "…nor on an existing partition" "FORMAT mount stage3 chroot" "$(_go full "disks users" "${R}" root yes)"

assert_eq "still mounted, the config names that root: goes on" "mount stage3 chroot" "$(_go install "" "${R}" root yes LEFT="${R}")"
assert_eq "…also when the disks checkpoint has gone missing" "mount stage3 chroot" \
    "$(LEFT_CPS="preflight stage3_extract" _go install "" "${R}" root yes LEFT="${R}")"
assert_eq "still mounted, the config does not name it: stop, not FORMAT" "STOP" "$(_go install "" "" root yes LEFT=/dev/x2)"
assert_contains "…and points to --resume" "install.sh --resume" "$(cat "${T}/err")"
# The wizard has just asked for ERASE on that disk; --install asks nothing at all, and SSH
# lost at the very end leaves a finished system mounted
assert_eq "a finished system mounted there is not progress: no question" "FORMAT mount stage3 chroot" \
    "$(LEFT_CPS="preflight disks finalize" _go full "" "" root yes LEFT=/dev/x2)"
assert_eq "--install over it, no ERASE typed: stop" "STOP" "$(LEFT_CPS="disks finalize" _go install "" "" root yes LEFT=/dev/x2)"
assert_contains "…with a reason" "holds a finished system" "$(cat "${T}/err")"
assert_eq "…also when the config names it, and nobody can be asked" "STOP" \
    "$(LEFT_CPS="preflight disks finalize" _go install "" "${R}" root yes LEFT="${R}" NON_INTERACTIVE=1 TYPED=ERASE)"
# At the end of an installation the target is unmounted before the last window, so this
# is how the disk looks after a lost connection
assert_eq "not mounted any more: the same" "STOP" "$(HAS="disks finalize" _go install "" "" root yes)"
assert_eq "…ERASE typed: goes on" "FORMAT mount stage3 chroot" "$(HAS="disks finalize" _go install "" "" root yes TYPED=ERASE)"
assert_eq "…unattended: stop, whatever is typed" "STOP" "$(HAS="disks finalize" _go install "" "" root yes TYPED=ERASE NON_INTERACTIVE=1)"
assert_eq "…the wizard has asked already" "FORMAT mount stage3 chroot" "$(HAS="disks finalize" _go full "" "" root yes)"
assert_eq "an interrupted one, or a system of somebody else: no question" "FORMAT mount stage3 chroot" "$(HAS="disks users" _go install "" "" root yes)"
assert_eq "a closed encrypted partition could hold one: asks too" "STOP" "$(ON_DISK=crypto_LUKS _go install "" "" root yes)"
assert_eq "the disk cannot be looked at: stop" "STOP" "$(ON_DISK=broken _go install "" "" root yes)"
assert_eq "a root that cannot be mounted could be one: asks too" "STOP" "$(UNMOUNTABLE=1 _go install "" "" root yes)"
assert_eq "…swap could not: no question" "FORMAT mount stage3 chroot" "$(UNMOUNTABLE=1 ON_DISK=swap _go install "" "" root yes)"
assert_eq "LVM that is not active: asks too" "STOP" "$(ON_DISK=LVM2_member UNMOUNTABLE=1 _go install "" "" root yes)"
assert_eq "dual-boot into free space would install a second one: asks too" "STOP" "$(HAS="disks finalize" _go install "" "" root yes PARTITION_SCHEME=dual-boot)"
assert_eq "…any other neighbour is why it is a dual boot" "FORMAT mount stage3 chroot" "$(ON_DISK=crypto_LUKS _go install "" "" root yes PARTITION_SCHEME=dual-boot)"
assert_eq "start fresh: partitions" "FORMAT mount stage3 chroot" "$(_go install "" "" root no LEFT=/dev/x2)"
# The manual scheme formats nothing, so all phases would go over the system that is there
# _used <scheme> — HAS: the checkpoints that lie on the root partition
_used() { _go install "" "${R}" root yes PARTITION_SCHEME="$1"; }
assert_eq "manual scheme, a finished system on the root partition: stop" "STOP" "$(HAS="disks finalize" _used manual)"
assert_contains "…with a reason" "format the partition" "$(cat "${T}/err")"
assert_eq "…an interrupted one: the same, --resume is for that" "STOP" "$(HAS="disks users" _used manual)"
assert_eq "…it cannot be read: that is not \"empty\", and mounting it would write to it" "STOP" "$(UNMOUNTABLE=1 _used manual)"
assert_contains "…with a reason" "cannot be looked into" "$(cat "${T}/err")"
assert_eq "…nothing is seen, but it was not shut down properly: stop before mounting it writes to it" "STOP" "$(DIRTY=1 HAS="" _used manual)"
assert_contains "…with a reason" "was not shut down properly" "$(cat "${T}/err")"
assert_eq "…a clean one: goes on" "FORMAT mount stage3 chroot" "$(HAS="" _used manual)"
assert_eq "…any other installed system: the same" "STOP" "$(OS=etc/os-release _used manual)"
assert_eq "…somebody's files: the same" "STOP" "$(OS=home/photos/1.jpg _used manual)"
assert_eq "…a system kept in snapshots (openSUSE): the same" "STOP" "$(OS=.snapshots/1/snapshot _used manual)"
assert_contains "…and it says what is there" "(.snapshots/1/snapshot)" "$(cat "${T}/err")"
assert_eq "…a @home that is kept on purpose: goes on" "FORMAT mount stage3 chroot" "$(OS=@home/jan/.bashrc BTRFS_SUBVOLUMES=@:/:@home:/home _used manual)"
assert_eq "…what Windows leaves on a disk just formatted: goes on" "FORMAT mount stage3 chroot" "$(OS="System Volume Information/WPSettings.dat" _used manual)"
assert_eq "…a /home that is mounted there already: goes on" "FORMAT mount stage3 chroot" \
    "$(printf '%s\n' "/dev/zz3 ${T}/used/home ext4 rw 0 0" > "${T}/mounts"; PROC_MOUNTS="${T}/mounts" OS=home/jan/.bashrc _used manual)"
assert_eq "hashes: every copy of the config, and nothing else" "code.sh" \
    "$( CHROOT_INSTALLER_DIR=/tmp/inst; d="${T}/hs"; mkdir -p "${d}/tmp/inst/sub"; for f in "${d}${CONFIG_ON_TARGET}" "${d}${CONFIG_ON_TARGET}.Ab12Cd" "${d}/tmp/inst/laptop.cfg" "${d}/tmp/inst/sub/x.conf"; do echo "ROOT_PASSWORD_HASH='x'" > "${f}"; done
        echo 'echo "${ROOT_PASSWORD_HASH}"' > "${d}/tmp/inst/code.sh"; remove_config_copies "${d}"; find "${d}" -type f | sed 's|.*/||' )"
assert_eq "…closed encrypted partition, seen only once it is open and mounted: stop" "FORMAT mount STOP" "$(APPEARS="disks finalize" _used manual)"
assert_eq "…'No' to resuming does not get around it" "STOP" "$(_go install "" "${R}" root no LEFT="${R}" PARTITION_SCHEME=manual)"
assert_eq "dual-boot onto that partition formats it: asks for ERASE" "STOP" "$(HAS="disks finalize" _used dual-boot)"
# Another disk is chosen now. Nobody asks about the old one and nothing on it is
# touched, so --resume can still find it.
assert_eq "left mounted from another disk: no question" "FORMAT mount stage3 chroot" "$(_go full "" "" root no LEFT=/dev/y2)"
assert_eq "…and its checkpoints stay" "disks preflight stage3_extract" "$(_left)"

echo "=== The end of an installation ==="
# system_finalize used to clear the checkpoints before the last one was written. A crash
# in between left a finished system that the next --install formats. It is not run here:
# it would work on this machine.
_code() { sed -n "/^$1()/,/^}/p" "$2" | grep -v '^ *#'; }
assert_eq "finishing clears neither the checkpoints nor the config" "0" \
    "$(_code system_finalize "${LIB_DIR}/system.sh" | grep -c 'checkpoint_clear\|CHECKPOINT_DIR\|installer.conf\|CONFIG_ON_TARGET' || true)"
assert_eq "the copies of the config with the hashes go after the last checkpoint" 'checkpoint_set "finalize"|remove_config_copies ""' \
    "$(_code _do_chroot_phases "${SCRIPT_DIR}/install.sh" | grep 'checkpoint_set "finalize"\|remove_config' | sed 's/^ *//' | paste -sd'|' -)"
# The menu of GRUB names the kernel, and Secure Boot signs it
assert_eq "another kernel type wanted: the boot menu is made again too" "disks users" \
    "$( CHECKPOINT_DIR="${T}/kt"; MOUNTPOINT="${T}/ktm"; mkdir -p "${CHECKPOINT_DIR}" "${MOUNTPOINT}/boot"; touch "${CHECKPOINT_DIR}"/{disks,users,bootloader,secureboot} "${MOUNTPOINT}/boot/kernel-1"
        echo dist-kernel > "${CHECKPOINT_DIR}/kernel"; KERNEL_TYPE=genkernel ROOT_PARTITION="${R}"; mountpoint() { :; }
        _validate_and_clean_checkpoints >/dev/null 2>&1; command ls "${CHECKPOINT_DIR}" | paste -sd' ' - )"

echo "=== What --resume will find on the disk ==="
_saved() {
    ( MOUNTPOINT="${T}/target"; mkdir -p "${MOUNTPOINT}/tmp"; CONFIG_FILE="${T}/my own.conf"
      ROOT_PARTITION=/dev/sda2 ESP_PARTITION=/dev/sda1 SWAP_PARTITION=/dev/sda3 SWAP_TYPE="$1" ESP_UUID=old SWAP_UUID=old
      mountpoint() { return 0; }; get_uuid() { echo "uuid-of-$1"; }
      _save_config_to_target ) 2>/dev/null
    grep -E "^(ROOT|ESP|SWAP)_UUID=" "${T}/target${CONFIG_ON_TARGET}" | paste -sd' ' -
}
assert_eq "UUIDs of the root, the ESP and swap, under the name --resume looks for" \
    "ROOT_UUID='uuid-of-/dev/sda2' ESP_UUID='uuid-of-/dev/sda1' SWAP_UUID='uuid-of-/dev/sda3'" "$(_saved partition)"
assert_eq "no swap partition: no UUID left from before" "ROOT_UUID='uuid-of-/dev/sda2' ESP_UUID='uuid-of-/dev/sda1' SWAP_UUID=''" "$(_saved zram)"
assert_eq "nothing left over from writing it" "gentoo-installer.conf" "$(command ls "${T}/target/tmp")"
# The only copy there is: a crash while writing must not leave half of it
( config_save "${T}/keep.conf"; sync() { return 0; }; mv() { exit 9; }; HOSTNAME=changed; config_save "${T}/keep.conf" ) >/dev/null 2>&1 || true
assert_eq "interrupted while saving: the previous file is whole" "0 1" \
    "$(grep -c "HOSTNAME='changed'" "${T}/keep.conf" || true) $(grep -c '^# Version' "${T}/keep.conf")"

echo "=== Hooks before the chroot (gentoo#15) ==="
# They stood in a function nobody called: a hook that saves the partition table was never run,
# and the disk was partitioned
mkdir -p "${T}/hooks"
for _h in {before,after}_{install,preflight,disks,stage3_download,stage3_extract,portage_preconfig,chroot}; do
    printf '#!/bin/sh\necho "%s" >> "%s/trace"\n' "${_h}" "${T}" > "${T}/hooks/${_h}.sh"; chmod +x "${T}/hooks/${_h}.sh"
done
_H="HOOKS_DIR=${T}/hooks"
assert_eq "each one in its place" \
    "before_install before_preflight after_preflight before_disks FORMAT mount after_disks before_stage3_download stage3 after_stage3_download before_stage3_extract after_stage3_extract before_portage_preconfig after_portage_preconfig before_chroot chroot after_chroot after_install" \
    "$(_go full "" "" root yes "${_H}")"
# What such a hook prepares a disk for does not happen: the installation is on it
assert_contains "--resume partitions nothing: no before_disks, and after_disks was still to come" \
    "after_preflight mount after_disks before_stage3_download" "$(_go resume users "${R}" root yes "${_H}")"
assert_eq "a finished phase: its hooks have run already" "0" "$(_go resume disks "${R}" root yes "${_H}" | grep -c '_disks' || true)"
assert_eq "a dry run runs none" "0" "$(_go full "" "" root yes "${_H}" DRY_RUN=1 | grep -c 'before_\|after_' || true)"
assert_eq "…it says which" "1" "$(grep -c 'Would run hook: before_disks' "${T}/err" "${LOG_FILE}" | cut -d: -f2 | sort -rn | head -1)"
printf '#!/bin/sh\nexit 3\n' > "${T}/hooks/before_install.sh"
assert_contains "one that fails does not stop the installation" "FORMAT mount" "$(_go full "" "" root yes "${_H}")"
# In a config file there is no "export", and a hook is a program of its own
printf '#!/bin/sh\necho "at ${MOUNTPOINT:-none} ${TARGET_DISK:-none} ${ROOT_PASSWORD_HASH:-no-hash}" >> "%s/trace"\n' "${T}" > "${T}/hooks/before_disks.sh"
assert_contains "it knows the settings and where the new system is, and no password hash" "at ${MOUNTPOINT} /dev/x no-hash" \
    "$(export -n MOUNTPOINT TARGET_DISK; export ROOT_PASSWORD_HASH='$6$secret'; _go full "" "" root yes "${_H}")"
assert_eq "…in the chroot that is /" "at /" "$( : > "${T}/trace"; ( HOOKS_DIR="${T}/hooks" _IN_CHROOT=1; maybe_exec before_disks ) >/dev/null 2>&1; cut -d' ' -f1,2 "${T}/trace" )"
# --install once more after a finished installation: the disk is still that of a whole system
printf '#!/bin/sh\necho WIPED >> "%s/trace"\n' "${T}" > "${T}/hooks/before_disks.sh"
assert_eq "not before somebody has typed ERASE" "0" "$(HAS="disks finalize" _go install "" "" root yes "${_H}" | grep -c WIPED || true)"
assert_eq "…typed: it runs, once" "1" "$(HAS="disks finalize" _go install "" "" root yes TYPED=ERASE "${_H}" | grep -o WIPED | wc -l)"
assert_eq "nothing in the installer stands where nobody calls it" "0" "$(grep -c 'run_pre_chroot' "${SCRIPT_DIR}"/{install.sh,CLAUDE.md,tui/progress.sh} | awk -F: '{ n += $2 } END { print n }')"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"

[[ ${FAIL} -eq 0 ]] && exit 0 || exit 1
