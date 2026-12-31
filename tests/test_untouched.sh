#!/usr/bin/env bash
# tests/test_untouched.sh — looking at somebody else's partitions writes nothing (void#56)
#
# "mount -o ro" replays the journal, so it writes. The commands are stubbed: mount notes
# whether the device was protected and which options it got. What the kernel makes of
# them is tried on real filesystems in a machine: tests/e2e/look.sh.
set -Eeuo pipefail
shopt -s inherit_errexit

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data"
export LOG_FILE="${T}/log" CHECKPOINT_DIR="${T}/cp" CONFIG_FILE="${T}/conf" MOUNTPOINT="${T}/mnt" TMPDIR="${T}"
export DRY_RUN=0 NON_INTERACTIVE=1
: > "${LOG_FILE}"
for _m in constants logging utils resume dialog config hardware disk bootloader; do source "${LIB_DIR}/${_m}.sh"; done

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

# --- Stubs: one device, its contents in ${T}/plain (seen without the journal) and
# ${T}/journal (seen after it has been replayed) ------------------------------
# IN_USE is a mounted device, DIRTY one whose journal the kernel would have to replay.
LOCKED=0 IN_USE="" BLOCKDEV_FAILS="" MOUNT_FAILS="" DIRTY="" BUSY=""
export SYSFS_ROOT="${T}/sys"
cat > "${T}/stubs.sh" <<'STUBS'
blockdev() {
    [[ -z "${BLOCKDEV_FAILS}" ]] || return 1
    case "$1" in --getro) echo "${LOCKED}" ;; --setro) echo 1 > "${T}/locked" ;; --setrw) echo 0 > "${T}/locked" ;; esac
}
findmnt() { if [[ "$*" == *"-S ${IN_USE:-none}" ]]; then if [[ "$*" == *OPTIONS* ]]; then echo "${IN_USE_HOW:-rw}"; else echo /home; fi; else return 1; fi; }
mount() {
    local where="${*: -1}" how=replayed
    if [[ "$(cat "${T}/locked")" == 1 || "${LOCKED}" == 1 ]]; then how=protected; fi
    echo "${how} ${*:1:$#-1}" >> "${T}/mounts"
    if [[ -n "${MOUNT_FAILS}" ]]; then return 32; fi
    if [[ -n "${DIRTY}" && "${how}" == protected && "$2" != *no* ]]; then return 32; fi
    if [[ -n "${NO_TOP:-}" && "$2" == *subvolid=5* ]]; then return 32; fi
    if [[ -n "${ONLY_TOP:-}" && "$2" != *subvolid=5* ]]; then cp -a "${ONLY_TOP}/." "${where}/"; return 0; fi
    if [[ "${how}" == protected ]]; then cp -a "${T}/plain/." "${where}/"; else cp -a "${T}/journal/." "${where}/"; fi
    if [[ -n "${DAMAGED:-}" ]]; then chmod 0 "${where}/${DAMAGED}"; fi
}
umount() {
    local d="${*: -1}"
    if [[ -n "${BUSY}" && "$1" != -l ]]; then return 32; fi
    echo "$(cat "${T}/locked")" > "${T}/locked-at-umount"
    if [[ "${d}" == "${T}"* || "${d}" == /tmp/os-detect-* || "${d}" == /tmp/esp-check-* ]]; then chmod -R u+rwx "${d}"; find "${d}" -mindepth 1 -delete; fi
}
STUBS
source "${T}/stubs.sh"
_fresh() {
    rm -rf "${T}/plain" "${T}/journal" "${T}/mounts"; mkdir -p "${T}/plain" "${T}/journal"; : > "${T}/mounts"
    echo 0 > "${T}/locked"; LOCKED=0 IN_USE="" BLOCKDEV_FAILS="" MOUNT_FAILS="" DIRTY="" BUSY=""
    rm -rf "${T:?}/sys" "${T}/locked-at-umount"; UNREADABLE_PARTITIONS=""
}
_mounts() { paste -sd'|' - < "${T}/mounts"; }
_look() { local rc=0; mkdir -p "${T}/look"; mount_untouched "$@" || rc=$?; [[ ${rc} -ne 0 ]] || cat "${T}/locked" > "${T}/while"; release_untouched "${T}/look" || true; return "${rc}"; }

echo "=== mount_untouched: the journal stays as it is, the device cannot be written to ==="
for _case in "ext4 noload" "ext3 noload" "xfs norecovery" "btrfs rescue=nologreplay"; do
    _fresh; _look /dev/x1 "${_case% *}" "${T}/look"
    assert_eq "${_case% *}" "protected -o ro,${_case#* } /dev/x1" "$(_mounts)"
    assert_eq "…read-only for as long as it is mounted, then given back" "1 0" "$(cat "${T}/locked-at-umount") $(cat "${T}/locked")"
