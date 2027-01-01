#!/usr/bin/env bash
# bootloader.sh — GRUB installation, os-prober, dual-boot, EFI verification
source "${LIB_DIR}/protection.sh"

# _efi_entries_here — Boot entries of the firmware that point to THIS ESP and are used
# Returns 1 when that cannot be found out.
_efi_entries_here() {
    local partuuid entries here order line number
    partuuid=$(blkid -s PARTUUID -o value "${ESP_PARTITION:-}" 2>/dev/null) || partuuid=""
    # Before version 18 the paths are shown only with -v
    entries=$(efibootmgr -v 2>/dev/null) || entries=""
    if [[ -z "${partuuid}" || -z "${entries}" ]]; then return 1; fi
    # On a disk with an MBR blkid says 1234abcd-01 and efibootmgr HD(1,MBR,0x1234abcd,...
    here="${partuuid}"
    if [[ "${partuuid}" =~ ^([0-9A-Fa-f]{8})-([0-9A-Fa-f]{2})$ ]]; then
        here="HD($(( 16#${BASH_REMATCH[2]} )),MBR,0x${BASH_REMATCH[1]},"
    fi
    order=$(sed -n 's/^BootOrder: *//p' <<< "${entries}")
    while IFS= read -r line; do
        # Without the star it is switched off, and one that is not in the order is not tried
        [[ "${line}" =~ ^Boot([0-9A-Fa-f]{4})\* ]] || continue
        number="${BASH_REMATCH[1]}"
        if [[ -n "${order}" && ",${order^^}," != *",${number^^},"* ]]; then continue; fi
        if grep -iF "${here}" <<< "${line}" >/dev/null; then printf '%s\n' "${line}"; fi
    done <<< "${entries}"
}

# _esp_partition_number — Which partition of its disk the ESP is; nothing when not known
_esp_partition_number() {
    cat "${SYSFS:-/sys}/class/block/$(basename "$(readlink -f "${ESP_PARTITION:-}")")/partition" 2>/dev/null || true
}

# _ensure_efi_entry — Add the entry that grub-install did not
#
# GRUB 2.16 looks at the path of the loader only. An entry left by an earlier
# installation on this computer, for a partition that is gone, is enough for "already
# registered", and the firmware finds nothing to start. Other entries are left alone.
_ensure_efi_entry() {
    if [[ "${DRY_RUN:-0}" == "1" ]]; then return 0; fi
    local loader='\EFI\Gentoo\grubx64.efi' number entries
    number=$(_esp_partition_number)
    if [[ -z "${number}" ]] || ! entries=$(_efi_entries_here); then
        ewarn "Cannot check the UEFI boot entry. If the system does not start, add ${loader} in the firmware setup."
        return 0
    fi
    if grep -iF "${loader}" <<< "${entries}" >/dev/null; then return 0; fi
    try "Adding the UEFI boot entry" \
        efibootmgr -q -c -d "$(whole_disk_of "${ESP_PARTITION}")" -p "${number}" -L Gentoo -l "${loader}"
}

