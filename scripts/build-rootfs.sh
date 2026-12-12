#!/bin/bash
# Foxiwium Linux — build the Debian-based root filesystem (live, console).
#
# ВЫПОЛНЯТЬ ТОЛЬКО И ТОЛЬКО В КОНТЕЙНЕР DOCKER, А ТО СНЕСЕШЬ МНЕ СИСТЕМУ!
# Uses debootstrap + apt inside a chroot, then applies the rootfs-overlay
# branding/config and regenerates the initramfs with live-boot.
#
# Environment:
#   FORCE=1            rebuild from scratch even if already built
#   SUITE=<name>       Debian suite (default: trixie)
#   MIRROR=<url>       Debian mirror (default: deb.debian.org)
#   ROOT_PASSWORD=...  password for root/fox (default: see ROADMAP)

set -euo pipefail

# Headless builds: SUDOPASS enables sudo without a tty via an askpass helper.
if [[ -n "${SUDOPASS:-}" ]]; then
    ASKPASS="$(mktemp)"
    printf '#!/bin/sh\necho "%s"\n' "$SUDOPASS" > "$ASKPASS"
    chmod 700 "$ASKPASS"
    export SUDO_ASKPASS="$ASKPASS"
    sudo() { command sudo -A "$@"; }
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
# Target CPU architecture + Debian base suite:
#   amd64 -> trixie (Debian 13), i386 -> bookworm (Debian 12).
# NOTE: trixie dropped the i386 kernel entirely, so a 32-bit image must be
# based on bookworm, which still ships linux-image-686-pae.
MIRROR="${MIRROR:-http://deb.debian.org/debian}"
SUITE="${SUITE:-trixie}"
ARCH="${ARCH:-amd64}"
case "$ARCH/$SUITE" in
    amd64/trixie)  KERNEL_PKG="linux-image-amd64";   ROOTFS="$PROJECT_DIR/rootfs" ;;
    i386/bookworm) KERNEL_PKG="linux-image-686-pae"; ROOTFS="$PROJECT_DIR/rootfs-i386" ;;
    i386/trixie)   echo "ERROR: Debian trixie has no i386 kernel; build with ARCH=i386 SUITE=bookworm" >&2; exit 1 ;;
    *) echo "unsupported ARCH=$ARCH SUITE=$SUITE combination" >&2; exit 1 ;;
esac
OVERLAY="$PROJECT_DIR/rootfs-overlay"
MARKER="$ROOTFS/.foxiwium-complete"
HOSTNAME="foxiwium"
USERNAME="fox"
ROOT_PASSWORD="${ROOT_PASSWORD:-breadyouroute4}"

# Packages for a comfortable CLI system
PACKAGES="
$KERNEL_PKG
initramfs-tools
live-boot
systemd systemd-sysv systemd-resolved
openssh-server openssh-client
vim nano less htop
curl wget iputils-ping iproute2 net-tools dnsutils
bash-completion man-db
sudo ca-certificates apt-utils
console-setup keyboard-configuration locales tzdata
"

# Desktop — KDE Plasma on X11 (Xorg). Installed in a separate step WITH
# Recommends so dolphin/konsole/kate/etc. come along (see STEP 3b).
#
# NOTE: there is NO "task-kde-plasma-desktop" package in Debian (that is an
# Ubuntu name); the Debian equivalent is the "kde-plasma-desktop" meta-package.
#
# Wayland is deliberately avoided: the target GPU (NVIDIA GeForce GT 210) only
# has usable acceleration on X11 via the nouveau driver, and the Plasma X11
# session (plasmax11) is made the only SDDM choice (see STEP 4b).
# Bootloader packages for the Calamares installer. The live rootfs must contain
# REAL grub packages (not only -bin): calamares' bootloader module runs
# grub-install inside the target chroot, which is a copy of this rootfs.
#  - grub-pc                  BIOS: /usr/lib/grub/i386-pc + debconf integration
#  - grub-efi-amd64-bin       UEFI: x86_64-efi modules for grub-install
#  - grub-efi-amd64-signed + shim-signed
#                             Secure Boot: Debian's patched grub-install picks
#                             the signed image and shim automatically.
grub_packages="
grub-pc
grub-pc-bin
grub-efi-amd64-bin
"
# Signed UEFI shim is only shipped for amd64; the i386 edition keeps plain
# BIOS GRUB (its EFI payload on the ISO stays self-contained amd64 anyway).
if [[ "$ARCH" == "amd64" ]]; then
    grub_packages+="
