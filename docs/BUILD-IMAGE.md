# Build a flashable USB image without booting ChromeOS

The regular `install.sh` installer must run from ChromeOS Developer Mode. It reads the running Chromebook's kernel, modules, firmware, board information, and firmware flags.

This alternative uses GitHub Actions on a native ARM64 runner. It builds a complete Arch Linux ARM USB disk image without running ChromeOS on the CM1406.

> **Important:** the resulting image does not enable Developer Mode, change firmware/VPD flags, or repair damaged firmware. The Chromebook must already be able to attempt a developer-signed USB boot. The image is written to a separate USB drive; it is not an installer for the internal eMMC.

## 1. Push the repository to GitHub

Push this repository, including `.github/workflows/build-usb-image.yml`, to a **public GitHub repository**. GitHub provides standard hosted ARM64 runners at no charge for public repositories, subject to its runner policies and usage limits. The workflow uses `ubuntu-24.04-arm`.

## 2. Start the image build

1. Open the repository on GitHub.
2. Select **Actions**.
3. Select **Build flashable CM1406 Arch Linux ARM image**.
4. Click **Run workflow**.
5. Choose the image size:
   - `14` for most USB drives marketed as 16 GB.
   - `7` for most USB drives marketed as 8 GB.
6. Start the workflow and open the running job to view its log.

With GitHub CLI, the equivalent commands are:

```sh
gh workflow run build-usb-image.yml -f image_size_gib=14
gh run watch
gh run download --name cm1406-archlinuxarm-14GiB --dir out
```

Change `14` to `7` in both commands for the smaller image. The workflow has a 150-minute job timeout. A successful run uploads an artifact for 14 days.

## 3. Download and verify the artifact

Download the artifact named `cm1406-archlinuxarm-14GiB` or `cm1406-archlinuxarm-7GiB` from the successful GitHub Actions run and extract the downloaded artifact ZIP. It contains:

- `cm1406-archlinuxarm-<size>GiB.img.xz` — the compressed raw USB disk image.
- `cm1406-archlinuxarm-<size>GiB.img.xz.sha256` — the SHA-256 checksum file.

Verify the checksum **before extracting or writing the image**.

### Windows (PowerShell)

Open PowerShell in the folder containing both files. For the 14 GiB image, run:

```powershell
$image = ".\cm1406-archlinuxarm-14GiB.img.xz"
$checksumFile = "$image.sha256"
$expected = ((Get-Content $checksumFile -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
$actual = (Get-FileHash -LiteralPath $image -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actual -ne $expected) { throw "SHA-256 verification failed. Do not use this image." }
Write-Host "SHA-256 verification successful."
```

For the 7 GiB image, change `14GiB` to `7GiB` in the `$image` value.

### Linux

For the 14 GiB image:

```sh
sha256sum -c cm1406-archlinuxarm-14GiB.img.xz.sha256
```

For the 7 GiB image:

```sh
sha256sum -c cm1406-archlinuxarm-7GiB.img.xz.sha256
```

Do not write the image if checksum verification fails.

## 4. Write the USB drive with Device Recovery Utility

