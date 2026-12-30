#!/usr/bin/env bash
# tests/test_build_memory.sh — how many jobs, and how much swap, for the memory and disk there are
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" DRY_RUN=0
export MOUNTPOINT="${T}/target" PROC_MEMINFO="${T}/meminfo"
: > "${LOG_FILE}"; mkdir -p "${MOUNTPOINT}/etc/portage"
for f in constants logging utils config swap portage; do source "${LIB_DIR}/${f}.sh"; done
source "${DATA_DIR}/use_flags_desktop.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}
_ram() { printf 'MemTotal: %s kB\nSwapTotal: %s kB\n' $(( $1 * 1024 )) $(( ${2:-0} * 1024 )) > "${PROC_MEMINFO}"; }

echo "=== Less memory, fewer jobs (gentoo#13) ==="
# _jobs <MiB of RAM> — jobs of the hungriest packages and of Qt and KDE
_jobs() {
    _ram "$1"; generate_make_conf >/dev/null 2>&1
    local f; for f in low heavy; do sed -n 's/^MAKEOPTS="-j\([0-9]*\) .*/\1/p' "${MOUNTPOINT}/etc/portage/env/${f}-memory.conf"; done | paste -sd' ' -
}
assert_eq "4 GB" "1 1" "$(_jobs 3900)"
assert_eq "6 GB" "2 2" "$(_jobs 6000)"
assert_eq "12 GB" "2 4" "$(_jobs 12000)"
assert_eq "32 GB" "2 6" "$(_jobs 32000)"

echo "=== The build swap leaves room for the build ==="
# _swap <RAM> <used> <free> [desktop] — MiB of swap that is made, or what is said instead
_swap() {
    ( _ram "$1" "${SWAP:-0}"; FILESYSTEM=ext4 DESKTOP_TYPE="${4:-none}" DF="$2 $3"
      df() { if [[ "${DF}" != "? ?" ]]; then printf 'Filesystem 1M-blocks Used Available Capacity Mounted\n/dev/x 0 %s 0%% /\n' "${DF}"; fi; }
      swapon() { :; }; mkswap() { :; }; chmod() { :; }
      dd() { local a; for a in "$@"; do case "${a}" in count=*) echo "${a#count=}" >&3 ;; esac; done; }
      ewarn() { [[ "$*" != "Building without it"* ]] || echo "none" >&3; }
      ensure_build_swap ) 3>&1 >/dev/null 2>&1
}
assert_eq "enough of both: up to 24 GiB together, as before" "16384" "$(_swap 8192 2000 200000)"
assert_eq "root of 20 GiB, 8 GB of RAM: 10 GiB stay free for the system" "7712" "$(_swap 8192 2000 18000)"
assert_eq "a desktop takes more: 40 GiB, 12 GB of RAM" "11352" "$(_swap 12288 2000 37000 plasma)"
assert_eq "…and on 28 GiB there is no room for swap at all" "none" "$(_swap 12288 2000 26000 plasma)"
assert_eq "--resume: what is installed needs no room any more" "8928" "$(_swap 12288 26000 12000 plasma)"
assert_eq "df does not know: as before" "16384" "$(_swap 8192 '?' '?')"
assert_eq "enough memory: no swap" "" "$(_swap 25000 2000 1000)"
assert_eq "…also when it is swap already" "" "$(SWAP=17000 _swap 8192 2000 1000)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
