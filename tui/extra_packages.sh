#!/usr/bin/env bash
# tui/extra_packages.sh — Additional packages + optional repos selection
source "${LIB_DIR}/protection.sh"

# _extra_pkg_state — "on"/"off" for a checklist package. A list that already
# exists (preset, or an earlier pass through this screen) decides; the default
# only applies when nobody has chosen yet.
_extra_pkg_state() {
    local pkg="$1" default="$2"
    if [[ -z "${EXTRA_PACKAGES+x}" ]]; then
        echo "${default}"
    elif [[ " ${EXTRA_PACKAGES} " == *" ${pkg} "* ]]; then
        echo "on"
    else
        echo "off"
    fi
}

# _extra_pkg_atom — the package a checklist tag installs
_extra_pkg_atom() {
    case "$1" in
        fastfetch) echo "app-misc/fastfetch" ;;
        btop)      echo "sys-process/btop" ;;
        kitty)     echo "x11-terms/kitty" ;;
        v4l-utils) echo "media-libs/libv4l" ;;
        *)         echo "$1" ;;
    esac
}

screen_extra_packages() {
    # Step 1: Build checklist — base items + conditional ROG item
    local -a base_packages=(
        "fastfetch"    "System info tool (like neofetch)"     "on"
        "btop"         "Resource monitor (top/htop alternative)" "on"
        "kitty"        "GPU-accelerated terminal emulator"   "on"
        "app-editors/vim"  "Vim text editor"                  "off"
        "dev-vcs/git"      "Git version control"              "off"
        "sys-process/htop"  "Interactive process viewer"       "off"
        "v4l-utils"        "Video4Linux webcam/capture utilities (libv4l)" "off"
    )
    local -a checklist_args=()
    local offered=" " atom i
    for (( i = 0; i < ${#base_packages[@]}; i += 3 )); do
        atom=$(_extra_pkg_atom "${base_packages[i]}")
        checklist_args+=("${base_packages[i]}" "${base_packages[i+1]}" \
            "$(_extra_pkg_state "${atom}" "${base_packages[i+2]}")")
        offered+="${atom} "
    done

    # Chosen packages the checklist does not offer go to the free-form field
    local -a chosen=() typed=()
    local pkg
    read -ra chosen <<< "${EXTRA_PACKAGES:-}"
    for pkg in "${chosen[@]}"; do
        [[ "${offered}" == *" ${pkg} "* ]] || typed+=("${pkg}")
    done

    # Conditional: ASUS ROG tools (only shown when ROG hardware detected)
    if [[ "${ASUS_ROG_DETECTED:-0}" == "1" ]]; then
        checklist_args+=("asusctl" "ASUS ROG control (fan, RGB, battery — requires systemd)" "on")
    fi

    # Conditional: Surface tools (only shown when Surface hardware detected)
    if [[ "${SURFACE_DETECTED:-0}" == "1" ]]; then
        checklist_args+=("surface-tools" "Surface tools: iptsd (touchscreen) + surface-control" "on")
    fi

    # Conditional: Fingerprint reader (only shown when fingerprint hardware detected)
    if [[ "${FINGERPRINT_DETECTED:-0}" == "1" ]]; then
        checklist_args+=("fingerprint" "Fingerprint auth (fprintd — best with systemd)" "on")
    fi

    # Conditional: Thunderbolt (only shown when Thunderbolt controller detected)
    if [[ "${THUNDERBOLT_DETECTED:-0}" == "1" ]]; then
        checklist_args+=("thunderbolt" "Thunderbolt device manager (bolt — requires systemd)" "on")
    fi

    # Conditional: IIO sensors. Also offered for a detected convertible /
    # 2-in-1 even when the live ISO didn't enumerate the accelerometer —
    # otherwise the chicken-and-egg leaves a Yoga-class device with no
    # auto-rotation tooling.
    if [[ "${SENSORS_DETECTED:-0}" == "1" || "${CONVERTIBLE_DETECTED:-0}" == "1" ]]; then
        checklist_args+=("iio-sensors" "Auto-rotation / ambient light sensor proxy" "on")
    fi

    # Conditional: WWAN LTE modem (only shown when WWAN hardware detected)
    if [[ "${WWAN_DETECTED:-0}" == "1" ]]; then
        checklist_args+=("wwan-tools" "WWAN LTE modem support (ModemManager)" "on")
    fi

    checklist_args+=(
        "grub-theme"       "Graphical GRUB theme (Gentoo-branded)" "on"
        "guru-repo"        "Enable GURU community repository" "off"
    )

    # Hyprland ecosystem — standalone Wayland desktop (only offer with desktop)
    if [[ "${DESKTOP_TYPE:-plasma}" != "none" ]]; then
        checklist_args+=("hyprland-ecosystem" "Hyprland + ekosystem (waybar, wofi, mako, grim...)" "$( [[ "${ENABLE_HYPRLAND:-no}" == "yes" ]] && echo "on" || echo "off" )")
    fi

    # Noctalia requires a Wayland compositor — only offer with desktop
    if [[ "${DESKTOP_TYPE:-plasma}" != "none" ]]; then
        checklist_args+=("noctalia-shell" "Noctalia Shell (requires GURU)" "off")
    fi

    local selections
    selections=$(dialog_checklist "Extra Packages" "${checklist_args[@]}") || return "${TUI_BACK}"

    # Parse checklist selections
    local cleaned
    cleaned=$(echo "${selections}" | tr -d '"')

    local -a pkgs=()
    ENABLE_GURU="${ENABLE_GURU:-no}"
    ENABLE_GRUB_THEME="${ENABLE_GRUB_THEME:-no}"
    ENABLE_HYPRLAND="${ENABLE_HYPRLAND:-no}"
    ENABLE_NOCTALIA="${ENABLE_NOCTALIA:-no}"
    ENABLE_ASUSCTL="${ENABLE_ASUSCTL:-no}"
    ENABLE_IPTSD="${ENABLE_IPTSD:-no}"
    ENABLE_SURFACE_CONTROL="${ENABLE_SURFACE_CONTROL:-no}"
    ENABLE_FINGERPRINT="${ENABLE_FINGERPRINT:-no}"
    ENABLE_THUNDERBOLT="${ENABLE_THUNDERBOLT:-no}"
    ENABLE_SENSORS="${ENABLE_SENSORS:-no}"
    ENABLE_WWAN="${ENABLE_WWAN:-no}"

    local item
    for item in ${cleaned}; do
        case "${item}" in
            asusctl)
                ENABLE_ASUSCTL="yes"
                ;;
            surface-tools)
                ENABLE_IPTSD="yes"
                ENABLE_SURFACE_CONTROL="yes"
                ;;
            fingerprint)
                ENABLE_FINGERPRINT="yes"
                ;;
            thunderbolt)
                ENABLE_THUNDERBOLT="yes"
                ;;
            iio-sensors)
                ENABLE_SENSORS="yes"
                ;;
            wwan-tools)
                ENABLE_WWAN="yes"
                ;;
            grub-theme)
                ENABLE_GRUB_THEME="yes"
                ;;
            guru-repo)
                ENABLE_GURU="yes"
                ;;
            hyprland-ecosystem)
                ENABLE_HYPRLAND="yes"
                ;;
            noctalia-shell)
                ENABLE_NOCTALIA="yes"
                ENABLE_GURU="yes"  # noctalia requires GURU
                # Ask which Wayland compositor to install
                local compositor
                compositor=$(dialog_radiolist "Select Wayland Compositor for Noctalia" \
                    "hyprland" "Hyprland — dynamic tiling Wayland compositor" "on"  \
                    "niri"     "Niri — scrollable-tiling Wayland compositor"  "off" \
                    "sway"     "Sway — i3-compatible Wayland compositor"      "off" \
                ) || return "${TUI_BACK}"
                NOCTALIA_COMPOSITOR=$(echo "${compositor}" | tr -d '"')
                export NOCTALIA_COMPOSITOR
                ;;
            *)
                pkgs+=("$(_extra_pkg_atom "${item}")")
                ;;
        esac
    done

    export ENABLE_GURU ENABLE_GRUB_THEME ENABLE_HYPRLAND ENABLE_NOCTALIA ENABLE_ASUSCTL ENABLE_IPTSD \
           ENABLE_SURFACE_CONTROL ENABLE_FINGERPRINT ENABLE_THUNDERBOLT ENABLE_SENSORS ENABLE_WWAN

    # Step 2: Free-form input for additional packages
    local extra
    extra=$(dialog_inputbox "Additional Packages" \
        "Enter any additional packages (space-separated).\n\n\
Examples: app-editors/nano sys-process/lsof net-misc/curl\n\n\
Leave empty to skip:" \
        "${typed[*]}") || return "${TUI_BACK}"

    # Combine checklist + free-form packages
    local all_pkgs="${pkgs[*]}"
    [[ -n "${extra}" ]] && all_pkgs="${all_pkgs:+${all_pkgs} }${extra}"

    EXTRA_PACKAGES="${all_pkgs}"
    export EXTRA_PACKAGES

    einfo "Extra packages: ${EXTRA_PACKAGES:-none}"
    [[ "${ENABLE_GURU}" == "yes" ]] && einfo "GURU repository: enabled"
    [[ "${ENABLE_HYPRLAND}" == "yes" ]] && einfo "Hyprland ecosystem: enabled"
    [[ "${ENABLE_NOCTALIA}" == "yes" ]] && einfo "Noctalia Shell: enabled"
    [[ "${ENABLE_GRUB_THEME}" == "yes" ]] && einfo "GRUB theme: enabled"
    [[ "${ENABLE_ASUSCTL}" == "yes" ]] && einfo "ASUS ROG tools: enabled"
    [[ "${ENABLE_IPTSD}" == "yes" ]] && einfo "Surface tools: iptsd + surface-control"
    [[ "${ENABLE_FINGERPRINT}" == "yes" ]] && einfo "Fingerprint reader: fprintd enabled"
    [[ "${ENABLE_THUNDERBOLT}" == "yes" ]] && einfo "Thunderbolt: bolt enabled"
    [[ "${ENABLE_SENSORS}" == "yes" ]] && einfo "IIO sensors: iio-sensor-proxy enabled"
    [[ "${ENABLE_WWAN}" == "yes" ]] && einfo "WWAN LTE: ModemManager enabled"
    return "${TUI_NEXT}"
}
