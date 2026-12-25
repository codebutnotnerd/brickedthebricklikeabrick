#!/usr/bin/env bash
set -Eeuo pipefail

# Build a flashable, ChromeOS-verified-boot USB image for the ASUS CM1406.
# Run as root on native AArch64 Linux (the GitHub ubuntu-24.04-arm runner).

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Shared, testable mount teardown helper used by the builder and its EXIT trap.
source "$REPO_ROOT/scripts/lib-mount-cleanup.sh"
WORK_PARENT="${WORK_PARENT:-/var/tmp}"
WORK=""
OUT="${OUTPUT_DIR:-$REPO_ROOT/out}"
IMAGE_SIZE_GIB="${IMAGE_SIZE_GIB:-14}"
KEYMAP="${KEYMAP:-fr}"

# Stable skywalker recovery image. Its kernel matches the CM1406 kernel used
# by this repository (6.6.147-09727-ga904fa39a73f).
RECOVERY_FILE="chromeos_16868.39.0_skywalker_recovery_stable-channel_SkywalkerMPKeys-v15.bin.zip"
RECOVERY_URL="https://dl.google.com/dl/edgedl/chromeos/recovery/$RECOVERY_FILE"
RECOVERY_KERNEL_PART=2 # KERN-A
RECOVERY_ROOT_PART=3   # ROOT-A

ARCHIVE_NAME="ArchLinuxARM-aarch64-latest.tar.gz"
ARCHIVE_URL="${ARCH_ROOTFS_URL:-http://os.archlinuxarm.org/os/$ARCHIVE_NAME}"
ALARM_KEY_FPR="68B3537F39A313B3E574D06777193F152BDBE6A6"

CMDLINE='console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo irqchip.gicv3_pseudo_nmi=1'

LOOP_RECOVERY=""
LOOP_IMAGE=""
RECOVERY_MOUNT=""
TARGET_MOUNT=""
MOUNTED_RECOVERY=0
MOUNTED_TARGET=0

