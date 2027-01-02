#!/usr/bin/env bash
# portage.sh — Generate make.conf, select profile, sync repository
source "${LIB_DIR}/protection.sh"

# generate_make_conf — Create /etc/portage/make.conf with layered settings
generate_make_conf() {
    einfo "Generating make.conf..."

    if [[ "${DRY_RUN}" == "1" ]]; then
        einfo "[DRY-RUN] Would generate make.conf"
        _print_make_conf
        return 0
    fi

    local make_conf="${MOUNTPOINT}/etc/portage/make.conf"
    mkdir -p "$(dirname "${make_conf}")"
    _write_make_conf > "${make_conf}"

    # AMD GPU users: explicitly disable the legacy ATI DDX driver. xorg-drivers
    # otherwise pulls xf86-video-ati which transitively needs libdrm[video_cards_radeon],
    # causing USE conflicts during plasma-meta emerge even though amdgpu+radeonsi
    # (the modern stack) is all that's actually used by Wayland/X.
    if [[ "${VIDEO_CARDS:-}" == *amdgpu* ]] || [[ "${VIDEO_CARDS:-}" == *radeonsi* ]]; then
        mkdir -p "${MOUNTPOINT}/etc/portage/package.use"
        cat > "${MOUNTPOINT}/etc/portage/package.use/xorg-drivers" << 'XDEOF'
# Skip the legacy ATI DDX (xf86-video-ati) — Wayland/X on Radeon 780M+
# uses the amdgpu kernel module + radeonsi mesa, never this DDX.
# x11-base/xorg-drivers maps BOTH video_cards_radeon AND
# video_cards_radeonsi to xf86-video-ati (the ATI DDX covers old radeon
# and modern radeonsi GPUs for Xorg 2D). With VIDEO_CARDS="amdgpu
# radeonsi" the radeonsi flag alone still drags in xf86-video-ati ->
# libdrm[video_cards_radeon] + keyword-masked xf86-video-ati-22.0.0,
# freezing the plasma-meta resume list. Disable radeon AND radeonsi
# *for xorg-drivers only* (mesa keeps radeonsi from the global
# VIDEO_CARDS); xorg-drivers then uses video_cards_amdgpu ->
# xf86-video-amdgpu. video_cards_ati is a legacy no-op alias, kept for
# older trees. Empirically required on GPD Pocket 4 (Radeon 780M):
# -video_cards_radeon alone was NOT enough, radeonsi still pulled it.
x11-base/xorg-drivers -video_cards_radeon -video_cards_radeonsi -video_cards_ati
XDEOF
    fi

    # WWAN USE flags must land BEFORE NetworkManager is emerged (install.sh
    # calls install_network_manager well ahead of install_extra_packages).
    # NetworkManager built without USE=modemmanager cannot manage a mobile
    # broadband connection at all — the modem shows up in `mmcli` but never in
    # the desktop's network menu — and ModemManager without USE="mbim qmi"
    # can't talk to the modem in the first place. Emerging net-libs/libmbim
    # and net-libs/libqmi separately (as install_wwan_tools does) does NOT
    # enable that support; the flags do.
    if [[ "${ENABLE_WWAN:-no}" == "yes" ]]; then
        mkdir -p "${MOUNTPOINT}/etc/portage/package.use"
        cat > "${MOUNTPOINT}/etc/portage/package.use/wwan" << 'WWANEOF'
# Mobile broadband (WWAN). mbim = the control protocol every modern LTE/5G
# M.2 modem speaks (Intel XMM7360/7560, Fibocom, Quectel); qmi = the
# Qualcomm-based ones; NetworkManager needs `modemmanager` to expose the
# modem as a connection at all.
#
# All three are USE-defaults in ::gentoo today (+mbim +qmi on modemmanager,
# +modemmanager on networkmanager), so this file pins rather than fixes:
# it keeps a profile switch or a global USE="-modemmanager" from silently
# removing the modem from a machine that was installed for it. Note that
# emerging net-libs/libmbim and net-libs/libqmi does NOT substitute for the
# flags — the libraries are dependencies, the flags are what wires them in.
net-misc/modemmanager mbim qmi
net-misc/networkmanager modemmanager
WWANEOF

        # OpenRC needs one genuine adaptation: without a login manager neither
        # daemon is told about suspend/resume. ModemManager keeps a stale modem
        # state and NetworkManager never re-dials after the lid opens — the
        # classic "WWAN worked until the first suspend" report. On systemd this
        # comes from systemd-logind for free; on OpenRC it takes elogind.
        # networkmanager's REQUIRED_USE is `?? ( elogind systemd )`, so the two
        # can never be enabled together — safe to pin here on OpenRC only.
        if [[ "${INIT_SYSTEM:-systemd}" == "openrc" ]]; then
            cat >> "${MOUNTPOINT}/etc/portage/package.use/wwan" << 'WWANRCEOF'

# OpenRC: suspend/resume awareness comes from elogind, not systemd-logind.
net-misc/modemmanager elogind
net-misc/networkmanager elogind
WWANRCEOF
        fi
    fi

    # Per-package MAKEOPTS limits for memory-hungry packages. Each C++ build job
    # for Qt6/KDE can use 1-2 GB RAM; with -j17 on a 16-thread CPU, parallel
    # builds of networkmanager-qt/libkscreen/plasma-workspace can hit OOM even
    # on 16 GB systems. Apply ALWAYS for known memory-hungry categories — the
    # cost (longer build for these specific packages) is small compared to OOM
    # killing cc1plus and failing the install.
    local ram_mb
    ram_mb=$(awk '/^MemTotal:/{printf "%d", $2/1024}' "${PROC_MEMINFO:-/proc/meminfo}" 2>/dev/null) || ram_mb=4096

    local portage_env="${MOUNTPOINT}/etc/portage/env"
    local portage_pkg_env="${MOUNTPOINT}/etc/portage/package.env"
    mkdir -p "${portage_env}"

    # Tier sizing: small=very memory-hungry (qtwebengine, rust, webkit), large=just heavy (Qt6/KDE).
    # Scale by RAM but cap conservatively for the heavy tier so 16 GB systems don't OOM.
    # The first line is for 4 GB and less: more jobs than with 6 GB would be the wrong way
    # round, and one cc1plus takes up to 2 GB (gentoo#13).
    local small_jobs=1 heavy_jobs=1
    if (( ram_mb > 16384 )); then
        small_jobs=2
        heavy_jobs=6
    elif (( ram_mb > 8192 )); then
        small_jobs=2
        heavy_jobs=4
    elif (( ram_mb > 4096 )); then
        small_jobs=2
        heavy_jobs=2
    fi

    cat > "${portage_env}/low-memory.conf" << ENVEOF
# Severe limit for packages that need 4-8 GB RAM per build job
MAKEOPTS="-j${small_jobs} -l${small_jobs}.0"
ENVEOF

    cat > "${portage_env}/heavy-memory.conf" << ENVEOF
# Moderate limit for Qt6/KDE packages (1-2 GB RAM per cc1plus process)
MAKEOPTS="-j${heavy_jobs} -l${heavy_jobs}.0"
ENVEOF

    cat > "${portage_pkg_env}" << 'PKGEOF'
# Severely memory-hungry (4-8 GB RAM per build job)
net-libs/webkit-gtk low-memory.conf
dev-qt/qtwebengine low-memory.conf
dev-lang/rust low-memory.conf
dev-lang/spidermonkey low-memory.conf
# LLVM/clang: heaviest build in the tree, pulled in by media-libs/mesa for the
# AMD radeonsi/RADV shader compiler (e.g. Radeon 780M). Category moved
# sys-devel/ -> llvm-core/ in 2024. Only the new atoms: Portage rewrites the old ones
# and leaves the file to be merged by hand.
llvm-core/llvm low-memory.conf
llvm-core/clang low-memory.conf
# x11-wm/mutter: GNOME compositor, heavy parallel C compile that OOM-killed
# cc1plus on the 12 GB GPD Pocket 4 (no Qt-style throttle covered it before).
x11-wm/mutter low-memory.conf

# Qt6 / KDE — 1-2 GB RAM per parallel cc1plus, full -j on 16-thread CPU hits OOM
# even with 16 GB RAM (seen on AMD Ryzen 7 8840U + 16 GB: cc1plus killed during
# kde-frameworks/networkmanager-qt compile).
dev-qt/qtbase heavy-memory.conf
dev-qt/qtdeclarative heavy-memory.conf
kde-frameworks/networkmanager-qt heavy-memory.conf
kde-frameworks/kio heavy-memory.conf
kde-frameworks/kirigami heavy-memory.conf
kde-frameworks/ktexteditor heavy-memory.conf
kde-plasma/libkscreen heavy-memory.conf
kde-plasma/plasma-workspace heavy-memory.conf
kde-plasma/plasma-desktop heavy-memory.conf
kde-plasma/kwin heavy-memory.conf
# plasma-vault/service.cpp pulls NetworkManagerQt+KIO+Qt headers; full -j
# OOM-killed cc1plus on a GPD Pocket 4 (Radeon 780M UMPC) during plasma-meta.
kde-plasma/plasma-vault heavy-memory.conf
# breeze/oxygen (style+icons, heavy QML+C++ moc) and kimageformats also
# OOM-killed cc1plus on the same 12 GB Pocket 4 during plasma-meta.
kde-plasma/breeze heavy-memory.conf
kde-plasma/oxygen heavy-memory.conf
kde-frameworks/kimageformats heavy-memory.conf
PKGEOF

    einfo "Per-package memory limits configured (RAM: ${ram_mb} MiB, small=-j${small_jobs}, heavy=-j${heavy_jobs})"

    einfo "make.conf generated at ${make_conf}"
}

