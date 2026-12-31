#!/usr/bin/env bash
# secureboot.sh — Secure Boot: MOK key generation, kernel signing, shim setup
source "${LIB_DIR}/protection.sh"

# is_secureboot_active — Check if Secure Boot is currently enabled in firmware
# Returns 0 if enabled, 1 if disabled or unknown
is_secureboot_active() {
    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        return 1
    fi

    # Method 1: read EFI variable directly (works without mokutil)
    local sb_var
    sb_var=$(find /sys/firmware/efi/efivars/ -name 'SecureBoot-*' 2>/dev/null | head -1) || true
    if [[ -n "${sb_var}" ]]; then
        # EFI variable: 4 bytes attributes + 1 byte value (01=enabled, 00=disabled)
        local val
        val=$(od -An -tx1 -j4 -N1 "${sb_var}" 2>/dev/null | tr -d ' ') || true
        [[ "${val}" == "01" ]] && return 0
        return 1
    fi

    # Method 2: mokutil (may not be available on live ISO)
    if command -v mokutil &>/dev/null; then
        mokutil --sb-state 2>/dev/null | grep -qi "SecureBoot enabled" && return 0
    fi

    return 1
}

# secureboot_setup — Full Secure Boot setup: keys, signing, shim, enrollment
secureboot_setup() {
    [[ "${ENABLE_SECUREBOOT:-no}" != "yes" ]] && return 0

    einfo "Setting up Secure Boot (MOK)..."

    local key_dir="/root/secureboot"
    mkdir -p "${key_dir}"
    chmod 700 "${key_dir}"

    # 1. Install required packages
    try "Installing sbsigntools" emerge --quiet app-crypt/sbsigntools
    try "Installing mokutil" emerge --quiet sys-boot/mokutil
    try "Installing shim" emerge --quiet sys-boot/shim

    # 2. Generate MOK key pair (if not already present)
    if [[ ! -f "${key_dir}/MOK.priv" || ! -f "${key_dir}/MOK.der" ]]; then
        einfo "Generating MOK key pair..."
        try "Generating MOK key pair" \
            openssl req -new -x509 -newkey rsa:2048 -nodes -days 36500 \
            -subj "/CN=Gentoo Machine Owner Key/" \
            -keyout "${key_dir}/MOK.priv" -outform DER -out "${key_dir}/MOK.der"

        # Also create PEM version for sbsign
        try "Converting MOK to PEM" \
            openssl x509 -in "${key_dir}/MOK.der" -inform DER \
            -outform PEM -out "${key_dir}/MOK.pem"

        chmod 600 "${key_dir}/MOK.priv"
        einfo "MOK keys generated in ${key_dir}"
    else
        einfo "MOK keys already exist in ${key_dir}"
        # Ensure PEM exists
        if [[ ! -f "${key_dir}/MOK.pem" ]]; then
            openssl x509 -in "${key_dir}/MOK.der" -inform DER \
                -outform PEM -out "${key_dir}/MOK.pem" 2>/dev/null || true
        fi
    fi

    # 3. Configure Portage for automatic kernel signing
    _configure_secureboot_portage "${key_dir}"

    # 4. Rebuild GRUB with SBAT section (shim 15.8+ requires it)
    _rebuild_grub_with_sbat "${key_dir}"

    # 5. Sign existing kernels
    _sign_kernels "${key_dir}"

    # 6. Setup shim on ESP
    _setup_shim "${key_dir}"

    # 7. Queue MOK enrollment (password: gentoo)
    _enroll_mok "${key_dir}"

    _verify_shim_entry

    einfo "Secure Boot setup complete"
    if is_secureboot_active; then
        einfo "At first reboot: MokManager will appear → Enroll MOK → password: gentoo"
    else
        einfo "Secure Boot is currently DISABLED in firmware"
        einfo "After installation: enable Secure Boot in BIOS/UEFI → reboot"
        einfo "MokManager will appear → Enroll MOK → password: gentoo"
        einfo "If MokManager does not appear, run: mokutil --import /root/secureboot/MOK.der"
    fi
}