# bootloader_install — Install and configure GRUB
bootloader_install() {
    einfo "Installing bootloader (GRUB)..."

    # Install GRUB
    try "Installing GRUB" emerge --quiet sys-boot/grub

    # Install os-prober for dual-boot detection
    if [[ "${WINDOWS_DETECTED:-0}" == "1" ]] || [[ "${LINUX_DETECTED:-0}" == "1" ]] || \
       [[ "${ESP_REUSE:-no}" == "yes" ]]; then
        # os-prober requires USE="mount" on grub for filesystem probing
        mkdir -p /etc/portage/package.use
        grep -qxF "sys-boot/grub mount" /etc/portage/package.use/grub 2>/dev/null || \
            echo "sys-boot/grub mount" >> /etc/portage/package.use/grub 2>/dev/null || true
        try "Installing os-prober" emerge --quiet sys-boot/os-prober
    fi

    # Install efibootmgr for EFI entry management
    try "Installing efibootmgr" emerge --quiet sys-boot/efibootmgr

    # Install GRUB to ESP
    local grub_target="/efi"
    local grub_id="Gentoo"

    # Apple firmware does not reliably persist UEFI NVRAM boot entries — it
    # rebuilds the boot list from its own bless database, so a normal
    # grub-install (Gentoo/grubx64.efi + efibootmgr entry) leaves the Mac
    # unable to find GRUB after a reboot. Install to the removable-media
    # fallback path (\EFI\BOOT\BOOTX64.EFI) which Apple always tries.
    if [[ "${APPLE_DETECTED:-0}" == "1" ]]; then
        einfo "Apple Mac — installing GRUB to removable-media path (BOOTX64.EFI)"
        try "Installing GRUB to ESP (Apple removable)" \
            grub-install --target=x86_64-efi --efi-directory="${grub_target}" \
            --bootloader-id="${grub_id}" --removable --recheck
        # Also install the normal entry as a best-effort secondary
        grub-install --target=x86_64-efi --efi-directory="${grub_target}" \
            --bootloader-id="${grub_id}" --recheck &>/dev/null || true
    else
        try "Installing GRUB to ESP" \
            grub-install --target=x86_64-efi --efi-directory="${grub_target}" \
            --bootloader-id="${grub_id}" --recheck
        _ensure_efi_entry
    fi

    # Configure GRUB
    _configure_grub

    # Mount other OS partitions so os-prober can find them
    _mount_other_oses_for_osprober

    # Generate GRUB config
    try "Generating GRUB configuration" grub-mkconfig -o /boot/grub/grub.cfg

    # btrfs safety net: 10_linux normally injects rootflags=subvol=<root>
    # by detecting the mounted subvolume (so we don't add it ourselves and
    # avoid a duplicate). If it somehow didn't, the kernel would mount the
    # btrfs top-level and never find the system — so re-add it explicitly
    # and regenerate.
    if btrfs_root_on_subvolume && \
       ! grep -q 'rootflags=subvol=' /boot/grub/grub.cfg 2>/dev/null; then
        ewarn "grub-mkconfig did not add rootflags=subvol= — injecting it manually"
        _grub_add_btrfs_rootflags /etc/default/grub
        try "Re-generating GRUB configuration (btrfs rootflags)" grub-mkconfig -o /boot/grub/grub.cfg
    fi

    # Verify GRUB detected all known operating systems
    _verify_grub_config

    # Unmount os-prober mounts
    _unmount_osprober_mounts

    # Verify EFI boot entries
    _verify_efi_entries

    einfo "Bootloader installation complete"
}

# _grub_add_btrfs_rootflags — Append rootflags=subvol=@ to GRUB_CMDLINE_LINUX
#
# Appends a line instead of rewriting the existing one, which would drop every
# other parameter in it. grub-mkconfig sources this file as shell, so the
# variable can simply extend itself.
_grub_add_btrfs_rootflags() {
    local grub_default="$1"
    grep -q 'rootflags=subvol=' "${grub_default}" 2>/dev/null && return 0
    # shellcheck disable=SC2016  # expanded by grub-mkconfig, not here
    echo 'GRUB_CMDLINE_LINUX="${GRUB_CMDLINE_LINUX:+${GRUB_CMDLINE_LINUX} }rootflags=subvol=@"' \
        >> "${grub_default}"
}

