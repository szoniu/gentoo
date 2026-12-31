#!/usr/bin/env bash
# tests/test_validate.sh — Test validate_config()
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Setup mock environment
export _GENTOO_INSTALLER=1
export LIB_DIR="${SCRIPT_DIR}/lib"
export DATA_DIR="${SCRIPT_DIR}/data"
export LOG_FILE="/tmp/gentoo-test-validate.log"
export DRY_RUN=1
: > "${LOG_FILE}"

source "${LIB_DIR}/constants.sh"
source "${LIB_DIR}/logging.sh"
source "${LIB_DIR}/utils.sh"
source "${LIB_DIR}/config.sh"
source "${LIB_DIR}/hardware.sh"   # validate_config calls ensure_live_medium_detected

PASS=0
FAIL=0

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "${expected}" == "${actual}" ]]; then
        echo "  PASS: ${desc}"
        (( PASS++ )) || true
    else
        echo "  FAIL: ${desc} — expected '${expected}', got '${actual}'"
        (( FAIL++ )) || true
    fi
}

assert_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if [[ "${haystack}" == *"${needle}"* ]]; then
        echo "  PASS: ${desc}"
        (( PASS++ )) || true
    else
        echo "  FAIL: ${desc} — '${needle}' not found in output"
        (( FAIL++ )) || true
    fi
}

# Helper: set all required vars to valid defaults
set_valid_config() {
    export INIT_SYSTEM="systemd"
    export TARGET_DISK="/dev/sda"
    export PARTITION_SCHEME="auto"
    export FILESYSTEM="ext4"
    export SWAP_TYPE="zram"
    export HOSTNAME="gentoo"
    export TIMEZONE="Europe/Warsaw"
    export LOCALE="pl_PL.UTF-8"
    export KEYMAP="pl"
    export KERNEL_TYPE="dist-kernel"
    export GPU_VENDOR="intel"
    export DESKTOP_TYPE="plasma"
    export USERNAME="user"
    export ROOT_PASSWORD_HASH='$6$rounds=500000$salt$hash'
    export USER_PASSWORD_HASH='$6$rounds=500000$salt$hash'
    # Nośnik instalatora na niemożliwym urządzeniu: bez tego validate_config wykrywa go z `/` HOSTA, a na runnerze
    # CI (root na /dev/sda) odrzucał poprawną konfigurację z TARGET_DISK=/dev/sda jako „medium the installer booted
    # from”. Testy nośnika niżej nadpisują tę wartość po wywołaniu helpera; test detekcji robi `unset`.
    LIVE_MEDIUM_DISK="/dev/zz-nonexistent-test-medium"
}

clear_config() {
    unset INIT_SYSTEM TARGET_DISK PARTITION_SCHEME FILESYSTEM SWAP_TYPE \
          HOSTNAME TIMEZONE LOCALE KEYMAP KERNEL_TYPE GPU_VENDOR DESKTOP_TYPE USERNAME \
          ROOT_PASSWORD_HASH USER_PASSWORD_HASH ESP_PARTITION ROOT_PARTITION \
          ESP_REUSE SWAP_SIZE_MIB HYBRID_GPU 2>/dev/null || true
}

# ============================
echo "=== Test: Valid full config ==="
clear_config
set_valid_config

rc=0
output=$(validate_config) || rc=$?
assert_eq "Valid config returns 0" "0" "${rc}"
assert_eq "Valid config has no output" "" "${output}"

# ============================
echo ""
echo "=== Test: Missing required variables ==="
clear_config
set_valid_config
unset INIT_SYSTEM

rc=0
output=$(validate_config) || rc=$?
assert_eq "Missing INIT_SYSTEM returns 1" "1" "${rc}"
assert_contains "Output mentions INIT_SYSTEM" "INIT_SYSTEM" "${output}"

clear_config
set_valid_config
unset TARGET_DISK

rc=0
output=$(validate_config) || rc=$?
assert_eq "Missing TARGET_DISK returns 1" "1" "${rc}"
assert_contains "Output mentions TARGET_DISK" "TARGET_DISK" "${output}"

