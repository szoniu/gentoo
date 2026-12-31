#!/usr/bin/env bash
# install.sh — Main entry point for the Gentoo TUI Installer
#
# Usage:
#   ./install.sh              — Run full installation (TUI wizard + install)
#   ./install.sh --configure  — Run only the TUI wizard (generate config)
#   ./install.sh --install    — Run only the installation (using existing config)
#   ./install.sh --dry-run    — Run wizard + simulate installation
#   ./install.sh __chroot_phase — (Internal) Run chroot phase
#
set -euo pipefail
shopt -s inherit_errexit

# bash sets it to the name of the live medium: the wizard offered "livecd", and a config
# file without a name passed for one that has it (gentoo#18)
unset HOSTNAME

# Mark as the Gentoo installer (used by protection.sh)
export _GENTOO_INSTALLER=1

# Determine script directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SCRIPT_DIR
export LIB_DIR="${SCRIPT_DIR}/lib"
export TUI_DIR="${SCRIPT_DIR}/tui"
export DATA_DIR="${SCRIPT_DIR}/data"

# --- Source library modules ---
source "${LIB_DIR}/constants.sh"
source "${LIB_DIR}/logging.sh"
source "${LIB_DIR}/utils.sh"
source "${LIB_DIR}/resume.sh"
source "${LIB_DIR}/dialog.sh"
source "${LIB_DIR}/config.sh"
source "${LIB_DIR}/hardware.sh"
source "${LIB_DIR}/disk.sh"
source "${LIB_DIR}/network.sh"
source "${LIB_DIR}/stage3.sh"
source "${LIB_DIR}/portage.sh"
source "${LIB_DIR}/kernel.sh"
source "${LIB_DIR}/bootloader.sh"
source "${LIB_DIR}/system.sh"
source "${LIB_DIR}/desktop.sh"
source "${LIB_DIR}/swap.sh"
source "${LIB_DIR}/chroot.sh"
source "${LIB_DIR}/secureboot.sh"
source "${LIB_DIR}/umpc.sh"
source "${LIB_DIR}/hooks.sh"
source "${LIB_DIR}/preset.sh"

# --- Source TUI screens ---
source "${TUI_DIR}/welcome.sh"
source "${TUI_DIR}/preset_load.sh"
source "${TUI_DIR}/hw_detect.sh"
source "${TUI_DIR}/init_select.sh"
source "${TUI_DIR}/disk_select.sh"
source "${TUI_DIR}/filesystem_select.sh"
source "${TUI_DIR}/swap_config.sh"
source "${TUI_DIR}/network_config.sh"
source "${TUI_DIR}/locale_config.sh"
source "${TUI_DIR}/desktop_select.sh"
source "${TUI_DIR}/kernel_select.sh"
source "${TUI_DIR}/secureboot_config.sh"
source "${TUI_DIR}/gpu_config.sh"
source "${TUI_DIR}/desktop_config.sh"
source "${TUI_DIR}/user_config.sh"
source "${TUI_DIR}/extra_packages.sh"
source "${TUI_DIR}/preset_save.sh"
source "${TUI_DIR}/summary.sh"
source "${TUI_DIR}/progress.sh"

# --- Source data files ---
source "${DATA_DIR}/cpu_march_database.sh"
source "${DATA_DIR}/gpu_database.sh"
source "${DATA_DIR}/mirrors.sh"
source "${DATA_DIR}/use_flags_desktop.sh"

# --- One instance at a time ---
# Two installers share the log, the config, the checkpoints and the mount point (gentoo#28)
_LOCK_HELD=0
if [[ ${EUID} -eq 0 ]]; then
    : "${LOCK_FILE:=/run/gentoo-installer.pid}"
else
    : "${LOCK_FILE:=${TMPDIR:-/tmp}/gentoo-installer-${UID}.pid}"
fi
# Until main knows that there is no other one, the log may be that of the other one
_LOG_FILE="${LOG_FILE}"
LOG_FILE=/dev/null

