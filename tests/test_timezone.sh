#!/usr/bin/env bash
# tests/test_timezone.sh — the chosen time zone, on /etc/localtime as stage3 has it
set -euo pipefail
shopt -s inherit_errexit
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" DRY_RUN=0 NON_INTERACTIVE=1 MOUNTPOINT="${T}/mnt"
: > "${LOG_FILE}"
source "${LIB_DIR}/constants.sh"; source "${LIB_DIR}/logging.sh"; source "${LIB_DIR}/utils.sh"; source "${LIB_DIR}/system.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

# emerge --config does what the ebuild does (timezone-data-2026f): a link is left alone and
# /etc/timezone goes. hwclock says no, as on a machine without a clock.
mkdir -p "${T}/bin"
cat > "${T}/bin/emerge" <<'S'
#!/bin/sh
[ -L "${SYS_ROOT}/etc/localtime" ] && rm -f "${SYS_ROOT}/etc/timezone"
exit 0
S
printf '#!/bin/sh\necho hwclock >> "%s/hwclock"\nexit 1\n' "${T}" > "${T}/bin/hwclock"
chmod +x "${T}/bin/"*
export PATH="${T}/bin:${PATH}" SYS_ROOT="${T}/root"    # never the clock of the machine this runs on

# _zone <init> <zone> [what /etc/localtime is before: link|file|none] — where it points after,
# and whether the function came to its end
_zone() {
    local before="${3:-link}" rc
    rm -rf "${SYS_ROOT}" "${T}/hwclock"; mkdir -p "${SYS_ROOT}/etc" "${SYS_ROOT}/dev"; touch "${SYS_ROOT}/dev/rtc"
    case "${before}" in
        link) ln -s ../usr/share/zoneinfo/Factory "${SYS_ROOT}/etc/localtime" ;;
        file) echo TZif > "${SYS_ROOT}/etc/localtime" ;;
    esac
    set +e
    ( set -e; INIT_SYSTEM="$1" TIMEZONE="$2"; system_set_timezone ) >/dev/null 2>&1
    rc=$?
    set -e
    echo "${rc} $(readlink "${SYS_ROOT}/etc/localtime" || echo "not a link")"
}

echo "=== The chosen zone is the one /etc/localtime points to ==="
for _init in openrc systemd; do
    assert_eq "${_init}: stage3 has a link to Factory" "0 ../usr/share/zoneinfo/Europe/Warsaw" "$(_zone "${_init}" Europe/Warsaw)"
    assert_eq "${_init}: a regular file" "0 ../usr/share/zoneinfo/Europe/Warsaw" "$(_zone "${_init}" Europe/Warsaw file)"
    assert_eq "${_init}: nothing there" "0 ../usr/share/zoneinfo/America/Argentina/Ushuaia" "$(_zone "${_init}" America/Argentina/Ushuaia none)"
done
assert_eq "the hardware clock is tried with both, and its failure (above) ends nothing" "hwclock hwclock" \
    "$(_zone systemd UTC >/dev/null; cat "${T}/hwclock") $(_zone openrc UTC >/dev/null; cat "${T}/hwclock" 2>/dev/null)"
assert_eq "none chosen: UTC" "0 ../usr/share/zoneinfo/UTC" "$(_zone openrc "")"

echo ""
echo "=== --resume reads it back, and Factory is not a choice ==="
# _read_back <what /etc/localtime points to> [/etc/timezone] — the zone that comes out
_read_back() {
    ( rm -rf "${T}/mp"; mkdir -p "${T}/mp/etc"; ln -s "$1" "${T}/mp/etc/localtime"
      if [[ -n "${2:-}" ]]; then echo "$2" > "${T}/mp/etc/timezone"; fi
      unset TIMEZONE; _infer_from_timezone "${T}/mp"; echo "${TIMEZONE:-none}" )
}
assert_eq "from the link" "Europe/Warsaw" "$(_read_back ../usr/share/zoneinfo/Europe/Warsaw)"
assert_eq "from the link of an older version" "Europe/Warsaw" "$(_read_back /usr/share/zoneinfo/Europe/Warsaw)"
assert_eq "a fresh stage3: nobody has chosen yet" "none" "$(_read_back ../usr/share/zoneinfo/Factory)"
assert_eq "…not in /etc/timezone either" "none" "$(_read_back ../usr/share/zoneinfo/Factory Factory)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