# ============================
echo ""
echo "=== Test: Invalid enum values ==="
clear_config
set_valid_config
export INIT_SYSTEM="bsd"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Bad INIT_SYSTEM returns 1" "1" "${rc}"
assert_contains "Output mentions INIT_SYSTEM" "INIT_SYSTEM" "${output}"

clear_config
set_valid_config
export FILESYSTEM="zfs"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Bad FILESYSTEM returns 1" "1" "${rc}"
assert_contains "Output mentions FILESYSTEM" "FILESYSTEM" "${output}"

clear_config
set_valid_config
export KERNEL_TYPE="custom"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Bad KERNEL_TYPE returns 1" "1" "${rc}"
assert_contains "Output mentions KERNEL_TYPE" "KERNEL_TYPE" "${output}"

clear_config
set_valid_config
export GPU_VENDOR="radeon"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Bad GPU_VENDOR returns 1" "1" "${rc}"
assert_contains "Output mentions GPU_VENDOR" "GPU_VENDOR" "${output}"

clear_config
set_valid_config
export DESKTOP_TYPE="xfce"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Bad DESKTOP_TYPE returns 1" "1" "${rc}"
assert_contains "Output mentions DESKTOP_TYPE" "DESKTOP_TYPE" "${output}"

clear_config
set_valid_config
export DESKTOP_TYPE="gnome"

rc=0
output=$(validate_config) || rc=$?
assert_eq "DESKTOP_TYPE=gnome is valid" "0" "${rc}"

clear_config
set_valid_config
export DESKTOP_TYPE="plasma"

rc=0
output=$(validate_config) || rc=$?
assert_eq "DESKTOP_TYPE=plasma is valid" "0" "${rc}"

# Hyprland and niri come next to a desktop: without one nothing sets the USE flags, a login
# screen or sound, and emerge stopped on gtkmm at the end of the installation
for compositor in HYPRLAND NIRI; do
    clear_config
    set_valid_config
    rc=0
    output=$(export DESKTOP_TYPE="none" "ENABLE_${compositor}=yes"; validate_config) || rc=$?
    assert_eq "ENABLE_${compositor} without a desktop returns 1" "1" "${rc}"
    assert_contains "…and says what to change" "ENABLE_${compositor}='yes' needs DESKTOP_TYPE plasma or gnome" "${output}"
    rc=0
    output=$(export DESKTOP_TYPE="none" "ENABLE_${compositor}=no"; validate_config) || rc=$?
    assert_eq "ENABLE_${compositor}=no without a desktop is valid" "0" "${rc}"
    rc=0
    output=$(export DESKTOP_TYPE="gnome" "ENABLE_${compositor}=yes"; validate_config) || rc=$?
    assert_eq "ENABLE_${compositor} next to GNOME is valid" "0" "${rc}"
done
clear_config
set_valid_config

# ============================
echo ""
echo "=== Test: Hostname validation ==="
clear_config
set_valid_config
export HOSTNAME="-bad"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Hostname starting with hyphen returns 1" "1" "${rc}"
assert_contains "Output mentions HOSTNAME" "HOSTNAME" "${output}"

clear_config
set_valid_config
export HOSTNAME="ok-host"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Valid hyphenated hostname returns 0" "0" "${rc}"

# ============================
echo ""
echo "=== Test: Locale format ==="
clear_config
set_valid_config
export LOCALE="plPL.UTF-8"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Bad locale format returns 1" "1" "${rc}"
assert_contains "Output mentions LOCALE" "LOCALE" "${output}"

clear_config
set_valid_config
export LOCALE="en_US.utf8"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Locale without UTF-8 returns 1" "1" "${rc}"

# ============================
echo ""
echo "=== Test: Cross-field — SWAP_TYPE=partition ==="
clear_config
set_valid_config
export SWAP_TYPE="partition"
unset SWAP_SIZE_MIB 2>/dev/null || true

