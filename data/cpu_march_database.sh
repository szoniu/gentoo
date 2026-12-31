#!/usr/bin/env bash
# cpu_march_database.sh — Map CPU vendor:family:model to -march= flags
source "${LIB_DIR}/protection.sh"

# Format: "vendor:family:model_range_start:model_range_end" -> "march_flag"
# Based on GCC documentation and Gentoo wiki
declare -A CPU_MARCH_MAP

# AMD Zen family (family 23 = 0x17)
CPU_MARCH_MAP["AuthenticAMD:23:1:1"]="znver1"       # Zen 1 (Ryzen 1000, EPYC 7001)
CPU_MARCH_MAP["AuthenticAMD:23:8:8"]="znver1"       # Zen+ (Ryzen 2000)
CPU_MARCH_MAP["AuthenticAMD:23:17:17"]="znver1"     # Zen (Raven Ridge)
CPU_MARCH_MAP["AuthenticAMD:23:24:24"]="znver1"     # Zen+ (Picasso)
CPU_MARCH_MAP["AuthenticAMD:23:49:49"]="znver2"     # Zen 2 (Rome)
CPU_MARCH_MAP["AuthenticAMD:23:71:71"]="znver2"     # Zen 2 (Matisse)
CPU_MARCH_MAP["AuthenticAMD:23:96:96"]="znver2"     # Zen 2 (Renoir)
CPU_MARCH_MAP["AuthenticAMD:23:104:104"]="znver2"   # Zen 2 (Lucienne)
CPU_MARCH_MAP["AuthenticAMD:23:113:113"]="znver2"   # Zen 2 (Van Gogh)
CPU_MARCH_MAP["AuthenticAMD:23:144:144"]="znver2"   # Zen 2 (Mendocino)

# AMD Zen 3/4/5 family (family 25 = 0x19)
CPU_MARCH_MAP["AuthenticAMD:25:1:1"]="znver3"       # Zen 3 (Milan)
CPU_MARCH_MAP["AuthenticAMD:25:8:8"]="znver3"       # Zen 3 (Chagall)
CPU_MARCH_MAP["AuthenticAMD:25:33:33"]="znver3"     # Zen 3 (Vermeer)
CPU_MARCH_MAP["AuthenticAMD:25:44:44"]="znver3"     # Zen 3+ (Rembrandt)
CPU_MARCH_MAP["AuthenticAMD:25:48:48"]="znver3"     # Zen 3 (Cezanne)
CPU_MARCH_MAP["AuthenticAMD:25:50:50"]="znver3"     # Zen 3 (Barcelo)
CPU_MARCH_MAP["AuthenticAMD:25:80:80"]="znver3"     # Zen 3 (Badami)
CPU_MARCH_MAP["AuthenticAMD:25:97:97"]="znver4"     # Zen 4 (Genoa)
CPU_MARCH_MAP["AuthenticAMD:25:116:116"]="znver4"   # Zen 4 (Phoenix)
CPU_MARCH_MAP["AuthenticAMD:25:117:117"]="znver4"   # Zen 4 (Phoenix2)

# AMD Zen 5 family (family 26 = 0x1A)
CPU_MARCH_MAP["AuthenticAMD:26:32:32"]="znver5"     # Zen 5 (Turin)
CPU_MARCH_MAP["AuthenticAMD:26:36:36"]="znver5"     # Zen 5 (Strix Point)