done
_fresh; _look /dev/x1 btrfs "${T}/look" subvol=@
assert_eq "a subvolume" "protected -o ro,rescue=nologreplay,subvol=@ /dev/x1" "$(_mounts)"
_fresh; _look /dev/x1 ntfs "${T}/look"
assert_eq "a filesystem without such an option is at least protected" "protected -o ro /dev/x1" "$(_mounts)"
_fresh; MOUNT_FAILS=1; rc=0; _look /dev/x1 ext4 "${T}/look" || rc=$?
assert_eq "a mount that fails says so" 32 "${rc}"
assert_eq "…and gives the device back, too" 0 "$(cat "${T}/locked")"
_fresh; BLOCKDEV_FAILS=1; rc=0; _look /dev/x1 ext4 "${T}/look" || rc=$?
assert_eq "no protection, no mount" "1 " "${rc} $(_mounts)"
_fresh; LOCKED=1; echo untouched > "${T}/locked"; _look /dev/x1 ext4 "${T}/look"
assert_eq "a device that was read-only before stays so" untouched "$(cat "${T}/locked")"
_fresh; IN_USE=/dev/x1; _look /dev/x1 btrfs "${T}/look" subvol=@
assert_eq "in use by the live system: its writes are not stopped" "replayed -o ro,subvol=@ /dev/x1" "$(_mounts)"

# findmnt names one device of a btrfs only; the others are in sysfs while it is mounted
_fresh; mkdir -p "${T}/sys/fs/btrfs/u-u/devices"; touch "${T}/sys/fs/btrfs/u-u/devices/x2"; IN_USE=/dev/x1; _look /dev/x2 btrfs "${T}/look"
assert_eq "the second disk of a btrfs in use: the same" "replayed -o ro /dev/x2" "$(_mounts)"
_fresh; mkdir -p "${T}/sys/class/block/x3/holders"; touch "${T}/sys/class/block/x3/holders/dm-0"; _look /dev/x3 ext4 "${T}/look"
assert_eq "a partition with LUKS or LVM open on it: the same" "replayed -o ro /dev/x3" "$(_mounts)"
_fresh; BUSY=1; mkdir -p "${T}/look"; mount_untouched /dev/x1 ext4 "${T}/look"; rc=0; release_untouched "${T}/look" || rc=$?
assert_eq "busy: detached, given back, and the caller knows" "1 0" "${rc} $(cat "${T}/locked")"
# Stopped in the middle: what cleanup does, also for a look in a subshell
_fresh; UNTOUCHED_LIST="${T}/list"; : > "${UNTOUCHED_LIST}"; mkdir -p "${T}/look"; ( mount_untouched /dev/x1 ext4 "${T}/look" ); release_all_untouched
assert_eq "nothing was looked at: nothing is unmounted" "" "$( umount() { echo "umount $*"; }; UNTOUCHED_LIST="${T}/empty"; : > "${UNTOUCHED_LIST}"; release_all_untouched )"
assert_eq "Ctrl+C: cleanup gives it back" "0 gone" "$(cat "${T}/locked") $([[ -e "${UNTOUCHED_LIST}" ]] && echo there || echo gone)"
unset UNTOUCHED_LIST; mkdir -p "${T}/look"

echo "=== Looking for other systems ==="
declare -gA DETECTED_OSES=()
_fresh; mkdir -p "${T}/plain/etc"; echo 'PRETTY_NAME="Debian of Jan"' > "${T}/plain/etc/os-release"
_detect_linux_on_partition /dev/x1 ext4 ""
assert_eq "found" "Debian of Jan" "${DETECTED_OSES[/dev/x1]:-}"
assert_eq "…without writing to it" "protected -o ro,noload /dev/x1" "$(_mounts)"
_fresh; _detect_linux_on_partition /dev/x2 btrfs "subvolid=5"
assert_eq "btrfs, its top level: mounted once, a second disk of it would not be locked" "protected -o ro,rescue=nologreplay,subvolid=5 /dev/x2" "$(_mounts)"
assert_eq "…a superblock that cannot be read is no empty log" " /dev/x2" "${UNREADABLE_PARTITIONS}"
# log_root of the superblock
truncate -s 1M "${T}/btrfs.img"; _fresh; _detect_linux_on_partition "${T}/btrfs.img" btrfs ""
assert_eq "…no log: there is no system" "" "${UNREADABLE_PARTITIONS}"
printf '\001' | dd of="${T}/btrfs.img" bs=1 seek=$(( 65536 + 98 )) conv=notrunc status=none; _fresh; _detect_linux_on_partition "${T}/btrfs.img" btrfs ""
assert_eq "…a log: it may know of one" " ${T}/btrfs.img" "${UNREADABLE_PARTITIONS}"
_detect_linux_on_partition "${T}/btrfs.img" btrfs "subvolid=5"
assert_eq "…and it is named once, however often one looks" " ${T}/btrfs.img" "${UNREADABLE_PARTITIONS}"
_fresh; _detect_linux_on_partition /dev/x8 ext4 ""
assert_eq "ext4, nothing found: the kernel is asked, and does not replay" "protected -o ro,noload /dev/x8|protected -o ro /dev/x8" "$(_mounts)"
assert_eq "…it is clean: there is no system" "" "${UNREADABLE_PARTITIONS}"
_fresh; BUSY=1; _detect_linux_on_partition /dev/x8 ext4 ""
assert_eq "…still busy, so the kernel would not answer: unknown" " /dev/x8" "${UNREADABLE_PARTITIONS}"
_fresh; BUSY=1; mkdir -p "${T}/look"
assert_eq "…also when it gets busy only then" "1" "$(journal_is_empty /dev/x8 ext4 "${T}/look" && echo 0 || echo 1)"
_fresh; mkdir -p "${T}/plain/etc"; : > "${T}/plain/etc/os-release"; _detect_linux_on_partition /dev/x9 ext4 ""
assert_eq "os-release without a name is a system" "Unknown Linux distribution" "${DETECTED_OSES[/dev/x9]:-}"
assert_eq "…whose name _verify_grub_config does not find in the entry of Void itself" "0" \
    "$(grep -ci "$(awk '{ print $1 }' <<< "${DETECTED_OSES[/dev/x9]}")" <<< "menuentry 'Void GNU/Linux, with Linux 6.12' { linux /boot/vmlinuz }" || true)"