# take_lock — Stop here when another installer is at work
take_lock() {
    local other="" file fd=""
    local -a words=()
    if { : >> "${LOCK_FILE}"; } 2>/dev/null; then
        # Of two started in the same moment, the second has to read the number of the first
        exec {fd}>>"${LOCK_FILE}"
        flock "${fd}" 2>/dev/null || true
        read -r other < "${LOCK_FILE}" || true
    else
        echo "Cannot write ${LOCK_FILE}: a second installer would not be noticed." >&2
    fi
    # A number left by one that was killed stops nobody
    if [[ "${other}" =~ ^[0-9]+$ && "${other}" != "$$" ]]; then
        mapfile -d '' -t words 2>/dev/null < "/proc/${other}/cmdline" || true
    fi
    if [[ "${words[*]}" == *install.sh* ]]; then
        echo "The installer is already running (process ${other}). Nothing was changed. Go back to its window, or end it there with Ctrl-C." >&2
        exit 1
    fi
    # kill -9 ends only the outer process: what it had started in the chroot works on
    for file in /proc/[0-9]*/cmdline; do
        words=()
        mapfile -d '' -t words 2>/dev/null < "${file}" || true
        if [[ "${words[*]}" == *"${CHROOT_INSTALLER_DIR}/install.sh __chroot_phase"* ]]; then
            file="${file#/proc/}"
            echo "The last installer was killed, but it is still at work in the chroot (process ${file%/cmdline}). Nothing was changed. Wait until that ends, or restart the computer, and run --resume." >&2
            exit 1
        fi
    done
    if [[ -n "${fd}" ]]; then
        echo "$$" > "${LOCK_FILE}"
        _LOCK_HELD=1
        exec {fd}>&-
    fi
}

release_lock() {
    # Emptied, not removed: somebody may be waiting for this very file
    if [[ ${_LOCK_HELD} -eq 1 ]]; then : > "${LOCK_FILE}" || true; _LOCK_HELD=0; fi
}

# --- Cleanup trap ---
cleanup() {
    local rc=$?

    restore_terminal
    remove_bundled_gum || true
    stage3_drop_keyring || true
    # Flush accumulated terminal responses so they don't spill into the shell
    dd if=/dev/tty of=/dev/null bs=4096 count=100 iflag=nonblock 2>/dev/null || true

    # Only mounts this process has made. Looking at the mount point alone, a second
    # `./install.sh --help` took /proc and /dev away from a running installation.
    if [[ "${_CHROOT_MOUNTED:-0}" == "1" ]]; then
        ewarn "Cleaning up mount points..."
        chroot_teardown || true
    fi
    release_all_untouched || true
    if [[ -n "${_DRY_DIR:-}" ]]; then rm -rf "${_DRY_DIR}"; fi
    if [[ -n "${_RESUME_DIR:-}" ]]; then rm -rf "${_RESUME_DIR}"; fi
    release_lock
    if [[ ${rc} -ne 0 ]]; then
        eerror "Installer exited with code ${rc}"
        if [[ "${LOG_FILE}" != /dev/null ]]; then eerror "Log file: ${LOG_FILE}"; fi
    fi
    return ${rc}
}
trap cleanup EXIT
trap 'trap - EXIT; cleanup; exit 130' INT
trap 'trap - EXIT; cleanup; exit 143' TERM

# A dry run keeps everything it would write here
_DRY_DIR=""
# …and --resume what it has copied off the disk. Under the usual names in /tmp such
# a copy outlived a refused resume, and the next run took it for its own progress.
_RESUME_DIR=""
# Partitions that are read-only while they are looked at: cleanup gives them back
UNTOUCHED_LIST=$(mktemp "${TMPDIR:-/tmp}/gentoo-untouched.XXXXXX") || UNTOUCHED_LIST=""

# --- Parse arguments ---
MODE="full"
CONFIG_GIVEN=0
DRY_RUN=0
FORCE=0
NON_INTERACTIVE=0
export DRY_RUN FORCE NON_INTERACTIVE

usage() {
    cat <<'EOF'
Gentoo TUI Installer

Usage:
  install.sh [OPTIONS] [COMMAND]

Commands:
  (default)       Run full installation (wizard + install)
  --configure     Run only the TUI configuration wizard
  --install       Run only the installation phase (requires config)
  --resume        Resume interrupted installation (scan disks for checkpoints)
  __chroot_phase  Internal: execute chroot phase

Options:
  --config FILE   Use specified config file
  --dry-run       Simulate installation without destructive operations
  --force         Continue past failed prerequisite checks
  --non-interactive  Abort on any error (no recovery menu)
  --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --configure)
            MODE="configure"
            shift
            ;;
        --install)
            MODE="install"
            shift
            ;;
        --resume)
            MODE="resume"
            shift
            ;;
        __chroot_phase)
            MODE="chroot"
            shift
            ;;
        --config)
            CONFIG_FILE="$2"
            CONFIG_GIVEN=1
            shift 2
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --force)
            FORCE=1
            shift
            ;;
        --non-interactive)
            NON_INTERACTIVE=1
            shift
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            eerror "Unknown argument: $1"
            usage
            exit 1
            ;;
    esac