# _print_make_conf — Print make.conf content (for dry-run / debug)
_print_make_conf() {
    _write_make_conf
}

# _write_make_conf — Generate make.conf content
_write_make_conf() {
    local march="${CPU_MARCH:-x86-64}"
    local jobs="${EMERGE_JOBS_DEFAULT}"
    local load="${EMERGE_LOAD_DEFAULT}"

    # Auto-calculate from CPU count and RAM
    local cpu_count ram_mb
    cpu_count=$(get_cpu_count)
    ram_mb=$(awk '/^MemTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null) || ram_mb=4096

    if (( ram_mb <= 8192 )); then
        # Low RAM (<=8GB): conservative — avoid OOM on big C++ builds (qtbase, webkit)
        jobs="${cpu_count}"
        load="${cpu_count}.0"
    elif (( cpu_count > 1 )); then
        jobs="$(( cpu_count + 1 ))"             # slightly over-subscribe make threads
        load="$(( cpu_count + 2 )).0"            # generous load limit for first install
    fi

    # Parallel package builds: scale by RAM first, then CPU
    # Each C++ build can use 1-2 GB RAM — too many parallel emerges cause OOM
    local emerge_jobs=1
    if (( ram_mb > 8192 )); then
        if (( cpu_count >= 16 )); then
            emerge_jobs=4
        elif (( cpu_count >= 12 )); then
            emerge_jobs=3
        else
            emerge_jobs=2
        fi
    fi

    local use_flags
    use_flags=$(get_use_flags "${INIT_SYSTEM:-systemd}" "${GPU_VENDOR:-}" "${IGPU_VENDOR:-}")

    cat << MAKECONF
# /etc/portage/make.conf
# Generated by ${INSTALLER_NAME} v${INSTALLER_VERSION}
# $(date -Iseconds)

# --- Compiler flags ---
COMMON_FLAGS="-march=${march} -O2 -pipe"
CFLAGS="\${COMMON_FLAGS}"
CXXFLAGS="\${COMMON_FLAGS}"
FCFLAGS="\${COMMON_FLAGS}"
FFLAGS="\${COMMON_FLAGS}"

# --- CPU flags ---
$(if [[ -n "${CPU_FLAGS:-}" ]]; then
    echo "CPU_FLAGS_X86=\"${CPU_FLAGS}\""
else
    echo "# CPU_FLAGS_X86 will be set after running cpuid2cpuflags in chroot"
    echo "# CPU_FLAGS_X86=\"\""
fi)

# --- Parallelism ---
MAKEOPTS="-j${jobs} -l${load}"
EMERGE_DEFAULT_OPTS="--jobs=${emerge_jobs} --load-average=${load} --with-bdeps=y --complete-graph=y"

# --- USE flags ---
USE="${use_flags}"

# --- Video ---
VIDEO_CARDS="${VIDEO_CARDS:-fbdev}"

# --- Input devices ---
INPUT_DEVICES="libinput"

# --- Accept licenses ---
ACCEPT_LICENSE="*"

# --- Mirrors ---
GENTOO_MIRRORS="${MIRROR_URL:-https://distfiles.gentoo.org}"

# --- GRUB ---
GRUB_PLATFORMS="${GRUB_PLATFORMS}"

# --- Portage features ---
FEATURES="parallel-fetch candy buildpkg"

# --- Language ---
L10N="$(echo "${LOCALE:-en_US.UTF-8}" | cut -d. -f1 | tr '_' '-') en en-US"
LINGUAS="$(echo "${LOCALE:-en_US.UTF-8}" | cut -d_ -f1) en"
MAKECONF
}

# _freshen_tree — From the snapshot of last night to now
#
# Most of the time another server answers the next try. One of them with a file too many is
# no reason to wait at a menu, perhaps all night: the snapshot is complete, its signature
# was checked, and Portage puts a download in its place only after checking it. But emerge-webrsync also takes a snapshot of up to
# 40 days ago, and may have been skipped: without a tree of this week the menu stays.
_freshen_tree() {
    if [[ "${DRY_RUN:-0}" == "1" ]]; then einfo "[DRY-RUN] Would execute: emerge --sync"; return 0; fi
    local n made="" age
    for n in 1 2 3; do
        einfo "Running: emerge --sync (${n} of 3)"
        if emerge --sync 2>&1 | tee -a "${LOG_FILE}"; then return 0; fi
        sleep "${SYNC_WAIT:-10}"
    done
    read -r made _ 2>/dev/null < "${PORTAGE_TREE:-/var/db/repos/gentoo}/metadata/timestamp.x" || true
    if [[ "${made}" =~ ^[0-9]+$ ]]; then
        age=$(( $(date +%s) - made ))
        # A day ahead is a clock that is not quite right
        if (( age > -86400 && age < 7 * 86400 )); then
            ewarn "No server had a good tree. The snapshot is from $(date -d "@${made}" +%F), that is new enough to go on"
            return 0
        fi
    fi
    try "Running emerge --sync" emerge --sync
}

# portage_sync — Initial portage tree sync
portage_sync() {
    einfo "Syncing Portage repository..."

    # First sync with emerge-webrsync (faster initial download)
    try "Running emerge-webrsync" emerge-webrsync

    _freshen_tree

    einfo "Portage tree synced"
}

# portage_select_profile — Select the appropriate eselect profile
portage_select_profile() {
    einfo "Selecting Portage profile..."

    local target_profile
    case "${DESKTOP_TYPE:-plasma}" in
        plasma)
            case "${INIT_SYSTEM:-systemd}" in
                systemd) target_profile="${PROFILE_SYSTEMD_PLASMA}" ;;
                openrc)  target_profile="${PROFILE_OPENRC_PLASMA}" ;;
            esac
            ;;
        gnome)
            case "${INIT_SYSTEM:-systemd}" in
                systemd) target_profile="${PROFILE_SYSTEMD_GNOME}" ;;
                openrc)  target_profile="${PROFILE_OPENRC_GNOME}" ;;
            esac
            ;;
        none)
            case "${INIT_SYSTEM:-systemd}" in
                systemd) target_profile="${PROFILE_SYSTEMD_MINIMAL}" ;;
                openrc)  target_profile="${PROFILE_OPENRC_MINIMAL}" ;;
            esac
            ;;
    esac

    # Find the profile number
    # Note: || true needed on grep pipelines — grep returns 1 on no match,
    # which kills the script under set -euo pipefail + inherit_errexit
    local profile_num
    profile_num=$(eselect profile list | grep -n "${target_profile}" | head -1 | cut -d: -f1) || true

    if [[ -z "${profile_num}" ]]; then
        # Try partial match by desktop type keyword
        local keyword
        case "${DESKTOP_TYPE:-plasma}" in
            plasma) keyword="plasma" ;;
            gnome)  keyword="gnome" ;;
            none)   keyword="${target_profile}" ;;
        esac
        profile_num=$(eselect profile list | grep -n "${keyword}" | grep "${INIT_SYSTEM:-systemd}" | head -1 | cut -d: -f1) || true
    fi

    if [[ -z "${profile_num}" ]]; then
        ewarn "Could not find exact profile. Available profiles:"
        eselect profile list || true
        ewarn "Please select manually."

        local manual
        manual=$(eselect profile list | grep -n "desktop" | head -20) || true
        die "Profile selection failed. Available desktop profiles:\n${manual}"
    fi

    # eselect uses 1-based indexing from brackets [N]
    local profile_idx
    profile_idx=$(eselect profile list | grep "${target_profile}" | sed 's/.*\[//;s/\].*//' | head -1) || true

    if [[ -n "${profile_idx}" ]]; then
        try "Setting profile to ${target_profile}" \
            eselect profile set "${profile_idx}"
        einfo "Profile set to: ${target_profile}"
    else
        ewarn "Could not auto-select profile, attempting by name"
        try "Setting profile" eselect profile set "${target_profile}"
    fi
}