# _configure_grub — Set up /etc/default/grub
_configure_grub() {
    einfo "Configuring GRUB..."

    local grub_default="/etc/default/grub"
    local root_uuid
    root_uuid=$(get_uuid "${ROOT_PARTITION}")

    local root_param=""
    if [[ -n "${root_uuid}" ]]; then
        root_param="root=UUID=${root_uuid}"
    else
        root_param="root=${ROOT_PARTITION}"
    fi

    # Filesystem-specific parameters. NOTE: we deliberately do NOT add
    # rootflags=subvol=@ for btrfs here. grub-mkconfig's 10_linux detects
    # the btrfs subvolume of the mounted root and injects the correct
    # rootflags=subvol=<actual> itself. Adding it manually produced a
    # DUPLICATE "rootflags=subvol=@ rootflags=subvol=@" on the kernel
    # cmdline (seen on GPD Pocket 4), and the hardcoded "@" would be wrong
    # for a non-@ root subvolume. A post-mkconfig safety net in
    # bootloader_install re-adds it only if 10_linux somehow didn't.
    #
    # Hibernation: without resume= dracut takes a saved session from any swap partition on
    # any disk, and the kernel erases one it cannot use. One start of Gentoo then lost the
    # session of a system hibernated on another disk. So: our own swap partition, or none
    # at all. By PARTUUID, which stays when the partition is formatted again. elogind reads
    # noresume as well, and does not offer what would not come back.
    #
    # Not with systemd in the initramfs. It keeps the place of its own session in a UEFI
    # variable, also in a swap file, and leaves others alone. noresume would only take its
    # hibernation away. Only dist-kernel has it: the others, surface-kernel too, are built by
    # genkernel, and there is no systemd in its initramfs.
    local extra_params="noresume" swap_partuuid=""
    if [[ "${INIT_SYSTEM:-systemd}" == "systemd" && "${KERNEL_TYPE:-dist-kernel}" == "dist-kernel" ]]; then
        extra_params=""
    elif [[ "${SWAP_TYPE:-}" == "partition" && -n "${SWAP_PARTITION:-}" ]]; then
        swap_partuuid=$(get_partuuid "${SWAP_PARTITION}") || swap_partuuid=""
        if [[ -n "${swap_partuuid}" ]]; then extra_params="resume=PARTUUID=${swap_partuuid}"; fi
    fi

    # UMPC portrait-panel quirk: fbcon for early console + panel_orientation
    # for KMS-aware compositors (KWin, Mutter). Without this the first boot
    # (GRUB → console → SDDM/GDM → Plasma/GNOME) shows the image rotated
    # because the panel is mounted physically rotated relative to the casing.
    local default_params="quiet loglevel=3"
    if [[ "${UMPC_DETECTED:-0}" == "1" ]] && [[ -n "${UMPC_PANEL_ORIENTATION:-}" ]]; then
        default_params="${default_params} fbcon=rotate:${UMPC_FBCON_ROTATE} video=${UMPC_VIDEO_CONNECTOR}:panel_orientation=${UMPC_PANEL_ORIENTATION}"
        einfo "UMPC panel rotation applied to GRUB_CMDLINE_LINUX_DEFAULT"
    fi

    # NVIDIA (incl. hybrid dGPU — Lenovo Legion etc.): enable DRM KMS on the
    # kernel cmdline. The modprobe.d option alone is unreliable when nvidia_drm
    # autoloads before it is read (genkernel: no nvidia in initramfs) → black
    # screen / no Wayland session (SDDM/KWin). fbdev=1 gives a working fb
    # console. Belt-and-suspenders alongside /etc/modprobe.d/nvidia.conf.
    if [[ "${GPU_VENDOR:-}" == "nvidia" || "${DGPU_VENDOR:-}" == "nvidia" ]]; then
        default_params="${default_params} nvidia-drm.modeset=1 nvidia-drm.fbdev=1"
        einfo "NVIDIA DRM modeset added to GRUB_CMDLINE_LINUX_DEFAULT"
    fi

    cat > "${grub_default}" << GRUBEOF
# /etc/default/grub
# Generated by ${INSTALLER_NAME} v${INSTALLER_VERSION}

GRUB_DEFAULT=0
GRUB_TIMEOUT=5
GRUB_TIMEOUT_STYLE=menu
GRUB_DISTRIBUTOR="Gentoo"

GRUB_CMDLINE_LINUX_DEFAULT="${default_params}"
# noresume, or resume= with the swap partition of this system. Without either of them a
# start loses the session that another system has saved by hibernation, on any disk.
# With systemd neither is needed, and noresume switches hibernation off.
GRUB_CMDLINE_LINUX="${extra_params}"

# Console settings
GRUB_TERMINAL_INPUT="console"
GRUB_TERMINAL_OUTPUT="gfxterm"
GRUB_GFXMODE="auto"
GRUB_GFXPAYLOAD_LINUX="keep"
GRUBEOF

    # Dual-boot: enable os-prober
    if [[ "${WINDOWS_DETECTED:-0}" == "1" ]] || [[ "${LINUX_DETECTED:-0}" == "1" ]] || \
       [[ "${ESP_REUSE:-no}" == "yes" ]]; then
        cat >> "${grub_default}" << DUALEOF

# Dual-boot: os-prober enabled
GRUB_DISABLE_OS_PROBER=false
DUALEOF
        einfo "os-prober enabled for dual-boot detection"
    fi

    # Install graphical theme if enabled
    if [[ "${ENABLE_GRUB_THEME:-no}" == "yes" ]]; then
        _install_grub_theme "${grub_default}"
    fi

    einfo "GRUB configured"
}