done

if [[ "${MODE}" == "resume" && ${CONFIG_GIVEN} -eq 1 ]]; then
    # It would overwrite that file with the config it finds on the disk
    die "--resume reads the configuration from the disk; it cannot be combined with --config"
fi

# --- Main functions ---

# run_configuration_wizard — Launch all TUI screens
run_configuration_wizard() {
    init_dialog
    if [[ "${MODE}" == "resume" ]]; then resume_remember; fi

    register_wizard_screens \
        screen_welcome \
        screen_preset_load \
        screen_hw_detect \
        screen_init_select \
        screen_disk_select \
        screen_filesystem_select \
        screen_swap_config \
        screen_network_config \
        screen_locale_config \
        screen_desktop_select \
        screen_kernel_select \
        screen_secureboot_config \
        screen_gpu_config \
        screen_desktop_config \
        screen_user_config \
        screen_extra_packages \
        screen_preset_save \
        screen_summary

    run_wizard

    # --resume may have opened this wizard to fill in what it could not read. It
    # goes on with the installation it found only when that partition was kept;
    # any other choice is a new installation.
    if [[ "${MODE}" == "resume" ]] && ! resuming_in_wizard; then
        resume_abandon
    fi

    config_save "${CONFIG_FILE}"
    einfo "Configuration complete. Saved to ${CONFIG_FILE}"
}

# run_pre_chroot — Execute pre-chroot installation phases
run_pre_chroot() {
    einfo "=== Pre-chroot installation ==="

    maybe_exec 'before_install'

    # Phase 1: Preflight
    if ! checkpoint_reached "preflight"; then
        einfo "--- Phase: Preflight checks ---"
        maybe_exec 'before_preflight'
        preflight_checks
        maybe_exec 'after_preflight'
        checkpoint_set "preflight"
    else
        einfo "Skipping preflight (checkpoint reached)"
    fi

    # Phase 2: Disk operations
    if ! checkpoint_reached "disks"; then
        if [[ "${MODE}" == "resume" ]]; then
            # A missing 'disks' checkpoint does NOT mean an empty disk
            ewarn "Resuming: keeping the partitions of ${TARGET_DISK:-?}, only mounting them"
            mount_filesystems
            checkpoint_migrate_to_target
            checkpoint_set "disks"
        else
            einfo "--- Phase: Disk operations ---"
            maybe_exec 'before_disks'
            disk_execute_plan
            mount_filesystems
            checkpoint_migrate_to_target
            maybe_exec 'after_disks'
            checkpoint_set "disks"
        fi
    else
        einfo "Skipping disks (checkpoint reached)"
        mount_filesystems
        checkpoint_migrate_to_target
    fi

    # Phase 3: Stage3 (granular checkpoints matching tui/progress.sh)
    if ! checkpoint_reached "stage3_download"; then
        einfo "--- Phase: Stage3 download ---"
        maybe_exec 'before_stage3'
        stage3_download
        checkpoint_set "stage3_download"
    else
        einfo "Skipping stage3 download (checkpoint reached)"
    fi

    if ! checkpoint_reached "stage3_verify"; then
        einfo "--- Phase: Stage3 verification ---"
        stage3_verify
        checkpoint_set "stage3_verify"
    else
        einfo "Skipping stage3 verify (checkpoint reached)"
    fi

    if ! checkpoint_reached "stage3_extract"; then
        einfo "--- Phase: Stage3 extraction ---"
        stage3_extract
        maybe_exec 'after_stage3'
        checkpoint_set "stage3_extract"
    else
        einfo "Skipping stage3 extract (checkpoint reached)"
    fi

    # Phase 4: Portage preconfig
    if ! checkpoint_reached "portage_preconfig"; then
        einfo "--- Phase: Portage pre-configuration ---"
        maybe_exec 'before_portage_preconfig'
        generate_make_conf
        copy_dns_info
        copy_installer_to_chroot
        maybe_exec 'after_portage_preconfig'
        checkpoint_set "portage_preconfig"
    else
        einfo "Skipping portage preconfig (checkpoint reached)"
    fi

    # Ensure enough swap for heavy compilation (SpiderMonkey, Rust, etc.)
    ensure_build_swap

    # Enter chroot and run chroot phase
    einfo "=== Entering chroot ==="
    chroot_setup
    run_chroot_phase
    chroot_teardown
    einfo "=== Chroot phase complete ==="

    # Remove temporary build swap
    cleanup_build_swap

    maybe_exec 'after_install'
}

