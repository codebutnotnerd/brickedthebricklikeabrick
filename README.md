# Arch Linux ARM on the ASUS Chromebook CM1406

An experimental Arch Linux ARM USB system for the ASUS Chromebook CM1406 (`google,tarkin`, MediaTek MT8189, Mali-G57).

**This project is designed to run from a USB drive. It is not a ChromeOS recovery image and it does not repair damaged firmware.** The external image builder can create the USB drive image without starting ChromeOS on the Chromebook.

- Project version: `1.70`
- Target board: `google,tarkin` / `skywalker`
- Architecture: AArch64 (ARM64)
- Desktop options: Hyprland, niri + Vitrum Plus, or terminal only

## Choose the installation method

### Option A — ChromeOS still boots

Use the normal installer. It must run from ChromeOS Developer Mode because it reads the running device's kernel, modules, firmware, board information, and boot flags.

1. Download the source ZIP from the [v1.70 GitHub release](https://github.com/codebutnotnerd/boot-arch-linux-on-CM1406-asus-without-using-ssh/releases/tag/v1.70).
2. Open crosh with `Ctrl+Alt+T`, type `shell`, and extract the ZIP:

   ```sh
   cd /var/tmp
   bsdtar -xf ~/MyFiles/Downloads/<repository-zip-name>.zip
   ```

3. Connect the USB drive. Open VT2 with `Ctrl+Alt+Refresh`, sign in as `chronos`, and run:

   ```sh
   cd /var/tmp/<extracted-folder>
   sudo bash install.sh
   ```

4. Read the selected target device carefully. Confirm its full device path only after checking that it is the USB drive. The installer refuses the internal eMMC.
5. Reboot with the USB drive connected. At the Developer Mode screen, press `Ctrl+U` or choose **Boot from external disk**.

The normal installer also enables the required USB boot flags. It does not repartition or install Arch Linux to the internal eMMC.

### Option B — ChromeOS does not boot, but USB boot is still allowed

Use the external GitHub Actions image builder. It downloads a matching Google `skywalker` recovery image on the GitHub runner, extracts the board-specific kernel, modules, and firmware, and creates a complete compressed USB disk image. ChromeOS does not need to run on the Chromebook during this build.

Follow the complete instructions in [Build a flashable USB image without ChromeOS](docs/BUILD-IMAGE.md). The short version is:

1. Push this repository to a **public GitHub repository**.
2. Open **Actions → Build flashable CM1406 Arch Linux ARM image → Run workflow**.
3. Choose `14` for most marketed 16 GB USB drives or `7` for most marketed 8 GB drives.
4. Download the `cm1406-archlinuxarm-...` workflow artifact when the job succeeds.
5. On Windows, verify the SHA-256 checksum, extract the `.img.xz` file with 7-Zip, rename the resulting `.img` file to `.bin`, and write it to the USB drive using [Device Recovery Utility](https://chromewebstore.google.com/detail/device-recovery-utility/pocpnlppkickgojjlmhdmidojbmbodfm). Open the utility's gear menu, choose **Use local image**, select the `.bin` file, and select the **whole USB drive** as the target. See [the full Windows flashing instructions](docs/BUILD-IMAGE.md#4-write-the-usb-drive-with-device-recovery-utility).
6. Connect the USB drive to the CM1406. At the Developer Mode startup screen, press `Ctrl+U` or select **Boot from external disk**.

**Important:** this method only works when the Chromebook firmware is still able to start a developer-signed external kernel. It cannot enable Developer Mode, change firmware/VPD flags, or repair a Chromebook that cannot reach its firmware boot screen. See [Boot prerequisites and recovery limits](#boot-prerequisites-and-recovery-limits) before flashing.

## Boot prerequisites and recovery limits

For the external image to boot, the CM1406 needs:

- Developer Mode enabled (`devsw_boot=1`, `mainfw_type=developer`).
- External USB boot enabled (`dev_boot_usb=1`, or the firmware's equivalent `dev_boot_external=1`).
- Developer-signed kernels allowed (`dev_boot_signed_only=0`).
- Firmware that can still display the Developer Mode boot screen and attempt an external boot.

When ChromeOS is working, these flags can be checked in a ChromeOS shell with:

```sh
sudo crossystem devsw_boot mainfw_type dev_boot_usb dev_boot_external dev_boot_signed_only
```

See the [ChromiumOS Developer Mode documentation](https://www.chromium.org/chromium-os/developer-library/guides/device/developer-mode/) for the official USB boot overview. On a compatible device in Developer Mode, the usual USB boot settings are:

```sh
sudo crossystem dev_boot_usb=1 dev_boot_signed_only=0
```

Do not assume that these settings are still active after a firmware or ChromeOS change. If ChromeOS cannot boot, you may not have a way to change them from the USB image: the firmware must accept the USB kernel before Arch Linux can start.

If the Chromebook cannot reach its firmware screen, has Developer Mode disabled, or refuses all developer-signed USB kernels, this image alone cannot recover it. A standard ChromeOS recovery reinstalls ChromeOS to the internal drive and erases local data; that is a separate procedure and is **not** part of this USB-only project. Read Google's [Chromebook recovery instructions](https://support.google.com/chromebook/answer/1080595) before choosing that route.

## First boot

The initial account is:

- Username: `alarm`
- Password: `alarm`

Change the password immediately after logging in:

```sh
passwd
```

The system starts at a local terminal. Connect to Wi-Fi by running:

```sh
sudo tarkin-wifi "Wi-Fi network name"
```

Enter the Wi-Fi passphrase when prompted. The first-boot service then installs the Mali GPU and audio stack. Keep the Chromebook connected to power and the network while this setup runs. Its progress log is:

```sh
tail -f /var/log/tarkin-firstboot.log
```

When setup has finished, choose a desktop as `alarm` (do not use `sudo`):

```sh
tarkin-desktop
```

Choose niri + Vitrum Plus, Hyprland, or no desktop. To return to a terminal-only boot:

```sh
tarkin-desktop --none
```

The base USB system can boot without the proprietary Mali userspace library. If the builder cannot extract `libmali.so.0.54.1` from the recovery image, first-boot GPU setup will try to read it from the Chromebook's internal ChromeOS ROOT-A/ROOT-B partitions **read-only**. If no compatible library can be found, USB boot and the terminal may still work, but GPU desktop setup can fail.

The first-boot service needs working Wi-Fi. If it fails, inspect:

```sh
tail -n 60 /var/log/tarkin-firstboot.log
cat /var/lib/tarkin/firstboot.reason
```

## Hardware status

The project has been used on a CM1406. The status below distinguishes recorded tests from items that are not confirmed on a fresh installation.

Recorded working areas include:

- USB boot in Developer Mode
- Built-in display, keyboard, and touchpad
- MT7925 Wi-Fi and `pacman`
- Hyprland on the Mali-G57
- niri with Vitrum Plus on an already configured USB installation
- Firefox GPU launch through `gpuapp`
- Speakers and Bluetooth audio
- Smooth mode on the tested desktop setup

Known limitations and items without a recorded hardware test:

- Hardware video decoding is not available; video uses the CPU.
- Suspend is disabled. The idle lock turns off the display only.
- GDM goes black on the first key press. It is disabled by default.
- XFCE with SDDM is experimental.
- Touchscreen, microphone input, and headphone-jack switching are not confirmed.
- A full clean-install first boot, `tarkin-desktop` on a fresh USB drive, and a fresh niri installation are not recorded as tested in the project notes. Existing configured USB installations have booted successfully.
- Automated tests use mocks. They do not replace a real CM1406 boot test.

## Requirements

- ASUS Chromebook CM1406 (`google,tarkin` / `skywalker`)
- Developer Mode and USB boot support for the external boot method
- USB stick or USB SSD with at least 8 GB; **all data on the selected USB drive will be erased**
- Wi-Fi connection for first-boot package installation; a phone hotspot can be used
- A Windows computer with Google Chrome, [Device Recovery Utility](https://chromewebstore.google.com/detail/device-recovery-utility/pocpnlppkickgojjlmhdmidojbmbodfm), and 7-Zip to write the generated image; alternatively, use a Linux computer with a raw-image writer

Use a device you own. A managed Chromebook may block Developer Mode.

## Desktop controls

Hyprland: `Super+Enter` opens a terminal, `Super+D` opens the app menu, `Super+E` opens files, `Super+Q` closes a window, and `Super+L` locks the screen.

Both desktops: `F6`/`F7` change brightness, `F8` controls the keyboard backlight, and `F13`/`F14` change volume. In niri, `Super+Shift+S` selects a screenshot region and saves it to `~/Pictures/Screenshots` as well as the clipboard.

Use `tarkin-desktop --status` to see the selected desktop. Use `tarkin-desktop --hyprland` or `tarkin-desktop --niri` to switch. `tarkin-desktop --undo-niri` removes the niri and Vitrum Plus setup and returns to the terminal; installed packages are left in place.

## GPU applications

The desktop uses the Mali-G57. Other applications use CPU rendering unless launched with `gpuapp`.

Install the optional launcher as `alarm`, without `sudo`:

```sh
bash ~/install-gpuapp.sh
gpuapp --check
gpuapp firefox
```

Close the regular Firefox before starting `gpuapp firefox`. The launcher uses Mesa Zink with the ChromeOS Vulkan driver. It supports Wayland applications; X11 applications fail, Chromium and Electron fall back to the CPU, and Qt Quick applications can crash under Zink. Video decoding remains on the CPU.

The four-image Vulkan WSI change addresses a Firefox freeze under niri. The manual change was tested on the CM1406; the updated installer and removal path have not been fully verified on a fresh USB installation.

To remove the launcher files:

```sh
bash ~/install-gpuapp.sh --remove
```

## Smooth mode

Smooth mode is optional and off by default. It raises the GPU minimum frequency from 390 MHz to 526 MHz when supported and keeps the compositor on the fast CPU cores. It uses more power and remains enabled after reboot.

```sh
sudo tarkin-smooth on
tarkin-smooth status
sudo tarkin-smooth off
```

## Updates and diagnostics

Update packages while keeping the ChromeOS kernel packages back:

```sh
sudo tarkin-update
```

Create a diagnostic report:

```sh
sudo tarkin-diag
```

The report is written to `~/tarkin-diag-<date>.txt`. Review it before sharing. Wi-Fi names, passwords, and MAC addresses are masked. Do not publish serial numbers, HWIDs, partition UUIDs, Wi-Fi credentials, or GitHub tokens.

For audio testing, run `tarkin-audio-test` as `alarm` and review its summary.

## Troubleshooting

| Problem | Action |
|---|---|
| ChromeOS boots instead of the USB drive | If ChromeOS is available, open VT2 and run `sudo bash scripts/repair-boot.sh` from the extracted release folder. Check the USB boot flags as well. |
| Black screen or stuck on the logo | If ChromeOS is available, open VT2 and run `sudo bash scripts/check-usb.sh`. |
| The external USB drive is ignored | Check Developer Mode, `dev_boot_usb`/`dev_boot_external`, `dev_boot_signed_only`, and the USB image checksum. The image cannot change firmware flags before it boots. |
| Installer cannot find the USB drive | Reconnect it, wait a few seconds, and try another port without a hub. |
| Installer says the USB drive is in use | Close the listed processes or unmount the listed filesystem, then retry. |
| First-boot setup stops | Read `tail -n 60 /var/log/tarkin-firstboot.log` and `/var/lib/tarkin/firstboot.reason`. |
| `No usable libmali` | Run `bash ~/install-hyprland.sh --mali-source /path/to/libmali.so --no-autostart` with a known compatible CM1406 library. |
| IP addresses work but domain names do not | Run `sudo tarkin-dns --keep`, then `sudo tarkin-diag` if needed. |

More detail is in [docs/REFERENCE.md](docs/REFERENCE.md). Display recovery notes are in [docs/DISPLAY-RECOVERY.md](docs/DISPLAY-RECOVERY.md).

## Credits and license

The GPU probes, EGL shim, and Vulkan WSI patch are based on [zoan37's Lenovo Slim 3 Chromebook project](https://github.com/zoan37/lenovo-slim3-chromebook-omarchy). The WSI layer is by Arm Limited and contributors. Vitrum Plus includes widgets from [MacShell-niri](https://github.com/frithTK/MacShell-niri) and the [Open Runde font](https://github.com/lauridskern/open-runde). See [LICENSE](LICENSE) for license details.
