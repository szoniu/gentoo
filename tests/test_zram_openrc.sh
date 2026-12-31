#!/usr/bin/env bash
# tests/test_zram_openrc.sh — what the zram-init service makes of our configuration
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" DRY_RUN=0
: > "${LOG_FILE}"
for f in constants logging utils swap; do source "${LIB_DIR}/${f}.sh"; done

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

# The beginning of the file that sys-block/zram-init installs: a swap and a /tmp
_example() { printf '%s\n' num_devices=2 type0=swap size0=512 algo0=zstd labl0=zram_swap type1=/tmp flag1=ext4 size1=2048 'opts1="strictatime,nosuid,nodev,noexec"'; }

# _service <MiB of RAM> — the devices the service sets up. The loop and the condition are
# those of its openrc/init.d/zram-init, run by sh as there.
_service() {
    printf 'MemTotal: %s kB\n' $(( $1 * 1024 )) > "${T}/meminfo"
    sed "s|/proc/meminfo|${T}/meminfo|" "${T}/conf" > "${T}/conf-here"
    sh -c '. "$1"; i=0
        while [ $i -lt "$num_devices" ]; do
            eval "fstype=\${type$i-} size=\${size$i:-0}"
            if [ "$size" -gt 0 ]; then echo "zram$i $fstype $size"; fi
            i=$(( i + 1 ))
        done' sh "${T}/conf-here" 2>&1 | paste -sd'|' -
}

echo "=== zram with OpenRC ==="
_example > "${T}/conf"
assert_eq "the example makes a /tmp as well" "zram0 swap 512|zram1 /tmp 2048" "$(_service 8000)"
_write_zram_init_conf "${T}/conf"
assert_eq "8 GB of RAM: swap in half of it, and nothing else" "zram0 swap 4000" "$(_service 8000)"
assert_eq "64 GB: 8 GiB, as with systemd" "zram0 swap 8192" "$(_service 64000)"
before=$(cat "${T}/conf"); _write_zram_init_conf "${T}/conf"
assert_eq "the phase runs again: written once" "${before}" "$(cat "${T}/conf")"
{ _example; printf '%s\n' '# Gentoo TUI Installer: zram swap configuration' 'type0="swap"' 'size0="4096000K"'; } > "${T}/conf"
_write_zram_init_conf "${T}/conf"
assert_eq "left by an earlier version of the installer, without any swap: set right" "zram0 swap 4000" "$(_service 8000)"
# swap_setup_zram itself
: > "${T}/calls"
( _write_zram_init_conf() { echo "conf $1" >> "${T}/calls"; }; try() { shift; echo "$*" >> "${T}/calls"; }; INIT_SYSTEM=openrc; swap_setup_zram ) >/dev/null 2>&1
assert_eq "the package first: its file would be put over ours" \
    "emerge --quiet sys-block/zram-init|conf /etc/conf.d/zram-init|rc-update add zram-init boot" "$(paste -sd'|' "${T}/calls")"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