# portage_validate_march — Prove the toolchain accepts the -march we picked
#
# CPU_MARCH comes from a lookup table plus a model-number ladder, both of which
# are guesses the moment Intel or AMD ship something the table has never seen.
# A wrong guess here is not a small problem on a source distro: -march is in
# COMMON_FLAGS, so every single package inherits it. If the stage3 GCC does not
# know the name, `emerge @world` fails on the very first package with
# "bad value for -march= switch" and the user is left staring at a compiler
# error with no obvious link to hardware detection.
#
# This runs in the chroot, right after the tree is synced and before anything
# is built, because that is the first moment a compiler exists to ask. The
# fallback order is deliberate: -march=native first, since GCC resolves it from
# CPUID on the machine we are compiling on and therefore cannot name a CPU
# wrongly; then the generic x86-64 levels, which every amd64 GCC has known for
# years.
#
# The test compiles and links a real (if trivial) program rather than only
# preprocessing: -E would pass on a GCC that knows the name while binutils is
# too old to assemble the instructions it implies.
#
# And the compiler accepts the name of any processor, also of one that is not in this
# computer: -march=tigerlake on an Atom compiled fine and ended in "Illegal instruction"
# hours later (gentoo#10). So its instructions are compared with those that GCC finds here.
portage_validate_march() {
    local mc="${MAKE_CONF:-/etc/portage/make.conf}"
    [[ -f "${mc}" ]] || return 0

    local march
    march=$(sed -n 's/^COMMON_FLAGS=.*-march=\([^ "]*\).*/\1/p' "${mc}" | head -1) || march=""
    if [[ -z "${march}" ]]; then
        einfo "No -march in make.conf — nothing to validate"
        return 0
    fi

    if ! command -v gcc &>/dev/null; then
        ewarn "gcc not available yet — skipping -march validation"
        return 0
    fi

    local missing=""
    if _march_compiles "${march}"; then
        missing=$(_march_missing "${march}")
        if [[ -z "${missing}" ]]; then
            einfo "Toolchain accepts -march=${march}"
            return 0
        fi
        ewarn "This processor does not have what -march=${march} uses: ${missing}"
    else
        ewarn "This GCC does not accept -march=${march} (CPU newer than the toolchain?)"
    fi

    local candidate
    for candidate in native x86-64-v3 x86-64-v2 x86-64; do
        if _march_compiles "${candidate}" && [[ -z "$(_march_missing "${candidate}")" ]]; then
            sed -i "s/-march=${march}/-march=${candidate}/g" "${mc}"
            CPU_MARCH="${candidate}"
            export CPU_MARCH
            ewarn "make.conf rewritten: -march=${march} -> -march=${candidate}"
            [[ "${candidate}" == "native" ]] && \
                ewarn "  -march=native ties this build to THIS CPU — moving the disk to another machine means rebuilding @world"
            return 0
        fi
    done

    # Nothing worked, which means the toolchain is broken in a way this
    # function cannot repair. Say so loudly instead of letting @world fail
    # a few hundred packages later with an unrelated-looking error.
    eerror "No usable -march found — even -march=x86-64 fails to compile"
    eerror "Fix ${mc} by hand before continuing"
    return 1
}

# _march_compiles — True when gcc can compile AND link with this -march
_march_compiles() {
    local out
    out=$(mktemp 2>/dev/null) || return 1
    local rc=0
    echo 'int main(void){return 0;}' | \
        gcc -march="$1" -x c - -o "${out}" &>/dev/null || rc=1
    rm -f "${out}" 2>/dev/null || true
    return "${rc}"
}

# _march_instructions — The instruction sets GCC uses with this -march, one a line
#
# Those it uses by itself, and those programs switch on by the macro. Not SGX, Key Locker,
# PKU and the like: firmware switches them off, and nothing is compiled into them unasked.
_march_instructions() {
    gcc -march="$1" -dM -E -x c /dev/null 2>/dev/null | \
        sed -nE 's/^#define __((AVX|AMX|SSE|SSSE|FMA|BMI|SHA|SM[34]|VAES|VPCLMUL|PCLMUL|CMPCC)[A-Z0-9_]*|AES|GFNI|F16C|ADX|LZCNT|POPCNT|MOVBE|TBM|XOP|LWP|3dNOW|3dNOW_A)__ 1$/\1/p' | sort
}

# _march_missing — What -march=$1 uses and this processor does not have
# Nothing when GCC cannot tell what is in here: then there is nothing to compare with.
_march_missing() {
    local here
    here=$(_march_instructions native) || here=""
    if [[ -z "${here}" ]]; then return 0; fi
    comm -23 <(_march_instructions "$1") <(printf '%s\n' "${here}") | paste -sd' '
}

# portage_install_cpuflags — Install and run cpuid2cpuflags
portage_install_cpuflags() {
    if [[ -n "${CPU_FLAGS:-}" ]]; then
        einfo "CPU_FLAGS already set: ${CPU_FLAGS}"
        return 0
    fi

    try "Installing cpuid2cpuflags" emerge --quiet app-portage/cpuid2cpuflags

    CPU_FLAGS=$(read_cpu_flags)

    if [[ -z "${CPU_FLAGS}" ]]; then
        ewarn "cpuid2cpuflags gave no flags, packages are built without CPU_FLAGS_X86"
        return 0
    fi
    einfo "Detected CPU_FLAGS_X86: ${CPU_FLAGS}"
    _write_cpu_flags "${MAKE_CONF:-/etc/portage/make.conf}"
}

# _write_cpu_flags — Put CPU_FLAGS into make.conf $1
#
# The generated make.conf has a commented placeholder. Replacing the value there left
# it commented, and the whole system was built without the flags (gentoo#13).
_write_cpu_flags() {
    [[ -f "$1" ]] || return 0
    sed -i '/^[[:space:]]*#*[[:space:]]*CPU_FLAGS_X86/d' "$1"
    echo "CPU_FLAGS_X86=\"${CPU_FLAGS}\"" >> "$1"
}

# setup_guru_repository — Enable the GURU community overlay
setup_guru_repository() {
    if [[ "${ENABLE_GURU:-no}" != "yes" ]]; then
        return 0
    fi

    einfo "Enabling GURU repository..."

    # GURU uses git for sync — ensure git is installed
    if ! command -v git &>/dev/null; then
        try "Installing dev-vcs/git" emerge --quiet dev-vcs/git
    fi

    # Ensure eselect-repository is available
    if ! eselect repository list &>/dev/null; then
        try "Installing eselect-repository" emerge --quiet app-eselect/eselect-repository
    fi

    try "Enabling GURU overlay" eselect repository enable guru
    try "Syncing GURU overlay" emerge --sync guru
}

