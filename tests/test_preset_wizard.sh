#!/usr/bin/env bash
# tests/test_preset_wizard.sh — kreator po wczytaniu presetu (gentoo#23).
#
# Usterki widoczne dopiero przy klawiaturze. Ekrany i run_wizard są prawdziwe;
# zaślepione są tylko okna dialogowe i polecenia dyskowe. Wzorzec: void#35.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

export _GENTOO_INSTALLER=1
export SCRIPT_DIR
export LIB_DIR="${SCRIPT_DIR}/lib"
export TUI_DIR="${SCRIPT_DIR}/tui"
export DATA_DIR="${SCRIPT_DIR}/data"
export NON_INTERACTIVE=1
TEST_TMPDIR="$(mktemp -d)"
trap 'rm -rf "${TEST_TMPDIR}"' EXIT
export LOG_FILE="${TEST_TMPDIR}/test.log"
export SKIPPED_LOG="${TEST_TMPDIR}/skipped.log"
export CHECKPOINT_DIR="${TEST_TMPDIR}/checkpoints"
export DRY_RUN=1
: > "${LOG_FILE}"

source "${LIB_DIR}/constants.sh"
source "${LIB_DIR}/logging.sh"
source "${LIB_DIR}/utils.sh"
source "${LIB_DIR}/resume.sh"
source "${LIB_DIR}/dialog.sh"
source "${LIB_DIR}/config.sh"
source "${LIB_DIR}/disk.sh"
source "${LIB_DIR}/chroot.sh"
source "${LIB_DIR}/system.sh"
source "${LIB_DIR}/bootloader.sh"
source "${LIB_DIR}/kernel.sh"
source "${LIB_DIR}/preset.sh"
source "${TUI_DIR}/preset_load.sh"
source "${TUI_DIR}/preset_save.sh"
source "${TUI_DIR}/extra_packages.sh"
source "${TUI_DIR}/user_config.sh"

PASS=0
FAIL=0

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "${expected}" == "${actual}" ]]; then
        echo "  PASS: ${desc}"; (( PASS++ )) || true
    else
        echo "  FAIL: ${desc} — expected '${expected}', got '${actual}'"; (( FAIL++ )) || true
    fi
}

# ---------------------------------------------------------------------------
echo "=== Przeskok presetu: ekran haseł, gdy brakuje konta ==="

# _walk <"ekran=kod"...> — prawdziwy run_wizard na atrapach ekranów z listy
# z install.sh. Wypisuje ekrany odwiedzone po wyborze dysku.
_walk() {
    (
        local -a order
        read -ra order <<< "$(sed -n '/register_wizard_screens \\/,/screen_summary/p' \
            "${SCRIPT_DIR}/install.sh" | tr -d '\\' | tr '\n' ' ' | sed 's/register_wizard_screens//')"
        declare -A RC=()
        local pair s
        for pair in "$@"; do RC["${pair%=*}"]="${pair#*=}"; done
        _visit() {
            VISITED+=("${1#screen_}")
            # Kod jednorazowy: drugi raz ten sam ekran idzie dalej.
            local rc="${RC[$1]:-0}"
            RC["$1"]=0
            return "${rc}"
        }
        VISITED=()
        for s in "${order[@]}"; do eval "${s}() { _visit ${s}; }"; done
        register_wizard_screens "${order[@]}"
        run_wizard >/dev/null 2>&1
        local out="${VISITED[*]}"
        echo "${out#*disk_select}"
    )
}

export _PRESET_SKIP_TO_USER=1
export USERNAME="maciej" ROOT_PASSWORD_HASH='$6$a$b' USER_PASSWORD_HASH='$6$c$d'
assert_eq "komplet w presecie: prosto na podsumowanie" " summary" "$(_walk)"

for _missing in USERNAME ROOT_PASSWORD_HASH USER_PASSWORD_HASH; do
    assert_eq "brak ${_missing}: konto, potem podsumowanie" " user_config summary" \
        "$(unset "${_missing}"; _walk)"
done

assert_eq "Wstecz z ekranu konta: dalej już przegląd, bez przeskoku" \
    " user_config desktop_config user_config extra_packages preset_save summary" \
    "$(unset USERNAME; _walk screen_user_config=1)"

# Droga wstecz nie może zależeć od Esc na ekranie zapisu presetu: whiptail go
# nie obsługuje, a "No" prowadziło z powrotem na te same błędy.
assert_eq "Wstecz z podsumowania omija zapis presetu" \
    " summary extra_packages preset_save summary" "$(_walk screen_summary=1)"

dialog_menu() { echo "skip"; }
_PRESET_SKIP_TO_USER=1
screen_preset_load >/dev/null 2>&1 || true
assert_eq "nowa konfiguracja kasuje wcześniejszą zgodę na przeskok" "0" "${_PRESET_SKIP_TO_USER:-0}"
unset -f dialog_menu
unset _PRESET_SKIP_TO_USER

# ---------------------------------------------------------------------------
echo "=== Zapis presetu: Esc cofa, No idzie dalej ==="

dialog_msgbox() { :; }
preset_export() { EXPORTED+=("[$*]"); }

