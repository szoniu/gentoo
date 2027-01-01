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

# fetch_file <url> <file> — With wget, or with curl where there is no wget (the medium of Arch)
# FETCH_EXEC: in a shell of its own, which the program takes the place of, see _stage3_within
fetch_file() {
    local -a run=()
    if [[ -n "${FETCH_EXEC:-}" ]]; then run=(exec); fi
    if command -v wget &>/dev/null; then
        if [[ "${LIVE_OUTPUT:-0}" == "1" ]]; then "${run[@]}" wget --progress=bar:force -T 20 -O "$2" "$1"; else "${run[@]}" wget -q -T 20 -O "$2" "$1"; fi
    else
        # -f: the page with the error is not the file
        "${run[@]}" curl -fL --connect-timeout 20 --speed-limit 1000 --speed-time 60 --retry 3 -o "$2" "$1"
    fi
}

readonly _MIRROR_REFUSED=".stage3-mirror-refused"
# _stage3_bases — Where to look: the mirror chosen in the wizard, then Gentoo itself. Which one
# it is does not matter for safety, all of it is signed.
_stage3_bases() {
    local mirror="${MIRROR_URL:-}"
    while [[ "${mirror}" == */ ]]; do mirror="${mirror%/}"; done
    # Not one whose file was refused: --resume would fetch the same again and again
    if [[ -n "${mirror}" && "${mirror}" != "${GENTOO_DISTFILES_URL}" && ! -e "${CHECKPOINT_DIR}/${_MIRROR_REFUSED}" ]]; then echo "${mirror}/${STAGE3_DIR}"; fi
    echo "${GENTOO_DISTFILES_URL}/${STAGE3_DIR}"
}

