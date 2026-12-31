#!/usr/bin/env bash
# tests/test_hardware.sh — Test hardware detection with mock data
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

export _GENTOO_INSTALLER=1
export LIB_DIR="${SCRIPT_DIR}/lib"
export DATA_DIR="${SCRIPT_DIR}/data"
LOG_FILE="$(mktemp "${TMPDIR:-/tmp}/gentoo-test-hardware.XXXXXX")"; export LOG_FILE
: > "${LOG_FILE}"

source "${LIB_DIR}/constants.sh"
source "${LIB_DIR}/logging.sh"
source "${LIB_DIR}/utils.sh"
source "${DATA_DIR}/cpu_march_database.sh"
source "${DATA_DIR}/gpu_database.sh"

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

echo "=== Test: CPU March Database ==="

# Test known CPU entries
assert_eq "AMD Zen 3 Vermeer" "znver3" "${CPU_MARCH_MAP["AuthenticAMD:25:33:33"]:-unknown}"
assert_eq "AMD Zen 4 Genoa" "znver4" "${CPU_MARCH_MAP["AuthenticAMD:25:97:97"]:-unknown}"
assert_eq "Intel Alder Lake" "alderlake" "${CPU_MARCH_MAP["GenuineIntel:6:151:151"]:-unknown}"
assert_eq "Intel Skylake" "skylake" "${CPU_MARCH_MAP["GenuineIntel:6:78:78"]:-unknown}"

# Intel Core Ultra / Core Series 3 era. These four are the ones a wrong guess
# actually hurts, because their model numbers are not ordered by generation.
assert_eq "Intel Arrow Lake-H (0xC5)" "arrowlake" "${CPU_MARCH_MAP["GenuineIntel:6:197:197"]:-unknown}"
assert_eq "Intel Panther Lake-L (0xCC)" "pantherlake" "${CPU_MARCH_MAP["GenuineIntel:6:204:204"]:-unknown}"
assert_eq "Intel Panther Lake-R (0xE5)" "pantherlake" "${CPU_MARCH_MAP["GenuineIntel:6:229:229"]:-unknown}"
assert_eq "Intel Wildcat Lake-L (0xD5, Framework 12)" "pantherlake" "${CPU_MARCH_MAP["GenuineIntel:6:213:213"]:-unknown}"
# Arrow Lake-U is Meteor Lake silicon. Naming it arrowlake would let GCC emit
# AVX-IFMA / AVX-VNNI-INT8 / CMPCCXADD that this CPU does not implement.
assert_eq "Intel Arrow Lake-U (0xB5) is NOT arrowlake" "meteorlake" "${CPU_MARCH_MAP["GenuineIntel:6:181:181"]:-unknown}"

echo ""
echo "=== Test: CPU March Fallback Ladder (unknown models) ==="

assert_eq "Wildcat Lake resolves via table" "pantherlake" "$(lookup_cpu_march GenuineIntel 6 213)"
# 0xB5=181 sits BELOW Raptor Lake's 0xBA=186 — proof the ladder is not a
# simple "bigger model = newer CPU" rule.
assert_eq "Ladder: model 182 -> meteorlake" "meteorlake" "$(lookup_cpu_march GenuineIntel 6 182)"
assert_eq "Ladder: model 187 -> raptorlake" "raptorlake" "$(lookup_cpu_march GenuineIntel 6 187)"
assert_eq "Ladder: model 200 -> arrowlake" "arrowlake" "$(lookup_cpu_march GenuineIntel 6 200)"
assert_eq "Ladder: model 210 -> pantherlake" "pantherlake" "$(lookup_cpu_march GenuineIntel 6 210)"
# Beyond everything we can name, stop guessing and let GCC read CPUID.
assert_eq "Ladder: unknown future Intel -> native" "native" "$(lookup_cpu_march GenuineIntel 6 250)"
assert_eq "Ladder: unknown future AMD -> native" "native" "$(lookup_cpu_march AuthenticAMD 27 1)"
assert_eq "Ladder: known AMD family 25 -> znver3" "znver3" "$(lookup_cpu_march AuthenticAMD 25 200)"
assert_eq "Unknown vendor -> x86-64" "x86-64" "$(lookup_cpu_march SomethingElse 6 1)"

echo ""
echo "=== Test: Atom cores have no AVX, whatever their number is (gentoo#10) ==="
# Their model numbers lie between those of the Core line, and the ladder gave them the
# instructions of a Core: SIGILL in the first program built that uses them.
while read -r model march name; do
    assert_eq "${name} (${model})" "${march}" "$(lookup_cpu_march GenuineIntel 6 "${model}")"
done <<'ATOM'
55 silvermont Bay Trail
76 silvermont Cherry Trail, Braswell
77 silvermont Avoton
92 goldmont Apollo Lake
95 goldmont Denverton
122 goldmont-plus Gemini Lake
134 tremont Snow Ridge
138 tremont Lakefield
150 tremont Elkhart Lake
156 tremont Jasper Lake
190 alderlake Alder Lake-N, N100
ATOM