# _need_guru <packages> — GURU for packages that are only there, whatever was chosen
# Everything in it is ~amd64, and without the keyword emerge stops.
_need_guru() {
    local ENABLE_GURU="yes" pkg
    mkdir -p "${PORTAGE_DIR:-/etc/portage}/package.accept_keywords"
    for pkg in "$@"; do
        echo "${pkg} ~amd64" > "${PORTAGE_DIR:-/etc/portage}/package.accept_keywords/${pkg##*/}"
    done
    setup_guru_repository
}

# install_hyprland_ecosystem — Hyprland + waybar, wofi, mako, foot, grim, slurp, wl-clipboard, brightnessctl
install_hyprland_ecosystem() {
    if [[ "${ENABLE_HYPRLAND:-no}" != "yes" ]]; then
        return 0
    fi
    einfo "Installing Hyprland ecosystem..."
    local portage="${PORTAGE_DIR:-/etc/portage}"

    # Hyprland wymaga hyproverlay (masked w ::gentoo od 2026-02-09)
    try "Installing eselect-repository" emerge --quiet app-eselect/eselect-repository
    eselect repository enable hyproverlay 2>/dev/null || true
    try "Syncing hyproverlay" emerge --sync hyproverlay

    mkdir -p "${portage}/package.accept_keywords"
    grep -qxF "*/*::hyproverlay ~amd64" "${portage}/package.accept_keywords/hyproverlay" 2>/dev/null || \
        echo "*/*::hyproverlay ~amd64" >> "${portage}/package.accept_keywords/hyproverlay"
    # hyprlock requires dev-cpp/sdbus-c++ ~amd64 (masked in ::gentoo)
    grep -qxF "dev-cpp/sdbus-c++ ~amd64" "${portage}/package.accept_keywords/hyproverlay" 2>/dev/null || \
        echo "dev-cpp/sdbus-c++ ~amd64" >> "${portage}/package.accept_keywords/hyproverlay"
    mkdir -p "${portage}/package.unmask"
    # Also read by --resume when the configuration is lost (_infer_guru_and_compositors)
    grep -qxF "gui-wm/hyprland" "${portage}/package.unmask/hyprland" 2>/dev/null || \
        echo "gui-wm/hyprland" >> "${portage}/package.unmask/hyprland"

    _need_guru app-misc/brightnessctl
    _waybar_flags

    # keep-keywords=n: dependencies in ::gentoo may need ~amd64 as well, and without that
    # option emerge only says so and stops
    try "Installing Hyprland ecosystem" emerge --quiet --keep-going \
        --autounmask-write --autounmask-continue --autounmask-keep-keywords=n \
        gui-wm/hyprland \
        gui-apps/hyprpaper gui-apps/hypridle gui-apps/hyprlock \
        gui-apps/waybar gui-apps/wofi gui-apps/mako gui-terms/foot \
        gui-apps/grim gui-apps/slurp gui-apps/wl-clipboard \
        app-misc/brightnessctl

    _write_hyprland_config
    _write_waybar_config
    _give_config_to_user hypr/hyprland.lua waybar/config.jsonc

    einfo "Hyprland ecosystem installed"
}

# install_niri_ecosystem — niri + waybar, wofi, mako, foot, swaylock, wl-clipboard, brightnessctl
install_niri_ecosystem() {
    if [[ "${ENABLE_NIRI:-no}" != "yes" ]]; then
        return 0
    fi
    einfo "Installing niri ecosystem..."

    # The keywords of niri are also read by --resume (_infer_guru_and_compositors)
    _need_guru gui-wm/niri gui-apps/xwayland-satellite app-misc/brightnessctl
    _waybar_flags

    # niri starts xwayland-satellite by itself; without it no X11 program runs
    try "Installing niri ecosystem" emerge --quiet --keep-going \
        --autounmask-write --autounmask-continue --autounmask-keep-keywords=n \
        gui-wm/niri gui-apps/xwayland-satellite \
        gui-apps/waybar gui-apps/wofi gui-apps/mako gui-terms/foot \
        gui-apps/swaylock gui-apps/wl-clipboard \
        app-misc/brightnessctl

    _write_niri_config
    _write_waybar_config
    _give_config_to_user niri/config.kdl waybar/config.jsonc

    einfo "niri ecosystem installed"
}

# _waybar_flags — The modules that our configuration of the bar uses
_waybar_flags() {
    mkdir -p "${PORTAGE_DIR:-/etc/portage}/package.use"
    echo "gui-apps/waybar network niri pipewire tray" > "${PORTAGE_DIR:-/etc/portage}/package.use/waybar"
}

# _put_file <file> — From stdin, whole or not at all: a file that is there counts as finished
_put_file() {
    mkdir -p "${1%/*}"
    cat > "$1.new"
    sync -f "$1.new" 2>/dev/null || true
    mv "$1.new" "$1"
}

# _write_waybar_config — One file for both compositors: the module of the other one stays empty
_write_waybar_config() {
    local file="${SKEL_DIR:-/etc/skel}/.config/waybar/config.jsonc"
    if [[ -f "${file}" ]]; then return 0; fi
    # Words, not icons: the font with the icons is a package of its own
    _put_file "${file}" << 'WAYBAREOF'
{
    "layer": "top",
    "spacing": 12,
    "modules-left": ["hyprland/workspaces", "niri/workspaces"],
    "modules-center": ["clock"],
    "modules-right": ["tray", "network", "wireplumber", "battery"],
    "clock": { "format": "{:L%a %d %b  %H:%M}", "tooltip-format": "{calendar}" },
    "network": { "format-wifi": "{essid} {signalStrength}%", "format-ethernet": "{ifname}", "format-disconnected": "offline" },
    "wireplumber": { "format": "vol {volume}%", "format-muted": "muted" },
    "battery": { "format": "bat {capacity}%", "format-charging": "bat {capacity}% +" }
}
WAYBAREOF
}

# _write_hyprland_config — Since 0.55 it is configured in Lua and does not look for hyprland.conf
_write_hyprland_config() {
    local file="${SKEL_DIR:-/etc/skel}/.config/hypr/hyprland.lua" sound=""
    if [[ -f "${file}" ]]; then return 0; fi
    if [[ "${INIT_SYSTEM:-systemd}" == "openrc" ]]; then
        sound=$'\n''hl.on("hyprland.start", function() hl.exec_cmd("gentoo-pipewire-launcher") end)'
    fi
    _xkb_keyboard || true
    _put_file "${file}" << HYPREOF
-- Hyprland config — generated by ${INSTALLER_NAME}

hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })

hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("MOZ_ENABLE_WAYLAND", "1")

hl.config({
    general = { gaps_in = 5, gaps_out = 10 },
    decoration = {
        rounding = 8,
        rounding_power = 2,
        shadow = { enabled = true, range = 4, render_power = 3, color = "rgba(1a1a1aee)" },
        blur = { enabled = true, size = 3, passes = 2, vibrancy = 0.1696 },
    },
    input = {
        kb_layout = "${XKB_LAYOUT}",
        kb_variant = "${XKB_VARIANT}",
        kb_options = "${XKB_OPTIONS}",
        follow_mouse = 1,
        touchpad = { natural_scroll = false },
    },
})

-- Autostart
hl.on("hyprland.start", function() hl.exec_cmd("dbus-update-activation-environment --systemd --all") end)${sound}
hl.on("hyprland.start", function() hl.exec_cmd("waybar") end)
hl.on("hyprland.start", function() hl.exec_cmd("mako") end)

-- Keys
local mod = "SUPER"
hl.bind(mod .. " + Return", hl.dsp.exec_cmd("foot"))
hl.bind(mod .. " + SPACE", hl.dsp.exec_cmd("wofi --show drun"))
hl.bind(mod .. " + Q", hl.dsp.window.close())
hl.bind(mod .. " + M", hl.dsp.exit())
hl.bind(mod .. " + V", hl.dsp.window.float({ action = "toggle" }))
hl.bind(mod .. " + F", hl.dsp.window.fullscreen())
for _, d in ipairs({ "left", "right", "up", "down" }) do
    hl.bind(mod .. " + " .. d, hl.dsp.focus({ direction = d }))
