#!/usr/bin/env bash
# tests/e2e/os-prober.sh — the os-prober of Gentoo next to systems on btrfs (void#56)
#
#   os-prober.sh build <empty directory>   anywhere, with network: os-prober 1.85 with the
#                                          patches of Gentoo, as its ebuild installs it
#   os-prober.sh run <that directory>      as root INSIDE a test machine, never on a computer
#                                          with data: it ERASES /dev/sda, which has to be empty
#
# Three partitions: a system that was shut down, one that was cut off (a hibernated one looks
# the same), and data with a system that keeps its entries in /boot/loader/entries, as Fedora
# does. Then os-prober without the lock of the installer, and with it.
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0 FAIL=0
ok() { if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; PASS=$(( PASS + 1 )); else echo "  FAIL: $1 — expected '$2', got '$3'"; FAIL=$(( FAIL + 1 )); fi; }

build() {
    local gentoo=https://raw.githubusercontent.com/gentoo/gentoo/master/sys-boot/os-prober d x name
    cd "$1"; [[ -z "$(find . -mindepth 1 | head -1)" ]] || { echo "$1 is not empty" >&2; exit 2; }
    curl -sfL -o ebuild "${gentoo}/os-prober-1.85.ebuild"
    curl -sfL -o src.tar.xz https://deb.debian.org/debian/pool/main/o/os-prober/os-prober_1.85.tar.xz
    mkdir src tree; tar -C src --strip-components=1 -xf src.tar.xz
    while read -r name; do
        curl -sfL -o "${name}" "${gentoo}/files/${name}"
        patch -d src -p1 -f --no-backup-if-mismatch < "${name}" >/dev/null
    done < <(sed -n 's|.*/${PN}-\(.*\.patch\)$|os-prober-\1|p' ebuild)
    mkdir -p tree/usr/{bin,share/os-prober} tree/var/lib/os-prober
    install -m755 src/os-prober src/linux-boot-prober tree/usr/bin/; install -m644 src/common.sh tree/usr/share/os-prober/
    for d in os-probes{,/mounted,/init} linux-boot-probes{,/mounted}; do
        mkdir -p "tree/usr/lib/${d}"
        for x in src/"${d}"/common/* src/"${d}"/x86/*; do if [[ -f "${x}" ]]; then install -m755 "${x}" "tree/usr/lib/${d}/"; fi; done
        if [[ -d "src/${d}/x86/efi" ]]; then mkdir -p "tree/usr/lib/${d}/efi"; install -m755 src/"${d}"/x86/efi/* "tree/usr/lib/${d}/efi/"; fi
    done
    # newns is a C program that does just this: whatever the scripts leave mounted is gone
    # when they end. Without it the second look trips over the first.
    mkdir -p tree/usr/lib/os-prober
    printf '#!/bin/sh\nOS_PROBER_NEWNS=1 exec unshare --mount --propagation unchanged "$@"\n' > tree/usr/lib/os-prober/newns
    chmod 755 tree/usr/lib/os-prober/newns
    echo "tree with $(find tree -type f | wc -l) files, $(find . -maxdepth 1 -name '*.patch' | wc -l) patches"
}

# _system <directory> <name> [bls] — enough for os-prober and linux-boot-prober
_system() {
    local sub="${1##*/}"
    mkdir -p "$1"/{etc,lib64,boot/grub}; touch "$1/lib64/ld-linux-x86-64.so.2"
    printf 'NAME="%s"\nPRETTY_NAME="%s 45"\n' "$2" "$2" > "$1/etc/os-release"
    echo k > "$1/boot/vmlinuz-6.9"; echo i > "$1/boot/initrd.img-6.9"; echo "UUID=x / btrfs subvol=${sub} 0 0" > "$1/etc/fstab"
    printf "menuentry '%s' --class os {\n\tlinux\t/%s/boot/vmlinuz-6.9 root=UUID=x rootflags=subvol=%s\n\tinitrd\t/%s/boot/initrd.img-6.9\n}\n" \
        "$2" "${sub}" "${sub}" "${sub}" > "$1/boot/grub/grub.cfg"
    if [[ "${3:-}" == bls ]]; then
        mkdir -p "$1/boot/loader/entries"; printf 'insmod blscfg\nblscfg\n' > "$1/boot/grub/grub.cfg"
        printf 'title %s\nlinux /boot/vmlinuz-6.9\ninitrd /boot/initrd.img-6.9\noptions root=UUID=x rootflags=subvol=%s\n' "$2" "${sub}" > "$1/boot/loader/entries/6.9.conf"
    fi
}