grub-efi-amd64-signed
shim-signed
"
fi
KDE_PACKAGES="
kde-plasma-desktop
sddm
xserver-xorg
xserver-xorg-video-nouveau
xserver-xorg-video-amdgpu
xserver-xorg-video-fbdev
xserver-xorg-video-vesa
firmware-amd-graphics
firmware-realtek
libgl1-mesa-dri
libglx-mesa0
mesa-va-drivers
mesa-vdpau-drivers
network-manager
fonts-noto-core
calamares
rsync
parted
efibootmgr
os-prober
$grub_packages
"
# 32-bit-only apps live here: VS Code (Microsoft ships amd64 debs only),
# fi-ui (Fantominsight repo is amd64) and Telegram Desktop (upstream static
# binary assembled by fetch-telegram.sh; the distro package is NOT used).
if [[ "$ARCH" == "amd64" ]]; then
    KDE_PACKAGES+="
code
fi-ui
"
fi

say() { printf '\033[1;33m[rootfs]\033[0m %s\n' "$*"; }

if [[ -f "$MARKER" && "${FORCE:-0}" != "1" ]]; then
    say "already built ($MARKER); FORCE=1 to rebuild"
    exit 0
fi

# Make sure sudo credentials are cached before the long steps
sudo -v

# ---- Mount safety ---------------------------------------------------------
# Never delete $ROOTFS while /proc, /sys or /dev are bind-mounted inside it:
# rm -rf would descend into the mount and wipe the HOST's /dev, /sys, /proc.
#
# Two layers of defence:
#   1. redirect stderr to $NULL_TARGET (never hard-coded /dev/null: if /dev/null
#      is ever missing/wrong, a `2>/dev/null` redirect fails silently and the
#      umount below would NOT run — that is exactly how host /dev got wiped).
#   2. refuse to `rm -rf` unless NO mounts remain under $ROOTFS.

NULL_TARGET=/dev/null
[[ -w "$NULL_TARGET" ]] || NULL_TARGET=/tmp/foxiwium-null

# List the absolute target paths of every mount at or under $1. $1 itself need
# NOT be a mountpoint — that is the whole point: the dangerous mounts live
# UNDER the chroot dir (/dev, /sys, /proc), not at it.
#
# IMPORTANT: do NOT use `findmnt -R -n -o TARGET "$ROOTFS"` here. `-R`
# (--subtree) only lists mounts below a real MOUNTPOINT; when the argument is a
# plain directory (rootfs) it silently prints nothing (rc=1), the guard looks
# "empty", and the subsequent `rm -rf` descends into the bind mount and wipes
# the HOST's /dev. That is exactly how /dev got wiped three times.
mounts_under() {
    local root="$1"
    findmnt -n -r -o TARGET | awk -v p="$root" '$0 == p || index($0, p "/") == 1'
}

# Lazily unmount every mount under $ROOTFS (deepest first), retrying a few
# times; tolerant of already-gone mountpoint paths.
unmount_all() {
    for _ in 1 2 3 4 5; do
        local targets
        targets="$(mounts_under "$ROOTFS" | awk '{ print length, $0 }' | sort -rn | sed 's/^[0-9]* //')"
        [[ -z "$targets" ]] && break
        while read -r m; do
            sudo umount -l "$m" 2>"$NULL_TARGET" || true
        done <<< "$targets"
    done
}

remove_rootfs() {
    unmount_all
    local left
    left="$(mounts_under "$ROOTFS" | head -n 3)"
    if [[ -n "$left" ]]; then
        echo "[rootfs] FATAL: mounts still present under $ROOTFS:" >&2
        echo "$left" >&2
        echo "[rootfs] refusing to delete $ROOTFS" >&2
        exit 1
    fi
    sudo rm -rf "$ROOTFS"
}

