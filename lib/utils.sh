#!/usr/bin/env bash
# utils.sh — Utility functions: try (interactive recovery), countdown, dependency checks
source "${LIB_DIR}/protection.sh"

# btrfs_root_on_subvolume — is the root filesystem the @ subvolume?
#
# Only an explicitly empty layout means "no subvolumes"; an unset one was never
# chosen and gets the default (config_load), which has @.
btrfs_root_on_subvolume() {
    [[ "${FILESYSTEM:-}" == "btrfs" && -n "${BTRFS_SUBVOLUMES-@}" ]]
}

# is_system_directory <path> — Needed before fstab is read, or somebody else mounts there
is_system_directory() {
    [[ "$1/" =~ ^/(bin|boot|dev|efi|etc|lib|lib32|lib64|proc|run|sbin|sys|tmp)/ ]]
}

# btrfs_layout_problem <layout> — Why it cannot be installed that way; nothing when it can
#
# The root is on @: GRUB, fstab, the initramfs and --resume all look for it there. With
# another name (root:/) mounting failed right after mkfs, on an erased disk, and a list
# with a mount point missing ended the installer with "unbound variable" (gentoo#11,
# gentoo#16). An empty layout means no subvolumes.
btrfs_layout_problem() {
    local -a parts
    local idx name where seen=":"
    if [[ -z "$1" ]]; then return 0; fi
    IFS=':' read -ra parts <<< "$1"
    if [[ $(( ${#parts[@]} % 2 )) -ne 0 || "$1" == *: ]]; then
        echo "every subvolume needs a mount point: name:/path"
        return 0
    fi
    for (( idx = 0; idx < ${#parts[@]}; idx += 2 )); do
        name="${parts[idx]}" where="${parts[idx + 1]}"
        # /home/ is /home. A blank would end the field in fstab.
        if [[ "${where}" == /?*/ ]]; then where="${where%/}"; fi
        if [[ -z "${name}" || "${name}" == "." || "${name}" == ".." || "${name}" == *[,/\\[:cntrl:]]* ]]; then
            echo "'${name}' cannot be the name of a subvolume here"
        elif [[ "${where}" != /* || "${where}" == *[,\\[:space:][:cntrl:]]* || "${where}" == *//* || "${where}/" =~ /\.\.?/ ]]; then
            echo "'${where}' is not a mount point like /srv"
        elif [[ "${name}" == "@" && "${where}" != "/" ]] || [[ "${name}" != "@" && "${where}" == "/" ]]; then
            echo "the root has to be @:/, and only that"
        elif is_system_directory "${where}"; then
            echo "${where} belongs to the system and cannot be a subvolume of its own"
        elif [[ "${seen}" == *":${name}:"* || "${seen}" == *":${where}:"* ]]; then
            echo "${name}:${where} is there twice"
        elif [[ "${where}" != "/" && "${seen}" == *":${where}/"* ]]; then
            echo "${where} has to come before what is mounted in it"
        else
            seen+="${name}:${where}:"
            continue
        fi
        return 0
    done
    if [[ "${seen}" != *":@:/:"* ]]; then echo "the root is missing: @:/"; fi
}

# require_btrfs_layout — The last chance to say it, before the disk is touched
# --install does not go through the wizard or validate_config.
require_btrfs_layout() {
    local problem
    [[ "${FILESYSTEM:-}" == "btrfs" ]] || return 0
    problem=$(btrfs_layout_problem "${BTRFS_SUBVOLUMES-${BTRFS_DEFAULT_SUBVOLUMES}}")
    if [[ -n "${problem}" ]]; then
        die "The btrfs layout '${BTRFS_SUBVOLUMES}' cannot be installed: ${problem}. Nothing was changed."
    fi
}

# try — Execute a command with interactive recovery on failure
# Usage: try "description" command [args...]
try() {
    local desc="$1"
    shift

    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        einfo "[DRY-RUN] Would execute: $*"
        return 0
    fi

    while true; do
        einfo "Running: ${desc}"
        elog "Command: $*"

        local exit_code=0
        if [[ "${LIVE_OUTPUT:-0}" == "1" ]]; then
            # Show output on terminal AND log to file (pipeline, not process substitution)
            "$@" 2>&1 | tee -a "${LOG_FILE}" || exit_code=$?
        else
            "$@" >> "${LOG_FILE}" 2>&1 || exit_code=$?
        fi

        if [[ ${exit_code} -eq 0 ]]; then
            einfo "Success: ${desc}"
            return 0
        fi
        eerror "Failed (exit ${exit_code}): ${desc}"
        eerror "Command: $*"

        if [[ "${NON_INTERACTIVE:-0}" == "1" ]]; then
            die "Non-interactive mode — aborting on failure: ${desc}"
        fi

        # Restore stderr for dialog UI if it was redirected (fd 4 saved by screen_progress)
        local _stderr_redirected=0
        if { true >&4; } 2>/dev/null; then
            exec 2>&4
            _stderr_redirected=1
        fi

        local choice

        # TRY_NO_CONTINUE=1 — the caller declares that skipping this step is
        # never safe, so "continue" is not offered at all. Used for disk actions
        # whose SUCCESSOR is destructive: skipping a failed filesystem shrink
        # and then truncating the partition table entry destroys the data the
        # shrink was supposed to make room for. The menu must not present that
        # as a neutral "skip this step".
        local -a _try_opts=(
            "retry"    "Retry the command"
            "shell"    "Drop to a shell (type 'exit' to return)"
        )
        if [[ "${TRY_NO_CONTINUE:-0}" != "1" ]]; then
            _try_opts+=("continue" "Skip this step and continue")
        fi
        _try_opts+=(
            "log"      "View last 50 lines of log"
            "abort"    "Abort installation"
        )

        if command -v "${DIALOG_CMD:-dialog}" &>/dev/null; then
            # Full dialog UI available
            choice=$(dialog_menu "Command Failed: ${desc}" "${_try_opts[@]}") || choice="abort"
        else
            # No dialog (e.g. inside chroot) — simple text menu.
            #
            # Inside the chroot /dev/tty often has NO controlling terminal
            # (open() -> ENXIO) even though our stdin is still the real
            # terminal inherited through `chroot`. The old code read only
            # from /dev/tty and, on failure, defaulted _reply="a" -> abort:
            # any chroot-phase failure silently nuked the whole install +
            # teardown before the operator could even pick. Now: try
            # /dev/tty, then fall back to stdin, and NEVER silently choose
            # the destructive abort — an unreadable menu retries (visible,
            # interruptible, fixable from another console) instead.
            echo "" >&2
            echo "=== FAILED: ${desc} ===" >&2
            local _prompt="[r/s/c/a]" _menu="  (r)etry  | (s)hell  | (c)ontinue  | (a)bort"
            if [[ "${TRY_NO_CONTINUE:-0}" == "1" ]]; then
                _prompt="[r/s/a]"
                _menu="  (r)etry  | (s)hell  | (a)bort   — skipping this step is NOT safe here"
            fi
            echo "${_menu}" >&2
            local _reply="" _got=0
            if [[ -e /dev/tty ]] && read -r -p "Choice ${_prompt}: " _reply < /dev/tty 2>/dev/null; then
                _got=1
            elif [[ -t 0 ]] && read -r -p "Choice ${_prompt}: " _reply; then
                _got=1
            fi
            if [[ ${_got} -eq 0 ]]; then
                ewarn "No readable terminal for recovery menu — retrying in 15s"
                ewarn "(fix it from another console, or press Ctrl-C to abort)"
                sleep 15
                choice="retry"
            else
                case "${_reply}" in
                    r*) choice="retry" ;;
                    s*) choice="shell" ;;
                    c*) if [[ "${TRY_NO_CONTINUE:-0}" == "1" ]]; then
                            ewarn "Skipping is not allowed for this step — retrying"
                            choice="retry"
                        else
                            choice="continue"
                        fi ;;
                    a*) choice="abort" ;;
                    *)  choice="retry" ;;
                esac
            fi
        fi

        case "${choice}" in
            retry)
                ewarn "Retrying: ${desc}"
                [[ ${_stderr_redirected} -eq 1 ]] && exec 2>>"${LOG_FILE}"
                declare -f _live_preview_redraw &>/dev/null && _live_preview_redraw
                continue
                ;;
            shell)
                ewarn "Dropping to shell. Type 'exit' to return to installer."
                PS1="(gentoo-installer rescue) \w \$ " bash --norc --noprofile || true
                [[ ${_stderr_redirected} -eq 1 ]] && exec 2>>"${LOG_FILE}"
                declare -f _live_preview_redraw &>/dev/null && _live_preview_redraw
                continue
                ;;
            continue)
                if [[ "${TRY_NO_CONTINUE:-0}" == "1" ]]; then
                    ewarn "Skipping is not allowed for this step — retrying"
                    [[ ${_stderr_redirected} -eq 1 ]] && exec 2>>"${LOG_FILE}"
                    continue
                fi
                ewarn "Skipping: ${desc} (user chose to continue)"
                # Durable record (option B): a "continue" swallows the failure
                # and the phase may still set its checkpoint, so without this an
                # incomplete install looks complete. run_post_install surfaces
                # this file as a prominent end-of-install warning. SKIPPED_LOG
                # points at the target's @var-log during the chroot phase.
                { printf '%s\t%s\tcmd: %s\n' \
                    "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo '?')" \
                    "${desc}" "$*" >> "${SKIPPED_LOG}"; } 2>/dev/null || true
                [[ ${_stderr_redirected} -eq 1 ]] && exec 2>>"${LOG_FILE}"
                declare -f _live_preview_redraw &>/dev/null && _live_preview_redraw
                return 0
                ;;
            log)
                local _tmplog
                _tmplog=$(mktemp) && tail -50 "${LOG_FILE}" > "${_tmplog}" 2>/dev/null
                dialog_textbox "Log (last 50 lines)" "${_tmplog}" || true
                rm -f "${_tmplog}" 2>/dev/null
                [[ ${_stderr_redirected} -eq 1 ]] && exec 2>>"${LOG_FILE}"
                declare -f _live_preview_redraw &>/dev/null && _live_preview_redraw
                continue
                ;;
            abort)
                die "Aborted by user after failure: ${desc}"
                ;;
        esac
    done
}

# countdown — Display a countdown timer
# Usage: countdown <seconds> <message>
countdown() {
    local seconds="${1:-${COUNTDOWN_DEFAULT}}"
    local msg="${2:-Continuing in}"

    if [[ "${NON_INTERACTIVE:-0}" == "1" ]]; then
        return 0
    fi

    local i
    for ((i = seconds; i > 0; i--)); do
        printf "\r%s %d seconds... " "${msg}" "${i}" >&2
        sleep 1
    done
    printf "\r%s\n" "$(printf '%-60s' '')" >&2
}

# filesystem_tools_missing <ext4|btrfs|xfs> — What the installer needs for it and this medium lacks
filesystem_tools_missing() {
    local tool
    local -a tools=("mkfs.$1")
    if [[ "$1" == "btrfs" ]]; then tools+=(btrfs); fi     # makes the subvolumes
    for tool in "${tools[@]}"; do command -v "${tool}" &>/dev/null || echo "${tool}"; done
}

# check_dependencies — Verify required tools are available
check_dependencies() {
    local -a missing=()
    local dep

    local -a required_deps=(
        bash
        mkfs.vfat
        sfdisk
        mount
        umount
        blkid
        lsblk
        tar
        gpg
        sha512sum
        chroot
    )

    for dep in "${required_deps[@]}"; do
        if ! command -v "${dep}" &>/dev/null; then
            missing+=("${dep}")
        fi
    done

    if ! command -v wget &>/dev/null && ! command -v curl &>/dev/null; then missing+=("wget or curl"); fi

    # Found out after sfdisk, it was too late: the disk was empty and nothing could format it.
    # Under --resume nothing is formatted, and with the manual scheme only the subvolumes are made.
    local fs="${FILESYSTEM:-ext4}"
    if [[ "${_KEEP_DISK:-0}" != "1" ]] && ! checkpoint_reached "disks"; then
        while IFS= read -r dep; do
            if [[ "${PARTITION_SCHEME:-}" == "manual" && "${dep}" == mkfs.* ]]; then continue; fi
            missing+=("${dep} (${fs/xfs/XFS} was chosen)")
        done < <(filesystem_tools_missing "${fs}")
    fi

    if [[ ${#missing[@]} -gt 0 ]]; then
        eerror "Missing required dependencies:"
        local m
        for m in "${missing[@]}"; do
            eerror "  - ${m}"
        done
        return 1
    fi

    einfo "All dependencies satisfied"
    return 0
}

# is_efi — Check if booted in EFI mode
# EFI_SYSFS is overridable so the checks can be tested off a UEFI machine.
is_efi() {
    [[ -d "${EFI_SYSFS:-/sys/firmware/efi}" ]]
}

# is_efi_32bit — 64-bit CPU with 32-bit UEFI firmware (many Atom tablets and early Intel
# Macs). grub-install --target=x86_64-efi succeeds there and the machine then never
# boots, so it has to be refused up front (gentoo#11).
# Kernels without fw_platform_size say nothing; that is not a "yes".
is_efi_32bit() {
    local size=""
    read -r size 2>/dev/null < "${EFI_SYSFS:-/sys/firmware/efi}/fw_platform_size" || true
    [[ "${size}" == "32" ]]
}

# is_root — Check if running as root
is_root() {
    [[ "$(id -u)" -eq 0 ]]
}

# is_supported_arch — This installer is hardwired for amd64/x86-64 (stage3
# URL, portage profiles, GRUB x86_64-efi target, bundled x86-64 gum binary).
# On any other arch (e.g. aarch64 — Microsoft Surface Laptop 7 / Snapdragon X,
# ARM laptops/SBCs) it would download an amd64 stage3, WIPE THE DISK, then
# die on the first chroot exec. Refuse before anything destructive.
is_supported_arch() {
    case "$(uname -m 2>/dev/null)" in
        x86_64|amd64) return 0 ;;
        *) return 1 ;;
    esac
}

# ensure_dns — Write working nameservers when names do not resolve and the network is up
#
# Asks for names, not for ping: networks that drop ICMP looked like no network at all.
# Never fails: under set -e that ended the installer with nothing but a warning in the
# log. Whether there is a network is for has_network to say.
ensure_dns() {
    local name
    for name in gentoo.org google.com; do
        # Time for the second nameserver too: by default the first gets 5 seconds
        if RES_OPTIONS="timeout:2 attempts:1" timeout 15 getent hosts "${name}" &>/dev/null; then return 0; fi
    done
    if ! timeout 3 bash -c 'exec 3<>/dev/tcp/8.8.8.8/53' &>/dev/null && ! ping -c 1 -W 3 8.8.8.8 &>/dev/null; then
        ewarn "No network connectivity (even raw IP fails)"
        return 0
    fi
    # Network up but DNS broken — force working resolv.conf
    ewarn "DNS resolution failed, writing fallback nameservers"
    printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' 2>/dev/null > "${RESOLV_CONF:-/etc/resolv.conf}" ||
        ewarn "Cannot write ${RESOLV_CONF:-/etc/resolv.conf}"
}

# has_network — Check basic network connectivity
#
# Ping is dropped in many networks. So port 443 of the server the installation needs: without
# curl, which a live medium may not have, and without TLS, which fails when the clock is wrong.
# The clock is set after this.
has_network() {
    ping -c 1 -W 3 gentoo.org &>/dev/null && return 0
    ping -c 1 -W 3 google.com &>/dev/null && return 0
    timeout 8 bash -c 'exec 3<>/dev/tcp/distfiles.gentoo.org/443' &>/dev/null && return 0
    # Through a proxy only what downloads gets out, and that has settings of its own for it
    if command -v curl &>/dev/null; then
        curl -fsSL --max-time 5 -o /dev/null https://distfiles.gentoo.org/ &>/dev/null
    else
        wget -q -T 5 -O /dev/null https://distfiles.gentoo.org/ &>/dev/null
    fi
}

# mount_untouched <partition> <fstype> <dir> [option] — Look at a filesystem of
# somebody else without writing to it (void#56). The option is a subvolume, as in
# "subvol=@". Always followed by release_untouched <dir>.
#
# "ro" alone does write: after an unclean shutdown ext4, xfs, f2fs and btrfs replay their
# journal first, read-only mount or not. Under a system that is only hibernated that
# destroys the filesystem. ext4 also finishes deleting files that were still open, with
# "noload" as well, and notes errors it meets while reading; only a device that is
# read-only itself keeps it from doing so. So the device stays read-only until the
# filesystem is unmounted.
#
# Without a filesystem type the journal is not skipped, see journal_is_empty.
#
# What is seen can be older than what the journal knows. Never take "nothing there" for
# an answer that allows formatting.
mount_untouched() {
    local opts="ro" rc=0 was
    # In use: whoever mounted it has replayed the journal, and their writes must not fail
    if _device_in_use "$1"; then
        mount -o "ro${4:+,$4}" "$1" "$3" 2>/dev/null || return
        return 0
    fi
    case "$2" in
        ext3|ext4) opts+=",noload" ;;
        xfs|f2fs)  opts+=",norecovery" ;;
        btrfs)     opts+=",rescue=nologreplay" ;;
    esac
    was=$(blockdev --getro "$1" 2>/dev/null) || was=""
    case "${was}" in
        0) # Noted first, so that cleanup can give it back after Ctrl+C. In a file,
           # because many looks are taken in a subshell.
           if [[ -z "${UNTOUCHED_LIST:-}" ]]; then UNTOUCHED_LIST=$(mktemp "${TMPDIR:-/tmp}/gentoo-untouched.XXXXXX") || return 1; fi
           echo "$1 $3" >> "${UNTOUCHED_LIST}" || return 1
           blockdev --setro "$1" 2>/dev/null || rc=1 ;;
        1) ;;
        *) return 1 ;;    # no way to protect it
    esac
    if [[ ${rc} -eq 0 ]]; then
        mount -o "${opts}${4:+,$4}" "$1" "$3" 2>/dev/null || rc=$?
        # Before Linux 5.9 it was called so
        if [[ ${rc} -ne 0 && "$2" == "btrfs" ]]; then rc=0; mount -o "ro,nologreplay${4:+,$4}" "$1" "$3" 2>/dev/null || rc=$?; fi
    fi
    if [[ ${rc} -ne 0 ]]; then _unlock_untouched "$3"; fi
    return "${rc}"
}

# journal_is_empty <partition> <fstype> <dir> — Is what one sees without the journal all
# there is? Nothing may be mounted from it. Fails also when that cannot be told.
#
# The kernel refuses to mount a read-only device with something in the journal, so the
# mount is the answer. Not for btrfs: it can have a second disk, which is not locked, and
# the log would be replayed through that one. There the superblock says it: log_root, 8
# bytes at 96, is 0 without a log.
#
# Nor for f2fs: with something to recover it is mounted read-only all the same, and only
# the log of the kernel says "skipping recovery" (6.12). So nobody can tell.
journal_is_empty() {
    if [[ "$2" == "f2fs" ]]; then return 1; fi
    if [[ "$2" == "btrfs" ]]; then
        [[ "$(od -An -tu8 -j $(( 65536 + 96 )) -N 8 "$1" 2>/dev/null | tr -d ' ')" == "0" ]]
        return
    fi
    mount_untouched "$1" "" "$3" || return 1
    # Still open from the look before, it was not asked anything
    release_untouched "$3"
}

# fstype_on <partition> [what it is said to be] — The filesystem it has now
# blkid of busybox knows no options and prints a whole line: that is no answer.
fstype_on() {
    local real
    real=$(blkid -p -s TYPE -o value "$1" 2>/dev/null) || real=""
    if [[ "${real}" =~ ^[A-Za-z0-9_]+$ ]]; then echo "${real}"; else echo "${2:-}"; fi
}

# journal_knows_more <partition> <fstype> — Can there be files a look without the journal
# does not show? Then "nothing is there" is not true yet.
journal_knows_more() {
    local dir rc=0
    # Whoever has mounted it has replayed the journal
    if _device_in_use "$1"; then return 1; fi
    dir=$(mktemp -d "${TMPDIR:-/tmp}/journal.XXXXXX") || return 0
    journal_is_empty "$1" "$2" "${dir}" || rc=$?
    rmdir "${dir}" 2>/dev/null || true
    [[ ${rc} -ne 0 ]]
}

# release_untouched <dir> — Unmount it and let the device be written to again
# Fails when it was busy and could only be detached: the filesystem is then still open
# in the kernel, and mounting it once more would show the same view of it.
release_untouched() {
    local rc=0
    umount "$1" 2>/dev/null || { rc=1; umount -l "$1" 2>/dev/null || true; }
    _unlock_untouched "$1"
    return "${rc}"
}

# release_all_untouched — For cleanup: what a look has left behind when it was stopped
release_all_untouched() {
    [[ -n "${UNTOUCHED_LIST:-}" && -f "${UNTOUCHED_LIST}" ]] || return 0
    local dir
    while read -r _ dir; do
        if [[ -z "${dir}" ]]; then continue; fi
        umount "${dir}" 2>/dev/null || umount -l "${dir}" 2>/dev/null || true
        _unlock_untouched "${dir}"
        rmdir "${dir}" 2>/dev/null || true
    done <<< "$(cat "${UNTOUCHED_LIST}")"
    rm -f "${UNTOUCHED_LIST}"
}

# _unlock_untouched <dir> — The devices mount_untouched has locked for this directory
_unlock_untouched() {
    local dev dir rest=""
    [[ -n "${UNTOUCHED_LIST:-}" && -f "${UNTOUCHED_LIST}" ]] || return 0
    while read -r dev dir; do
        if [[ -z "${dev}" ]]; then continue; fi
        if [[ "${dir}" != "$1" ]]; then rest+="${dev} ${dir}"$'\n'; continue; fi
        blockdev --setrw "${dev}" 2>/dev/null || ewarn "${dev} stays read-only until a restart (blockdev --setrw ${dev})"
    done <<< "$(cat "${UNTOUCHED_LIST}")"
    printf '%s' "${rest}" > "${UNTOUCHED_LIST}"
}

# _device_in_use — Is the device part of something that is mounted or open?
#
# findmnt names one device of a btrfs, although others can belong to it: those are in
# sysfs, for as long as it is mounted. Holders are LUKS, LVM and RAID on top of it.
_device_in_use() {
    local name sys="${SYSFS_ROOT:-/sys}"
    findmnt -rn -S "$1" >/dev/null 2>&1 && return 0
    name=$(readlink -f "$1") || return 1
    # A small live system may not have findmnt, and that is not "not mounted": a device
    # made read-only under its user loses what they write
    if ! command -v findmnt >/dev/null 2>&1; then
        local dev rest
        while read -r dev rest; do
            if [[ "${dev}" == /dev/* && "$(readlink -f "${dev}")" == "${name}" ]]; then return 0; fi
        done < "${PROC_MOUNTS:-/proc/mounts}"
    fi
    name="${name##*/}"
    compgen -G "${sys}/fs/btrfs/*/devices/${name}" >/dev/null || compgen -G "${sys}/class/block/${name}/holders/*" >/dev/null
}

# _sync_esp <directory> <phase> — To the disk with what the phase has written to the ESP
#
# Stops when the device refuses: the boot loader may be incomplete. Going on ended with a system
# that does not start and with the checkpoint `finalize`, after which --resume does nothing.
# "I/O error" is what musl calls it. A sync that knows no -f is no error.
_sync_esp() {
    local why
    if why=$(LC_ALL=C sync -f "$1" 2>&1); then return 0; fi
    sync
    if [[ "${why}" != *"nput/output error"* && "${why}" != *"I/O error"* && "${why}" != *"o space left"* && "${why}" != *"ead-only file system"* ]]; then return 0; fi
    die "The EFI partition could not be written in the phase \"$2\" (${why##*: }), so the boot loader on it may be incomplete. What is installed so far is kept. Check the disk, then run ./install.sh --resume: it repeats this phase."
}

# checkpoint_set — Mark a phase as completed
checkpoint_set() {
    local name="$1"
    local meta="${2:-}"
    mkdir -p "${CHECKPOINT_DIR}"
    # What the checkpoint stands for goes to the disk first. After a power cut the
    # checkpoint could be there while files of its phase were still empty, and
    # --resume would skip that phase. The ESP is a filesystem of its own.
    if [[ "${DRY_RUN:-0}" != "1" ]]; then
        sync -f "${CHECKPOINT_DIR}" 2>/dev/null || sync
        local esp
        for esp in "${MOUNTPOINT}/efi" /efi; do
            [[ -d "${esp}" ]] || continue
            # /efi outside the chroot is that of the system the installer was started from
            if [[ "${esp}" == /efi && "${_IN_CHROOT:-0}" != "1" ]]; then sync -f "${esp}" 2>/dev/null || true; continue; fi
            _sync_esp "${esp}" "${name}"
        done
    fi
    # Optional metadata is stored as the checkpoint file's content so a later
    # resume can tell *what* was done, not just *that* it was done (e.g. which
    # kernel type was built — see checkpoint_validate "kernel").
    if [[ -n "${meta}" ]]; then
        printf '%s\n' "${meta}" > "${CHECKPOINT_DIR}/${name}"
    else
        touch "${CHECKPOINT_DIR}/${name}"
    fi
    checkpoint_settle
    einfo "Checkpoint set: ${name}"
}

# checkpoint_settle — Put the checkpoints in their place on the disk, not only in the journal
#
# --resume looks for an interrupted installation without replaying a journal
# (mount_untouched). xfs keeps what sync has written in the journal for up to half a
# minute; freezing it puts everything in its place. After every checkpoint: the directory
# with them has just changed, and half a change cannot be read at all (void#57).
checkpoint_settle() {
    [[ "${DRY_RUN:-0}" != "1" ]] || return 0
    sync -f "${CHECKPOINT_DIR}" 2>/dev/null || sync
    # Only the target with the checkpoints on it, not what an earlier run has left there:
    # fsfreeze takes any directory and freezes what it lies on.
    # Ctrl+C must not come in between, everything would hang.
    # By the filesystem that is there: in the manual scheme the config can be wrong.
    local fstype target="${MOUNTPOINT}"
    # The inner process has the target as its /
    if [[ "${_IN_CHROOT:-0}" == "1" && "${CHECKPOINT_DIR}" == "${CHECKPOINT_DIR_SUFFIX}" ]]; then target="/"; fi
    fstype=$(findmnt -nro FSTYPE "${target}" 2>/dev/null | tail -1) || fstype=""
    if [[ "${CHECKPOINT_DIR}" == "${target%/}"/* ]] && mountpoint -q "${target}" 2>/dev/null && [[ "${fstype:-${FILESYSTEM:-}}" == "xfs" ]]; then
        ( trap '' INT TERM HUP; if fsfreeze -f "${target}" 2>/dev/null; then fsfreeze -u "${target}"; fi ) || \
            die "Cannot thaw ${target}: fsfreeze -u ${target}"
    fi
}

# checkpoint_reached — Check if a phase is already completed
checkpoint_reached() {
    local name="$1"
    [[ -f "${CHECKPOINT_DIR}/${name}" ]]
}

# checkpoint_clear — Remove all checkpoints
checkpoint_clear() {
    rm -rf "${CHECKPOINT_DIR}"
    einfo "All checkpoints cleared"
}

# checkpoint_drop_from — Forget phase $1 and every later one
#
# Called when the target is emptied for the base system: the kernel, the accounts and
# the rest go with it, and their checkpoints must not say otherwise.
checkpoint_drop_from() {
    local cp_name seen=0
    for cp_name in "${CHECKPOINTS[@]}"; do
        if [[ "${cp_name}" == "$1" ]]; then seen=1; fi
        if [[ ${seen} -eq 1 ]]; then rm -f "${CHECKPOINT_DIR:?}/${cp_name:?}"; fi
    done
}

# kernel_images — The kernels in /boot of the system in directory $1 (empty: this one)
# installkernel calls them kernel-<version>, others vmlinuz-<version>.
kernel_images() {
    local f
    for f in "$1"/boot/vmlinuz-* "$1"/boot/kernel-*; do
        if [[ -f "${f}" ]]; then echo "${f}"; fi
    done
}

# remove_config_copies — Delete the configs with password hashes from the system in root $1
#
# The one for --resume, what an interrupted config_save has left next to it, and those
# copied along with the installer, whatever their names.
remove_config_copies() {
    local file
    rm -f "$1${CONFIG_ON_TARGET}" "$1${CONFIG_ON_TARGET}".??????
    [[ -n "${CHROOT_INSTALLER_DIR:-}" && -d "$1${CHROOT_INSTALLER_DIR:-}" ]] || return 0
    while IFS= read -r file; do
        rm -f "${file}"
    done < <(grep -rlE '^(ROOT|USER)_PASSWORD_HASH=' "$1${CHROOT_INSTALLER_DIR}" 2>/dev/null || true)
}

# checkpoint_validate — Check if a checkpoint's artifact actually exists
# Returns 0 if checkpoint is valid, 1 if it should be re-run
checkpoint_validate() {
    local name="$1"
    case "${name}" in
        preflight)
            return 1 ;;  # always re-run (fast)
        disks)
            [[ -b "${ROOT_PARTITION:-}" ]] && mountpoint -q "${MOUNTPOINT}" 2>/dev/null ;;
        stage3_extract)
            [[ -f "${MOUNTPOINT}/etc/gentoo-release" ]] ;;
        portage_preconfig)
            [[ -f "${MOUNTPOINT}/etc/portage/make.conf" ]] ;;
        stage3_download|stage3_verify)
            # stage3_extract deletes the tarball when it is done with it
            if checkpoint_reached stage3_extract && checkpoint_validate stage3_extract; then return 0; fi
            ls "${MOUNTPOINT}"/stage3-*.tar.* &>/dev/null 2>&1 ;;
        chroot)
            [[ -f "${MOUNTPOINT}${CHECKPOINT_DIR_SUFFIX}/finalize" ]] ;;
        kernel)
            # A kernel must exist on the target, not on the live system...
            if [[ -z "$(kernel_images "${MOUNTPOINT}")" ]]; then return 1; fi
            # ...and it must be the kernel type the user wants *now*. The
            # checkpoint file records the type it was built for; if the user
            # switched (e.g. dist-kernel → genkernel on a re-run or --resume)
            # the recorded type won't match KERNEL_TYPE, so the phase must
            # re-run instead of silently keeping the old kernel.
            local recorded
            recorded=$(cat "${CHECKPOINT_DIR}/kernel" 2>/dev/null) || true
            recorded="${recorded//[[:space:]]/}"
            [[ -z "${recorded}" ]] && return 0  # legacy checkpoint (no type) — trust it
            [[ "${recorded}" == "${KERNEL_TYPE:-dist-kernel}" ]] ;;
        *)
            return 0 ;;  # trust checkpoint for the rest
    esac
}

# checkpoint_migrate_to_target — Move checkpoints from /tmp to target disk
# Called after mounting filesystems so checkpoints survive reformat
#
# The set in CHECKPOINT_DIR is the one that counts. With --resume it is a copy of
# what the target has, without those that failed validation: left on the target, they
# came back here and their phases were skipped after all.
checkpoint_migrate_to_target() {
    local target_dir="${MOUNTPOINT}${CHECKPOINT_DIR_SUFFIX}" f
    [[ "${CHECKPOINT_DIR}" == "${target_dir}" ]] && return 0
    mkdir -p "${target_dir}" "${CHECKPOINT_DIR}"
    if cp -a "${CHECKPOINT_DIR}/." "${target_dir}/" 2>/dev/null; then
        for f in "${target_dir}"/*; do
            if [[ -f "${f}" && ! -e "${CHECKPOINT_DIR}/${f##*/}" ]]; then rm -f "${f}"; fi
        done
        rm -rf "${CHECKPOINT_DIR}"
    else
        ewarn "Failed to copy checkpoints to target — keeping originals in ${CHECKPOINT_DIR}"
        return 0
    fi
    CHECKPOINT_DIR="${target_dir}"
    export CHECKPOINT_DIR
}

# --- Config inference from installed partition ---

# _partition_to_disk — Strip partition suffix to get disk device
# /dev/sda2 -> /dev/sda, /dev/nvme0n1p3 -> /dev/nvme0n1, /dev/mmcblk0p1 -> /dev/mmcblk0
# By name only: the device may not exist (a config written on another boot).
_partition_to_disk() {
    local part="$1"
    if [[ "${part}" =~ ^(/dev/[a-z]+[0-9]([a-z0-9]*[0-9])?)p[0-9]+$ ]]; then
        echo "${BASH_REMATCH[1]}"
    elif [[ "${part}" =~ ^/dev/(mmcblk|loop|nbd|pmem|md)[0-9]+$ ]]; then
        echo "${part}"
    elif [[ "${part}" =~ ^(/dev/[a-z]+)[0-9]+$ ]]; then
        echo "${BASH_REMATCH[1]}"
    else
        echo "${part}"
    fi
}

# _partition_path — Device path of partition number $2 on disk $1
_partition_path() {
    if [[ "$1" =~ [0-9]$ ]]; then echo "$1p$2"; else echo "$1$2"; fi
}

# whole_disk_of — The disk an existing device is on, through LUKS and LVM too
whole_disk_of() {
    local disk
    disk=$(lsblk -nsrpo NAME,TYPE "$1" 2>/dev/null | awk '$2 == "disk" { print $1; exit }') || true
    if [[ -n "${disk}" ]]; then echo "${disk}"; else _partition_to_disk "$1"; fi
}

# is_on_partition — is device $1 the partition $2, or built on it (LVM, LUKS)?
is_on_partition() {
    [[ -n "$1" && -n "$2" ]] || return 1
    same_device "$1" "$2" || \
        lsblk -nsrpo NAME "$1" 2>/dev/null | grep -xF -- "$2" >/dev/null
}

# same_device — do two paths name the same device?
same_device() {
    local first
    # A path that leads nowhere is not the same device as another such path
    first=$(readlink -f "$1" 2>/dev/null) || return 1
    [[ -n "${first}" && "${first}" == "$(readlink -f "$2" 2>/dev/null)" ]]
}

# _resolve_uuid — Resolve UUID to device path
_resolve_uuid() {
    blkid -U "$1" 2>/dev/null || true
}

# _infer_from_fstab — Parse /etc/fstab for partition and filesystem info
_infer_from_fstab() {
    local mp="$1"
    local fstab="${mp}/etc/fstab"
    [[ -f "${fstab}" ]] || return 0

    local line dev mpoint fstype opts rest
    while IFS= read -r line; do
        [[ "${line}" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${line}" || "${line}" =~ ^[[:space:]]*$ ]] && continue

        read -r dev mpoint fstype opts rest <<< "${line}" || true
        [[ -z "${dev}" || -z "${mpoint}" ]] && continue

        # Resolve UUID= to device path
        if [[ "${dev}" =~ ^UUID=(.+)$ ]]; then
            local uuid="${BASH_REMATCH[1]}"
            local resolved
            resolved=$(_resolve_uuid "${uuid}")
            [[ -n "${resolved}" ]] && dev="${resolved}"
        fi

        case "${mpoint}" in
            /)
                if [[ -n "${dev}" && ! "${dev}" =~ ^UUID= ]]; then
                    ROOT_PARTITION="${dev}"
                    export ROOT_PARTITION
                fi
                case "${fstype}" in
                    ext4|xfs)
                        FILESYSTEM="${fstype}"
                        export FILESYSTEM
                        ;;
                    btrfs)
                        FILESYSTEM="btrfs"
                        export FILESYSTEM
                        if [[ "${opts}" =~ subvol=/?([^,:]+) ]]; then
                            # The layout itself. A bare "yes" was read by
                            # mount_filesystems as a subvolume of that name.
                            BTRFS_SUBVOLUMES="${BASH_REMATCH[1]}:/"
                        else
                            # Installed without subvolumes. Left unset, config_load
                            # would fill in the default layout and fstab would
                            # point at a @ that is not there.
                            BTRFS_SUBVOLUMES=""
                        fi
                        export BTRFS_SUBVOLUMES
                        ;;
                esac
                ;;
            /boot/efi|/boot|/efi)
                if [[ "${fstype}" == "vfat" && -n "${dev}" && ! "${dev}" =~ ^UUID= ]]; then
                    ESP_PARTITION="${dev}"
                    export ESP_PARTITION
                fi
                ;;
        esac

        # The other btrfs subvolumes
        if [[ "${fstype}" == "btrfs" && "${mpoint}" != "/" && -n "${BTRFS_SUBVOLUMES:-}" && \
              "${opts}" =~ subvol=/?([^,:]+) && "${mpoint}" == /* && "/${mpoint}/" != */../* && "${mpoint}" != *:* ]]; then
            BTRFS_SUBVOLUMES+=":${BASH_REMATCH[1]//\\040/ }:${mpoint}"
        fi

        # Swap detection by fstype
        # A file is no partition: taken for one it matched no disk, and --resume stopped
        if [[ "${fstype}" == "swap" && "${dev}" == /* && "${dev}" != /dev/* ]]; then
            SWAP_TYPE="file"
            export SWAP_TYPE
        elif [[ "${fstype}" == "swap" && -n "${dev}" && ! "${dev}" =~ ^UUID= ]]; then
            SWAP_PARTITION="${dev}"
            SWAP_TYPE="partition"
            export SWAP_PARTITION SWAP_TYPE
        fi
    done < "${fstab}"
}

# _infer_from_make_conf — Extract settings from /etc/portage/make.conf
_infer_from_make_conf() {
    local mp="$1"
    local makeconf="${mp}/etc/portage/make.conf"
    [[ -f "${makeconf}" ]] || return 0

    local line varname value
    while IFS= read -r line; do
        [[ "${line}" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${line}" || "${line}" =~ ^[[:space:]]*$ ]] && continue
        [[ "${line}" == *=* ]] || continue

        varname="${line%%=*}"
        value="${line#*=}"
        # Strip surrounding quotes
        value="${value#\"}"
        value="${value%\"}"
        value="${value#\'}"
        value="${value%\'}"

        case "${varname}" in
            VIDEO_CARDS)
                VIDEO_CARDS="${value}"
                export VIDEO_CARDS
                # Detect hybrid GPU from multi-vendor VIDEO_CARDS
                local _has_nvidia=0 _has_amd=0 _has_intel=0
                [[ " ${value} " == *" nvidia "* || "${value}" == *"nvidia"* ]] && _has_nvidia=1
                [[ " ${value} " == *" amdgpu "* || "${value}" == *"amdgpu"* ]] && _has_amd=1
                [[ " ${value} " == *" intel "* || "${value}" == *"intel"* ]] && _has_intel=1
                if (( _has_nvidia + _has_amd + _has_intel >= 2 )); then
                    HYBRID_GPU="yes"
                    export HYBRID_GPU
                    if (( _has_intel && _has_nvidia )); then
                        IGPU_VENDOR="intel"; DGPU_VENDOR="nvidia"; GPU_VENDOR="nvidia"
                    elif (( _has_amd && _has_nvidia )); then
                        IGPU_VENDOR="amd"; DGPU_VENDOR="nvidia"; GPU_VENDOR="nvidia"
                    elif (( _has_intel && _has_amd )); then
                        IGPU_VENDOR="intel"; DGPU_VENDOR="amd"; GPU_VENDOR="amd"
                    fi
                    export IGPU_VENDOR DGPU_VENDOR GPU_VENDOR
                else
                    HYBRID_GPU="no"
                    export HYBRID_GPU
                    case "${value}" in
                        *nvidia*) GPU_VENDOR="nvidia" ;;
                        *amdgpu*) GPU_VENDOR="amd" ;;
                        *intel*)  GPU_VENDOR="intel" ;;
                    esac
                    export GPU_VENDOR
                fi
                ;;
            CPU_FLAGS_X86)
                CPU_FLAGS="${value}"
                export CPU_FLAGS
                ;;
            COMMON_FLAGS|CFLAGS)
                if [[ "${value}" =~ -march=([^[:space:]]+) ]]; then
                    CPU_MARCH="${BASH_REMATCH[1]}"
                    export CPU_MARCH
                fi
                ;;
            USE)
                if [[ " ${value} " == *" systemd "* ]]; then
                    INIT_SYSTEM="systemd"
                    export INIT_SYSTEM
                elif [[ " ${value} " == *" -systemd "* ]]; then
                    INIT_SYSTEM="openrc"
                    export INIT_SYSTEM
                fi
                ;;
            GENTOO_MIRRORS)
                # Take first mirror URL
                MIRROR_URL="${value%% *}"
                export MIRROR_URL
                ;;
        esac
    done < "${makeconf}"
}

# _infer_from_hostname — Read hostname from system config
_infer_from_hostname() {
    local mp="$1"

    # systemd: /etc/hostname
    if [[ -f "${mp}/etc/hostname" ]]; then
        local h
        h=$(sed -n '/^[[:space:]]*$/d; /^[[:space:]]*#/d; p; q' "${mp}/etc/hostname") || true
        h="${h%%[[:space:]]*}"
        if [[ -n "${h}" ]]; then
            HOSTNAME="${h}"
            export HOSTNAME
            return 0
        fi
    fi

    # openrc: /etc/conf.d/hostname (sed, not source — per CLAUDE.md)
    if [[ -f "${mp}/etc/conf.d/hostname" ]]; then
        local h
        h=$(sed -n "s/^hostname=[\"']*\([^\"']*\).*/\1/p; T; q" "${mp}/etc/conf.d/hostname") || true
        if [[ -n "${h}" ]]; then
            HOSTNAME="${h}"
            export HOSTNAME
            return 0
        fi
    fi
}

# _xkb_keyboard — The keymap of the console as a graphical session knows it
#
# Sets XKB_LAYOUT, XKB_VARIANT and XKB_OPTIONS. The names are not the same ("uk" is "gb"),
# and a wrong variant is a password that cannot be typed. After kbd-model-map of systemd,
# which OpenRC does not have. Returns 1 for a name it does not know: the American then.
_xkb_keyboard() {
    local LC_ALL=C map="${KEYMAP:-us}" name
    XKB_LAYOUT="" XKB_VARIANT="" XKB_OPTIONS=""
    case "${map}" in
        us-acentos)            XKB_LAYOUT=us XKB_VARIANT=intl ;;
        dvorak-l|dvorak-r)     XKB_LAYOUT=us XKB_VARIANT="${map}" ;;
        dvorak-programmer)     XKB_LAYOUT=us XKB_VARIANT=dvp ;;
        dvorak|colemak)        XKB_LAYOUT=us XKB_VARIANT="${map}" ;;
        uk|uk-*)               XKB_LAYOUT=gb ;;
        jp*)                   XKB_LAYOUT=jp ;;
        la-latin1)             XKB_LAYOUT=latam ;;
        cf|cf-*)               XKB_LAYOUT=ca ;;
        sv|sv-*)               XKB_LAYOUT=se ;;
        sg|sg-*|de_CH*)        XKB_LAYOUT=ch ;;
        fr_CH*)                XKB_LAYOUT=ch XKB_VARIANT=fr ;;
        fr-bepo*)              XKB_LAYOUT=fr XKB_VARIANT=bepo ;;
        cz-qwerty)             XKB_LAYOUT=cz XKB_VARIANT=qwerty ;;
        # These start as American, and a key makes them Czech, Slovak or Lithuanian
        cz-lat2*|cz-cp1250)    XKB_LAYOUT=us,cz ;;
        sk-qwerty|sk-prog-qwerty) XKB_LAYOUT=us,sk ;;
        lt|lt.l4)              XKB_LAYOUT=lt XKB_VARIANT=us ;;
        # No layout has the letters and digits where these have them
        sk-*qwertz|trf-*)      XKB_LAYOUT=us; return 1 ;;
        de-*nodeadkeys)        XKB_LAYOUT=de XKB_VARIANT=nodeadkeys ;;
        hu101)                 XKB_LAYOUT=hu XKB_VARIANT=qwerty ;;
        croat)                 XKB_LAYOUT=hr ;;
        slovene)               XKB_LAYOUT=si ;;
        trf*|tr_f*)            XKB_LAYOUT="tr" XKB_VARIANT=f ;;
        trq*|tr_q*)            XKB_LAYOUT="tr" ;;
        et|et-*)               XKB_LAYOUT=ee ;;
        sr-latin)              XKB_LAYOUT=rs XKB_VARIANT=latin ;;
        sr-*)                  XKB_LAYOUT=rs ;;
        *)  name="${map%%[^a-z]*}"    # pl2, de-latin1, br-abnt2
            case "${name}" in
                be|bg|by|br|cz|de|dk|es|fi|fr|gr|hu|il|is|it|lt|lv|mk|nl|no|pl|pt|ro|ru|se|sk|ua|us) XKB_LAYOUT="${name}" ;;
                *) XKB_LAYOUT=us; return 1 ;;
            esac ;;
    esac
    # No Latin letters on it: a password could not be typed. That one first, Alt+Shift switches
    case "${XKB_LAYOUT}:${XKB_VARIANT}" in
        ru:|ua:|by:|bg:|gr:|mk:|il:|rs:) XKB_LAYOUT="us,${XKB_LAYOUT}" ;;
    esac
    if [[ "${XKB_LAYOUT}" == us,* ]]; then XKB_OPTIONS="grp:alt_shift_toggle"; fi
}

