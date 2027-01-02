#!/usr/bin/env bash
# tests/e2e/check.sh — is the system the installer has made what the preset asked for?
#
# full.sh runs it as root IN that system, with the settings of the preset in front of it.
# Changes nothing but a file of its own in /run and, for a moment, one in /var/log.
# Every line is PASS, FAIL or a fact; the last one is RESULT, and the exit code says the same.
set -uo pipefail
export LC_ALL=C.UTF-8 PAGER=cat SYSTEMD_PAGER=

passed=0 failed=0
pass() { echo "PASS: $1"; passed=$(( passed + 1 )); }
bad() { echo "FAIL: $1"; failed=$(( failed + 1 )); }
# same <what> <expected> <is>
same() { if [[ "$2" == "$3" ]]; then pass "$1 ($3)"; else bad "$1: expected '$2', is '$3'"; fi; }
# empty <what> <is> — nothing may be there
empty() { if [[ -z "$2" ]]; then pass "$1"; else bad "$1: $(tr '\n' ' ' <<< "$2" | cut -c1-300)"; fi; }
# works <what> <command...>
works() { local what="$1" said; shift; if said=$("$@" 2>&1); then pass "${what}"; else bad "${what}: $(tail -n 2 <<< "${said}" | tr '\n' ' ' | cut -c1-300)"; fi; }
# soon <seconds> <command...> — true as soon as the command is
soon() { local end=$(( SECONDS + $1 )); shift; until "$@" >/dev/null 2>&1; do (( SECONDS < end )) || return 1; sleep 2; done; }

if [[ -z "${INIT_SYSTEM:-}" || -z "${FILESYSTEM:-}" || -z "${KERNEL_TYPE:-}" ]]; then
    echo "RESULT: no settings in front of this script"; exit 2
fi
systemd() { [[ "${INIT_SYSTEM}" == systemd ]]; }
installed() { compgen -G "/var/db/pkg/$1-[0-9]*" >/dev/null; }

root=$(findmnt -nvo SOURCE /) esp=$(findmnt -nvo SOURCE /efi)
root_uuid=$(blkid -s UUID -o value "${root}")
# full.sh compares them with what was there before --resume
echo "UUIDS $(blkid -s UUID -o value "${esp}" "${root}" | tr '\n' ' ')"

# --- services ---
if systemd; then
    same "init" systemd "$(cat /proc/1/comm)"
    soon 120 sh -c '! systemctl list-jobs --no-legend | grep -q .'
    same "state of the system" running "$(systemctl is-system-running)"
    empty "no failed unit" "$(systemctl --failed --no-legend)"
    on() { systemctl is-active --quiet "$1"; }
else
    same "init" init "$(cat /proc/1/comm)"
    works "OpenRC is at work" test -d /run/openrc/started
    soon 60 sh -c '! rc-status -f ini default boot sysinit | grep -q "= *starting"'
    empty "every service of sysinit, boot and default has started" \
        "$(rc-status -f ini sysinit boot default | awk -F ' *= *' 'NF == 2 && $2 !~ /^started/ { print $1 "=" $2 }')"
    empty "no crashed service" "$(rc-status --crashed 2>/dev/null | grep -v '^ *$')"
    on() { rc-service "$1" status >/dev/null 2>&1; }
fi
for name in NetworkManager sshd; do works "${name} runs" on "${name}"; done
works "somebody can log in at the console" pgrep -t tty1 getty
# A getty runs just as well where nothing is drawn: with UEFI there is no VGA text
works "and it can be seen" sh -c 'for c in /sys/class/vtconsole/*; do [ "$(cat "$c/bind")" = 1 ] && ! grep -q dummy "$c/name" && exit 0; done; cat /sys/class/vtconsole/*/name; exit 1'

# --- network and clock ---
works "address" soon 60 sh -c 'ip -4 -br address | grep -v ^lo | grep -q "[0-9]\."'
works "names" soon 60 getent hosts distfiles.gentoo.org
works "HTTPS" sh -c 'curl -fsS -o /dev/null --max-time 30 https://distfiles.gentoo.org/ || wget -q --spider --timeout=30 https://distfiles.gentoo.org/'
if systemd; then
    works "the clock is kept right" soon 90 sh -c '[ "$(timedatectl show -p NTPSynchronized --value)" = yes ]'
else
    works "chronyd runs" on chronyd
    works "the clock is kept right" soon 90 sh -c 'chronyc -n tracking | grep -q "Leap status.*Normal"'
fi
if [[ -n "${HOST_TIME:-}" ]]; then
    off=$(( $(date +%s) - SECONDS - HOST_TIME ))
    works "the clock is right (${off} s)" test "${off#-}" -le 5
fi