# _save <kod dialog_yesno> <kod inputbox> <ścieżka> [odpowiedź o hasłach] — kod ekranu
# i zapisane pliki. Bez odpowiedzi o hasłach: sam Enter, czyli to, na czym stoi kursor.
_save() {
    local yn="$1" in_rc="$2" path="$3" pw="${4:-}" rc=0
    local ROOT_PASSWORD_HASH="${ROOT_HASH-hash}" USER_PASSWORD_HASH="${USER_HASH-hash}"
    EXPORTED=()
    dialog_yesno() {
        if [[ "$1" != *Password* ]]; then return "${yn}"; fi
        if [[ -n "${pw}" ]]; then return "${pw}"; fi
        [[ "${3:-}" != "defaultno" ]]
    }
    dialog_inputbox() { [[ "${in_rc}" -eq 0 ]] || return "${in_rc}"; echo "${path}"; }
    screen_preset_save >/dev/null 2>&1 || rc=$?
    echo "${rc}:${EXPORTED[*]:-}"
}
assert_eq "No: dalej, bez zapisu"            "${TUI_NEXT}:"          "$(_save 1 0 /x)"
assert_eq "Esc w gumie (128): wstecz"        "${TUI_BACK}:"          "$(_save 128 0 /x)"
assert_eq "Esc w dialogu (255): wstecz"      "${TUI_BACK}:"          "$(_save 255 0 /x)"
assert_eq "Esc w polu ścieżki: wstecz"       "${TUI_BACK}:"          "$(_save 0 1 /x)"
assert_eq "pusta ścieżka: dalej, bez zapisu" "${TUI_NEXT}:"          "$(_save 0 0 "")"
assert_eq "Yes i ścieżka: zapis i dalej, po samym Enter bez haseł" "${TUI_NEXT}:[/x.conf]" "$(_save 0 0 /x.conf)"
assert_eq 'hasła w presecie dopiero po „Yes”'   "${TUI_NEXT}:[/x.conf with-passwords]" "$(_save 0 0 /x.conf 0)"
assert_eq "Esc w pytaniu o hasła (128): wstecz, bez zapisu" "${TUI_BACK}:" "$(_save 0 0 /x.conf 128)"
assert_eq "…także w dialog/whiptail (255)"      "${TUI_BACK}:"       "$(_save 0 0 /x.conf 255)"
assert_eq "jedno z dwóch haseł: też pyta" "${TUI_BACK}:" "$(ROOT_HASH="" _save 0 0 /x.conf 128)"
assert_eq "bez haseł w tej sesji nie ma o co pytać" "${TUI_NEXT}:[/x.conf]" "$(ROOT_HASH="" USER_HASH="" _save 0 0 /x.conf 0)"
assert_eq "okno po zapisie mówi, czy hasła są w pliku" "bez, z" "$(
    dialog_msgbox() { case "$2" in *"Passwords are not in it"*) echo -n bez ;; *) echo -n z ;; esac >&3; }
    { _save 0 0 /x.conf >/dev/null; echo -n ", " >&3; _save 0 0 /x.conf 0 >/dev/null; } 3>&1)"
# Na końcu kreatora config_save zapisuje CONFIG_FILE, z hasłami: preset pod tą nazwą byłby
# po chwili pełną konfiguracją
_save_paths() {
    (
        EXPORTED=(); CONFIG_FILE="${TEST_TMPDIR}/ta.conf"; echo 0 > "${TEST_TMPDIR}/ile"; ROOT_PASSWORD_HASH='hash'
        dialog_yesno() { [[ "${3:-}" != "defaultno" ]]; }
        dialog_msgbox() { echo "$1" >> "${TEST_TMPDIR}/okna2"; }; : > "${TEST_TMPDIR}/okna2"
        dialog_inputbox() { local n; n=$(<"${TEST_TMPDIR}/ile"); echo $(( n + 1 )) > "${TEST_TMPDIR}/ile"; if [[ ${n} -eq 0 ]]; then echo "${P1}"; else echo "${P2}"; fi; }
        P1="$1" P2="$2"; cd "${TEST_TMPDIR}"; screen_preset_save >/dev/null 2>&1; echo "${EXPORTED[*]:-} $(paste -sd'|' "${TEST_TMPDIR}/okna2")"
    )
}
assert_eq "plik tej instalacji to nie miejsce na preset: pyta o inny" "[/x.conf] Another Path, Please|Preset Saved" "$(_save_paths "${TEST_TMPDIR}/ta.conf" /x.conf)"
assert_eq "…także pod inną pisownią tej samej ścieżki" "[/x.conf] Another Path, Please|Preset Saved" "$(_save_paths "./../${TEST_TMPDIR##*/}/ta.conf" /x.conf)"
# --resume pracuje na prywatnej kopii, a na koniec wraca do zwykłej nazwy i zapisuje tam wszystko
assert_eq "…i nazwa, do której wróci --resume" "[/x.conf] Another Path, Please|Preset Saved" "$(_PLAIN_CONFIG_FILE="${TEST_TMPDIR}/zwykla.conf" _save_paths "${TEST_TMPDIR}/zwykla.conf" /x.conf)"
# readlink z busybox nic nie mówi o pliku, którego jeszcze nie ma
assert_eq "…także z readlink, który nie zna nieistniejących plików" "[/x.conf] Another Path, Please|Preset Saved" "$(readlink() { [[ -e "${*: -1}" ]] && command readlink "$@"; }; _save_paths "./../${TEST_TMPDIR##*/}/ta.conf" /x.conf)"
assert_eq "nigdzie nie da się zapisać, a pytania nikt nie czyta: nie kręci się bez końca" "${TUI_NEXT}:" "$(
    preset_export() { return 1; }; n=0; dialog_msgbox() { (( n++ )) || true; if (( n > 20 )); then echo "BEZ KONCA" >&2; exit 9; fi; }; _save 0 0 /x.conf)"
assert_eq "zapis się nie udał: okno nie mówi, że się udał" "Preset Not Saved" "$(
    preset_export() { [[ -e "${TEST_TMPDIR}/drugi" ]] || { touch "${TEST_TMPDIR}/drugi"; return 1; }; }; rm -f "${TEST_TMPDIR}/drugi"
    dialog_msgbox() { echo "$1" >&3; }; { _save 0 0 /x.conf >/dev/null; } 3>&1 | head -1)"