end
for i = 1, 5 do
    hl.bind(mod .. " + " .. i, hl.dsp.focus({ workspace = i }))
    hl.bind(mod .. " + SHIFT + " .. i, hl.dsp.window.move({ workspace = i }))
end

-- Volume, brightness, a screenshot of the marked part to the clipboard
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"), { locked = true, repeating = true })
hl.bind("XF86AudioMute", hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true })
hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd("brightnessctl set 5%+"), { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightnessctl set 5%-"), { locked = true, repeating = true })
hl.bind("Print", hl.dsp.exec_cmd("grim -g \"\$(slurp)\" - | wl-copy"))
HYPREOF
}

# _write_niri_config — Without a file of ours niri starts with an American keyboard
_write_niri_config() {
    local file="${SKEL_DIR:-/etc/skel}/.config/niri/config.kdl" kb_more="" sound=""
    if [[ -f "${file}" ]]; then return 0; fi
    # systemd has a service for PipeWire, OpenRC only an entry in /etc/xdg/autostart, which
    # Plasma and GNOME read and these two do not
    if [[ "${INIT_SYSTEM:-systemd}" == "openrc" ]]; then sound=$'\n''spawn-at-startup "gentoo-pipewire-launcher"'; fi
    _xkb_keyboard || true
    if [[ -n "${XKB_VARIANT}" ]]; then kb_more+=$'\n'"            variant \"${XKB_VARIANT}\""; fi
    if [[ -n "${XKB_OPTIONS}" ]]; then kb_more+=$'\n'"            options \"${XKB_OPTIONS}\""; fi
    _put_file "${file}" << NIRIEOF
// Niri config — generated by ${INSTALLER_NAME}

// Environment variables
environment {
    QT_QPA_PLATFORM "wayland"
    MOZ_ENABLE_WAYLAND "1"
    ELECTRON_OZONE_PLATFORM_HINT "auto"
}

// Autostart
spawn-at-startup "dbus-update-activation-environment" "--systemd" "--all"${sound}
spawn-at-startup "waybar"
spawn-at-startup "mako"

// Input
input {
    keyboard {
        xkb {
            layout "${XKB_LAYOUT}"${kb_more}
        }
        numlock
    }

    touchpad {
        tap
        dwt
    }

    mouse {
    }

    // Focus windows when moving the mouse into them.
    // focus-follows-mouse max-scroll-amount="0%"
}

// Layout
layout {
    gaps 10

    center-focused-column "never"

    preset-column-widths {
        proportion 0.33333
        proportion 0.5
        proportion 0.66667
    }

    default-column-width { proportion 0.5; }

    focus-ring {
        width 3
        active-color "#7fc8ff"
        inactive-color "#505050"
    }

    border {
        off
    }

    shadow {
        on
        softness 30
        spread 5
        offset x=0 y=5
        color "#0007"
    }

    struts {
    }
}

// Rounded corners for all windows
window-rule {
    geometry-corner-radius 8
    clip-to-geometry true
}

// Firefox PiP floating
window-rule {
    match app-id=r#"firefox\$"# title="^Picture-in-Picture\$"
    open-floating true
}

// Allow apps to steal focus (needed for tray icons, notifications)
debug {
    honor-xdg-activation-with-invalid-serial
}

// Prefer server-side decorations
prefer-no-csd

screenshot-path "~/Pictures/Screenshots/Screenshot from %Y-%m-%d %H-%M-%S.png"

hotkey-overlay {
    skip-at-startup
}

// Key bindings
binds {
    // Show hotkey help
    Mod+Shift+Slash { show-hotkey-overlay; }

    // Launch terminal
    Mod+Return { spawn "foot"; }

    // Launch a program, lock the screen
    Mod+Space { spawn "wofi" "--show" "drun"; }
    Mod+Alt+L { spawn "swaylock"; }

    // Window management
    Mod+Q repeat=false { close-window; }
    Mod+V { toggle-window-floating; }
    Mod+Shift+V { switch-focus-between-floating-and-tiling; }
    Mod+Shift+F { fullscreen-window; }
    Mod+F { maximize-column; }
    Mod+R { switch-preset-column-width; }
    Mod+Shift+R { switch-preset-window-height; }
    Mod+C { center-column; }

    // Focus movement (arrows + vim keys)
    Mod+Left  { focus-column-left; }
    Mod+Down  { focus-window-down; }
    Mod+Up    { focus-window-up; }
    Mod+Right { focus-column-right; }
    Mod+H     { focus-column-left; }
    Mod+J     { focus-window-down; }
    Mod+K     { focus-window-up; }
    Mod+L     { focus-column-right; }

    // Move windows (arrows + vim keys)
    Mod+Ctrl+Left  { move-column-left; }
    Mod+Ctrl+Down  { move-window-down; }
    Mod+Ctrl+Up    { move-window-up; }
    Mod+Ctrl+Right { move-column-right; }
    Mod+Ctrl+H     { move-column-left; }
    Mod+Ctrl+J     { move-window-down; }
    Mod+Ctrl+K     { move-window-up; }
    Mod+Ctrl+L     { move-column-right; }

    // Monitor focus
    Mod+Shift+Left  { focus-monitor-left; }
    Mod+Shift+Down  { focus-monitor-down; }
    Mod+Shift+Up    { focus-monitor-up; }
    Mod+Shift+Right { focus-monitor-right; }

    // Move column to monitor
    Mod+Shift+Ctrl+Left  { move-column-to-monitor-left; }
    Mod+Shift+Ctrl+Down  { move-column-to-monitor-down; }
    Mod+Shift+Ctrl+Up    { move-column-to-monitor-up; }
    Mod+Shift+Ctrl+Right { move-column-to-monitor-right; }

    // Workspace by index
    Mod+1 { focus-workspace 1; }
    Mod+2 { focus-workspace 2; }
    Mod+3 { focus-workspace 3; }
    Mod+4 { focus-workspace 4; }
    Mod+5 { focus-workspace 5; }
    Mod+Ctrl+1 { move-column-to-workspace 1; }
    Mod+Ctrl+2 { move-column-to-workspace 2; }
    Mod+Ctrl+3 { move-column-to-workspace 3; }
    Mod+Ctrl+4 { move-column-to-workspace 4; }
    Mod+Ctrl+5 { move-column-to-workspace 5; }

    // Workspace navigation
    Mod+Page_Down { focus-workspace-down; }
    Mod+Page_Up   { focus-workspace-up; }
    Mod+Ctrl+Page_Down { move-column-to-workspace-down; }
    Mod+Ctrl+Page_Up   { move-column-to-workspace-up; }

    // Mouse wheel workspace switching
    Mod+WheelScrollDown      cooldown-ms=150 { focus-workspace-down; }
    Mod+WheelScrollUp        cooldown-ms=150 { focus-workspace-up; }
    Mod+Ctrl+WheelScrollDown cooldown-ms=150 { move-column-to-workspace-down; }
    Mod+Ctrl+WheelScrollUp   cooldown-ms=150 { move-column-to-workspace-up; }

    // Column width/height adjustments
    Mod+Minus { set-column-width "-10%"; }
    Mod+Equal { set-column-width "+10%"; }
    Mod+Shift+Minus { set-window-height "-10%"; }
    Mod+Shift+Equal { set-window-height "+10%"; }

    // Consume/expel windows into/from columns
    Mod+BracketLeft  { consume-or-expel-window-left; }
    Mod+BracketRight { consume-or-expel-window-right; }

    // Overview
    Mod+O repeat=false { toggle-overview; }

    // Screenshots
    Print { screenshot; }
    Ctrl+Print { screenshot-screen; }
    Alt+Print { screenshot-window; }

    // Volume (PipeWire / WirePlumber)
    XF86AudioRaiseVolume allow-when-locked=true { spawn "wpctl" "set-volume" "-l" "1.0" "@DEFAULT_AUDIO_SINK@" "5%+"; }
    XF86AudioLowerVolume allow-when-locked=true { spawn "wpctl" "set-volume" "@DEFAULT_AUDIO_SINK@" "5%-"; }
    XF86AudioMute        allow-when-locked=true { spawn "wpctl" "set-mute" "@DEFAULT_AUDIO_SINK@" "toggle"; }

    // Brightness
    XF86MonBrightnessUp   allow-when-locked=true { spawn "brightnessctl" "set" "5%+"; }
    XF86MonBrightnessDown allow-when-locked=true { spawn "brightnessctl" "set" "5%-"; }

    // Keyboard shortcuts inhibitor escape hatch
    Mod+Escape allow-inhibiting=false { toggle-keyboard-shortcuts-inhibit; }

    // Session
    Mod+Shift+E { quit; }
    Mod+Shift+P { power-off-monitors; }
}
NIRIEOF
}

