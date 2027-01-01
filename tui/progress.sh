#!/usr/bin/env bash
# tui/progress.sh — Installation progress screen with live log preview
source "${LIB_DIR}/protection.sh"

# Phase definitions: "phase_name|description"
readonly -a INSTALL_PHASES=(
    "preflight|Preflight checks"
    "disks|Partitioning and formatting disk"
    "stage3_download|Downloading stage3 tarball (~700 MB)"
    "stage3_verify|Verifying stage3 integrity"
    "stage3_extract|Extracting stage3 tarball"
    "portage_preconfig|Configuring Portage"
    "chroot|Installing system (this will take a while)"
)

# 1 = the disk holds an installation being continued: mount it, never partition it
_KEEP_DISK=0

# _save_config_to_target — Persist config file to target disk for --resume recovery
_save_config_to_target() {
    if [[ -n "${MOUNTPOINT:-}" ]] && mountpoint -q "${MOUNTPOINT}" 2>/dev/null; then
        # Device names change between boots, UUIDs do not
        ROOT_UUID=$(get_uuid "${ROOT_PARTITION:-}") || ROOT_UUID=""
        ESP_UUID=$(get_uuid "${ESP_PARTITION:-}") || ESP_UUID=""
        SWAP_UUID=""
        if [[ "${SWAP_TYPE:-}" == "partition" ]]; then
            SWAP_UUID=$(get_uuid "${SWAP_PARTITION:-}") || SWAP_UUID=""
        fi
        export ROOT_UUID ESP_UUID SWAP_UUID
        config_save "${MOUNTPOINT}${CONFIG_ON_TARGET}"
    fi
}

# _past_disks_phase — did the run these checkpoints come from get to the disk?
# Any later checkpoint proves it, also when `disks` itself is missing.
_past_disks_phase() {
    local cp_name
    for cp_name in "${CHECKPOINTS[@]}"; do
        if [[ "${cp_name}" != "preflight" ]] && checkpoint_reached "${cp_name}"; then return 0; fi
    done
    return 1
}

# _require_kept_disk — Stop unless the installation being continued is mounted
#
# Not being able to look at it is a reason to stop, never to format it. Going on
# would also validate the checkpoints against an empty directory and drop them,
# and then every phase would run again over a finished system.
_require_kept_disk() {
    [[ "${DRY_RUN:-0}" != "1" ]] || return 0
    if same_device "$(_mounted_root_device)" "${ROOT_PARTITION:-}"; then return 0; fi
    die "The interrupted installation on '${ROOT_PARTITION:-?}' cannot be mounted. Nothing was changed. To install from scratch, run ./install.sh"
}

# _adopt_mounted_progress — Is the root left mounted at MOUNTPOINT of THIS run?
#
# An earlier attempt in the same session leaves it there with its checkpoints.
# They count only for the partition (or, before partitioning, the disk) chosen
# now. What belongs to another disk is not asked about and not touched: the disks
# phase unmounts it, and --resume can still find it (gentoo#25).
_adopt_mounted_progress() {
    local mounted dir="${MOUNTPOINT}${CHECKPOINT_DIR_SUFFIX}"
    mounted=$(_mounted_root_device)
    [[ -n "${mounted}" ]] && compgen -G "${dir}/*" >/dev/null || return 1
    if [[ -n "${ROOT_PARTITION:-}" ]]; then
        is_on_partition "${mounted}" "${ROOT_PARTITION}" || return 1
    else
        same_device "$(whole_disk_of "${mounted}")" "${TARGET_DISK:-}" || return 1
    fi
    # A finished system mounted there is not progress, and checkpoints from before the
    # disks phase are none either
    if _is_finished "${MOUNTPOINT}"; then return 1; fi
    local plain="${CHECKPOINT_DIR}"
    CHECKPOINT_DIR="${dir}"
    if ! _past_disks_phase; then CHECKPOINT_DIR="${plain}"; return 1; fi
    export CHECKPOINT_DIR
}

# _is_finished — does the root directory $1 hold a system this installer has finished?
_is_finished() {
    [[ -e "$1${CHECKPOINT_DIR_SUFFIX}/finalize" || -e "$1${CHECKPOINT_DIR_SUFFIX}/chroot" ]]
}