rc=0
output=$(validate_config) || rc=$?
assert_eq "Partition swap without size returns 1" "1" "${rc}"
assert_contains "Output mentions SWAP_SIZE_MIB" "SWAP_SIZE_MIB" "${output}"

clear_config
set_valid_config
export SWAP_TYPE="partition"
export SWAP_SIZE_MIB="4096"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Partition swap with size returns 0" "0" "${rc}"

# ============================
echo ""
echo "=== Test: Cross-field — dual-boot requires ESP ==="
clear_config
set_valid_config
export PARTITION_SCHEME="dual-boot"
unset ESP_PARTITION 2>/dev/null || true

rc=0
output=$(validate_config) || rc=$?
assert_eq "Dual-boot without ESP returns 1" "1" "${rc}"
assert_contains "Output mentions ESP_PARTITION" "ESP_PARTITION" "${output}"

clear_config
set_valid_config
export PARTITION_SCHEME="dual-boot"
export ESP_PARTITION="/dev/sda1"
export ROOT_PARTITION="/dev/sda3"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Dual-boot with ESP returns 0" "0" "${rc}"

# ============================
echo ""
echo "=== Test: Multiple errors at once ==="
clear_config
set_valid_config
unset INIT_SYSTEM
export FILESYSTEM="zfs"
export HOSTNAME="-bad"

rc=0
output=$(validate_config) || rc=$?
assert_eq "Multiple errors returns 1" "1" "${rc}"
assert_contains "Multi: mentions INIT_SYSTEM" "INIT_SYSTEM" "${output}"
assert_contains "Multi: mentions FILESYSTEM" "FILESYSTEM" "${output}"
assert_contains "Multi: mentions HOSTNAME" "HOSTNAME" "${output}"

# ============================
echo ""
echo "=== Test: DRY_RUN skips block device checks ==="
clear_config
set_valid_config
export DRY_RUN=1
export TARGET_DISK="/dev/nonexistent"

rc=0
output=$(validate_config) || rc=$?
assert_eq "DRY_RUN=1 skips block device check" "0" "${rc}"

echo ""
echo "=== Test: typed values that the chroot would refuse to load (gentoo#27) ==="
# Without this the refusal comes after the disk has been partitioned
set_valid_config
EXTRA_PACKAGES='app-editors/vim "www-client/firefox"'
assert_contains "quotes in the package list" "- EXTRA_PACKAGES must not contain quotes" "$(validate_config 2>/dev/null || true)"
EXTRA_PACKAGES='>=app-editors/vim-9:0 ~media-libs/foo-1 dev-libs/bar[baz]'
assert_eq "package atoms are fine" "" "$(validate_config 2>/dev/null || true)"
EXTRA_PACKAGES="" DGPU_DEVICE_NAME="GeForce \"RTX\" 40\$0"
assert_eq "so is any name of a device" "" "$(validate_config 2>/dev/null || true)"
unset EXTRA_PACKAGES DGPU_DEVICE_NAME
# bash works out numbers, a command in an index included
_ran="/tmp/gentoo-test-validate-ran-$$"; rm -f "${_ran}"
for _v in SWAP_SIZE_MIB SHRINK_NEW_SIZE_MIB; do
    ( SWAP_TYPE=file SWAP_SIZE_MIB=1024 SHRINK_PARTITION=/dev/sda1; printf -v "${_v}" '%s' "a[\$(touch ${_ran})]"; validate_config >/dev/null 2>&1 ) || true
    assert_eq "${_v} typed as a command is not run" "no" "$([[ -e "${_ran}" ]] && echo RAN || echo no)"
done
rm -f "${_ran}"

# Cleanup
rm -f "${LOG_FILE}"

echo ""
echo "=== Test: the install medium is rejected as a target ==="

clear_config
set_valid_config
LIVE_MEDIUM_DISK="/dev/sda"
errors_out=$(validate_config 2>&1) && errors_out="${errors_out} NO_ERROR"
assert_contains "install medium rejected" "medium the installer booted from" "${errors_out}"