# _configure_secureboot_portage — Add USE=secureboot + signing keys to make.conf
_configure_secureboot_portage() {
    local key_dir="$1"
    local make_conf="/etc/portage/make.conf"

    # Add secureboot USE flag for installkernel
    mkdir -p /etc/portage/package.use
    if ! grep -q "secureboot" /etc/portage/package.use/installkernel 2>/dev/null; then
        echo "sys-kernel/installkernel secureboot" >> /etc/portage/package.use/installkernel
    fi

    # Add signing keys to make.conf (if not already there)
    if ! grep -q "SECUREBOOT_SIGN_KEY" "${make_conf}" 2>/dev/null; then
        cat >> "${make_conf}" << SBEOF

# --- Secure Boot signing ---
SECUREBOOT_SIGN_KEY="${key_dir}/MOK.priv"
SECUREBOOT_SIGN_CERT="${key_dir}/MOK.pem"
SBEOF
        einfo "Secure Boot signing keys added to make.conf"
    fi
}

# _rebuild_grub_with_sbat — Rebuild GRUB as standalone EFI with SBAT section
# Shim 15.8+ rejects any EFI binary without .sbat section, even if properly signed.
_rebuild_grub_with_sbat() {
    local key_dir="$1"
    local priv="${key_dir}/MOK.priv"
    local cert="${key_dir}/MOK.pem"
    local efi_dir="/efi/EFI/gentoo"
    # The one that came with this GRUB. Its number says which holes are closed, and shim
    # refuses a GRUB below the level it knows: 4, written here for good, is refused where
    # the firmware has already been told 5 (shim 16.1 brings that with it).
    local sbat_csv="${SYS_ROOT:-}/usr/lib/grub/x86_64-efi/sbat.csv"
    local work
    work=$(mktemp -d "${TMPDIR:-/tmp}/gentoo-grub.XXXXXX")
    if [[ ! -s "${sbat_csv}" ]]; then
        ewarn "This GRUB does not say its SBAT level, so it gets 4. A newer shim may refuse to start it: then switch Secure Boot off"
        # Shown again in the last window
        { printf '%s\t%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
            "SBAT level of GRUB for Secure Boot: if it does not start, switch Secure Boot off" >> "${SKIPPED_LOG:-/dev/null}"; } 2>/dev/null || true
        sbat_csv="${work}/sbat.csv"
        cat > "${sbat_csv}" << 'SBATEOF'
sbat,1,SBAT Version,sbat,1,https://github.com/rhboot/shim/blob/main/SBAT.md
grub,4,Free Software Foundation,grub,2.12,https://www.gnu.org/software/grub/
SBATEOF
    fi

    einfo "Rebuilding GRUB with SBAT section..."
    local grub_tmp="${work}/grubx64.efi"

    # Embed a REDIRECT STUB, not the full /boot/grub/grub.cfg. Baking the real
    # menu into the signed standalone freezes it: every later kernel update
    # rewrites the EXTERNAL /boot/grub/grub.cfg, which a full-menu standalone
    # never reads, so new kernels silently vanish from the boot menu (and there
    # is no way to add them without rebuilding+resigning the .efi by hand).
    # The stub just points GRUB at the on-disk grub.cfg — which stays live.
    # grub.cfg itself need not be signed: shim verifies the GRUB binary and the
    # kernel, not the config. `set prefix` at the external grub dir is where the
    # theme and the fonts are, and with Secure Boot off also the modules.
    local root_uuid grub_dir stub="${work}/grub.cfg"
    root_uuid=$(get_uuid "${ROOT_PARTITION}")
    if btrfs_root_on_subvolume; then
        grub_dir="/@/boot/grub"   # root lives on subvol @; GRUB sees the top tree
    else
        grub_dir="/boot/grub"
    fi
    cat > "${stub}" << STUBEOF
search --no-floppy --fs-uuid --set=root ${root_uuid}
set prefix=(\$root)${grub_dir}
configfile (\$root)${grub_dir}/grub.cfg
STUBEOF

    # With Secure Boot on, GRUB takes no module from the disk, only what is built in here.
    # The second line is what grub-mkconfig asks for with insmod or by a command: without
    # it every start stopped at "prohibited by secure boot policy, press any key", and the
    # entry of Windows had no chainloader.
    local modules="part_gpt part_msdos fat ext2 btrfs xfs normal boot linux search search_fs_uuid search_fs_file configfile echo test"
    modules+=" gzio all_video efi_gop video_bochs video_cirrus font gfxterm gfxmenu png jpeg tga loadenv chain efifwsetup bli gettext reboot halt sleep"
    try "Building standalone GRUB with SBAT" \
        grub-mkstandalone --format=x86_64-efi --output="${grub_tmp}" \
        --sbat="${sbat_csv}" --modules="${modules}" "boot/grub/grub.cfg=${stub}"

    # Sign with MOK key
    try "Signing GRUB with SBAT" \
        sbsign --key "${priv}" --cert "${cert}" --output "${grub_tmp}" "${grub_tmp}"

    # Replace on ESP
    mkdir -p "${efi_dir}"
    cp "${grub_tmp}" "${efi_dir}/grubx64.efi"
    rm -rf "${work}"

    einfo "GRUB rebuilt with SBAT and signed"
}