# Intel Core (family 6)
CPU_MARCH_MAP["GenuineIntel:6:42:42"]="sandybridge"
CPU_MARCH_MAP["GenuineIntel:6:45:45"]="sandybridge"
CPU_MARCH_MAP["GenuineIntel:6:58:58"]="ivybridge"
CPU_MARCH_MAP["GenuineIntel:6:62:62"]="ivybridge"
CPU_MARCH_MAP["GenuineIntel:6:60:60"]="haswell"
CPU_MARCH_MAP["GenuineIntel:6:63:63"]="haswell"
CPU_MARCH_MAP["GenuineIntel:6:69:69"]="haswell"
CPU_MARCH_MAP["GenuineIntel:6:70:70"]="haswell"
CPU_MARCH_MAP["GenuineIntel:6:61:61"]="broadwell"
CPU_MARCH_MAP["GenuineIntel:6:71:71"]="broadwell"
CPU_MARCH_MAP["GenuineIntel:6:79:79"]="broadwell"
CPU_MARCH_MAP["GenuineIntel:6:86:86"]="broadwell"
CPU_MARCH_MAP["GenuineIntel:6:78:78"]="skylake"
CPU_MARCH_MAP["GenuineIntel:6:94:94"]="skylake"
CPU_MARCH_MAP["GenuineIntel:6:85:85"]="skylake-avx512"
CPU_MARCH_MAP["GenuineIntel:6:142:142"]="skylake"   # Kaby/Coffee/Whiskey/Amber/Comet Lake
CPU_MARCH_MAP["GenuineIntel:6:158:158"]="skylake"   # Kaby/Coffee Lake
CPU_MARCH_MAP["GenuineIntel:6:165:165"]="skylake"   # Comet Lake
CPU_MARCH_MAP["GenuineIntel:6:166:166"]="skylake"   # Comet Lake
CPU_MARCH_MAP["GenuineIntel:6:106:106"]="icelake-server"
CPU_MARCH_MAP["GenuineIntel:6:108:108"]="icelake-server"
CPU_MARCH_MAP["GenuineIntel:6:125:125"]="icelake-client"
CPU_MARCH_MAP["GenuineIntel:6:126:126"]="icelake-client"
CPU_MARCH_MAP["GenuineIntel:6:140:140"]="tigerlake"
CPU_MARCH_MAP["GenuineIntel:6:141:141"]="tigerlake"
CPU_MARCH_MAP["GenuineIntel:6:143:143"]="sapphirerapids"
CPU_MARCH_MAP["GenuineIntel:6:151:151"]="alderlake"
CPU_MARCH_MAP["GenuineIntel:6:154:154"]="alderlake"
CPU_MARCH_MAP["GenuineIntel:6:183:183"]="raptorlake"
CPU_MARCH_MAP["GenuineIntel:6:186:186"]="raptorlake"
CPU_MARCH_MAP["GenuineIntel:6:191:191"]="raptorlake"
CPU_MARCH_MAP["GenuineIntel:6:170:170"]="meteorlake"   # Meteor Lake (Core Ultra 1xxH, ROG Zephyrus G16 GU605 2024)
CPU_MARCH_MAP["GenuineIntel:6:197:197"]="arrowlake"    # Arrow Lake-H (0xC5)
CPU_MARCH_MAP["GenuineIntel:6:198:198"]="arrowlake"    # Arrow Lake-S/HX (0xC6)
CPU_MARCH_MAP["GenuineIntel:6:189:189"]="lunarlake"    # Lunar Lake (Core Ultra 2xxV, 0xBD)
# Arrow Lake-U (0xB5) is NOT -march=arrowlake. It is a Meteor Lake refresh: the
# same Redwood Cove compute tile, without the AVX-IFMA / AVX-VNNI-INT8 /
# AVX-NE-CONVERT / CMPCCXADD that GCC's "arrowlake" implies. Naming it arrowlake
# would let GCC emit instructions this CPU does not have (SIGILL at runtime, in
# a random package, hours into an @world build). The model ladder below happens
# to land it on meteorlake already; this entry makes that deliberate rather than
# accidental, so nobody "fixes" it into arrowlake later.
CPU_MARCH_MAP["GenuineIntel:6:181:181"]="meteorlake"   # Arrow Lake-U (0xB5)
# Panther Lake / Wildcat Lake (Cougar Cove P + Darkmont LP-E, Intel 18A).
# GCC maps -march=wildcatlake onto PROCESSOR_PANTHERLAKE with the identical
# PTA_PANTHERLAKE feature mask, so pantherlake is the same code — and it is
# accepted by GCC 14 as well, while "wildcatlake" needs GCC 16. Note
# PTA_PANTHERLAKE = PTA_ARROWLAKE_S & ~(PTA_KL | PTA_WIDEKL): these parts
# DROPPED Key Locker, which is why arrowlake is the wrong name for them.
CPU_MARCH_MAP["GenuineIntel:6:204:204"]="pantherlake"  # Panther Lake-L (0xCC)
CPU_MARCH_MAP["GenuineIntel:6:213:213"]="pantherlake"  # Wildcat Lake-L (0xD5, Core Series 3 — Framework 12)
CPU_MARCH_MAP["GenuineIntel:6:229:229"]="pantherlake"  # Panther Lake-R (0xE5)

