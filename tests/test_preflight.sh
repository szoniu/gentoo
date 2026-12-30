#!/usr/bin/env bash
# tests/test_preflight.sh — is there a network, also when it drops ping
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" DRY_RUN=0
: > "${LOG_FILE}"
source "${LIB_DIR}/constants.sh"; source "${LIB_DIR}/logging.sh"; source "${LIB_DIR}/utils.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}
# _net <ping> <https> <curl|wget> — 0 works, 1 does not; the last one is the only client there is
_net() {
    mkdir -p "${T}/bin-$3"; rm -f "${T}/asked"
    printf '#!/bin/sh\nexit %s\n' "$1" > "${T}/bin-$3/ping"
    printf '#!/bin/sh\necho "$*" > "%s"\nexit %s\n' "${T}/asked" "$2" > "${T}/bin-$3/$3"
    chmod +x "${T}/bin-$3/ping" "${T}/bin-$3/$3"
    local rc=0
    PATH="${T}/bin-$3" has_network || rc=1
    echo "${rc}"
}
echo "=== A network that drops ping ==="
assert_eq "ping works" 0 "$(_net 0 1 curl)"
assert_eq "ping dropped, curl gets through" 0 "$(_net 1 0 curl)"
assert_eq "…it was not left without a time limit" yes "$([[ "$(cat "${T}/asked")" == *--max-time*https://* ]] && echo yes || echo no)"
assert_eq "ping dropped, there is only wget" 0 "$(_net 1 0 wget)"
assert_eq "…with a time limit too" yes "$([[ "$(cat "${T}/asked")" == *"-T 5"*https://* ]] && echo yes || echo no)"
assert_eq "nothing works" 1 "$(_net 1 1 curl)"

echo "=== Nameservers ==="
# _dns <names resolve> <port 53 of 8.8.8.8 answers> — exit code, then what was written
_dns() {
    local names="$1" raw="$2" rc=0; RESOLV_CONF="${T}/resolv.conf"; rm -f "${RESOLV_CONF}"
    timeout() { if [[ "$2" == getent ]]; then return "${names}"; fi; return "${raw}"; }
    ping() { return 1; }
    ensure_dns > /dev/null 2>&1 || rc=$?
    echo "${rc} $(head -1 "${RESOLV_CONF}" 2>/dev/null)"
}
assert_eq "names resolve, ping dropped: nothing to do" "0 " "$(_dns 0 1)"
assert_eq "names do not resolve, the network is up: nameservers" "0 nameserver 8.8.8.8" "$(_dns 1 0)"
assert_eq "no network: the installer goes on to say so" "0 " "$(_dns 1 1)"
assert_eq "resolv.conf cannot be written: the installer goes on" "0" \
    "$( ( set +e; timeout() { [[ "$2" == bash ]]; }; RESOLV_CONF="${T}/no/such/dir/resolv.conf"; set -e; ensure_dns ) >/dev/null 2>&1; echo $?)"
assert_eq "a dead first nameserver: there is time to ask the second" "yes" \
    "$( ( timeout() { [[ "$1" -gt 10 && "${RES_OPTIONS:-}" == *timeout:2* ]]; }; ensure_dns && [[ ! -s "${T}/none" ]] ) >/dev/null 2>&1 && echo yes || echo no)"

echo "=== The clock ==="
# _clock <what the program does> [the only program there is] — preflight in --non-interactive, where try ends the installation
_clock() {
    local tool="${2:-ntpdate}" bin="${T}/clock-bin"
    rm -rf "${bin}"; mkdir -p "${bin}"; : > "${T}/clock"
    printf '#!/bin/sh\n[ "$1" != --help ] || { echo "%s"; exit 1; }\necho "%s:$(printf " [%%s]" "$@")" >> "%s"\n%s\n' "${3:-}" "${tool}" "${T}/clock" "$1" > "${bin}/${tool}"; chmod +x "${bin}/${tool}"
    ( source "${LIB_DIR}/network.sh"; eval "$(sed -n '/^preflight_checks() {/,/^}/p' "${SCRIPT_DIR}/install.sh")"
      is_root() { :; }; is_efi() { :; }; ensure_dns() { :; }; has_network() { :; }; check_dependencies() { :; }; pgrep() { return 1; }
      command() { if [[ "$1" == -v && " ntpdate sntp chronyd ntpd " == *" $2 "* ]]; then [[ "$2" == "${tool}" ]]; else builtin command "$@"; fi; }
      PATH="${bin}:${PATH}"; NON_INTERACTIVE=1; CLOCK_TIMEOUT=1; preflight_checks; echo WENT-ON ) > "${T}/clock-said" 2>&1 || true
    echo "$(cat "${T}/clock") $(grep -o 'WENT-ON\|could not be set\|Clock set' "${T}/clock-said" | paste -sd' ' - || true)"
}
assert_eq "set, not from port 123, which many networks block" "ntpdate: [-u] [pool.ntp.org] Clock set WENT-ON" "$(_clock true)"
assert_eq "it cannot be set: said, but no reason to stop" "ntpdate: [-u] [pool.ntp.org] could not be set WENT-ON" "$(_clock false)"
assert_eq "…nor with ntpd" "ntpd: [-gq] could not be set WENT-ON" "$(_clock false ntpd)"
assert_eq "chrony waits for its server for ever: not here" "chronyd: [-q] [pool pool.ntp.org iburst] could not be set WENT-ON" "$(_clock "exec sleep 5" chronyd)"

echo "=== NetworkManager without a desktop ==="
# USE=dbus is global only with a desktop. Without one emerge refused to build
# NetworkManager: it needs wpa_supplicant with dbus.
_nm() {
    ( export PORTAGE_CONFIGROOT="${T}/root" INIT_SYSTEM=systemd
      try() { shift; if [[ "$1" == emerge ]]; then echo "emerge with: $(cat "${T}"/root/etc/portage/package.use/* 2>/dev/null)"; fi; }
      source "${LIB_DIR}/network.sh"; install_network_manager 2>/dev/null )
}
assert_eq "the flag is there before emerge starts" "emerge with: net-wireless/wpa_supplicant dbus" "$(_nm)"
assert_eq "written once, also when the phase runs again" "emerge with: net-wireless/wpa_supplicant dbus" "$(_nm)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