These instructions are for Windows with Google Chrome. The extension is currently listed as [Device Recovery Utility in the Chrome Web Store](https://chromewebstore.google.com/detail/device-recovery-utility/pocpnlppkickgojjlmhdmidojbmbodfm). Its **Use local image** feature can be used as a graphical writer for a raw disk image, although Google's documentation primarily describes Chromebook recovery media; this Arch image is not an official ChromeOS recovery image.

1. Install [7-Zip](https://www.7-zip.org/) if it is not already installed.
2. In File Explorer, right-click `cm1406-archlinuxarm-14GiB.img.xz` and use **7-Zip → Extract Here**. This produces `cm1406-archlinuxarm-14GiB.img`. Use the matching `7GiB` filename if you built the smaller image.
3. Rename the extracted `.img` file to `.bin`. For example, in PowerShell:

   ```powershell
   Rename-Item .\cm1406-archlinuxarm-14GiB.img cm1406-archlinuxarm-14GiB.bin
   ```

   Renaming changes only the file extension; it does not convert or modify the disk image. If Windows hides file extensions, enable **View → Show → File name extensions** in File Explorer so you do not accidentally create a `.bin.img` or `.bin.bin` file.
4. Insert the USB drive. Make sure it is large enough for the image: use a drive marketed as at least 16 GB for the 14 GiB image, or at least 8 GB for the 7 GiB image.
5. Open **Device Recovery Utility** from the Chrome extensions menu.
6. Click the gear icon and choose **Use local image**.
7. Select the `.bin` file you created.
8. Select the USB drive from the media list, check its model and capacity carefully, then continue and click **Create now**.
9. Wait until the utility reports that the media is ready. Safely eject the USB drive.

**WARNING:** Creating the USB drive erases all data on the selected target. Check the drive model and capacity carefully. Select the removable USB drive, never the Windows system disk or the Chromebook's internal eMMC. This project does not write to the Chromebook's internal storage.

If Device Recovery Utility does not accept the custom `.bin` image or fails while writing it, do not try to restore ChromeOS with this Arch image. Use a raw-image writer such as [balenaEtcher](https://etcher.balena.io/) instead, or use the Linux method below.

### Linux alternative

Identify the USB drive before writing anything:

```sh
lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS
```

Unmount any mounted partitions belonging to the USB drive. Then decompress and write the image to the **whole USB device**, not to a partition. Example for the 14 GiB image:

```sh
xz -dc cm1406-archlinuxarm-14GiB.img.xz | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

Replace `/dev/sdX` with the correct whole-device path, for example `/dev/sdb`. Do not use a partition path such as `/dev/sdb1`.

**This command erases the selected device. Double-check the target before running it. Never use the Chromebook's internal eMMC (usually `/dev/mmcblk0`) as the output device.**

## 5. Boot the CM1406 from USB

1. Shut the Chromebook down completely.
2. Insert the newly flashed USB drive.
3. Power on the Chromebook.
4. At the Developer Mode startup screen, press `Ctrl+U` or choose **Boot from external disk**.

The Chromebook must already satisfy all of these requirements:

- Developer Mode is enabled (`devsw_boot=1`, `mainfw_type=developer`).
- USB boot is enabled (`dev_boot_usb=1`, or the firmware's equivalent `dev_boot_external=1`).
- Developer-signed kernels are allowed (`dev_boot_signed_only=0`).
- The firmware can still reach the Developer Mode startup screen and attempt an external boot.

When ChromeOS is working, the boot flags can be checked with:

```sh
sudo crossystem devsw_boot mainfw_type dev_boot_usb dev_boot_external dev_boot_signed_only
```

See the [ChromiumOS Developer Mode documentation](https://www.chromium.org/chromium-os/developer-library/guides/device/developer-mode/) for the official USB boot overview. On a compatible Chromebook already in Developer Mode, the usual USB settings are:

```sh
sudo crossystem dev_boot_usb=1 dev_boot_signed_only=0
```

If ChromeOS cannot boot and the necessary flags are not already set, this image cannot set them for you: the firmware has to accept the USB kernel before Arch Linux can start. If the Chromebook cannot reach the firmware screen or the firmware refuses all external developer-signed kernels, stop here. This builder is not a firmware recovery tool.

## 6. First login and network setup

The initial local account is:

- Username: `alarm`
- Password: `alarm`

Change the password immediately:

```sh
passwd
```

Connect to Wi-Fi from the terminal:

```sh
sudo tarkin-wifi "Wi-Fi network name"
```

Enter the network passphrase when prompted. The first-boot service waits for network access and then installs the Mali GPU and audio stack. Keep the Chromebook connected to power and Wi-Fi while it runs.

Follow the first-boot log with:

```sh
tail -f /var/log/tarkin-firstboot.log
```

When first-boot setup has completed, choose a desktop as `alarm` (without `sudo`):

```sh
tarkin-desktop
```

Choose niri + Vitrum Plus, Hyprland, or no desktop. The base system can boot to a terminal without the proprietary Mali userspace library. If the builder cannot extract `libmali.so.0.54.1` from Google's recovery image, the first-boot setup tries to read it from the Chromebook's internal ChromeOS ROOT-A/ROOT-B partitions **read-only**. If it cannot find a compatible library, the terminal may still work but GPU desktop setup can fail.

## What the builder does

The workflow runs `scripts/build-usb-image.sh` on an ARM64 Linux runner. It:

1. Downloads Google's `skywalker` Stable recovery image `16868.39.0` and checks that its GPT contains `KERN-A` and `ROOT-A` in the expected partitions.
2. Extracts the board-specific `KERN-A` kernel, then mounts `ROOT-A` read-only and copies the matching kernel modules and firmware. It checks that the module version is `6.6.147-09727-ga904fa39a73f`.
3. Copies `libmali.so.0.54.1` from the recovery image if it is present. This userspace library is optional for booting to the terminal.
4. Downloads the official Arch Linux ARM AArch64 root filesystem, checks its MD5, and verifies its detached OpenPGP signature against the expected Arch Linux ARM signing key.
5. Creates a ChromeOS-compatible GPT layout with a `KERN-A` kernel partition and an ext4 `ALARM` root partition.
6. Extracts Arch Linux ARM, installs this project's terminal, Wi-Fi, first-boot, audio, and desktop setup files, and installs the initial packages in an ARM64 chroot.
7. Re-signs the original board-specific ChromeOS kernel with the ChromiumOS Developer Mode test keys supplied by `vboot-kernel-utils`, verifies the signed kernel, writes it to the image, and verifies the read-back.
8. Compresses the raw disk image and creates its SHA-256 checksum file.

The workflow does not flash the Chromebook. It creates an image artifact that you later write to a separate USB drive.

### Chroot mount cleanup

After package installation, the builder recursively unmounts the chroot's `/dev`, `/sys`, `/proc`, and `/tmp` mounts. If a package hook or short-lived process temporarily keeps one of those chroot mounts busy, the cleanup helper retries normal recursive unmounts and then uses a lazy recursive detach as a last resort for those temporary chroot mounts only. It verifies that the mount tree has disappeared from the build runner's mount namespace. The final target-root and recovery-root filesystem mounts are never lazily detached: if normal teardown still fails, the build remains failed and prints the remaining mount tree rather than compressing a filesystem that may still be in use.

## Verification limits

The builder checks the recovery partition labels, Arch Linux ARM checksum and signature, GPT metadata, signed kernel, and kernel read-back. These checks do not prove that the image will boot on every CM1406. GitHub Actions cannot perform a real hardware boot test. Treat the first boot as experimental and keep a separate ChromeOS recovery option available if you later decide to recover the internal drive.

A standard ChromeOS recovery reinstalls ChromeOS to the internal drive and erases local data. That process is not part of this USB-only build procedure. Read Google's [Chromebook recovery instructions](https://support.google.com/chromebook/answer/1080595) before choosing it.