# _install_grub_theme — Install graphical Gentoo GRUB theme
# Sets GRUB_THEME in /etc/default/grub, generates background PNG and select PNGs
_install_grub_theme() {
    local grub_default="$1"
    local theme_dir="/boot/grub/themes/gentoo"

    einfo "Installing GRUB graphical theme..."

    mkdir -p "${theme_dir}"

    # Copy theme.txt from installer data
    local src_theme="${CHROOT_INSTALLER_DIR}/data/grub-theme/theme.txt"
    if [[ ! -f "${src_theme}" ]]; then
        ewarn "GRUB theme source not found at ${src_theme} — skipping"
        return 0
    fi
    cp "${src_theme}" "${theme_dir}/theme.txt"

    # Generate background PNG via Python (available in Gentoo chroot)
    local gen_bg="${CHROOT_INSTALLER_DIR}/data/grub-theme/generate_background.py"
    if [[ -f "${gen_bg}" ]] && command -v python3 &>/dev/null; then
        if python3 "${gen_bg}" "${theme_dir}/background.png" 2>>"${LOG_FILE}"; then
            einfo "Generated GRUB background image"
        else
            ewarn "Failed to generate background PNG — theme will use solid color"
            # Remove desktop-image line so theme falls back to desktop-color
            sed -i '/^desktop-image:/d' "${theme_dir}/theme.txt"
        fi
    else
        ewarn "Python3 not available — using solid color background"
        sed -i '/^desktop-image:/d' "${theme_dir}/theme.txt"
    fi

    # Generate select_*.png (9-slice highlight images) via Python
    local gen_sel="${CHROOT_INSTALLER_DIR}/data/grub-theme/generate_select_pngs.py"
    if [[ -f "${gen_sel}" ]] && command -v python3 &>/dev/null; then
        if python3 "${gen_sel}" "${theme_dir}" 2>>"${LOG_FILE}"; then
            einfo "Generated GRUB selection highlight images"
        else
            ewarn "Failed to generate select PNGs — removing pixmap_style"
            sed -i '/selected_item_pixmap_style/d' "${theme_dir}/theme.txt"
        fi
    else
        sed -i '/selected_item_pixmap_style/d' "${theme_dir}/theme.txt"
    fi

    # Copy GRUB unicode font to theme dir (fallback if font loading from /boot/grub/fonts/ fails)
    local grub_font="/usr/share/grub/unicode.pf2"
    if [[ -f "${grub_font}" ]]; then
        cp "${grub_font}" "${theme_dir}/unicode.pf2"
    elif [[ -f "/boot/grub/fonts/unicode.pf2" ]]; then
        cp "/boot/grub/fonts/unicode.pf2" "${theme_dir}/unicode.pf2"
    fi

    # Append theme config to /etc/default/grub
    cat >> "${grub_default}" << THEMEEOF

# Graphical GRUB theme
GRUB_THEME="${theme_dir}/theme.txt"
THEMEEOF

    einfo "GRUB graphical theme installed"
}

