#!/bin/bash
# Foxiwium Linux — E2E install simulation (BUILD PHASE, run INSIDE the
# container): replicates Calamares' critical steps — unpackfs onto a fresh
# disk image, chroot grub-install, update-grub, fstab — against the ACTUAL
# squashfs from the built ISO.
#
#   MODE=bios|uefi ./scripts/test-install-build.sh <squashfs> <out.img>
#
# NOTE: the build container has no udev, so partition nodes (/dev/loopXp1)
# never appear. We therefore map each partition REGION as its own loop device
# (losetup --offset/--sizelimit) instead of relying on partition scanning.
# The resulting image is booted OUTSIDE the container with plain QEMU.
set -euo pipefail

MODE="${MODE:?MODE=bios|uefi}"
SQ="${1:?usage: MODE=... test-install-build.sh <squashfs> <out.img>}"
IMG="${2:?out img required}"
MNT=/tmp/e2e-mnt
MIB=1048576

say() { printf '\033[1;32m[e2e:%s]\033[0m %s\n' "$MODE" "$*"; }
fail() { printf '\033[1;31m[e2e:%s] FAIL:\033[0m %s\n' "$MODE" "$*" >&2; exit 1; }

LOOPS=()
# start/end sectors of partition N on $1 (from parted) -> globals PSTART PEND
part_geom() {
    eval "$(parted -s "$1" unit s print \
        | awk -v n="$2" '$1==n{sub(/s$/,"",$2);sub(/s$/,"",$3);print "PSTART="$2";PEND="$3}')"
}
region_loop() { # $1=img $2=start_sector $3=end_sector (inclusive)
    losetup -f --show --offset $(( $2 * 512 )) --sizelimit $(( ($3 - $2 + 1) * 512 )) "$1"
}
detach_all() {
    local l
    for l in "${LOOPS[@]:-}"; do [[ -n "$l" ]] && losetup -d "$l" 2>/dev/null || true; done
    t="$(findmnt -n -r -o TARGET | awk -v p="$MNT" '$0==p||index($0,p"/")==1' \
        | awk '{print length,$0}' | sort -rn | sed 's/[0-9]* //')"
    while read -r m; do [[ -n "$m" ]] && { umount -R "$m" 2>/dev/null || umount -R -l "$m"; }; done <<< "${t:-}"
}
trap detach_all EXIT

rm -rf "$MNT"; mkdir -p "$MNT"

# The container /dev is a static tmpfs without udev: freshly allocated loop
# devices have no device nodes. Create them so losetup can use them.
for i in $(seq 0 255); do
    [[ -e "/dev/loop$i" ]] || mknod "/dev/loop$i" b 7 "$i" 2>/dev/null || true
done
qemu-img create -f raw "$IMG" 7G >/dev/null
SIZE=$(stat -c%s "$IMG")

if [[ "$MODE" == "bios" ]]; then
    LO="$(losetup -f --show "$IMG")"; LOOPS+=("$LO")
    parted -s "$LO" mklabel msdos mkpart primary ext4 1MiB 100% set 1 boot on >/dev/null
    part_geom "$LO" 1
    LR="$(region_loop "$IMG" "$PSTART" "$PEND")"; LOOPS+=("$LR")
    say "mkfs.ext4 on region-loop $LR (sectors $PSTART..$PEND)"
    mkfs.ext4 -q -F "$LR"
    mount "$LR" "$MNT"
else
    LO="$(losetup -f --show "$IMG")"; LOOPS+=("$LO")
    parted -s "$LO" mklabel gpt mkpart EFI fat32 1MiB 513MiB set 1 esp on \
        mkpart root ext4 513MiB 100% >/dev/null
    part_geom "$LO" 1; ES=$PSTART; EE=$PEND
    part_geom "$LO" 2; RS=$PSTART; RE=$PEND
    LE="$(region_loop "$IMG" "$ES" "$EE")"; LOOPS+=("$LE")
    LR="$(region_loop "$IMG" "$RS" "$RE")"; LOOPS+=("$LR")
    say "mkfs.vfat $LE / mkfs.ext4 $LR"
    mkfs.vfat -F32 "$LE"
    mkfs.ext4 -q -F "$LR"
    mount "$LR" "$MNT"; mkdir -p "$MNT/boot/efi"; mount "$LE" "$MNT/boot/efi"
