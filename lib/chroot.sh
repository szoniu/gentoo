#!/usr/bin/env bash
# chroot.sh — Enter/exit chroot, bind mounts, cleanup
source "${LIB_DIR}/protection.sh"

# 1 = the bind mounts are this process's own, so its exit trap may remove them
_CHROOT_MOUNTED=0

# chroot_setup — Prepare chroot environment with bind mounts
chroot_setup() {
    einfo "Setting up chroot environment..."

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would set up chroot"
        return 0
    fi

    # Clean up stale mounts from a previous session (e.g. after crash + resume).
    # Lazy unmounts from chroot_teardown may leave broken mountpoints that pass
    # mountpoint -q but have non-functional /dev/fd, /dev/tty etc.
    chroot_teardown 2>/dev/null || true
    _CHROOT_MOUNTED=1

    # Bind mount /proc
    try "Mounting /proc" mount -t proc /proc "${MOUNTPOINT}/proc"

    # Bind mount /sys
    try "Mounting /sys" mount --rbind /sys "${MOUNTPOINT}/sys"
    mount --make-rslave "${MOUNTPOINT}/sys"

    # Bind mount /dev
    try "Mounting /dev" mount --rbind /dev "${MOUNTPOINT}/dev"
    mount --make-rslave "${MOUNTPOINT}/dev"

    # Bind mount /run
    try "Mounting /run" mount --bind /run "${MOUNTPOINT}/run"
    mount --make-slave "${MOUNTPOINT}/run"

    # Mount /dev/shm as tmpfs if needed
    if ! mountpoint -q "${MOUNTPOINT}/dev/shm" 2>/dev/null; then
        if [[ -L /dev/shm ]]; then
            local target
            target=$(readlink /dev/shm)
            mkdir -p "${MOUNTPOINT}/${target}"
            mount --types tmpfs tmpfs "${MOUNTPOINT}/${target}"
        fi
    fi

    einfo "Chroot environment ready"
}

# chroot_teardown — Clean up bind mounts
chroot_teardown() {
    einfo "Tearing down chroot environment..."

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would tear down chroot"
        return 0
    fi

    # Unmount all mount points under MOUNTPOINT in reverse order
    # This handles recursive bind mounts from --rbind /sys and /dev
    local -a mounts
    readarray -t mounts < <(awk -v mp="${MOUNTPOINT}" '$2 ~ "^"mp"/(proc|sys|dev|run)" {print $2}' /proc/mounts 2>/dev/null | sort -r)

    local mnt
    for mnt in "${mounts[@]}"; do
        [[ -z "${mnt}" ]] && continue
        umount -l "${mnt}" 2>/dev/null || true
    done

    _CHROOT_MOUNTED=0
    einfo "Chroot teardown complete"
}

# chroot_exec — Execute a command inside the chroot
chroot_exec() {
    local cmd
    cmd=$(printf '%q ' "$@")

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would chroot exec: ${cmd}"
        return 0
    fi

    # Pass LIVE_OUTPUT so try() inside chroot shows output on terminal via tee
    # Not "LIVE_OUTPUT=1 command": before a { or an if that is a syntax error
    local env_prefix=""
    [[ "${LIVE_OUTPUT:-0}" == "1" ]] && env_prefix="export LIVE_OUTPUT=1; "

    chroot "${MOUNTPOINT}" /bin/bash -c "${env_prefix}${cmd}"
}

# copy_dns_info — Copy DNS resolver config to chroot
copy_dns_info() {
    einfo "Copying DNS configuration to chroot..."

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would copy DNS info"
        return 0
    fi

    # Remove symlink if it exists (systemd may create it)
    if [[ -L "${MOUNTPOINT}/etc/resolv.conf" ]]; then
        rm "${MOUNTPOINT}/etc/resolv.conf"
    fi

    cp -L /etc/resolv.conf "${MOUNTPOINT}/etc/resolv.conf"

    # If resolv.conf only has loopback nameservers (systemd-resolved stub),
    # they won't work inside chroot. Add real public DNS as fallback.
    if grep -qE '^\s*nameserver\s+127\.' "${MOUNTPOINT}/etc/resolv.conf" 2>/dev/null; then
        if ! grep -qE '^\s*nameserver\s+[^1]' "${MOUNTPOINT}/etc/resolv.conf" 2>/dev/null; then
            ewarn "resolv.conf only has loopback nameservers — adding 8.8.8.8 fallback"
            echo "nameserver 8.8.8.8" >> "${MOUNTPOINT}/etc/resolv.conf"
            echo "nameserver 1.1.1.1" >> "${MOUNTPOINT}/etc/resolv.conf"
        fi
    fi

    einfo "DNS configuration copied"
}

# copy_installer_to_chroot — Copy the installer to chroot for re-invocation
copy_installer_to_chroot() {
    einfo "Copying installer to chroot..."

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would copy installer to chroot"
        return 0
    fi

    local dest="${MOUNTPOINT}${CHROOT_INSTALLER_DIR}"
    mkdir -p "${dest}"

    # Copy installer files (exclude .git, tests, and temp files)
    if command -v rsync &>/dev/null; then
        rsync -a --exclude='.git' --exclude='tests' --exclude='*.HEIC' \
            "${SCRIPT_DIR}/" "${dest}/"
    else
        cp -a "${SCRIPT_DIR}/"* "${dest}/"
        rm -rf "${dest}/.git" 2>/dev/null || true
    fi
    # Copy config file
    # Write the CURRENT config, not a copy of CONFIG_FILE: the wizard saved that
    # one before partitioning, and config_load in the chroot would roll back
    # whatever the disk phase has settled since.
    config_save "${dest}/$(basename "${CONFIG_FILE}")"

    # Ensure scripts are executable
    chmod +x "${dest}/install.sh" "${dest}/configure.sh"

    einfo "Installer copied to ${CHROOT_INSTALLER_DIR}"
}
