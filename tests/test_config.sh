#!/usr/bin/env bash
# tests/test_config.sh — Test config save/load round-trip
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Setup mock environment
export _GENTOO_INSTALLER=1
export LIB_DIR="${SCRIPT_DIR}/lib"
export DATA_DIR="${SCRIPT_DIR}/data"
export LOG_FILE="/tmp/gentoo-test-config.log"
: > "${LOG_FILE}"

source "${LIB_DIR}/constants.sh"
source "${LIB_DIR}/logging.sh"
source "${LIB_DIR}/config.sh"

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

echo "=== Test: Config Round-Trip ==="

# Set some config values
INIT_SYSTEM="systemd"
FILESYSTEM="btrfs"
HOSTNAME="test-host"
LOCALE="pl_PL.UTF-8"
BTRFS_SUBVOLUMES="@:/:@home:/home:@var-log:/var/log"
SWAP_TYPE="zram"
EXTRA_PACKAGES="app-editors/vim dev-vcs/git"
export INIT_SYSTEM FILESYSTEM HOSTNAME LOCALE BTRFS_SUBVOLUMES SWAP_TYPE EXTRA_PACKAGES

# Save
TMPFILE="/tmp/gentoo-test-config-$$.conf"
config_save "${TMPFILE}"

# Clear values
unset INIT_SYSTEM FILESYSTEM HOSTNAME LOCALE BTRFS_SUBVOLUMES SWAP_TYPE EXTRA_PACKAGES

# Load
config_load "${TMPFILE}"

# Verify
assert_eq "INIT_SYSTEM" "systemd" "${INIT_SYSTEM:-}"
assert_eq "FILESYSTEM" "btrfs" "${FILESYSTEM:-}"
assert_eq "HOSTNAME" "test-host" "${HOSTNAME:-}"
assert_eq "LOCALE" "pl_PL.UTF-8" "${LOCALE:-}"
assert_eq "BTRFS_SUBVOLUMES" "@:/:@home:/home:@var-log:/var/log" "${BTRFS_SUBVOLUMES:-}"
assert_eq "SWAP_TYPE" "zram" "${SWAP_TYPE:-}"
assert_eq "EXTRA_PACKAGES" "app-editors/vim dev-vcs/git" "${EXTRA_PACKAGES:-}"

# Test config_set / config_get
echo ""
echo "=== Test: config_set / config_get ==="
config_set "HOSTNAME" "new-host"
assert_eq "config_set HOSTNAME" "new-host" "$(config_get HOSTNAME)"

# Test special characters
config_set "EXTRA_PACKAGES" "pkg with spaces"
assert_eq "Spaces in value" "pkg with spaces" "$(config_get EXTRA_PACKAGES)"

config_set "BTRFS_SUBVOLUMES" '@:/:@home:/home'
assert_eq "Special chars (@/:)" "@:/:@home:/home" "$(config_get BTRFS_SUBVOLUMES)"

# Test round-trip with special characters
TMPFILE2="/tmp/gentoo-test-config-special-$$.conf"
config_save "${TMPFILE2}"
unset HOSTNAME EXTRA_PACKAGES BTRFS_SUBVOLUMES
config_load "${TMPFILE2}"
assert_eq "Round-trip HOSTNAME" "new-host" "${HOSTNAME:-}"
assert_eq "Round-trip EXTRA_PACKAGES" "pkg with spaces" "${EXTRA_PACKAGES:-}"
assert_eq "Round-trip BTRFS_SUBVOLUMES" "@:/:@home:/home" "${BTRFS_SUBVOLUMES:-}"