# _give_config_to_user <files in .config> — For the account that was made before the desktop
_give_config_to_user() {
    if [[ -z "${USERNAME:-}" ]] || ! id "${USERNAME}" &>/dev/null; then return 0; fi
    local home file
    home=$(getent passwd "${USERNAME}" | cut -d: -f6)
    # Links are someone's dotfiles, set up in the unfinished system before --resume.
    # Root would write into what they point to, or put a file where the link was.
    if [[ -L "${home}/.config" ]]; then return 0; fi
    mkdir -p "${home}/.config"
    # .config itself as well: made here it belonged to root, and no program of the
    # user could save its settings there
    chown "${USERNAME}:${USERNAME}" "${home}/.config"
    for file in "$@"; do
        if [[ -L "${home}/.config/${file%/*}" || -L "${home}/.config/${file}" ]]; then continue; fi
        # One that is there may have been changed
        if [[ ! -e "${home}/.config/${file}" ]]; then
            _put_file "${home}/.config/${file}" < "${SKEL_DIR:-/etc/skel}/.config/${file}"
        fi
        chown -R "${USERNAME}:${USERNAME}" "${home}/.config/${file%/*}"
    done
}

# setup_surface_overlay — Enable the linux-surface overlay
setup_surface_overlay() {
    [[ "${KERNEL_TYPE}" == "surface-kernel" ]] || \
    [[ "${ENABLE_IPTSD:-no}" == "yes" ]] || \
    [[ "${ENABLE_SURFACE_CONTROL:-no}" == "yes" ]] || return 0

    # Skip if overlay already synced
    if [[ -d /var/db/repos/linux-surface/sys-kernel/surface-sources ]]; then
        einfo "linux-surface overlay already available"
        return 0
    fi

    einfo "Enabling linux-surface overlay..."

    # linux-surface overlay uses git for sync
    if ! command -v git &>/dev/null; then
        try "Installing dev-vcs/git" emerge --quiet dev-vcs/git
    fi

    if ! eselect repository list &>/dev/null; then
        try "Installing eselect-repository" emerge --quiet app-eselect/eselect-repository
    fi

    # Add overlay (skip if already registered)
    if ! eselect repository list -i 2>/dev/null | grep -q linux-surface; then
        try "Adding linux-surface overlay" \
            eselect repository add linux-surface git https://github.com/jasisonee/linux-surface-overlay.git
    fi
    try "Syncing linux-surface overlay" emerge --sync linux-surface
}