_fresh; DIRTY=1; _detect_linux_on_partition /dev/x5 xfs ""
assert_eq "not found, but the journal knows more" " /dev/x5" "${UNREADABLE_PARTITIONS}"
_fresh; MOUNT_FAILS=1; _detect_linux_on_partition /dev/x6 ext4 ""; _detect_ntfs_on_partition /dev/x7
assert_eq "cannot be mounted" " /dev/x6 /dev/x7" "${UNREADABLE_PARTITIONS}"
# btrfs: the system can be in any subvolume of the top level
truncate -s 0 "${T}/btrfs.img"; truncate -s 1M "${T}/btrfs.img"
lsblk() { echo "${T}/btrfs.img btrfs"; }; eval "$(declare -f detect_esp | sed '1s/detect_esp/_detect_esp/')"; detect_bitlocker() { :; }; detect_esp() { :; }; ESP_PARTITIONS=()
_scan() { detect_installed_oses >/dev/null 2>&1; echo "[${DETECTED_OSES[${T}/btrfs.img]:-}]${UNREADABLE_PARTITIONS}"; }
btrfs() { :; }    # the real one refuses: this is no btrfs
_fresh; mkdir -p "${T}/plain/photos" "${T}/plain/@home/jan"
assert_eq "a clean btrfs without a system: nothing to say" "[]" "$(_scan)"
_fresh; assert_eq "…an empty one as well" "[]" "$(_scan)"
_system() { mkdir -p "${T}/plain/$1/etc"; echo "PRETTY_NAME=\"$2\"" > "${T}/plain/$1/etc/os-release"; }
# A subvolume can lie deeper than one looks for directories
btrfs() { [[ "$1 $2" != "subvolume list" ]] || printf '%s\n' "ID 256 gen 9 top level 5 path @data" "ID 257 gen 9 top level 256 path a/b/c/d/my system"; }
_fresh; mkdir -p "${T}/plain/@data"; _system "a/b/c/d/my system" "Far away"
assert_eq "a system in a subvolume six directories down" "[Far away]" "$(_scan)"
_fresh; _system "a/b/c/d/my system" "Old copy"; _system @ "Here"
assert_eq "…not looked for when one was found: snapshots are subvolumes too" "[Here]" "$(_scan)"
btrfs() { [[ "$1 $2" != "subvolume list" ]]; }
_fresh; mkdir -p "${T}/plain/@data"
assert_eq "the list cannot be read: that is not the same as nothing there" "[Unreadable filesystem — contents unknown] ${T}/btrfs.img" "$(_scan)"
btrfs() { :; }
for _sub in @ root @rootfs "my system" systems/arch .hidden; do
    _fresh; mkdir -p "${T}/plain/@home"; _system "${_sub}" Somebody
    assert_eq "a system in '${_sub}'" "[Somebody]" "$(_scan)"
done
_fresh; _system @rootfs Somebody
assert_eq "mounted by default is another subvolume, without a system" "[Somebody]" "$(mkdir -p "${T}/empty-dir"; ONLY_TOP="${T}/empty-dir" _scan)"
_fresh; mkdir -p "${T}/plain/@/etc" "${T}/plain/@nix/store/abc-etc/etc" "${T}/plain/store/def-etc/etc" "${T}/plain/store/.links"; : > "${T}/plain/@/etc/NIXOS"
ln -s /etc/static/os-release "${T}/plain/@/etc/os-release"; echo 'PRETTY_NAME="Not a system"' | tee "${T}/plain/@nix/store/abc-etc/etc/os-release" > "${T}/plain/store/def-etc/etc/os-release"
assert_eq "NixOS by its name, and nothing out of its store" "[NixOS]" "$(_scan)"
_fresh; _system store "Somebody"; _system systems/store "Another"
assert_eq "a system in a subvolume that is only called store" "[Somebody (also Another)]" "$(_scan)"
_fresh; _system @ "Debian GNU/Linux 12"; _system old "Debian"
assert_eq "a name that is the beginning of another is a name" "[Debian GNU/Linux 12 (also Debian)]" "$(_scan)"
_fresh; _system a-backup "Debian of 2019"; _system root "Fedora"; _system zz "Fedora"
assert_eq "the usual place first, an old copy after it, and each name once" "[Fedora (also Debian of 2019)]" "$(_scan)"
# openSUSE starts from a snapshot far below the top level, only the first look sees it
mkdir -p "${T}/snapshot/etc"; echo 'PRETTY_NAME="openSUSE"' > "${T}/snapshot/etc/os-release"
_fresh; _system root "Fedora"
assert_eq "the one mounted by default and another next to it" "[openSUSE (also Fedora)]" "$(ONLY_TOP="${T}/snapshot" _scan)"
_fresh; mkdir -p "${T}/plain/@rootfs"
if [[ $(id -u) -ne 0 ]]; then
    assert_eq "…or something next to it that cannot be read: said, and once" "[openSUSE (and possibly others)]" "$(DAMAGED=@rootfs ONLY_TOP="${T}/snapshot" _scan)"