# Atom cores. Their model numbers lie between those of the Core line, so the ladder below
# took them for a Core and gave them AVX2 or AVX-512, which they do not have (gentoo#10).
# airmont is silvermont to GCC, gracemont is alderlake.
CPU_MARCH_MAP["GenuineIntel:6:55:55"]="silvermont"     # Bay Trail (0x37)
CPU_MARCH_MAP["GenuineIntel:6:74:74"]="silvermont"     # Merrifield (0x4A)
CPU_MARCH_MAP["GenuineIntel:6:76:76"]="silvermont"     # Cherry Trail, Braswell (0x4C)
CPU_MARCH_MAP["GenuineIntel:6:77:77"]="silvermont"     # Avoton (0x4D)
CPU_MARCH_MAP["GenuineIntel:6:90:90"]="silvermont"     # Moorefield (0x5A)
CPU_MARCH_MAP["GenuineIntel:6:93:93"]="silvermont"     # SoFIA (0x5D)
CPU_MARCH_MAP["GenuineIntel:6:92:92"]="goldmont"       # Apollo Lake (0x5C)
CPU_MARCH_MAP["GenuineIntel:6:95:95"]="goldmont"       # Denverton (0x5F)
CPU_MARCH_MAP["GenuineIntel:6:122:122"]="goldmont-plus" # Gemini Lake (0x7A)
CPU_MARCH_MAP["GenuineIntel:6:134:134"]="tremont"      # Snow Ridge (0x86)
CPU_MARCH_MAP["GenuineIntel:6:138:138"]="tremont"      # Lakefield (0x8A)
CPU_MARCH_MAP["GenuineIntel:6:150:150"]="tremont"      # Elkhart Lake (0x96)
CPU_MARCH_MAP["GenuineIntel:6:156:156"]="tremont"      # Jasper Lake (0x9C)
CPU_MARCH_MAP["GenuineIntel:6:190:190"]="alderlake"    # Alder Lake-N, N100 (0xBE)

# lookup_cpu_march — Find -march flag for current CPU
# Returns march flag or "x86-64" as fallback
#
# Optional args (vendor family model) override /proc/cpuinfo. Only the tests
# use them: the model-number ladder below is the part most likely to be wrong
# for a CPU nobody owns yet, and there is no other way to exercise it without
# the hardware in hand.
lookup_cpu_march() {
    local vendor family model
    if [[ $# -eq 3 ]]; then
        vendor="$1"; family="$2"; model="$3"
    else
        vendor=$(grep -m1 'vendor_id' /proc/cpuinfo 2>/dev/null | awk '{print $NF}') || vendor="unknown"
        family=$(grep -m1 'cpu family' /proc/cpuinfo 2>/dev/null | awk '{print $NF}') || family="0"
        model=$(grep -m1 '^model[[:space:]]' /proc/cpuinfo 2>/dev/null | awk '{print $NF}') || model="0"
    fi

    local key="${vendor}:${family}:${model}:${model}"

    if [[ -n "${CPU_MARCH_MAP[${key}]+x}" ]]; then
        echo "${CPU_MARCH_MAP[${key}]}"
        return 0
    fi

    # Fallback: try generic Zen/Intel detection
    if [[ "${vendor}" == "AuthenticAMD" ]]; then
        case "${family}" in
            23) echo "znver1" ;;
            25) echo "znver3" ;;
            26) echo "znver5" ;;
            # Same reasoning as the Intel ladder below: a family newer than
            # anything here is a CPU we cannot name, so let GCC read CPUID
            # instead of guessing a znver level that may not fit.
            *)  if (( family > 26 )); then echo "native"; else echo "x86-64"; fi ;;
        esac
    elif [[ "${vendor}" == "GenuineIntel" ]]; then
        # Intel model IDs are NOT monotonic across generations — Arrow Lake-U is
        # 0xB5 (181), NUMERICALLY OLDER than Raptor Lake's 0xBA (186). So this
        # ladder is a best-effort for gaps in the table above, never a rule.
        #
        # Above the newest model we know by name we stop guessing and hand the
        # decision to GCC: -march=native resolves from CPUID feature bits on the
        # machine we are actually compiling on, so it cannot invent instructions
        # the CPU lacks. A guessed name can — "arrowlake" on a Panther/Wildcat
        # Lake would enable Key Locker, which those parts removed.
        # Trade-off: a -march=native system is tied to this CPU. Moving the disk
        # to an older machine means rebuilding @world. That is the right price
        # for not shipping a SIGILL, and it only ever applies to a CPU this
        # database has never heard of.
        if (( model > 229 )); then
            echo "native"
        elif (( model >= 204 )); then
            echo "pantherlake"
        elif (( model >= 197 )); then
            echo "arrowlake"
        elif (( model >= 189 )); then
            echo "lunarlake"
        elif (( model >= 183 )); then
            echo "raptorlake"
        elif (( model >= 170 )); then
            echo "meteorlake"
        elif (( model >= 151 )); then
            echo "alderlake"
        elif (( model >= 140 )); then
            echo "tigerlake"
        elif (( model >= 125 )); then
            echo "icelake-client"
        elif (( model >= 78 )); then
            echo "skylake"
        elif (( model >= 61 )); then
            echo "broadwell"
        elif (( model >= 60 )); then
            echo "haswell"
        else
            echo "x86-64"
        fi
    else
        echo "x86-64"
    fi
}