# _sign_kernels — Sign all existing kernel images
_sign_kernels() {
    local key_dir="$1"
    local priv="${key_dir}/MOK.priv"
    local cert="${key_dir}/MOK.pem"

    local kernel
    local -a kernels
    readarray -t kernels < <(kernel_images "")
    if [[ ${#kernels[@]} -eq 0 ]]; then ewarn "No kernel in /boot to sign — Secure Boot will refuse to start it"; fi
    for kernel in "${kernels[@]}"; do
        # Check if already signed
        if sbverify --cert "${cert}" "${kernel}" &>/dev/null; then
            einfo "Already signed: ${kernel}"
            continue
        fi

        einfo "Signing: ${kernel}"
        try "Signing kernel $(basename "${kernel}")" \
            sbsign --key "${priv}" --cert "${cert}" --output "${kernel}" "${kernel}"
    done
}

# _find_shim — Where the package has put it
#
# sys-boot/shim in Gentoo (15.8 and 16.1) installs /usr/share/shim/BOOTX64.EFI. Only
# shimx64.efi was looked for, so it was never found, and with Secure Boot on the finished
# system did not start. In other packages it is shimx64.efi.
_find_shim() {
    local dir found
    for dir in /usr/share/shim /usr/lib/shim /usr/lib64/shim /usr/share/shim-signed /usr/lib/shim-signed; do
        [[ -d "${SYS_ROOT:-}${dir}" ]] || continue
        found=$(find -L "${SYS_ROOT:-}${dir}" -type f \( -iname 'shimx64.efi' -o -iname 'bootx64.efi' \) 2>/dev/null | LC_ALL=C sort) || true
        if [[ -n "${found}" ]]; then echo "${found%%$'\n'*}"; return 0; fi
    done
}

# _setup_shim — Install shim and signed GRUB on ESP
_setup_shim() {
    local key_dir="$1"
    local priv="${key_dir}/MOK.priv"
    local cert="${key_dir}/MOK.pem"
    local efi_dir="/efi/EFI/gentoo"

    mkdir -p "${efi_dir}"

    local shim_src mm_src=""
    shim_src=$(_find_shim)
    if [[ -z "${shim_src}" ]] && ! compgen -G "${SYS_ROOT:-}/var/db/pkg/sys-boot/shim-*" >/dev/null; then
        ewarn "sys-boot/shim package not installed — retrying emerge"
        try "Re-installing shim" emerge --quiet --usepkg=n sys-boot/shim || true
        shim_src=$(_find_shim)
    fi

    if [[ -n "${shim_src}" ]]; then
        local shimdir
        shimdir=$(dirname "${shim_src}")
        mm_src="${shimdir}/mmx64.efi"
        einfo "Found shim at: ${shim_src}"
    fi

    if [[ -z "${shim_src}" ]]; then
        ewarn "shim EFI binary not found — Secure Boot chainloading may not work"
        ewarn "Manual fix post-install: emerge sys-boot/shim, cp /usr/share/shim/BOOTX64.EFI"
        ewarn "  to ${efi_dir}/shimx64.efi, efibootmgr --create with shim loader"
        return 0
    fi

    # Copy shim and MokManager to ESP
    cp "${shim_src}" "${efi_dir}/shimx64.efi"
    [[ -f "${mm_src}" ]] && cp "${mm_src}" "${efi_dir}/mmx64.efi"

    # Sign GRUB with our MOK key
    local grub_efi="${efi_dir}/grubx64.efi"
    if [[ -f "${grub_efi}" ]]; then
        try "Signing GRUB" \
            sbsign --key "${priv}" --cert "${cert}" --output "${grub_efi}" "${grub_efi}"
    fi

    _ensure_shim_entry

    einfo "Shim installed on ESP"
}

# _ensure_shim_entry — The firmware starts shim from THIS ESP, before anything else
#
# With Secure Boot on it is the only loader the firmware accepts: the entry "Gentoo"
# points to a GRUB signed with our own key. Without this one the computer does not start,
# and there is no MokManager to repair it with. An ESP on eMMC (/dev/mmcblk0p1) used to be
# passed over without a word (gentoo#11).
_ensure_shim_entry() {
    if [[ "${DRY_RUN:-0}" == "1" ]]; then return 0; fi
    local loader='\EFI\gentoo\shimx64.efi' number disk old new entry
    number=$(_esp_partition_number)
    disk=$(whole_disk_of "${ESP_PARTITION:-}")
    [[ -n "${number}" ]] || return 0
    # Made anew, because a new one is put first in the order. The old ones go only when it
    # is there, and only ours: other installations have entries with the same name.
    old=$(_efi_entries_here | grep -iF "${loader}") || old=""
    try "Creating Secure Boot EFI entry" \
        efibootmgr -q -c -d "${disk}" -p "${number}" -L "Gentoo (Secure Boot)" -l "${loader}"
    new=$(_efi_entries_here | grep -iF "${loader}") || new=""
    [[ "$(grep -c . <<< "${new}")" -gt "$(grep -c . <<< "${old}")" ]] || return 0
    while IFS= read -r entry; do
        if [[ "${entry}" =~ ^Boot([0-9A-Fa-f]{4}) ]]; then
            efibootmgr -q -b "${BASH_REMATCH[1]}" -B 2>/dev/null || true
        fi
    done <<< "${old}"
}

# _verify_shim_entry — Last step of the phase, also when no shim was found at all
_verify_shim_entry() {
    if [[ "${DRY_RUN:-0}" == "1" ]]; then return 0; fi
    local loader='\EFI\gentoo\shimx64.efi' number disk entries
    if ! entries=$(_efi_entries_here); then
        ewarn "Cannot check whether the firmware has an entry for shim. Before you switch Secure Boot on, look for 'Gentoo (Secure Boot)' in: efibootmgr"
        return 0
    fi
    if grep -iF "${loader}" <<< "${entries}" >/dev/null; then
        einfo "Gentoo (Secure Boot) EFI entry present"
        return 0
    fi
    number=$(_esp_partition_number)
    disk=$(whole_disk_of "${ESP_PARTITION:-}")
    eerror "There is no UEFI boot entry for shim: with Secure Boot on, this computer will NOT start."
    eerror "Leave Secure Boot off until you have added it: efibootmgr -c -d ${disk:-DISK} -p ${number:-NUMBER} -L 'Gentoo (Secure Boot)' -l '${loader}'"
    # Shown again in the last window
    if [[ -n "${SKIPPED_LOG:-}" ]]; then
        { printf '%s\t%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
            "UEFI boot entry for Secure Boot: leave Secure Boot off until it is added" >> "${SKIPPED_LOG}"; } 2>/dev/null || true
    fi
}

# _enroll_mok — Queue MOK key for enrollment at next reboot
_enroll_mok() {
    local key_dir="$1"
    local der="${key_dir}/MOK.der"

    if ! command -v mokutil &>/dev/null; then
        ewarn "mokutil not available — manual MOK enrollment required"
        return 0
    fi

    # Generate password hash for MOK enrollment (password: gentoo)
    # mokutil --import prompts for password — use --hash-file to automate
    local pw_hash_file
    pw_hash_file=$(mktemp /tmp/mok-pw-hash.XXXXXX)
    mokutil --generate-hash=gentoo > "${pw_hash_file}" 2>/dev/null || true

    if [[ -s "${pw_hash_file}" ]]; then
        # mokutil --import may fail when Secure Boot is disabled in firmware
        # (EFI variables not writable). This is expected — enrollment happens
        # via MokManager at first boot instead. Never abort on failure here.
        if mokutil --import "${der}" --hash-file "${pw_hash_file}" 2>/dev/null; then
            einfo "MOK queued for enrollment (password: gentoo)"
        else
            ewarn "mokutil --import failed (expected if Secure Boot is disabled)"
            ewarn "MOK enrollment will happen via MokManager at first boot"
        fi
        rm -f "${pw_hash_file}"
        if ! is_secureboot_active; then
            ewarn "Secure Boot is disabled — after enabling in BIOS/UEFI:"
            ewarn "  MokManager will appear -> Enroll MOK -> password: gentoo"
        fi
    else
        rm -f "${pw_hash_file}"
        ewarn "Could not generate MOK password hash — manual enrollment required"
        ewarn "MokManager will appear at first boot -> Enroll key from disk"
    fi
}
