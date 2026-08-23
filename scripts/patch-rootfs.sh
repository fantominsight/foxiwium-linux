#!/bin/bash
# Foxiwium Linux — in-place patch of an ALREADY-BUILT rootfs (no debootstrap).
#
# Applies the current rootfs-overlay/etc + fixes without a full rebuild:
#   1. replaces the dangling systemd-resolved resolv.conf symlink;
#   2. copies overlay configs (apt repo, NetworkManager DNS, calamares);
#   3. installs REAL grub packages for Calamares' bootloader module
#      (BIOS: grub-pc; UEFI/SecureBoot: signed + shim).
#
# Run ONLY inside the build container:
#   ./build-env/run-in-container.sh bash scripts/patch-rootfs.sh

set -euo pipefail

PROJECT=/build
ROOTFS="$PROJECT/rootfs"
OVERLAY="$PROJECT/rootfs-overlay"

NULL_TARGET=/dev/null
[[ -w "$NULL_TARGET" ]] || NULL_TARGET=/tmp/foxiwium-null

mounted() {
    findmnt -n -r -o TARGET | awk -v p="$ROOTFS" '$0 == p || index($0, p "/") == 1'
}

left="$(mounted | head -n1)"
if [[ -n "$left" ]]; then
    echo "[patch] FATAL: stale mount under $ROOTFS: $left" >&2
    exit 1
fi

cleanup() {
    local targets
    targets="$(mounted | awk '{ print length, $0 }' | sort -rn | sed 's/^[0-9]* //')"
    while read -r m; do
        [[ -n "$m" ]] || continue
        umount -R -l "$m" 2>"$NULL_TARGET" || true
    done <<< "$targets"
}
trap cleanup EXIT

say() { printf '\033[1;33m[patch]\033[0m %s\n' "$*"; }

say "mounting helper filesystems"
mount -t proc proc "$ROOTFS/proc"
mount --rbind /dev "$ROOTFS/dev"
mount --rbind /sys "$ROOTFS/sys"

say "DNS: replace dangling systemd-resolved stub symlink with host resolver"
rm -f "$ROOTFS/etc/resolv.conf"
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf"

say "applying rootfs-overlay (apt repo, NM DNS, calamares)"
cp -a "$OVERLAY/etc/." "$ROOTFS/etc/"
cp -a "$OVERLAY/usr/." "$ROOTFS/usr/"

say "installing bootloader packages (grub-pc + efi signed + shim)"
chroot "$ROOTFS" env DEBIAN_FRONTEND=noninteractive apt-get update -qq
chroot "$ROOTFS" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    grub-pc grub-pc-bin grub-efi-amd64-bin grub-efi-amd64-signed shim-signed \
    efibootmgr os-prober network-manager

say "final resolv.conf: plain file managed by NetworkManager"
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "$ROOTFS/etc/resolv.conf"
chroot "$ROOTFS" systemctl disable systemd-resolved >"$NULL_TARGET" 2>&1 || true

echo "[patch] grub/shim packages now installed:"
chroot "$ROOTFS" dpkg -l 2>"$NULL_TARGET" \
    | grep -E '^ii +(grub|shim)' | awk '{ print "  " $2, $3 }'
say "done"
