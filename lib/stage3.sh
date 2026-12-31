#!/usr/bin/env bash
# stage3.sh — Download, GPG verify, SHA512 check, extract stage3 tarball
source "${LIB_DIR}/protection.sh"

# _find_stage3_file — Locate stage3 tarball on mountpoint if STAGE3_FILE not set
# Needed when stage3_download checkpoint was reached but STAGE3_FILE wasn't exported
_find_stage3_file() {
    if [[ -n "${STAGE3_FILE:-}" && -f "${STAGE3_FILE}" ]]; then
        return 0
    fi
    local f
    for f in "${MOUNTPOINT}"/stage3-amd64-*.tar.xz; do
        if [[ -f "${f}" ]]; then
            STAGE3_FILE="${f}"
            STAGE3_FILENAME=$(basename "${f}")
            export STAGE3_FILE STAGE3_FILENAME
            einfo "Found stage3 tarball: ${f}"
            return 0
        fi
    done
    return 1
}

# stage3_get_url — Determine the correct stage3 URL based on init system
stage3_get_url() {
    local init="${INIT_SYSTEM:-systemd}"
    local latest_url

    case "${init}" in
        systemd) latest_url="${STAGE3_LATEST_URL}" ;;
        openrc)  latest_url="${STAGE3_LATEST_OPENRC_URL}" ;;
    esac

    einfo "Fetching stage3 URL from ${latest_url}..."

    local stage3_path
    stage3_path=$(wget -qO- "${latest_url}" 2>/dev/null | \
                  grep -v '^#' | grep -m1 'stage3-amd64' | awk '{print $1}') || \
        die "Failed to fetch stage3 URL"

    echo "${STAGE3_BASE_URL}/${stage3_path}"
}

# stage3_download — Download stage3 tarball + signatures
stage3_download() {
    einfo "Downloading stage3 tarball..."

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would download stage3"
        return 0
    fi

    local url
    url=$(stage3_get_url)
    local filename
    filename=$(basename "${url}")
    local dest="${MOUNTPOINT}/${filename}"

    # From an earlier, interrupted run: the check would be of one file, and an older one,
    # never checked, would be unpacked
    rm -f "${MOUNTPOINT:?}"/stage3-amd64-*.tar.xz*

    # Download tarball. Without it there is nothing to go on with, so no "continue"
    if [[ "${LIVE_OUTPUT:-0}" == "1" ]]; then
        TRY_NO_CONTINUE=1 try "Downloading stage3 tarball" \
            wget --progress=bar:force -O "${dest}" "${url}"
    else
        TRY_NO_CONTINUE=1 try "Downloading stage3 tarball" \
            wget -q -O "${dest}" "${url}"
    fi

    # Download DIGESTS (GPG clearsigned, contains SHA512 hashes)
    TRY_NO_CONTINUE=1 try "Downloading DIGESTS" \
        wget -q -O "${dest}.DIGESTS" "${url}.DIGESTS"

    STAGE3_FILE="${dest}"
    STAGE3_FILENAME="${filename}"
    export STAGE3_FILE STAGE3_FILENAME

    einfo "Stage3 downloaded: ${dest}"
}

# --- Is it from Gentoo? ---------------------------------------------------------

# The keyring of this check. Not the one of root: a signature by any key in there would do.
_STAGE3_KEYRING=""

_stage3_gpg() {
    gpg --homedir "${_STAGE3_KEYRING}" --batch --no-tty --no-auto-check-trustdb --trust-model always "$@"
}

# stage3_drop_keyring — Also called by the exit trap. gpg leaves servers of its own running.
stage3_drop_keyring() {
    if [[ -z "${_STAGE3_KEYRING}" ]]; then return 0; fi
    gpgconf --homedir "${_STAGE3_KEYRING}" --kill all &>/dev/null || true
    rm -rf "${_STAGE3_KEYRING}"
    _STAGE3_KEYRING=""
}

# _stage3_within <seconds> <command...> — With a time limit, and Ctrl-C works all the same:
# otherwise timeout is in a process group of its own, which the terminal does not reach
_stage3_within() {
    local -a options=()
    if timeout --foreground 1 true &>/dev/null; then options=(--foreground); fi     # not in busybox
    timeout "${options[@]}" "$@"
}