fi
_fresh; _system root "Fedora"
assert_eq "…or a second look that fails" "[openSUSE (and possibly others)]" "$(NO_TOP=1 ONLY_TOP="${T}/snapshot" _scan)"
_fresh; _system . "Debian of 2019"; _system root "Fedora"
assert_eq "one system at the top and one in a subvolume: both are named" "[Debian of 2019 (also Fedora)]" "$(_scan)"
_fresh; mkdir -p "${T}/plain/@/etc" "${T}/plain/@/usr/lib"; echo 'PRETTY_NAME="On the disk"' > "${T}/plain/@/usr/lib/os-release"; ln -s /usr/lib/os-release "${T}/plain/@/etc/os-release"
assert_eq "an absolute link means the disk, not the running system" "[On the disk]" "$(_scan)"
_fresh; mkdir -p "${T}/plain/@/etc" "${T}/plain/@/usr/lib"; echo 'PRETTY_NAME="On the disk"' > "${T}/plain/@/usr/lib/os-release"; ln -s ../usr/lib/os-release "${T}/plain/@/etc/os-release"
assert_eq "…and so does a relative one" "[On the disk]" "$(_scan)"
echo 'PRETTY_NAME="Outside"' > "${T}/outside"
_fresh; mkdir -p "${T}/plain/@/etc"; ln -s "../../../../../../../../..${T}/outside" "${T}/plain/@/etc/os-release"
assert_eq "…one that leads out of it is not followed" "[Unknown Linux distribution]" "$(_scan)"
_fresh; _system @ "$(printf 'Bad\033[2J\\n|name%.0s' {1..40})"
assert_eq "a name is text of a reasonable length" "80 no" "$(x=$(_scan); x="${x#[}"; x="${x%%]}"; echo "${#x} $([[ "${x}" == *[[:cntrl:]\\\|]* ]] && echo yes || echo no)")"
_fresh; _system @ $'Deb\302\233ian \305\202'; _two=$(_scan)
assert_eq "…without the control characters of two bytes, but with letters of two" $'[Deb?ian \305\202]' "${_two}"
_fresh; _system @ $'Deb\302\001\233ian'
assert_eq "…nor one that only taking out another would make" "[Deb?ian]" "$(LC_ALL=C _scan)"
_fresh; _system @ $'Deb\302\302\233\233ian'
assert_eq "…also of the same kind" "0" "$(LC_ALL=C _scan | LC_ALL=C grep -c $'\302[\200-\237]' || true)"
_fresh; mkdir -p "${T}/plain/@/etc"; mkfifo "${T}/plain/@/etc/os-release"
assert_eq "something else by that name is not read" "[Unknown Linux distribution]" "$(_scan)"
# The live system has it mounted, and another disk below that place
_fresh; _system @home/nothing/here X; rm -rf "${T}/plain/@home"; mkdir -p "${T}/busy/mnt/debian/etc"; echo 'PRETTY_NAME="On another disk"' > "${T}/busy/mnt/debian/etc/os-release"
assert_eq "what is mounted below it by somebody is not on it" "[]" "$( findmnt() { if [[ "$*" == *OPTIONS* ]]; then echo rw; else echo "${T}/busy"; fi; }; _scan )"
_fresh; mkdir -p "${T}/plain/@/etc"; ln -s /etc/static/os-release "${T}/plain/@/etc/os-release"
assert_eq "a link that leads nowhere from here (NixOS)" "[Unknown Linux distribution]" "$(_scan)"
if [[ $(id -u) -ne 0 ]]; then    # root reads everything
    _fresh; mkdir -p "${T}/plain/@rootfs/etc" "${T}/plain/@home"
    assert_eq "a subvolume nobody can read: may be a system" "[Unreadable filesystem — contents unknown] ${T}/btrfs.img" "$(DAMAGED=@rootfs _scan)"
    assert_eq "…nor its etc: the same" "[Unreadable filesystem — contents unknown] ${T}/btrfs.img" "$(DAMAGED=@rootfs/etc _scan)"
    assert_eq "…nothing damaged: nothing to say" "[]" "$(_scan)"
fi
_fresh; MOUNT_FAILS=1; assert_eq "one that cannot be mounted at all: named once" "[Unreadable filesystem — contents unknown] ${T}/btrfs.img" "$(_scan)"
printf '\001' | dd of="${T}/btrfs.img" bs=1 seek=$(( 65536 + 96 )) conv=notrunc status=none
_fresh; _system @rootfs Somebody
assert_eq "a log, and nothing at the first look, but a system at the second: that is what it is called" "[Somebody]" "$(ONLY_TOP="${T}/empty-dir" _scan | sed 's/\].*/]/')"
_fresh; _detect_linux_on_partition /dev/x10 f2fs ""
assert_eq "f2fs, nothing found: the kernel does not say what it skips, so nobody knows" " /dev/x10 protected -o ro,norecovery /dev/x10" "${UNREADABLE_PARTITIONS} $(_mounts)"
_fresh; IN_USE="${T}/btrfs.img"; assert_eq "in use by the live system: a log is nothing unusual" "[]" "$(_scan)"
_fresh; IN_USE="${T}/btrfs.img" IN_USE_HOW="ro,rescue=nologreplay"
assert_eq "the second disk of one in use: nobody knows how it is mounted" "1" "$( mkdir -p "${T}/sys/fs/btrfs/u/devices"; touch "${T}/sys/fs/btrfs/u/devices/x2"; _journal_replayed /dev/x2 && echo 0 || echo 1 )"
assert_eq "…unless it is mounted without the log" "[Unreadable filesystem — contents unknown] ${T}/btrfs.img" "$(_scan)"; unset IN_USE_HOW
unset -f lsblk; eval "$(declare -f _detect_esp | sed '1s/_detect_esp/detect_esp/')"
# detect_installed_oses has started a new list
UNREADABLE_PARTITIONS=" /dev/x6 /dev/x7"
# It counts as a system, like a container: dual-boot is offered, erasing it takes ERASE
lsblk() { echo "/dev/x6 ext4"; }; detect_bitlocker() { :; }; eval "$(declare -f detect_esp | sed '1s/detect_esp/_detect_esp/')"; detect_esp() { :; }
_fresh; MOUNT_FAILS=1; LINUX_DETECTED=0; detect_installed_oses >/dev/null 2>&1
assert_eq "the only other system is unreadable: there is one" "1 Unreadable filesystem — contents unknown yes" "${LINUX_DETECTED} ${DETECTED_OSES[/dev/x6]:-} $([[ "${DETECTED_OSES_SERIALIZED:-}" == */dev/x6=* ]] && echo yes)"
unset -f lsblk; eval "$(declare -f _detect_esp | sed '1s/_detect_esp/detect_esp/')"
assert_eq "…and it is not looked for in the menu of GRUB" yes "$(grep -q '"Unreadable filesystem"\*)' "${SCRIPT_DIR}/lib/bootloader.sh" && echo yes)"
_fresh; mkdir -p "${T}/plain/Windows/System32"; _detect_ntfs_on_partition /dev/x3
assert_eq "Windows, which may be hibernated" "protected -o ro /dev/x3 Windows (system)" "$(_mounts) ${DETECTED_OSES[/dev/x3]:-}"
lsblk() { echo "/dev/x4 c12a7328-f81f-11d2-ba4b-00a0c93ec93b"; }
_fresh; detect_esp >/dev/null 2>&1
assert_eq "the EFI partition: FAT and nothing else" "replayed -t vfat -o ro /dev/x4" "$(_mounts)"
unset -f lsblk

echo "=== The size of a btrfs that could be shrunk ==="
btrfs() { echo "Used: $(( 300 * 1024 * 1024 ))"; }
_fresh
assert_eq "asked without writing" 300 "$(disk_get_partition_used_mib /dev/x1 btrfs 2>/dev/null)"
assert_eq "…to it" "protected -o ro,rescue=nologreplay /dev/x1" "$(_mounts)"

echo "=== Systems mounted for os-prober ==="
# Never the disks or the settings of the machine this runs on
lsblk() { :; }; _GRUB_DEFAULT_FILE="${T}/default-grub"; echo 'GRUB_DISABLE_OS_PROBER=false' > "${_GRUB_DEFAULT_FILE}"
declare -gA DETECTED_OSES=([/dev/x1]="Debian of Jan") ; _OSPROBER_MOUNTS=()
mkdir() { if [[ "$*" == *"/mnt/osprober-"* ]]; then return 0; fi; command mkdir "$@"; }
rmdir() { if [[ "$*" == *"/mnt/osprober-"* ]]; then return 0; fi; command rmdir "$@"; }
blkid() { echo xfs; }
_fresh; MOUNT_FAILS=1; _mount_other_oses_for_osprober >/dev/null 2>&1
assert_eq "by the filesystem they have" "protected -o ro,norecovery /dev/x1" "$(_mounts)"
# With subvol= os-prober would write an entry that does not start, and it would count as found
blkid() { echo btrfs; }; _fresh; MOUNT_FAILS=1; _mount_other_oses_for_osprober >/dev/null 2>&1
assert_eq "a btrfs as it is mounted by default, and once more under the name from before Linux 5.9" "protected -o ro,rescue=nologreplay /dev/x1|protected -o ro,nologreplay /dev/x1" "$(_mounts)"
# "Try again" in _verify_grub_config: the second time it is mounted already
mount() { echo 1 > "${T}/is-mounted"; }; umount() { rm -f "${T}/is-mounted"; }; findmnt() { [[ -e "${T}/is-mounted" ]]; }; _device_in_use() { return 1; }
_fresh; _mount_other_oses_for_osprober >/dev/null 2>&1; _first=$(cat "${T}/locked"); _mount_other_oses_for_osprober >/dev/null 2>&1; _unmount_osprober_mounts
assert_eq "tried again, then unmounted: not left mounted or read-only" "1 0 gone" "${_first} $(cat "${T}/locked") $([[ -e "${T}/is-mounted" ]] && echo mounted || echo gone)"
# The os-prober of Gentoo mounts every btrfs for writing
lsblk() { printf '%s\n' '/dev/x1 xfs' '/dev/data btrfs' '/dev/mine btrfs' '/dev/used btrfs'; }; ROOT_PARTITION=/dev/mine; same_device() { [[ "$1" == "$2" ]]; }
_device_in_use() { [[ "$1" == /dev/used ]]; }; blockdev() { [[ "$1" != --getro ]] && echo "$1 $2" >> "${T}/lock-log" || echo 0; }; : > "${T}/lock-log"; _saved="$(declare -p DETECTED_OSES)"; DETECTED_OSES=()
_mount_other_oses_for_osprober >/dev/null 2>&1; echo mkconfig >> "${T}/lock-log"; _unmount_osprober_mounts
assert_eq "no btrfs of somebody else can be written to meanwhile, also one with data only" "--setro /dev/data|mkconfig|--setrw /dev/data" "$(paste -sd'|' - < "${T}/lock-log")"
# With a system on it: mounted first, so that cleanup knows the directory after Ctrl+C
DETECTED_OSES=([/dev/data]=Fedora); echo 0 > "${T}/ro"; : > "${T}/lock-log"; UNTOUCHED_LIST="${T}/list2"; : > "${UNTOUCHED_LIST}"
blockdev() { case "$1" in --getro) cat "${T}/ro" ;; --setro) echo 1 > "${T}/ro" ;; --setrw) echo 0 > "${T}/ro" ;; esac; }
blkid() { echo btrfs; }; mount() { :; }; umount() { echo "umount $1" >> "${T}/lock-log"; }; findmnt() { return 1; }
_mount_other_oses_for_osprober >/dev/null 2>&1; _during=$(cat "${T}/ro"); release_all_untouched
assert_eq "…and what Ctrl+C leaves is unmounted and given back" "1 umount /mnt/osprober-data 0" "${_during} $(grep osprober-data "${T}/lock-log") $(cat "${T}/ro")"
unset UNTOUCHED_LIST
# Two disks of one btrfs: once the first is mounted, sysfs calls the second one used
: > "${T}/lock-log"; rm -f "${T}/is-mounted"; lsblk() { printf '%s\n' '/dev/data btrfs' '/dev/data2 btrfs'; }; mount() { : > "${T}/is-mounted"; }; umount() { rm -f "${T}/is-mounted"; }
_device_in_use() { [[ "$1" == /dev/data2 && -e "${T}/is-mounted" ]]; }; blockdev() { if [[ "$1" == --getro ]]; then echo 0; else echo "$1 $2" >> "${T}/lock-log"; fi; }
_mount_other_oses_for_osprober >/dev/null 2>&1
assert_eq "the second disk of a btrfs we have mounted is locked as well" "1" "$(grep -c '^--setro /dev/data2$' "${T}/lock-log" || true)"; _unmount_osprober_mounts
assert_eq "…and given back" "1" "$(grep -c '^--setrw /dev/data2$' "${T}/lock-log" || true)"; _device_in_use() { [[ "$1" == /dev/used ]]; }
# No lock, no os-prober
_GRUB_DEFAULT_FILE="${T}/default-grub"; DETECTED_OSES=()
_prober() { echo 'GRUB_DISABLE_OS_PROBER=false' > "${_GRUB_DEFAULT_FILE}"; ( eval "$1"; _mount_other_oses_for_osprober ) >/dev/null 2>&1; cut -d= -f2 "${_GRUB_DEFAULT_FILE}"; }
assert_eq "what cannot be locked: os-prober does not run" "false true true true" "$(_prober '') $(_prober 'blockdev() { [[ "$1" == --getro ]] && echo 0; }') $(_prober 'blockdev() { return 1; }') $(_prober 'lsblk() { return 1; }')"
# …for this run only: the next try and the finished system look again
_again() { echo 'GRUB_DISABLE_OS_PROBER=false' > "${_GRUB_DEFAULT_FILE}"; ( blockdev() { return 1; }; _mount_other_oses_for_osprober; eval "$1"; cut -d= -f2 "${_GRUB_DEFAULT_FILE}" >&3 ) 3>&1 >/dev/null 2>&1; }
assert_eq "…but afterwards it does, and so does the next try" "false false true" \
    "$(_again _unmount_osprober_mounts) $(_again 'blockdev() { if [[ "$1" == --getro ]]; then echo 0; fi; }; _mount_other_oses_for_osprober') $(_again _mount_other_oses_for_osprober)"