_images() {
    local i
    mkdir -p "${T}/m"
    for i in 1 2 3; do
        truncate -s 512M "${T}/${i}"; mkfs.btrfs -qf "${T}/${i}"; mount -o loop "${T}/${i}" "${T}/m"
        case "${i}" in
            1) btrfs -q subvolume create "${T}/m/root" >/dev/null; _system "${T}/m/root" Debian ;;
            2) btrfs -q subvolume create "${T}/m/@" >/dev/null; _system "${T}/m/@" openSUSE ;;
            3) echo x > "${T}/m/photo"; btrfs -q subvolume create "${T}/m/fedora" >/dev/null; _system "${T}/m/fedora" Fedora bls ;;
        esac
        sync
        # Cut off: work that is only in the log
        if [[ "${i}" == 2 ]]; then echo work > "${T}/m/@/file"; sync "${T}/m/@/file"; cp --sparse=always "${T}/2" "${T}/2.cut"; fi
        umount "${T}/m"
    done
    mv "${T}/2.cut" "${T}/2"
}
_fresh() {
    local i
    btrfs device scan --forget; for i in 1 2 3; do cp --sparse=never "${T}/${i}" "/dev/sda${i}"; done
    sync; udevadm trigger --subsystem-match=block; udevadm settle; btrfs device scan >/dev/null; rm -rf /var/lib/os-prober/*
}
_sums() { local i; for i in 1 2 3; do blockdev --flushbufs "/dev/sda${i}"; cksum < "/dev/sda${i}" | cut -d' ' -f1; done | paste -sd' ' -; }
# What 30_os-prober of GRUB asks for: the systems, and only then the entries of each. At the
# same time the two scripts would use one directory for their mounts.
_entries() {
    local line uuid sub found
    found=$(os-prober 2>/dev/null); cut -d: -f3 <<< "${found}" | paste -sd' ' - > "${T}/named"
    while IFS= read -r line; do
        [[ -n "${line}" ]] || continue
        uuid=$(grep -o 'UUID=[^:]*' <<< "${line}"); sub=$(grep -o 'subvol=[^:]*' <<< "${line}")
        linux-boot-prober btrfs "${uuid}" "${sub}" 2>/dev/null < /dev/null | cut -d: -f3,4 | sed "s/\$/ ${sub}/"
    done <<< "${found}" | paste -sd'|' -
}

run() {
    local disk
    # Nothing but the disk itself: no partitions, no filesystem, not mounted
    disk=$(lsblk -nro TYPE,FSTYPE,PTTYPE,MOUNTPOINT /dev/sda) || disk="there is none"
    [[ $(id -u) -eq 0 && -b /dev/sda && "${disk//[[:space:]]/}" == "disk" ]] || { echo "only as root in a test machine with an empty /dev/sda" >&2; exit 2; }
    # In Gentoo sh is bash, and the scripts of os-prober 1.85 need that
    [[ "$(sh -c 'echo "${BASH_VERSION:-}"')" ]] || ln -sf bash "$(readlink -f "$(dirname "$(command -v sh)")")/sh"
    tar -C "$1/tree" -cf - . | tar -C / --no-same-owner --keep-directory-symlink -xf -
    local both="Debian:/root/boot/vmlinuz-6.9 subvol=root|openSUSE:/@/boot/vmlinuz-6.9 subvol=@" before m
    T=$(mktemp -d); trap 'rm -rf "${T}"' EXIT
    export _GENTOO_INSTALLER=1 SCRIPT_DIR="${HERE}" LIB_DIR="${HERE}/lib" TUI_DIR="${HERE}/tui" DATA_DIR="${HERE}/data"
    export LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" CONFIG_FILE="${T}/conf" CHECKPOINT_DIR="${T}/cp" MOUNTPOINT="${T}/target"
    export DRY_RUN=0 NON_INTERACTIVE=1 ROOT_PARTITION="" ESP_PARTITION="" WINDOWS_ESP="" _GRUB_DEFAULT_FILE="${T}/grub"
    : > "${LOG_FILE}"; echo 'GRUB_DISABLE_OS_PROBER=false' > "${_GRUB_DEFAULT_FILE}"
    for m in constants logging utils resume dialog config hardware disk bootloader; do source "${LIB_DIR}/${m}.sh"; done
    printf 'label: gpt\n,512M\n,512M\n,512M\n' | sfdisk -q /dev/sda; udevadm settle; _images

    echo "=== Without the lock: what the installer keeps it from ==="
    _fresh; before=$(_sums)
    ok "both systems with entries in grub.cfg are found" "${both}" "$(_entries)"
    ok "Fedora is known, but gets no entry, with or without us" "Debian openSUSE Fedora" "$(cat "${T}/named")"
    ok "…and it does write, so this can tell" yes "$([[ "$(_sums)" != "${before}" ]] && echo yes || echo no)"

    echo "=== As the installer does it ==="
    _fresh; before=$(_sums); declare -gA DETECTED_OSES=()
    detect_installed_oses >/dev/null 2>&1 || true
    _mount_other_oses_for_osprober >/dev/null 2>&1
    ok "all three are locked" "1 1 1" "$(for m in 1 2 3; do blockdev --getro "/dev/sda${m}"; done | paste -sd' ' -)"
    ok "the same menu, with the one that was cut off" "${both}" "$(_entries)"
    _unmount_osprober_mounts
    ok "nothing is written to any of them" "${before}" "$(_sums)"
    ok "all three are given back" "0 0 0" "$(for m in 1 2 3; do blockdev --getro "/dev/sda${m}"; done | paste -sd' ' -)"
    wipefs -qa /dev/sda1 /dev/sda2 /dev/sda3 /dev/sda
    echo ""; echo "Passed: ${PASS}"; echo "Failed: ${FAIL}"; [[ ${FAIL} -eq 0 ]]
}

case "${1:-}" in
    build|run) [[ -d "${2:-}" ]] || { echo "no directory: ${2:-}" >&2; exit 2; }; "$1" "$(cd "$2" && pwd)" ;;
    *) sed -n '2,11p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
esac
