#!/usr/bin/env bash
# tests/e2e/atoms.sh — does every package the installer names still exist, and can it be installed?
#
# Gentoo moves and drops packages, and a name that is gone stops the installation after
# hours of building (x11-misc/sddm, December 2026). Needs git and the network, about half a
# minute: only the lists of files are fetched. Changes nothing outside its own directory.
# It knows names and masks of whole packages, not versions, keywords or USE: that is
# "emerge --pretend" in a real system. A package that is only in an overlay is listed, so that
# you can see whether the installer switches that overlay on for it.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
T=$(mktemp -d); trap 'rm -rf "${T}"' EXIT
export GIT_TERMINAL_PROMPT=0

# The repositories the installer uses: ::gentoo, and those it enables with eselect
fetch() { timeout 180 git clone -q --depth 1 --filter=blob:none --no-checkout "$2" "${T}/$1" && git -C "${T}/$1" ls-tree -r --name-only HEAD > "${T}/$1.files"; }
fetch gentoo https://github.com/gentoo-mirror/gentoo & a=$!
fetch guru https://github.com/gentoo-mirror/guru & b=$!
fetch hyproverlay https://codeberg.org/hyproverlay/hyproverlay.git & c=$!
fetch linux-surface https://github.com/jasisonee/linux-surface-overlay.git & d=$!
fetch zGentoo https://lab.simple-co.de/zappel/zGentoo.git & e=$!
for p in "$a" "$b" "$c" "$d" "$e"; do wait "$p" || { echo "A repository could not be fetched: nothing was checked"; exit 2; }; done

git -C "${T}/gentoo" show HEAD:profiles/categories > "${T}/categories"
sed -nE 's|^([^/]+/[^/]+)/[^/]+\.ebuild$|\1|p' "${T}"/*.files | sort -u > "${T}/have"
# Masked as a whole, usually because it is about to be removed: emerge refuses it already
git -C "${T}/gentoo" show HEAD:profiles/package.mask | grep -xE '[a-z0-9-]+/[A-Za-z0-9+_-]+' > "${T}/masked"
sed -nE 's|^([^/]+/[^/]+)/[^/]+\.ebuild$|\1|p' "${T}"/{guru,hyproverlay,linux-surface,zGentoo}.files | sort -u > "${T}/elsewhere"

# category/name in the code, not in comments. The category has to be a real one.
missing=0 checked=0
while IFS=$'\t' read -r atom where; do
    (( checked++ )) || true
    if grep -xF -- "${atom}" "${T}/masked" >/dev/null && ! grep -xF -- "${atom}" "${T}/elsewhere" >/dev/null; then
        echo "MASKED: ${atom} (${where})"; (( missing++ )) || true; continue
    fi
    if grep -xF -- "${atom}" "${T}/have" >/dev/null; then
        if ! grep -F -- "${atom}/" "${T}/gentoo.files" >/dev/null; then echo "only in $(grep -lF -- "${atom}/" "${T}"/*.files | sed -E 's|.*/(.*)\.files|\1|' | paste -sd, -): ${atom} (${where})"; fi
        continue
    fi
    moved=$(git -C "${T}/gentoo" grep -hE "^move $(sed 's/[.+]/\\&/g' <<< "${atom}") " HEAD -- profiles/updates 2>/dev/null | tail -1) || moved=""
    echo "GONE: ${atom} (${where})${moved:+, ${moved}}"
    (( missing++ )) || true
done < <(grep -nE '[a-z0-9]+-?[a-z0-9]*/[A-Za-z0-9]' -r lib tui data/*.sh install.sh --include='*.sh' | awk -v cats="${T}/categories" '
    BEGIN { while ((getline c < cats) > 0) cat[c] = 1 }
    { split($0, f, ":"); where = f[1] ":" f[2]; text = substr($0, length(where) + 2)
      if (text ~ /^[ \t]*#/) next
      while (match(text, /[A-Za-z0-9_.\/-]+\/[A-Za-z0-9_+.-]+/)) {
          w = substr(text, RSTART, RLENGTH); text = substr(text, RSTART + RLENGTH)
          sub(/[.,]+$/, "", w); n = split(w, p, "/")
          if (n == 2 && (p[1] in cat) && !((w) in seen)) { seen[w] = 1; print w "\t" where } } }')
echo "Checked: ${checked}, gone or masked: ${missing}"
[[ ${checked} -gt 0 && ${missing} -eq 0 ]]