# _stage3_add_key <keyserver|list|local> — One place the release key can come from. Where it
# comes from does not matter, it has to have the fingerprint GENTOO_GPG_KEY.
_stage3_add_key() {
    local file
    case "$1" in
        local)
            # A Gentoo medium has it. In the keyring of root it is when the user has put it there,
            # in a network that lets neither of the other two through.
            for file in /usr/share/openpgp-keys/gentoo-release.asc /usr/share/openpgp-keys/gentoo-release.asc.*; do
                if [[ -s "${file}" ]]; then _stage3_gpg --import "${file}" || true; fi
            done
            # Asked for a key it has not, gpg would make a keyring there
            if [[ -n "$(find "${GNUPGHOME:-${HOME:-/root}/.gnupg}" -name 'pubring*' 2>/dev/null)" ]]; then
                gpg --batch --no-tty --no-auto-check-trustdb --export "${GENTOO_GPG_KEY}" | _stage3_gpg --import || true
            fi ;;
        keyserver)
            _stage3_within 60 gpg --homedir "${_STAGE3_KEYRING}" --batch --no-tty \
                --keyserver hkps://keys.gentoo.org --recv-keys "${GENTOO_GPG_KEY}" ;;
        list)
            file="${_STAGE3_KEYRING}/service-keys.gpg"
            _stage3_within 90 wget -q -T 20 -O "${file}" "${GENTOO_KEYS_URL}" || return 1
            # It fails when one of the many keys is of a kind this gpg does not know
            _stage3_gpg --import "${file}" || true
            # A page to log in to the network is no answer, nor is a list without the key
            _stage3_gpg --with-colons --import-options show-only --import "${file}" 2>/dev/null |
                awk -F: -v key="${GENTOO_GPG_KEY}" '$1 == "fpr" && $10 == key { found = 1 } END { exit !found }' ;;
    esac
}

# _stage3_get_key <file> — The release key, good enough to judge the signature of this file
#
# A copy of the key can be old: from before it was extended, or before the subkey was added
# that Gentoo signs with now. So one place after the other is asked until the answer is
# certain. The second one needs nothing but HTTPS: many networks let no keyserver through, and
# the part of gpg that asks one does not work on every live medium.
#
# A copy on this computer comes last, and only when Gentoo cannot be asked: it does not know
# whether the key has been revoked since. That is said by stage3_verify.
#
# Fails when it is not certain and a place did not answer: nothing is wrong with the file then.
_stage3_get_key() {
    local from rc=3 asked=0
    rm -f "${_STAGE3_KEYRING}/not-asked"     # from a try before this one
    for from in keyserver list local; do
        echo "Looking for the key of Gentoo: ${from}"
        if _stage3_add_key "${from}" && [[ "${from}" == "list" ]]; then asked=1; fi
        if [[ "${from}" == "local" ]]; then : > "${_STAGE3_KEYRING}/not-asked"; fi
        rc=0; _stage3_signed_text "$1" >/dev/null || rc=$?
        if [[ ${rc} -ne 2 && ${rc} -ne 3 ]]; then return 0; fi
        if [[ ${asked} -eq 1 ]]; then break; fi
    done
    # By the clock of this computer the key is not valid, wherever it comes from
    if [[ ${rc} -eq 2 ]]; then return 0; fi
    [[ ${asked} -eq 1 ]]
}