cleanup_mounts() {
    unmount_all
    rm -f "${ASKPASS:-}"
}
trap cleanup_mounts EXIT

chroot_cmd() { sudo chroot "$ROOTFS" "$@"; }

say "STEP 1/6: debootstrap $SUITE/$ARCH ..."
remove_rootfs
sudo mkdir -p "$ROOTFS"
sudo debootstrap --arch="$ARCH" --variant=minbase \
    --include=apt-utils,ca-certificates,sudo,locales,tzdata,less \
    "$SUITE" "$ROOTFS" "$MIRROR"

say "STEP 2/6: mount helper filesystems and set apt sources ..."
sudo mount -t proc proc "$ROOTFS/proc"
sudo mount --rbind /dev "$ROOTFS/dev"
sudo mount --rbind /sys "$ROOTFS/sys"
sudo cp -a "$OVERLAY/etc/." "$ROOTFS/etc/"
# sources.list is templated per-suite (amd64->trixie, i386->bookworm)
sed "s/@SUITE@/$SUITE/g" "$OVERLAY/etc/apt/sources.list.in" \
    | sudo tee "$ROOTFS/etc/apt/sources.list" > /dev/null
sudo rm -f "$ROOTFS/etc/apt/sources.list.in"
# Build-time resolver: debootstrap may leave /etc/resolv.conf as a dangling
# symlink into /run (bookworm does), which kills ALL DNS inside the chroot.
# Write real nameservers over it (rm -f handles the symlink case); STEP 6
# replaces this with the final fixed resolv.conf for shipped images.
sudo rm -f "$ROOTFS/etc/resolv.conf"
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' \
    | sudo tee "$ROOTFS/etc/resolv.conf" > /dev/null
# The systemd-resolved postinst (runs mid-apt-install) swaps /etc/resolv.conf
# back to the stub symlink -> keep that target valid inside the chroot too,
# otherwise every download after the systemd install fails DNS resolution.
sudo mkdir -p "$ROOTFS/run/systemd/resolve"
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' \
    | sudo tee "$ROOTFS/run/systemd/resolve/stub-resolv.conf" > /dev/null
# Force apt over IPv4 during the build: the host network's IPv6 route flaps,
# which surfaces as random "Temporary failure resolving" in apt downloads.
# Removed again in STEP 6 so shipped images keep normal resolver behaviour.
echo 'Acquire::ForceIPv4 "true";' \
    | sudo tee "$ROOTFS/etc/apt/apt.conf.d/99force-ipv4" > /dev/null

# apt install with retries: the build host network occasionally flaps DNS
# mid-download ("Temporary failure resolving"), which must not kill a
# 30-minute build. Retry up to 3 times with an index refresh between tries.
apt_install() {
    local attempt
    for attempt in 1 2 3; do
        if chroot_cmd env DEBIAN_FRONTEND=noninteractive \
            apt-get install -y -qq "$@"; then
            return 0
        fi
        say "apt install failed (attempt $attempt/3), retrying ..."
        sleep 15
        chroot_cmd apt-get update -qq || true
    done
    echo "[rootfs] FATAL: apt install failed after 3 attempts" >&2
    exit 1
}

say "STEP 3/6: apt update + install packages ..."
chroot_cmd apt-get update -qq
apt_install --no-install-recommends $PACKAGES

if [[ -n "${KDE_PACKAGES:-}" ]]; then
    say "STEP 3b/6: desktop (Plasma on Xorg, with Recommends) ..."
    apt_install $KDE_PACKAGES
    chroot_cmd env DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq lightdm lightdm-gtk-greeter 2>"$NULL_TARGET" || true
fi

# Telegram Desktop: REMOVED from Debian trixie (only telegram-send remains).
# Assemble the official upstream static binary (from the immutable snap
# payload — no user data) into /opt with a .desktop launcher.
# Upstream ships x86_64 binaries only — skipped on other architectures.
if [[ "$ARCH" == "amd64" ]]; then
    say "STEP 3c/6: Telegram Desktop (upstream build) ..."
    bash "$SCRIPT_DIR/fetch-telegram.sh" "$ROOTFS"
