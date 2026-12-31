#!/usr/bin/env bash
# tests/test_stage3.sh — podpis i suma stage3 (gentoo#9)
#
# Prawdziwy gpg i prawdziwe podpisy kluczami założonymi na czas testu. Podstawione jest
# tylko to, co idzie do sieci: serwer kluczy i wget.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REAL_GPG=$(command -v gpg) || { echo "SKIP: brak gpg"; exit 0; }

# Krótka ścieżka: gpg zakłada w tym katalogu gniazda, a te mają limit długości
T="$(mktemp -d /tmp/stage3.XXXXXX)"
trap 'gpgconf --homedir "${T}/klucze" --kill all 2>/dev/null || true; rm -rf "${T}"' EXIT
mkdir -m 700 "${T}/klucze" "${T}/root"; mkdir "${T}/bin" "${T}/mnt" "${T}/tmp"

PASS=0
FAIL=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; (( PASS++ )) || true
    else echo "  FAIL: $1 — expected '$2', got '$3'"; (( FAIL++ )) || true; fi
}

# --- Klucze -------------------------------------------------------------------
# _key <nazwa> [data, w której powstaje i jest ważny rok]
_key() {
    "${REAL_GPG}" --homedir "${T}/klucze" ${2:+--faked-system-time "$2"} --batch --quiet --passphrase '' \
        --quick-gen-key "$1@example.org" ed25519 sign "$(if [[ -n "${2:-}" ]]; then echo 1y; else echo never; fi)" 2>/dev/null
    "${REAL_GPG}" --homedir "${T}/klucze" --batch --quiet --export "$1@example.org" > "${T}/$1.key"
    "${REAL_GPG}" --homedir "${T}/klucze" --with-colons --list-keys "$1@example.org" 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }'
}
OURS=$(_key ours)
_key other >/dev/null
OLD=$(_key old 20200101T000000)
# Zbiór kluczy pobierany po HTTPS ma ich wiele, nasz jest jednym z nich
cat "${T}/other.key" "${T}/ours.key" > "${T}/bundle.key"

cat > "${T}/bin/gpg" <<STUB
#!/usr/bin/env bash
echo "gpg \$*" >> "${T}/calls"
home=""; while [[ \$# -gt 0 ]]; do
    case "\$1" in --homedir) home="\$2" ;; --recv-keys) asked=1 ;; esac
    args+=("\$1"); shift
done
if [[ -n "\${asked:-}" ]]; then
    [[ -e "${T}/keyserver" ]] || exit 2
    exec "${REAL_GPG}" \${home:+--homedir "\${home}"} --batch --import "${T}/keyserver"
