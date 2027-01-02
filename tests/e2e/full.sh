#!/usr/bin/env bash
# tests/e2e/full.sh — whole installations in a virtual machine, looked at from inside (gentoo#6)
#
#   full.sh <preset> [--cut <regex>[@<seconds>]]... [--steps <step>,<step>...]
#
# From an empty disk: the official ISO, install.sh --install, a cold start from the disk,
# log in with the passwords, and check.sh as root in the new system. Next to the target
# there is a disk of somebody else, which has to be the same at the end.
#
#   <preset>   a file with the settings, or the name of one in tests/e2e/presets. The disk,
#              the passwords and their hashes are added here.
#   --cut      when this shows up in the output of the installer (and some seconds later),
#              keep what a power cut would leave. The installation goes on; afterwards each of
#              these is continued with --resume, with the disks swapped, started and checked.
#   --steps    only these, on what an earlier run has left: install, start, resume
#
# The machine is the one of vm.sh ($VM_DIR, $VM_NAME, $SSH_PORT), and $INSTALLER_DIR another
# copy of the repository, to try its installer with these scripts. Takes an hour without a
# desktop, and every step has its time limit. What it has seen stays in $VM_DIR.
set -Eeuo pipefail
shopt -s inherit_errexit

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export VM_DIR="${VM_DIR:-${HOME}/vm/gentoo}"
export INSTALLER_DIR="${INSTALLER_DIR:-${HERE}/../..}"
INSTALL_LIMIT="${INSTALL_LIMIT:-14400}"   # seconds; a desktop takes longer
DISK_GB="${DISK_GB:-40}"
WAIT_LIMIT="${WAIT_LIMIT:-3600}"          # for a host that is busy with something else
STUCK='retry . Retry|\(r\)etry'           # the menu after a command that has failed

usage() { sed -n '2,/^[^#]/{ s/^# \{0,1\}//p; }' "${BASH_SOURCE[0]}" >&2; exit 2; }

PRESET="" CUTS=() STEPS="install,start,resume"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --cut)   CUTS+=("${2:?}"); shift 2 ;;
        --steps) STEPS="${2:?}"; shift 2 ;;
        -*)      usage ;;
        *)       [[ -z "${PRESET}" ]] || usage; PRESET="$1"; shift ;;
    esac
done
[[ -n "${PRESET}" ]] || usage
if [[ ! -f "${PRESET}" ]]; then PRESET="${HERE}/presets/${PRESET%.conf}.conf"; fi
[[ -f "${PRESET}" ]] || { echo "no such preset: ${PRESET}" >&2; exit 2; }
RUN="$(basename "${PRESET}" .conf)"
OUT="${VM_DIR}/${RUN}"                    # every file of this run starts with this

STEP="nothing yet"
T0=${SECONDS}
say() { printf '%s  %s\n' "$(date +%T)" "$*" | tee -a "${OUT}.log"; }
step() { STEP="$*"; say "--- ${STEP}"; }
fail() {
    say "STOPPED at: ${STEP} — $*"
    if "${HERE}/vm.sh" running; then
        timeout 20 "${HERE}/vm.sh" shot "${RUN}.stopped.png" 2>/dev/null && say "screen: ${OUT}.stopped.png"
        say "the machine is left running (vm.sh ssh, vm.sh stop)"
    fi
    exit 1
}
trap 'fail "line ${LINENO}: ${BASH_COMMAND}"' ERR

vm() { "${HERE}/vm.sh" "$@"; }
guest() { timeout "$1" "${HERE}/vm.sh" ssh "${@:2}"; }

# power_on <live|disk> <disk>... — waits while the host is busy
power_on() {
    local rc start=${SECONDS}
    while true; do
        rc=0; timeout 300 "${HERE}/vm.sh" "$@" || rc=$?
        if [[ ${rc} -eq 0 ]]; then return 0; fi
        [[ ${rc} -eq 4 ]] || fail "vm.sh $* ended with ${rc}"
        (( SECONDS - start < WAIT_LIMIT )) || fail "the host was busy for ${WAIT_LIMIT} s"
        sleep 30
    done
}

