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

echo "=== Skąd jest stage3 (gentoo#14) ==="
LISTA=latest-stage3-amd64-desktop-openrc.txt
# Ta lista jest dla OpenRC, więc i plik
NAME="${NAME/systemd/openrc}"
SCIEZKA="20261231T001550Z/${NAME}"
# Serwery są katalogami: ${T}/net/<nazwa>/releases/amd64/autobuilds. Czego w nich nie ma, tego
# serwer nie oddaje. wget albo curl, zależnie od tego, co jest na nośniku.
cat > "${T}/bin/fetch" <<STUB
#!/usr/bin/env bash
echo "\${0##*/} \$*" >> "${T}/calls"
for a in "\$@"; do case "\$a" in http*) url="\$a" ;; esac; done
while [[ \$# -gt 0 ]]; do case "\$1" in -O|-o) out="\$2" ;; esac; shift; done
f="${T}/net/\${url#*://}"; if [[ "\$url" == *service-keys* ]]; then f="${T}/https"; fi
[[ -e "\$f" ]] || exit 8
cp "\$f" "\$out"
STUB
chmod +x "${T}/bin/fetch"; cp "${T}/bin/fetch" "${T}/bin/wget"
# _serve <serwer> <ile dni ma lista> [klucz] — wystawia listę, plik i sumy. Stara lista ma też stary plik
_serve() {
    local d="${T}/net/$1/releases/amd64/autobuilds" SCIEZKA="${SCIEZKA}"
    if [[ "$2" -gt 60 || -n "${3:-}" ]]; then SCIEZKA="${SCIEZKA//20261231/20251124}"; fi
    mkdir -p "${d}/${SCIEZKA%/*}"
    printf '# Latest as of ...\n# ts=%s\n%s 910851796\n' "$(( $(date +%s) - $2 * 86400 ))" "${SCIEZKA}" |
        "${REAL_GPG}" --homedir "${T}/klucze" --batch --quiet --yes -u "${3:-ours}@example.org" --clearsign -o "${d}/${LISTA}" 2>/dev/null
    echo "stage3 z $1" > "${d}/${SCIEZKA}"; echo "sumy z $1" > "${d}/${SCIEZKA}.DIGESTS"
}
# _get [MIRROR_URL] — faza pobierania; wypisuje kod i skąd jest plik
_get() {
    set +e
    ( set -euo pipefail; shopt -s inherit_errexit
      export _GENTOO_INSTALLER=1 LIB_DIR="${SCRIPT_DIR}/lib" DATA_DIR="${SCRIPT_DIR}/data" LOG_FILE="${T}/log" SKIPPED_LOG="${T}/skipped" MOUNTPOINT="${T}/mnt" \
          TMPDIR="${T}/tmp" GNUPGHOME="${T}/root" NON_INTERACTIVE="${NON_INTERACTIVE:-1}" DRY_RUN=0 DIALOG_CMD=true INIT_SYSTEM=openrc MIRROR_URL="${1:-}" PATH="${T}/bin:${PATH}"
      : > "${T}/log"
      # NOT_BEFORE: starsze niż instalator nie przechodzą nigdy; tu domyślnie wyłączone, żeby było widać resztę
      source <(sed "s/^readonly GENTOO_GPG_KEY=.*/readonly GENTOO_GPG_KEY=${OURS}/; s/^readonly STAGE3_NOT_BEFORE=.*/readonly STAGE3_NOT_BEFORE=${NOT_BEFORE:-0}/" "${LIB_DIR}/constants.sh")
      for m in logging utils stage3; do source "${LIB_DIR}/${m}.sh"; done
      trap stage3_drop_keyring EXIT; eval "${FIRST:-}"
      dialog_menu() { printf '%s\n' "$@" >> "${T}/menu"; echo abort; }
      stage3_download; eval "${THEN:-}"
    ) >"${T}/screen" 2>&1
    local rc=$?; set -e
    echo "${rc} $(cat "${T}/mnt/${NAME}" 2>/dev/null || true)|$(cat "${T}/mnt/${NAME}.DIGESTS" 2>/dev/null || true)"
}
_net() { _fresh; rm -rf "${T:?}/net" "${T:?}/mnt"; mkdir -p "${T}/mnt"; }
D=distfiles.gentoo.org; M=lustro.example.org/gentoo
_net; _serve "${D}" 1; _serve "${M}" 1
assert_eq "z serwera wybranego w kreatorze" "0 stage3 z ${M}|sumy z ${M}" "$(_get "https://${M}")"
assert_eq "…a distfiles nie jest pytane" "0" "$(grep -c "${D}" "${T}/calls" || true)"
assert_eq "…także z ukośnikiem na końcu" "0 stage3 z ${M}|sumy z ${M}" "$(_get "https://${M}/")"
assert_eq "…a adres jest bez podwójnego" "0" "$(grep -c 'gentoo//' "${T}/calls" || true)"
assert_eq "bez wyboru: distfiles" "0 stage3 z ${D}|sumy z ${D}" "$(_get "")"
_net; _serve "${D}" 1
assert_eq "wybrany serwer nie odpowiada: distfiles, bez pytania" "0 stage3 z ${D}|sumy z ${D}" "$(_get "https://${M}")"
_net; _serve "${D}" 1; _serve "${M}" 1; rm "${T}/net/${M}/releases/amd64/autobuilds/${SCIEZKA}"
assert_eq "ma listę, a pliku jeszcze nie: plik z distfiles" "0 stage3 z ${D}|sumy z ${M}" "$(_get "https://${M}")"
_net; _serve "${D}" 1; _serve "${M}" 400
assert_eq "podaje wydanie sprzed roku, prawdziwie podpisane: nie bierze go" "0 stage3 z ${D}|sumy z ${D}" "$(_get "https://${M}")"
_net; _serve "${D}" 1; _serve "${M}" 1 other; cat "${T}/other.key" "${T}/ours.key" > "${T}/keyserver"
assert_eq "lista podpisana obcym kluczem: nie bierze jej" "0 stage3 z ${D}|sumy z ${D}" "$(_get "https://${M}")"
_net; _serve "${D}" 1; _serve "${M}" 1; rm "${T}/net/${M}/releases/amd64/autobuilds/${SCIEZKA}"*; sed -i "s|^# ts=|zly/../stage3-amd64-x.tar.xz 1\n&|" "${T}/net/${M}/releases/amd64/autobuilds/${LISTA}"
assert_eq "lista zmieniona po podpisaniu: nie bierze jej" "0 stage3 z ${D}|sumy z ${D}" "$(_get "https://${M}")"
_net; _serve "${D}" 1; SCIEZKA="${SCIEZKA//desktop-openrc/hardened-openrc}" _serve "${M}" 1
assert_eq "podaje listę innego wydania pod tą nazwą, też podpisaną: nie bierze go" "0 stage3 z ${D}|sumy z ${D}" "$(rm -rf "${T}/net/${M}/releases/amd64/autobuilds/${SCIEZKA}"*; _get "https://${M}")"
# Zegar cofnięty do dnia starej listy: według niego jest świeża
_net; _serve "${D}" 1; _serve "${M}" 400
assert_eq "stara lista i cofnięty zegar: starsza niż instalator nie przechodzi nigdy" "0" "$(NOT_BEFORE=1796083200 FIRST='date() { if [[ "$*" == +%s ]]; then echo $(( $(command date +%s) - 399 * 86400 )); else command date "$@"; fi; }' _get "https://${M}" >/dev/null; command ls "${T}/mnt" | grep -c 20251124 || true)"
_net; _serve "${D}" 1
assert_eq "lista z przyszłości: zegar się spóźnia, zatrzymuje się z tym powodem" "1 | tak" \
    "$(FIRST='date() { if [[ "$*" == +%s ]]; then echo $(( $(command date +%s) - 10 * 86400 )); else command date "$@"; fi; }' _get "") $(if grep -q 'newer than the clock' "${T}/log"; then echo tak; else echo nie; fi)"
_net; _serve "${D}" 400
assert_eq "wszędzie tylko stare: zatrzymuje się" "1 |" "$(_get "")"
assert_eq "…z powodem, w którym jest zegar" "tak" "$(if grep -q 'days old.*clock' "${T}/log"; then echo tak; else echo nie; fi)"
_net
assert_eq "nic nie odpowiada: menu bez \"continue\"" "1 | retry shell log abort" "$(NON_INTERACTIVE=0 _get "https://${M}") $(grep -xE 'retry|shell|continue|log|abort' "${T}/menu" | paste -sd' ')"
_net; _serve "${D}" 1; rm "${T}/net/${D}/releases/amd64/autobuilds/${SCIEZKA}.DIGESTS"
assert_eq "bez sum: to samo" "1 stage3 z ${D}| retry shell log abort" "$(NON_INTERACTIVE=0 _get "") $(grep -xE 'retry|shell|continue|log|abort' "${T}/menu" | paste -sd' ')"
_net; _serve "${D}" 1; echo stary > "${T}/mnt/stage3-amd64-desktop-systemd-20261224T000000Z.tar.xz"
_get "" >/dev/null
assert_eq "po starszym, przerwanym pobraniu zostaje tylko nowy plik" "${NAME} ${NAME}.DIGESTS" "$(cd "${T}/mnt"; echo stage3-*)"
# Serwer przyjmuje połączenie i milczy. Limit czasu ma zatrzymać samo pobieranie, a nie tylko
# powłokę nad nim: sierota trzymała potok do tee i faza czekała dalej
_net; _serve "${D}" 1; mv "${T}/bin/wget" "${T}/bin/wget.off"
printf '#!/usr/bin/env bash\nif [[ "$*" == *lustro* ]]; then exec sleep 25; fi\nexec "%s/bin/wget.off" "$@"\n' "${T}" > "${T}/bin/wget"; chmod +x "${T}/bin/wget"; _t0=${SECONDS}
assert_eq "wybrany serwer milczy: po limicie czasu distfiles" "0 stage3 z ${D}|sumy z ${D}" \
    "$(FIRST='LIVE_OUTPUT=1; eval "$(declare -f _stage3_within _stage3_find | sed "s/_stage3_within 60/_stage3_within 1/")"; eval "$(declare -f _stage3_fetch | sed "s|< <(_stage3_bases)|< <(_stage3_bases \| tail -1)|")"' _get "https://${M}")"
assert_eq "…a nie po końcu tego, co miało być zatrzymane" "tak" "$(if (( SECONDS - _t0 < 12 )); then echo tak; else echo "nie, $(( SECONDS - _t0 )) s"; fi)"
mv "${T}/bin/wget.off" "${T}/bin/wget"
# Dobra lista, a plik do połowy: --resume pobierałoby go w kółko z tego samego serwera
_net; _serve "${D}" 1; _serve "${M}" 1
assert_eq "plik z wybranego serwera nie zgadza się z sumą: następnym razem distfiles" "1 0 stage3 z ${D}|sumy z ${D}" \
    "$(FIRST='CHECKPOINT_DIR="${T}/points"' THEN=stage3_verify _get "https://${M}" | cut -d' ' -f1) $(FIRST='CHECKPOINT_DIR="${T}/points"' _get "https://${M}")"
_net; _serve "${D}" 1; _get "" >/dev/null
assert_eq "…a bez wybranego serwera nic się nie zmienia" "0 stage3 z ${D}|sumy z ${D}" "$(_get "")"
_net; _serve "${D}" 1; d="${T}/net/${D}/releases/amd64/autobuilds"; printf '# Latest as of ...\n%s 1\n' "${SCIEZKA}" | "${REAL_GPG}" --homedir "${T}/klucze" --batch --quiet --yes -u ours@example.org --clearsign -o "${d}/${LISTA}" 2>/dev/null
assert_eq "lista bez daty: powód jest w logu, nie wiek 20 tysięcy dni" "1 | 1" "$(_get "") $(grep -c 'no date' "${T}/log" || true)"
_net; _serve "${D}" 40; _serve "${M}" 40
assert_eq "40 dni: od wybranego serwera za stara, od Gentoo jeszcze nie" "0 stage3 z ${D}|sumy z ${D}" "$(rm -rf "${T}/net/${M}/releases/amd64/autobuilds/2"*; _get "https://${M}")"
assert_eq "…więc lista jest od Gentoo" "1" "$(grep -c "${D}.*${LISTA}" "${T}/calls" || true)"
# Gdy pobierano listę, nikt nie odpowiadał i klucz jest z nośnika. Potem sieć wróciła
_net; _serve "${D}" 1; mv "${T}/keyserver" "${T}/pozniej"; "${REAL_GPG}" --homedir "${T}/root" --batch --quiet --import "${T}/ours.key" 2>/dev/null
THEN='mv "${T}/pozniej" "${T}/keyserver"; : > "${T}/calls"; stage3_verify || true' _get "" >/dev/null
assert_eq "klucz z nośnika przy liście: przy sumach serwer kluczy jest pytany jeszcze raz" "1" "$(grep -c -- '--recv-keys' "${T}/calls" || true)"
# Nie odpowiada też za drugim razem. Klucz jest już w pęku, więc sumy się zgadzają, ale nikt nie
# potwierdził, że nie został odwołany
_net; _serve "${D}" 1; mv "${T}/keyserver" "${T}/pozniej"; : > "${T}/skipped.log"; d="${T}/net/${D}/releases/amd64/autobuilds/${SCIEZKA}"
printf '# SHA512 HASH\n%s  %s\n' "$(sha512sum "${d}" | cut -d' ' -f1)" "${SCIEZKA##*/}" | "${REAL_GPG}" --homedir "${T}/klucze" --batch --quiet --yes -u ours@example.org --clearsign -o "${d}.DIGESTS" 2>/dev/null
assert_eq "klucz tylko z tego komputera: plik z dobrymi sumami przechodzi" "0" "$(THEN='SKIPPED_LOG="${T}/skipped.log"; : > "${T}/calls"; stage3_verify' _get "" | head -1 | cut -d' ' -f1)"
assert_eq "nie odpowiada oba razy: mówi o tym od razu i na końcu" "1 1" \
    "$(grep -c 'could not be asked whether' "${T}/log" || true) $(grep -c 'has been revoked' "${T}/skipped.log" || true)"
assert_eq "…a drugie źródło klucza też jest pytane" "tak" "$(grep -q 'service-keys' "${T}/calls" && echo tak || echo nie)"
mv "${T}/pozniej" "${T}/keyserver"
rm -rf "${T:?}/root"; mkdir -m 700 "${T}/root"
_net; _serve "${D}" 1; mv "${T}/bin/wget" "${T}/bin/wget.off"; cp "${T}/bin/fetch" "${T}/bin/curl"
assert_eq "nośnik bez wget (Arch): curl" "0 stage3 z ${D}|sumy z ${D}" "$(FIRST='command() { [[ "$*" != "-v wget" ]] && builtin command "$@"; }; export -f command' _get "")"
assert_eq "…strona błędu nie jest plikiem (-f)" "0" "$(awk '/^curl/ && !/^curl -[a-zA-Z]*f/ { n++ } END { print n + 0 }' "${T}/calls")"
mv "${T}/bin/wget.off" "${T}/bin/wget"; rm "${T}/bin/curl"
_net; _serve "${D}" 1; THEN='stage3_verify || true' _get "" >/dev/null
assert_eq "klucz pobrany do listy wystarcza też na sumy: serwer kluczy pytany raz" "1" "$(grep -c -- '--recv-keys' "${T}/calls" || true)"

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