# ---------------------------------------------------------------------------
echo "=== Preset, którego nie da się bezpiecznie wczytać (gentoo#27) ==="
_bad="${TEST_TMPDIR}/zly.conf"; printf '%s\n' "KEYMAP='de'" 'HOSTNAME="$(id)"' > "${_bad}"
_import() {
    (
        KEYMAP=pl HOSTNAME=moj TARGET_DISK=/dev/sda _PRESET_SKIP_TO_USER=""
        dialog_menu() { echo file; }; dialog_inputbox() { echo "${_bad}"; }; dialog_yesno() { echo "PYTANIE" >> "${TEST_TMPDIR}/okna"; }
        dialog_msgbox() { echo "$1" >> "${TEST_TMPDIR}/okna"; }
        : > "${TEST_TMPDIR}/okna"; rc=0; screen_preset_load >/dev/null 2>&1 || rc=$?
        echo "${rc} ${KEYMAP} ${HOSTNAME} ${TARGET_DISK} skok=${_PRESET_SKIP_TO_USER:-} $(paste -sd'|' "${TEST_TMPDIR}/okna")"
    )
}
assert_eq "komunikat i powrót, nic nie wczytane, bez pytania o przeskok" \
    "${TUI_BACK} pl moj /dev/sda skok= Preset Not Loaded" "$(_import)"
for _f in "${SCRIPT_DIR}"/presets/*.conf; do
    assert_eq "przykład $(basename "${_f}") się wczytuje" "0" "$( ( config_load "${_f}" >/dev/null 2>&1; echo $? ) )"
done

# Użytkownik wciska tylko Enter: checklista oddaje to, co było zaznaczone,
# a pole tekstowe swoją podpowiedź.
dialog_checklist() {
    shift
    local -a on=()
    while [[ $# -gt 0 ]]; do [[ "$3" == "on" ]] && on+=("$1"); shift 3; done
    echo "${on[*]:-}"
}
dialog_radiolist() {
    shift
    while [[ $# -gt 0 ]]; do [[ "$3" == "on" ]] && echo "$1"; shift 3; done
    return 0
}
dialog_inputbox() { echo "${3:-}"; }
dialog_yesno() { return 0; }
dialog_passwordbox() { echo "tajne"; }
generate_password_hash() { echo '$6$x$y'; }

# ---------------------------------------------------------------------------
echo "=== Pakiety: samo przejście przez ekran niczego nie gubi ==="
_sorted() { tr ' ' '\n' <<< "$1" | sed '/^$/d' | sort | paste -sd' ' -; }

unset EXTRA_PACKAGES
screen_extra_packages >/dev/null 2>&1
assert_eq "bez presetu: domyślna trójka" \
    "app-misc/fastfetch sys-process/btop x11-terms/kitty" "$(_sorted "${EXTRA_PACKAGES}")"

EXTRA_PACKAGES="app-misc/fastfetch media-libs/libv4l sys-process/lsof"
screen_extra_packages >/dev/null 2>&1
screen_extra_packages >/dev/null 2>&1
assert_eq "preset: ta sama lista po dwóch przejściach" \
    "app-misc/fastfetch media-libs/libv4l sys-process/lsof" "$(_sorted "${EXTRA_PACKAGES}")"

EXTRA_PACKAGES=""
screen_extra_packages >/dev/null 2>&1
assert_eq "preset z jawnie pustą listą zostaje pusty" "" "${EXTRA_PACKAGES}"

EXTRA_PACKAGES="" ENABLE_HYPRLAND=yes ENABLE_NIRI=no
screen_extra_packages >/dev/null 2>&1
assert_eq "Hyprland z presetu zostaje, niri się nie dopisuje" "yes no" "${ENABLE_HYPRLAND} ${ENABLE_NIRI}"
( dialog_checklist() { echo '"niri-ecosystem"'; }; screen_extra_packages >/dev/null 2>&1
  echo "${ENABLE_HYPRLAND} ${ENABLE_NIRI}" ) > "${T:-/tmp}/wybor.$$"
assert_eq "odznaczenie wyłącza, zaznaczenie włącza" "no yes" "$(cat "${T:-/tmp}/wybor.$$"; rm -f "${T:-/tmp}/wybor.$$")"
( DESKTOP_TYPE=none; screen_extra_packages >/dev/null 2>&1; echo "${ENABLE_HYPRLAND}" ) > "${T:-/tmp}/wybor.$$"
assert_eq "bez pulpitu opcji nie ma na liście, więc wybór zostaje" "yes" "$(cat "${T:-/tmp}/wybor.$$"; rm -f "${T:-/tmp}/wybor.$$")"
# Zaznaczone przy Plasmie, a potem powrót i "bez pulpitu": na liście dodatków już ich nie widać
_po_wyborze() { ( source "${TUI_DIR:-${SCRIPT_DIR}/tui}/desktop_select.sh";
    eval "dialog_radiolist() { echo $1; }"; ENABLE_HYPRLAND=yes ENABLE_NIRI=yes; screen_desktop_select >/dev/null 2>&1; echo "${ENABLE_HYPRLAND} ${ENABLE_NIRI}" ); }
assert_eq "wybór \"bez pulpitu\" wyłącza Hyprlanda i niri" "no no" "$(_po_wyborze none)"
assert_eq "wybór GNOME ich nie rusza" "yes yes" "$(_po_wyborze gnome)"
unset ENABLE_HYPRLAND ENABLE_NIRI

EXTRA_PACKAGES="git lsof"
dialog_inputbox() { return 1; }
_rc=0; screen_extra_packages >/dev/null 2>&1 || _rc=$?
assert_eq "Esc w polu pakietów cofa" "${TUI_BACK}" "${_rc}"
assert_eq "Esc w polu pakietów nie rusza listy" "git lsof" "${EXTRA_PACKAGES}"
dialog_inputbox() { echo "${3:-}"; }

# ---------------------------------------------------------------------------
echo "=== Konto: grupy z presetu przechodzą przez ekran ==="
USERNAME="maciej" USER_GROUPS="wheel,kvm"
screen_user_config >/dev/null 2>&1
assert_eq "grupy z presetu" "wheel,kvm" "${USER_GROUPS}"
unset USER_GROUPS
screen_user_config >/dev/null 2>&1
assert_eq "bez presetu: domyślne grupy" "wheel,audio,video,usb,input,plugdev,lp" "${USER_GROUPS}"

# ---------------------------------------------------------------------------
echo "=== btrfs: z układem i bez subwolumenów ==="

# _btrfs_mounts <czy @ jest już na dysku 0/1> — prawdziwy mount_filesystems
# z zaślepkami zamiast mount/umount/btrfs. Wypisuje montowania i układ.
_btrfs_mounts() {
    (
        local has_at="$1"
        CALLS="${TEST_TMPDIR}/mnt"; : > "${CALLS}"
        MOUNTPOINT="${TEST_TMPDIR}/target"; rm -rf "${MOUNTPOINT}"
        DRY_RUN=0 FILESYSTEM=btrfs ROOT_PARTITION=/dev/fake2 ESP_PARTITION=/dev/fake1 SWAP_TYPE=zram
        mountpoint() { return 1; }
        # mount_filesystems ma lokalne IFS=":", które widać też tutaj.
        mount() { local IFS=" "; echo "mount ${*//${MOUNTPOINT}/T}" >> "${CALLS}"; }
        umount() { echo "umount" >> "${CALLS}"; }
        btrfs() {
            case "$1 $2" in
                "subvolume list")   [[ "${has_at}" -eq 1 ]] && echo "ID 256 gen 9 top level 5 path @"; return 0 ;;
                "subvolume create") echo "create ${3##*/}" >> "${CALLS}" ;;
            esac
        }
        try() { shift; "$@"; }
        mount_filesystems >/dev/null 2>&1
        grep -v '/dev/fake1' "${CALLS}" | paste -sd'|' -
        echo "układ=[${BTRFS_SUBVOLUMES-unset}]"
    )
}