echo ""
echo "=== Test: the -march has to fit the processor, not only the compiler ==="
# _march <march in make.conf> <instructions of this processor> — what make.conf says after
# the check. The gcc here accepts every name but "unknown-cpu", as the real one does: it
# compiles for a processor that it is not running on.
source "${LIB_DIR}/portage.sh"
MT="$(mktemp -d)"
cat > "${MT}/gcc" <<'GCC'
#!/bin/bash
for a in "$@"; do case "$a" in
    -march=*) m="${a#-march=}" ;;
    -dM) dm=1 ;;
    -) cat >/dev/null ;;      # the program comes on stdin; left unread, a slow echo breaks the pipe
esac; done
base="SSE SSE2"; v2="${base} SSE3 SSSE3 SSE4_1 SSE4_2 POPCNT"
case "${m}" in
    unknown-cpu) exit 1 ;;
    native) if [[ -z "${CPU_HAS}" ]]; then exit 1; fi; has="${CPU_HAS}" ;;
    x86-64) has="${base}" ;;  x86-64-v2) has="${v2}" ;;
    x86-64-v3|haswell) has="${v2} AVX AVX2 BMI BMI2 FMA" ;;
    tremont) has="${v2} MOVBE AES SHA GFNI SGX" ;;
    skylake) has="${v2} AVX AVX2 BMI BMI2 FMA SGX XSAVES" ;;
    tigerlake) has="${v2} AVX AVX2 BMI BMI2 FMA AVX512F SGX KL" ;;
esac
if [[ -n "${dm}" ]]; then
    echo "#define __${m//-/_}__ 1"; echo "#define __tune_${m}__ 1"; echo "#define __GNUC__ 15"
    for f in ${has}; do echo "#define __${f}__ 1"; done
fi
GCC
chmod +x "${MT}/gcc"
_march() {
    ( export CPU_HAS="$2" MAKE_CONF="${MT}/make.conf" PATH="${MT}:${PATH}"
      printf 'COMMON_FLAGS="-march=%s -O2 -pipe"\nCFLAGS="${COMMON_FLAGS}"\n' "$1" > "${MAKE_CONF}"
      portage_validate_march >/dev/null 2>&1 || true
      sed -n 's/^COMMON_FLAGS="-march=\([^ ]*\) .*/\1/p' "${MAKE_CONF}" )
}
V2="SSE SSE2 SSE3 SSSE3 SSE4_1 SSE4_2 POPCNT"
assert_eq "an Atom named after a Core" "native" "$(_march tigerlake "${V2} MOVBE AES SHA GFNI")"
assert_eq "…and after an older one" "native" "$(_march skylake "${V2} MOVBE AES SHA")"
assert_eq "its own name stays" "tremont" "$(_march tremont "${V2} MOVBE AES SHA GFNI")"
assert_eq "AVX hidden by the hypervisor or the firmware" "native" "$(_march skylake "${V2} MOVBE")"
assert_eq "SGX and Key Locker switched off in the firmware are no reason" "tigerlake" \
    "$(_march tigerlake "${V2} AVX AVX2 BMI BMI2 FMA AVX512F")"
assert_eq "a name this GCC does not know" "native" "$(_march unknown-cpu "${V2} AVX AVX2")"
assert_eq "native cannot be asked: the name stays, as before" "skylake" "$(_march skylake "")"
rm -rf "${MT}"

echo ""
echo "=== Test: NVIDIA GPU Generation Detection ==="

assert_eq "Turing device" "turing" "$(nvidia_generation "1e82")"
assert_eq "Ampere device" "ampere" "$(nvidia_generation "2204")"
assert_eq "Ada device" "ada" "$(nvidia_generation "2704")"
# AD102 = RTX 4090. The old 0x2700 threshold called it Ampere (Forgejo #3).
assert_eq "Ada AD102 / RTX 4090 (2684)" "ada" "$(nvidia_generation "2684")"
assert_eq "Ampere GA107 (25a0) still ampere" "ampere" "$(nvidia_generation "25a0")"
assert_eq "Blackwell device" "blackwell" "$(nvidia_generation "2904")"
assert_eq "Pre-Turing device" "pre-turing" "$(nvidia_generation "1b80")"

echo ""
echo "=== Test: NVIDIA Open Kernel Support ==="

nvidia_supports_open_kernel "2704" && result="yes" || result="no"
assert_eq "Ada supports open kernel" "yes" "${result}"

nvidia_supports_open_kernel "1b80" && result="yes" || result="no"
assert_eq "Pascal doesn't support open kernel" "no" "${result}"

nvidia_prefers_open_kernel "2704" && result="yes" || result="no"
assert_eq "Ada prefers open kernel" "yes" "${result}"

nvidia_prefers_open_kernel "1e82" && result="yes" || result="no"
assert_eq "Turing doesn't prefer open kernel" "no" "${result}"

echo ""
echo "=== Test: GPU Recommendation ==="

rec=$(get_gpu_recommendation "10de" "2704")
assert_eq "NVIDIA recommendation" "nvidia-drivers|nvidia|yes" "${rec}"

rec=$(get_gpu_recommendation "1002" "7340")
assert_eq "AMD recommendation" "amdgpu|amdgpu radeonsi|no" "${rec}"

rec=$(get_gpu_recommendation "8086" "9a49")
assert_eq "Intel recommendation" "intel-media-driver|intel|no" "${rec}"

# Cleanup
rm -f "${LOG_FILE}"

echo ""
echo "=== Results ==="
echo "Passed: ${PASS}"
echo "Failed: ${FAIL}"

[[ ${FAIL} -eq 0 ]] && exit 0 || exit 1