# _stage3_find — The path of the newest stage3, into the file "path" next to the keys
#
# From the list Gentoo signs. Read without a look at the signature and its date, a mirror could
# hand out a release of years ago: signed by Gentoo as well, with holes everybody knows.
_stage3_find() {
    local base text ts age limit now path rc list="${_STAGE3_KEYRING}/list" flavour="desktop-${INIT_SYSTEM:-systemd}"
    while IFS= read -r base; do
        echo "Asking ${base}"
        rm -f "${list}"
        LIVE_OUTPUT=0 _stage3_within 60 fetch_file "${base}/latest-stage3-amd64-${flavour}.txt" "${list}" || { echo "It does not answer"; continue; }
        if ! _stage3_get_key "${list}"; then echo "There is no key to check its list with"; continue; fi
        rc=0; text=$(_stage3_signed_text "${list}") || rc=$?
        if [[ ${rc} -ne 0 ]]; then echo "Its list is not usable: ${text:-not signed by Gentoo}"; continue; fi

        ts=$(sed -n 's/^# ts=\([0-9]\{9,11\}\)$/\1/p' <<< "${text}" | head -1)
        if [[ -z "${ts}" ]]; then echo "Its list has no date in it"; continue; fi
        now=$(date +%s); age=$(( (now - ts) / 86400 ))
        if (( ts < STAGE3_NOT_BEFORE )); then echo "Its list is older than this installer"; continue; fi
        # With the clock behind, an old list would look like one of today
        if (( ts > now + 86400 )); then echo "Its list is newer than the clock of this computer ($(date '+%Y-%m-%d %H:%M')) can be: set the clock, date -u MMDDhhmmYYYY"; continue; fi
        # A mirror follows Gentoo within a day or two. Gentoo itself may be late with a new one
        limit=21; if [[ "${base}" == "${GENTOO_DISTFILES_URL}"/* ]]; then limit=60; fi
        if (( age > limit )); then echo "Its list is ${age} days old by the clock of this computer ($(date '+%Y-%m-%d %H:%M')). Gentoo makes a new one every week"; continue; fi
        # This flavour and no other: every one is signed, under any name a mirror gives its list
        path=$(awk -v name="stage3-amd64-${flavour}-" '!/^#/ && $1 ~ /^[0-9]+T[0-9]+Z\/[^\/]+$/ {
            split($1, p, "/"); if (p[2] == name p[1] ".tar.xz") { print $1; exit } }' <<< "${text}")
        if [[ -z "${path}" ]]; then echo "There is no stage3 for ${flavour} on its list"; continue; fi
        echo "${path}" > "${_STAGE3_KEYRING}/path"
        return 0
    done < <(_stage3_bases)
    return 1
}

# _stage3_fetch <path> <file> — From the first place that has it: a mirror can have the list
# of today and the file only tomorrow
_stage3_fetch() {
    local base
    while IFS= read -r base; do
        echo "From ${base}"
        if fetch_file "${base}/$1" "$2"; then return 0; fi
    done < <(_stage3_bases)
    return 1
}

# stage3_download — Download stage3 tarball + signatures
stage3_download() {
    einfo "Downloading stage3 tarball..."

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would download stage3"
        return 0
    fi

    # Without any of these there is nothing to go on with, so no "continue"
    _stage3_open_keyring
    TRY_NO_CONTINUE=1 try "Finding the newest stage3" _stage3_find
    local path dest
    path=$(cat "${_STAGE3_KEYRING}/path")
    dest="${MOUNTPOINT}/${path##*/}"

    # From an earlier, interrupted run: the check would be of one file, and an older one,
    # never checked, would be unpacked
    rm -f "${MOUNTPOINT:?}"/stage3-amd64-*.tar.xz*

    TRY_NO_CONTINUE=1 try "Downloading stage3 tarball" _stage3_fetch "${path}" "${dest}"

    # Download DIGESTS (GPG clearsigned, contains SHA512 hashes)
    TRY_NO_CONTINUE=1 try "Downloading DIGESTS" _stage3_fetch "${path}.DIGESTS" "${dest}.DIGESTS"

    STAGE3_FILE="${dest}"
    STAGE3_FILENAME="${dest##*/}"
    export STAGE3_FILE STAGE3_FILENAME

    einfo "Stage3 downloaded: ${dest}"
}

# --- Is it from Gentoo? ---------------------------------------------------------

# The keyring of this check. Not the one of root: a signature by any key in there would do.
_STAGE3_KEYRING=""

_stage3_gpg() {
    gpg --homedir "${_STAGE3_KEYRING}" --batch --no-tty --no-auto-check-trustdb --trust-model always "$@"
}

# _stage3_open_keyring — Kept from the list of files to the checksums, so the key is fetched once
_stage3_open_keyring() {
    if [[ -n "${_STAGE3_KEYRING}" && -d "${_STAGE3_KEYRING}" ]]; then return 0; fi
    _STAGE3_KEYRING=$(mktemp -d "${TMPDIR:-/tmp}/gentoo-key.XXXXXX") || die "Cannot create a temporary directory"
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
    if ! declare -F "$2" &>/dev/null; then timeout "${options[@]}" "$@"; return; fi
    # timeout runs programs, so a function gets a shell. The limit stops that shell alone, and what
    # it has started went on as an orphan: so the program takes its place (FETCH_EXEC).
    ( export -f "${2?}"; export LIVE_OUTPUT FETCH_EXEC=1; unset BASH_ENV; timeout "${options[@]}" "$1" bash -c '"$@"' _ "${@:2}" )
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
            LIVE_OUTPUT=0 _stage3_within 90 fetch_file "${GENTOO_KEYS_URL}" "${file}" || return 1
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
    # With what was fetched for the list, when that settles it
    # Not when Gentoo did not answer then: it may answer now
    if [[ ! -e "${_STAGE3_KEYRING}/not-asked" ]] && _stage3_gpg --list-keys "${GENTOO_GPG_KEY}" &>/dev/null; then
        rc=0; _stage3_signed_text "$1" >/dev/null || rc=$?
        if [[ ${rc} -ne 2 && ${rc} -ne 3 ]]; then return 0; fi
        rc=3
    fi
    # not-asked can be there from the last time, with the copy of this computer in the keyring.
    # It goes when Gentoo has answered, and until then a good signature settles nothing.
    for from in keyserver list local; do
        echo "Looking for the key of Gentoo: ${from}"
        if [[ "${from}" == "local" ]]; then
            _stage3_add_key local || true
            : > "${_STAGE3_KEYRING}/not-asked"
        elif _stage3_add_key "${from}"; then
            rm -f "${_STAGE3_KEYRING}/not-asked"
            if [[ "${from}" == "list" ]]; then asked=1; fi
        fi
        rc=0; _stage3_signed_text "$1" >/dev/null || rc=$?
        if [[ ${rc} -ne 2 && ${rc} -ne 3 ]] && [[ "${from}" == "local" || ! -e "${_STAGE3_KEYRING}/not-asked" ]]; then return 0; fi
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
    local next="./install.sh --resume downloads it again. If that is refused as well, something between this computer and Gentoo changes it."
    if [[ "$(_stage3_bases | head -1)" != "${GENTOO_DISTFILES_URL}"/* ]]; then
        { mkdir -p "${CHECKPOINT_DIR}" && : > "${CHECKPOINT_DIR}/${_MIRROR_REFUSED}"; } 2>/dev/null || true
        next="./install.sh --resume downloads it from ${GENTOO_DISTFILES_URL} instead of ${MIRROR_URL}."
    fi
    rm -f "${MOUNTPOINT:?}"/stage3-amd64-*.tar.xz*
    stage3_drop_keyring
    die "The stage3 is refused: $1. It was deleted, nothing of it was used. ${next}"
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

    _stage3_open_keyring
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
