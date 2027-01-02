#!/usr/bin/env bash
# tests/e2e/vm.sh — virtual machine with one or more disks for whole installations
#
#   vm.sh setup                    minimal install ISO (SHA-512 checked), its kernel, an SSH key
#   vm.sh new <disk> <GB>          (re)create an empty disk; the firmware forgets its settings
#   vm.sh live <disk>...           start the ISO; the first disk is /dev/vda,
#                                  the second /dev/vdb — swap them to change names
#   vm.sh disk <disk>...           cold start from the first disk that has a system
#   vm.sh ssh|tty [command]        root in the machine
#   vm.sh upload                   copy the installer ($INSTALLER_DIR, by default the one
#                                  this file belongs to) to /root/gentoo in the machine
#   vm.sh keep <name> <disk>...    what a power cut right now would leave: the disks and the
#                                  settings of the firmware. The machine goes on
#   vm.sh back <name> <disk>...    put that on the disks
#   vm.sh same <name> <disk>       is the disk still what was kept under that name?
#   vm.sh shot <file.png>          picture of its screen
#   vm.sh type <text>              on its keyboard, \n is Enter
#   vm.sh stop                     pull the plug (no shutdown in the guest)
#   vm.sh image                    once, on a host without systemd: Docker image with QEMU
#
# Everything lives in $VM_DIR (disks are files) and listens on 127.0.0.1 only.
# Partitioning always happens inside the machine, never on the host's disks. QEMU
# runs as a systemd user unit, or in a Docker container where there is no systemd.
# Based on tests/e2e/vm.sh of the installer of Void.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM_DIR="${VM_DIR:-${HOME}/vm/gentoo}"
NAME="${VM_NAME:-vm-gentoo}"
IMAGE="void-e2e-qemu"        # the same as for Void, there is only QEMU in it
SSH_PORT="${SSH_PORT:-2264}"
CPUS=4
GUEST_MEM="5G"
# The host does other work too: a hard limit on the whole QEMU process
LIMITS=(-p MemoryMax=6G -p MemorySwapMax=0 -p "CPUQuota=$(( CPUS * 100 ))%" -p CPUWeight=20)
MAX_LOAD="${MAX_LOAD:-$(nproc)}"