fi
exec "${REAL_GPG}" "\${args[@]}"
STUB
cat > "${T}/bin/wget" <<STUB
#!/usr/bin/env bash
echo "wget \$*" >> "${T}/calls"
while [[ \$# -gt 0 ]]; do if [[ "\$1" == -O ]]; then out="\$2"; fi; shift; done
[[ -e "${T}/https" ]] || exit 4
cp "${T}/https" "\${out}"
STUB
chmod +x "${T}/bin/gpg" "${T}/bin/wget"

# --- Plik i jego sumy ---------------------------------------------------------
NAME=stage3-amd64-desktop-systemd-20261231T001550Z.tar.xz
FILE="${T}/mnt/${NAME}"
_sum() { sha512sum | cut -d' ' -f1; }
# _digests <klucz> <suma sha512> [data podpisu] — tak wygląda prawdziwy plik: BLAKE2B przed SHA512, potem to samo dla listy plików
_digests() {
    printf '# BLAKE2B HASH\n%s  %s\n# SHA512 HASH\n%s  %s\n# BLAKE2B HASH\n%s  %s.CONTENTS.gz\n# SHA512 HASH\n%s  %s.CONTENTS.gz\n' \
        b1a2 "${NAME}" "$2" "${NAME}" b3a4 "${NAME}" c5d6 "${NAME}" |
        "${REAL_GPG}" --homedir "${T}/klucze" ${3:+--faked-system-time "$3"} --batch --quiet --yes -u "$1@example.org" --clearsign -o "${FILE}.DIGESTS" 2>/dev/null
}
GOOD=$(echo stage3 | _sum); FAKE=$(echo podrobiony | _sum)
# _fresh — dobry plik, dobry podpis, serwer kluczy odpowiada
_fresh() {
    rm -rf "${T:?}"/{keyserver,https,calls,menu,mnt,points,skipped}; mkdir -p "${T}/mnt" "${T}/points"
    echo stage3 > "${FILE}"; _digests ours "${GOOD}"; cp "${T}/ours.key" "${T}/keyserver"
}

# _verify — faza tak, jak ją woła instalator. Wypisuje "accepted" albo "refused"; ekran zostaje
# w ${T}/screen, log w ${T}/log. KEY: odcisk zamiast tego, który jest w constants.sh na stałe
_verify() {
    local rc
    # Nie w warunku: tam bash wyłącza set -e, a instalator na nim polega
    set +e
    ( set -euo pipefail; shopt -s inherit_errexit
      export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" \
          CHECKPOINT_DIR="${T}/points" MOUNTPOINT="${T}/mnt" TMPDIR="${T}/tmp" GNUPGHOME="${T}/root" \
          NON_INTERACTIVE="${NON_INTERACTIVE:-1}" DRY_RUN="${DRY_RUN:-0}" DIALOG_CMD=true PATH="${T}/bin:${PATH}"
      : > "${T}/log"
      source <(sed "s/^readonly GENTOO_GPG_KEY=.*/readonly GENTOO_GPG_KEY=${KEY:-${OURS}}/" "${LIB_DIR}/constants.sh")
      for m in logging utils stage3; do source "${LIB_DIR}/${m}.sh"; done
      eval "${FIRST:-}"
      dialog_menu() { printf '%s\n' "$@" >> "${T}/menu"; if [[ -n "${ANSWER:-}" ]]; then eval "${ANSWER}"; else echo abort; fi; }
      stage3_verify
      checkpoint_set stage3_verify
    ) >"${T}/screen" 2>&1
    rc=$?
    set -e
    if [[ ${rc} -eq 0 ]]; then echo accepted; else echo refused; fi
}
_left() { local f; for f in "${FILE}" "${FILE}.DIGESTS"; do if [[ -e "${f}" ]]; then printf '%s ' "${f##*.}"; fi; done; }
_verified() { if grep -q 'SHA512 checksum verified' "${T}/log"; then echo tak; else echo nie; fi; }

echo "=== Dobry plik ==="
_fresh
assert_eq "nasz podpis, suma się zgadza" "accepted" "$(_verify)"
assert_eq "…i tak to nazywa" "tak" "$(_verified)"
assert_eq "…plik zostaje do rozpakowania" "xz DIGESTS " "$(_left)"
assert_eq "…i nie ma przed czym ostrzegać" "nie" "$(if grep -q 'revoked' "${T}/screen"; then echo tak; else echo nie; fi)"
assert_eq "baza kluczy roota na nośniku bez zmian" "" "$(find "${T}/root" -type f)"
assert_eq "katalog z kluczem posprzątany" "" "$(find "${T}/tmp" -mindepth 1)"
_fresh; rm "${T}/keyserver"; cp "${T}/bundle.key" "${T}/https"
assert_eq "serwer kluczy milczy: klucz ze zbioru po HTTPS" "accepted" "$(_verify)"

echo "=== Podrobiony plik ==="
# _refused <opis> — odmowa, bez słowa o zgodnej sumie, plik znika, powód na ekranie
_refused() {
    assert_eq "$1" "refused" "$(_verify)"
    assert_eq "…nie mówi, że suma się zgadza" "nie" "$(_verified)"
    assert_eq "…niczego nie zostawia do rozpakowania" "" "$(_left)"
    assert_eq "…powód jest na ekranie" "tak" "$(if grep -q "$2" "${T}/screen"; then echo tak; else echo nie; fi)"
}
_fresh; echo podrobiony > "${FILE}"
_refused "podpis dobry, suma inna" "does not match"

_fresh; echo podrobiony > "${FILE}"
{ printf '# SHA512 HASH\n%s  %s\n\n' "${FAKE}" "${NAME}"; cat "${FILE}.DIGESTS"; } > "${T}/d"; mv "${T}/d" "${FILE}.DIGESTS"
_refused "suma dopisana przed podpisaną częścią się nie liczy" "does not match"

_fresh; echo podrobiony > "${FILE}"; _digests ours c0de
printf '\n# SHA512 HASH\n%s  %s\n' "${FAKE}" "${NAME}" >> "${FILE}.DIGESTS"
_refused "ani dopisana za nią" "does not match"

_fresh; echo podrobiony > "${FILE}"; _digests other "${FAKE}"; cp "${T}/bundle.key" "${T}/keyserver"
_refused "podpis innym kluczem, który też jest w zbiorze" "not signed"

_fresh; echo podrobiony > "${FILE}"; _digests other "${FAKE}"; cat "${FILE}.DIGESTS" > "${T}/d"; _digests ours "${GOOD}"; cat "${FILE}.DIGESTS" >> "${T}/d"; mv "${T}/d" "${FILE}.DIGESTS"
cp "${T}/bundle.key" "${T}/keyserver"
_refused "dwa podpisane teksty, nasz jest drugi" "not signed"

_fresh; echo podrobiony > "${FILE}"; _digests ours "${GOOD}"; cat "${FILE}.DIGESTS" > "${T}/d"; _digests other "${FAKE}"; cat "${FILE}.DIGESTS" >> "${T}/d"; mv "${T}/d" "${FILE}.DIGESTS"
cp "${T}/bundle.key" "${T}/keyserver"
cp "${FILE}.DIGESTS" "${T}/two"
_refused "to samo, nasz jest pierwszy" "not signed"
# Z kluczem na nośniku sprawdzenie kończy się na pierwszym źródle
_fresh; echo podrobiony > "${FILE}"; cp "${T}/two" "${FILE}.DIGESTS"; "${REAL_GPG}" --homedir "${T}/root" --batch --quiet --import "${T}/bundle.key" 2>/dev/null
_refused "…także gdy klucz jest od razu" "not signed"
rm -rf "${T:?}/root"; mkdir -m 700 "${T}/root"

_fresh; echo podrobiony > "${FILE}"; _digests old "${FAKE}" 20200601T000000; cat "${FILE}.DIGESTS" > "${T}/d"; _digests ours "${GOOD}"; cat "${FILE}.DIGESTS" >> "${T}/d"; mv "${T}/d" "${FILE}.DIGESTS"
cat "${T}/old.key" "${T}/ours.key" > "${T}/keyserver"
_refused "to samo, pierwszy kluczem, który stracił ważność" "not signed"

_fresh; echo podrobiony > "${FILE}"
{ printf '# SHA512 HASH\n%s  %s\n' "${FAKE}" "${NAME}" | "${REAL_GPG}" --batch --store 2>/dev/null
  echo x | "${REAL_GPG}" --homedir "${T}/klucze" --batch --quiet -u ours@example.org -s 2>/dev/null; } > "${FILE}.DIGESTS"
_refused "niepodpisany pakiet OpenPGP przed naszym" "not signed"

_fresh; echo podrobiony > "${FILE}"; sed -i "s/${GOOD}/${FAKE}/" "${FILE}.DIGESTS"
_refused "suma zmieniona po podpisaniu" "not signed"

_fresh; echo podrobiony > "${FILE}"; printf '# SHA512 HASH\n%s  %s\n' "${FAKE}" "${NAME}" > "${FILE}.DIGESTS"
_refused "bez podpisu" "not signed"

_fresh; rm "${FILE}.DIGESTS"
_refused "pliku z sumami nie ma" "is missing"

echo "=== Podpis bez sumy tego pliku ==="
_fresh; printf '# BLAKE2B HASH\n%s  %s\n# SHA512 HASH\n%s  %s.CONTENTS.gz\n' "${GOOD}" "${NAME}" "${GOOD}" "${NAME}" |
    "${REAL_GPG}" --homedir "${T}/klucze" --batch --quiet --yes -u ours@example.org --clearsign -o "${FILE}.DIGESTS" 2>/dev/null
_refused "jest tylko BLAKE2B i suma listy plików" "no SHA512"

echo "=== Podpisu nie da się sprawdzić: to nie jest zły plik ==="
# _kept <opis> <powód> — zatrzymanie, ale 900 MB zostaje i --resume sprawdza je jeszcze raz
_kept() {
    assert_eq "$1" "refused" "$(_verify)"
    assert_eq "…plik zostaje" "xz DIGESTS " "$(_left)"
    assert_eq "…powód jest na ekranie" "tak" "$(if grep -q "$2" "${T}/screen"; then echo tak; else echo nie; fi)"
    assert_eq "…katalog z kluczem posprzątany" "" "$(find "${T}/tmp" -mindepth 1)"
}
_fresh; _digests old "${GOOD}" 20200601T000000; cp "${T}/old.key" "${T}/keyserver"
KEY="${OLD}" _kept "według zegara klucz stracił ważność" "clock"
# Zegar cofnięty przed datę klucza: gpg mówi wtedy, że klucza nie ma
_fresh; printf '#!/usr/bin/env bash\nexec "%s.now" --faked-system-time 20150101T000000 "$@"\n' "${T}/bin/gpg" > "${T}/late"
mv "${T}/bin/gpg" "${T}/bin/gpg.now"; mv "${T}/late" "${T}/bin/gpg"; chmod +x "${T}/bin/gpg"
_kept "zegar pokazuje 2015 rok" "clock"
mv "${T}/bin/gpg.now" "${T}/bin/gpg"
# _writing_to <plik> — gpg pisze podpisany tekst tam zamiast do katalogu z kluczem
_writing_to() { echo '_stage3_gpg() { local a=("$@") i; for i in "${!a[@]}"; do if [[ "${a[i]}" == --output ]]; then a[i+1]='"$1"'; fi; done; gpg --homedir "${_STAGE3_KEYRING}" --batch --no-tty --trust-model always "${a[@]}"; }'; }
_fresh; FIRST=$(_writing_to /proc/nie/ma) _kept "gpg nie ma gdzie pisać" "gpg could not"
# Podpis jest wtedy sprawdzony i dobry, a tekstu brak
_fresh; FIRST=$(_writing_to /dev/full) _kept "pełny dysk" "gpg could not"
_fresh; cp "${T}/old.key" "${T}/keyserver"; "${REAL_GPG}" --homedir "${T}/klucze" --batch --quiet --export old@example.org ours@example.org > "${T}/https"
_digests old "${GOOD}" 20200601T000000
KEY="${OLD}" _verify >/dev/null
assert_eq "serwer kluczy ma starą kopię klucza: pytana jest też lista po HTTPS" "1" "$(grep -c '^wget' "${T}/calls" || true)"

echo "=== Skąd jest klucz ==="
_fresh; rm "${T}/keyserver"; "${REAL_GPG}" --homedir "${T}/root" --batch --quiet --import "${T}/ours.key" 2>/dev/null
assert_eq "bez sieci: ten, który użytkownik wczytał sobie w powłoce" "accepted" "$(_verify)"
assert_eq "…ale wiadomo, że nikt nie sprawdził, czy nie został odwołany" "tak" "$(if grep -q 'revoked' "${T}/screen"; then echo tak; else echo nie; fi)"
assert_eq "…także po godzinach budowania, na końcu instalacji" "1" "$(grep -c 'revoked' "${T}/skipped" || true)"
echo '<html>Zaloguj się</html>' > "${T}/https"
assert_eq "to samo, gdy zamiast zbioru po HTTPS przychodzi strona logowania" "accepted" "$(_verify)"
# Odwołany klucz: na nośniku jest kopia sprzed odwołania, serwer kluczy już o nim wie
GONE=$(_key gone); mkdir -m 700 "${T}/odwolanie"
"${REAL_GPG}" --homedir "${T}/odwolanie" --batch --quiet --import "${T}/gone.key" 2>/dev/null
sed 's/^:-----BEGIN/-----BEGIN/' "${T}/klucze/openpgp-revocs.d/${GONE}.rev" | "${REAL_GPG}" --homedir "${T}/odwolanie" --batch --quiet --import 2>/dev/null
_fresh; echo podrobiony > "${FILE}"; _digests gone "${FAKE}"; "${REAL_GPG}" --homedir "${T}/root" --batch --quiet --import "${T}/gone.key" 2>/dev/null
"${REAL_GPG}" --homedir "${T}/odwolanie" --batch --quiet --export "${GONE}" > "${T}/keyserver"
KEY="${GONE}" _refused "klucz odwołany, a na nośniku stara kopia" "not signed"
_fresh; echo podrobiony > "${FILE}"; _digests gone "${FAKE}"; "${REAL_GPG}" --homedir "${T}/odwolanie" --batch --quiet --export "${GONE}" > "${T}/https"
rm -f "${T}/keyserver"
KEY="${GONE}" _refused "…to samo, gdy odpowiada tylko lista po HTTPS" "not signed"
rm -rf "${T:?}/root"; mkdir -m 700 "${T}/root"
# Gentoo podpisuje podkluczem. Nowy podklucz, a serwer kluczy ma kopię sprzed jego dodania
cp "${T}/ours.key" "${T}/before.key"
"${REAL_GPG}" --homedir "${T}/klucze" --batch --quiet --passphrase '' --quick-add-key "${OURS}" ed25519 sign never 2>/dev/null
"${REAL_GPG}" --homedir "${T}/klucze" --batch --quiet --export ours@example.org > "${T}/ours.key"
_fresh; cp "${T}/before.key" "${T}/keyserver"; cat "${T}/other.key" "${T}/ours.key" > "${T}/https"
assert_eq "serwer kluczy nie zna nowego podklucza: zna go zbiór po HTTPS" "accepted" "$(_verify)"
_fresh; cp "${T}/before.key" "${T}/keyserver"
assert_eq "…a gdy zbioru nie ma, nie wiadomo" "refused" "$(_verify)"
assert_eq "…więc plik zostaje" "xz DIGESTS " "$(_left)"
for _list in "strona logowania do sieci" "zbiór bez klucza Gentoo"; do
    _fresh; cp "${T}/before.key" "${T}/keyserver"
    if [[ "${_list}" == strona* ]]; then echo '<html>Zaloguj się</html>' > "${T}/https"; else cp "${T}/other.key" "${T}/https"; fi
    assert_eq "zamiast zbioru ${_list}: to nie jest odpowiedź" "refused" "$(_verify)"
    assert_eq "…więc plik zostaje" "xz DIGESTS " "$(_left)"
done
_fresh; cp "${T}/before.key" "${T}/keyserver"; cat "${T}/other.key" "${T}/before.key" > "${T}/https"
"${REAL_GPG}" --homedir "${T}/root" --batch --quiet --import "${T}/ours.key" 2>/dev/null
assert_eq "podklucz, o którym Gentoo nie wie: kopia na nośniku nie jest już pytana" "refused" "$(_verify)"
rm -rf "${T:?}/root"; mkdir -m 700 "${T}/root"
_fresh; echo podrobiony > "${FILE}"; _digests other "${FAKE}"; cp "${T}/ours.key" "${T}/https"
_refused "obcy klucz, którego nie zna nikt" "not signed"
# timeout zakłada własną grupę procesów: Ctrl-C jej nie obejmuje, a bash czeka na koniec polecenia
_fresh; printf '#!/bin/sh\ncase "$*" in *--recv-keys*) sleep 30 ;; esac\nexec "%s.now" "$@"\n' "${T}/bin/gpg" > "${T}/slow"; chmod +x "${T}/slow"; cp "${T}/bin/gpg" "${T}/bin/gpg.now"; cp "${T}/slow" "${T}/bin/gpg"
cat > "${T}/run.sh" <<RUN
export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" LOG_FILE=/dev/null MOUNTPOINT="${T}/mnt" DRY_RUN=0 NON_INTERACTIVE=1 LIVE_OUTPUT=1 TMPDIR="${T}/tmp" GNUPGHOME="${T}/root" PATH="${T}/bin:\${PATH}"
for m in constants logging utils stage3; do source "\${LIB_DIR}/\${m}.sh"; done
trap 'touch "${T}/stopped"; exit 130' INT
stage3_verify
RUN
# W tle bash wyłącza SIGINT, env go przywraca
setsid env --default-signal=INT bash "${T}/run.sh" >/dev/null 2>&1 & pid=$!
for _ in $(seq 50); do if pgrep -s "${pid}" -x sleep >/dev/null; then break; fi; sleep 0.1; done
kill -INT -- "-${pid}" 2>/dev/null || true; for _ in $(seq 30); do if [[ -e "${T}/stopped" ]]; then break; fi; sleep 0.1; done
assert_eq "przerwanie w trakcie pobierania działa od razu" "tak" "$(if [[ -e "${T}/stopped" ]]; then echo tak; else echo nie; fi)"
pkill -s "${pid}" 2>/dev/null || true; wait "${pid}" 2>/dev/null || true
cp "${T}/bin/gpg.now" "${T}/bin/gpg"; rm -rf "${T:?}/tmp"; mkdir "${T}/tmp"

echo "=== Klucza nie da się pobrać ==="
_fresh; rm "${T}/keyserver"
assert_eq "bez pytania: koniec" "refused" "$(_verify)"
assert_eq "…plik zostaje, nic mu nie zarzucono" "xz DIGESTS " "$(_left)"
_fresh; rm "${T}/keyserver"
assert_eq "z pytaniem: przerwane" "refused" "$(NON_INTERACTIVE=0 _verify)"
assert_eq "…pominąć się nie da" "retry shell log abort" "$(grep -xE 'retry|shell|continue|log|abort' "${T}/menu" | paste -sd' ')"
_fresh; mv "${T}/keyserver" "${T}/later"
assert_eq "…a ponowienie działa, gdy sieć wróci" "accepted" "$(NON_INTERACTIVE=0 ANSWER="mv '${T}/later' '${T}/keyserver'; echo retry" _verify)"
assert_eq "…i nie ostrzega już, że nikt nie odpowiada" "nie" "$(if grep -q 'revoked' "${T}/screen"; then echo tak; else echo nie; fi)"
_fresh; cp "${T}/other.key" "${T}/keyserver"
assert_eq "serwer oddaje inny klucz: to nie jest klucz" "refused" "$(_verify)"

_fresh; rm "${T}/keyserver"; cp "${T}/other.key" "${T}/https"
assert_eq "w zbiorze po HTTPS nie ma naszego klucza" "refused" "$(_verify)"
assert_eq "…to brak klucza, nie zły plik: plik zostaje" "xz DIGESTS " "$(_left)"
# Przerwane w tym miejscu zostawiłoby katalog i dirmngr. Sprząta je pułapka wyjścia instalatora.
_fresh; rm -rf "${T:?}/tmp"; mkdir "${T}/tmp"
( export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" LOG_FILE=/dev/null TMPDIR="${T}/tmp"
  for m in constants logging utils stage3; do source "${LIB_DIR}/${m}.sh"; done
  restore_terminal() { :; }; remove_bundled_gum() { :; }; release_all_untouched() { :; }; release_lock() { :; }
  eval "$(sed -n '/^cleanup() {/,/^}/p' "${SCRIPT_DIR}/install.sh")"
  trap cleanup EXIT
  _STAGE3_KEYRING=$(mktemp -d "${T}/tmp/gentoo-key.XXXXXX"); exit 130 ) >/dev/null 2>&1 || true
assert_eq "Ctrl-C przy pobieraniu klucza: katalog znika" "" "$(find "${T}/tmp" -mindepth 1)"

echo "=== Wznowienie po odmowie ==="
_fresh; echo podrobiony > "${FILE}"; touch "${T}/points/stage3_download" "${T}/mnt/stage3-amd64-desktop-systemd-20261224T000000Z.tar.xz.DIGESTS"; _verify >/dev/null
assert_eq "faza nie jest uznana za zrobioną" "stage3_download" "$(command ls "${T}/points")"
assert_eq "…a pobranie idzie od nowa" "again" "$(
    export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" LOG_FILE=/dev/null CHECKPOINT_DIR="${T}/points" MOUNTPOINT="${T}/mnt"
    for m in constants logging utils; do source "${LIB_DIR}/${m}.sh"; done
    if checkpoint_validate stage3_download; then echo "not again"; else echo again; fi )"

# Punkt stage3_verify nie mówi, o który plik chodziło: starszy, niesprawdzony, byłby rozpakowany
_fresh; mv "${FILE}" "${T}/mnt/stage3-amd64-desktop-systemd-20261224T000000Z.tar.xz"
assert_eq "po starszym, przerwanym pobraniu zostaje tylko nowy plik" "${NAME} ${NAME}.DIGESTS" "$(
    export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" LOG_FILE=/dev/null MOUNTPOINT="${T}/mnt" DRY_RUN=0 NON_INTERACTIVE=1 PATH="${T}/bin:${PATH}"
    for m in constants logging utils stage3; do source "${LIB_DIR}/${m}.sh"; done; touch "${T}/https"
    stage3_get_url() { echo "https://e.org/${NAME}"; }; stage3_download >/dev/null 2>&1; cd "${T}/mnt"; echo stage3-* )"
