#!/bin/bash
# Foxiwium Linux — assemble Telegram Desktop into a rootfs from the official
# upstream SNAP package (static Qt build). Debian trixie has no
# telegram-desktop package (removed), and GitHub releases ship sources only,
# so the immutable snap payload is the canonical binary source. It contains
# NO user data: session lives in each user's ~/snap/telegram-desktop/tdata.
#
#   ./scripts/fetch-telegram.sh <rootfs>
set -euo pipefail

ROOTFS="${1:?usage: fetch-telegram.sh <rootfs>}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

say() { printf '\033[1;33m[telegram]\033[0m %s\n' "$*"; }

say "resolving latest stable snap revision"
URL="$(curl -sL -H 'Snap-Device-Series: 16' \
    https://api.snapcraft.io/v2/snaps/info/telegram-desktop \
    | grep -oE '"url": *"[^"]*\.snap"' | head -1 | sed 's/.*"\(https[^"]*\)"/\1/')"
[[ "$URL" == /* ]] && URL="https://api.snapcraft.io$URL"
[[ -n "$URL" ]] || { echo "[telegram] FATAL: no snap url resolved" >&2; exit 1; }
say "downloading $URL"
curl -fL --retry 3 "$URL" -o "$TMP/telegram.snap"
unsquashfs -q -f -d "$TMP/snap" "$TMP/telegram.snap" >/dev/null

mkdir -p "$ROOTFS/opt/Telegram/libs" "$ROOTFS/usr/share/pixmaps" \
         "$ROOTFS/usr/share/applications"
cp -a "$TMP/snap/usr/bin/telegram-desktop" "$ROOTFS/opt/Telegram/"
cp -a "$TMP/snap/usr/lib/x86_64-linux-gnu/." "$ROOTFS/opt/Telegram/libs/"
cp "$TMP/snap/meta/gui/icon.png" "$ROOTFS/usr/share/pixmaps/telegram.png"

cat > "$ROOTFS/opt/Telegram/run" <<'EOF'
#!/bin/sh
# Foxiwium Linux — Telegram Desktop launcher (upstream static build)
DIR="$(cd "$(dirname "$0")" && pwd)"
export LD_LIBRARY_PATH="$DIR/libs${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$DIR/telegram-desktop" "$@"
EOF
chmod 0755 "$ROOTFS/opt/Telegram/run" "$ROOTFS/opt/Telegram/telegram-desktop"

say "assembled $(du -sh "$ROOTFS/opt/Telegram" | cut -f1) -> $ROOTFS/opt/Telegram"