else
    say "STEP 3c/6: Telegram Desktop skipped ($ARCH has no upstream binary)"
fi

say "STEP 4/6: configure system (users, services, locales, initramfs) ..."
# Locale + timezone
printf 'Europe/Moscow\n' | sudo tee "$ROOTFS/etc/timezone" >"$NULL_TARGET"
sudo ln -sf /usr/share/zoneinfo/Europe/Moscow "$ROOTFS/etc/localtime"
chroot_cmd env DEBIAN_FRONTEND=noninteractive locale-gen

# Users
chroot_cmd bash -c "echo 'root:$ROOT_PASSWORD' | chpasswd"
chroot_cmd useradd -m -s /bin/bash -G sudo "$USERNAME" || true
chroot_cmd bash -c "echo '$USERNAME:$ROOT_PASSWORD' | chpasswd"

# Services
chroot_cmd systemctl enable ssh
chroot_cmd systemctl enable serial-getty@ttyS0.service || true
if [[ -n "${KDE_PACKAGES:-}" ]]; then
    # Desktop networking goes through NetworkManager (what Plasma's widget
    # expects); the overlay 10-eth.network is then inert.
    chroot_cmd systemctl disable systemd-networkd systemd-resolved || true
    chroot_cmd systemctl enable NetworkManager
    chroot_cmd apt-get purge -y -qq lightdm lightdm-gtk-greeter 2>"$NULL_TARGET" || true
    if [[ -x "$ROOTFS/usr/bin/sddm" ]]; then
        printf '/usr/bin/sddm\n' | sudo tee "$ROOTFS/etc/X11/default-display-manager" >"$NULL_TARGET"
        chroot_cmd systemctl enable sddm
    fi
    chroot_cmd systemctl set-default graphical.target

    say "STEP 4b/6: force X11 (no Wayland) ..."
    # The only SDDM session must be Plasma-X11 (plasmax11). Remove every
    # Wayland session entry so SDDM cannot even offer Wayland: the NVIDIA
    # GT 210 has no usable GL for it.
    sudo rm -rf "$ROOTFS/usr/share/wayland-sessions" || true
    sudo rm -f "$ROOTFS/usr/share/sddm/wayland-sessions/"*.desktop || true
else
    chroot_cmd systemctl enable systemd-networkd systemd-resolved
fi

# Regenerate initramfs with live-boot scripts + squashfs module
chroot_cmd update-initramfs -u -k all

# DNS: systemd-resolved is disabled for desktop builds, but its package leaves
# /etc/resolv.conf as a symlink to /run/systemd/resolve/stub-resolv.conf. In
# the installed system that target does not exist -> dangling symlink, DNS
# dead after every Calamares install (users had to chroot-fix it by hand).
# NetworkManager now owns a plain /etc/resolv.conf instead
# (rootfs-overlay/etc/NetworkManager/conf.d/90-dns.conf, rc-manager=file).
# Done here and again in STEP 5 so it always wins over the overlay/apt order.
install_fixed_resolvconf() {
    if [[ -L "$ROOTFS/etc/resolv.conf" ]]; then
        sudo rm -f "$ROOTFS/etc/resolv.conf"
        printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' \
            | sudo tee "$ROOTFS/etc/resolv.conf" >"$NULL_TARGET"
    fi
}
install_fixed_resolvconf

say "STEP 5/6: apply branding overlay ..."
sudo cp -a "$OVERLAY/etc/." "$ROOTFS/etc/"
sudo cp -a "$OVERLAY/usr/." "$ROOTFS/usr/"
sudo find "$OVERLAY" -mindepth 1 -type d -printf '%P\n' \
    | while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        sudo chmod 0755 "$ROOTFS/$rel"
    done
