#!/usr/bin/env bash
# config.sh — Save/load configuration using ${VAR@Q} quoting
source "${LIB_DIR}/protection.sh"

# config_save — Serialize all CONFIG_VARS to a sourceable bash file
config_save() {
    local file="${1:-${CONFIG_FILE}}"
    local dir
    dir="$(dirname "${file}")"
    mkdir -p "${dir}"

    # A new file put in place of the old one: this may be the only copy on the disk
    # being installed, and a crash in the middle of writing would leave half of it.
    # mktemp makes it 0600 — it contains password hashes.
    local new
    new=$(mktemp "${file}.XXXXXX") || return 1
    (
        {
            echo "#!/usr/bin/env bash"
            echo "# Gentoo TUI Installer configuration"
            echo "# Generated: $(date -Iseconds)"
            echo "# Version: ${INSTALLER_VERSION}"
            echo ""

            local var
            for var in "${CONFIG_VARS[@]}"; do
                if [[ -n "${!var+x}" ]]; then
                    # Use ${VAR@Q} for safe quoting
                    echo "${var}=${!var@Q}"
                fi
            done
        } > "${new}"
    )
    sync "${new}" 2>/dev/null || sync
    mv -f "${new}" "${file}"

    einfo "Configuration saved to ${file}"
}

