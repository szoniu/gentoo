#!/usr/bin/env bash
# constants.sh — Global constants for the Gentoo installer
source "${LIB_DIR}/protection.sh"

readonly INSTALLER_VERSION="1.1.0"
readonly INSTALLER_NAME="Gentoo TUI Installer"

# Paths (use defaults, allow override from environment)
: "${MOUNTPOINT:=/mnt/gentoo}"
: "${CHROOT_INSTALLER_DIR:=/tmp/gentoo-installer}"
: "${LOG_FILE:=/tmp/gentoo-installer.log}"
: "${SKIPPED_LOG:=/tmp/gentoo-installer-skipped.log}"
: "${CHECKPOINT_DIR:=/tmp/gentoo-installer-checkpoints}"
: "${CHECKPOINT_DIR_SUFFIX:=/tmp/gentoo-installer-checkpoints}"
: "${CONFIG_FILE:=/tmp/gentoo-installer.conf}"
# The copy on the disk being installed, for --resume. A fixed name: with
# `--config my.conf` it was saved as my.conf and --resume never found it.
: "${CONFIG_ON_TARGET:=/tmp/gentoo-installer.conf}"

# Stage3 URLs
readonly GENTOO_DISTFILES_URL="https://distfiles.gentoo.org"
readonly STAGE3_BASE_URL="${GENTOO_DISTFILES_URL}/releases/amd64/autobuilds"
readonly STAGE3_LATEST_URL="${STAGE3_BASE_URL}/latest-stage3-amd64-desktop-systemd.txt"
readonly STAGE3_LATEST_OPENRC_URL="${STAGE3_BASE_URL}/latest-stage3-amd64-desktop-openrc.txt"

# The key stage3 is signed with, by its fingerprint: it does not matter where it comes from
readonly GENTOO_GPG_KEY="13EBBDBEDE7A12775DFDB1BABB572E0E2D182910"
readonly GENTOO_KEYS_URL="https://qa-reports.gentoo.org/output/service-keys.gpg"

# Partition sizes (MiB)
readonly ESP_SIZE_MIB=512
readonly SWAP_DEFAULT_SIZE_MIB=4096
readonly GENTOO_MIN_SIZE_MIB=20480  # 20 GiB minimum for Gentoo

# GPT partition type GUIDs (for sfdisk)
readonly GPT_TYPE_EFI="C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
readonly GPT_TYPE_LINUX="0FC63DAF-8483-4772-8E79-3D69D8477DE4"
readonly GPT_TYPE_SWAP="0657FD6D-A4AB-43C4-84E5-0933C84B4F4F"

# Emerge defaults
readonly EMERGE_JOBS_DEFAULT=4
readonly EMERGE_LOAD_DEFAULT=4.0

# Profile patterns
readonly PROFILE_SYSTEMD_PLASMA="default/linux/amd64/23.0/desktop/plasma/systemd"
readonly PROFILE_OPENRC_PLASMA="default/linux/amd64/23.0/desktop/plasma"
readonly PROFILE_SYSTEMD_GNOME="default/linux/amd64/23.0/desktop/gnome/systemd"
readonly PROFILE_OPENRC_GNOME="default/linux/amd64/23.0/desktop/gnome"
readonly PROFILE_SYSTEMD_MINIMAL="default/linux/amd64/23.0/systemd"
readonly PROFILE_OPENRC_MINIMAL="default/linux/amd64/23.0"

# Legacy aliases (used in tests, backward compat)
readonly PROFILE_SYSTEMD_DESKTOP="${PROFILE_SYSTEMD_PLASMA}"
readonly PROFILE_OPENRC_DESKTOP="${PROFILE_OPENRC_PLASMA}"

# GRUB
readonly GRUB_PLATFORMS="efi-64"

# Timeouts
readonly COUNTDOWN_DEFAULT=10
readonly DIALOG_TIMEOUT=0

# Gum (bundled TUI backend)
: "${GUM_VERSION:=0.17.0}"

# Exit codes for TUI screens
readonly TUI_NEXT=0
readonly TUI_BACK=1
readonly TUI_ABORT=2