# run_chroot_phase — Execute inside chroot (re-invoked by install.sh __chroot_phase)
run_chroot_phase() {
    if [[ "${_IN_CHROOT:-0}" == "1" ]]; then
        _do_chroot_phases
    else
        # Re-invoke ourselves inside chroot
        # Only for menus that would wait for ever. --non-interactive itself is not passed on:
        # there it would end the installation over any optional package.
        export _NOBODY_ANSWERS="${NON_INTERACTIVE:-0}"
        chroot_exec "${CHROOT_INSTALLER_DIR}/install.sh" __chroot_phase \
            --config "${CHROOT_INSTALLER_DIR}/$(basename "${CONFIG_FILE}")"
    fi
}

# _do_chroot_phases — Actual chroot work
_do_chroot_phases() {
    export _IN_CHROOT=1
    einfo "=== Chroot installation phases ==="

    # Verify DNS works inside chroot (may break if host uses systemd-resolved
    # with loopback stub, or if DHCP lease expired during long install)
    ensure_dns

    # Phase 5: Portage sync
    if ! checkpoint_reached "portage_sync"; then
        einfo "--- Phase: Portage sync ---"
        ensure_dns
        maybe_exec 'before_portage_sync'
        portage_sync
        portage_select_profile
        # Before cpuflags, and before anything is compiled: a -march the
        # stage3 toolchain does not know would fail every package in @world.
        portage_validate_march
        portage_install_cpuflags
        maybe_exec 'after_portage_sync'
        checkpoint_set "portage_sync"
    else
        einfo "Skipping portage sync (checkpoint reached)"
    fi

    # Phase 6: @world update
    if ! checkpoint_reached "world_update"; then
        einfo "--- Phase: @world update ---"
        ensure_dns
        maybe_exec 'before_world_update'
        try "Updating @world" emerge --update --deep --changed-use @world
        maybe_exec 'after_world_update'
        checkpoint_set "world_update"
    else
        einfo "Skipping @world update (checkpoint reached)"
    fi

    # Phase 6b: Rebuild packages with preserved libs
    if ! checkpoint_reached "preserved_rebuild"; then
        einfo "--- Phase: Preserved libs rebuild ---"
        # Rebuild packages linking against old (preserved) shared libraries.
        # This is safe to skip if there are none — emerge returns 0.
        try "Rebuilding preserved libs" emerge --quiet @preserved-rebuild
        checkpoint_set "preserved_rebuild"
    else
        einfo "Skipping preserved-rebuild (checkpoint reached)"
    fi

    # Phase 7: System config
    if ! checkpoint_reached "system_config"; then
        einfo "--- Phase: System configuration ---"
        maybe_exec 'before_system_config'
        system_set_timezone
        system_set_locale
        system_set_hostname
        system_set_keymap
        maybe_exec 'after_system_config'
        checkpoint_set "system_config"
    else
        einfo "Skipping system config (checkpoint reached)"
    fi

    # Phase 7b: Users — create the login account + passwords EARLY, before
    # the long, failure-prone kernel/desktop phases. Doing this LAST (after
    # desktop) meant any desktop failure left root with no password and no
    # user account — an unloginnable box. This locked out a real GPD Pocket
    # 4 after a desktop-phase failure. Create the login as soon as the base
    # system is configured so later failures never cost you a way in.
    if ! checkpoint_reached "users"; then
        einfo "--- Phase: Users ---"
        if [[ -z "${ROOT_PASSWORD_HASH:-}" ]]; then
            eerror "No root password hash in config — system would be unloginnable!"
            eerror "Not marking 'users' complete; set credentials (re-run wizard) and resume."
        fi
        maybe_exec 'before_users'
        system_create_users
        maybe_exec 'after_users'
        # Only checkpoint when a root password was actually set, so a resume
        # with empty/unrecovered credentials retries instead of silently
        # leaving an unloginnable system.
        [[ -n "${ROOT_PASSWORD_HASH:-}" ]] && checkpoint_set "users"
    else
        einfo "Skipping users (checkpoint reached)"
    fi

    # Phase 8: Kernel
    if ! checkpoint_reached "kernel"; then
        einfo "--- Phase: Kernel ---"
        ensure_dns
        maybe_exec 'before_kernel'
        kernel_install
        maybe_exec 'after_kernel'
        checkpoint_set "kernel" "${KERNEL_TYPE:-dist-kernel}"
    else
        einfo "Skipping kernel (checkpoint reached)"
    fi

    # Phase 9: Filesystem tools + fstab
    if ! checkpoint_reached "fstab"; then
        einfo "--- Phase: Filesystem tools and fstab ---"
        maybe_exec 'before_fstab'
        install_filesystem_tools
        generate_fstab
        maybe_exec 'after_fstab'
        checkpoint_set "fstab"
    else
        einfo "Skipping fstab (checkpoint reached)"
    fi

    # Phase 10: Networking
    if ! checkpoint_reached "networking"; then
        einfo "--- Phase: Networking ---"
        maybe_exec 'before_networking'
        install_network_manager
        maybe_exec 'after_networking'
        checkpoint_set "networking"
    else
        einfo "Skipping networking (checkpoint reached)"
    fi

    # Phase 11: Bootloader
    if ! checkpoint_reached "bootloader"; then
        einfo "--- Phase: Bootloader ---"
        maybe_exec 'before_bootloader'
        bootloader_install
        maybe_exec 'after_bootloader'
        checkpoint_set "bootloader"
    else
        einfo "Skipping bootloader (checkpoint reached)"
    fi

    # Phase 11b: Secure Boot
    if ! checkpoint_reached "secureboot"; then
        einfo "--- Phase: Secure Boot ---"
        maybe_exec 'before_secureboot'
        secureboot_setup
        maybe_exec 'after_secureboot'
        checkpoint_set "secureboot"
    else
        einfo "Skipping secureboot (checkpoint reached)"
    fi

    # Phase 12: Swap
    if ! checkpoint_reached "swap_setup"; then
        einfo "--- Phase: Swap ---"
        maybe_exec 'before_swap'
        swap_setup
        maybe_exec 'after_swap'
        checkpoint_set "swap_setup"
    else
        einfo "Skipping swap setup (checkpoint reached)"
    fi

    # Phase 13: Desktop
    if ! checkpoint_reached "desktop"; then
        einfo "--- Phase: Desktop ---"
        ensure_dns
        maybe_exec 'before_desktop'
        desktop_install
        maybe_exec 'after_desktop'
        checkpoint_set "desktop"
    else
        einfo "Skipping desktop (checkpoint reached)"
    fi

    # Phase 15: Extras
    if ! checkpoint_reached "extras"; then
        einfo "--- Phase: Extra packages ---"
        ensure_dns
        maybe_exec 'before_extras'
        install_extra_packages
        maybe_exec 'after_extras'
        checkpoint_set "extras"
    else
        einfo "Skipping extras (checkpoint reached)"
    fi

    # Phase 16: UMPC quirks (panel rotation cmdline already set in bootloader;
    # this phase installs runtime services like ALC287 unmute and the
    # POST-INSTALL note for gpd-fan-daemon). Skipped silently when no UMPC
    # is detected, so cost is zero for normal hardware.
    if ! checkpoint_reached "umpc_quirks"; then
        einfo "--- Phase: UMPC quirks ---"
        maybe_exec 'before_umpc_quirks'
        umpc_apply_quirks
        maybe_exec 'after_umpc_quirks'
        checkpoint_set "umpc_quirks"
    else
        einfo "Skipping UMPC quirks (checkpoint reached)"
    fi

    # Phase 17: Finalize
    if ! checkpoint_reached "finalize"; then
        einfo "--- Phase: Finalization ---"
        maybe_exec 'before_finalize'
        system_finalize
        maybe_exec 'after_finalize'
        checkpoint_set "finalize"
    else
        einfo "Skipping finalization (checkpoint reached)"
    fi
    # Only now: `finalize` says that this system is finished. The config carries password
    # hashes: the copy for --resume and those next to the installer, whatever their names.
    remove_config_copies ""

    einfo "=== All chroot phases complete ==="
}

