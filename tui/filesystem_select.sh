#!/usr/bin/env bash
# tui/filesystem_select.sh — Filesystem selection: ext4 / btrfs / XFS
source "${LIB_DIR}/protection.sh"

screen_filesystem_select() {
    # In manual mode, detect filesystem from already-formatted partition
    if [[ "${PARTITION_SCHEME:-}" == "manual" && -n "${ROOT_PARTITION:-}" ]]; then
        local detected_fs
        detected_fs=$(blkid -o value -s TYPE "${ROOT_PARTITION}" 2>/dev/null) || true
        if [[ -n "${detected_fs}" ]]; then
            FILESYSTEM="${detected_fs}"
            export FILESYSTEM
            einfo "Detected filesystem on ${ROOT_PARTITION}: ${FILESYSTEM}"

            # For btrfs, ask about subvolumes even in manual mode
            if [[ "${FILESYSTEM}" == "btrfs" ]]; then
                local create=0
                dialog_yesno "Btrfs Subvolumes" \
                    "Detected btrfs on ${ROOT_PARTITION}.\n\n\
Create default subvolumes?\n\n\
  @           -> /\n\
  @home       -> /home\n\
  @var-log    -> /var/log\n\
  @snapshots  -> /.snapshots\n\n\
Select No to skip subvolume creation." || create=$?
                if [[ ${create} -gt 1 ]]; then return "${TUI_BACK}"; fi
                BTRFS_SUBVOLUMES=""
                if [[ ${create} -eq 0 ]]; then BTRFS_SUBVOLUMES="${BTRFS_DEFAULT_SUBVOLUMES}"; fi
                export BTRFS_SUBVOLUMES
            fi

            return "${TUI_NEXT}"
        fi
    fi

    local current="${FILESYSTEM:-ext4}"
    local on_ext4="off" on_btrfs="off" on_xfs="off"
    case "${current}" in
        ext4)  on_ext4="on" ;;
        btrfs) on_btrfs="on" ;;
        xfs)   on_xfs="on" ;;
    esac

    local choice
    choice=$(dialog_radiolist "Root Filesystem" \
        "ext4"  "ext4 — stable, proven, recommended for beginners" "${on_ext4}" \
        "btrfs" "btrfs — snapshots, subvolumes, compression" "${on_btrfs}" \
        "xfs"   "XFS — high performance, good for large files" "${on_xfs}") \
        || return "${TUI_BACK}"

    if [[ -z "${choice}" ]]; then
        return "${TUI_BACK}"
    fi

    FILESYSTEM="${choice}"
    export FILESYSTEM

    # Btrfs subvolumes configuration
    if [[ "${FILESYSTEM}" == "btrfs" ]]; then
        BTRFS_SUBVOLUMES="${BTRFS_DEFAULT_SUBVOLUMES}"

        local defaults=0
        dialog_yesno "Btrfs Subvolumes" \
            "The following btrfs subvolumes will be created:\n\n\
  @           -> /\n\
  @home       -> /home\n\
  @var-log    -> /var/log\n\
  @snapshots  -> /.snapshots\n\n\
Use these defaults?" || defaults=$?
        if [[ ${defaults} -gt 1 ]]; then return "${TUI_BACK}"; fi    # Esc is not a "no"
        if [[ ${defaults} -eq 1 ]]; then
            local custom="${BTRFS_SUBVOLUMES}" problem
            while true; do
                custom=$(dialog_inputbox "Custom Subvolumes" \
                    "Enter subvolumes (format: name:mountpoint pairs, colon-separated).\n\
The root is always @:/, the others are up to you.\n\
Example: @:/:@home:/home:@var-log:/var/log\n\n\
Empty = no subvolumes." \
                    "${custom}") || return "${TUI_BACK}"
                problem=$(btrfs_layout_problem "${custom}")
                if [[ -z "${problem}" ]]; then break; fi
                dialog_msgbox "Not a Layout" "${custom}\n\n${problem}" || true
            done
            BTRFS_SUBVOLUMES="${custom}"
        fi

        export BTRFS_SUBVOLUMES
    else
        BTRFS_SUBVOLUMES=""
        export BTRFS_SUBVOLUMES
    fi

    einfo "Filesystem: ${FILESYSTEM}"
    return "${TUI_NEXT}"
}