# _lock_neighbours — No btrfs of somebody else can be written to while os-prober runs
#
# The os-prober of Gentoo carries a patch that mounts every btrfs for writing, to list its
# subvolumes (btrfs-subvolume-detection.patch, 1.85). Under a hibernated system that destroys
# the filesystem. Locked, os-prober still finds the same ones, with the right subvolume. One
# that was cut off or is hibernated it finds only because we have mounted it without its
# log: the lock alone would hide it. A system with its entries in /boot/loader/entries
# (Fedora) gets none on btrfs either way (tests/e2e/os-prober.sh, 30.12.2026).
#
# After the mounts: those have locked their partition themselves, with an entry cleanup can
# unmount. Without a lock os-prober does not run at all.
_lock_neighbours() {
    local part failed=0
    # Not known which: _list_neighbours could not look
    [[ "${_NEIGHBOURS}" != "unknown" ]] || failed=1
    for part in ${_NEIGHBOURS}; do
        [[ "${part}" != "unknown" ]] || continue
        case "$(blockdev --getro "${part}" 2>/dev/null)" in
            1) continue ;;
            0) ;;
            *) failed=1; continue ;;
        esac
        if [[ -z "${UNTOUCHED_LIST:-}" ]]; then UNTOUCHED_LIST=$(mktemp "${TMPDIR:-/tmp}/gentoo-untouched.XXXXXX") || { failed=1; break; }; fi
        echo "${part} osprober-lock" >> "${UNTOUCHED_LIST}"
        blockdev --setro "${part}" 2>/dev/null || failed=1
    done
    [[ ${failed} -ne 0 ]] || return 0
    ewarn "Other partitions cannot be protected, so the installer does not look for other systems"
    # Only for our own runs: _unmount_osprober_mounts turns it on again
    _OSPROBER_OFF=1
    sed -i 's/^GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=true/' "${_GRUB_DEFAULT_FILE:-/etc/default/grub}" || \
        die "Other partitions cannot be protected from os-prober"
}

# _list_neighbours — Every btrfs of somebody else that nobody uses, into _NEIGHBOURS
# Before the mounts: with one disk of a btrfs mounted by us the other one is "in use", too,
# and the kernel would write through that.
_list_neighbours() {
    local part fstype list
    _NEIGHBOURS=""
    if ! list=$(lsblk -lnpo PATH,FSTYPE 2>/dev/null); then _NEIGHBOURS="unknown"; return 0; fi
    while read -r part fstype; do
        [[ "${fstype}" == "btrfs" ]] || continue
        if _device_in_use "${part}" || same_device "${part}" "${ROOT_PARTITION:-}"; then continue; fi
        _NEIGHBOURS+=" ${part}"
    done <<< "${list}"
}