# Checkpoint names
readonly -a CHECKPOINTS=(
    "preflight"
    "disks"
    "stage3_download"
    "stage3_verify"
    "stage3_extract"
    "portage_preconfig"
    "chroot"
    # Inner chroot checkpoints (managed by _do_chroot_phases):
    "portage_sync"
    "world_update"
    "preserved_rebuild"
    "system_config"
    "users"
    "kernel"
    "fstab"
    "networking"
    "bootloader"
    "secureboot"
    "swap_setup"
    "desktop"
    "extras"
    "umpc_quirks"
    "finalize"
)

# Default btrfs layout. Offered by the filesystem screen and filled in by
# config_load when a btrfs config never set one.
readonly BTRFS_DEFAULT_SUBVOLUMES="@:/:@home:/home:@var-log:/var/log:@snapshots:/.snapshots"

# What screen_user_config collects and a preset may lack. Read by
# validate_config (required) and by the preset skip in run_wizard (which
# stops at the password screen when any of these is empty) — one list, so the
# skip cannot jump past something the summary then rejects.
readonly -a ACCOUNT_VARS=(USERNAME ROOT_PASSWORD_HASH USER_PASSWORD_HASH)

# Configuration variable names (for save/load)
readonly -a CONFIG_VARS=(
    INIT_SYSTEM
    TARGET_DISK
    PARTITION_SCHEME
    FILESYSTEM
    BTRFS_SUBVOLUMES
    SWAP_TYPE
    SWAP_SIZE_MIB
    HOSTNAME
    MIRROR_URL
    TIMEZONE
    LOCALE
    KEYMAP
    KERNEL_TYPE
    GPU_VENDOR
    GPU_DRIVER
    GPU_USE_NVIDIA_OPEN
    DESKTOP_TYPE
    DESKTOP_EXTRAS
    ROOT_PASSWORD_HASH
    USERNAME
    USER_PASSWORD_HASH
    USER_GROUPS
    EXTRA_PACKAGES
    ENABLE_GURU
    ENABLE_HYPRLAND
    ENABLE_NIRI
    CPU_MARCH
    CPU_FLAGS
    VIDEO_CARDS
    ESP_PARTITION
    ESP_REUSE
    ROOT_PARTITION
    SWAP_PARTITION
    BOOT_PARTITION
    ROOT_UUID       # recorded after partitioning: whose configuration this is,
    ESP_UUID        # and how --resume knows an ESP or swap on another disk
    SWAP_UUID       # after the device names changed
    HYBRID_GPU
    IGPU_VENDOR
    IGPU_DEVICE_NAME
    DGPU_VENDOR
    DGPU_DEVICE_NAME
    ASUS_ROG_DETECTED
    ENABLE_ASUSCTL
    SURFACE_DETECTED
    SURFACE_MODEL
    APPLE_DETECTED
    APPLE_T2_DETECTED
    APPLE_MODEL
    ENABLE_IPTSD
    ENABLE_SURFACE_CONTROL
    ENABLE_SECUREBOOT
    WINDOWS_DETECTED
    LINUX_DETECTED
    BITLOCKER_DETECTED
    BITLOCKER_PARTITIONS
    DETECTED_OSES_SERIALIZED
    BLUETOOTH_DETECTED
    FINGERPRINT_DETECTED
    ENABLE_FINGERPRINT
    THUNDERBOLT_DETECTED
    ENABLE_THUNDERBOLT
    SENSORS_DETECTED
    CONVERTIBLE_DETECTED
    ENABLE_SENSORS
    WEBCAM_DETECTED
    WWAN_DETECTED
    ENABLE_WWAN
    SHRINK_PARTITION
    SHRINK_PARTITION_FSTYPE
    SHRINK_NEW_SIZE_MIB
    ENABLE_GRUB_THEME
    ENABLE_SSH
    UMPC_DETECTED
    UMPC_VENDOR
    UMPC_MODEL
    UMPC_PANEL_ORIENTATION
    UMPC_VIDEO_CONNECTOR
    UMPC_FBCON_ROTATE
    UMPC_ALC287_QUIRK
    UMPC_GPD_FAN
)

# Of earlier versions: a file with them loads all the same, without them
RETIRED_VARS=(ENABLE_NOCTALIA NOCTALIA_COMPOSITOR)