# _stage3_signed_text <file> — What Gentoo has signed in it, and nothing else
#
# `gpg --verify` says that there is a good signature in the file, not that all of the file is
# signed: a checksum put in front of the signed part passed (gentoo#9). And it says so for
# every key it has.
#
# Returns 1 when it is not signed by Gentoo. 3 when the key it is signed with is not known: not
# by Gentoo, or by a newer key. 2 when it cannot be told, and prints the reason: the clock is
# wrong, or gpg could not do its work.
_stage3_signed_text() {
    local text="${_STAGE3_KEYRING}/signed" status rc=0 ours
    status=$(_stage3_gpg --status-fd 1 --yes --output "${text}" --decrypt "$1" 2>>"${LOG_FILE}") || rc=$?
    ours=$(_stage3_gpg --with-colons --list-keys "${GENTOO_GPG_KEY}" 2>/dev/null | awk -F: '$1 == "fpr" { printf "%s ", $10 }') || ours=""

    case "$(awk -v key="${GENTOO_GPG_KEY}" -v ours="${ours}" -v rc="${rc}" '
        $1 != "[GNUPG:]" { next }
        $2 == "PLAINTEXT" { texts++ }
        $2 == "NEWSIG" { sigs++ }
        $2 == "NODATA" { nothing = 1 }
        $2 == "NO_PUBKEY" { unknown = 1 }
        $2 == "ERROR" { broken = 1 }
        $2 == "GOODSIG" { good++ }
        $2 == "VALIDSIG" && $NF == key { valid++ }
        # Before its first day gpg calls the key unknown, after the last one expired
        ($2 == "EXPKEYSIG" || $2 == "ERRSIG") && index(ours, $3) { clock = 1 }
        END {
            if (rc == 0 && texts == 1 && sigs == 1 && good == 1 && valid == 1) print "good"
            # More than one message in the file: nobody at Gentoo makes that
            else if (broken) print "bad"
            else if (clock) print "clock"
            else if (unknown) print "unknown"
            # Nothing was looked at, or it was good and could not be written down
            else if (rc != 0 && !nothing && good == sigs && valid == sigs) print "failed"
            else print "bad"
        }' <<< "${status}")" in
        good)   cat "${text}" ;;
        clock)  echo "by the clock of this computer ($(date '+%Y-%m-%d %H:%M')) the key of Gentoo is not valid. Set it: date -u MMDDhhmmYYYY"; return 2 ;;
        failed) echo "gpg could not do its work (is ${TMPDIR:-/tmp} full?), see ${LOG_FILE}"; return 2 ;;
        unknown) return 3 ;;
        *)      return 1 ;;
    esac
}

# _stage3_refuse <reason> — Not used and not kept: --resume would find the same file again
_stage3_refuse() {
    rm -f "${MOUNTPOINT:?}"/stage3-amd64-*.tar.xz*
    stage3_drop_keyring
    die "The stage3 is refused: $1. It was deleted, nothing of it was used. ./install.sh --resume downloads it again. If that is refused as well, something between this computer and Gentoo changes it."
}