# _use_keymap_now — The passwords are typed next, with the keyboard they will be typed
# with later. Otherwise "y" and "z" change places on a German one, and nobody gets in.
# Only the console itself: over SSH and in a window the characters come ready.
_use_keymap_now() {
    local map="${KEYMAP:-us}"
    if [[ "${DRY_RUN:-0}" == "1" || ! "$(tty)" =~ ^/dev/tty[0-9]+$ ]]; then return 0; fi
    # The login screen will have the American one, so the password is typed with that
    if ! _xkb_keyboard && [[ "${DESKTOP_TYPE:-none}" != "none" ]]; then map=us; fi
    if loadkeys "${map}" &>/dev/null; then return 0; fi
    dialog_msgbox "Keyboard" "This console could not be switched to '${map}'. If the name is right, the installed system will use it, so type passwords with letters and digits that are in the same place on both keyboards." || true
}

# _infer_from_timezone — Read timezone
_infer_from_timezone() {
    local mp="$1"

    if [[ -f "${mp}/etc/timezone" ]]; then
        local tz
        tz=$(sed -n '/^[[:space:]]*$/d; /^[[:space:]]*#/d; p; q' "${mp}/etc/timezone") || true
        tz="${tz%%[[:space:]]*}"
        if [[ -n "${tz}" && "${tz}" != "Factory" ]]; then
            TIMEZONE="${tz}"
            export TIMEZONE
            return 0
        fi
    fi

    # Fallback: readlink /etc/localtime
    if [[ -L "${mp}/etc/localtime" ]]; then
        local target
        target=$(readlink "${mp}/etc/localtime" 2>/dev/null) || true
        # Factory is what stage3 comes with: nobody has chosen a zone yet
        if [[ "${target}" == *zoneinfo/* && "${target}" != */Factory ]]; then
            TIMEZONE="${target#*zoneinfo/}"
            export TIMEZONE
            return 0
        fi
    fi
}

