#!/bin/bash
# Foxiwium Linux — download the offline NVIDIA driver pack into assets/nvidia/.
#
# What lands there:
#   NVIDIA-Linux-{x86,x86_64}-<ver>.run     official installers (self-contained)
#   patches/{340xx,390xx}/                  Debian's maintained kernel-compat
#                                           patch series (from the sid source
#                                           packages) — lets the EOL modules
#                                           build against current kernels;
#   detect/*.ids                            Debian nvidia-detect PCI-ID tables;
#   nvidia-branch.ids                       generated "pci-id branch" map;
#   SHA256SUMS                              checksums of everything above.
#
# Branches bundled by default (NV_PACK=basic):
#   340.108 — last driver for G8x/G9x/GT2xx (GeForce 8xxx…GT 21x, e.g. GT 210)
#   390.157 — last driver for Fermi (also covers Kepler/Maxwell/most Pascal)
# Kepler-only cards are better served online by apt (nvidia-tesla-470-driver),
# Maxwell+ by apt (nvidia-driver). NV_PACK=full adds those two as .run as well.
#
# Usage:
#   scripts/fetch-nvidia.sh            # basic pack (~230 MB download)
#   NV_PACK=full scripts/fetch-nvidia.sh
#   NV_PACK=none  scripts/fetch-nvidia.sh   # remove the pack

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ASSETS="$PROJECT_DIR/assets/nvidia"
NV_PACK="${NV_PACK:-basic}"

V340="340.108"; V390="390.157"; V470="470.256.02"; V550="550.163.01"
NV_DL="https://us.download.nvidia.com/XFree86"
DEB_POOL="http://deb.debian.org/debian/pool/non-free/n"

say() { printf '\033[1;36m[nv]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[nv] FATAL:\033[0m %s\n' "$*" >&2; exit 1; }

fetch() { # fetch <url> <out>
    local url="$1" out="$2" attempt
    for attempt in 1 2 3; do
        if curl -fL --retry 3 --retry-all-errors -C - -o "$out" "$url"; then
            return 0
        fi
        say "download failed (attempt $attempt/3): $url"
        sleep 5
    done
    die "could not download $url"
}

mkdir -p "$ASSETS"

if [[ "$NV_PACK" == "none" ]]; then
    rm -rf "$ASSETS"
    say "pack removed ($ASSETS)"
    exit 0
fi

runs=(
    "x86/$V340"      "x86_64/$V340"
    "x86/$V390"      "x86_64/$V390"
)
[[ "$NV_PACK" == "full" ]] && runs+=(
    "x86_64/$V470"   "x86_64/$V550"
)

for spec in "${runs[@]}"; do
    arch="${spec%%/*}"; ver="${spec##*/}"
    out="$ASSETS/NVIDIA-Linux-$arch-$ver.run"
    [[ -s "$out" ]] && { say "have $(basename "$out")"; continue; }
    say "downloading NVIDIA-Linux-$arch-$ver.run ..."
    fetch "$NV_DL/Linux-$arch/$ver/NVIDIA-Linux-$arch-$ver.run" "$out"
done

# --- Debian source packages: patch series + PCI-ID detect tables ----------
debs=(
    "nvidia-graphics-drivers-legacy-340xx/${V340}-27/debian.tar.xz"
    "nvidia-graphics-drivers-legacy-390xx/${V390}-15/debian.tar.xz"
    "nvidia-graphics-drivers-tesla-470/${V470}-9/debian.tar.xz"
)

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

for spec in "${debs[@]}"; do
    src="${spec%%/*}"; rest="${spec#*/}"; ver="${rest%%/*}"; suffix="${rest#*/}"
    out="$ASSETS/deb-$src-$ver.tar.xz"
    [[ -s "$out" ]] || fetch "$DEB_POOL/$src/${src}_${ver}.${suffix}" "$out"
done

for t in "$ASSETS"/deb-nvidia-*.tar.xz; do
    [[ -e "$t" ]] || continue
    case "$(basename "$t")" in
        *340xx*) tag=340xx ;;
        *390xx*) tag=390xx ;;
        *tesla-470*) tag=470 ;;
        *) continue ;;
    esac
    rm -rf "$work/$tag"; mkdir -p "$work/$tag"
    tar -xf "$t" -C "$work/$tag"
done

# Patch series -> assets/nvidia/patches/<branch>/
for tag in 340xx 390xx; do
    srcdir="$work/$tag/debian/module/debian/patches"
    [[ -d "$srcdir" ]] || die "no patch series found for $tag"
    rm -rf "$ASSETS/patches/$tag"; mkdir -p "$ASSETS/patches/$tag"
    cp -a "$srcdir/." "$ASSETS/patches/$tag/"
    # our apply_series() expects the file to be called series.in; local
    # fix-up patches for vanilla .run trees live in patches/<tag>-local/
    # (a sibling directory, so re-fetching never wipes them).
    mv "$ASSETS/patches/$tag/series" "$ASSETS/patches/$tag/series.in"
done

# PCI-ID tables -> assets/nvidia/detect/ (from the tesla-470 package: Debian
# ships the whole nvidia-detect database there).
detect_src="$work/470/debian/detect"
[[ -d "$detect_src" ]] || die "no detect/ ID tables found"
rm -rf "$ASSETS/detect"; mkdir -p "$ASSETS/detect"
cp -a "$detect_src/." "$ASSETS/detect/"

# Generated map: "<pci-id> <branch>" built from each package's END-OF-LIFE
# list, i.e. the GPUs whose LAST supporting release is that branch. Cards
# still covered by current drivers (Maxwell/Pascal/Turing...) are listed in
# none of them and default to "latest".
eol_340="$work/340xx/debian/end-of-life.ids"
eol_390="$work/390xx/debian/end-of-life-390.ids"
eol_470="$work/470/debian/end-of-life-470.ids"
for f in "$eol_340" "$eol_390" "$eol_470"; do
    [[ -s "$f" ]] || die "end-of-life list missing: $f"
done
{
    awk '{ print tolower($1), "470" }' "$eol_470"
    awk '{ print tolower($1), "390" }' "$eol_390"
    awk '{ print tolower($1), "340" }' "$eol_340"
} | sort -u > "$ASSETS/nvidia-branch.ids"

# GT 210 sanity check (GT218): must resolve to 340.
grep -q '^10de0a65 340' "$ASSETS/nvidia-branch.ids" \
    || die "sanity check failed: GT218 (10de:0a65) does not map to branch 340"
grep -q '^10de06c0 390' "$ASSETS/nvidia-branch.ids" \
    || die "sanity check failed: GF100 (10de:06c0) does not map to branch 390"

# --- checksums -------------------------------------------------------------
cd "$ASSETS"
find . -type f ! -name SHA256SUMS -printf '%P\n' | LC_ALL=C sort | \
    xargs sha256sum > SHA256SUMS.new && mv SHA256SUMS.new SHA256SUMS

say "driver pack ready in assets/nvidia:"
du -sh "$ASSETS" | awk '{ print "  total " $1 }'