eval "${_saved/declare -A/declare -gA}"; lsblk() { :; }; source "${T}/stubs.sh"; _device_in_use() { return 1; }; ROOT_PARTITION=""
mount() { echo 1 > "${T}/is-mounted"; }; umount() { rm -f "${T}/is-mounted"; }; findmnt() { [[ -e "${T}/is-mounted" ]]; }
assert_eq "the chroot phase knows that nobody answers, and is not made strict by it" "1 0" \
    "$( { sed -n '/^run_chroot_phase()/,/^}/p' "${SCRIPT_DIR}/install.sh"; echo 'chroot_exec() { echo "${_NOBODY_ANSWERS} $(printenv _NOBODY_ANSWERS) $*"; }; CHROOT_INSTALLER_DIR=/x CONFIG_FILE=/c NON_INTERACTIVE=1 _IN_CHROOT=0; run_chroot_phase'; } | bash | awk '{ print $2, ($0 ~ /non-interactive/) }')"
_menu() { ( NON_INTERACTIVE=0; _GRUB_CFG_FILE="${T}/grub.cfg"; echo "menuentry Gentoo" > "${_GRUB_CFG_FILE}"; DETECTED_OSES=([/dev/x1]="Fedora"); get_uuid() { :; }; DIALOG_CMD=true; dialog_menu() { echo asked >> "${T}/asked"; echo continue; }
            : > "${T}/asked"; eval "$1"; _verify_grub_config >/dev/null 2>&1; wc -l < "${T}/asked" ); }