fi

say "unpack squashfs -> $MNT"
unsquashfs -q -f -d "$MNT" "$SQ" >/dev/null || fail unsquashfs
mount --rbind /dev "$MNT/dev"; mount -t proc proc "$MNT/proc"; mount --rbind /sys "$MNT/sys"
# Calamares' mount.conf bind-mounts /run/udev into the target so grub-probe
# can identify filesystems; replicate that (the container may lack it).
mkdir -p "$MNT/run/udev"
[[ -d /run/udev ]] && mount --rbind /run/udev "$MNT/run/udev" || true
echo 'GRUB_CMDLINE_LINUX="console=ttyS0,115200n8"' >> "$MNT/etc/default/grub"
cat >> "$MNT/etc/default/grub" <<'EOF'
GRUB_TERMINAL=serial
GRUB_SERIAL_COMMAND="serial --unit=0 --speed=115200"
GRUB_TIMEOUT=5
EOF

if [[ "$MODE" == "bios" ]]; then
    UUID=$(blkid -s UUID -o value "$LR")
    # Deterministic core.img (container has no udev for grub-probe) and a
    # root= cmdline that survives the loop-device harness.
    cat >> "$MNT/etc/default/grub" <<EOF
GRUB_DEVICE="UUID=$UUID"
GRUB_DISABLE_LINUX_UUID=false
EOF
    say "chroot grub-install i386-pc -> $LO"
    chroot "$MNT" grub-install --target=i386-pc \
        --modules="biosdisk part_msdos ext2 search_fs_uuid search_label linux normal serial echo ls gzio boot terminal" \
        "$LO" || fail grub-install
    { echo "proc /proc proc defaults 0 0"; echo "sysfs /sys sysfs defaults 0 0"
      echo "devpts /dev/pts devpts defaults 0 0"
      echo "UUID=$UUID / ext4 defaults,noatime 0 1"; } > "$MNT/etc/fstab"
else
    say "chroot grub-install x86_64-efi (id=debian)"
    chroot "$MNT" grub-install --target=x86_64-efi --efi-directory=/boot/efi \
        --bootloader-id=debian --no-nvram || fail grub-install-efi
    ESP="$MNT/boot/efi"
    find "$ESP" -name '*.efi' | sed 's/^.*efi\//  efi: /'
    mkdir -p "$ESP/EFI/BOOT"   # removable fallback for NVRAM-less firmware
    cp "$ESP/EFI/debian/shimx64.efi" "$ESP/EFI/BOOT/BOOTX64.EFI" \
        || cp "$ESP/EFI/debian/grubx64.efi" "$ESP/EFI/BOOT/BOOTX64.EFI"
    cp "$ESP/EFI/debian/grubx64.efi" "$ESP/EFI/BOOT/" 2>/dev/null || true
    UR=$(blkid -s UUID -o value "$LR"); UE=$(blkid -s UUID -o value "$LE")
    cat >> "$MNT/etc/default/grub" <<EOF
GRUB_DEVICE="UUID=$UR"
GRUB_DISABLE_LINUX_UUID=false
EOF
    { echo "proc /proc proc defaults 0 0"; echo "sysfs /sys sysfs defaults 0 0"
      echo "devpts /dev/pts devpts defaults 0 0"
      echo "UUID=$UR / ext4 defaults,noatime 0 1"
      echo "UUID=$UE /boot/efi vfat umask=0077 0 2"; } > "$MNT/etc/fstab"
fi

say "chroot update-grub"
chroot "$MNT" update-grub >/dev/null || fail update-grub

say "sync + teardown"
sync
umount -R "$MNT/dev" "$MNT/proc" "$MNT/sys" 2>/dev/null || true
umount -R "$MNT" 2>/dev/null || umount -R -l "$MNT"
detach_all; LOOPS=()
trap - EXIT
head -c 512 "$IMG" | od -A x -t x1 | sed -n '1,2p' || true
say "image ready: $IMG ($(du -h --apparent-size "$IMG" | cut -f1) apparent, $(du -h "$IMG" | cut -f1) actual)"