sudo chmod 0755 "$ROOTFS/usr/local/bin/fox-help"
sudo chmod 0644 "$ROOTFS/etc/profile.d/foxiwium.sh"
# Installer + autostart scripts and calamares helpers
sudo chmod 0755 "$ROOTFS/usr/bin/calamares-install-foxiwium" \
    "$ROOTFS/usr/bin/add-foxiwium-desktop-icon" \
    "$ROOTFS/usr/bin/foxiwium-autostart" \
    "$ROOTFS/usr/local/bin/fox-help" \
    "$ROOTFS/usr/local/bin/foxiwium-nvidia"
sudo chmod 0755 "$ROOTFS/usr/share/calamares/helpers/"calamares-foxiwium-*
sudo chmod 0644 "$ROOTFS/etc/xdg/autostart/foxiwium-installer.desktop" \
    "$ROOTFS/usr/share/applications/foxiwium-installer.desktop"
sudo chmod 0440 "$ROOTFS/etc/sudoers.d/foxiwium"

# Offline NVIDIA driver pack for foxiwium-nvidia(8): the installer .run
# matching this build's architecture, Debian's backport patch series and
# the PCI-ID detect tables. Only arch-relevant .run files are bundled so
# each ISO stays lean.
NV_SRC="$PROJECT_DIR/assets/nvidia"
if [[ -d "$NV_SRC" ]]; then
    say "bundling offline NVIDIA driver pack -> /opt/nvidia-drivers ..."
    case "$ARCH" in
        amd64) NV_RUN_GLOB='NVIDIA-Linux-x86_64-*.run' ;;
        i386)  NV_RUN_GLOB='NVIDIA-Linux-x86-*.run'    ;;
    esac
    sudo mkdir -p "$ROOTFS/opt/nvidia-drivers"
    sudo cp -a "$NV_SRC/$NV_RUN_GLOB" "$ROOTFS/opt/nvidia-drivers/" 2>"$NULL_TARGET" || true
    sudo cp -a "$NV_SRC/patches" "$NV_SRC/detect" "$ROOTFS/opt/nvidia-drivers/"
    sudo cp -a "$NV_SRC/nvidia-branch.ids" "$ROOTFS/opt/nvidia-drivers/"
    sudo chown -R root:root "$ROOTFS/opt/nvidia-drivers"
fi

# `cp -a` copies the overlay straight from the host, so every file keeps the
# host uid (licheng = uid 1000). Inside the guest that uid belongs to the live
# user "fox", which would make polkitd/sudo/pam misread the files. Normalize
# every overlay file to root:root.
sudo find "$OVERLAY" \( -type f -o -type d \) -printf '%P\n' \
    | while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        sudo chown root:root "$ROOTFS/$rel" 2>"$NULL_TARGET" || true
    done
# The polkit rules directory must stay readable by polkitd (root:polkitd 0750).
# Resolve polkitd's GID from the rootfs's own /etc/group: the build container
# does not have a polkitd group, only the chroot does.
if [[ -d "$ROOTFS/etc/polkit-1/rules.d" ]]; then
    polkitd_gid="$(awk -F: '/^polkitd:/{print $3}' "$ROOTFS/etc/group" 2>"$NULL_TARGET" || true)"
    if [[ -n "$polkitd_gid" ]]; then
        sudo chown "root:$polkitd_gid" "$ROOTFS/etc/polkit-1/rules.d"
        sudo chmod 0750 "$ROOTFS/etc/polkit-1/rules.d"
    fi
fi

say "STEP 6/6: cleanup and finalize ..."
install_fixed_resolvconf
sudo rm -f "$ROOTFS/etc/apt/apt.conf.d/99force-ipv4"
sudo truncate -s 0 "$ROOTFS/etc/machine-id"
sudo rm -f "$ROOTFS/var/lib/dbus/machine-id"
sudo ln -sf /etc/machine-id "$ROOTFS/var/lib/dbus/machine-id"
chroot_cmd apt-get clean
sudo rm -rf "$ROOTFS/var/lib/apt/lists" "$ROOTFS/var/cache/apt/archives"
sudo rm -f "$ROOTFS/root/.bash_history"
sudo touch "$MARKER"
cleanup_mounts
trap - EXIT

say "done: $ROOTFS"