assert_eq "…so a missing entry does not wait for an answer" "1 0" "$(_menu '') $(_menu '_NOBODY_ANSWERS=1')"
blkid() { return 2; }; _fresh; _mount_other_oses_for_osprober >/dev/null 2>&1
assert_eq "a filesystem nobody can name is not mounted" "0 gone" "${#_OSPROBER_MOUNTS[@]} $([[ -e "${T}/is-mounted" ]] && echo mounted || echo gone)"
assert_eq "unattended: a missing entry is a warning, not a menu nobody answers" "1" \
    "$(sed -n '/^_verify_grub_config()/,/^}/p' "${LIB_DIR}/bootloader.sh" | grep -B3 'Interactive recovery menu' | grep -c 'NON_INTERACTIVE:-0}" != "1" .*|| return 0')"
unset -f mount umount findmnt _device_in_use; source "${T}/stubs.sh"; source "${LIB_DIR}/utils.sh"
unset -f mkdir rmdir blkid

unset -f lsblk
echo "=== Is there an installation of ours? ==="
# with_installed_root gives the directory as the last argument
_seen() { command ls -A "$1${CHECKPOINT_DIR_SUFFIX}" 2>/dev/null | paste -sd' ' - || true; }
_cp() { command mkdir -p "$1${CHECKPOINT_DIR_SUFFIX}"; local f; for f in "${@:2}"; do : > "$1${CHECKPOINT_DIR_SUFFIX}/${f}"; done; }
_fresh; assert_eq "somebody else's system" "" "$(with_installed_root /dev/x1 ext4 _seen)"
assert_eq "…is mounted once, untouched" "protected -o ro,noload /dev/x1" "$(_mounts)"
_fresh; _cp "${T}/plain" disks; _cp "${T}/journal" disks rootfs
assert_eq "an interrupted one: with what only the journal knows" "disks rootfs" "$(with_installed_root /dev/x1 ext4 _seen)"
assert_eq "…after an untouched look" "protected -o ro,noload /dev/x1|replayed -o ro /dev/x1" "$(_mounts)"
# --install asks for ERASE over a finished system. With the power cut at the very end, only the
# journal knows that it is one.
_found() { ( source "${SCRIPT_DIR}/tui/progress.sh"; PARTITION_SCHEME=auto TARGET_DISK=/dev/x; lsblk() { echo "/dev/x1 ext4"; }; _finished_systems ); }
_fresh; _cp "${T}/plain" disks; _cp "${T}/journal" disks finalize
assert_eq "finished according to the journal only: --install sees it" "/dev/x1: a finished system" "$(_found)"
_fresh; _cp "${T}/plain" disks finalize
assert_eq "…a finished one it sees without touching it" "/dev/x1: a finished system protected -o ro,noload /dev/x1" "$(_found) $(_mounts)"
_fresh; _cp "${T}/plain" disks; with_installed_root /dev/x1 btrfs _seen >/dev/null
assert_eq "…on btrfs both times in @" "protected -o ro,rescue=nologreplay,subvol=@ /dev/x1|replayed -o ro,subvol=@ /dev/x1" "$(_mounts)"
for _done in finalize chroot; do
    _fresh; _cp "${T}/plain" disks "${_done}"; with_installed_root /dev/x1 ext4 _seen >/dev/null
    assert_eq "a finished one (${_done}) may be hibernated: untouched" "protected -o ro,noload /dev/x1" "$(_mounts)"
