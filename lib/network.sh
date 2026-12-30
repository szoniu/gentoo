#!/usr/bin/env bash
# network.sh — Network checks, mirror selection, NetworkManager installation
source "${LIB_DIR}/protection.sh"

# check_network — Verify network connectivity
check_network() {
    einfo "Checking network connectivity..."

    if has_network; then
        einfo "Network connectivity OK"
        return 0
    else
        eerror "No network connectivity"
        return 1
    fi
}

# sync_clock — Set the clock from the network, if that works at all
#
# Not through try: many networks let no NTP through, and a clock that is right anyway is no
# reason to ask, or to stop with --non-interactive. A wrong one shows at the download, where
# the certificates do not fit.
sync_clock() {
    local -a cmd limit=()
    if pgrep -x chronyd &>/dev/null || pgrep -x ntpd &>/dev/null; then
        einfo "NTP daemon already running, clock should be synced"
        return 0
    elif command -v ntpdate &>/dev/null; then
        cmd=(ntpdate -u pool.ntp.org)    # -u: not from port 123, that is blocked more often
    elif command -v sntp &>/dev/null; then
        cmd=(sntp -sS pool.ntp.org)
    elif command -v chronyd &>/dev/null; then
        cmd=(chronyd -q 'pool pool.ntp.org iburst')
    elif command -v ntpd &>/dev/null; then
        cmd=(ntpd -gq)
    else
        ewarn "No time-sync tool found. The clock says $(date). If that is wrong, set it (date -s ...): HTTPS does not work with a wrong clock"
        return 0
    fi
    einfo "Setting the clock from the network..."
    # chronyd and ntpd wait for a server as long as it takes
    if command -v timeout &>/dev/null; then limit=(timeout "${CLOCK_TIMEOUT:-30}"); fi
    if "${limit[@]}" "${cmd[@]}" >> "${LOG_FILE}" 2>&1; then
        einfo "Clock set: $(date)"
    else
        ewarn "The clock could not be set from the network. It says $(date). If that is wrong, set it (date -s ...): HTTPS does not work with a wrong clock"
    fi
}

# install_network_manager — Install and enable NetworkManager
install_network_manager() {
    einfo "Installing NetworkManager..."

    # It needs wpa_supplicant with D-Bus, and USE=dbus is global only with a desktop
    local use_dir="${PORTAGE_CONFIGROOT:-}/etc/portage/package.use"
    mkdir -p "${use_dir}"
    grep -qxF "net-wireless/wpa_supplicant dbus" "${use_dir}/networkmanager" 2>/dev/null || \
        echo "net-wireless/wpa_supplicant dbus" >> "${use_dir}/networkmanager"

    try "Installing NetworkManager" emerge --quiet net-misc/networkmanager

    if [[ "${INIT_SYSTEM:-systemd}" == "systemd" ]]; then
        try "Enabling NetworkManager" systemctl enable NetworkManager
    else
        # NetworkManager requires D-Bus on OpenRC
        rc-update add dbus default 2>/dev/null || true
        try "Enabling NetworkManager" rc-update add NetworkManager default
    fi

    # Disable other network managers to avoid conflicts
    if [[ "${INIT_SYSTEM:-systemd}" == "openrc" ]]; then
        local iface
        for iface in /etc/init.d/net.*; do
            [[ -e "${iface}" ]] || continue
            local name
            name=$(basename "${iface}")
            [[ "${name}" == "net.lo" ]] && continue
            rc-update del "${name}" default 2>/dev/null || true
        done
    fi

    einfo "NetworkManager installed and enabled"
}

# select_fastest_mirror — Test mirrors and select the fastest one
# This is optional and can be time-consuming
select_fastest_mirror() {
    local -a results=()
    local entry

    einfo "Testing mirror speeds..."

    for entry in "${GENTOO_MIRRORS[@]}"; do
        local url
        IFS='|' read -r url _ _ <<< "${entry}"

        # Test download speed (small file)
        local start_time end_time elapsed
        start_time=$(date +%s%N)
        if wget -q --timeout=5 -O /dev/null "${url}/snapshots/portage-latest.tar.bz2.md5sum" 2>/dev/null; then
            end_time=$(date +%s%N)
            elapsed=$(( (end_time - start_time) / 1000000 ))  # ms
            results+=("${elapsed}|${url}")
        fi
    done

    if [[ ${#results[@]} -eq 0 ]]; then
        ewarn "No mirrors responded, using default"
        echo "$(get_default_mirror)"
        return
    fi

    # Sort by speed and return fastest
    local fastest
    fastest=$(printf '%s\n' "${results[@]}" | sort -t'|' -k1 -n | head -1 | cut -d'|' -f2)
    einfo "Fastest mirror: ${fastest}"
    echo "${fastest}"
}