# Preset pisany ręcznie: FILESYSTEM=btrfs i ani słowa o układzie.
_from_preset() {
    (
        unset BTRFS_SUBVOLUMES
        printf '%s\n' "$@" > "${TEST_TMPDIR}/preset.conf"
        config_load "${TEST_TMPDIR}/preset.conf" >/dev/null 2>&1
        echo "${BTRFS_SUBVOLUMES-unset}"
    )
}
assert_eq "preset z btrfs bez układu dostaje domyślny" "${BTRFS_DEFAULT_SUBVOLUMES}" \
    "$(_from_preset "FILESYSTEM='btrfs'")"
assert_eq "jawnie pusty układ zostaje pusty" "" \
    "$(_from_preset "FILESYSTEM='btrfs'" "BTRFS_SUBVOLUMES=''")"
assert_eq "ext4 nie dostaje układu btrfs" "unset" "$(_from_preset "FILESYSTEM='ext4'")"

BTRFS_SUBVOLUMES="@:/:@home:/home"
assert_eq "układ @/@home: utworzony i zamontowany" \
    "mount /dev/fake2 T|create @|create @home|umount|mount -o subvol=@,compress=zstd,noatime /dev/fake2 T|mount --make-private T|mount -o subvol=@home,compress=zstd,noatime /dev/fake2 T/home
układ=[@:/:@home:/home]" "$(_btrfs_mounts 0)"

# Zmienna nieustawiona znaczy to samo co w config_load i fstab: układ domyślny.
_unset_mount() {
    unset BTRFS_SUBVOLUMES
    _btrfs_mounts 0 | tail -1
    grep -o 'subvol=@,' "${TEST_TMPDIR}/mnt" || echo "root bez @"
}
assert_eq "nieustawiony układ: domyślny, z rootem na @" "układ=[${BTRFS_DEFAULT_SUBVOLUMES}]
subvol=@," "$(_unset_mount)"

BTRFS_SUBVOLUMES=""
assert_eq "pusty układ: root bez subvol=, nic nie powstaje" \
    "mount /dev/fake2 T|umount|mount -o compress=zstd,noatime /dev/fake2 T|mount --make-private T
