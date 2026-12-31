#!/usr/bin/env bash
# preset.sh — Export/import presets with hardware overlay
source "${LIB_DIR}/protection.sh"

# Hardware-specific variables that should be re-detected, not imported
readonly -a PRESET_HW_VARS=(
    CPU_MARCH
    CPU_FLAGS
    GPU_VENDOR
    GPU_DEVICE_ID
    GPU_DEVICE_NAME
    GPU_DRIVER
    GPU_USE_NVIDIA_OPEN
    VIDEO_CARDS
    HYBRID_GPU
    IGPU_VENDOR
    IGPU_DEVICE_NAME
    DGPU_VENDOR
    DGPU_DEVICE_NAME
    ASUS_ROG_DETECTED
    TARGET_DISK
    ESP_PARTITION
    ROOT_PARTITION
    SWAP_PARTITION
    ROOT_UUID
    ESP_UUID
    SWAP_UUID
    ESP_REUSE
)

# preset_export — Save configuration as a portable preset
preset_export() {
    local file="$1"
    local dir
    dir="$(dirname "${file}")"
    mkdir -p "${dir}"

    # The preset carries password hashes. chmod as well as umask: the file may
    # exist already, and then umask does not apply.
    ( umask 077; : >> "${file}" )
    chmod 600 "${file}" 2>/dev/null || true

    {
        echo "#!/usr/bin/env bash"
        echo "# Gentoo TUI Installer Preset"
        echo "# Exported: $(date -Iseconds)"
        echo "# Version: ${INSTALLER_VERSION}"
        echo "# Host: $(hostname 2>/dev/null || echo unknown)"
        echo "#"
        echo "# Hardware-specific values (will be re-detected on import):"
        local hw_var
        for hw_var in "${PRESET_HW_VARS[@]}"; do
            if [[ -n "${!hw_var+x}" ]]; then
                echo "# ${hw_var}=${!hw_var@Q}"
            fi
        done
        echo ""
        echo "# --- Portable configuration ---"

        local var
        for var in "${CONFIG_VARS[@]}"; do
            # Skip hardware-specific vars
            local is_hw=0
            for hw_var in "${PRESET_HW_VARS[@]}"; do
                if [[ "${var}" == "${hw_var}" ]]; then
                    is_hw=1
                    break
                fi
            done
            [[ ${is_hw} -eq 1 ]] && continue

            if [[ -n "${!var+x}" ]]; then
                echo "${var}=${!var@Q}"
            fi
        done
    } > "${file}"

    einfo "Preset exported to ${file}"
}

# preset_import — Load a preset and re-detect hardware
preset_import() {
    local file="$1"

    if [[ ! -f "${file}" ]]; then
        eerror "Preset file not found: ${file}"
        return 1
    fi

    # Save current hardware values
    local -A saved_hw=()
    local hw_var
    for hw_var in "${PRESET_HW_VARS[@]}"; do
        if [[ -n "${!hw_var+x}" ]]; then
            saved_hw["${hw_var}"]="${!hw_var}"
        fi
    done

    # Load preset (only non-hardware values)
    config_load "${file}" || return 1

    # Restore hardware values (re-detected values take priority)
    for hw_var in "${PRESET_HW_VARS[@]}"; do
        if [[ -n "${saved_hw[${hw_var}]+x}" ]]; then
            printf -v "${hw_var}" '%s' "${saved_hw[${hw_var}]}"
            export "${hw_var?}"
        fi
    done

    einfo "Preset imported from ${file}"
    einfo "Hardware-specific values preserved from current detection"
}

# preset_compare — Compare preset with current config, return differences
preset_compare() {
    local file="$1"
    local -A preset_vals=()

    # Read preset values
    while IFS='=' read -r key value; do
        [[ "${key}" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${key}" ]] && continue
        key="${key%%[[:space:]]*}"
        preset_vals["${key}"]="${value}"
    done < "${file}"

    # Compare
    local var
    for var in "${CONFIG_VARS[@]}"; do
        local current="${!var:-}"
        local preset="${preset_vals[${var}]:-}"

        if [[ "${current}" != "${preset}" ]]; then
            echo "DIFF: ${var}: preset='${preset}' current='${current}'"
        fi
    done
}
