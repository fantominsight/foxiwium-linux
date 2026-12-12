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
find "$OVERLAY" -mindepth 1 -type d -printf '%P\n' \
    | while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        chmod 0755 "$ROOTFS/$rel"
    done

say "installing bootloader packages (grub-pc + efi signed + shim)"
chroot "$ROOTFS" env DEBIAN_FRONTEND=noninteractive apt-get update -qq
chroot "$ROOTFS" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    grub-pc grub-pc-bin grub-efi-amd64-bin grub-efi-amd64-signed shim-signed \
    efibootmgr os-prober network-manager \
    xserver-xorg-video-amdgpu firmware-amd-graphics firmware-realtek \
    libgl1-mesa-dri libglx-mesa0 mesa-va-drivers mesa-vdpau-drivers

say "enforce SDDM as sole display manager (no LightDM)"
chroot "$ROOTFS" env DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq \
    lightdm lightdm-gtk-greeter lightdm-autologin-greeter >"$NULL_TARGET" 2>&1 || true
rm -f "$ROOTFS/etc/systemd/system/display-manager.service"
rm -f "$ROOTFS/lib/systemd/system/lightdm.service" "$ROOTFS/usr/lib/systemd/system/lightdm.service"
if [[ -x "$ROOTFS/usr/bin/sddm" ]]; then
    printf '/usr/bin/sddm\n' > "$ROOTFS/etc/X11/default-display-manager"
    ln -sf /lib/systemd/system/sddm.service "$ROOTFS/etc/systemd/system/display-manager.service"
    chroot "$ROOTFS" systemctl enable sddm >"$NULL_TARGET" 2>&1 || true
fi
chroot "$ROOTFS" systemctl set-default graphical.target >"$NULL_TARGET" 2>&1 || true

say "final resolv.conf: plain file managed by NetworkManager"
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "$ROOTFS/etc/resolv.conf"
chroot "$ROOTFS" systemctl disable systemd-resolved >"$NULL_TARGET" 2>&1 || true

say "live identity: reset machine-id (generated fresh on each boot)"
truncate -s 0 "$ROOTFS/etc/machine-id"
rm -f "$ROOTFS/var/lib/dbus/machine-id"
ln -sf /etc/machine-id "$ROOTFS/var/lib/dbus/machine-id"

echo "[patch] grub/shim packages now installed:"
chroot "$ROOTFS" dpkg -l 2>"$NULL_TARGET" \
    | grep -E '^ii +(grub|shim)' | awk '{ print "  " $2, $3 }'
say "done"