clear_config
set_valid_config
LIVE_MEDIUM_DISK="/dev/sdb"
if validate_config >/dev/null 2>&1; then rc=0; else rc=1; fi
assert_eq "a different disk is still accepted" "0" "${rc}"
LIVE_MEDIUM_DISK=""

# With LIVE_MEDIUM_DISK unset, validate_config has to run detection itself —
# --config and --resume never go through the wizard that would set it. Without
# that call the check below has nothing to compare and silently passes.
_vstub=$(mktemp -d)
cat > "${_vstub}/findmnt" <<'STUB_EOF'
#!/usr/bin/env bash
echo "/dev/sdc1"
STUB_EOF
cat > "${_vstub}/lsblk" <<'STUB_EOF'
#!/usr/bin/env bash
dev=""
for x in "$@"; do case "${x}" in /dev/*) dev="${x}" ;; esac; done
for a in "$@"; do
    case "${a}" in
        TYPE)   case "${dev}" in /dev/sdc1) echo "part" ;; /dev/sdc) echo "disk" ;; *) exit 1 ;; esac; exit 0 ;;
        PKNAME) case "${dev}" in /dev/sdc1) echo "sdc" ;; *) exit 1 ;; esac; exit 0 ;;
    esac
done
exit 0
STUB_EOF
chmod +x "${_vstub}/findmnt" "${_vstub}/lsblk"

clear_config
set_valid_config
TARGET_DISK="/dev/sdc"
errors_out=$( export PATH="${_vstub}:${PATH}"; unset LIVE_MEDIUM_DISK
              validate_config 2>&1 ) && errors_out="${errors_out} NO_ERROR"
rm -rf "${_vstub}"
assert_contains "detection runs when the wizard did not" "medium the installer booted from" "${errors_out}"
LIVE_MEDIUM_DISK=""

echo ""
echo "=== Test: the install-medium override is disk-bound and not portable ==="

# It must never be a bare "yes": config_save would persist it and preset_export
# would ship it as portable configuration, waving through the live USB of every
# machine the preset is imported on.
_ov=0
for v in "${CONFIG_VARS[@]}"; do
    [[ "${v}" == "LIVE_MEDIUM_OVERRIDE" || "${v}" == "LIVE_MEDIUM_OVERRIDE_DISK" ]] && _ov=1
done
assert_eq "override is NOT persisted in CONFIG_VARS" "0" "${_ov}"

clear_config
set_valid_config
TARGET_DISK="/dev/sda"
LIVE_MEDIUM_DISK="/dev/sda"
LIVE_MEDIUM_OVERRIDE_DISK="/dev/sda"
if validate_config >/dev/null 2>&1; then rc=0; else rc=1; fi
assert_eq "override for THIS disk is honoured" "0" "${rc}"

unset LIVE_MEDIUM_OVERRIDE_DISK
if ( PARTITION_SCHEME=manual; validate_config ) >/dev/null 2>&1; then rc=0; else rc=1; fi
assert_eq "the manual scheme does not touch the medium, so it is not refused" "0" "${rc}"

# Same override value, different disk — must not carry over
LIVE_MEDIUM_OVERRIDE_DISK="/dev/sdb"
errors_out=$(validate_config 2>&1) && errors_out="${errors_out} NO_ERROR"
assert_contains "override does not transfer to another disk" "medium the installer booted from" "${errors_out}"
unset LIVE_MEDIUM_OVERRIDE_DISK
LIVE_MEDIUM_DISK=""

echo ""
echo "=== Test: the btrfs layout (gentoo#11) ==="
clear_config
set_valid_config
FILESYSTEM="btrfs" BTRFS_SUBVOLUMES="root:/:home:/home"
assert_contains "a root that is not @ is refused" "the root has to be @:/" "$(validate_config 2>&1 || true)"
assert_eq "…but not with --resume, where nobody can change it" "" "$(MODE=resume validate_config 2>&1 || true)"
BTRFS_SUBVOLUMES="@:/:@home:/home"
assert_eq "an ordinary one is not" "" "$(validate_config 2>&1 || true)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"

[[ ${FAIL} -eq 0 ]] && exit 0 || exit 1