BUILDS="https://distfiles.gentoo.org/releases/amd64/autobuilds"
SSH_BASE=(-p "${SSH_PORT}" -o ConnectTimeout=5 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
SSH_OPTS=("${SSH_BASE[@]}" -i "${VM_DIR}/id_vm" -o IdentitiesOnly=yes -o BatchMode=yes -o ServerAliveInterval=30)

die() { echo "vm.sh: $*" >&2; exit 1; }

first_of() { local f; for f in "$@"; do if [[ -e "${f}" ]]; then echo "${f}"; return 0; fi; done; die "none of: $*"; }
# In a container QEMU listens on all of ITS addresses; Docker publishes the port on
# 127.0.0.1 of the host only.
if command -v systemctl >/dev/null; then DOCKER=0 LISTEN=127.0.0.1; else DOCKER=1 LISTEN=""; fi
qemu() { command -v qemu-system-x86_64 || first_of /usr/libexec/qemu-kvm; }
ovmf() {
    if [[ ${DOCKER} -eq 1 ]]; then echo "/usr/share/edk2/ovmf/OVMF_$1.fd"; return; fi
    first_of "/usr/share/edk2/ovmf/OVMF_$1.fd" "/usr/share/OVMF/OVMF_$1.fd" "/usr/share/edk2/x64/OVMF_$1.4m.fd"
}
# The name goes into a path and into QEMU options, where a comma separates fields
named() { [[ "${1:-}" =~ ^[a-z0-9-]{1,24}$ ]] || die "a name is up to 24 of a-z 0-9 -"; }
disk() { named "${1:-}"; echo "${VM_DIR}/$1.qcow2"; }
# Only our own machine, by its name — never a match on "qemu"
running() {
    if [[ ${DOCKER} -eq 1 ]]; then [[ "$(docker inspect -f '{{.State.Running}}' "${NAME}" 2>/dev/null)" == true ]]
    else systemctl --user is-active --quiet "${NAME}.service"; fi
}
# tool <command...> — a QEMU tool from the host or from the image
tool() {
    if [[ ${DOCKER} -eq 0 ]]; then "$@"; return; fi
    docker run --rm --network none --user "$(id -u):$(id -g)" -v "${VM_DIR}:${VM_DIR}" -w "${VM_DIR}" "${IMAGE}" "$@"
}
image() {
    [[ ${DOCKER} -eq 1 ]] || die "there is systemd here, QEMU from a package is enough"
    docker build -q -t "${IMAGE}" - <<'IMAGE'
FROM docker.io/library/fedora:latest
RUN dnf -y install --setopt=install_weak_deps=False qemu-system-x86-core qemu-img edk2-ovmf && dnf clean all
IMAGE
}

setup() {
    local path sum kernel initrd label
    mkdir -p "${VM_DIR}"; cd "${VM_DIR}"
    if [[ ! -f live.iso ]]; then
        path=$(curl -fsSL "${BUILDS}/latest-install-amd64-minimal.txt" | awk '$1 ~ /\.iso$/ { print $1; exit }')
        # The file has the sums of more than one kind
        sum=$(curl -fsSL "${BUILDS}/${path}.DIGESTS" | awk -v f="${path##*/}" '/^# /{ h = ($2 == "SHA512") } h && $2 == f { print $1; exit }')
        [[ "${sum}" =~ ^[0-9a-f]{128}$ ]] || die "no checksum for '${path}'"
        curl -fsSL -C - --retry 3 -o "${path##*/}.part" "${BUILDS}/${path}"
        echo "${sum}  ${path##*/}.part" | sha512sum -c --quiet - || die "bad checksum of ${VM_DIR}/${path##*/}.part"
        mv "${path##*/}.part" live.iso
        echo "${path##*/}" > live.name
        rm -f cmdline
    fi
    if [[ ! -f cmdline ]]; then
        python3 -I "${HERE}/iso.py" live.iso /boot/grub/grub.cfg grub.cfg
        kernel=$(awk '$1 == "linux" { print $2; exit }' grub.cfg)
        initrd=$(awk '$1 == "initrd" { print $NF; exit }' grub.cfg)
        label=$(grep -oE 'CDLABEL=[^ ]+' grub.cfg | head -1)
        [[ -n "${kernel}" && -n "${initrd}" && -n "${label}" ]] || die "grub.cfg of the ISO is not what it used to be"
        python3 -I "${HERE}/iso.py" live.iso "${kernel//\/\///}" vmlinuz
        python3 -I "${HERE}/iso.py" live.iso "${initrd//\/\///}" initrd
        openssl rand -hex 8 > live.password
        # sshd with this password, and what the kernel says on the serial port
        echo "root=live:${label} rd.live.dir=/ rd.live.squashimg=image.squashfs cdroot dosshd passwd=$(cat live.password) console=tty0 console=ttyS0,115200" > cmdline
    fi
    [[ -f id_vm ]] || ssh-keygen -q -t ed25519 -N "" -C "${NAME}" -f id_vm
    echo "ready: ${VM_DIR}, $(cat live.name 2>/dev/null)"
}

start() {   # live|disk <disk>...
    local mode="$1"; shift
    if running; then die "already running (vm.sh stop)"; fi
    # In a container the group comes with --group-add
    [[ -w /dev/kvm || ( ${DOCKER} -eq 1 && -e /dev/kvm ) ]] || die "no access to /dev/kvm"
    [[ $# -gt 0 ]] || die "which disks?"
    if ! awk -v max="${MAX_LOAD}" '{ exit !($2 <= max) }' /proc/loadavg; then
        echo "vm.sh: the host is busy (load over ${MAX_LOAD}), not started" >&2; exit 4
    fi
    cd "${VM_DIR}"
    # Kept between starts, as in a real computer: the boot entry an installer has made
    # survives a power cut. A new disk means a new machine (vm.sh new).
    if [[ ! -f vars.fd ]]; then tool cat "$(ovmf VARS)" > vars.new; mv vars.new vars.fd; fi

    # shellcheck disable=SC2054  # commas belong to QEMU options
    local -a q=(
        -name "${NAME}" -machine q35,accel=kvm -cpu host -smp "${CPUS}" -m "${GUEST_MEM}"
        -drive "if=pflash,format=raw,readonly=on,file=$(ovmf CODE)"
        -drive "if=pflash,format=raw,file=${VM_DIR}/vars.fd"
        -device virtio-rng-pci -display none -vga std
        -netdev "user,id=n0,hostfwd=tcp:${LISTEN}:${SSH_PORT}-:22" -device virtio-net-pci,netdev=n0
        -chardev "socket,id=s0,path=${VM_DIR}/serial.sock,server=on,wait=off,logfile=${VM_DIR}/serial.log"
        -serial chardev:s0
        # The keyboard and the screen of the machine (screen.py)
        -qmp "unix:${VM_DIR}/qmp.sock,server=on,wait=off"
    )
    if [[ "${mode}" == live ]]; then
        q+=(-cdrom "${VM_DIR}/live.iso" -kernel "${VM_DIR}/vmlinuz" -initrd "${VM_DIR}/initrd" -append "$(cat cmdline)")
    fi
    local d file n=0
    for d in "$@"; do
        file=$(disk "${d}")
        [[ -f "${file}" ]] || die "no disk ${d} (vm.sh new ${d} <GB>)"
        q+=(-drive "file=${file},if=none,id=d${n},format=qcow2,discard=unmap"
            -device "virtio-blk-pci,drive=d${n},serial=TEST-${d:0:15}")
        n=$(( n + 1 ))
    done

    rm -f serial.sock serial.log qmp.sock
    if [[ ${DOCKER} -eq 1 ]]; then
        docker rm "${NAME}" >/dev/null 2>&1 || true
        # The guest pings to see whether there is a network; QEMU passes that on only
        # when its group may open a ping socket.
        docker run -d --init --name "${NAME}" -p "127.0.0.1:${SSH_PORT}:${SSH_PORT}" \
            --sysctl net.ipv4.ping_group_range="0 2147483647" --user "$(id -u):$(id -g)" \
            --group-add "$(stat -c %g /dev/kvm)" --device /dev/kvm --cpus "${CPUS}" --cpu-shares 200 \
            --memory 6g --memory-swap 6g -v "${VM_DIR}:${VM_DIR}" -w "${VM_DIR}" "${IMAGE}" qemu-system-x86_64 "${q[@]}" >/dev/null
    else
        systemctl --user reset-failed "${NAME}.service" 2>/dev/null || true
        systemd-run --user --quiet --collect --unit="${NAME}" "${LIMITS[@]}" -- "$(qemu)" "${q[@]}"
    fi
    sleep 2
    running || { if [[ ${DOCKER} -eq 1 ]]; then docker logs --tail 20 "${NAME}" >&2
                 else journalctl --user -u "${NAME}" -n 20 --no-pager >&2; fi; die "QEMU did not start"; }
    if [[ "${mode}" == disk ]]; then echo "cold start: $*"; return 0; fi

    # The ISO knows only its password: with that the key gets there, and from then on it is the key
    local key
    key=$(cat id_vm.pub)
    for n in $(seq 1 40); do
        # It may answer before the password of root has been set
        python3 -I "${HERE}/keys.py" -t 15 -k "[Pp]assword[^:]*:=$(cat live.password)\\r" -- \
            ssh -tt "${SSH_BASE[@]}" -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 root@127.0.0.1 \
            "umask 077; mkdir -p /root/.ssh; echo '${key}' > /root/.ssh/authorized_keys" >/dev/null 2>&1 || true
        if ssh "${SSH_OPTS[@]}" root@127.0.0.1 true 2>/dev/null; then echo "live: $*"; return 0; fi
        sleep 2
    done
    die "SSH does not answer"
}

stop() {
    local _
    if running; then
        if [[ ${DOCKER} -eq 1 ]]; then docker kill -s KILL "${NAME}" >/dev/null
        else systemctl --user kill -s KILL "${NAME}.service"; fi
    fi
    for _ in $(seq 1 20); do
        if ! running; then
            [[ ${DOCKER} -eq 0 ]] || docker rm "${NAME}" >/dev/null 2>&1 || true
            return 0
        fi
        sleep 0.5
    done
    die "still running"
}

upload() {
    tar -C "${INSTALLER_DIR:-${HERE}/../..}" -cf - install.sh configure.sh lib tui data hooks presets tests | \
        ssh "${SSH_OPTS[@]}" root@127.0.0.1 'rm -rf /root/gentoo && mkdir -p /root/gentoo && tar -C /root/gentoo --no-same-owner -xf -'
}

qmp() { VM_DIR="${VM_DIR}" python3 -I "${HERE}/screen.py" "$@"; }

# QEMU writes out everything it holds when it is stopped: what the files are then is what
# the disks of the machine have, no more and no less
keep() {
    local name="$1" d rc=0; shift
    named "${name}"
    running || die "not running"
    qmp raw stop
    for d in "$@"; do cp --reflink=auto "$(disk "${d}")" "${VM_DIR}/${name}.${d}.kept" || rc=1; done
    cp "${VM_DIR}/vars.fd" "${VM_DIR}/${name}.vars.kept" || rc=1
    qmp raw cont
    [[ ${rc} -eq 0 ]] || die "not everything was kept"
}

back() {
    local name="$1" d; shift
    named "${name}"
    if running; then die "already running (vm.sh stop)"; fi
    for d in "$@"; do cp --reflink=auto "${VM_DIR}/${name}.${d}.kept" "$(disk "${d}")"; done
    cp "${VM_DIR}/${name}.vars.kept" "${VM_DIR}/vars.fd"
}

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
cmd="${1:-}"
if [[ $# -gt 0 ]]; then shift; fi
case "${cmd}" in
    setup)  setup ;;
    image)  image ;;
    new)    f=$(disk "$1"); rm -f "${f}" "${VM_DIR}/vars.fd"; tool qemu-img create -q -f qcow2 "${f}" "${2:?GB}G" ;;
    live)   start live "$@" ;;
    disk)   start disk "$@" ;;
    ssh)    exec ssh "${SSH_OPTS[@]}" root@127.0.0.1 "$@" ;;
    tty)    exec ssh -tt "${SSH_OPTS[@]}" root@127.0.0.1 "$@" ;;
    upload) upload ;;
    keep)   keep "$@" ;;
    back)   back "$@" ;;
    same)   named "$1"; tool qemu-img compare -q "$(disk "$2")" "${VM_DIR}/$1.$2.kept" ;;
    shot)   qmp shot "$1" ;;
    type)   qmp type "$1" ;;
    running) running ;;
    stop)   stop ;;
    *)      sed -n '2,/^[^#]/{ s/^# \{0,1\}//p; }' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
esac