# _mount_other_oses_for_osprober — Temporarily mount detected OS partitions
# so os-prober can find them during grub-mkconfig
_mount_other_oses_for_osprober() {
    # From an earlier try: found mounted below, they would never be unmounted
    if declare -p _OSPROBER_MOUNTS >/dev/null 2>&1; then _unmount_osprober_mounts; fi
    declare -ga _OSPROBER_MOUNTS=()

    _list_neighbours
    # A btrfs with nothing but data has to be protected as well
    if [[ ${#DETECTED_OSES[@]} -eq 0 ]]; then _lock_neighbours; return 0; fi

    einfo "Mounting other OS partitions for os-prober..."

    local part
    for part in "${!DETECTED_OSES[@]}"; do
        # Skip our own partitions
        [[ "${part}" == "${ESP_PARTITION:-}" ]] && continue
        [[ "${part}" == "${ROOT_PARTITION:-}" ]] && continue
        [[ "${part}" == "${WINDOWS_ESP:-}" ]] && continue

        # Skip if already mounted
        if findmnt -n "${part}" &>/dev/null; then
            einfo "  ${part} already mounted, skipping"
            continue
        fi

        local partname="${part##*/}"
        local mpoint="/mnt/osprober-${partname}"
        mkdir -p "${mpoint}"

        # Without its filesystem nobody knows how to leave the journal alone
        local fstype
        fstype=$(blkid -s TYPE -o value "${part}" 2>/dev/null) || fstype=""
        # The default subvolume of a btrfs, also with the system in another one: os-prober
        # would write an entry for that without its subvolume, and it would not start. No
        # entry and a warning (_verify_grub_config) is better.
        if [[ -n "${fstype}" ]] && mount_untouched "${part}" "${fstype}" "${mpoint}"; then
            _OSPROBER_MOUNTS+=("${mpoint}")
            einfo "  Mounted ${part} at ${mpoint}"
        else
            rmdir "${mpoint}" 2>/dev/null || true
        fi
    done
    _lock_neighbours
}

# _unmount_osprober_mounts — Clean up temporary os-prober mounts
_unmount_osprober_mounts() {
    local mpoint
    for mpoint in "${_OSPROBER_MOUNTS[@]}"; do
        release_untouched "${mpoint}" || true
        rmdir "${mpoint}" 2>/dev/null || true
    done
    _OSPROBER_MOUNTS=()
    _unlock_untouched osprober-lock
    if [[ "${_OSPROBER_OFF:-0}" == "1" ]]; then
        sed -i 's/^GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' "${_GRUB_DEFAULT_FILE:-/etc/default/grub}" || \
            ewarn "Set GRUB_DISABLE_OS_PROBER=false in /etc/default/grub to have other systems in the menu"
        _OSPROBER_OFF=0
    fi
}

# _verify_grub_config — Check that grub.cfg contains entries for all detected OSes
_verify_grub_config() {
    # Overridable so tests can point at a fixture (same pattern as
    # _KERNEL_CPUINFO_FILE in lib/kernel.sh).
    local grub_cfg="${_GRUB_CFG_FILE:-/boot/grub/grub.cfg}"
    [[ ! -f "${grub_cfg}" ]] && return 0
    [[ ${#DETECTED_OSES[@]} -eq 0 ]] && return 0

    einfo "Verifying GRUB configuration..."

    local -a missing_oses=()
    local part
    local skipped_containers=0

    for part in "${!DETECTED_OSES[@]}"; do
        # Skip our own root partition
        [[ "${part}" == "${ROOT_PARTITION:-}" ]] && continue

        local os_name="${DETECTED_OSES[${part}]}"

        # Unopened containers (LUKS, LVM PV) are recorded so the ERASE gate and
        # the dual-boot option exist — but os-prober cannot look inside them, so
        # they can never appear in grub.cfg. Verifying them produced a permanent,
        # scary "OS missing from GRUB" warning at the end of EVERY successful
        # install on an encrypted machine (the first word, "Encrypted", never
        # matches, and the container's UUID is not what os-prober would record).
        case "${os_name}" in
            "Encrypted volume (LUKS)"*|"LVM physical volume"*|"Unreadable filesystem"*)
                einfo "Skipping GRUB verification for ${part} (${os_name%% —*}) — os-prober cannot read it"
                skipped_containers=$(( skipped_containers + 1 ))
                continue
                ;;
        esac

        local found=0

        # For Windows: check for 'windows' (case-insensitive)
        if [[ "${os_name}" == *"Windows"* ]]; then
            if grep -qi 'windows' "${grub_cfg}" 2>/dev/null; then
                found=1
            fi
        else
            # For Linux: search for first word of OS name or partition UUID
            local first_word="${os_name%% *}"
            if grep -qi "${first_word}" "${grub_cfg}" 2>/dev/null; then
                found=1
            else
                # Try partition UUID
                local part_uuid
                part_uuid=$(get_uuid "${part}" 2>/dev/null) || true
                if [[ -n "${part_uuid}" ]] && grep -q "${part_uuid}" "${grub_cfg}" 2>/dev/null; then
                    found=1
                fi
            fi
        fi

        if [[ "${found}" -eq 0 ]]; then
            missing_oses+=("${part}: ${os_name}")
        fi
    done

    if [[ ${#missing_oses[@]} -eq 0 ]]; then
        if [[ ${skipped_containers} -gt 0 ]]; then
            # Do not claim completeness we did not check: an unopened container
            # is invisible to os-prober, so nothing was verified about it.
            einfo "GRUB configuration verified — all readable OSes found (${skipped_containers} encrypted, LVM or unreadable volume(s) not checked)"
            ewarn "Encrypted or LVM volumes will NOT appear in the GRUB menu until you unlock them and re-run grub-mkconfig"
        else
            einfo "GRUB configuration verified — all detected OSes found"
        fi
        return 0
    fi

    # Some OSes are missing from grub.cfg
    local missing_text=""
    local entry
    for entry in "${missing_oses[@]}"; do
        missing_text+="  ${entry}\n"
    done

    ewarn "GRUB may not have detected all operating systems:"
    ewarn "${missing_text}"
    ewarn "To look again later: shut down ALL other systems properly, without hibernation (os-prober writes to every btrfs), then run in Gentoo: grub-mkconfig -o /boot/grub/grub.cfg"
    ewarn "Fedora and others that keep their entries in /boot/loader/entries are not found on btrfs. Start them from the boot menu of the firmware, or add an entry in /etc/grub.d/40_custom"

    # Nobody there to answer; it is in the log
    [[ "${NON_INTERACTIVE:-0}" != "1" && "${_NOBODY_ANSWERS:-0}" != "1" ]] || return 0

    # Interactive recovery menu
    if command -v "${DIALOG_CMD:-dialog}" &>/dev/null; then
        local choice
        choice=$(dialog_menu "Missing OS in GRUB" \
            "rerun"   "Re-run grub-mkconfig" \
            "continue" "Continue anyway (can fix later)" \
            "shell"   "Drop to shell") || choice="continue"

        case "${choice}" in
            rerun)
                _mount_other_oses_for_osprober
                try "Re-generating GRUB configuration" grub-mkconfig -o /boot/grub/grub.cfg
                _unmount_osprober_mounts
                ;;
            shell)
                ewarn "Type 'exit' to return to the installer"
                bash --norc --noprofile || true
                ;;
            continue)
                einfo "Continuing with current GRUB configuration"
                ;;
        esac
    else
        # Text fallback for chroot without dialog
        echo ""
        echo "WARNING: Some operating systems may be missing from GRUB:"
        echo -e "${missing_text}"
        echo "(r)e-run grub-mkconfig | (c)ontinue | (s)hell"
        local reply
        read -r reply < /dev/tty 2>/dev/null || reply="c"
        case "${reply}" in
            r)
                _mount_other_oses_for_osprober
                try "Re-generating GRUB configuration" grub-mkconfig -o /boot/grub/grub.cfg
                _unmount_osprober_mounts
                ;;
            s)
                ewarn "Type 'exit' to return to the installer"
                bash --norc --noprofile || true
                ;;
            *)
                einfo "Continuing with current GRUB configuration"
                ;;
        esac
    fi
}

# _verify_efi_entries — Check EFI boot entries for expected bootloaders
_verify_efi_entries() {
    # Only relevant on EFI systems
    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        einfo "[DRY-RUN] Would verify EFI boot entries"
        return 0
    fi

    if ! command -v efibootmgr &>/dev/null; then
        ewarn "efibootmgr not available — skipping EFI entry verification"
        return 0
    fi

    einfo "Verifying EFI boot entries..."

    local efi_output
    efi_output=$(efibootmgr -v 2>/dev/null) || true

    if [[ -z "${efi_output}" ]]; then
        ewarn "Could not read EFI boot entries"
        return 0
    fi

    elog "EFI boot entries:\n${efi_output}"

    # The one of Secure Boot is made in a later phase, which checks it itself (_verify_shim_entry)
    local here
    if ! here=$(_efi_entries_here); then
        ewarn "Cannot check whether the firmware has an entry for ${ESP_PARTITION:-this disk}"
    elif ! grep -iF '\EFI\Gentoo\' <<< "${here}" >/dev/null; then
        ewarn "No Gentoo EFI boot entry for ${ESP_PARTITION:-this disk} found — boot may fail"
    else
        einfo "Gentoo EFI boot entry present"
    fi

    # Check for Windows Boot Manager if Windows was detected
    if [[ "${WINDOWS_DETECTED:-0}" == "1" ]]; then
        if ! echo "${efi_output}" | grep -qi 'windows'; then
            ewarn "WARNING: Windows Boot Manager EFI entry not found!"
            ewarn "Windows may not appear in firmware boot menu."
            ewarn "It should still be accessible via GRUB os-prober."
        else
            einfo "Windows Boot Manager EFI entry present"
        fi
    fi
}
