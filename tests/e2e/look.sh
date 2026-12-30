#!/usr/bin/env bash
# tests/e2e/look.sh — filesystems the power was cut from keep every byte when the installer
# looks at them (void#56)
#
# As root INSIDE a test machine with a live ISO, never on a computer with data: it makes
# files in /tmp, puts them on loop devices and freezes them for a moment. Taken from
# tests/e2e/guest.sh of the installer of Void.
set -Eeuo pipefail
shopt -s inherit_errexit
[[ $(id -u) -eq 0 ]] || { echo "only as root in a test machine" >&2; exit 2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T=$(mktemp -d)
export _GENTOO_INSTALLER=1 SCRIPT_DIR LIB_DIR="${SCRIPT_DIR}/lib" TUI_DIR="${SCRIPT_DIR}/tui" DATA_DIR="${SCRIPT_DIR}/data"
export LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" CONFIG_FILE="${T}/conf" CHECKPOINT_DIR="${T}/cp" MOUNTPOINT="${T}/target"
export DRY_RUN=0 NON_INTERACTIVE=1
: > "${LOG_FILE}"
for m in constants logging utils resume dialog config hardware disk bootloader; do source "${LIB_DIR}/${m}.sh"; done
source "${TUI_DIR}/disk_select.sh"

PASS=0 FAIL=0
# Only the partition under test: other disks of the machine have an answer of their own
unreadable() { if [[ " ${UNREADABLE_PARTITIONS:-} " == *" ${LOOP} "* ]]; then echo unreadable; fi; }
ok() { if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; PASS=$(( PASS + 1 )); else echo "  FAIL: $1 — expected '$2', got '$3'"; FAIL=$(( FAIL + 1 )); fi; }

# crashed <name> <fstype> <function> — a filesystem as it is after a power cut: made and
# filled by the function while mounted, and its file copied before it is unmounted.
# LOOP is the device with the copy.
crashed() {
    local img="${T}/$1.img" m="${T}/m"
    local -a make=(-qf) how=(-o loop)
    case "$2" in ext4) make=(-qF) ;; ntfs) make=(-QF); how+=(-t ntfs3) ;; esac
    mkdir -p "${m}"; rm -f "${img}" "${img}.live"; truncate -s 400M "${img}.live"
    "mkfs.$2" "${make[@]}" "${img}.live" >/dev/null 2>&1 || return 1
    mount "${how[@]}" "${img}.live" "${m}" || return 1
    "$3" "${m}"
    if [[ -n "${CLOSED:-}" ]]; then exec 7>&-; umount "${m}"; fi
    cp --sparse=always "${img}.live" "${img}"
    if [[ -z "${CLOSED:-}" ]]; then exec 7>&-; umount "${m}"; fi
    rm -f "${img}.live"
    LOOP=$(losetup -f --show "${img}"); udevadm settle
}
gone() { local l; for l in $(losetup -nO NAME,BACK-FILE | awk -v t="${T}/" 'index($2, t) { print $1 }'); do umount -A "${l}" 2>/dev/null || true; losetup -d "${l}"; done; rm -f "${T}"/*.img*; }
sum() { blockdev --flushbufs "$1"; cksum < "$1" | cut -d' ' -f1; }
# closed <name> <fstype> <function> — the same, unmounted as it should be
closed() { CLOSED=1 crashed "$@"; }
# Everything in its place, as in a system that is older than half a minute
_settle() { sync -f "$1"; if fsfreeze -f "$1" 2>/dev/null; then fsfreeze -u "$1"; fi; }
# Somebody else's system: written out, then more work that is still in the journal, and
# a file that is deleted but open
_debian() {
    mkdir -p "$1/etc" "$1/home" "$1/Windows/System32"; printf 'PRETTY_NAME="Debian of Jan"\n' > "$1/etc/os-release"
    head -c 3M /dev/urandom > "$1/open"; _settle "$1"
    exec 7< "$1/open"; rm "$1/open"
    # Windows that is hibernated, for ntfs-3g
    { printf hibr; head -c 1M /dev/zero; } > "$1/hiberfil.sys"
    local i; for i in 1 2 3 4 5; do echo "${i}" > "$1/home/${i}"; done; sync "$1/home/5"
}
_debian_void() { _debian "$1"; mkdir -p "$1${CHECKPOINT_DIR_SUFFIX}"; touch "$1${CHECKPOINT_DIR_SUFFIX}/"{disks,finalize}; _settle "$1"; echo x > "$1/home/6"; sync "$1/home/6"; }
# The disks phase as the installer does it, and the power is cut after the next one
_interrupted() {
    MOUNTPOINT="$1"; CHECKPOINT_DIR="${T}/cp" FILESYSTEM="${fs}"; rm -rf "${CHECKPOINT_DIR}"
    checkpoint_set preflight; checkpoint_migrate_to_target; checkpoint_set disks; checkpoint_set rootfs
} >/dev/null 2>&1
# …and some way into the next phase: the root directory and /tmp grow, and only the journal
# has all of it. The number makes every try a little different.
_later() {
    local i; _interrupted "$1"
    for (( i = 0; i < 20 + TRY * 7; i++ )); do mkdir -p "$1/new-directory-${i}/a"; echo x > "$1/tmp/file-${i}"; done
    sync -f "$1"; for (( i = 0; i < TRY * 3; i++ )); do rmdir "$1/new-directory-${i}/a" "$1/new-directory-${i}"; done; sync "$1/tmp/file-1"
}
# A system the installer was only started from: preflight, and no config of its own
_started_from() { _debian "$1"; mkdir -p "$1${CHECKPOINT_DIR_SUFFIX}"; touch "$1${CHECKPOINT_DIR_SUFFIX}/preflight"; _settle "$1"; echo x > "$1/home/6"; sync "$1/home/6"; }
_data() { btrfs -q subvolume create "$1/photos" >/dev/null; echo x > "$1/photos/1"; }
_in_rootfs() { btrfs -q subvolume create "$1/@rootfs" >/dev/null; _debian "$1/@rootfs"; }
# A system whose os-release only the journal knows
_upgraded() { mkdir -p "$1/etc" "$1/home"; echo x > "$1/home/1"; _settle "$1"; printf 'PRETTY_NAME="Debian of Jan"\n' > "$1/etc/os-release"; sync "$1/etc/os-release"; }
_names() { command ls "$1${CHECKPOINT_DIR_SUFFIX}" 2>/dev/null | paste -sd' ' - || true; }

look() {
    local fs before had
    declare -gA DETECTED_OSES=(); BITLOCKER_PARTITIONS=""
    for fs in ext4 xfs btrfs f2fs ntfs; do
        echo "=== ${fs} ==="
        if ! command -v "mkfs.${fs}" >/dev/null; then echo "  NOT TRIED: no mkfs.${fs} here"; continue; fi
        if ! crashed other "${fs}" _debian; then echo "  NOT TRIED: cannot make or mount it"; gone; continue; fi
        before=$(sum "${LOOP}"); DETECTED_OSES=()
        detect_installed_oses >/dev/null 2>&1 || true
        if [[ "${fs}" == ntfs ]]; then had="Windows (system)"; else had="Debian of Jan"; fi
        # A copy of a mounted NTFS is often damaged, and no driver takes it, whatever the way
        if [[ "${fs}" != ntfs ]]; then ok "the system on it is found" "${had}" "${DETECTED_OSES[${LOOP}]:-}"; fi
        with_installed_root "${LOOP}" "${fs}" _names >/dev/null || true
        [[ "${fs}" != btrfs ]] || disk_get_partition_used_mib "${LOOP}" btrfs >/dev/null
        ok "nothing was written to it" "${before}" "$(sum "${LOOP}")"
        ok "the device can be written to again" 0 "$(blockdev --getro "${LOOP}")"
        # Without this the line above proves nothing
        mount -o ro "${LOOP}" "${T}/m" 2>/dev/null && umount "${T}/m"
        echo "  a plain 'mount -o ro' $([[ "$(sum "${LOOP}")" == "${before}" ]] && echo 'changes nothing here' || echo 'does write to it')"
        gone; closed clean "${fs}" _debian; before=$(sum "${LOOP}"); DETECTED_OSES=()
        detect_installed_oses >/dev/null 2>&1 || true
        ok "shut down properly: found as well" "${had}" "${DETECTED_OSES[${LOOP}]:-}"
        ok "…and nothing was written" "${before}" "$(sum "${LOOP}")"
        if mount_untouched "${LOOP}" "${fs}" "${T}/m"; then
            echo "  driver: $(findmnt -nro FSTYPE "${T}/m")"
            ok "read-only while it is looked at" 1 "$(blockdev --getro "${LOOP}")"; release_untouched "${T}/m"
        fi
        # The live medium may have ntfs-3g or only the driver of the kernel
        if [[ "${fs}" == ntfs && -e /usr/bin/ntfs-3g ]]; then
            local h; for h in /usr/bin/mount.ntfs*; do mv "${h}" "${h}.away"; done
            DETECTED_OSES=(); detect_installed_oses >/dev/null 2>&1 || true
            ok "with the driver of the kernel: found as well" "${had}" "${DETECTED_OSES[${LOOP}]:-}"
            ok "…and nothing was written" "${before}" "$(sum "${LOOP}")"
            if mount_untouched "${LOOP}" "${fs}" "${T}/m"; then echo "  driver: $(findmnt -nro FSTYPE "${T}/m")"; release_untouched "${T}/m"; fi
            for h in /usr/bin/mount.ntfs*.away; do mv "${h}" "${h%.away}"; done
        fi
        gone
        [[ "${fs}" != ntfs ]] || continue
        crashed finished "${fs}" _debian_void; before=$(sum "${LOOP}")
        ok "a finished system of ours is not resumed" "$(printf '1 %s' "${before}")" "$(with_installed_root "${LOOP}" "${fs}" _is_resumable "" && echo 0 "$(sum "${LOOP}")" || echo 1 "$(sum "${LOOP}")")"
        gone
        crashed from "${fs}" _started_from; before=$(sum "${LOOP}")
        with_installed_root "${LOOP}" "${fs}" _names >/dev/null || true
        ok "nor one the installer was only started from; nothing is written to it" "${before}" "$(sum "${LOOP}")"
        gone; crashed upgraded "${fs}" _upgraded; before=$(sum "${LOOP}"); detect_installed_oses >/dev/null 2>&1 || true
        ok "a system only the journal knows of: found, or erasing it takes more than a yes" yes \
            "$([[ -n "${DETECTED_OSES[${LOOP}]:-}$(unreadable)" ]] && echo yes || echo no)"
        ok "…and nothing is written" "${before}" "$(sum "${LOOP}")"
        if [[ "${fs}" == btrfs ]]; then
            gone; closed data btrfs _data; before=$(sum "${LOOP}"); detect_installed_oses >/dev/null 2>&1 || true
            ok "a clean btrfs with data and no system: nothing to say" "[]" "[${DETECTED_OSES[${LOOP}]:-}$(unreadable)]"
            gone; crashed sub btrfs _in_rootfs; before=$(sum "${LOOP}"); detect_installed_oses >/dev/null 2>&1 || true
            ok "a system in a subvolume nobody has a list of" "Debian of Jan" "${DETECTED_OSES[${LOOP}]:-}"
            ok "…and nothing is written" "${before}" "$(sum "${LOOP}")"
        fi
        gone; crashed ours "${fs}" _interrupted
        ok "an installation of ours, seconds old, is found" "disks preflight rootfs" "$(with_installed_root "${LOOP}" "${fs}" _names)"
        ok "…and can be resumed" yes "$(with_installed_root "${LOOP}" "${fs}" _is_resumable "" && echo yes || echo no)"
        local TRY rc bad="" asked=0
        for TRY in 1 2 3 4 5 6; do _NEEDS_JOURNAL="";
            gone; crashed later "${fs}" _later; rc=0
            with_installed_root "${LOOP}" "${fs}" _is_resumable "" || rc=$?
            if [[ ${rc} -eq 32 && "${_NEEDS_JOURNAL}" == "${LOOP}" ]]; then asked=$(( asked + 1 )); elif [[ ${rc} -ne 0 ]]; then bad+=" ${TRY}:${rc}"; fi
        done
        ok "a phase later it is found, or said to need its journal: never 'nothing there' (void#57)" "" "${bad}"
        echo "  needed the journal: ${asked} of 6"
        gone
    done
    echo ""; echo "Passed: ${PASS}"; echo "Failed: ${FAIL}"; [[ ${FAIL} -eq 0 ]]
}

# _two_disks — A btrfs on two disks with a log that was not replayed. LOOPS has both.
_two_disks() {
    local m="${T}/m" a="${T}/two-a.img" b="${T}/two-b.img" i
    local -a live=(); LOOPS=()
    mkdir -p "${m}"; truncate -s 400M "${a}.live" "${b}.live"
    for i in "${a}" "${b}"; do live+=("$(losetup -f --show "${i}.live")"); done
    mkfs.btrfs -qf "${live[@]}"; udevadm settle; mount "${live[0]}" "${m}"
    _debian "${m}"
    cp --sparse=always "${a}.live" "${a}"; cp --sparse=always "${b}.live" "${b}"
    exec 7>&-; umount "${m}"; losetup -d "${live[0]}"; losetup -d "${live[1]}"; udevadm settle
    btrfs device scan --forget 2>/dev/null || true; rm -f "${a}.live" "${b}.live"
    for i in "${a}" "${b}"; do LOOPS+=("$(losetup -f --show "${i}")"); done
    udevadm settle; btrfs device scan >/dev/null
}
_sums() { echo "$(sum "${LOOPS[0]}") $(sum "${LOOPS[1]}")"; }
# As the os-prober of Gentoo does it (btrfs-subvolume-detection.patch)
_as_osprober() { mkdir -p "${T}/prober"; mount -t btrfs -U "$(blkid -s UUID -o value "${LOOPS[0]}")" "${T}/prober" 2>/dev/null || return 0
                 btrfs subvolume list "${T}/prober" >/dev/null 2>&1 || true; umount "${T}/prober"; }

# prober — While os-prober runs nobody else's btrfs can be written to
prober() {
    local before; echo "== os-prober and a btrfs on two disks"
    export _GRUB_DEFAULT_FILE="${T}/default-grub"; echo 'GRUB_DISABLE_OS_PROBER=false' > "${_GRUB_DEFAULT_FILE}"
    export ROOT_PARTITION="" ESP_PARTITION="" WINDOWS_ESP=""; declare -gA DETECTED_OSES=()
    _two_disks; before=$(_sums); _as_osprober
    ok "without the lock it does write, so this can tell" yes "$([[ "$(_sums)" != "${before}" ]] && echo yes || echo no)"
    gone; btrfs device scan --forget 2>/dev/null || true
    # Known as a system: mounted by us if that works. Not known: only locked.
    local known
    for known in yes no; do
        _two_disks; before=$(_sums); DETECTED_OSES=(); [[ "${known}" == no ]] || DETECTED_OSES=(["${LOOPS[0]}"]="Debian of Jan")
        _mount_other_oses_for_osprober >/dev/null 2>&1
        ok "known as a system: ${known}; both disks are locked" "1 1" "$(blockdev --getro "${LOOPS[0]}") $(blockdev --getro "${LOOPS[1]}")"
        echo "  mounted by us: $(findmnt -nro TARGET "${LOOPS[0]}" || echo no)"
        _as_osprober; _as_osprober
        ok "…os-prober stays on" "GRUB_DISABLE_OS_PROBER=false" "$(cat "${_GRUB_DEFAULT_FILE}")"
        _unmount_osprober_mounts
        ok "…both are given back" "0 0" "$(blockdev --getro "${LOOPS[0]}") $(blockdev --getro "${LOOPS[1]}")"
        ok "…and nothing was written to either" "${before}" "$(_sums)"
        gone; btrfs device scan --forget 2>/dev/null || true
    done
}

trap 'gone; rm -rf "${T}"' EXIT
prober
look