done

# The installer was started from that system and stopped early, or --resume left a copy there
_fresh; _cp "${T}/plain" preflight; with_installed_root /dev/x1 ext4 _seen >/dev/null
assert_eq "only preflight: the system the installer was started from, untouched" "protected -o ro,noload /dev/x1" "$(_mounts)"
_fresh; _cp "${T}/plain" disks; echo "ROOT_UUID='other'" > "${T}/plain${CONFIG_ON_TARGET}"; get_uuid() { echo mine; }; with_installed_root /dev/x1 ext4 _seen >/dev/null
assert_eq "the config of another filesystem: untouched" "protected -o ro,noload /dev/x1" "$(_mounts)"
_fresh; _cp "${T}/plain" disks; BUSY=1; rc=0; with_installed_root /dev/x1 ext4 _seen >/dev/null || rc=$?
assert_eq "still busy after the first look: not mounted again, and not left mounted" "32 0 protected -o ro,noload /dev/x1" "${rc} $(cat "${T}/locked") $(_mounts)"

echo "=== The checkpoints are put in their place, where --resume sees them without the journal ==="
fsfreeze() { echo "$1 ${2/#${MOUNTPOINT}/TARGET}" >> "${T}/freeze"; [[ "$1" != -f || -z "${NO_FREEZE:-}" ]]; }
sync() { echo "sync" >> "${T}/freeze"; }
mountpoint() { [[ "${NOT_MOUNTED:-}" != 1 ]]; }
# The filesystem that is mounted counts, not the one in the config
_settle() { : > "${T}/freeze"; ( DRY_RUN=0; FILESYSTEM=ext4; CHECKPOINT_DIR="${MOUNTPOINT}/cp"; mkdir -p "${CHECKPOINT_DIR}"; eval "findmnt() { echo $1; }"; eval "${2:-}"; checkpoint_settle ) >/dev/null 2>&1; paste -sd'|' - < "${T}/freeze"; }
assert_eq "xfs" "sync|-f TARGET|-u TARGET" "$(_settle xfs)"
assert_eq "ext4" "sync" "$(_settle ext4)"
assert_eq "btrfs" "sync" "$(_settle btrfs)"
assert_eq "what was not frozen is not thawed" "sync|-f TARGET" "$(_settle xfs NO_FREEZE=1)"
# fsfreeze takes any directory: it would stop the disk of the running system
assert_eq "a dry run freezes nothing" "" "$(_settle xfs DRY_RUN=1)"
assert_eq "checkpoints still in /tmp: what is mounted there can be the disk of an earlier run" "sync" "$(_settle xfs 'CHECKPOINT_DIR=${T}/cp')"
assert_eq "nor does a target that is not mounted" "sync" "$(_settle xfs NOT_MOUNTED=1)"
assert_eq "a live system without findmnt: what the config says" "sync|-f TARGET|-u TARGET" "$(_settle "" 'FILESYSTEM=xfs; findmnt() { return 127; }')"
assert_eq "in the chroot the target is /" "sync|-f /|-u /" "$(_settle xfs '_IN_CHROOT=1 CHECKPOINT_DIR="${CHECKPOINT_DIR_SUFFIX}"')"
unset -f fsfreeze sync mountpoint
assert_eq "…after every checkpoint: the directory with them has just changed" "1" "$(sed -n '/^checkpoint_set()/,/^}/p' "${LIB_DIR}/utils.sh" | sed -n '/^ *touch /,$p' | grep -c '^    checkpoint_settle$')"