fail() { echo "[-] $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "Missing build dependency: $1"; }

cleanup() {
  local rc=$?
  set +e
  if (( MOUNTED_TARGET )) && [[ -n "$TARGET_MOUNT" ]]; then
    if umount_tree "$TARGET_MOUNT"; then
      MOUNTED_TARGET=0
    else
      echo "[-] Could not unmount the target root filesystem during cleanup." >&2
      (( rc != 0 )) || rc=1
    fi
  fi
  if [[ -n "$LOOP_IMAGE" ]]; then
    if ! losetup -d "$LOOP_IMAGE" 2>/dev/null; then
      echo "[!] Could not detach image loop device: $LOOP_IMAGE" >&2
      (( rc != 0 )) || rc=1
    fi
  fi
  if (( MOUNTED_RECOVERY )) && [[ -n "$RECOVERY_MOUNT" ]]; then
    if umount_tree "$RECOVERY_MOUNT"; then
      MOUNTED_RECOVERY=0
    else
      echo "[-] Could not unmount the recovery root filesystem during cleanup." >&2
      (( rc != 0 )) || rc=1
    fi
  fi
  if [[ -n "$LOOP_RECOVERY" ]]; then
    if ! losetup -d "$LOOP_RECOVERY" 2>/dev/null; then
      echo "[!] Could not detach recovery loop device: $LOOP_RECOVERY" >&2
      (( rc != 0 )) || rc=1
    fi
  fi
  if (( rc != 0 )); then
    echo "[-] Image build failed (exit $rc). Work files kept in ${WORK:-unknown} for inspection." >&2
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'echo "[-] Failed on line $LINENO: $BASH_COMMAND" >&2' ERR

[[ $EUID -eq 0 ]] || fail "Run as root: sudo bash scripts/build-usb-image.sh"
[[ "$(uname -m)" == aarch64 ]] || fail "A native AArch64 host is required (use ubuntu-24.04-arm in GitHub Actions)."
[[ "$IMAGE_SIZE_GIB" == 7 || "$IMAGE_SIZE_GIB" == 14 ]] || fail "IMAGE_SIZE_GIB must be 7 or 14."
[[ "$KEYMAP" =~ ^[a-z0-9_+-]{2,20}$ ]] || fail "Invalid KEYMAP: $KEYMAP"

for c in curl unzip cgpt futility losetup mount umount findmnt blkid mkfs.ext4 bsdtar \
         gpg md5sum sha256sum xz chroot unshare readelf awk sed find sort stat dd head cmp \
         readlink seq sleep grep tr date install cp chown chmod ln rmdir; do need "$c"; done

KEYBLOCK=/usr/share/vboot/devkeys/kernel.keyblock
SIGNPRIVATE=/usr/share/vboot/devkeys/kernel_data_key.vbprivk
[[ -s "$KEYBLOCK" && -s "$SIGNPRIVATE" ]] || fail "ChromiumOS developer test keys are missing. Install vboot-kernel-utils."

[[ -d "$WORK_PARENT" ]] || fail "WORK_PARENT does not exist: $WORK_PARENT"
WORK="$(mktemp -d "${WORK_PARENT%/}/tarkin-image-build.XXXXXX")"
RECOVERY_MOUNT="$WORK/recovery-root"
TARGET_MOUNT="$WORK/target-root"
mkdir -p "$OUT" "$RECOVERY_MOUNT" "$TARGET_MOUNT"

# 1. Download and inspect the official Google recovery image.
echo "== Downloading the skywalker Stable recovery image..."
curl --fail --location --retry 3 --retry-delay 3 --connect-timeout 30 \
  "$RECOVERY_URL" -o "$WORK/$RECOVERY_FILE"
unzip -q "$WORK/$RECOVERY_FILE" -d "$WORK/recovery"
RECOVERY_BIN="$(find "$WORK/recovery" -maxdepth 2 -type f -name '*.bin' -print -quit)"
[[ -s "$RECOVERY_BIN" ]] || fail "The recovery ZIP did not contain a .bin disk image."

# Confirm the expected A-slot partition labels before extracting anything.
KERN_LABEL="$(cgpt show -i "$RECOVERY_KERNEL_PART" -l "$RECOVERY_BIN" 2>/dev/null | tr -d '\r')"
ROOT_LABEL="$(cgpt show -i "$RECOVERY_ROOT_PART" -l "$RECOVERY_BIN" 2>/dev/null | tr -d '\r')"
[[ "$KERN_LABEL" == KERN-A && "$ROOT_LABEL" == ROOT-A ]] || {
  cgpt show "$RECOVERY_BIN" >&2 || true
  fail "Unexpected recovery layout (expected p2=KERN-A and p3=ROOT-A; got p2=$KERN_LABEL p3=$ROOT_LABEL)."
}

LOOP_RECOVERY="$(losetup --find --show --partscan --read-only "$RECOVERY_BIN")"
RECOVERY_KERN="${LOOP_RECOVERY}p${RECOVERY_KERNEL_PART}"
RECOVERY_ROOT="${LOOP_RECOVERY}p${RECOVERY_ROOT_PART}"
for _ in $(seq 1 30); do
  [[ -b "$RECOVERY_KERN" && -b "$RECOVERY_ROOT" ]] && break
  sleep 1
done
[[ -b "$RECOVERY_KERN" && -b "$RECOVERY_ROOT" ]] || fail "Recovery image partition nodes did not appear."

ROOT_FS="$(blkid -p -s TYPE -o value "$RECOVERY_ROOT" 2>/dev/null || true)"
case "$ROOT_FS" in
  ext2|ext3|ext4) mount -t "$ROOT_FS" -o ro,noload "$RECOVERY_ROOT" "$RECOVERY_MOUNT" ;;
  erofs|squashfs) mount -t "$ROOT_FS" -o ro "$RECOVERY_ROOT" "$RECOVERY_MOUNT" ;;
  *) fail "Unsupported ChromeOS ROOT-A filesystem: ${ROOT_FS:-unknown}." ;;
esac
MOUNTED_RECOVERY=1