# config_load — Load configuration from file
config_load() {
    local file="${1:-${CONFIG_FILE}}"

    if [[ ! -f "${file}" ]]; then
        eerror "Configuration file not found: ${file}"
        return 1
    fi

    # Build a filtered file with only known CONFIG_VARS assignments
    local safe_file
    safe_file=$(mktemp "${TMPDIR:-/tmp}/gentoo-config-safe.XXXXXX")

    local line_num=0
    while IFS= read -r line; do
        (( line_num++ )) || true
        # Pass through comments and empty lines
        if [[ "${line}" =~ ^[[:space:]]*# ]] || [[ "${line}" =~ ^[[:space:]]*$ ]] || [[ "${line}" =~ ^#! ]]; then
            echo "${line}" >> "${safe_file}"
            continue
        fi

        # Must be a known variable assignment
        local var_name
        var_name="${line%%=*}"
        var_name="${var_name%%[[:space:]]*}"

        local found=0
        local known_var
        for known_var in "${CONFIG_VARS[@]}"; do
            if [[ "${var_name}" == "${known_var}" ]]; then
                found=1
                break
            fi
        done

        if [[ ${found} -eq 0 ]]; then
            ewarn "Unknown variable at line ${line_num}: ${var_name} (skipping)"
            continue
        fi
        echo "${line}" >> "${safe_file}"
    done < "${file}"

    # Source the filtered file (only known variables)
    # shellcheck disable=SC1090
    source "${safe_file}"
    rm -f "${safe_file}"

    # A btrfs config that never set a layout (a hand-written preset, or the preset
    # skip jumping over the filesystem screen) would reach mount_filesystems with
    # no subvolumes and fail on `mount -o subvol=@` right after mkfs. Unset means
    # "never chosen", so take the default; an explicit empty value is kept.
    if [[ "${FILESYSTEM:-}" == "btrfs" && -z "${BTRFS_SUBVOLUMES+x}" ]]; then
        BTRFS_SUBVOLUMES="${BTRFS_DEFAULT_SUBVOLUMES}"
        export BTRFS_SUBVOLUMES
        einfo "No btrfs subvolume layout in ${file} — using the default"
    fi

    einfo "Configuration loaded from ${file}"
}

# config_get — Get a config variable value (for external scripts)
config_get() {
    local var="$1"
    echo "${!var:-}"
}

# config_set — Set a config variable
config_set() {
    local var="$1" value="$2"

    # Validate variable name is in CONFIG_VARS
    local found=0
    local known_var
    for known_var in "${CONFIG_VARS[@]}"; do
        if [[ "${var}" == "${known_var}" ]]; then
            found=1
            break
        fi
    done

    if [[ ${found} -eq 0 ]]; then
        ewarn "Setting unknown config variable: ${var}"
    fi

    printf -v "${var}" '%s' "${value}"
    # ${var?} is shellcheck's quiet form for an indirect export (SC2163);
    # printf -v above guarantees the variable exists, so it never fires.
    export "${var?}"
}

# config_dump — Print current configuration to stdout
config_dump() {
    local var
    for var in "${CONFIG_VARS[@]}"; do
        if [[ -n "${!var+x}" ]]; then
            echo "${var}=${!var@Q}"
        fi
    done
}

# config_diff — Compare two config files, showing differences
config_diff() {
    local file1="$1" file2="$2"
    diff --unified=0 \
        <(sort "${file1}" | grep -v '^#' | grep -v '^$') \
        <(sort "${file2}" | grep -v '^#' | grep -v '^$') || true
}

# validate_config — Check configuration consistency before installation
# Prints error messages to stdout. Returns 0 if valid, 1 if errors found.
validate_config() {
    local -a errors=()

    # --- Required variables (must be non-empty) ---
    local -a required=(
        INIT_SYSTEM TARGET_DISK FILESYSTEM HOSTNAME TIMEZONE LOCALE
        KERNEL_TYPE GPU_VENDOR DESKTOP_TYPE "${ACCOUNT_VARS[@]}"
    )
    local var
    for var in "${required[@]}"; do
        if [[ -z "${!var:-}" ]]; then
            errors+=("${var} is required but not set")
        fi
    done

    # --- Enum validation (only check if non-empty) ---
    if [[ -n "${INIT_SYSTEM:-}" ]] && \
       [[ "${INIT_SYSTEM}" != "systemd" && "${INIT_SYSTEM}" != "openrc" ]]; then
        errors+=("INIT_SYSTEM='${INIT_SYSTEM}' — must be systemd or openrc")
    fi

    if [[ -n "${PARTITION_SCHEME:-}" ]] && \
       [[ "${PARTITION_SCHEME}" != "auto" && "${PARTITION_SCHEME}" != "dual-boot" && "${PARTITION_SCHEME}" != "manual" ]]; then
        errors+=("PARTITION_SCHEME='${PARTITION_SCHEME}' — must be auto, dual-boot, or manual")
    fi

    if [[ -n "${FILESYSTEM:-}" ]] && \
       [[ "${FILESYSTEM}" != "ext4" && "${FILESYSTEM}" != "btrfs" && "${FILESYSTEM}" != "xfs" ]]; then
        errors+=("FILESYSTEM='${FILESYSTEM}' — must be ext4, btrfs, or xfs")
    fi

    if [[ -n "${DESKTOP_TYPE:-}" ]] && \
       [[ "${DESKTOP_TYPE}" != "plasma" && "${DESKTOP_TYPE}" != "gnome" && "${DESKTOP_TYPE}" != "none" ]]; then
        errors+=("DESKTOP_TYPE='${DESKTOP_TYPE}' — must be plasma, gnome, or none")
    fi

    if [[ -n "${SWAP_TYPE:-}" ]] && \
       [[ "${SWAP_TYPE}" != "zram" && "${SWAP_TYPE}" != "partition" && "${SWAP_TYPE}" != "file" && "${SWAP_TYPE}" != "none" ]]; then
        errors+=("SWAP_TYPE='${SWAP_TYPE}' — must be zram, partition, file, or none")
    fi

    if [[ -n "${KERNEL_TYPE:-}" ]] && \
       [[ "${KERNEL_TYPE}" != "dist-kernel" && "${KERNEL_TYPE}" != "genkernel" && \
          "${KERNEL_TYPE}" != "surface-kernel" && "${KERNEL_TYPE}" != "surface-genkernel" ]]; then
        errors+=("KERNEL_TYPE='${KERNEL_TYPE}' — must be dist-kernel, genkernel, surface-kernel, or surface-genkernel")
    fi

    if [[ -n "${GPU_VENDOR:-}" ]] && \
       [[ "${GPU_VENDOR}" != "nvidia" && "${GPU_VENDOR}" != "amd" && "${GPU_VENDOR}" != "intel" && "${GPU_VENDOR}" != "none" && "${GPU_VENDOR}" != "unknown" ]]; then
        errors+=("GPU_VENDOR='${GPU_VENDOR}' — must be nvidia, amd, intel, none, or unknown")
    fi

    # --- Format validation ---
    # Hostname: RFC 1123 (same regex as system.sh)
    if [[ -n "${HOSTNAME:-}" ]] && \
       [[ ! "${HOSTNAME}" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; then
        errors+=("HOSTNAME='${HOSTNAME}' — invalid (RFC 1123: alphanumeric + hyphens, 1-63 chars)")
    fi

    # Locale: xx_XX.UTF-8
    if [[ -n "${LOCALE:-}" ]] && \
       [[ ! "${LOCALE}" =~ ^[a-z]{2}_[A-Z]{2}\.UTF-8$ ]]; then
        errors+=("LOCALE='${LOCALE}' — must match xx_XX.UTF-8 format")
    fi

    # --- Block device checks (skip in DRY_RUN) ---
    if [[ "${DRY_RUN:-0}" != "1" ]]; then
        if [[ -n "${TARGET_DISK:-}" && "${PARTITION_SCHEME:-auto}" != "manual" ]] && \
           [[ ! -b "${TARGET_DISK}" ]]; then
            errors+=("TARGET_DISK='${TARGET_DISK}' — block device does not exist")
        fi

        if [[ "${PARTITION_SCHEME:-}" == "dual-boot" && "${ESP_REUSE:-no}" == "yes" ]] && \
           [[ -n "${ESP_PARTITION:-}" && ! -b "${ESP_PARTITION}" ]]; then
            errors+=("ESP_PARTITION='${ESP_PARTITION}' — block device does not exist")
        fi

        if [[ "${PARTITION_SCHEME:-}" == "dual-boot" ]] && \
           [[ -n "${ROOT_PARTITION:-}" && ! -b "${ROOT_PARTITION}" ]]; then
            errors+=("ROOT_PARTITION='${ROOT_PARTITION}' — block device does not exist")
        fi
    fi

    # Same reason as in cleanup_target_disk: --config and --resume never run
    # hardware detection, so without this the check below has nothing to compare.
    if declare -f ensure_live_medium_detected &>/dev/null; then
        ensure_live_medium_detected
    fi

    # The installer's own medium is never a valid target: partitioning it
    # destroys the running installer. The wizard refuses it too, but a preset or
    # --config reaches validation without passing through that screen. The manual scheme
    # partitions nothing, and the disk with the running Linux can have room for a second.
    if [[ -n "${LIVE_MEDIUM_DISK:-}" && "${TARGET_DISK:-}" == "${LIVE_MEDIUM_DISK}" && "${PARTITION_SCHEME:-auto}" != "manual" ]] && \
       [[ "${LIVE_MEDIUM_OVERRIDE_DISK:-}" != "${TARGET_DISK:-}" ]]; then
        errors+=("TARGET_DISK='${TARGET_DISK}' — this is the medium the installer booted from")
    fi

    # --- Cross-field logic ---
    # A partition that exists has its size
    if [[ ( "${SWAP_TYPE:-}" == "partition" && -z "${SWAP_PARTITION:-}" ) || "${SWAP_TYPE:-}" == "file" ]] && \
       [[ -z "${SWAP_SIZE_MIB:-}" || "${SWAP_SIZE_MIB:-0}" -le 0 ]]; then
        errors+=("SWAP_TYPE=${SWAP_TYPE} requires SWAP_SIZE_MIB > 0")
    fi

    if [[ "${PARTITION_SCHEME:-}" == "dual-boot" ]] && \
       [[ -z "${ESP_PARTITION:-}" ]]; then
        errors+=("PARTITION_SCHEME=dual-boot requires ESP_PARTITION to be set")
    fi

    if [[ -n "${SHRINK_PARTITION:-}" ]]; then
        if [[ -n "${SHRINK_PARTITION_FSTYPE:-}" ]] && \
           [[ "${SHRINK_PARTITION_FSTYPE}" != "ntfs" && "${SHRINK_PARTITION_FSTYPE}" != "ext4" && "${SHRINK_PARTITION_FSTYPE}" != "btrfs" ]]; then
            errors+=("SHRINK_PARTITION_FSTYPE='${SHRINK_PARTITION_FSTYPE}' — must be ntfs, ext4, or btrfs")
        fi
        if [[ -z "${SHRINK_NEW_SIZE_MIB:-}" || "${SHRINK_NEW_SIZE_MIB:-0}" -le 0 ]]; then
            errors+=("SHRINK_PARTITION set requires SHRINK_NEW_SIZE_MIB > 0")
        fi
    fi

    # --- Output ---
    if [[ ${#errors[@]} -gt 0 ]]; then
        local err
        for err in "${errors[@]}"; do
            echo "- ${err}"
        done
        return 1
    fi

    return 0
}

# require_valid_config — For --install, which goes past the wizard and its summary
#
# validate_config was called by the summary alone, so a file with FILESYSTEM='ext5', or
# without a password, went on to a disk that was then erased (gentoo#18). Not for
# --resume: what it reads back from the disk has no password hashes.
require_valid_config() {
    local errors
    # Only the wizard looks for it, and it is this computer that is being installed
    if [[ -z "${GPU_VENDOR:-}" ]]; then detect_gpu || true; fi
    errors=$(validate_config) && return 0
    die "This configuration cannot be installed. Nothing was changed."$'\n'"${errors}"$'\n'"Correct the file, or run ./install.sh for the wizard."
}