# installer <name> <arguments of install.sh> — runs it and answers like a person. What a
# window asks is in the output, without escape sequences: ${OUT}.<name>.txt
installer() {
    local name="$1" args="$2" file="${OUT}.$1.txt" pid start=${SECONDS} seen=0 cut="" when=0 line i=0 rc=0
    local -a cuts=()
    if [[ "${name}" == install ]]; then cuts=("${CUTS[@]}"); rm -f "${VM_DIR}/${RUN}"-cut*.kept; fi
    : > "${file}"
    python3 -I "${HERE}/keys.py" -t "${INSTALL_LIMIT}" -u "${STUCK}" -r 2 \
        -k 'Type something=ERASE\r' -k 'Press any key=\r' -k 'Not Shut Down Properly=\e[A\r' -k '▸ Yes=\r' \
        -- "${HERE}/vm.sh" tty "TERM=linux bash /root/gentoo/install.sh ${args}" > "${file}" 2>&1 &
    pid=$!
    while kill -0 "${pid}" 2>/dev/null; do
        sleep 1
        while read -r line; do
            seen=$(( seen + 1 ))
            say "    $(( (SECONDS - start) / 60 )) min: ${line#*Checkpoint set: }"
        done < <(grep -aoE 'Checkpoint set: [a-z0-9_]+' "${file}" | tail -n "+$(( seen + 1 ))" || true)
        if [[ ${i} -lt ${#cuts[@]} ]]; then
            cut="${cuts[i]}"
            if [[ ${when} -eq 0 ]] && grep -aqE -- "${cut%@*}" "${file}"; then
                when=${SECONDS}
                if [[ "${cut}" =~ @([0-9]+)$ ]]; then when=$(( when + BASH_REMATCH[1] )); fi
            fi
            if [[ ${when} -gt 0 && ${SECONDS} -ge ${when} ]]; then
                i=$(( i + 1 )); when=0
                vm keep "${RUN}-cut${i}" target other
                say "    kept as after a power cut ${i}, at: $(tail -n 3 "${file}" | tr -s '\n' ' ' | cut -c1-120)"
            fi
        fi
    done
    wait "${pid}" || rc=$?
    grep -aE '\[(ERROR|FATAL)\]' "${file}" | sort -u | head -n 5 | cut -c1-200 | while read -r line; do say "    ${line}"; done || true
    [[ ${rc} -ne 124 ]] || fail "not finished in ${INSTALL_LIMIT} s"
    grep -aq 'successfully installed' "${file}" && grep -aq 'Rebooting' "${file}" || fail "the installer did not get to its end (${rc}), see ${file}"
    # Worth knowing also when the second try was good: with --non-interactive it was the end
    { grep -aoE '=== FAILED: .* ===' "${file}" || true; } | while read -r line; do say "    tried again: ${line//=/}"; done
    [[ ${i} -eq ${#cuts[@]} ]] || fail "never seen: ${cuts[i]}"
    say "    ${name}: $(( (SECONDS - start) / 60 )) min"
    sleep 5
    vm stop
}

# Which installer this is about
version() {
    git -C "${INSTALLER_DIR}" rev-parse --short HEAD
    git -C "${INSTALLER_DIR}" diff --quiet HEAD -- install.sh lib tui data || echo "with changes"
}

# The settings with what depends on this machine
config() {
    local password hash
    [[ -s "${VM_DIR}/password" ]] || openssl rand -hex 8 > "${VM_DIR}/password"
    password=$(cat "${VM_DIR}/password")
    hash=$(openssl passwd -6 -stdin <<< "${password}")
    grep -E '^[A-Z_]+=' "${PRESET}"
    printf "TARGET_DISK='/dev/vdb'\nROOT_PASSWORD_HASH='%s'\nUSER_PASSWORD_HASH='%s'\n" "${hash}" "${hash}"
}

do_install() {
    step "medium and empty disks"
    timeout 1800 "${HERE}/vm.sh" setup
    vm new other 1; vm new target "${DISK_GB}"
    step "start of the medium"
    power_on live other target
    guest 120 'set -e; printf "label: gpt\n,500M,L\n,,L\n" | sfdisk -q /dev/vda; udevadm settle; mkfs.ext4 -q -L data /dev/vda1
        mkdir -p /mnt/o; mount /dev/vda1 /mnt/o; head -c 200M /dev/urandom > /mnt/o/file; umount /mnt/o; sync'
    vm keep "${RUN}-before" other
    timeout 120 "${HERE}/vm.sh" upload
    config | guest 20 'umask 077; cat > /root/p.conf'
    step "installation (${RUN}, installer $(version))"
    installer install "--install --config /root/p.conf"
}

# login <limit> — the passwords work, for the user and for root. From then on it is the key
login() {
    local end=$(( SECONDS + $1 )) user password key said
    user=$(sed -n "s/^USERNAME='\(.*\)'/\1/p" "${PRESET}")
    password=$(cat "${VM_DIR}/password"); key=$(cat "${VM_DIR}/id_vm.pub")
    while true; do
        said=$(python3 -I "${HERE}/keys.py" -t 40 -k "[Pp]assword[^:]*:=${password}\\r" -k "[Hh]as[^:]*:=${password}\\r" -- \
            ssh -tt -p "${SSH_PORT:-2264}" -o ConnectTimeout=5 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
            -o LogLevel=ERROR -o PubkeyAuthentication=no "${user}@127.0.0.1" \
            "su root -c 'umask 077; mkdir -p /root/.ssh; echo ${key} > /root/.ssh/authorized_keys; echo root''-was-here'" 2>/dev/null) || true
        if [[ "${said}" == *root-was-here* ]]; then return 0; fi
        (( SECONDS < end )) || fail "nobody can log in"
        sleep 3
    done
}

# do_start <name> — cold start from the disk and a look from inside
do_start() {
    local name="$1" line _ rc=0
    step "cold start (${name})"
    power_on disk target other
    login 240
    step "the system from inside (${name})"
    { grep -E '^[A-Z_]+=' "${PRESET}" | sed 's/^HOSTNAME=/HOSTNAME_WANTED=/'; echo "HOST_TIME=$(date +%s)"; cat "${HERE}/check.sh"; } | guest 600 'cat > /run/check.sh; bash /run/check.sh' > "${OUT}.${name}.check.txt" 2>&1 || rc=$?
    grep -E '^(FAIL|RESULT)' "${OUT}.${name}.check.txt" | while read -r line; do say "    ${line}"; done || true
    timeout 20 "${HERE}/vm.sh" shot "${RUN}.${name}.png" || true
    [[ ${rc} -eq 0 ]] || fail "check.sh ended with ${rc}, see ${OUT}.${name}.check.txt"
    desktop "${name}"
    step "shutdown (${name})"
    guest 20 poweroff || true
    for _ in $(seq 1 90); do if ! vm running; then break; fi; sleep 1; done
    if vm running; then fail "it does not switch itself off"; fi
    vm same "${RUN}-before" other || fail "the disk of somebody else is not what it was"
    say "    the other disk is unchanged"
}

# desktop <name> — log in at the login screen, with the keyboard
desktop() {
    local name="$1" type user shell
    type=$(sed -n "s/^DESKTOP_TYPE='\(.*\)'/\1/p" "${PRESET}")
    user=$(sed -n "s/^USERNAME='\(.*\)'/\1/p" "${PRESET}")
    case "${type}" in plasma) shell=plasmashell ;; gnome) shell=gnome-shell ;; *) return 0 ;; esac
    step "login at the login screen (${name})"
    vm shot "${RUN}.${name}.login.png"
    vm type "$(cat "${VM_DIR}/password")\\n"
    # It draws without a graphics card, and the first start is the slow one
    guest 260 "for _ in \$(seq 1 120); do pgrep -u ${user} -x ${shell} >/dev/null && exit 0; sleep 2; done; exit 1" || fail "no ${shell} after the login, see ${OUT}.${name}.login.png"
    sleep 30
    vm shot "${RUN}.${name}.desktop.png"
    guest 20 "pgrep -u ${user} -x ${shell} >/dev/null && pgrep -u ${user} -x pipewire >/dev/null && pgrep -u ${user} -x wireplumber >/dev/null" || fail "${shell} or the sound did not stay, see ${OUT}.${name}.desktop.png"
    say "    ${shell} and the sound run: ${OUT}.${name}.desktop.png"
}

do_resume() {
    local file name ids now
    for file in "${VM_DIR}/${RUN}"-cut*.target.kept; do
        [[ -e "${file}" ]] || { say "no power cut was kept"; return 0; }
        name="${file##*/}"; name="${name%.target.kept}"
        step "--resume after ${name##*-} (installer $(version))"
        vm back "${name}" target other
        power_on live target other       # the other way round: now it is /dev/vda
        ids=$(guest 20 'blkid -s UUID -o value /dev/vda1 /dev/vda2' | tr '\n' ' ')
        timeout 120 "${HERE}/vm.sh" upload
        installer "${name##*-}" "--resume"
        do_start "${name##*-}"
        now=$(grep -m1 '^UUIDS ' "${OUT}.${name##*-}.check.txt")
        [[ "${now#UUIDS }" == "${ids}" ]] || fail "formatted again: it was ${ids}, it is ${now#UUIDS }"
        say "    the same file systems as before"
    done
}

# One function, so that bash has read all of it: the file may be changed while this runs
main() {
    mkdir -p "${VM_DIR}"
    say "##### ${RUN}"
    if [[ ",${STEPS}," == *,install,* ]]; then do_install; fi
    if [[ ",${STEPS}," == *,start,* ]]; then do_start installed; fi
    if [[ ",${STEPS}," == *,resume,* ]]; then do_resume; fi
    say "##### ${RUN}: everything passed in $(( (SECONDS - T0) / 60 )) min"
    exit 0
}
main