# --- settings ---
same "name of the computer" "${HOSTNAME_WANTED:-}" "$(uname -n)"
same "time zone" "/usr/share/zoneinfo/${TIMEZONE}" "$(readlink -f /etc/localtime)"
works "the locale is there" sh -c "locale -a | grep -qix '$(sed 's/UTF-8/utf8/' <<< "${LOCALE}")'"
# As after a login, not what this script has set
# shellcheck disable=SC2016  # expanded by that shell
same "language of ${USERNAME}" "${LOCALE/UTF-8/utf8}" "$(env -i TERM=linux su - "${USERNAME}" -c 'echo "${LC_ALL:-${LANG}}"' 2>/dev/null | tail -n 1 | sed 's/UTF-8/utf8/')"
if systemd; then
    same "keymap" "KEYMAP=${KEYMAP}" "$(grep ^KEYMAP= /etc/vconsole.conf)"
    same "it was loaded" success "$(systemctl show -p Result --value systemd-vconsole-setup)"
else
    same "keymap" "keymap=\"${KEYMAP}\"" "$(grep ^keymap= /etc/conf.d/keymaps)"
    works "it was loaded" on keymaps
fi
if [[ "${KEYMAP}" == pl ]]; then
    works "the console has Polish letters" sh -c 'dumpkeys -C /dev/tty1 | grep -qiE "aogonek|U\+0105"'
fi

# --- disks ---
same "file system of the root" "${FILESYSTEM}" "$(findmnt -no FSTYPE /)"
works "the root is writable" sh -c 'findmnt -no OPTIONS / | grep -q "^rw"'
same "the root in fstab" "UUID=${root_uuid}" "$(findmnt -s -no SOURCE /)"
same "ESP" vfat "$(findmnt -no FSTYPE /efi)"
same "/tmp" tmpfs "$(findmnt -no FSTYPE /tmp)"
missing=""
while read -r target; do
    if [[ "${target}" == /* ]] && ! mountpoint -q "${target}"; then missing+="${target} "; fi
done < <(findmnt -s -rno TARGET)
empty "everything in fstab is mounted" "${missing}"
works "fstab makes sense" findmnt --verify
if [[ "${SWAP_TYPE:-}" == zram ]]; then
    same "swap" "/dev/zram0" "$(swapon --show=NAME --noheadings | tr '\n' ' ' | sed 's/ $//')"
    half=$(awk '/^MemTotal:/ { half = int($2 / 2048); print (half > 8192 ? 8192 : half) }' /proc/meminfo)
    size=$(( $(swapon --show=SIZE --bytes --noheadings | head -n 1) / 1048576 ))
    works "half of the memory (${size} of ${half} MiB)" test "$(( size > half ? size - half : half - size ))" -le 16
fi
if systemd; then works "weekly TRIM" systemctl is-enabled fstrim.timer
else works "weekly TRIM" sh -c 'test -x /etc/cron.weekly/fstrim && rc-service cronie status'; fi

# --- kernel and boot ---
kernel=$(uname -r) cmdline=$(cat /proc/cmdline)
echo "kernel: ${kernel} | ${cmdline}"
case "${KERNEL_TYPE}" in
    dist-kernel) works "ready-made kernel" grep -q -- '-gentoo-dist' <<< "${kernel}" ;;
    genkernel)   works "kernel of genkernel" grep -q -- '-gentoo.*-custom' <<< "${kernel}" ;;
esac
works "its modules" test -s "/lib/modules/${kernel}/modules.dep"
works "a module can be loaded" sh -c 'modprobe loop && grep -q . /proc/modules'
same "it is told the root" "root=UUID=${root_uuid}" "$(grep -oE '(^| )root=[^ ]+' <<< "${cmdline}" | tr -d ' ' | tail -n 1)"
if [[ "${FILESYSTEM}" == btrfs ]]; then
    same "the subvolume, once" "rootflags=subvol=@" "$(grep -oE 'rootflags=[^ ]+' <<< "${cmdline}" | tr '\n' ' ' | sed 's/ $//')"
fi
# Without a swap partition only systemd knows where its session is (CLAUDE.md, hibernation)
if systemd && [[ "${KERNEL_TYPE}" == dist-kernel ]]; then wanted=""; else wanted=noresume; fi
same "where a hibernated session is looked for" "${wanted}" "$(grep -oE '(no)?resume(=[^ ]+)?' <<< "${cmdline}" | tr '\n' ' ' | sed 's/ $//')"
current=$(efibootmgr -v | sed -n 's/^BootCurrent: *//p')
works "started by our own boot entry" sh -c "efibootmgr -v | grep '^Boot${current}\*' | grep -iF '$(blkid -s PARTUUID -o value "${esp}")' | grep -iqF '\\gentoo\\grubx64.efi'"
empty "no errors of the file system" "$(dmesg | grep -E '(EXT4|XFS|BTRFS)[^:]*:? .*(error|corrupt|warning)' | head -n 3)"

# --- accounts ---
for group in wheel audio video; do works "${USERNAME} is in ${group}" sh -c "id -nG '${USERNAME}' | grep -qw ${group}"; done
works "sudo" sh -c "visudo -cq && sudo -l -U '${USERNAME}' | grep -q '(ALL'"
# 755 is what Gentoo gives (UMASK in login.defs), 700 what the installer gives after a power cut
works "home of ${USERNAME}: nobody else writes there" test -n "$(find "/home/${USERNAME}" -maxdepth 0 -user "${USERNAME}" ! -perm /go=w)"
hashes=$(cut -d: -f2 /etc/shadow | grep '^\$')
same "accounts with a password" 2 "$(grep -c . <<< "${hashes}")"
same "who can read them" "root" "$(stat -c '%U' /etc/shadow)$(find /etc/shadow -perm /o=r)"
empty "nothing left of useradd" "$(find /etc -maxdepth 1 -regextype egrep -regex '.*/\.?(passwd|shadow|group|gshadow|subuid|subgid)(\.cio.*|\+|\.[0-9].*|\.lock)')"
# That it finds them at all is shown by one put there
{ echo "${hashes}"; echo "PASSWORD_HASH='"; } > /run/hashes
cp /etc/shadow /var/log/check-control
where=$(grep -rlaF -f /run/hashes /etc /var /home /root /boot /efi /opt /srv 2>/dev/null | sort)
rm -f /var/log/check-control
works "a hash would be found" grep -qx /var/log/check-control <<< "${where}"
empty "hashes are only in /etc/shadow" "$(grep -vxE '/var/log/check-control|/etc/shadow-?' <<< "${where}")"
if systemd; then empty "and not in the journal" "$(journalctl -a --no-pager 2>/dev/null | grep -F -f /run/hashes | head -n 1 | cut -c1-80)"; fi
rm -f /run/hashes

# --- desktop ---
case "${DESKTOP_TYPE:-none}" in
    plasma) manager=sddm greeter='sddm-greeter.*' ;;
    gnome)  manager=gdm greeter='gnome-shell' ;;
    *)      manager="" ;;