# _infer_from_locale — Read locale from locale.gen
_infer_from_locale() {
    local mp="$1"
    local localegen="${mp}/etc/locale.gen"
    [[ -f "${localegen}" ]] || return 0

    local line
    while IFS= read -r line; do
        [[ "${line}" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${line}" || "${line}" =~ ^[[:space:]]*$ ]] && continue
        # First uncommented line, e.g. "pl_PL.UTF-8 UTF-8"
        local loc="${line%% *}"
        if [[ -n "${loc}" ]]; then
            LOCALE="${loc}"
            export LOCALE
            return 0
        fi
    done < "${localegen}"
}

# _infer_from_keymap — Read keymap from vconsole.conf or conf.d/keymaps
_infer_from_keymap() {
    local mp="$1"

    # systemd: /etc/vconsole.conf
    if [[ -f "${mp}/etc/vconsole.conf" ]]; then
        local km
        km=$(sed -n "s/^KEYMAP=[\"']*\([^\"']*\).*/\1/p; T; q" "${mp}/etc/vconsole.conf") || true
        if [[ -n "${km}" ]]; then
            KEYMAP="${km}"
            export KEYMAP
            return 0
        fi
    fi

    # openrc: /etc/conf.d/keymaps
    if [[ -f "${mp}/etc/conf.d/keymaps" ]]; then
        local km
        km=$(sed -n "s/^keymap=[\"']*\([^\"']*\).*/\1/p; T; q" "${mp}/etc/conf.d/keymaps") || true
        if [[ -n "${km}" ]]; then
            KEYMAP="${km}"
            export KEYMAP
            return 0
        fi
    fi
}

# _infer_from_kernel_keywords — Detect kernel type from package.accept_keywords
_infer_from_kernel_keywords() {
    local mp="$1"
    local kwdir="${mp}/etc/portage/package.accept_keywords"
    [[ -d "${kwdir}" ]] || return 0

    if grep -rq "sys-kernel/gentoo-kernel-bin" "${kwdir}/" 2>/dev/null; then
        KERNEL_TYPE="dist-kernel"
        export KERNEL_TYPE
        return 0
    fi

    if grep -rq "sys-kernel/gentoo-sources" "${kwdir}/" 2>/dev/null; then
        KERNEL_TYPE="genkernel"
        export KERNEL_TYPE
        return 0
    fi
}

# _infer_rog_from_overlay — Detect zGentoo overlay (ASUS ROG tools)
_infer_rog_from_overlay() {
    local mp="$1"

    if [[ -f "${mp}/etc/portage/repos.conf/zgentoo.conf" || -d "${mp}/var/db/repos/zgentoo" ||
          -d "${mp}/var/db/repos/zGentoo" ]] || \
       grep -rqsF '[zGentoo]' "${mp}/etc/portage/repos.conf"; then
        ENABLE_ASUSCTL="yes"
        export ENABLE_ASUSCTL
    fi
}

# _infer_surface_from_overlay — Detect linux-surface overlay and Surface tools
_infer_surface_from_overlay() {
    local mp="$1"

    if [[ -f "${mp}/etc/portage/repos.conf/linux-surface.conf" ]] || \
       [[ -d "${mp}/var/db/repos/linux-surface" ]] || \
       grep -rqsF '[linux-surface]' "${mp}/etc/portage/repos.conf"; then
        SURFACE_DETECTED=1
        export SURFACE_DETECTED
    fi

    local kwdir="${mp}/etc/portage/package.accept_keywords"
    if [[ -d "${kwdir}" ]]; then
        if grep -rq "sys-kernel/surface-sources" "${kwdir}/" 2>/dev/null; then
            KERNEL_TYPE="surface-kernel"
            SURFACE_DETECTED=1
            export KERNEL_TYPE SURFACE_DETECTED
        elif grep -rq "# surface-genkernel" "${kwdir}/" 2>/dev/null; then
            KERNEL_TYPE="surface-genkernel"
            SURFACE_DETECTED=1
            export KERNEL_TYPE SURFACE_DETECTED
        fi

        if grep -rqE "/iptsd([-[:space:]]|\$)" "${kwdir}/" 2>/dev/null; then
            ENABLE_IPTSD="yes"
            export ENABLE_IPTSD
        fi
        if grep -rqE "/surface-control([-[:space:]]|\$)" "${kwdir}/" 2>/dev/null; then
            ENABLE_SURFACE_CONTROL="yes"
            export ENABLE_SURFACE_CONTROL
        fi
    fi
}

# _infer_fingerprint_from_packages — Detect fprintd installation
_infer_fingerprint_from_packages() {
    local mp="$1"
    if ls "${mp}/var/db/pkg/sys-auth/fprintd-"* &>/dev/null 2>&1 || \
       [[ -x "${mp}/usr/bin/fprintd-enroll" ]]; then
        ENABLE_FINGERPRINT="yes"; FINGERPRINT_DETECTED=1
        export ENABLE_FINGERPRINT FINGERPRINT_DETECTED
    fi
}

# _infer_thunderbolt_from_packages — Detect bolt installation
_infer_thunderbolt_from_packages() {
    local mp="$1"
    if ls "${mp}/var/db/pkg/sys-apps/bolt-"* &>/dev/null 2>&1 || \
       [[ -x "${mp}/usr/bin/boltctl" ]]; then
        ENABLE_THUNDERBOLT="yes"; THUNDERBOLT_DETECTED=1
        export ENABLE_THUNDERBOLT THUNDERBOLT_DETECTED
    fi
}

# _infer_sensors_from_packages — Detect iio-sensor-proxy installation
_infer_sensors_from_packages() {
    local mp="$1"
    if ls "${mp}/var/db/pkg/gnome-extra/iio-sensor-proxy-"* &>/dev/null 2>&1; then
        ENABLE_SENSORS="yes"; SENSORS_DETECTED=1
        export ENABLE_SENSORS SENSORS_DETECTED
    fi
}

# _infer_wwan_from_packages — Detect ModemManager installation
_infer_wwan_from_packages() {
    local mp="$1"
    if ls "${mp}/var/db/pkg/net-misc/modemmanager-"* &>/dev/null 2>&1; then
        ENABLE_WWAN="yes"; WWAN_DETECTED=1
        export ENABLE_WWAN WWAN_DETECTED
    fi
}

# _infer_grub_theme — Detect graphical GRUB theme
_infer_grub_theme() {
    local mp="$1"
    if [[ -f "${mp}/boot/grub/themes/gentoo/theme.txt" ]] || \
       grep -q 'GRUB_THEME=' "${mp}/etc/default/grub" 2>/dev/null; then
        ENABLE_GRUB_THEME="yes"
        export ENABLE_GRUB_THEME
    fi
}

# _infer_guru_and_compositors — Detect the GURU overlay, Hyprland and niri
_infer_guru_and_compositors() {
    local portage="$1/etc/portage"

    if [[ -f "${portage}/repos.conf/guru.conf" ]] || \
       grep -rqsF '[guru]' "${portage}/repos.conf"; then
        ENABLE_GURU="yes"
        export ENABLE_GURU
    fi
    if grep '^gui-wm/hyprland' "${portage}/package.unmask/hyprland" >/dev/null 2>&1; then
        ENABLE_HYPRLAND="yes"
        export ENABLE_HYPRLAND
    fi
    if grep '^gui-wm/niri ' "${portage}/package.accept_keywords/niri" >/dev/null 2>&1; then
        ENABLE_NIRI="yes"
        export ENABLE_NIRI
    fi
}

# _infer_swap_type — Detect swap type if fstab didn't have swap partition
_infer_swap_type() {
    local mp="$1"

    # Already set from fstab?
    [[ -n "${SWAP_TYPE:-}" ]] && return 0

    # zram-generator (systemd)
    if [[ -f "${mp}/etc/systemd/zram-generator.conf" ]]; then
        SWAP_TYPE="zram"
        export SWAP_TYPE
        return 0
    fi

    # zram-init (openrc)
    if [[ -f "${mp}/etc/conf.d/zram-init" ]]; then
        SWAP_TYPE="zram"
        export SWAP_TYPE
        return 0
    fi

    # swap file
    if [[ -f "${mp}/var/swapfile" ]] || [[ -f "${mp}/swapfile" ]]; then
        SWAP_TYPE="file"
        export SWAP_TYPE
        return 0
    fi

    # Nothing there yet is not "none": before the swap phase it is only not known
    checkpoint_reached "swap_setup" || return 0
    SWAP_TYPE="none"
    export SWAP_TYPE
}

# _infer_desktop_type — Detect installed desktop environment
_infer_desktop_type() {
    local mp="$1"

    # Check for KDE Plasma
    if [[ -d "${mp}/usr/share/plasma" ]] || \
       [[ -d "${mp}/etc/sddm.conf.d" ]] || \
       [[ -f "${mp}/usr/bin/plasmashell" ]]; then
        DESKTOP_TYPE="plasma"
    # Check for GNOME
    elif [[ -f "${mp}/usr/bin/gnome-shell" ]] || \
         [[ -d "${mp}/etc/gdm" ]] || \
         [[ -d "${mp}/usr/share/gnome-shell" ]]; then
        DESKTOP_TYPE="gnome"
    else
        DESKTOP_TYPE="none"
    fi
    export DESKTOP_TYPE
}

# _infer_partition_scheme — Determine if auto or dual-boot
# By the disk of the ESP. Another system on the same disk: scheme_from_neighbours.
_infer_partition_scheme() {
    local esp_disk="" root_disk=""

    if [[ -n "${ESP_PARTITION:-}" ]]; then
        esp_disk=$(_partition_to_disk "${ESP_PARTITION}")
    fi
    if [[ -n "${TARGET_DISK:-}" ]]; then
        root_disk="${TARGET_DISK}"
    fi

    if [[ -n "${esp_disk}" && -n "${root_disk}" && "${esp_disk}" != "${root_disk}" ]]; then
        PARTITION_SCHEME="dual-boot"
        ESP_REUSE="yes"
        export PARTITION_SCHEME ESP_REUSE
    else
        PARTITION_SCHEME="auto"
        export PARTITION_SCHEME
    fi
}

# _infer_init_system_fallback — Detect init system from filesystem if make.conf didn't tell us
_infer_init_system_fallback() {
    local mp="$1"
    [[ -n "${INIT_SYSTEM:-}" ]] && return 0

    if [[ -d "${mp}/etc/systemd" ]]; then
        INIT_SYSTEM="systemd"
        export INIT_SYSTEM
    elif [[ -f "${mp}/etc/conf.d/hostname" ]]; then
        INIT_SYSTEM="openrc"
        export INIT_SYSTEM
    fi
}

# _infer_sufficient_config — Check if inferred config has minimum required vars
_infer_sufficient_config() {
    [[ -n "${ROOT_PARTITION:-}" ]] || return 1
    [[ -n "${ESP_PARTITION:-}" ]] || return 1
    [[ -n "${FILESYSTEM:-}" ]] || return 1
    [[ -n "${TARGET_DISK:-}" ]] || return 1
    [[ -n "${INIT_SYSTEM:-}" ]] || return 1
    return 0
}

# _infer_all — Run every reader against one root directory
_infer_all() {
    local mp="$1"
    # Each one is defensive: a missing file means "nothing learned"
    _infer_from_fstab "${mp}"
    _infer_from_make_conf "${mp}"
    _infer_from_hostname "${mp}"
    _infer_from_timezone "${mp}"
    _infer_from_locale "${mp}"
    _infer_from_keymap "${mp}"
    _infer_from_kernel_keywords "${mp}"
    _infer_guru_and_compositors "${mp}"
    _infer_rog_from_overlay "${mp}"
    _infer_surface_from_overlay "${mp}"
    _infer_fingerprint_from_packages "${mp}"
    _infer_thunderbolt_from_packages "${mp}"
    _infer_sensors_from_packages "${mp}"
    _infer_wwan_from_packages "${mp}"
    _infer_grub_theme "${mp}"
    _infer_swap_type "${mp}"
    _infer_desktop_type "${mp}"
    _infer_init_system_fallback "${mp}"
    return 0
}

# infer_config_from_partition — Read config from an installed system's files
# Usage: infer_config_from_partition /dev/sdX2 ext4
# Returns: 0 = sufficient config inferred, 1 = insufficient
infer_config_from_partition() {
    local part="$1"
    local fstype="$2"

    # Set direct values from arguments
    ROOT_PARTITION="${part}"
    FILESYSTEM="${fstype}"
    TARGET_DISK=$(whole_disk_of "${part}")
    export ROOT_PARTITION FILESYSTEM TARGET_DISK

    with_installed_root "${part}" "${fstype}" _infer_all || true
    _infer_partition_scheme

    if _infer_sufficient_config; then
        einfo "Config inference: sufficient configuration inferred from ${part}"
        return 0
    else
        ewarn "Config inference: insufficient data from ${part}"
        return 1
    fi
}

# bytes_to_human — Convert bytes to human readable
bytes_to_human() {
    local bytes="$1"
    if ((bytes >= 1073741824)); then
        printf "%.1f GiB" "$(echo "scale=1; ${bytes}/1073741824" | bc)"
    elif ((bytes >= 1048576)); then
        printf "%.1f MiB" "$(echo "scale=1; ${bytes}/1048576" | bc)"
    elif ((bytes >= 1024)); then
        printf "%.1f KiB" "$(echo "scale=1; ${bytes}/1024" | bc)"
    else
        printf "%d B" "${bytes}"
    fi
}

# get_cpu_count — Number of CPUs
get_cpu_count() {
    nproc 2>/dev/null || echo 4
}

# generate_password_hash — Create SHA-512 password hash
generate_password_hash() {
    local password="$1"
    openssl passwd -6 -stdin <<< "${password}" 2>/dev/null || \
    mkpasswd -m sha-512 --stdin <<< "${password}" 2>/dev/null || \
    { eerror "Cannot generate password hash: neither openssl nor mkpasswd available"; return 1; }
}