układ=[]" "$(_btrfs_mounts 0)"
assert_eq "pusty układ, ale @ przygotował użytkownik: montowane @ i zapisane w układzie" \
    "mount /dev/fake2 T|umount|mount -o subvol=@,compress=zstd,noatime /dev/fake2 T|mount --make-private T
układ=[@:/]" "$(_btrfs_mounts 1)"

# Wznowienie: instalacja bez subwolumenów ma dać układ jawnie pusty, bo
# nieustawiony config_load uzupełniłby domyślnym.
_inferred() {
    (
        unset BTRFS_SUBVOLUMES
        mkdir -p "${TEST_TMPDIR}/inst/etc"
        echo "/dev/fake2  /  btrfs  $1  0 1" > "${TEST_TMPDIR}/inst/etc/fstab"
        _infer_from_fstab "${TEST_TMPDIR}/inst" >/dev/null 2>&1 || true
        echo "[${BTRFS_SUBVOLUMES-unset}]"
    )
}
assert_eq "wznowienie, fstab bez subvol=: układ jawnie pusty" "[]" "$(_inferred noatime)"

# Układ, z którym montowanie padało zaraz po mkfs, na skasowanym dysku (gentoo#11, #16)
# _problem <układ> <oczekiwany powód> — ten powód, a gdy żadnego nie ma być, wszystko, co powiedziano
_problem() { local said; said=$(btrfs_layout_problem "$1"); if [[ -n "$2" && "${said}" == *"$2"* ]]; then echo "$2"; else echo "${said}"; fi; }
while IFS='|' read -r _layout _why; do
    assert_eq "układ '${_layout}': ${_why:-dobry}" "${_why}" "$(_problem "${_layout}" "${_why}")"
done <<'UKLADY'
root:/:home:/home|the root has to be @:/
@home:/home|the root is missing
@:/:@home|every subvolume needs a mount point
yes|every subvolume needs a mount point
@:/:@home:|every subvolume needs a mount point
@:/home|the root has to be @:/
@:/:@home:home|is not a mount point
@:/:@x:/srv/../etc|is not a mount point
@:/::/srv|cannot be the name
@:/:a,b:/srv|cannot be the name
@:/:.:/srv|cannot be the name
@:/:..:/srv|cannot be the name
@:/:@tmp:/tmp|belongs to the system
@:/:@home:/home:@*:/srv|
@:/:@pl:/home/użytkownik:@cxx:/srv/c++:@home:/home/|/home has to come before
@:/:@home:/home/:@pl:/home/użytkownik:@cxx:/srv/c++|
@:/:@x:/my files|is not a mount point
@:/:@x:/srv//a|is not a mount point
@:/:@e:/etc/|belongs to the system
@:/:@home:/home:@home:/srv|twice
@:/:@home:/home:@h2:/home|twice
@:/:@docs:/home/docs:@home:/home|/home has to come before
@:/:@etc:/etc|belongs to the system
@:/:@grub:/boot/grub|belongs to the system
@:/:@home:/home:@docs:/home/docs|
@:/:my data:/srv|
@:/|
|
UKLADY
assert_eq "domyślny układ jest dobry" "" "$(btrfs_layout_problem "${BTRFS_DEFAULT_SUBVOLUMES}")"
# --install omija kreator i jego podsumowanie
_disks_phase() {
    (
        FILESYSTEM="${2:-btrfs}" BTRFS_SUBVOLUMES="$1" DRY_RUN=0 TARGET_DISK=/dev/zz-nonexistent-test
        _refuse_used_root() { :; }; _confirm_over_finished() { :; }; checkpoint_migrate_to_target() { :; }; _save_config_to_target() { :; }; checkpoint_set() { :; }; checkpoint_reached() { return 1; }
        disk_execute_plan() { echo "FORMAT"; }; mount_filesystems() { echo "MOUNT"; }; einfo() { :; }
        source "${TUI_DIR}/progress.sh"
        _refuse_used_root() { :; }; _confirm_over_finished() { :; }; _save_config_to_target() { :; }
        _KEEP_DISK="${KEEP:-0}"; "${PHASE_RUNNER}" disks "Disk operations"
    ) 2>&1 | grep -oE 'FORMAT|MOUNT|Nothing was changed' | paste -sd' ' -
}
PHASE_RUNNER=$(awk '/^[a-z_]+\(\) \{/ { f=$1 } /^        disks\)/ { sub(/\(\)/, "", f); print f; exit }' "${TUI_DIR}/progress.sh")
assert_eq "zły układ zatrzymuje, zanim ruszy dysk" "Nothing was changed" "$(_disks_phase "root:/")"
assert_eq "dobry idzie dalej" "FORMAT MOUNT" "$(_disks_phase "@:/")"
assert_eq "wznowienie: układ jest już na dysku, więc tylko montowanie" "MOUNT" "$(KEEP=1 _disks_phase "@:/:@tmp:/tmp")"
assert_eq "przy ext4 układ nie ma znaczenia" "FORMAT MOUNT" "$(_disks_phase "root:/" ext4)"