# _first_file — Is there anything in the root directory $1 to install over? Prints one file
#
# Any file, also in the subvolumes of a btrfs: Fedora keeps its system in `root`, openSUSE
# in .snapshots. Empty directories are mount points somebody has made. Left out: what is
# mounted below (the ESP, a /home to be kept), the subvolumes of our layout other than
# the root (kept on purpose), and what other systems write to every disk they see.
_first_file() {
    local root="$1" name mnt
    local -a skip=("${root}/lost+found" "${root}/System Volume Information" "${root}/\$RECYCLE.BIN" "${root}/.fseventsd" "${root}/.Spotlight-V100" "${root}/.Trashes")
    local -a layout=() args=()
    IFS=':' read -ra layout <<< "${BTRFS_SUBVOLUMES:-}"
    for name in "${layout[@]}"; do
        if [[ "${name}" == @?* ]]; then skip+=("${root}/${name}"); fi
    done
    while read -r _ mnt _; do
        if [[ "${mnt}" == "${root}"/* ]]; then skip+=("${mnt}"); fi
    done < "${PROC_MOUNTS:-/proc/mounts}"
    for name in "${skip[@]}"; do args+=(-path "${name}" -prune -o); done
    find "${root}" "${args[@]}" ! -type d -print 2>/dev/null | head -1 | sed "s|^${root}/||" || true
}

# _refuse_used_root — The manual scheme does not install over a system
#
# It formats nothing: the phases would run over the system that is there, or the rest of
# an interrupted one would be finished with new settings. Asked twice, before anything is
# done and, with "mounted", again afterwards: into a closed encrypted partition nobody can
# look before it is opened.
_refuse_used_root() {
    [[ "${PARTITION_SCHEME:-auto}" == "manual" && -n "${ROOT_PARTITION:-}" && "${DRY_RUN:-0}" != "1" ]] || return 0
    local file rc=0
    if [[ "${1:-}" == "mounted" ]]; then
        file=$(_first_file "${MOUNTPOINT}")
    else
        # Closed, it is looked into when it is open and mounted
        if [[ "$(fstype_on "${ROOT_PARTITION}")" == "crypto_LUKS" ]]; then return 0; fi
        file=$(with_installed_root "${ROOT_PARTITION}" "${FILESYSTEM:-ext4}" _first_file) || rc=$?
        # Not readable is not empty: mounting it for the installation would replay the
        # journal of a system that is perhaps only hibernated
        if [[ ${rc} -eq 32 ]]; then
            die "${ROOT_PARTITION} cannot be looked into, so it is not clear whether a system is on it. Nothing was changed. Format the partition, or mount it once by hand."
        fi
        if [[ -z "${file}" ]] && journal_knows_more "${ROOT_PARTITION}" "$(fstype_on "${ROOT_PARTITION}" "${FILESYSTEM:-ext4}")"; then
            die "${ROOT_PARTITION} was not shut down properly, so it is not clear what is on it. Nothing was changed. Format the partition, or mount it once by hand."
        fi
    fi
    [[ -n "${file}" ]] || return 0
    die "${ROOT_PARTITION} holds a system or other files (${file}), and manual partitioning does not format it. Nothing was changed. To go on with an interrupted installation, run ./install.sh --resume. To install over it, format the partition first."
}

# _finished_systems — What is on the target of this installation, one per line
#
# Only what cannot be ruled out: a finished system, a closed container, a root that
# cannot be mounted, or a disk that cannot be looked at. A dual boot into free space
# erases nothing, but over a finished system it would install a second one.
_finished_systems() {
    local target part fstype list rc free_space=0
    case "${PARTITION_SCHEME:-auto}" in
        auto)      target="${TARGET_DISK:-}" ;;
        dual-boot) target="${ROOT_PARTITION:-${TARGET_DISK:-}}"
                   if [[ -z "${ROOT_PARTITION:-}" ]]; then free_space=1; fi ;;
        *)         target="" ;;
    esac
    [[ -n "${target}" ]] || return 0
    if ! list=$(lsblk -nrpo NAME,FSTYPE "${target}" 2>/dev/null) || [[ -z "${list}" ]]; then
        echo "${target}: cannot be looked at"
        return 0
    fi
    while read -r part fstype; do
        rc=0
        case "${fstype}" in
            ""|swap) continue ;;
            # One active volume says nothing about the others in the group
            LVM2_member) rc=33 ;;
            crypto_LUKS|*_member)
                # Open, it has a child in this list
                if [[ "$(lsblk -nrpo NAME "${part}" 2>/dev/null | wc -l)" -gt 1 ]]; then continue; fi
                rc=33 ;;
            *) with_installed_root "${part}" "${fstype}" _is_finished || rc=$? ;;
        esac
        if [[ ${rc} -eq 0 ]]; then echo "${part}: a finished system"; continue; fi
        # The neighbours of a dual boot are no surprise
        if [[ ${free_space} -eq 1 ]]; then continue; fi
        case "${rc} ${fstype}" in
            33*) echo "${part}: ${fstype}, a system in it cannot be seen" ;;
            "32 ext"[234]|"32 xfs"|"32 btrfs"|"32 f2fs") echo "${part}: cannot be mounted to look at it" ;;
        esac
    done <<< "${list}"
}

# _confirm_over_finished — --install erases a finished system only after ERASE
#
# In the wizard the disk was chosen and ERASE typed. --install asks nothing, and at the end
# of an installation the target is unmounted before the last window: a connection lost there
# and the command repeated used to format the system that had just been installed.
_confirm_over_finished() {
    [[ "${MODE:-}" == "install" && "${DRY_RUN:-0}" != "1" ]] || return 0
    local found answer=""
    found=$(_finished_systems)
    [[ -n "${found}" ]] || return 0
    if [[ "${NON_INTERACTIVE:-0}" != "1" ]]; then
        answer=$(dialog_inputbox "Finished System Found" \
            "On the target of this installation there is:\n\n${found}\n\nIf the installation has just ended, the system is ready: leave this empty and reboot.\n\nType ERASE to install all the same:") || answer=""
    fi
    if [[ "${answer}" == "ERASE" ]]; then return 0; fi
    die "The target of this configuration holds a finished system, or one cannot be ruled out: ${found//$'\n'/; }. Nothing was changed. If the installation has just ended, the system is ready: reboot. To install all the same, run the installer without --non-interactive and type ERASE."
}

# _detect_and_handle_resume — Check for previous progress and ask user
# Returns 0 if resuming, 1 if starting fresh
_detect_and_handle_resume() {
    if [[ "${MODE:-}" != "resume" ]]; then
        # Checkpoints in /tmp are from a run that did not get to the disk, so there
        # is nothing to resume: later ones move to the disk being installed.
        rm -rf "${CHECKPOINT_DIR}"
        _adopt_mounted_progress || return 1
    fi

    # List completed checkpoints for display
    local completed_list=""
    local cp_name
    for cp_name in "${CHECKPOINTS[@]}"; do
        if checkpoint_reached "${cp_name}"; then
            completed_list+="  - ${cp_name}\n"
        fi
    done

    local no_means="Choose 'No' to start fresh (all progress will be lost)."
    [[ "${MODE:-}" == "resume" ]] && no_means="Choose 'No' to stop. Nothing will be changed."

    # Non-interactive: default to resume
    local reply=0
    [[ "${NON_INTERACTIVE:-0}" == "1" ]] || dialog_yesno "Resume Installation" \
        "Previous installation progress detected:\n\n${completed_list}\nResume from where it left off?\n\n${no_means}" || reply=$?
    # Esc is not "start fresh", that would format the disk
    if [[ ${reply} -gt 1 ]]; then die "Nothing was changed. To go on with it, run ./install.sh --resume"; fi
    if [[ ${reply} -eq 0 ]]; then
        if [[ "${MODE:-}" != "resume" ]]; then
            # The config of this run knows the partitions only when they were given
            # by hand; --resume reads them from the disk.
            if ! same_device "$(_mounted_root_device)" "${ROOT_PARTITION:-}"; then
                die "To continue it, run ./install.sh --resume - it reads what it needs from the disk. Nothing was changed."
            fi
            _KEEP_DISK=1
        fi
        _validate_and_clean_checkpoints
        return 0
    fi

    # A new installation goes through the wizard, where the disk is chosen and
    # its erasure confirmed. --resume never formats anything.
    if [[ "${MODE:-}" == "resume" ]]; then
        die "Nothing was changed. To install from scratch, run ./install.sh"
    fi
    # Without the checkpoints nothing would say whose files these are
    _refuse_used_root
    checkpoint_clear
    return 1
}

# _validate_and_clean_checkpoints — Validate each checkpoint, remove invalid ones
_validate_and_clean_checkpoints() {
    local cp_name
    for cp_name in "${CHECKPOINTS[@]}"; do
        if checkpoint_reached "${cp_name}" && ! checkpoint_validate "${cp_name}"; then
            ewarn "Checkpoint '${cp_name}' failed validation — will re-run"
            rm -f "${CHECKPOINT_DIR}/${cp_name}"
            # A kernel built again has another name: the menu and the signature follow it
            if [[ "${cp_name}" == "kernel" ]]; then rm -f "${CHECKPOINT_DIR}/bootloader" "${CHECKPOINT_DIR}/secureboot"; fi
        fi
    done
}

# --- Live preview: pinned header + VT100 scroll region ---

# Globals for live preview state
_LP_CURRENT=""
_LP_TOTAL=""
_LP_DESC=""
_LP_HEADER_LINES=""

# _live_preview_header — Render progress header to stdout
_live_preview_header() {
    local current="$1" total="$2" desc="$3"

    # Build progress bar (█ = done, ░ = remaining)
    local bar_width=30
    local filled=$(( (current - 1) * bar_width / total ))
    local empty=$(( bar_width - filled ))
    local bar=""
    local j
    for (( j = 0; j < filled; j++ )); do bar+="█"; done
    for (( j = 0; j < empty; j++ )); do bar+="░"; done

    local phase_info="Phase ${current}/${total}"

    # During live output (installation phases), skip gum to avoid terminal
    # query garbage (OSC 11/CPR responses show up as artifacts in the box).
    if [[ "${LIVE_OUTPUT:-0}" != "1" ]] && [[ "${DIALOG_CMD:-}" == "gum" ]] && command -v gum &>/dev/null; then
        local title_line
        title_line=$(gum style --bold --foreground 6 "${INSTALLER_NAME} v${INSTALLER_VERSION}")
        local content
        content=$(printf '%s\n%s  %s\n%s' "${title_line}" "${bar}" "${phase_info}" "${desc}")
        gum style --border rounded --border-foreground 6 \
            --padding "0 2" --width "${DIALOG_WIDTH:-76}" \
            "${content}"
    else
        echo "=== ${INSTALLER_NAME} v${INSTALLER_VERSION} ==="
        echo "[${bar}] ${phase_info}"
        echo "${desc}"
        printf '%.0s─' $(seq 1 "${DIALOG_WIDTH:-76}")
        echo
    fi
}

# _live_preview_start — Clear screen, render header, set VT100 scroll region
_live_preview_start() {
    local current="$1" total="$2" desc="$3"

    _LP_CURRENT="${current}"
    _LP_TOTAL="${total}"
    _LP_DESC="${desc}"

    clear 2>/dev/null

    local header
    header=$(_live_preview_header "${current}" "${total}" "${desc}")
    printf '%s\n' "${header}"

    _LP_HEADER_LINES=$(printf '%s\n' "${header}" | wc -l)

    local term_lines
    term_lines=$(tput lines 2>/dev/null || echo 24)

    # VT100 scroll region: header stays pinned, everything below scrolls
    local scroll_top=$(( _LP_HEADER_LINES + 1 ))
    printf '\e[%d;%dr' "${scroll_top}" "${term_lines}"

    # Position cursor at start of scroll region
    tput cup "${_LP_HEADER_LINES}" 0 2>/dev/null
}

# _live_preview_update — Redraw header for new phase, preserve scroll content
_live_preview_update() {
    local current="$1" total="$2" desc="$3"

    _LP_CURRENT="${current}"
    _LP_TOTAL="${total}"
    _LP_DESC="${desc}"

    tput sc 2>/dev/null

    # Temporarily reset scroll region to write in header area
    printf '\e[r'
    tput cup 0 0 2>/dev/null

    # Clear old header lines
    local j
    for (( j = 0; j < _LP_HEADER_LINES; j++ )); do
        printf '\e[2K'
        (( j < _LP_HEADER_LINES - 1 )) && printf '\n'
    done
    tput cup 0 0 2>/dev/null

    # Render updated header
    local header
    header=$(_live_preview_header "${current}" "${total}" "${desc}")
    printf '%s\n' "${header}"

    _LP_HEADER_LINES=$(printf '%s\n' "${header}" | wc -l)

    # Restore scroll region
    local term_lines
    term_lines=$(tput lines 2>/dev/null || echo 24)
    local scroll_top=$(( _LP_HEADER_LINES + 1 ))
    printf '\e[%d;%dr' "${scroll_top}" "${term_lines}"

    tput rc 2>/dev/null
}

# _live_preview_stop — Reset scroll region, clear state
_live_preview_stop() {
    printf '\e[r' 2>/dev/null
    _LP_CURRENT=""
    _LP_TOTAL=""
    _LP_DESC=""
    _LP_HEADER_LINES=""
}

# _live_preview_redraw — Full redraw after terminal disruption (dialog recovery, shell drop)
_live_preview_redraw() {
    [[ -z "${_LP_CURRENT:-}" ]] && return 0
    _live_preview_start "${_LP_CURRENT}" "${_LP_TOTAL}" "${_LP_DESC}"
}

# --- Main progress screen ---

# screen_progress — Run installation with live log preview
screen_progress() {
    local total=${#INSTALL_PHASES[@]}
    local i=0

    # --resume only ever continues; the wizard turns it into a new installation
    # when another disk is chosen (resume_abandon).
    _KEEP_DISK=0
    if [[ "${MODE:-}" == "resume" ]]; then _KEEP_DISK=1; fi

    if [[ "${_KEEP_DISK}" == "1" && "${DRY_RUN:-0}" != "1" ]]; then
        # Mount early, so that the checkpoints are validated against the target and
        # not against an empty directory. Pruned by mistake, they made stage3_extract
        # run again and wipe a fully built system. No disks checkpoint is no reason to
        # partition either; a disk that cannot be mounted stops the run.
        if [[ -b "${ROOT_PARTITION:-}" ]]; then
            mount_filesystems || ewarn "Early mount of ${ROOT_PARTITION} failed"
        fi
        _require_kept_disk
    fi

    # Check for previous progress and handle resume
    if ! _detect_and_handle_resume; then
        einfo "Starting fresh installation"
        # Of an earlier try in this session, given up since
        rm -f "${SKIPPED_LOG}" 2>/dev/null || true
    else
        einfo "Resuming installation from previous progress"
    fi

    # Restore terminal echo (was disabled for gum TUI) — no longer needed
    stty echo </dev/tty 2>/dev/null || true
    # Flush ALL accumulated terminal responses from the entire wizard session
    sleep 0.3
    dd if=/dev/tty of=/dev/null bs=4096 count=100 iflag=nonblock 2>/dev/null || true
    while read -t 0.1 -rsn 1 _ </dev/tty 2>/dev/null; do :; done

    # Enable live output globally — commands output via tee (terminal + log)
    export LIVE_OUTPUT=1

    # Print initial header (|| true: never crash the installer for cosmetic output)
    if [[ "${NON_INTERACTIVE:-0}" != "1" ]]; then
        printf '\033[H\033[2J' >/dev/tty 2>/dev/null
        _live_preview_header "1" "${total}" "Starting..." >/dev/tty 2>/dev/null || true
        echo "" >/dev/tty
    fi

    maybe_exec 'before_install'

    for entry in "${INSTALL_PHASES[@]}"; do
        local phase_name phase_desc
        IFS='|' read -r phase_name phase_desc <<< "${entry}"
        (( i++ )) || true

        if checkpoint_reached "${phase_name}"; then
            einfo "Phase ${phase_name} already completed (checkpoint)"

            # Re-mount filesystems if disks phase is skipped (needed after reboot/resume)
            if [[ "${phase_name}" == "disks" ]]; then
                mount_filesystems
                checkpoint_migrate_to_target
                _save_config_to_target
            fi

            continue
        fi

        # Print phase separator with progress info
        if [[ "${NON_INTERACTIVE:-0}" != "1" ]]; then
            echo "" >/dev/tty
            _live_preview_header "${i}" "${total}" "${phase_desc}" >/dev/tty 2>/dev/null || true
            echo "" >/dev/tty
        fi

        if [[ "${phase_name}" == "chroot" ]]; then
            _execute_chroot_phase
        else
            _execute_phase "${phase_name}" "${phase_desc}"
        fi
    done

    # The new system is still mounted
    maybe_exec 'after_install'

    unset LIVE_OUTPUT

    return "${TUI_NEXT}"
}

# _execute_chroot_phase — Run chroot installation (live preview handles the header)
_execute_chroot_phase() {
    einfo "=== Phase: Chroot installation ==="
    maybe_exec 'before_chroot'

    # Ensure ESP is mounted (stage3 cleanup may have unmounted it)
    if [[ -n "${ESP_PARTITION:-}" && "${DRY_RUN:-0}" != "1" ]]; then
        mkdir -p "${MOUNTPOINT}/efi"
        if ! mountpoint -q "${MOUNTPOINT}/efi" 2>/dev/null; then
            ewarn "ESP not mounted — re-mounting ${ESP_PARTITION} at ${MOUNTPOINT}/efi"
            mount "${ESP_PARTITION}" "${MOUNTPOINT}/efi"
        fi
    fi

    # Always refresh installer copy in chroot (user may have git-pulled fixes)
    copy_installer_to_chroot
    copy_dns_info

    # Top up swap before the heavy in-chroot emerge. The installer's
    # configured swap (zram/swapfile) only activates on the booted system,
    # so the chroot build runs with whatever the live env has — on a 12 GiB
    # GPD Pocket 4 that meant 0 swap and OOM-killed cc1plus. Kernel-level,
    # so it covers the chrooted compiles too.
    ensure_build_swap

    chroot_setup
    run_chroot_phase
    chroot_teardown

    cleanup_build_swap

    maybe_exec 'after_chroot'
    checkpoint_set "chroot"
}

# _execute_phase — Execute a single installation phase
_execute_phase() {
    local phase_name="$1"
    local phase_desc="$2"

    einfo "=== Phase: ${phase_desc} ==="

    if [[ "${phase_name}" != "disks" ]]; then maybe_exec "before_${phase_name}"; fi   # that one below

    case "${phase_name}" in
        preflight)
            preflight_checks
            ;;
        disks)
            # What is on a disk that is kept has been mounted before
            if [[ "${_KEEP_DISK}" != "1" ]]; then require_btrfs_layout; fi
            # A missing 'disks' checkpoint does NOT mean an empty disk
            if [[ "${_KEEP_DISK}" == "1" ]]; then
                ewarn "Resuming: keeping the partitions of ${TARGET_DISK:-?}, only mounting them"
            else
                # After preflight: only now are all the tools for looking there
                _refuse_used_root
                _confirm_over_finished
                # Not before somebody has agreed to losing what is on the disk, and never on one that is
                # kept: what a hook does to get a disk ready would be done to the installation on it
                maybe_exec 'before_disks'
                disk_execute_plan
            fi
            mount_filesystems
            if [[ "${_KEEP_DISK}" != "1" ]]; then _refuse_used_root mounted; fi
            checkpoint_migrate_to_target
            _save_config_to_target
            ;;
        stage3_download)
            stage3_download
            ;;
        stage3_verify)
            stage3_verify
            ;;
        stage3_extract)
            stage3_extract
            ;;
        portage_preconfig)
            generate_make_conf
            copy_dns_info
            copy_installer_to_chroot
            ;;
    esac

    maybe_exec "after_${phase_name}"

    checkpoint_set "${phase_name}"
}
