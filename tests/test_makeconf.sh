#!/usr/bin/env bash
# tests/test_makeconf.sh — Test make.conf generation
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

export _GENTOO_INSTALLER=1
export LIB_DIR="${SCRIPT_DIR}/lib"
export DATA_DIR="${SCRIPT_DIR}/data"
export LOG_FILE="/tmp/gentoo-test-makeconf.log"
export DRY_RUN=1
export MOUNTPOINT="/tmp/gentoo-test-mount-$$"
: > "${LOG_FILE}"

source "${LIB_DIR}/constants.sh"
source "${LIB_DIR}/logging.sh"
source "${LIB_DIR}/utils.sh"
source "${LIB_DIR}/config.sh"
source "${DATA_DIR}/use_flags_desktop.sh"
source "${LIB_DIR}/portage.sh"

PASS=0
FAIL=0

assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

assert_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if [[ "${haystack}" == *"${needle}"* ]]; then
        echo "  PASS: ${desc}"
        (( PASS++ )) || true
    else
        echo "  FAIL: ${desc} — '${needle}' not found"
        (( FAIL++ )) || true
    fi
}

assert_not_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if [[ "${haystack}" != *"${needle}"* ]]; then
        echo "  PASS: ${desc}"
        (( PASS++ )) || true
    else
        echo "  FAIL: ${desc} — '${needle}' should not be present"
        (( FAIL++ )) || true
    fi
}

echo "=== Test: make.conf generation (systemd + NVIDIA) ==="

CPU_MARCH="znver4"
CPU_FLAGS="aes avx avx2 avx512f"
INIT_SYSTEM="systemd"
GPU_VENDOR="nvidia"
VIDEO_CARDS="nvidia"
MIRROR_URL="https://distfiles.gentoo.org"
LOCALE="en_US.UTF-8"

output=$(_write_make_conf)

assert_contains "Has march" "-march=znver4" "${output}"
assert_contains "Has CPU_FLAGS" "aes avx avx2 avx512f" "${output}"
assert_contains "Has VIDEO_CARDS nvidia" 'VIDEO_CARDS="nvidia"' "${output}"
assert_contains "Has systemd USE" "systemd" "${output}"
assert_not_contains "Has no -systemd" "-systemd" "${output}"
assert_contains "Has GRUB_PLATFORMS" "efi-64" "${output}"
assert_contains "Has parallel-fetch" "parallel-fetch" "${output}"
assert_contains "Has mirror" "distfiles.gentoo.org" "${output}"

echo ""
echo "=== Test: make.conf generation (OpenRC + AMD) ==="

INIT_SYSTEM="openrc"
GPU_VENDOR="amd"
VIDEO_CARDS="amdgpu radeonsi"
CPU_MARCH="x86-64"
CPU_FLAGS=""

output=$(_write_make_conf)

assert_contains "Has march x86-64" "-march=x86-64" "${output}"
assert_contains "Has -systemd USE" "-systemd" "${output}"
assert_contains "Has elogind" "elogind" "${output}"
assert_contains "Has VIDEO_CARDS amdgpu" "amdgpu" "${output}"

echo ""
echo "=== Test: CPU flags found in the chroot ==="
source "${LIB_DIR}/hardware.sh"
cpuid2cpuflags() { echo "${CPUID_OUT}"; }
CPUID_OUT="CPU_FLAGS_X86: aes avx2"
assert_eq "cpuid2cpuflags up to 17" "aes avx2" "$(read_cpu_flags)"
CPUID_OUT="*/* CPU_FLAGS_X86: aes avx2"
assert_eq "cpuid2cpuflags 18, ready for package.use" "aes avx2" "$(read_cpu_flags)"
cpuid2cpuflags() { return 1; }
assert_eq "not a word from it: no flags, no error" "" "$(read_cpu_flags)"

conf="$(mktemp)"; echo "${output}" > "${conf}"
assert_eq "the generated file has only a comment" "0" "$(grep -c '^CPU_FLAGS_X86=' "${conf}" || true)"
cpuid2cpuflags() { echo "*/* CPU_FLAGS_X86: aes avx2"; }
try() { return 0; }
CPU_FLAGS="" MAKE_CONF="${conf}" portage_install_cpuflags > /dev/null 2>&1
assert_eq "the flags are in force, once" 'CPU_FLAGS_X86="aes avx2"' "$(grep CPU_FLAGS_X86 "${conf}")"
CPU_FLAGS="aes" _write_cpu_flags "${conf}"
assert_eq "written again: replaced" 'CPU_FLAGS_X86="aes"' "$(grep CPU_FLAGS_X86 "${conf}")"
rm -f "${conf}"; CPU_FLAGS=""

echo ""
echo "=== Test: USE flags ==="

use_systemd=$(get_use_flags "systemd" "nvidia")
assert_contains "systemd USE has systemd" "systemd" "${use_systemd}"
assert_contains "systemd USE has nvenc" "nvenc" "${use_systemd}"
assert_contains "systemd USE has plasma" "plasma" "${use_systemd}"
assert_contains "systemd USE has alsa" "alsa" "${use_systemd}"

use_openrc=$(get_use_flags "openrc" "amd")
assert_contains "openrc USE has elogind" "elogind" "${use_openrc}"
assert_contains "openrc USE has vaapi" "vaapi" "${use_openrc}"
assert_contains "openrc USE has -systemd" "-systemd" "${use_openrc}"

# GNOME USE flags
DESKTOP_TYPE="gnome"
export DESKTOP_TYPE
use_gnome=$(get_use_flags "systemd" "intel")
assert_contains "gnome USE has gnome" "gnome" "${use_gnome}"
assert_contains "gnome USE has gtk" "gtk" "${use_gnome}"
assert_contains "gnome USE has introspection" "introspection" "${use_gnome}"
assert_contains "gnome USE has -kde" "-kde" "${use_gnome}"
assert_contains "gnome USE has -plasma" "-plasma" "${use_gnome}"
assert_contains "gnome USE has wayland" "wayland" "${use_gnome}"
assert_contains "gnome USE has pipewire" "pipewire" "${use_gnome}"

# Server/none USE flags
DESKTOP_TYPE="none"
export DESKTOP_TYPE
use_none=$(get_use_flags "systemd" "")
assert_contains "none USE has unicode" "unicode" "${use_none}"
assert_not_contains "none USE no plasma" "plasma" "${use_none}"
assert_not_contains "none USE no gnome" "gnome" "${use_none}"

# Reset
DESKTOP_TYPE="plasma"
export DESKTOP_TYPE

# Cleanup
rm -f "${LOG_FILE}"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"

[[ ${FAIL} -eq 0 ]] && exit 0 || exit 1