# _custom <odpowiedź na „Use these defaults?”> <kolejne wpisane układy...> — układ i okna z powodem
_custom() {
    (
        FILESYSTEM=btrfs PARTITION_SCHEME=auto; unset BTRFS_SUBVOLUMES; yn="$1"; shift; printf '%s\n' "$@" > "${TEST_TMPDIR}/wpisy"; : > "${TEST_TMPDIR}/okna"
        dialog_radiolist() { echo btrfs; }; dialog_yesno() { return "${yn}"; }; dialog_msgbox() { echo "$1" >> "${TEST_TMPDIR}/okna"; }
        dialog_inputbox() { head -1 "${TEST_TMPDIR}/wpisy"; sed -i 1d "${TEST_TMPDIR}/wpisy"; }
        source "${TUI_DIR}/filesystem_select.sh"; rc=0; screen_filesystem_select >/dev/null 2>&1 || rc=$?
        echo "${rc} ${BTRFS_SUBVOLUMES} okna=$(grep -c . "${TEST_TMPDIR}/okna")"
    )
}
assert_eq "własny układ: powód i pytanie jeszcze raz" "0 @:/:@srv:/srv okna=2" "$(_custom 1 "root:/" "@:/:@srv" "@:/:@srv:/srv")"
assert_eq "Esc cofa, a nie znaczy No" "${TUI_BACK} ${BTRFS_DEFAULT_SUBVOLUMES} okna=0" "$(_custom 255 "@:/")"

# Drugi przebieg w tej samej sesji: root jest już zamontowany, a plik
# konfiguracji kreatora nadal mówi o pustym układzie.
_remounted() {
    (
        MOUNTPOINT="${TEST_TMPDIR}/target"; mkdir -p "${MOUNTPOINT}"
        DRY_RUN=0 FILESYSTEM=btrfs ROOT_PARTITION=/dev/fake2 ESP_PARTITION=/dev/fake1 SWAP_TYPE=zram
        BTRFS_SUBVOLUMES=""
        mountpoint() { return 0; }
        eval "findmnt() { case \"\$*\" in *SOURCE*) echo '/dev/fake2[$1]' ;; *) echo 'rw,noatime,subvolid=256,subvol=$1' ;; esac; }"
        mount() { :; }
        mount_filesystems >/dev/null 2>&1
        echo "[${BTRFS_SUBVOLUMES}]"
    )
}
assert_eq "root już zamontowany z @: układ to mówi"       "[@:/]" "$(_remounted /@)"
assert_eq "root już zamontowany bez subwolumenu: pusty"   "[]"    "$(_remounted /)"

# Reszta instalatora pyta o to jedną funkcją. Brak zmiennej = nikt nie
# wybierał = domyślny układ; tylko jawnie pusta oznacza brak subwolumenów.
_on_at() { btrfs_root_on_subvolume && echo tak || echo nie; }
FILESYSTEM=btrfs BTRFS_SUBVOLUMES="@:/:@home:/home"
assert_eq "root na @: układ z @"     "tak" "$(_on_at)"
assert_eq "root na @: brak zmiennej" "tak" "$(unset BTRFS_SUBVOLUMES; _on_at)"
assert_eq "root na @: pusty układ"   "nie" "$(BTRFS_SUBVOLUMES="" _on_at)"
assert_eq "root na @: ext4"          "nie" "$(FILESYSTEM=ext4 _on_at)"

get_uuid() { echo "aaaa-bbbb"; }
# fstab: tylko linie btrfs, "punkt montowania opcje"
_fstab() {
    (
        export FSTAB_ROOT="${TEST_TMPDIR}/root"; mkdir -p "${FSTAB_ROOT}/etc"
        SWAP_TYPE=zram ESP_PARTITION="" ROOT_PARTITION=/dev/fake2
        generate_fstab >/dev/null 2>&1
        awk '$3 == "btrfs" { print $2, $4 }' "${FSTAB_ROOT}/etc/fstab" | paste -sd'|' -
    )
}
assert_eq "fstab bez subwolumenów: root bez subvol=" \
    "/ compress=zstd,noatime,defaults" "$(BTRFS_SUBVOLUMES=""; _fstab)"
assert_eq "fstab z układem: każdy subwolumin" \
    "/ subvol=@,compress=zstd,noatime,defaults|/home subvol=@home,compress=zstd,noatime,defaults" \
    "$(_fstab)"
assert_eq "fstab: spacja w nazwie subwoluminu nie rozcina wiersza" \
    "/ subvol=@,compress=zstd,noatime,defaults|/srv subvol=my\\040data,compress=zstd,noatime,defaults" \
    "$(BTRFS_SUBVOLUMES="@:/:my data:/srv"; _fstab)"

# Kreator zapisuje konfigurację PRZED partycjonowaniem. Chroot musi dostać stan
# po montowaniu, inaczej config_load cofnie rozpoznane @ do pustego układu.
_chroot_layout() {
    (
        CONFIG_FILE="${TEST_TMPDIR}/wizard.conf"
        BTRFS_SUBVOLUMES=""; config_save "${CONFIG_FILE}" >/dev/null 2>&1
        BTRFS_SUBVOLUMES="@:/"
        SCRIPT_DIR="${TEST_TMPDIR}/src"; mkdir -p "${SCRIPT_DIR}"
        touch "${SCRIPT_DIR}/install.sh" "${SCRIPT_DIR}/configure.sh"
        MOUNTPOINT="${TEST_TMPDIR}/chroot"; mkdir -p "${MOUNTPOINT}"
        DRY_RUN=0
        copy_installer_to_chroot >/dev/null 2>&1
        unset BTRFS_SUBVOLUMES
        config_load "$(find "${MOUNTPOINT}" -name wizard.conf)" >/dev/null 2>&1
        echo "${BTRFS_SUBVOLUMES}"
    )
}
assert_eq "układ rozpoznany przy montowaniu dociera do chroota" "@:/" "$(_chroot_layout)"