# run_post_install — Final steps after chroot
run_post_install() {
    einfo "=== Post-installation ==="

    # Capture the skipped-step record (written on the target during the chroot
    # phase) BEFORE unmounting — option B. Steps that failed and were
    # "continued" don't fail the install, so this is the only signal that the
    # system came out incomplete (e.g. GURU/git/firefox never installed).
    local skipped_report=""
    if [[ "${DRY_RUN}" != "1" ]]; then
        local _sk="${MOUNTPOINT}/var/log/gentoo-installer-skipped.log"
        # What was skipped before there was a chroot is noted on the live medium
        if [[ -s "${SKIPPED_LOG}" ]]; then cat "${SKIPPED_LOG}" >> "${_sk}" 2>/dev/null || true; fi
        [[ -s "${_sk}" ]] && skipped_report=$(cat "${_sk}" 2>/dev/null) || true
    fi

    # Copy the outer-process log (disk/stage3/mount — pre-chroot work) to the
    # installed system so it survives reboot. The chroot-phase log already
    # lands directly on /var/log/gentoo-installer.log (durable @var-log), so
    # write the outer log to a SEPARATE file to avoid clobbering it.
    if [[ "${DRY_RUN}" != "1" && -f "${LOG_FILE}" ]]; then
        cp "${LOG_FILE}" "${MOUNTPOINT}/var/log/gentoo-installer-outer.log" 2>/dev/null || true
    fi

    # Unmount everything
    unmount_filesystems

    local complete_msg=""
    complete_msg+="Gentoo Linux has been successfully installed!\n\n"
    if [[ -n "${skipped_report}" ]]; then
        complete_msg+="⚠️  SOME STEPS WERE SKIPPED after a failure (chosen 'continue').\n"
        complete_msg+="    The system may be INCOMPLETE — review and finish these manually\n"
        complete_msg+="    (full list in /var/log/gentoo-installer-skipped.log):\n\n"
        complete_msg+="${skipped_report}\n\n"
    fi
    complete_msg+="You can now reboot into your new system.\n\n"
    complete_msg+="Remember to remove the installation media.\n\n"
    if [[ "${ENABLE_SECUREBOOT:-no}" == "yes" ]]; then
        if is_secureboot_active; then
            complete_msg+="SECURE BOOT: At first reboot, MokManager will appear.\n"
            complete_msg+="Select 'Enroll MOK' -> verify key -> enter password: gentoo -> Reboot\n\n"
        else
            complete_msg+="SECURE BOOT: Secure Boot is currently disabled.\n"
            complete_msg+="  1. Enable Secure Boot in BIOS/UEFI settings\n"
            complete_msg+="  2. Reboot — MokManager will appear\n"
            complete_msg+="  3. Select 'Enroll MOK' -> password: gentoo\n\n"
        fi
        complete_msg+="MokManager waits 10 seconds for a key and asks only once. If it was missed,\n"
        complete_msg+="start with Secure Boot off and run:\n"
        complete_msg+="  mokutil --import /root/secureboot/MOK.der\n\n"
    fi
    complete_msg+="Logs saved to: /var/log/gentoo-installer.log (chroot) + -outer.log"

    dialog_msgbox "Installation Complete" "${complete_msg}"

    if dialog_yesno "Reboot" "Would you like to reboot now?"; then
        einfo "Rebooting..."
        if [[ "${DRY_RUN}" != "1" ]]; then
            reboot
        else
            einfo "[DRY-RUN] Would reboot now"
        fi
    else
        einfo "You can reboot manually when ready."
        einfo "Log file: ${LOG_FILE}"
    fi
}

