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

# _config_plain_lines <file> — Its assignments to known variables, safe to source
#
# The file can be somebody else's preset and the installer runs as root, so the value
# must be text and nothing else: what config_save writes ('…' and $'…'), "…" with
# nothing to expand in it, or a plain word. Checking the name alone let
# HOSTNAME="$(command)" through (gentoo#27). Returns 1 when any line is not like that.
#
# Blank means space and tab here, not [[:space:]]: to bash a CR is part of the word, so
# after it "#" starts no comment. Comments are not passed on at all.
_config_plain_lines() {
    local file="$1" line name bad=0 line_num=0
    local q="'" value assignment
    value="([[:alnum:]_@%+=:,./^-]|\\\\${q}|${q}[^${q}]*${q}|[\$]${q}([^${q}\\\\]|\\\\.)*${q}|\"[^\"\$\`\\\\]*\")*"
    assignment="^[ "$'\t'"]*(export[ "$'\t'"]+)?([A-Z_][A-Z0-9_]*)=(${value})([ "$'\t'"]+#.*)?[ "$'\t'"]*\$"

    while IFS= read -r line || [[ -n "${line}" ]]; do
        (( line_num++ )) || true
        line="${line%$'\r'}"     # a file saved on Windows
        if [[ "${line}" =~ ^[[:space:]]*(#|$) ]]; then continue; fi

        name="${line#"${line%%[![:space:]]*}"}"
        if [[ "${name}" =~ ^export[[:space:]]+(.*)$ ]]; then name="${BASH_REMATCH[1]}"; fi
        name="${name%%[!A-Za-z0-9_]*}"
        if [[ " ${RETIRED_VARS[*]} " == *" ${name} "* ]]; then
            if [[ "${name}" == ENABLE_NOCTALIA && "${line#*=}" =~ ^[\"\']?yes ]]; then
                ewarn "Noctalia is no longer installed by this installer (line ${line_num} skipped). There is Hyprland or niri instead, among the extra packages"
            fi
        elif [[ " ${CONFIG_VARS[*]} " != *" ${name} "* ]]; then
            ewarn "Unknown variable at line ${line_num}: ${name} (skipping)"
        elif [[ "${line}" =~ ${assignment} ]]; then
            printf '%s=%s\n' "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
        else
            eerror "Line ${line_num} of ${file}: the value of ${name} is not plain text. Write it in single quotes, without \$( ) and variables"
            bad=1
        fi
    done < "${file}"
    return "${bad}"
}

# _config_values_fit <plain lines> — Do the values stay text where they are used?
#
# Sizes are compared as numbers, and bash works those out, a command in an index
# included. Others end up in /etc/conf.d, /etc/default/grub or make.conf, which the
# installed system reads as shell. So: digits, or nothing a shell acts on. A hash goes to
# chpasswd as "user:hash", where a second line would set the password of root. Panel
# settings go on the kernel command line, where a space starts another parameter. Free
# text (names of systems and devices) never gets into such a place.
_config_values_fit() {
    local name value bad=0
    (
        # shellcheck disable=SC1090  # assignments of plain text only, and in a subshell
        source "$1"
        while IFS='=' read -r name _; do
            value="${!name}"
            case "${name}" in
                SWAP_SIZE_MIB|SHRINK_NEW_SIZE_MIB)
                    if [[ "${value}" =~ ^(0|[1-9][0-9]*)?$ ]]; then continue; fi
                    eerror "${name} has to be a number" ;;
                *_PASSWORD_HASH)
                    if [[ "${value}" =~ ^[]A-Za-z0-9./\$=,\!*_[-]*$ ]]; then continue; fi
                    eerror "${name} has to be a password hash" ;;
                UMPC_PANEL_ORIENTATION|UMPC_VIDEO_CONNECTOR|UMPC_FBCON_ROTATE)
                    if [[ "${value}" =~ ^[A-Za-z0-9_.-]*$ ]]; then continue; fi
                    eerror "${name} has to be one plain word" ;;
                DETECTED_OSES_SERIALIZED|*_DEVICE_NAME|*_MODEL|UMPC_VENDOR)
                    continue ;;
                *)  if [[ "${value}" != *[\$\`\"\\\'[:cntrl:]]* ]]; then continue; fi
                    eerror "${name} must not contain quotes, \$, \`, \\ or control characters" ;;
            esac
            bad=1
        done < "$1"
        exit "${bad}"
    )
}

# config_can_be_loaded — Would config_load take the present values? Says which it would not
config_can_be_loaded() {
    local plain rc=0
    plain=$(mktemp "${TMPDIR:-/tmp}/gentoo-config-check.XXXXXX") || return 0
    config_dump > "${plain}"
    _config_values_fit "${plain}" || rc=1
    rm -f "${plain}"
    return "${rc}"
}

# config_is_ours <file> — Was it put there by root, or by whoever runs this?
#
# The file of a fixed name in /tmp can be anybody's, and plain values are enough for harm:
# another disk, the hash of somebody else's password. sudo and doas say who has asked, so
# --configure as a user and then "sudo ./install.sh --install" works.
config_is_ours() {
    local mode owner asked="${SUDO_UID:-}"
    [[ -f "$1" && ! -L "$1" ]] || return 1
    read -r mode _ owner _ <<< "$(command ls -ldn -- "$1" 2>/dev/null)" || return 1
    if [[ "${mode:5:1}" == "w" || "${mode:8:1}" == "w" ]]; then return 1; fi     # others can write to it
    if [[ -z "${asked}" && -n "${DOAS_USER:-}" ]]; then asked=$(id -u "${DOAS_USER}" 2>/dev/null) || asked=""; fi
    if [[ "${owner}" == "0" || "${owner}" == "${EUID}" ]]; then return 0; fi
    [[ "${EUID}" == "0" && -n "${asked}" && "${owner}" == "${asked}" ]]
}

# require_own_config — Stop at a config nobody has named and somebody else has written
#
# At one that is not there, too: somebody could put it there before it is read. Once it is
# ours, nobody else can replace it: /tmp is sticky.
require_own_config() {
    if config_is_ours "${CONFIG_FILE}"; then return 0; fi
    if [[ ! -e "${CONFIG_FILE}" && ! -L "${CONFIG_FILE}" ]]; then
        die "Configuration file not found: ${CONFIG_FILE}. Make one with ./install.sh --configure, or name yours: --config FILE"
    fi
    die "${CONFIG_FILE} was not written by root or by you, or others can change it. Nothing was changed. If it is the one you want, look into it and name it: ./install.sh --install --config ${CONFIG_FILE}"
}

# config_load — Load configuration from file
config_load() {
    local file="${1:-${CONFIG_FILE}}"

    if [[ ! -f "${file}" ]]; then
        eerror "Configuration file not found: ${file}"
        return 1
    fi

    # Only what has passed the check is sourced, and nothing of the file is taken when
    # a single line has not: half a configuration is worse than none.
    local safe_file
    safe_file=$(mktemp "${TMPDIR:-/tmp}/gentoo-config-safe.XXXXXX")
    if ! _config_plain_lines "${file}" > "${safe_file}" || ! _config_values_fit "${safe_file}"; then
        rm -f "${safe_file}"
        eerror "Nothing was loaded from ${file}"
        return 1
    fi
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

    # They come next to a desktop, which brings the USE flags, the login screen and sound
    if [[ "${DESKTOP_TYPE:-}" == "none" ]]; then
        for var in ENABLE_HYPRLAND ENABLE_NIRI; do
            if [[ "${!var:-no}" == "yes" ]]; then
                errors+=("${var}='yes' needs DESKTOP_TYPE plasma or gnome, not none")
            fi
        done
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

    # What config_load refuses. The process in the chroot loads the values typed into the
    # wizard with it, and by then the disk has been partitioned.
    local line
    while IFS= read -r line; do errors+=("${line#*] }"); done < <(config_can_be_loaded 2>&1 || true)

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
       [[ ! "${SWAP_SIZE_MIB:-}" =~ ^[1-9][0-9]*$ ]]; then    # not -le: that would work out a[$(…)]
        errors+=("SWAP_TYPE=${SWAP_TYPE} requires SWAP_SIZE_MIB > 0")
    fi

    # With --resume it is on the disk already, and the wizard could not change it
    if [[ "${FILESYSTEM:-}" == "btrfs" && "${MODE:-}" != "resume" ]]; then
        local layout
        layout=$(btrfs_layout_problem "${BTRFS_SUBVOLUMES-${BTRFS_DEFAULT_SUBVOLUMES}}")
        if [[ -n "${layout}" ]]; then errors+=("BTRFS_SUBVOLUMES='${BTRFS_SUBVOLUMES}' — ${layout}"); fi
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
        if [[ ! "${SHRINK_NEW_SIZE_MIB:-}" =~ ^[1-9][0-9]*$ ]]; then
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