# Jądro bez GRUB-a (dracut, BLS) dostaje rootflags z własnej konfiguracji.
_dracut_cmdline() {
    (
        ROOT_PARTITION=/dev/fake2
        # Zamiast /etc hosta: przechwycony tekst konfiguracji
        mkdir() { :; }
        eval "$(declare -f _configure_dracut_root | sed "s|/etc/dracut.conf.d/root.conf|${TEST_TMPDIR}/dracut.conf|")"
        _configure_dracut_root >/dev/null 2>&1
        grep -o 'rootflags=[^ "]*' "${TEST_TMPDIR}/dracut.conf" || echo brak
    )
}
assert_eq "dracut z układem: rootflags"             "rootflags=subvol=@" "$(_dracut_cmdline)"
assert_eq "dracut bez subwolumenów: bez rootflags"  "brak" "$(BTRFS_SUBVOLUMES=""; _dracut_cmdline)"

# Stub Secure Boot powstaje w środku funkcji podpisującej GRUB-a, więc tu tylko
# pilnujemy, że o położenie roota pyta tę samą funkcję.
assert_eq "stub Secure Boot pyta btrfs_root_on_subvolume" "1" \
    "$(grep -c 'if btrfs_root_on_subvolume; then' "${LIB_DIR}/secureboot.sh" || true)"

echo "=== GRUB: rootflags dopisane, reszta parametrów zostaje ==="

# grub-mkconfig wczytuje ten plik jak skrypt powłoki, więc test robi to samo.
_cmdline() { ( unset GRUB_CMDLINE_LINUX; source "$1"; echo "${GRUB_CMDLINE_LINUX:-}" ); }
_gd="${TEST_TMPDIR}/grub-default"

printf '%s\n' 'GRUB_TIMEOUT=5' 'GRUB_CMDLINE_LINUX="fbcon=rotate:1 a=b"' > "${_gd}"
_grub_add_btrfs_rootflags "${_gd}"
_grub_add_btrfs_rootflags "${_gd}"
assert_eq "istniejące parametry zostają, bez dubla" "fbcon=rotate:1 a=b rootflags=subvol=@" \
    "$(_cmdline "${_gd}")"
printf 'GRUB_TIMEOUT=5\n' > "${_gd}"
_grub_add_btrfs_rootflags "${_gd}"
assert_eq "plik bez GRUB_CMDLINE_LINUX" "rootflags=subvol=@" "$(_cmdline "${_gd}")"

# ---------------------------------------------------------------------------
echo "=== Dysk: czekanie na węzły zaraz po sfdisk ==="

# _plan_run — prawdziwe disk_plan_auto i disk_execute_plan; try, czekanie
# i odczyt tablicy są zaślepione, więc nic nie dotyka urządzeń.
_plan_run() {
    (
        TARGET_DISK=/dev/nieistnieje FILESYSTEM=ext4 SWAP_TYPE=zram PARTITION_SCHEME=auto
        ESP_PARTITION="" BOOT_PARTITION="" ROOT_PARTITION="" SWAP_PARTITION="" LUKS_PARTITION=""
        : "$1"
        DISK_ACTIONS=() DISK_STDIN=()
        STEPS="${TEST_TMPDIR}/steps"; : > "${STEPS}"
        try() { case "$*" in *sfdisk*) echo sfdisk ;; *mkfs.vfat*) echo mkfs-esp ;; *) echo inne ;; esac >> "${STEPS}"; }
        cleanup_target_disk() { :; }
        _reread_partition_table() { :; }
        wait_for_block_device() { echo "czekaj:$1" >> "${STEPS}"; }
        sleep() { :; }
        disk_plan_auto >/dev/null 2>&1
        DRY_RUN=0
        disk_execute_plan >/dev/null 2>&1
        echo "$(paste -sd' ' "${STEPS}") root:${ROOT_PARTITION}"
    )
}
_steps=$(_plan_run no)
assert_eq "między sfdisk a mkfs czeka na ESP i root" \
    "sfdisk czekaj:/dev/nieistnieje1 czekaj:/dev/nieistnieje2 mkfs-esp" \
    "$(cut -d' ' -f1-4 <<< "${_steps}")"

