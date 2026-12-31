#!/usr/bin/env bash
# tests/test_second_run.sh — An installer started next to a running one leaves it alone
# (gentoo#28). With `--help` it used to take /proc, /sys and /dev away from the first one.
#
# Nothing is mounted: mountpoint and umount are stubs, the target is a directory in /tmp.
set -Eeuo pipefail
shopt -s inherit_errexit   # as in install.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
PIDS=()
trap 'kill -9 "${PIDS[@]}" 2>/dev/null || true; rm -rf "${T}"' EXIT

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then
        echo "  PASS: $1"; (( PASS++ )) || true
    else
        echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true
    fi
}

mkdir -p "${T}/bin" "${T}/tmp" "${T}/cp" "${T}/target"
# The first installer has its chroot mounted, and nothing here may unmount it
printf '#!/bin/sh\nexit 0\n' > "${T}/bin/mountpoint"
printf '#!/bin/sh\necho "$*" >> "%s/umount.log"\n' "${T}" > "${T}/bin/umount"
# --resume must not look at the disks of the machine the test runs on
printf '#!/bin/sh\nexit 0\n' > "${T}/bin/lsblk"
chmod +x "${T}/bin/"*

# _run <script> <options> — with files of its own, without a terminal
_run() {
    env -i PATH="${T}/bin:${PATH}" HOME="${T}" TERM=dumb TMPDIR="${T}/tmp" GUM_BACKEND=0 \
        LOG_FILE="${T}/run.log" SKIPPED_LOG="${T}/run.skipped" CONFIG_FILE="${T}/run.conf" \
        MOUNTPOINT="${T}/target" CHECKPOINT_DIR="${T}/cp" LOCK_FILE="${T}/lock" ${INHERITED:-} \
        timeout 60 setsid -w bash "$@" 2>&1 < /dev/null
}
# _copy <commands> — the real install.sh, only its last line is replaced
_copy() {
    mkdir -p "${T}/copy"
    { sed '$d' "${SCRIPT_DIR}/install.sh" | sed "s|^SCRIPT_DIR=.*|SCRIPT_DIR='${SCRIPT_DIR}'|"; echo "$1"; } > "${T}/copy/install.sh"
}
# _first — what the first installer has: its log, a checkpoint, its config
_first() {
    echo "log of the first one" > "${T}/run.log"; : > "${T}/cp/disks"
    echo "FILESYSTEM='ext4'" > "${T}/run.conf"; rm -f "${T}/umount.log"
}
# _untouched — is all of it still there
_untouched() {
    echo "$(head -1 "${T}/run.log") $(cat "${T}/run.conf") $(cd "${T}/cp" && echo *) $(cat "${T}/umount.log" 2>/dev/null)"
}
ALL="log of the first one FILESYSTEM='ext4' disks "
_says() { grep -oE "$1" <<< "${out}" | head -1 || true; }
assert_eq "the last line of install.sh is the call this test replaces" 'main "$@"' "$(tail -1 "${SCRIPT_DIR}/install.sh")"

echo "=== Next to a running installer ==="
( exec -a "bash /root/gentoo/install.sh" sleep 300 ) & FIRST=$!; PIDS+=("${FIRST}")
echo "${FIRST}" > "${T}/lock"
_first; rc=0; out=$(_run "${SCRIPT_DIR}/install.sh" --help) || rc=$?
assert_eq "--help answers" "0 Usage:" "${rc} $(_says 'Usage:')"
assert_eq "…and does not touch its mounts" "" "$(_says 'Tearing down chroot')"
assert_eq "…nor its files" "${ALL}" "$(_untouched)"
_first; rc=0; out=$(_run "${SCRIPT_DIR}/install.sh" --no-such-option) || rc=$?
assert_eq "a mistyped option: neither" "1  ${ALL}" "${rc} $(_says 'Tearing down chroot') $(_untouched)"

for mode in "" --configure --install --resume "--dry-run --configure"; do
    _first; rc=0
    # shellcheck disable=SC2086
    out=$(_run "${SCRIPT_DIR}/install.sh" ${mode}) || rc=$?
    assert_eq "'${mode}' is refused, with the process that is in the way" "1 already running (process ${FIRST})" \
        "${rc} $(_says 'already running \(process [0-9]+\)')"
    assert_eq "…before it mounts, unmounts or writes anything" " ${ALL}" "$(_says 'Tearing down chroot') $(_untouched)"
    assert_eq "…its log does not get the failure of another one" "1" "$(wc -l < "${T}/run.log")"
    assert_eq "…the lock stays with the first one" "${FIRST}" "$(cat "${T}/lock" 2>/dev/null)"