echo "=== Ctrl+C while a partition of somebody else is looked at ==="
# In a subshell, as most looks are. The partition must not stay read-only.
export OUT="${T}/look-log"
{ sed '$d' "${SCRIPT_DIR}/install.sh" | sed "s|^SCRIPT_DIR=.*|SCRIPT_DIR='${SCRIPT_DIR}'|"; cat <<'LOOK'
findmnt() { return 1; }; blockdev() { echo "$*" >> "${OUT}"; [[ "$1" != --getro ]] || echo 0; }; umount() { echo "umount $1" >> "${OUT}"; }
mount() { kill -INT $$; sleep 1; }; mkdir "${OUT}.dir"; x=$(mount_untouched /dev/x1 ext4 "${OUT}.dir"); echo NOT-STOPPED
LOOK
} > "${T}/install-under-test.sh"
mkdir -p "${T}/tmp"
out=$( unset UNTOUCHED_LIST; unset -f blockdev findmnt mount umount; TMPDIR="${T}/tmp" bash "${T}/install-under-test.sh" 2>&1 < /dev/null || true )
assert_eq "cleanup unmounts it and gives it back" "--getro /dev/x1|--setro /dev/x1|umount ${OUT}.dir|--setrw /dev/x1" "$(paste -sd'|' - < "${OUT}")"
assert_eq "…and leaves nothing behind" "" "$(find "${T}/tmp" -name '*-untouched.*'; find "${T}" -name look-log.dir; grep -o NOT-STOPPED <<< "${out}" || true)"

echo "=== A small live system ==="
# In a shell of its own: the tools are missing or answer differently there
_small() { bash -c 'set -euo pipefail; export '"$(sed -n 's/^export \(_[A-Z]*_INSTALLER=1\).*/\1/p' "${BASH_SOURCE[0]}" | head -1)"' LIB_DIR="$1" LOG_FILE=/dev/null; source "$1/constants.sh"; source "$1/logging.sh"; source "$1/utils.sh"; eval "$2"' _ "${LIB_DIR}" "$1" 2>/dev/null; }
ln -sf /dev/null "${T}/mounted"; printf '%s\n' "/dev/null /mnt/x ext4 rw 0 0" > "${T}/mounts"
assert_eq "no findmnt: a mounted partition is still in use, and is not made read-only under its user" "used free" \
    "$(_small "findmnt() { return 127; }; command() { [[ \"\$2\" != findmnt ]] && builtin command \"\$@\"; }; PROC_MOUNTS='${T}/mounts'; for d in '${T}/mounted' /dev/zero; do if _device_in_use \"\$d\"; then echo used; else echo free; fi; done" | paste -sd' ' -)"
assert_eq "blkid of busybox prints a whole line: not the name of a filesystem" "ext4 xfs" \
    "$(_small "blkid() { echo '/dev/x1: UUID=\"1\" TYPE=\"ext4\"'; }; fstype_on /dev/x1 ext4; blkid() { echo xfs; }; fstype_on /dev/x1 ext4" | paste -sd' ' -)"
assert_eq "what the journal can hide: a dirty one yes, a clean one no, one in use no" "yes no no" \
    "$(_small "_device_in_use() { [[ \"\$1\" == used ]]; }; journal_is_empty() { [[ \"\$1\" == clean ]]; }; for d in dirty clean used; do if journal_knows_more \"\$d\" ext4; then echo yes; else echo no; fi; done" | paste -sd' ' -)"

echo ""; echo "Passed: ${PASS}"; echo "Failed: ${FAIL}"; [[ ${FAIL} -eq 0 ]]