# Locate the kernel's exact module tree in the matching ChromeOS rootfs.
MODULES_BASE=""
for d in "$RECOVERY_MOUNT/lib/modules" "$RECOVERY_MOUNT/usr/lib/modules"; do
  if [[ -d "$d" ]]; then MODULES_BASE="$d"; break; fi
done
[[ -n "$MODULES_BASE" ]] || fail "No /lib/modules tree found in ChromeOS ROOT-A."
mapfile -t KVER_DIRS < <(find "$MODULES_BASE" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort)
(( ${#KVER_DIRS[@]} == 1 )) || fail "Expected one ChromeOS kernel module directory; found: ${KVER_DIRS[*]:-none}"
KVER="${KVER_DIRS[0]}"
[[ "$KVER" == 6.6.147-09727-ga904fa39a73f ]] || fail "Recovery kernel modules are $KVER, but this project expects 6.6.147-09727-ga904fa39a73f."

MODULES_SRC="$MODULES_BASE/$KVER"
mkdir -p "$WORK/chromeos/modules" "$WORK/chromeos/firmware" "$WORK/chromeos/mali"
cp -a "$MODULES_SRC" "$WORK/chromeos/modules/"

FW_SRC=""
for d in "$RECOVERY_MOUNT/lib/firmware" "$RECOVERY_MOUNT/usr/lib/firmware"; do
  if [[ -d "$d" ]]; then FW_SRC="$(readlink -e "$d" || true)"; [[ -n "$FW_SRC" ]] && break; fi
done
[[ -n "$FW_SRC" && -d "$FW_SRC" ]] || fail "No firmware directory found in ChromeOS ROOT-A."
cp -a "$FW_SRC/." "$WORK/chromeos/firmware/"

MALI_SRC=""
for d in "$RECOVERY_MOUNT/usr/lib64" "$RECOVERY_MOUNT/usr/lib"; do
  [[ -d "$d" ]] || continue
  resolved="$(readlink -f "$d" 2>/dev/null || true)"
  [[ "$resolved" == "$RECOVERY_MOUNT"/* ]] || continue
  MALI_SRC="$(find -P "$resolved" -type f -name 'libmali.so.0.54.1' -print -quit 2>/dev/null || true)"
  [[ -s "$MALI_SRC" ]] && break
done
if [[ -s "$MALI_SRC" ]]; then
  readelf -h "$MALI_SRC" | grep -q 'AArch64' || fail "The extracted libmali is not an AArch64 ELF file."
  cp -L "$MALI_SRC" "$WORK/chromeos/mali/libmali.so.0.54.1"
  echo "[+] Staged the ChromeOS Mali userspace library from recovery ROOT-A."
else
  echo "[!] Recovery ROOT-A has no libmali.so.0.54.1; continuing without it."
  echo "    On the CM1406, first-boot setup will try to read it from the internal ChromeOS ROOT-A/ROOT-B partitions."
fi
# Keep the KERN-A blob before detaching the loop device below.
dd if="$RECOVERY_KERN" of="$WORK/stock-kernel.bin" bs=1M status=none

# The recovery image is no longer needed; free its several GiB before building.
umount_tree "$RECOVERY_MOUNT"
MOUNTED_RECOVERY=0
losetup -d "$LOOP_RECOVERY"
LOOP_RECOVERY=""
rm -rf "$WORK/recovery" "$RECOVERY_BIN" "$WORK/$RECOVERY_FILE"

# 2. Download and cryptographically verify the Arch Linux ARM root filesystem.
echo "== Downloading the Arch Linux ARM aarch64 root filesystem..."
curl --fail --location --retry 3 --retry-delay 3 --connect-timeout 30 \
  "$ARCHIVE_URL" -o "$WORK/$ARCHIVE_NAME"
curl --fail --location --retry 3 --retry-delay 3 --connect-timeout 30 \
  "${ARCHIVE_URL}.md5" -o "$WORK/$ARCHIVE_NAME.md5"
curl --fail --location --retry 3 --retry-delay 3 --connect-timeout 30 \
  "${ARCHIVE_URL}.sig" -o "$WORK/$ARCHIVE_NAME.sig"
EXPECTED_MD5="$(awk 'NR==1 {print tolower($1)}' "$WORK/$ARCHIVE_NAME.md5")"
[[ "$EXPECTED_MD5" =~ ^[0-9a-f]{32}$ ]] || fail "Invalid Arch Linux ARM MD5 file."
[[ "$(md5sum "$WORK/$ARCHIVE_NAME" | awk '{print $1}')" == "$EXPECTED_MD5" ]] || fail "Arch Linux ARM rootfs MD5 mismatch."
GNUPGHOME="$WORK/gnupg"
export GNUPGHOME
mkdir -m 700 -p "$GNUPGHOME"
if ! gpg --batch --keyserver hkps://keyserver.ubuntu.com --recv-keys "$ALARM_KEY_FPR"; then
  gpg --batch --keyserver hkps://keys.openpgp.org --recv-keys "$ALARM_KEY_FPR" \
    || fail "Could not retrieve the Arch Linux ARM signing key from either keyserver."
fi
SIG_STATUS="$(gpg --batch --status-fd 1 --verify "$WORK/$ARCHIVE_NAME.sig" "$WORK/$ARCHIVE_NAME" 2>/dev/null)" \
  || fail "Arch Linux ARM rootfs GPG signature verification failed."
grep -q "^\[GNUPG:\] VALIDSIG .*$ALARM_KEY_FPR" <<<"$SIG_STATUS" || fail "The rootfs signature is not from the expected Arch Linux ARM key."

# 3. Build the ChromeOS GPT layout in a sparse raw disk image.
IMAGE_BASE="cm1406-archlinuxarm-${IMAGE_SIZE_GIB}GiB"
IMAGE_RAW="$OUT/$IMAGE_BASE.img"
IMAGE_XZ="$IMAGE_RAW.xz"
rm -f "$IMAGE_RAW" "$IMAGE_XZ" "$IMAGE_XZ.sha256"
IMAGE_BYTES=$((IMAGE_SIZE_GIB * 1024 * 1024 * 1024))
TOTAL_SECTORS=$((IMAGE_BYTES / 512))
P2_SECTORS=$((TOTAL_SECTORS - 139264 - 2048))
(( P2_SECTORS > 4 * 2097152 )) || fail "The selected image size is too small."
truncate -s "$IMAGE_BYTES" "$IMAGE_RAW"
cgpt create "$IMAGE_RAW"
cgpt boot -p "$IMAGE_RAW"
cgpt add -i 1 -t kernel -b 8192 -s 131072 -l KERN-A -S 1 -T 1 -P 15 "$IMAGE_RAW"
cgpt add -i 2 -t data -b 139264 -s "$P2_SECTORS" -l ALARM "$IMAGE_RAW"

LOOP_IMAGE="$(losetup --find --show --partscan "$IMAGE_RAW")"
IMAGE_KERN="${LOOP_IMAGE}p1"
IMAGE_ROOT="${LOOP_IMAGE}p2"
for _ in $(seq 1 30); do
  [[ -b "$IMAGE_KERN" && -b "$IMAGE_ROOT" ]] && break
  sleep 1
done
[[ -b "$IMAGE_KERN" && -b "$IMAGE_ROOT" ]] || fail "USB image partition nodes did not appear."
mkfs.ext4 -F -L ALARM "$IMAGE_ROOT"
mount "$IMAGE_ROOT" "$TARGET_MOUNT"
MOUNTED_TARGET=1
ROOT_PARTUUID="$(blkid -s PARTUUID -o value "$IMAGE_ROOT")"
[[ -n "$ROOT_PARTUUID" ]] || fail "Could not read the root partition PARTUUID."

# 4. Extract and configure Arch Linux ARM directly on the USB root partition.
echo "== Extracting Arch Linux ARM..."
bsdtar -xpf "$WORK/$ARCHIVE_NAME" -C "$TARGET_MOUNT"
[[ -x "$TARGET_MOUNT/usr/bin/pacman" && -d "$TARGET_MOUNT/home/alarm" ]] || fail "The downloaded archive is not a complete Arch Linux ARM rootfs."

printf 'PARTUUID=%s / ext4 defaults,noatime 0 1\n' "$ROOT_PARTUUID" > "$TARGET_MOUNT/etc/fstab"
echo asus-cm1406 > "$TARGET_MOUNT/etc/hostname"
cp -R --no-preserve=ownership "$REPO_ROOT/rootfs/." "$TARGET_MOUNT/"
( cd "$REPO_ROOT/rootfs" && find . -type f ) | while read -r f; do
  chown 0:0 "$TARGET_MOUNT/$f"
  case "$f" in
    ./usr/local/bin/*|./usr/local/libexec/*) chmod 755 "$TARGET_MOUNT/$f" ;;
    *) chmod 644 "$TARGET_MOUNT/$f" ;;
  esac
done
( cd "$REPO_ROOT/rootfs" && find . -type l ) | while read -r f; do
  chown -h 0:0 "$TARGET_MOUNT/$f"
done

# Install all project scripts and commands just like the on-device installer.
install -m 755 "$REPO_ROOT/scripts/install-desktop.sh" "$TARGET_MOUNT/home/alarm/install-desktop.sh"
install -m 755 "$REPO_ROOT/install-hyprland.sh" "$TARGET_MOUNT/home/alarm/install-hyprland.sh"
install -m 755 "$REPO_ROOT/install-xfce.sh" "$TARGET_MOUNT/home/alarm/install-xfce.sh"
install -m 755 "$REPO_ROOT/install-gpuapp.sh" "$TARGET_MOUNT/home/alarm/install-gpuapp.sh"
install -m 755 "$REPO_ROOT/install-niri.sh" "$TARGET_MOUNT/home/alarm/install-niri.sh"
install -m 755 "$REPO_ROOT/scripts/upgrade-stick.sh" "$TARGET_MOUNT/home/alarm/upgrade-stick.sh"
install -m 755 "$REPO_ROOT/scripts/install-vitrum-plus-niri-v10.sh" "$TARGET_MOUNT/home/alarm/install-vitrum-plus-niri-v10.sh"
install -D -m 755 "$REPO_ROOT/choose-desktop.sh" "$TARGET_MOUNT/usr/local/bin/tarkin-desktop"
chown 0:0 "$TARGET_MOUNT/usr/local/bin/tarkin-desktop"

ALARM_UID="$(awk -F: '$1=="alarm" {print $3}' "$TARGET_MOUNT/etc/passwd")"
ALARM_GID="$(awk -F: '$1=="alarm" {print $4}' "$TARGET_MOUNT/etc/passwd")"
[[ -n "$ALARM_UID" && -n "$ALARM_GID" ]] || fail "The Arch rootfs does not contain the alarm user."
chown "$ALARM_UID:$ALARM_GID" "$TARGET_MOUNT/home/alarm/"*.sh
BASHRC="$TARGET_MOUNT/home/alarm/.bashrc"
if [[ ! -f "$BASHRC" && -f "$TARGET_MOUNT/etc/skel/.bashrc" ]]; then cp "$TARGET_MOUNT/etc/skel/.bashrc" "$BASHRC"; fi
if ! grep -qs 'tarkin/shell-notice' "$BASHRC"; then
  printf '\n# Tarkin: first-boot progress and boot warnings\n[ -r /usr/local/libexec/tarkin/shell-notice ] && . /usr/local/libexec/tarkin/shell-notice\n' >> "$BASHRC"
fi
chown "$ALARM_UID:$ALARM_GID" "$BASHRC"

mkdir -p "$TARGET_MOUNT/usr/lib/modules" "$TARGET_MOUNT/usr/lib/firmware/updates"
cp -a "$WORK/chromeos/modules/$KVER" "$TARGET_MOUNT/usr/lib/modules/"
cp -a "$WORK/chromeos/firmware/." "$TARGET_MOUNT/usr/lib/firmware/updates/"
if [[ -s "$WORK/chromeos/mali/libmali.so.0.54.1" ]]; then
  mkdir -p "$TARGET_MOUNT/usr/local/lib/tarkin-gpu/mali/lib"
  install -m 755 "$WORK/chromeos/mali/libmali.so.0.54.1" \
    "$TARGET_MOUNT/usr/local/lib/tarkin-gpu/mali/lib/libmali.so.0.54.1"
fi

# Some ChromeOS images omit these MT7925 blobs from /lib/firmware.
FW_DIR="$TARGET_MOUNT/usr/lib/firmware/updates/mediatek/mt7925"
mkdir -p "$FW_DIR"
FW_URL="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/mediatek/mt7925"
for blob in WIFI_MT7925_PATCH_MCU_1_1_hdr.bin WIFI_RAM_CODE_MT7925_1_1.bin BT_RAM_CODE_MT7925_1_1_hdr.bin; do
  if [[ ! -s "$FW_DIR/$blob" ]]; then
    curl --fail --location --retry 3 --connect-timeout 20 "$FW_URL/$blob" -o "$FW_DIR/$blob"
  fi
done

mkdir -p "$TARGET_MOUNT/etc/tarkin"
printf 'XKB_DEFAULT_LAYOUT=%s\nTARKIN_SESSION=terminal\nTARKIN_HYPR_RENDER=auto\n' "$KEYMAP" > "$TARGET_MOUNT/etc/tarkin/console.env"
chmod 644 "$TARGET_MOUNT/etc/tarkin/console.env"
printf '%s\n' "$(cat "$REPO_ROOT/VERSION")" > "$TARGET_MOUNT/etc/tarkin/version"
chmod 644 "$TARGET_MOUNT/etc/tarkin/version"
mkdir -p "$TARGET_MOUNT/etc/systemd/network"
cat > "$TARGET_MOUNT/etc/systemd/network/wlan.network" <<'EOF_NETWORK'
[Match]
Name=wlan*

[Network]
DHCP=yes
EOF_NETWORK
chmod 644 "$TARGET_MOUNT/etc/systemd/network/wlan.network"
mkdir -p "$TARGET_MOUNT/var/lib/systemd/linger" "$TARGET_MOUNT/var/log/journal"
: > "$TARGET_MOUNT/var/lib/systemd/linger/alarm"

# The base system starts the terminal first. The first-boot service installs
# the Mali/Hyprland and audio stack when the user supplies Wi-Fi.
mkdir -p "$TARGET_MOUNT/var/lib/tarkin"
date -u +%FT%TZ > "$TARGET_MOUNT/var/lib/tarkin/firstboot.pending"
rm -f "$TARGET_MOUNT/var/lib/tarkin/firstboot.failed" "$TARGET_MOUNT/var/lib/tarkin/firstboot.attempts" "$TARGET_MOUNT/var/lib/tarkin/firstboot.reason"

# 5. Install console/network dependencies in a native AArch64 chroot.
echo "== Installing the terminal and Wi-Fi packages in the ARM64 rootfs..."
mkdir -p "$TARGET_MOUNT/etc/pacman.d/hooks"
MASKED_HOOKS=(30-systemd-binfmt 30-systemd-daemon-reload-system 30-systemd-daemon-reload-user \
  30-systemd-sysctl 30-systemd-tmpfiles 30-systemd-udev-reload 30-systemd-update \
  30-systemd-hwdb 30-systemd-catalog 90-mkinitcpio-install 60-mkinitcpio-remove \
  71-dracut-install 60-dracut-remove)
for h in "${MASKED_HOOKS[@]}"; do ln -sfn /dev/null "$TARGET_MOUNT/etc/pacman.d/hooks/$h.hook"; done

RESOLV_SAVED=0
if [[ -e "$TARGET_MOUNT/etc/resolv.conf" || -L "$TARGET_MOUNT/etc/resolv.conf" ]]; then
  mv "$TARGET_MOUNT/etc/resolv.conf" "$TARGET_MOUNT/etc/resolv.conf.image-build-backup"
  RESOLV_SAVED=1
fi
cp /etc/resolv.conf "$TARGET_MOUNT/etc/resolv.conf"
printf 'nameserver 1.1.1.1\nnameserver 9.9.9.9\n' >> "$TARGET_MOUNT/etc/resolv.conf"

mount -t proc proc "$TARGET_MOUNT/proc"
mount --rbind /sys "$TARGET_MOUNT/sys"
mount --make-rslave "$TARGET_MOUNT/sys"
mount --rbind /dev "$TARGET_MOUNT/dev"
mount --make-rslave "$TARGET_MOUNT/dev"
mount -t tmpfs tmpfs "$TARGET_MOUNT/tmp"

run_isolated_chroot "$TARGET_MOUNT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/bin HOME=/root TERM=dumb LANG=C \
  /bin/bash -euc 'pacman-key --init >/dev/null 2>&1; pacman-key --populate archlinuxarm >/dev/null 2>&1; pacman -Syu --noconfirm --noprogressbar --needed --ignore linux-aarch64,linux-aarch64-headers wpa_supplicant iw pciutils seatd cage foot foot-terminfo ttf-dejavu sudo nano'

umount_tree "$TARGET_MOUNT/dev" yes
umount_tree "$TARGET_MOUNT/sys" yes
umount_tree "$TARGET_MOUNT/proc" yes
umount_tree "$TARGET_MOUNT/tmp" yes
for h in "${MASKED_HOOKS[@]}"; do rm -f "$TARGET_MOUNT/etc/pacman.d/hooks/$h.hook"; done
rmdir "$TARGET_MOUNT/etc/pacman.d/hooks" 2>/dev/null || true
rm -f "$TARGET_MOUNT/etc/resolv.conf"
if (( RESOLV_SAVED )); then rm -f "$TARGET_MOUNT/etc/resolv.conf.image-build-backup"; fi
ln -sfn /run/systemd/resolve/stub-resolv.conf "$TARGET_MOUNT/etc/resolv.conf"

for g in video input render audio seat wheel; do
  chroot "$TARGET_MOUNT" /usr/bin/getent group "$g" >/dev/null 2>&1 || \
    chroot "$TARGET_MOUNT" /usr/bin/groupadd -r "$g"
  chroot "$TARGET_MOUNT" /usr/bin/usermod -aG "$g" alarm
done
mkdir -p "$TARGET_MOUNT/etc/sudoers.d"
printf '%s\n' '%wheel ALL=(ALL:ALL) ALL' > "$TARGET_MOUNT/etc/sudoers.d/10-wheel"
chmod 440 "$TARGET_MOUNT/etc/sudoers.d/10-wheel"
chroot "$TARGET_MOUNT" /usr/bin/visudo -c >/dev/null
printf 'alarm:alarm\n' | chroot "$TARGET_MOUNT" /usr/bin/chpasswd
chroot "$TARGET_MOUNT" /usr/bin/passwd -l root >/dev/null

# Remove any default SSH enablement: this project is local-console only.
rm -f "$TARGET_MOUNT/etc/systemd/system/multi-user.target.wants/sshd.service"
WANTS="$TARGET_MOUNT/etc/systemd/system/multi-user.target.wants"
mkdir -p "$WANTS" "$TARGET_MOUNT/etc/systemd/system/timers.target.wants"
enable_unit() {
  local unit="$1" dir="$2" link="${3:-$(basename "$1")}"
  if [[ -f "$TARGET_MOUNT$unit" ]]; then
    ln -sfn "$unit" "$dir/$link"
  else
    echo "[!] Unit unavailable in the rootfs: $unit" >&2
  fi
}
enable_unit /usr/lib/systemd/system/systemd-networkd.service "$WANTS"
enable_unit /usr/lib/systemd/system/systemd-resolved.service "$WANTS"
enable_unit /usr/lib/systemd/system/systemd-timesyncd.service "$WANTS"
enable_unit /usr/lib/systemd/system/seatd.service "$WANTS"
enable_unit /etc/systemd/system/tarkin-touchpad.service "$WANTS"
enable_unit /etc/systemd/system/tarkin-console.service "$WANTS"
enable_unit /etc/systemd/system/tarkin-bootcheck.service "$WANTS"
enable_unit /etc/systemd/system/tarkin-firstboot.service "$WANTS"
enable_unit /etc/systemd/system/tarkin-bootlog.timer "$TARGET_MOUNT/etc/systemd/system/timers.target.wants"

# Validate the console service's declared groups exist in the image.
for g in video input render audio seat; do
  chroot "$TARGET_MOUNT" /usr/bin/getent group "$g" >/dev/null \
    || fail "Missing required service group in image: $g"
done

# 6. Re-sign the board-specific ChromeOS kernel with public ChromiumOS dev keys.
echo "== Re-signing the CM1406 ChromeOS kernel..."
printf '%s\n' "$CMDLINE" > "$WORK/cmdline"
futility vbutil_kernel --repack "$WORK/kernel-signed.bin" --oldblob "$WORK/stock-kernel.bin" \
  --keyblock "$KEYBLOCK" --signprivate "$SIGNPRIVATE" --config "$WORK/cmdline" --flags 0
futility vbutil_kernel --verify "$WORK/kernel-signed.bin"
KERNEL_SIZE="$(stat -c %s "$WORK/kernel-signed.bin")"
(( KERNEL_SIZE <= 64 * 1024 * 1024 )) || fail "Signed kernel does not fit in the 64 MiB ChromeOS kernel partition."
dd if="$WORK/kernel-signed.bin" of="$IMAGE_KERN" bs=1M conv=fsync status=none
sync
dd if="$IMAGE_KERN" of="$WORK/kernel-readback.bin" bs=1M count=$(( (KERNEL_SIZE + 1048575) / 1048576 )) status=none
head -c "$KERNEL_SIZE" "$WORK/kernel-readback.bin" > "$WORK/kernel-readback.trim"
cmp -s "$WORK/kernel-signed.bin" "$WORK/kernel-readback.trim" || fail "Kernel read-back differs from the signed kernel."
futility vbutil_kernel --verify "$WORK/kernel-readback.trim" >/dev/null
cgpt add -i 1 -S 1 -T 1 -P 15 "$IMAGE_RAW"

# Record how the image was produced and how to log in.
cat > "$TARGET_MOUNT/etc/tarkin/image-build.txt" <<EOF2
Project: boot-arch-linux-on-CM1406
Version: $(cat "$REPO_ROOT/VERSION")
Board: google,tarkin / skywalker / MediaTek MT8189
ChromeOS recovery source: 16868.39.0 Stable (2026-12-11)
ChromeOS kernel: $KVER
Arch Linux ARM rootfs: $ARCHIVE_NAME
Initial user: alarm
Initial password: alarm (change immediately with: passwd)
USB image size: ${IMAGE_SIZE_GIB} GiB
EOF2

sync
umount_tree "$TARGET_MOUNT"
MOUNTED_TARGET=0
losetup -d "$LOOP_IMAGE"
LOOP_IMAGE=""

# Verify the final GPT metadata and create a compressed flashable image.
cgpt show "$IMAGE_RAW"
xz -T0 -6 "$IMAGE_RAW"
( cd "$OUT" && sha256sum "$(basename "$IMAGE_XZ")" > "$(basename "$IMAGE_XZ").sha256" )

cat <<EOF2

[+] Build completed.
    Image: $IMAGE_XZ
    SHA256: $IMAGE_XZ.sha256
    USB capacity: at least $IMAGE_SIZE_GIB GiB (a marketed $((IMAGE_SIZE_GIB == 14 ? 16 : 8)) GB stick)
    Initial login: alarm / alarm (run passwd immediately)

Windows:
    Verify the .img.xz checksum, extract it with 7-Zip, rename the .img file to .bin,
    then use Device Recovery Utility -> gear menu -> Use local image.

Linux alternative:
    xz -dc "$IMAGE_BASE.img.xz" | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync

Both methods erase the selected USB drive. Select the WHOLE USB device, never a
partition, and never use the Chromebook's internal eMMC.
EOF2

# Keep only the flashable output when the build succeeded. On failure the EXIT
# trap intentionally preserves WORK for diagnosis.
rm -rf "$WORK"