# _menu <czego wget nie odda> — pozycje menu po nieudanym pobraniu
_menu() {
    _fresh; touch "${T}/https"
    ( export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" LOG_FILE=/dev/null MOUNTPOINT="${T}/mnt" DRY_RUN=0 NON_INTERACTIVE=0 DIALOG_CMD=true PATH="${T}/bin:${PATH}"
      for m in constants logging utils stage3; do source "${LIB_DIR}/${m}.sh"; done
      eval "wget() { [[ \"\${*: -1}\" != *$1 ]] || return 4; command wget \"\$@\"; }"
      dialog_menu() { printf '%s\n' "$@" >> "${T}/menu"; echo abort; }
      stage3_get_url() { echo "https://e.org/${NAME}"; }; stage3_download ) >/dev/null 2>&1 || true
    grep -xE 'retry|shell|continue|log|abort' "${T}/menu" | paste -sd' '
}
assert_eq "nieudanego pobrania pliku nie da się pominąć" "retry shell log abort" "$(_menu .tar.xz)"
assert_eq "…ani pobrania jego sum" "retry shell log abort" "$(_menu .DIGESTS)"

echo "=== Co pominięto, zanim był chroot ==="
# Zewnętrzny proces zapisuje to na nośniku, chroot w /var/log celu. Ostatnie okno ma znać jedno i drugie
_last_window() {
    ( export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" LOG_FILE=/dev/null SKIPPED_LOG="${T}/outer" MOUNTPOINT="${T}/mnt" DRY_RUN=0
      for m in constants logging utils; do source "${LIB_DIR}/${m}.sh"; done
      unmount_filesystems() { :; }; dialog_msgbox() { printf '%b\n' "$2"; }; dialog_yesno() { return 1; }
      eval "$(sed -n '/^run_post_install() {/,/^}/p' "${SCRIPT_DIR}/install.sh")"
      run_post_install ) 2>/dev/null
}
rm -rf "${T:?}/mnt"; mkdir -p "${T}/mnt/var/log"; echo "z nosnika" > "${T}/outer"; echo "z chroota" > "${T}/mnt/var/log/gentoo-installer-skipped.log"
assert_eq "jest w ostatnim oknie" "z chroota z nosnika" "$(_last_window | grep -oE 'z (nosnika|chroota)' | LC_ALL=C sort | paste -sd' ')"
assert_eq "…i w pliku na nowym systemie" "2" "$(wc -l < "${T}/mnt/var/log/gentoo-installer-skipped.log")"
rm "${T}/outer" "${T}/mnt/var/log/gentoo-installer-skipped.log"
assert_eq "nic nie pominięto: ani słowa" "0" "$(_last_window | grep -c SKIPPED || true)"
echo "z chroota" > "${T}/mnt/var/log/gentoo-installer-skipped.log"
assert_eq "tylko w chroocie: jak dotąd" "z chroota" "$(_last_window | grep -oE 'z (nosnika|chroota)' | paste -sd' ')"

assert_eq "nowa instalacja nie bierze listy po poprzedniej próbie" "1" "$(sed -n '/Starting fresh installation/,/else/p' "${SCRIPT_DIR}/tui/progress.sh" | grep -c 'rm -f "${SKIPPED_LOG}"' || true)"

echo "=== Próba na sucho ==="
_fresh; rm "${T}/keyserver" "${FILE}" "${FILE}.DIGESTS"
assert_eq "niczego nie pobiera" "accepted " "$(DRY_RUN=1 _verify) $(cat "${T}/calls" 2>/dev/null || true)"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"
[[ ${FAIL} -eq 0 ]]