# install_surface_tools — Install iptsd and surface-control from linux-surface overlay
install_surface_tools() {
    [[ "${ENABLE_IPTSD:-no}" != "yes" && "${ENABLE_SURFACE_CONTROL:-no}" != "yes" ]] && return 0

    einfo "Installing Surface tools..."

    mkdir -p /etc/portage/package.accept_keywords

    local -a pkgs=()

    if [[ "${ENABLE_IPTSD:-no}" == "yes" ]]; then
        echo "sys-firmware/iptsd ~amd64" >> /etc/portage/package.accept_keywords/surface-tools
        pkgs+=("sys-firmware/iptsd")
    fi

    if [[ "${ENABLE_SURFACE_CONTROL:-no}" == "yes" ]]; then
        echo "app-misc/surface-control ~amd64" >> /etc/portage/package.accept_keywords/surface-tools
        pkgs+=("app-misc/surface-control")
    fi

    if [[ ${#pkgs[@]} -gt 0 ]]; then
        try "Installing Surface tools" \
            emerge --quiet --autounmask-write --autounmask-continue --autounmask-keep-keywords=n "${pkgs[@]}"
    fi

    # Enable iptsd service
    if [[ "${ENABLE_IPTSD:-no}" == "yes" ]]; then
        if [[ "${INIT_SYSTEM:-systemd}" == "systemd" ]]; then
            try "Enabling iptsd" systemctl enable iptsd
        else
            ewarn "iptsd requires systemd — touchscreen daemon will NOT auto-start on OpenRC"
            ewarn "You can start it manually: /usr/bin/iptsd"
        fi
    fi

    einfo "Surface tools installed"
}

# install_fingerprint_tools — Install fprintd for fingerprint authentication
install_fingerprint_tools() {
    [[ "${ENABLE_FINGERPRINT:-no}" != "yes" ]] && return 0
    einfo "Installing fingerprint reader support..."

    # USE=pam builds pam_fprintd.so — without it fprintd is a CLI-only toy:
    # fprintd-enroll/fprintd-verify work, but nothing can authenticate with it.
    mkdir -p /etc/portage/package.use
    grep -qxF "sys-auth/fprintd pam" /etc/portage/package.use/fprintd 2>/dev/null || \
        echo "sys-auth/fprintd pam" >> /etc/portage/package.use/fprintd 2>/dev/null || true

    try "Installing fprintd" emerge --quiet sys-auth/fprintd sys-auth/libfprint

    if [[ "${INIT_SYSTEM:-systemd}" == "systemd" ]]; then
        einfo "fprintd will be auto-activated via D-Bus on systemd"
        _configure_fprintd_pam
    else
        _install_fprintd_openrc_helper
    fi
}

# _note_fprintd_openrc [root directory, for tests] — The step that is left, where it can be found
# The warnings above are gone after the reboot, among hundreds of packages in the log, and
# the reader was never asked for a finger (gentoo#16).
_note_fprintd_openrc() {
    local notes="${1:-}/root/POST-INSTALL-NOTES.txt"
    mkdir -p "${notes%/*}"
    touch "${notes}"; chmod 0600 "${notes}"
    if grep -F 'fprintd-pam-setup' "${notes}" >/dev/null; then return 0; fi
    cat >> "${notes}" << 'FPRINTEOF'

=== Fingerprint reader ===

fprintd is installed, but logging in with a finger is not switched on yet: with
OpenRC that can only be tried on the running system. After the first start:

  fprintd-enroll                     # as your user: save a finger
  sudo fprintd-pam-setup --check     # says what it would do
  sudo fprintd-pam-setup             # asks fprintd first, then edits /etc/pam.d/system-auth

FPRINTEOF
}

# _install_fprintd_openrc_helper — Ship the post-boot PAM setup script (OpenRC)
#
# PAM cannot be configured for fprintd from here on OpenRC. fprintd is D-Bus
# activated and there is no system bus inside the chroot, so "does activation
# work on this machine?" is unanswerable at install time — and guessing wrong
# is expensive: pam_fprintd BLOCKS waiting for the daemon, so a bad guess means
# every login hangs until the module gives up.
#
# So instead of guessing, the decision is deferred to a script that runs on the
# booted system, proves fprintd answers a real D-Bus call, and only then edits
# the auth stack (with an explicit timeout). On systemd this whole dance is
# unnecessary — activation there is reliable, so _configure_fprintd_pam() just
# does it inline.
_install_fprintd_openrc_helper() {
    local src="${DATA_DIR:-/tmp/gentoo-installer/data}/fprintd-pam-setup.sh"
    local dest="/usr/local/sbin/fprintd-pam-setup"

    if [[ ! -f "${src}" ]]; then
        ewarn "fprintd-pam-setup.sh not found at ${src} — skipping helper install"
        ewarn "Configure PAM by hand: add 'auth sufficient pam_fprintd.so timeout=10'"
        ewarn "before the first 'auth ... pam_unix.so' line in /etc/pam.d/system-auth"
        return 0
    fi

    mkdir -p /usr/local/sbin
    if install -m 0755 "${src}" "${dest}" 2>/dev/null; then
        einfo "Installed ${dest}"
    else
        ewarn "Could not install ${dest} — configure PAM by hand after first boot"
        return 0
    fi

    ewarn "OpenRC + fingerprint: PAM is NOT configured yet (by design)."
    ewarn "After the first boot, run:  sudo fprintd-pam-setup"
    ewarn "It verifies that fprintd actually answers on D-Bus and only then"
    ewarn "touches /etc/pam.d/system-auth. Dry run: 'fprintd-pam-setup --check'."
    _note_fprintd_openrc
}

# _configure_fprintd_pam — Wire pam_fprintd into the auth stack
#
# Installing fprintd is not enough: without a PAM entry the reader only works
# for `fprintd-verify` on the command line, never for GDM/SDDM, `sudo` or
# screen unlock. Fedora hides this behind `authselect enable-feature
# with-fingerprint`; Gentoo has no equivalent, so it has to be done here.
#
# Two routes, preferred first:
#   1. If sys-auth/pambase gained an fprintd USE flag, use it — pambase then
#      generates system-auth with the entry and updates keep working.
#   2. Otherwise edit /etc/pam.d/system-auth directly. That file is owned by
#      pambase, so a future pambase update will show it as a CONFIG_PROTECT
#      conflict in etc-update/dispatch-conf — the edit is not lost silently,
#      but it must be re-applied by hand when merging.
#
# `sufficient` (not `required`) is deliberate: if the finger doesn't match, or
# the reader/daemon is missing entirely, PAM falls through to the password
# prompt. This edit cannot lock anyone out.
_configure_fprintd_pam() {
    local pam_file="/etc/pam.d/system-auth"

    # Route 1: pambase USE flag, if this tree has one.
    local pambase_dir="/var/db/repos/gentoo/sys-auth/pambase"
    if [[ -d "${pambase_dir}" ]] && \
       grep -qs 'fprintd' "${pambase_dir}"/*.ebuild; then
        einfo "pambase supports USE=fprintd — enabling it (preferred over editing PAM)"
        grep -qxF "sys-auth/pambase fprintd" /etc/portage/package.use/fprintd 2>/dev/null || \
            echo "sys-auth/pambase fprintd" >> /etc/portage/package.use/fprintd
        try "Rebuilding pambase with fprintd" \
            emerge --quiet --changed-use --oneshot sys-auth/pambase
        return 0
    fi

    # Route 2: edit system-auth. Bail out on anything unexpected rather than
    # risk mangling the auth stack.
    if ! compgen -G "/lib*/security/pam_fprintd.so" > /dev/null && \
       ! compgen -G "/usr/lib*/security/pam_fprintd.so" > /dev/null; then
        ewarn "pam_fprintd.so not found — fprintd built without USE=pam?"
        ewarn "Skipping PAM configuration; fingerprint login will NOT work."
        return 0
    fi

    if [[ ! -f "${pam_file}" ]]; then
        ewarn "${pam_file} missing — skipping PAM configuration"
        return 0
    fi

    if grep -q 'pam_fprintd.so' "${pam_file}" 2>/dev/null; then
        einfo "pam_fprintd already configured in ${pam_file}"
        return 0
    fi

    local anchor
    anchor=$(grep -n '^auth.*pam_unix.so' "${pam_file}" 2>/dev/null | head -1 | cut -d: -f1) || true
    if [[ -z "${anchor}" ]]; then
        ewarn "No 'auth ... pam_unix.so' line in ${pam_file} — skipping PAM configuration"
        ewarn "Add manually: auth sufficient pam_fprintd.so"
        return 0
    fi

    cp -a "${pam_file}" "${pam_file}.pre-fprintd" 2>/dev/null || true
    # timeout=10 is the module's minimum (default 30s) and max-tries=2 trims one
    # attempt off the default 3. pam_fprintd blocks while it waits for a finger,
    # so these bound how long a login sits there before falling through to the
    # password prompt — worth capping even on systemd, where activation is
    # reliable but the daemon can still be slow to see the reader after resume.
    sed -i "${anchor}i auth\t\tsufficient\tpam_fprintd.so timeout=10 max-tries=2" "${pam_file}"

    if grep -q 'pam_fprintd.so' "${pam_file}" 2>/dev/null; then
        einfo "pam_fprintd added to ${pam_file} (backup: ${pam_file}.pre-fprintd)"
        ewarn "This file belongs to sys-auth/pambase — after a pambase update,"
        ewarn "re-apply the line via etc-update/dispatch-conf."
        ewarn "Enroll a finger after first boot: 'fprintd-enroll' (as your user)"
    else
        ewarn "Failed to add pam_fprintd to ${pam_file} — configure it manually"
    fi
}

# install_thunderbolt_tools — Install bolt for Thunderbolt device management
install_thunderbolt_tools() {
    [[ "${ENABLE_THUNDERBOLT:-no}" != "yes" ]] && return 0
    einfo "Installing Thunderbolt management (bolt)..."
    try "Installing bolt" emerge --quiet sys-apps/bolt
    if [[ "${INIT_SYSTEM:-systemd}" == "systemd" ]]; then
        try "Enabling bolt" systemctl enable bolt
    else
        # bolt uses D-Bus activation so CLI (boltctl) works on OpenRC, but the
        # Plasma/GNOME auto-prompt "Authorize this device?" won't appear since
        # the desktop integration expects systemd-style user services.
        ewarn "bolt's GUI integration with Plasma/GNOME won't auto-start on OpenRC"
        ewarn "CLI boltctl works manually: 'boltctl list', 'boltctl enroll <uuid>'"
    fi
}

# install_sensor_tools — Install iio-sensor-proxy for IIO sensors
install_sensor_tools() {
    [[ "${ENABLE_SENSORS:-no}" != "yes" ]] && return 0
    einfo "Installing IIO sensor proxy..."
    # No longer in ::gentoo
    _need_guru gnome-extra/iio-sensor-proxy
    try "Installing iio-sensor-proxy" emerge --quiet --autounmask-write --autounmask-continue --autounmask-keep-keywords=n gnome-extra/iio-sensor-proxy
    if [[ "${INIT_SYSTEM:-systemd}" == "systemd" ]]; then
        einfo "iio-sensor-proxy auto-started via systemd/udev"
    else
        rc-update add iio-sensor-proxy default &>/dev/null || ewarn "iio-sensor-proxy could not be enabled: rc-update add iio-sensor-proxy default"
    fi
}

# install_wwan_tools — Install ModemManager for WWAN LTE modem support
install_wwan_tools() {
    [[ "${ENABLE_WWAN:-no}" != "yes" ]] && return 0
    einfo "Installing WWAN LTE modem support..."

    # Safety net: generate_make_conf() normally wrote this before NetworkManager
    # was built. Re-assert it here so a --resume that skipped the portage phase
    # (or a hand-edited config) still gets working USE flags.
    mkdir -p /etc/portage/package.use
    if [[ ! -f /etc/portage/package.use/wwan ]]; then
        cat > /etc/portage/package.use/wwan << 'WWANEOF'
net-misc/modemmanager mbim qmi
net-misc/networkmanager modemmanager
WWANEOF
        if [[ "${INIT_SYSTEM:-systemd}" == "openrc" ]]; then
            # See generate_make_conf(): elogind is what tells both daemons that
            # the machine suspended, so the modem comes back after a lid close.
            cat >> /etc/portage/package.use/wwan << 'WWANRCEOF'
net-misc/modemmanager elogind
net-misc/networkmanager elogind
WWANRCEOF
        fi
    fi

    try "Installing ModemManager" emerge --quiet net-misc/modemmanager
    try "Installing libmbim" emerge --quiet net-libs/libmbim
    try "Installing libqmi" emerge --quiet net-libs/libqmi
    # Lenovo's FCC unlock scripts read the unlock key out of SMBIOS.
    try "Installing dmidecode" emerge --quiet sys-apps/dmidecode

    # Rebuild NetworkManager if it was already built without USE=modemmanager
    # (i.e. the package.use safety net above just created the file).
    if [[ -d /var/db/pkg/net-misc ]] && \
       compgen -G "/var/db/pkg/net-misc/networkmanager-*" > /dev/null; then
        if ! grep -qw 'modemmanager' /var/db/pkg/net-misc/networkmanager-*/USE 2>/dev/null; then
            ewarn "NetworkManager was built without USE=modemmanager — rebuilding"
            try "Rebuilding NetworkManager with modemmanager" \
                emerge --quiet --changed-use --oneshot net-misc/networkmanager
        fi
    fi

    _enable_fcc_unlock

    if [[ "${INIT_SYSTEM:-systemd}" == "systemd" ]]; then
        try "Enabling ModemManager" systemctl enable ModemManager
    else
        # net-misc/modemmanager ships an OpenRC init script (newinitd
        # modemmanager), so this is a plain service — no D-Bus-activation
        # guesswork like fprintd needed.
        try "Enabling ModemManager" rc-update add modemmanager default
        # dbus is enabled by install_network_manager(), but elogind is only
        # enabled by the desktop installers — a headless OpenRC box with a
        # modem would build against elogind and then never start it, losing
        # exactly the suspend/resume handling the USE flag was for.
        rc-update add elogind boot 2>/dev/null || true
    fi

    ewarn "WWAN notes:"
    ewarn "  - Intel XMM7360 (Fibocom L850-GL) needs kernel >= 5.18 for the"
    ewarn "    in-tree 'iosm' driver. Some L850-GL firmware revisions bind iosm"
    ewarn "    but expose no MBIM port; those need the out-of-tree xmm7360-pci"
    ewarn "    driver instead. Check after boot: 'mmcli -L' should list a modem."
    ewarn "  - Some laptops require a one-time modem activation under Windows."
}

# _enable_fcc_unlock — Activate ModemManager's FCC unlock scripts
#
# Since ModemManager 1.18.4 the daemon no longer runs the FCC unlock procedure
# automatically. The vendor scripts ship in
# /usr/share/ModemManager/fcc-unlock.available.d/ named by <vid:pid> (PCI or USB
# IDs) and stay INERT until symlinked into /etc/ModemManager/fcc-unlock.d/.
# Without this the radio never turns on: the modem enumerates, `mmcli -L` may
# even list it, but it refuses to register on any network. Affects most Lenovo/
# Dell/HP laptops with a factory WWAN card — including Fedora, which ships the
# same MM defaults, so this is not a Gentoo-specific step.
#
# Every available script is symlinked rather than just the detected modem's ID:
# ModemManager only ever runs the one whose filename matches the modem it found,
# so the extra symlinks are inert. This also avoids having to re-detect the
# modem's vid:pid inside the chroot, where lspci/lsusb may not be installed.
_enable_fcc_unlock() {
    local avail_dir="/usr/share/ModemManager/fcc-unlock.available.d"
    local enabled_dir="/etc/ModemManager/fcc-unlock.d"

    if [[ ! -d "${avail_dir}" ]]; then
        ewarn "No FCC unlock scripts found (${avail_dir} missing)"
        ewarn "If the modem never registers, see modemmanager.org/docs/modemmanager/fcc-unlock/"
        return 0
    fi

    mkdir -p "${enabled_dir}"

    local script name count=0
    for script in "${avail_dir}"/*; do
        [[ -f "${script}" ]] || continue
        name=$(basename "${script}")
        [[ -e "${enabled_dir}/${name}" ]] && continue
        ln -sf "${script}" "${enabled_dir}/${name}" 2>/dev/null || continue
        (( count++ )) || true
    done

    einfo "FCC unlock: enabled ${count} vendor script(s) in ${enabled_dir}"
}

# setup_rog_overlay — Enable the zGentoo overlay for ASUS ROG tools
setup_rog_overlay() {
    if [[ "${ENABLE_ASUSCTL:-no}" != "yes" ]]; then
        return 0
    fi

    einfo "Enabling zGentoo overlay for ASUS ROG tools..."

    # zGentoo uses git for sync — ensure git is installed
    if ! command -v git &>/dev/null; then
        try "Installing dev-vcs/git" emerge --quiet dev-vcs/git
    fi

    # Ensure eselect-repository is available
    if ! eselect repository list &>/dev/null; then
        try "Installing eselect-repository" emerge --quiet app-eselect/eselect-repository
    fi

    # The name is "zGentoo": for "zgentoo" eselect says "not in repositories.xml" and
    # exits with 0. By its address when the list does not have it, so that a stale list
    # does not make asusctl impossible to install.
    if eselect repository list 2>/dev/null | grep -E '\] +zGentoo( |$)' >/dev/null; then
        try "Enabling zGentoo overlay" eselect repository enable zGentoo
    else
        try "Adding zGentoo overlay (git)" \
            eselect repository add zGentoo git https://lab.simple-co.de/zappel/zGentoo.git
    fi
    try "Syncing zGentoo overlay" emerge --sync zGentoo
}

# install_rog_tools — Install asusctl and supergfxctl from zGentoo overlay
install_rog_tools() {
    if [[ "${ENABLE_ASUSCTL:-no}" != "yes" ]]; then
        return 0
    fi

    einfo "Installing ASUS ROG tools (asusctl, supergfxctl)..."

    # Accept ~amd64 keywords
    mkdir -p /etc/portage/package.accept_keywords
    {
        echo "sys-power/asusctl ~amd64"
        echo "sys-power/supergfxctl ~amd64"
    } > /etc/portage/package.accept_keywords/asusctl

    try "Installing asusctl + supergfxctl" \
        emerge --quiet --autounmask-write --autounmask-continue --autounmask-keep-keywords=n \
        sys-power/asusctl sys-power/supergfxctl

    # Enable systemd services (asusctl requires systemd)
    if [[ "${INIT_SYSTEM:-systemd}" == "systemd" ]]; then
        try "Enabling asusd" systemctl enable asusd
        try "Enabling supergfxd" systemctl enable supergfxd
    else
        ewarn "asusctl/supergfxctl require systemd — services not enabled"
    fi

    einfo "ASUS ROG tools installed"
}

# install_extra_packages — Install user-selected extra packages
install_extra_packages() {
    # Enable GURU repo if requested (before installing packages)
    setup_guru_repository

    # Install Hyprland ecosystem if requested
    install_hyprland_ecosystem

    # Install niri ecosystem if requested
    install_niri_ecosystem

    # Enable ROG overlay and install tools if requested
    setup_rog_overlay
    install_rog_tools

    # Enable Surface overlay and install tools if requested
    setup_surface_overlay
    install_surface_tools

    # Install peripheral tools if requested
    install_fingerprint_tools
    install_thunderbolt_tools
    install_sensor_tools
    install_wwan_tools

    if [[ -z "${EXTRA_PACKAGES:-}" ]]; then
        einfo "No extra packages to install"
        return 0
    fi

    # Package-specific USE flags
    local pkg
    for pkg in ${EXTRA_PACKAGES}; do
        case "${pkg}" in
            media-libs/libv4l)
                mkdir -p /etc/portage/package.use
                grep -qxF "media-libs/libv4l utils" /etc/portage/package.use/v4l 2>/dev/null || \
                    echo "media-libs/libv4l utils" >> /etc/portage/package.use/v4l
                ;;
        esac
    done

    einfo "Installing extra packages: ${EXTRA_PACKAGES}"
    for pkg in ${EXTRA_PACKAGES}; do
        # Validate package name (category/name format or simple name)
        if [[ ! "${pkg}" =~ ^[a-zA-Z0-9][a-zA-Z0-9_./-]*$ ]]; then
            ewarn "Skipping invalid package name: ${pkg}"
            continue
        fi
        try "Installing ${pkg}" emerge --quiet "${pkg}"
    done
}