# Dual-boot ze zmniejszaniem partycji pisze tablicę DWA razy: najpierw
# zmniejsza cudzą partycję, potem dopisuje nową. Czekanie po pierwszym zapisie
# szukało partycji, której jeszcze nie ma, i przerywało instalację w połowie.
_shrink_run() {
    (
        TARGET_DISK=/dev/nieistnieje PARTITION_SCHEME=dual-boot DUALBOOT_CREATE_ROOT=0 _DUALBOOT_RESOLVE_ROOT=0
        ESP_PARTITION=/dev/nieistnieje1 BOOT_PARTITION="" SWAP_PARTITION="" ROOT_PARTITION=/dev/nieistnieje4
        DISK_ACTIONS=() DISK_STDIN=()
        STEPS="${TEST_TMPDIR}/steps"; : > "${STEPS}"
        try() { case "$*" in *sfdisk*) echo sfdisk ;; *) echo inne ;; esac >> "${STEPS}"; }
        cleanup_target_disk() { :; }
        _reread_partition_table() { :; }
        wait_for_block_device() { echo "czekaj:$1" >> "${STEPS}"; }
        sleep() { :; }
        sfdisk() { :; }
        disk_plan_add_stdin "Resize partition" ",100M" sfdisk -N 3 /dev/nieistnieje
        disk_plan_add "Re-read partition table" true
        disk_plan_add_stdin "Create root" "type=L" sfdisk --append /dev/nieistnieje
        disk_plan_add "Format root" true
        DRY_RUN=0
        disk_execute_plan >/dev/null 2>&1
        paste -sd' ' "${STEPS}" | cut -d' ' -f1-6
    )
}
assert_eq "dual-boot ze zmniejszaniem: czekanie dopiero po ostatnim sfdisk" \
    "sfdisk inne sfdisk czekaj:/dev/nieistnieje1 czekaj:/dev/nieistnieje4 inne" "$(_shrink_run)"

# Partycja wymiany podana wcześniej w trybie manual nie należy do planu auto:
# czekanie na nią przerywało instalację już po zapisaniu nowej tablicy.
_stale_plan() {
    (
        TARGET_DISK=/dev/nieistnieje FILESYSTEM=ext4 SWAP_TYPE=zram PARTITION_SCHEME=auto
        LUKS_ENABLED=no ENCRYPTION=none
        SWAP_PARTITION=/dev/stary5 LUKS_PARTITION=/dev/stary6
        disk_plan_auto >/dev/null 2>&1
        echo "swap=[${SWAP_PARTITION}] luks=[${LUKS_PARTITION}]"
    )
}
assert_eq "plan auto nie dziedziczy starych partycji" "swap=[] luks=[/dev/stary6]" "$(_stale_plan)"

_missing_node() {
    (
        wait_for_block_device() { return 1; }
        die() { echo "PRZERWANE"; exit 1; }
        ESP_PARTITION=/dev/nieistnieje1 ROOT_PARTITION="" SWAP_PARTITION="" PARTITION_SCHEME=auto
        _wait_for_planned_partitions 2>/dev/null
    ) || true
}
assert_eq "brak węzła przerywa zamiast formatować" "PRZERWANE" "$(_missing_node)"

# ---------------------------------------------------------------------------
echo "=== Gum: zaznaczenia z przecinkiem w opisie ==="

# Prawdziwy gum z data/gum.tar.gz na pseudoterminalu — zaślepka nie wie, jak
# gum dzieli --selected.
if [[ "$(uname -sm)" == "Linux x86_64" ]] && command -v script &>/dev/null; then
    tar xzf "${DATA_DIR}/gum.tar.gz" -C "${TEST_TMPDIR}"
    mkdir -p "${TEST_TMPDIR}/gumbin"
    cp "$(find "${TEST_TMPDIR}" -type f -name gum | head -1)" "${TEST_TMPDIR}/gumbin/gum"

    cat > "${TEST_TMPDIR}/pick.sh" <<'PICK'
#!/usr/bin/env bash
source "${LIB_DIR}/constants.sh"; source "${LIB_DIR}/logging.sh"
source "${LIB_DIR}/utils.sh"; source "${LIB_DIR}/dialog.sh"
export DIALOG_CMD=gum
"$@" > "${PICK_OUT}"
PICK
    # _pick <plik> <funkcja dialogu> <argumenty...> — sam Enter, co sekundę, aż
    # jest wynik: start gumu trwa różnie, a wcześniejsze klawisze giną.
    _pick() {
        export PICK_OUT="${TEST_TMPDIR}/$1"; shift
        ( for _ in {1..15}; do sleep 1; [[ -s "${PICK_OUT}" ]] && break; printf '\r'; done ) | \
            PATH="${TEST_TMPDIR}/gumbin:${PATH}" TERM=xterm-256color COLORFGBG="15;0" \
            timeout 20 script -qec "bash '${TEST_TMPDIR}/pick.sh' $(printf '%q ' "$@")" \
            /dev/null > /dev/null 2>&1 || true
    }
    _pick check dialog_checklist "Test" \
        "plain"  "Bez przecinka"      "on" \
        "off"    "Wyłączone (a, b)"   "off" \
        "hypr"   "Hyprland (a, b, c)" "on" &
    _pick radio dialog_radiolist "Test" \
        "a" "Pierwsza"                        "off" \
        "b" "Druga (domyślna, z przecinkiem)" "on" &
    wait
    assert_eq "checklist: Enter zachowuje wszystkie zaznaczenia" "plain hypr" \
        "$(cat "${TEST_TMPDIR}/check" 2>/dev/null)"
    assert_eq "radiolist: Enter zostawia domyślną" "b" \
        "$(cat "${TEST_TMPDIR}/radio" 2>/dev/null)"
else
    echo "  SKIP: gum wymaga Linux x86_64 i polecenia script"
fi

echo "=== Esc to nie odpowiedź ==="
assert_eq "odpowiedź to kod wyjścia: okno rysuje na stdout, więc \$(dialog_yesno ... && echo yes) nigdy nie dało yes (void#37)" "" \
    "$(grep -rn '$(dialog_yesno' "${SCRIPT_DIR}/tui" | grep -v ':[0-9]*: *#' || true)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"

[[ ${FAIL} -eq 0 ]] && exit 0 || exit 1