done
assert_eq "nothing is left behind" "" "$(ls "${T}/tmp")"

for mode in --dry-run "--dry-run --install" "--dry-run --resume"; do
    _first
    # shellcheck disable=SC2086
    out=$(_run "${SCRIPT_DIR}/install.sh" ${mode}) || true
    assert_eq "'${mode}' runs" " Mode:" "$(_says 'already running') $(_says 'Mode:')"
    assert_eq "…and leaves the log of the first one alone" "${ALL}" "$(_untouched)"
    assert_eq "…and its lock" "${FIRST}" "$(cat "${T}/lock" 2>/dev/null)"
done

echo "=== The chroot phase of the same installation ==="
# /run is the same in there, so it sees the lock of its own outer process
_copy 'init_logging() { echo WENT-ON; exit 0; }; main'
out=$(_run "${T}/copy/install.sh" __chroot_phase) || true
assert_eq "is not a second installer" "WENT-ON" "$(_says 'WENT-ON|already running')"

echo "=== What is left of an installer that is gone ==="
_dead() { ( exit 0 ) & wait $!; echo $!; }
sleep 300 & OTHER=$!; PIDS+=("${OTHER}")
for left in "$(_dead)" "${OTHER}" "" "garbage /x"; do
    printf '%s\n' "${left}" > "${T}/lock"
    out=$(_run "${T}/copy/install.sh" --resume) || true
    assert_eq "'${left}' in the lock stops nobody" "WENT-ON" "$(_says 'WENT-ON|already running')"
    assert_eq "…and it is gone afterwards" "no" "$([[ -e "${T}/lock" ]] && echo yes || echo no)"
done

echo "=== A real one, killed ==="
_copy 'init_logging() { : > "${CHECKPOINT_DIR}/ready"; while :; do sleep 0.2; done; }; main'
_first; rm -f "${T}/cp/"*
_run "${T}/copy/install.sh" --install > /dev/null & PIDS+=("$!")
for _ in $(seq 1 100); do if [[ -e "${T}/cp/ready" ]]; then break; fi; sleep 0.1; done
real=$(cat "${T}/lock" 2>/dev/null || true); PIDS+=("${real:-0}")
out=$(_run "${SCRIPT_DIR}/install.sh" --configure) || true
assert_eq "it holds the lock while it runs" "already running (process ${real:-?})" "$(_says 'already running \(process [0-9]+\)')"
if [[ "${real}" =~ ^[0-9]+$ ]]; then kill -9 "${real}"; while kill -0 "${real}" 2>/dev/null; do sleep 0.1; done; fi
assert_eq "kill -9 leaves it" "${real:-?}" "$(cat "${T}/lock" 2>/dev/null)"
_copy 'init_logging() { echo WENT-ON; exit 0; }; main'
out=$(_run "${T}/copy/install.sh" --resume) || true
assert_eq "…and --resume goes on all the same" "WENT-ON" "$(_says 'WENT-ON|already running')"

echo "=== Its own mounts are still cleaned up ==="
_teardown='chroot_teardown() { echo TEARDOWN; }'
_copy "${_teardown}; _CHROOT_MOUNTED=1; exit 0"
out=$(_run "${T}/copy/install.sh"); assert_eq "mounted by this process: unmounted at the end" "TEARDOWN" "$(_says TEARDOWN)"
_copy "${_teardown}; exit 0"
out=$(INHERITED="_CHROOT_MOUNTED=1" _run "${T}/copy/install.sh"); assert_eq "a value from the environment does not count" "" "$(_says TEARDOWN)"
_copy "${_teardown}; "'try() { echo "first mount: ${_CHROOT_MOUNTED:-unset}"; exit 3; }; chroot_setup'
out=$(_run "${T}/copy/install.sh") || true
assert_eq "known before the first mount, so that one cannot be missed" "first mount: 1" "$(_says 'first mount: .*')"
_copy '_CHROOT_MOUNTED=1; chroot_teardown; echo "after: ${_CHROOT_MOUNTED}"; chroot_teardown() { echo TEARDOWN; }; exit 0'
out=$(_run "${T}/copy/install.sh"); assert_eq "unmounted once is enough" "after: 0 " "$(_says 'after: .*') $(_says TEARDOWN)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