esac
if [[ -n "${manager}" ]]; then
    works "display manager" on display-manager
    works "${manager} runs" pgrep -x "${manager}"
    works "login screen" soon 90 pgrep -f "${greeter}"
    systemd || works "elogind" on elogind
    # The names of the console and of X differ, those of most countries do not
    works "keyboard of the login screen" grep -q "XkbLayout" /etc/X11/xorg.conf.d/00-keyboard.conf
    if [[ "${KEYMAP}" == pl ]]; then works "it is the Polish one" grep -q 'XkbLayout" "pl"' /etc/X11/xorg.conf.d/00-keyboard.conf; fi
fi
echo "config files that wait for etc-update: $(find /etc -name '._cfg*' | tr '\n' ' ')"

# --- what was installed ---
empty "no step was skipped" "$(cat /var/log/gentoo-installer-skipped.log 2>/dev/null)"
empty "nothing left of the installation" "$(ls -d /build-swap /tmp/gentoo-installer /tmp/*gum* /tmp/genkernel* 2>/dev/null)"
empty "no half-merged package" "$(ls -d /var/db/pkg/*/-MERGING-* 2>/dev/null)"
python3 - > /run/files <<'P'
import glob, hashlib, re
wrong, n = [], 0
for contents in glob.glob('/var/db/pkg/*/*/CONTENTS'):
    package = '/'.join(contents.split('/')[4:6])
    for line in open(contents, errors='surrogateescape'):
        if not line.startswith('obj '):
            continue
        path, md5, _ = line[4:].rstrip('\n').rsplit(' ', 2)
        # Those in /etc are for changing. An empty one is a placeholder, which the package
        # fills or removes itself afterwards (loaders.cache, the initrd of a ready-made kernel)
        # In the Makefile of the kernel the installer writes the name of its build
        if path.startswith('/etc/') or md5 == hashlib.md5(b'').hexdigest() or re.fullmatch('/usr/src/linux-[^/]+/Makefile', path):
            continue
        n += 1
        try:
            with open(path, 'rb') as f:
                if hashlib.md5(f.read()).hexdigest() == md5:
                    continue
            wrong.append('%s: %s' % (package, path))
        except OSError as e:
            wrong.append('%s: %s %s' % (package, path, e.strerror))
print(n)
print('\n'.join(sorted(wrong)[:20]))
P
echo "packages: $(ls -d /var/db/pkg/*/*/ | wc -l), files: $(head -n 1 /run/files)"
works "files were compared" test "$(head -n 1 /run/files)" -gt 10000
empty "every file is as its package has brought it" "$(tail -n +2 /run/files)"
rm -f /run/files
works "portage finds no conflict in @world" timeout 300 emerge --pretend --quiet --update --deep --changed-use @world
empty "nothing to rebuild for a library" "$(timeout 120 emerge --pretend --quiet @preserved-rebuild 2>/dev/null | grep '^\[')"

echo "RESULT: ${passed} passed, ${failed} failed"
[[ ${failed} -eq 0 ]]