# preflight_checks — Verify system readiness
preflight_checks() {
    einfo "Running preflight checks..."

    check_dependencies

    if [[ "${DRY_RUN}" != "1" ]]; then
        is_root || die "Must run as root"
        # The wizard refuses these on its first screen; --install does not go through it
        is_supported_arch || die "Only x86_64 (amd64) is supported. Nothing was changed."
        is_efi || die "UEFI boot mode required"
        ! is_efi_32bit || die "This machine has 32-bit UEFI firmware. The installed system would never start. Nothing was changed."
        ensure_dns
        has_network || die "Network connectivity required"
    fi

    if [[ "${DRY_RUN}" != "1" ]]; then sync_clock; fi

    einfo "Preflight checks passed"
}

# _adopt_found_installation — Tie the recovered config to what was found, or stop
_adopt_found_installation() {
    if ! rebase_on_found_partition; then
        die "The recovered configuration does not match the disks, so it is not safe to continue. Nothing was changed. Connect the disks the installation was started with and run --resume again, or run ./install.sh to install from scratch."
    fi
    refresh_detected_oses || ewarn "Could not look for other operating systems again"
    config_save "${CONFIG_FILE}"
}

# --- Entry point ---
main() {
    # A dry run may go on next to a real installation: it has files of its own. Only
    # --configure writes the usual config in either case.
    if [[ "${MODE}" != "chroot" ]] && [[ "${DRY_RUN}" != "1" || "${MODE}" == "configure" ]]; then take_lock; fi
    LOG_FILE="${_LOG_FILE}"

    # Chroot-phase log MUST survive a reboot: /var/log is the @var-log
    # subvolume (durable) while /tmp is tmpfs (wiped on reboot). Without this a
    # failed/interrupted install left NO log after --resume + reboot, making a
    # post-mortem impossible (bit us on a real HP ProBook 450 G8 resume — the
    # only persistent copy used to be made at the very end of a *successful*
    # run). Append so each resume run adds to the log instead of truncating
    # earlier phases.
    if [[ "${MODE}" == "chroot" && "${DRY_RUN:-0}" != "1" ]]; then
        LOG_FILE="/var/log/gentoo-installer.log"
        LOG_APPEND=1
        # Skipped-step record (option B) — durable on @var-log so the
        # end-of-install warning can list what failed-and-was-continued.
        SKIPPED_LOG="/var/log/gentoo-installer-skipped.log"
        # The variable arrives with the host's path in it. Used in here, it put the
        # checkpoints where the outer process does not see them.
        CHECKPOINT_DIR="${CHECKPOINT_DIR_SUFFIX}"
        export CHECKPOINT_DIR
    fi

    # A dry run must not touch the checkpoints, the config, the log or the mount point
    # of a real installation, not even of one that was interrupted.
    if [[ "${DRY_RUN}" == "1" && "${MODE}" != "chroot" ]]; then
        _DRY_DIR=$(mktemp -d "${TMPDIR:-/tmp}/gentoo-dry-run.XXXXXX")
        MOUNTPOINT="${_DRY_DIR}/target"
        CHECKPOINT_DIR="${_DRY_DIR}/checkpoints"
        SKIPPED_LOG="${_DRY_DIR}/skipped.log"
        # Stays, there may be something to read in it
        if [[ "${LOG_FILE}" != /dev/null ]]; then LOG_FILE="${LOG_FILE%.log}-dry-run.log"; fi
        # --install reads its config, --configure is run to get one
        if [[ "${MODE}" == "full" || "${MODE}" == "resume" ]]; then CONFIG_FILE="${_DRY_DIR}/config"; fi
    elif [[ "${MODE}" == "resume" ]]; then
        _RESUME_DIR=$(mktemp -d "${TMPDIR:-/tmp}/gentoo-resume-data.XXXXXX")
        _PLAIN_CHECKPOINT_DIR="${CHECKPOINT_DIR}" _PLAIN_CONFIG_FILE="${CONFIG_FILE}"
        CHECKPOINT_DIR="${_RESUME_DIR}/checkpoints"
        CONFIG_FILE="${_RESUME_DIR}/gentoo-installer.conf"
        export CHECKPOINT_DIR
    fi

    init_logging

    einfo "========================================="
    einfo "${INSTALLER_NAME} v${INSTALLER_VERSION}"
    einfo "========================================="
    einfo "Mode: ${MODE}"
    [[ "${DRY_RUN}" == "1" ]] && ewarn "DRY-RUN mode enabled"

    case "${MODE}" in
        full)
            run_configuration_wizard
            screen_progress
            run_post_install
            ;;
        configure)
            run_configuration_wizard
            ;;
        install)
            if [[ ${CONFIG_GIVEN} -eq 0 ]]; then require_own_config; fi
            config_load "${CONFIG_FILE}"
            require_valid_config
            deserialize_detected_oses
            init_dialog
            screen_progress
            run_post_install
            ;;
        resume)
            # As a user every mount fails, and the answer would be "nothing found"
            if [[ "${DRY_RUN}" != "1" ]]; then is_root || die "Must run as root"; fi
            local resume_rc=0
            # First, because there may be more than one installation to choose from
            init_dialog
            try_resume_from_disk || resume_rc=$?
            local not_looked_into=""
            if [[ -n "${RESUME_UNREADABLE}" ]]; then not_looked_into="\n\nNot looked into, cannot be mounted: ${RESUME_UNREADABLE}"; fi

            case ${resume_rc} in
                0)
                    # Config + checkpoints recovered
                    config_load "${CONFIG_FILE}"
                    _adopt_found_installation

                    # Show recovered checkpoints
                    local completed_list=""
                    local cp_name
                    for cp_name in "${CHECKPOINTS[@]}"; do
                        if checkpoint_reached "${cp_name}"; then
                            completed_list+="  - ${cp_name}\n"
                        fi
                    done
                    dialog_msgbox "Resume: Data Recovered" \
                        "Found previous installation on ${RESUME_FOUND_PARTITION}.\n\nDisk: ${TARGET_DISK}\nEFI:  ${ESP_PARTITION:-?}\nHost: ${HOSTNAME:-?}${not_looked_into}\n\nRecovered config and checkpoints:\n\n${completed_list}\nResuming installation..." || true

                    screen_progress
                    run_post_install
                    ;;
                1)
                    # Only checkpoints, no config — try inference from partition
                    local infer_rc=0
                    infer_config_from_partition "${RESUME_FOUND_PARTITION}" "${RESUME_FOUND_FSTYPE}" || infer_rc=$?
                    # Edited by hand on the disk, a value can be more than text. The chroot
                    # would refuse it every time, so the wizard asks for it.
                    if [[ ${infer_rc} -eq 0 ]] && ! config_can_be_loaded; then infer_rc=1; fi

                    if [[ ${infer_rc} -eq 0 ]]; then
                        # Sufficient config inferred — save and proceed
                        SWAP_TYPE="${SWAP_TYPE:-zram}"   # not known: what the wizard offers first
                        export SWAP_TYPE
                        _adopt_found_installation

                        local inferred_summary=""
                        inferred_summary+="Partition: ${ROOT_PARTITION:-?}\n"
                        inferred_summary+="Disk: ${TARGET_DISK:-?}\n"
                        inferred_summary+="Filesystem: ${FILESYSTEM:-?}\n"
                        inferred_summary+="Init: ${INIT_SYSTEM:-?}\n"
                        inferred_summary+="ESP: ${ESP_PARTITION:-?}\n"
                        inferred_summary+="Swap: ${SWAP_TYPE}\n"
                        [[ -n "${HOSTNAME:-}" ]] && inferred_summary+="Hostname: ${HOSTNAME}\n"
                        [[ -n "${TIMEZONE:-}" ]] && inferred_summary+="Timezone: ${TIMEZONE}\n"
                        [[ -n "${LOCALE:-}" ]] && inferred_summary+="Locale: ${LOCALE}\n"
                        [[ -n "${KERNEL_TYPE:-}" ]] && inferred_summary+="Kernel: ${KERNEL_TYPE}\n"
                        [[ -n "${GPU_VENDOR:-}" ]] && inferred_summary+="GPU: ${GPU_VENDOR}\n"

                        local completed_list=""
                        local cp_name
                        for cp_name in "${CHECKPOINTS[@]}"; do
                            if checkpoint_reached "${cp_name}"; then
                                completed_list+="  - ${cp_name}\n"
                            fi
                        done

                        dialog_msgbox "Resume: Config Inferred" \
                            "Found checkpoints on ${RESUME_FOUND_PARTITION} (no config file).${not_looked_into}\n\nInferred configuration:\n${inferred_summary}\nCompleted phases:\n${completed_list}\nResuming installation..." || true

                        screen_progress
                        run_post_install
                    else
                        # Partial inference — pre-filled wizard
                        # Nobody is there to fill in the wizard
                        if [[ "${NON_INTERACTIVE:-0}" == "1" ]]; then
                            die "Found an interrupted installation on ${RESUME_FOUND_PARTITION}, but not all of its settings, and --non-interactive leaves nobody to ask. ${RESUME_CHANGED:-Nothing was changed.} Run ./install.sh --resume without it."
                        fi
                        dialog_msgbox "Resume: Partial Recovery" \
                            "Found checkpoints on ${RESUME_FOUND_PARTITION} but could not fully infer configuration.\n\nSome fields have been pre-filled from the installed system.\nPlease complete the wizard. Completed phases will be skipped automatically.${not_looked_into}" || true

                        run_configuration_wizard
                        screen_progress
                        run_post_install
                    fi
                    ;;
                2)
                    # Not a reason to offer a new installation: --resume never gets
                    # to partitioning, whatever it finds
                    die "No interrupted installation was found on any connected disk. ${RESUME_CHANGED:-Nothing was changed.} If its root is inside LVM or an encrypted container, open that first. To install, run ./install.sh"
                    ;;
                3)
                    die "${RESUME_PROBLEM} ${RESUME_CHANGED:-Nothing was changed.} To install from scratch, run ./install.sh"
                    ;;
            esac
            ;;
        chroot)
            # Running inside chroot
            export _IN_CHROOT=1
            config_load "${CONFIG_FILE}"
            deserialize_detected_oses
            _do_chroot_phases
            ;;
        *)
            die "Unknown mode: ${MODE}"
            ;;
    esac

    einfo "Done."
}

main "$@"