# stage3_verify — Is the tarball the one Gentoo has signed?
#
# Skipping it is not offered: everything installed later is built with what is in there.
stage3_verify() {
    einfo "Verifying stage3 integrity..."

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would verify stage3"
        return 0
    fi

    if ! _find_stage3_file; then
        die "Stage3 tarball not found — cannot verify (was stage3_download skipped?)"
    fi
    local file="${STAGE3_FILE}"

    if [[ ! -s "${file}.DIGESTS" ]]; then _stage3_refuse "the file with its checksums is missing"; fi

    _STAGE3_KEYRING=$(mktemp -d "${TMPDIR:-/tmp}/gentoo-key.XXXXXX") || die "Cannot create a temporary directory"
    TRY_NO_CONTINUE=1 try "Getting the key Gentoo signs with" _stage3_get_key "${file}.DIGESTS"

    local signed rc=0
    signed=$(_stage3_signed_text "${file}.DIGESTS") || rc=$?
    if [[ ${rc} -eq 2 ]]; then
        stage3_drop_keyring
        die "The signature of the stage3 cannot be checked: ${signed}. The file is kept. Put that right and run ./install.sh --resume"
    elif [[ ${rc} -ne 0 ]]; then
        _stage3_refuse "its checksums are not signed by Gentoo"
    fi
    einfo "The checksums are signed by Gentoo"
    if [[ -e "${_STAGE3_KEYRING}/not-asked" ]]; then
        ewarn "The key is from this computer. Gentoo could not be asked whether it has been revoked since: no usable answer from keys.gentoo.org and ${GENTOO_KEYS_URL}."
        # Hours of compiling follow, so at the end as well
        { printf '%s\t%s\tcmd: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo '?')" \
            "Asking whether the key stage3 is signed with has been revoked" "gpg --keyserver hkps://keys.gentoo.org --recv-keys ${GENTOO_GPG_KEY}" >> "${SKIPPED_LOG}"; } 2>/dev/null || true
    fi

    # The BLAKE2B section comes first, and the list of files has sections of its own
    local expected_hash actual_hash
    expected_hash=$(awk -v name="${file##*/}" '
        /^#/ { sha512 = /^# SHA512/ }
        sha512 && $2 == name { print $1; exit }' <<< "${signed}")
    if [[ -z "${expected_hash}" ]]; then
        _stage3_refuse "there is no SHA512 of ${file##*/} among the signed checksums"
    fi

    actual_hash=$(sha512sum "${file}" | awk '{print $1}')
    if [[ "${expected_hash}" != "${actual_hash}" ]]; then
        elog "Expected: ${expected_hash}"
        elog "Actual:   ${actual_hash}"
        _stage3_refuse "it does not match the signed checksum"
    fi
    stage3_drop_keyring
    einfo "SHA512 checksum verified"
}

# stage3_extract — Extract stage3 to mountpoint
stage3_extract() {
    einfo "Extracting stage3 tarball..."

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would extract stage3 to ${MOUNTPOINT}"
        return 0
    fi

    if ! _find_stage3_file; then
        die "Stage3 tarball not found — cannot extract (was stage3_download skipped?)"
    fi
    local file="${STAGE3_FILE}"

    # On retry after a failed attempt, clean up stale contents
    # (keep stage3 tarball, lost+found, ESP mount point and /tmp). The checkpoints
    # and the config for --resume are in /tmp on the target and get there before
    # this phase, so every installation used to lose them right here.
    if [[ -n "$(ls -A "${MOUNTPOINT}" 2>/dev/null)" ]]; then
        local non_tarball
        non_tarball=$(find "${MOUNTPOINT}" -mindepth 1 -maxdepth 1 \
            ! -name 'stage3-*' ! -name 'lost+found' ! -name 'efi' ! -name 'tmp' \
            2>/dev/null | head -1) || true
        if [[ -n "${non_tarball}" ]]; then
            ewarn "Target directory has stale files from previous attempt — cleaning up"
            # Unmount nested mounts EXCEPT ESP (needed for bootloader later)
            local -a nested_mounts
            readarray -t nested_mounts < <(awk -v mp="${MOUNTPOINT}" \
                '$2 ~ "^"mp"/" && $2 !~ "^"mp"/efi$" {print $2}' \
                "${PROC_MOUNTS:-/proc/mounts}" 2>/dev/null | sort -r)
            local m
            for m in "${nested_mounts[@]}"; do
                [[ -z "${m}" ]] && continue
                umount -l "${m}" 2>/dev/null || true
            done
            # rm goes through whatever is still mounted: a shared ESP, @home
            if awk -v mp="${MOUNTPOINT}" '$2 ~ "^"mp"/" && $2 != mp"/efi" { found = 1 } END { exit !found }' "${PROC_MOUNTS:-/proc/mounts}" 2>/dev/null; then
                die "Something under ${MOUNTPOINT} cannot be unmounted — nothing was deleted. Reboot the live system and run --resume."
            fi

            checkpoint_drop_from stage3_extract
            find "${MOUNTPOINT}" -mindepth 1 -maxdepth 1 \
                ! -name 'stage3-*' ! -name 'lost+found' ! -name 'efi' ! -name 'tmp' \
                -exec rm -rf {} + 2>/dev/null || true
        fi
    fi

    local -a tar_args=(xpf "${file}" --xattrs-include='*.*' --numeric-owner -C "${MOUNTPOINT}")
    # Show progress during live output (dot every 500 files extracted)
    [[ "${LIVE_OUTPUT:-0}" == "1" ]] && tar_args+=(--checkpoint=500 --checkpoint-action=dot)

    try "Extracting stage3" tar "${tar_args[@]}"

    # Cleanup tarball to save space
    rm -f "${file}" "${file}.DIGESTS"

    # Put back what the cleanup has unmounted: @home, @var-log and @snapshots of a
    # btrfs, and the ESP. Without them the rest of the installation would write
    # /home into @, where the empty @home hides it from the first boot on.
    mount_filesystems

    einfo "Stage3 extracted to ${MOUNTPOINT}"
}
