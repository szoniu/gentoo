#!/usr/bin/env bash
# Uruchamia wszystkie testy i zbiera wyniki plików oraz asercji.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Mapa plik:narzędzie dla testów wymagających wersji GNU (script — z util-linux, flagi -qec).
# test_shrink.sh: gałąź z pty woła `timeout … script -qec`; BSD script (macOS) tych flag nie zna.
GNU_REQUIREMENTS=("tests/test_infer_config.sh:sed" "tests/test_resume.sh:stat"
    "tests/test_preflight.sh:date" "tests/test_shrink.sh:timeout" "tests/test_shrink.sh:script")

include_shellcheck=true
for option in "$@"; do
    case "${option}" in
        --no-shellcheck) include_shellcheck=false ;;
        *) echo "Nieznana opcja: ${option}" >&2; exit 2 ;;
    esac
done

cd "${SCRIPT_DIR}"
TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TEMP_DIR}"' EXIT
mkdir -p "${TEMP_DIR}/bin"
for tool in sed stat timeout date; do
    if ! "${tool}" --version 2>/dev/null | grep GNU >/dev/null; then
        if command -v "g${tool}" >/dev/null 2>&1; then
            ln -s "$(command -v "g${tool}")" "${TEMP_DIR}/bin/${tool}"
        fi
    fi
done
export PATH="${TEMP_DIR}/bin:${PATH}"

has_gnu() {
    case "$1" in
        # Bez script test_shrink.sh sam pomija gałąź z pty — przeszkadza tylko obcy script.
        script) ! command -v script >/dev/null 2>&1 || script --version 2>&1 | grep util-linux >/dev/null ;;
        *) "$1" --version 2>/dev/null | grep GNU >/dev/null ;;
    esac
}

files=(tests/test_*.sh)
if ${include_shellcheck}; then files+=(tests/shellcheck.sh); fi
passed=0
failed=0
skipped=0
assertions_passed=0
assertions_failed=0

for file in "${files[@]}"; do
    reason=""
    for requirement in "${GNU_REQUIREMENTS[@]}"; do
        if [[ ${requirement%:*} == "${file}" ]]; then
            tool="${requirement##*:}"
            if ! has_gnu "${tool}"; then
                reason="wymaga GNU ${tool}"
            fi
        fi
    done
    if [[ ${file} == tests/shellcheck.sh ]] && ! command -v shellcheck >/dev/null 2>&1; then
        reason="brak shellcheck"
    fi
    if [[ -n ${reason} ]]; then
        printf '%s: SKIP (%s) [0 s]\n' "${file}" "${reason}"
        (( skipped++ )) || true
        continue
    fi

    log="${TEMP_DIR}/$(basename "${file}").log"
    start=${SECONDS}
    code=0
    bash "${file}" >"${log}" 2>&1 || code=$?
    elapsed=$((SECONDS - start))
    counts=""
    file_failed=0
    while read -r label count; do
        [[ ${count} =~ ^[0-9]+$ ]] || continue
        counts+=" ${label} ${count}"
        if [[ ${label} == Passed: ]]; then
            assertions_passed=$((assertions_passed + count))
        else
            assertions_failed=$((assertions_failed + count))
            file_failed=$((file_failed + count))
        fi
    done < <(awk '/^[[:space:]]*(Passed|Failed):/ {print $1, $2}' "${log}")

    # Kod 0 przy `Failed: N>0` to też FAIL — runner nie polega na tym, że każdy test sam kończy się kodem 1.
    if [[ ${code} -ne 0 || ${file_failed} -gt 0 ]]; then
        status=FAIL
        (( failed++ )) || true
    elif grep -q '^SKIP:' "${log}" && ! grep -q '^[[:space:]]*Passed:' "${log}"; then
        status=SKIP
        (( skipped++ )) || true
    else
        status=PASS
        (( passed++ )) || true
    fi
    printf '%s: %s [%s s]%s\n' "${file}" "${status}" "${elapsed}" "${counts}"
    if [[ ${status} == FAIL ]]; then
        # Najpierw linie asercji FAIL (bywają daleko przed końcem logu), potem ogon logu.
        { grep -E '^[[:space:]]*FAIL' "${log}" || true; } | head -n 20 | sed 's/^/    /'
        echo "    --- ostatnie 20 linii logu ---"
        tail -n 20 "${log}" | sed 's/^/    /'
    elif [[ ${status} == SKIP ]]; then
        grep '^SKIP:' "${log}" | sed 's/^/    /'
    fi
done

echo ""
echo "=== Results ==="
echo "Pliki: PASS=${passed} FAIL=${failed} SKIP=${skipped}"
echo "Asercje: Passed: ${assertions_passed} Failed: ${assertions_failed}"
if [[ ${failed} -gt 0 ]]; then exit 1; fi
exit 0
