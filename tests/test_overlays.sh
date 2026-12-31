#!/usr/bin/env bash
# tests/test_overlays.sh — overlays under their own names, and packages that are only in GURU
set -euo pipefail
shopt -s inherit_errexit
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" DRY_RUN=0 NON_INTERACTIVE=1
export PORTAGE_DIR="${T}/portage" INIT_SYSTEM=systemd
: > "${LOG_FILE}"
source "${LIB_DIR}/constants.sh"; source "${LIB_DIR}/logging.sh"; source "${LIB_DIR}/utils.sh"; source "${LIB_DIR}/portage.sh"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

# eselect as it is: an unknown name is an error on the screen and exit code 0, and the name
# has to be written exactly as on the list. emerge: only an enabled one can be synced.
mkdir -p "${T}/bin"
cat > "${T}/bin/eselect" <<'S'
#!/bin/bash
case "$2" in
    list)   printf '  [1]   guru (https://x)\n  [2]   %s (https://y)\n' "${LISTED:-zGentoo}" ;;
    enable) if [[ "$3" == guru || "$3" == "${LISTED:-zGentoo}" ]]; then echo "$3" >> "${T}/enabled"; else echo "error: $3: repository not in repositories.xml"; fi ;;
    add)    echo "$3" >> "${T}/enabled" ;;
esac
S
cat > "${T}/bin/emerge" <<'S'
#!/bin/bash
if [[ "$1" == --sync ]]; then grep -xF -- "$2" "${T}/enabled" >/dev/null || exit 1; echo "sync $2" >> "${T}/did"
else for a in "$@"; do case "$a" in */*) echo "$a" >> "${T}/did" ;; esac; done; fi
S
printf '#!/bin/sh\n' > "${T}/bin/systemctl"; cp "${T}/bin/systemctl" "${T}/bin/git"; printf '#!/bin/sh\necho "rc $*" >> "%s/did"\n' "${T}" > "${T}/bin/rc-update"; chmod +x "${T}/bin/"*
export T PATH="${T}/bin:${PATH}"

# _did <functions> — what was synced and installed, or that it stopped
_did() {
    local f rc=0
    rm -rf "${PORTAGE_DIR}" "${T}/did" "${T}/enabled"; : > "${T}/did"; : > "${T}/enabled"
    set +e
    ( set -e; for f in "$@"; do "${f}"; done ) >/dev/null 2>&1
    rc=$?
    set -e
    echo "${rc} $(paste -sd, "${T}/did")"
}

echo "=== zGentoo, for ASUS ROG ==="
export ENABLE_ASUSCTL=yes
assert_eq "on the list: enabled under its own name" "0 sync zGentoo" "$(_did setup_rog_overlay)"
assert_eq "not on the list: added by its address" "0 sync zGentoo" "$(LISTED=my-zGentoo _did setup_rog_overlay)"

echo "=== A package that is only in GURU ==="
export ENABLE_SENSORS=yes ENABLE_GURU=no
assert_eq "GURU is switched on for it" "0 sync guru,gnome-extra/iio-sensor-proxy" "$(_did install_sensor_tools)"
assert_eq "…and on OpenRC, where nothing else starts it, it is a service" "0 sync guru,gnome-extra/iio-sensor-proxy,rc add iio-sensor-proxy default" "$(INIT_SYSTEM=openrc _did install_sensor_tools)"
assert_eq "…with the keyword, without which emerge stops" "gnome-extra/iio-sensor-proxy ~amd64" "$(cat "${PORTAGE_DIR}/package.accept_keywords/iio-sensor-proxy" 2>/dev/null || true)"
assert_eq "…and what was chosen for GURU stays" "no" "$(_need_guru app-misc/brightnessctl >/dev/null 2>&1; echo "${ENABLE_GURU}")"

echo "=== --resume knows them by the same names ==="
mkdir -p "${T}/mp/var/db/repos/zGentoo" "${T}/mp/var/db/pkg/gnome-extra/iio-sensor-proxy-3.9" "${T}/mp/etc/portage/package.accept_keywords"
printf '%s\n' "sys-firmware/iptsd ~amd64" "app-misc/surface-control ~amd64" > "${T}/mp/etc/portage/package.accept_keywords/surface-tools"
assert_eq "the tools for ROG, Surface and the sensors" "yes yes yes yes" \
    "$(unset ENABLE_ASUSCTL ENABLE_SENSORS; _infer_rog_from_overlay "${T}/mp"; _infer_surface_from_overlay "${T}/mp"; _infer_sensors_from_packages "${T}/mp"; echo "${ENABLE_ASUSCTL:-} ${ENABLE_IPTSD:-} ${ENABLE_SURFACE_CONTROL:-} ${ENABLE_SENSORS:-}")"

mkdir -p "${T}/mp2/etc/portage/repos.conf" "${T}/mp2/etc/portage/package.accept_keywords"
printf '[zGentoo]\nlocation = /var/db/repos/zGentoo\n' > "${T}/mp2/etc/portage/repos.conf/eselect-repo.conf"
printf '%s\n' "=sys-firmware/iptsd-3.0.1 ~amd64" "app-misc/surface-control" > "${T}/mp2/etc/portage/package.accept_keywords/x"
assert_eq "cut off before the first sync, keywords in any form" "yes yes yes" \
    "$(unset ENABLE_ASUSCTL ENABLE_IPTSD ENABLE_SURFACE_CONTROL; _infer_rog_from_overlay "${T}/mp2"; _infer_surface_from_overlay "${T}/mp2"; echo "${ENABLE_ASUSCTL:-} ${ENABLE_IPTSD:-} ${ENABLE_SURFACE_CONTROL:-}")"
# eselect writes all of them into one file, not into guru.conf and linux-surface.conf
_kept() { ( mkdir -p "${T}/mp3/etc/portage/repos.conf"; printf '[%s]\nlocation = /x\n' "$1" > "${T}/mp3/etc/portage/repos.conf/eselect-repo.conf"
    unset ENABLE_GURU SURFACE_DETECTED; _infer_guru_and_compositors "${T}/mp3"; _infer_surface_from_overlay "${T}/mp3"; echo "${ENABLE_GURU:-} ${SURFACE_DETECTED:-}" ); }
assert_eq "GURU, linux-surface, neither" "yes | 1| " "$(_kept guru)|$(_kept linux-surface)|$(_kept other)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