TMPFILE3="/tmp/gentoo-test-config-values-$$.conf"
# A preset can come from somebody else, and the installer runs as root (gentoo#27)
echo ""
echo "=== Test: values are read, never run ==="
RAN="/tmp/gentoo-test-config-ran-$$"
# _loads <line> — loaded? ran something? what are HOSTNAME and KEYMAP now?
_loads() {
    (
        rm -f "${RAN}"; HOSTNAME=before KEYMAP=de
        printf '%s\n' "KEYMAP='pl'" "$1" > "${TMPFILE3}"
        rc=0; config_load "${TMPFILE3}" >/dev/null 2>&1 || rc=$?
        echo "${rc} $([[ -e "${RAN}" ]] && echo RAN || echo quiet) ${HOSTNAME} ${KEYMAP}"
    )
}
for _line in "HOSTNAME=\"\$(touch ${RAN})\"" "HOSTNAME=\`touch ${RAN}\`" "HOSTNAME=\$(touch ${RAN})" "HOSTNAME=x; touch ${RAN}" \
             "HOSTNAME=x touch ${RAN}" "HOSTNAME=x#\$(touch ${RAN})" "HOSTNAME \$(touch ${RAN})='x'" "HOSTNAME='x'\$(touch ${RAN})" \
             "HOSTNAME=<(touch ${RAN})" "HOSTNAME=\$'x'\$(touch ${RAN})" "HOSTNAME=(\$(touch ${RAN}))" "HOSTNAME=x&touch ${RAN}" \
             "HOSTNAME=\"\${KEYMAP:=\$(touch ${RAN})}\"" "export HOSTNAME=\$(touch ${RAN})" "HOSTNAME='x" \
             "export  HOSTNAME=\$(touch ${RAN})" $'export\tHOSTNAME='"\$(touch ${RAN})" "HOSTNAME[\$(touch ${RAN})]=x" "HOSTNAME+=\$(touch ${RAN})" \
             "HOSTNAME='x'"$'\r'"#\$(touch ${RAN})" "HOSTNAME='x'"$'\v'"#;touch ${RAN}" "HOSTNAME='x'"$'\f'"#\$(touch ${RAN})" $'\r'"HOSTNAME=x"; do
    assert_eq "refused as a whole: $(printf '%q' "${_line//${RAN}/F}")" "1 quiet before de" "$(_loads "${_line}")"
done
# Plain text that becomes a command later on: bash works out numbers in [[ -le ]], and
# /etc/conf.d/* and /etc/default/grub are shell scripts of the installed system
for _line in "SWAP_SIZE_MIB='a[\$(touch ${RAN})]'" "SHRINK_NEW_SIZE_MIB='1+1'" "KEYMAP='\$(touch ${RAN})'" "TIMEZONE='\`touch ${RAN}\`'" \
             "USER_PASSWORD_HASH=\$'\$6\$a\$b\\nroot:\$6\$c\$d'" "ROOT_PASSWORD_HASH='a:b'" "SWAP_SIZE_MIB='08'" "SHRINK_NEW_SIZE_MIB='04000'" \
             "UMPC_PANEL_ORIENTATION='right_side_up init=/bin/sh'" "KEYMAP=\$'\\x24(touch ${RAN})'" \
             "UMPC_VIDEO_CONNECTOR='x\";touch ${RAN};\"'" "LOCALE=\$'C\\ntouch ${RAN}'"; do
    assert_eq "refused, though it is only text: $(printf '%q' "${_line//${RAN}/F}")" "1 quiet before de" "$(_loads "${_line}")"
done
assert_eq "a hash keeps its dollars" '$6$a$b' "$(printf '%s\n' "ROOT_PASSWORD_HASH='\$6\$a\$b'" > "${TMPFILE3}"; config_load "${TMPFILE3}" >/dev/null 2>&1; echo "${ROOT_PASSWORD_HASH}")"
assert_eq "an unknown name is skipped" "0 quiet before pl" "$(_loads "NOBODY=\$(touch ${RAN})")"
assert_eq "a file from Windows loads without the CR" "0 quiet nuc pl" "$(_loads "HOSTNAME='nuc'"$'\r')"
assert_eq "the name of a device can be anything" "\$(touch x) \`y\`" "$(printf '%s\n' "DGPU_DEVICE_NAME='\$(touch x) \`y\`'" > "${TMPFILE3}"; config_load "${TMPFILE3}" >/dev/null 2>&1; echo "${DGPU_DEVICE_NAME}")"
assert_eq "double quotes, spaces at the end, a comment" "0 quiet a b pl" "$(_loads 'HOSTNAME="a b"   # mine: $(no)')"
assert_eq "a plain word" "0 quiet nuc-1 pl" "$(_loads 'HOSTNAME=nuc-1')"
assert_eq "an empty value" "0 quiet  pl" "$(_loads 'HOSTNAME=')"
assert_eq "export in front" "0 quiet nuc pl" "$(_loads $'export \t HOSTNAME=\'nuc\'')"
assert_eq "the last line without its end" "0 last" "$(printf "KEYMAP='pl'\nHOSTNAME='last'" > "${TMPFILE3}"; HOSTNAME=x; config_load "${TMPFILE3}" >/dev/null 2>&1; echo "$? ${HOSTNAME}")"
# Whatever config_save writes has to come back
for _value in "it's" 'a"b' 'back\slash' $'two\nlines\ttab' $'\e[2J' 'żółć $HOME `x`' "'" "\\'" ' '; do
    DGPU_DEVICE_NAME="${_value}"; config_save "${TMPFILE3}" >/dev/null 2>&1; DGPU_DEVICE_NAME=""
    _rc=0; config_load "${TMPFILE3}" >/dev/null 2>&1 || _rc=$?
    assert_eq "round trip: ${_value@Q}" "0 ${_value@Q}" "${_rc} ${DGPU_DEVICE_NAME@Q}"
    assert_eq "…also in the C locale" "0 ${_value@Q}" "$(export LC_ALL=C; DGPU_DEVICE_NAME=""; _rc=0; config_load "${TMPFILE3}" >/dev/null 2>&1 || _rc=$?; unset LC_ALL; echo "${_rc} ${DGPU_DEVICE_NAME@Q}")"
done
rm -f "${RAN}"

echo ""
echo "=== Test: the installer itself, from the command line ==="
# _install <options> — exit code, did anything run, is the reason on the screen
_install() {
    local rc=0 out
    rm -f "${RAN}"
    out=$(CONFIG_FILE="${TMPFILE3}" LOG_FILE="${LOG_FILE}.install" timeout 60 bash "${SCRIPT_DIR}/install.sh" --dry-run --non-interactive "$@" 2>&1 </dev/null) || rc=$?
    echo "${rc} $([[ -e "${RAN}" ]] && echo RAN || echo quiet) $(grep -c 'the value of HOSTNAME is not plain text' <<< "${out}")"
}
printf '%s\n' "TARGET_DISK='/dev/zz-nonexistent-test'" "HOSTNAME=x\$(touch ${RAN})" > "${TMPFILE3}"
assert_eq "--install without --config: the file with the usual name in /tmp" "1 quiet 1" "$(_install --install)"
assert_eq "--install --config" "1 quiet 1" "$(_install --install --config "${TMPFILE3}")"
rm -f "${LOG_FILE}.install"

echo ""
echo "=== Test: whose file it is: the one of a fixed name in /tmp can be anybody's ==="
T=$(mktemp -d); F="${T}/preset.conf"
# ls that gives the file to another user, as only root could
mkdir -p "${T}/owner"
printf '#!/bin/sh\nPATH="${PATH#*:}" ls "$@" | awk -v o="${OWNER}" -v m="${MODE:-}" '\''{ if (o != "") $3 = o; if (m != "") $1 = m; print }'\''\n' > "${T}/owner/ls"; chmod +x "${T}/owner/ls"
# _ours <owner> <who runs it> [who has asked for sudo] — yes or no
_ours() {
    ( export PATH="${T}/owner:${PATH}" OWNER="$1" MODE="${MODE:-}"; unset SUDO_UID DOAS_USER
      if [[ -n "${3:-}" ]]; then SUDO_UID="$3"; fi
      if [[ -n "${DOAS:-}" ]]; then DOAS_USER="${DOAS}"; fi
      id() { echo 1234; }
      eval "$(declare -f config_is_ours | sed "s/\${EUID}/$2/g")"
      if config_is_ours "${F}"; then echo yes; else echo no; fi )
}
echo "HOSTNAME='box'" > "${F}"; chmod 600 "${F}"
assert_eq "root's" "yes" "$(_ours 0 0)"
assert_eq "of the one who has asked for sudo" "yes" "$(_ours 1000 0 1000)"
assert_eq "…or for doas" "yes" "$(DOAS=jan _ours 1234 0)"
assert_eq "of somebody else" "no no" "$(_ours 1001 0 1000) $(DOAS=jan _ours 1001 0)"
assert_eq "root by su: nobody has said who asked" "no" "$(_ours 1000 0)"
assert_eq "without root: one's own, and no word of sudo counts" "yes no" "$(_ours 1000 1000) $(_ours 1001 1000 1001)"
assert_eq "others can write to it" "no no" "$(MODE=-rw-rw---- _ours 0 0) $(MODE=-rw-----w- _ours 0 0)"
assert_eq "a link leads anywhere" "no" "$(ln -s "${F}" "${T}/link"; F="${T}/link"; _ours 0 0)"
# _whose <owner> <options> — was it stopped for its owner, was the file read
_whose() {
    local out
    out=$(PATH="${T}/owner:${PATH}" OWNER="$1" CONFIG_FILE="${T}/config.conf" LOG_FILE="${T}/log" timeout 60 \
        bash "${SCRIPT_DIR}/install.sh" --install --dry-run --non-interactive "${@:2}" 2>&1 </dev/null) || true
    echo "$(grep -c 'was not written by root or by you' <<< "${out}") $(grep -c 'Unknown variable at line 2: NOBODY' <<< "${out}")"
}
# The third line stops the run right after the file has been read
printf '%s\n' "TARGET_DISK='/dev/zz-nonexistent-test'" "NOBODY='x'" "HOSTNAME=\$(false)" > "${T}/config.conf"; chmod 600 "${T}/config.conf"
assert_eq "--install stops at somebody else's, before it is read" "1 0" "$(_whose 4321)"
assert_eq "…reads one's own" "0 1" "$(_whose "")"
assert_eq "…and one that is named, whoever wrote it" "0 1" "$(_whose 4321 --config "${T}/config.conf")"
# Somebody could put it there between the check and the reading
assert_eq "one that is not there: stopped by the check, not by the reading" "Configuration file not found" \
    "$( ( CONFIG_FILE="${T}/none"; require_own_config; echo "went on" ) 2>&1 | grep -o 'Configuration file not found\|went on')"
rm -rf "${T}"

echo ""
echo "=== Test: what the wizard saves can be loaded ==="
# whiptail puts the chosen items in quotes, and no value with them is taken
source "${LIB_DIR}/utils.sh"
source "${LIB_DIR}/dialog.sh"
WT=$(mktemp -d); printf '#!/bin/sh\nprintf %%s "\\"firefox\\" \\"kate\\"" >&2\n' > "${WT}/whiptail"; chmod +x "${WT}/whiptail"
assert_eq "a list from whiptail comes without quotes" "firefox kate" "$(DIALOG_CMD="${WT}/whiptail"; dialog_checklist "Apps" firefox "Web" on kate "Text" on 2>/dev/null || true)"
rm -rf "${WT}"

# Cleanup
rm -f "${TMPFILE}" "${TMPFILE2}" "${TMPFILE3}" "${LOG_FILE}"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"

[[ ${FAIL} -eq 0 ]] && exit 0 || exit 1
