# Alpharooter

Guided, device-aware Android root workflow helper. It **detects** the phone, works out the right
path, **automates everything automatable** (ADB/fastboot, Magisk boot-image patching, flashing,
verification) and **stops for the physical/vendor steps**, telling you exactly what to do next.

It runs on **Linux, macOS, Windows (Git-Bash/WSL) and Termux**. It is a normal desktop CLI first;
Termux is one supported environment, not the only one. The `termux-adb`/`termux-fastboot` backend is
used **only** when running inside Termux — everywhere else it uses standard `adb`/`fastboot`.

> **Reality check:** there is no tool — including this one — that roots *every* Android device.
> Rooting depends on whether the bootloader can be unlocked and on the vendor. Alpharooter is a smart
> workflow orchestrator, **not** a bootloader exploit. Devices with locked, non-unlockable bootloaders
> (many carrier models, some Samsung/Huawei/MediaTek units) cannot be rooted this way, and the tool
> will tell you so instead of pretending.

## What it does per device

| Device family | Path |
|---|---|
| Pixel, OnePlus, Motorola, Nothing, Fairphone, Sony, ASUS, Oppo/Realme/Vivo | Fastboot unlock → Magisk patch → flash |
| Samsung | Heimdall backend (Download mode) or guided Odin; Knox warning |
| Xiaomi / Redmi / POCO | Guided Mi Unlock + 168h wait → fastboot + Magisk |
| MediaTek (generic) | Fastboot if unlockable, else **mtkclient BROM backend** (dump/write/unlock) |
| Anything else | Detects unlock/root state, suggests the next step, tries fastboot only if unlockable |

It also reports: manufacturer, model, codename, Android version/SDK, SoC, ABI, verified-boot state,
bootloader lock state, active slot, and whether the phone is already rooted (and with what).

## Install

### Termux (root a phone over USB-OTG)
```bash
pkg install -y git android-tools
git clone https://github.com/<you>/Alpharooter.git
cd Alpharooter
./install.sh          # symlinks alpharooter into $PREFIX/bin
alpharooter --setup -y   # auto-install termux-api + termux-adb for rootless OTG
```
A non-rooted host phone needs `termux-adb`/`termux-fastboot` (installed by `--setup` on Termux);
plain `android-tools` can only reach USB on a rooted host. USB-OTG still needs host-mode support and
the `termux-usb` permission prompt. A PC remains the more dependable path for fastboot flashing.

### Linux / macOS (recommended for USB reliability)
```bash
git clone https://github.com/<you>/Alpharooter.git
cd Alpharooter
./install.sh
# Linux deps:   sudo apt install android-sdk-platform-tools adb fastboot
# Arch:         sudo pacman -S android-tools
# macOS:        brew install android-platform-tools
```

No install needed — you can also run it in place: `./alpharooter`.

## Usage

```bash
alpharooter                 # interactive: detect -> report -> suggest -> guide
alpharooter --detect        # read-only: what is connected and what state it's in
alpharooter --status        # alias for --detect
alpharooter --root          # guided root workflow (prompts for the stock boot image)
alpharooter --root boot.img # same, but pass the stock boot/init_boot.img up front
alpharooter --unlock        # guided bootloader unlock only
alpharooter --flash patched.img --partition boot
alpharooter --module ZIP    # install a Magisk module zip (device must already be rooted)
alpharooter --setup         # provision adb/fastboot + optional tools + udev
alpharooter --setup -y      # non-interactive: auto-install everything it can
alpharooter --doctor        # audit toolchain/drivers and required hardware
alpharooter --ios           # read-only iOS detection + jailbreak advisory
alpharooter --payloads      # read-only explanation of the iOS jailbreak payload chain
alpharooter --jailbreak     # launch an installed palera1n/checkra1n on your owned device
alpharooter --allow-self ...  # permit acting on the phone running the tool (off by default)
alpharooter -y | --yes | --auto   # auto-accept install prompts (same as --setup -y)
alpharooter --no-color      # disable ANSI colors (or NO_COLOR=1)
alpharooter --version
alpharooter --help

# Wireless ADB (Wi-Fi)
alpharooter --pair HOST:PORT CODE   # Android 11+ wireless debugging pairing
alpharooter --connect HOST:PORT     # connect over Wi-Fi (e.g. 192.168.1.50:5555)
alpharooter --tcpip [PORT]          # switch a USB-attached device to TCP (default 5555)
alpharooter --disconnect [HOST:PORT]
```

## Wireless (ADB over Wi-Fi)
Wireless works for the **ADB side** of rooting: detection, installing the Magisk APK, pushing the
stock image, pulling the patched image, rebooting, and verifying root. Typical flow:

```bash
# Android 11+: enable Wireless debugging, Pair device with pairing code
alpharooter --pair 192.168.1.50:41234 123456
alpharooter --connect 192.168.1.50:5555
alpharooter --detect
alpharooter --root            # patch over Wi-Fi
```

**What wireless cannot do:** unlock the bootloader or flash the boot partition. Fastboot is USB-only
on stock devices — there is no legitimate wireless fastboot. When `--root` gets to the flash step on a
Wi-Fi connection, Alpharooter saves the patched image, tells you to plug in USB, and then finishes the
flash over fastboot. If wireless is your only option and the bootloader is already unlocked, you still
need one USB connection for the initial flash (after that, Magisk "Direct Install" updates run on-device).

### Bluetooth
There is no ADB-over-Bluetooth and no fastboot-over-Bluetooth on Android. Bluetooth tethering / PAN only
gives the phone an IP address on a network, so the *only* thing it can do is carry the same TCP-based ADB
session (`adb connect <bt-tethered-ip>:5555`). That means:

- You can use `alpharooter --connect <ip>:5555` over a Bluetooth-tethered network if the target's adbd is
  already listening on TCP — but it is slow and fragile, and no faster or more capable than Wi-Fi.
- It still **cannot** unlock the bootloader or flash a boot image. Those steps need USB fastboot.
- There is no legitimate "root over Bluetooth" transport; anything claiming otherwise is an exploit or fake.

So: Wi-Fi ADB is genuinely useful for the ADB-side work; Bluetooth is only a slower way to reach that
same ADB/TCP endpoint, not a rooting transport of its own.

### The standard fastboot + Magisk flow Alpharooter automates
1. Confirm device, bootloader state, and that `OEM unlocking` is enabled.
2. Unlock bootloader (fastboot; **wipes data**, with a typed confirmation).
3. Obtain the **stock** `boot.img` (Android <13) or `init_boot.img` (Android 13+) that matches your build.
   On `userdebug` builds it can dump it straight off the device.
4. Push it to the phone, patch it with the Magisk app, pull the `magisk_patched-*.img`.
5. Reboot to fastboot, flash to the correct slot, reboot, and verify root.

## Safety / what to expect
- **Unlocking wipes all data.** Back up first.
- **Flashing the wrong image bootloops the device.** Use the exact firmware for your build.
- **Samsung:** unlocking trips Knox permanently on most models (Samsung Pay, Secure Folder, some banking apps break).
- **Xiaomi:** account binding imposes a wait period.
- The tool refuses to flash if it sees a locked bootloader, and asks you to type `FLASH` / `UNLOCK` before destructive steps.

## It will not root the phone it is running on
If you run Alpharooter on Android (Termux/Horus), it only acts on the device it reaches over
**ADB/fastboot** — normally the *other* phone on USB-OTG. As a safeguard, when it runs on Android it
compares the ADB target's serial/`ro.product.device`/fingerprint with the local device and, if they
match (or the target is a `localhost`/TCP connection), it **refuses** to unlock/flash unless you
explicitly pass `--allow-self` (or set `ALLOW_SELF=1`). This guard is best-effort, so always confirm
`alpharooter --detect` shows the serial of the phone you actually intend to modify.

## Real tools only
Nothing in this repo simulates or fakes a device. It shells out to the real `adb` and `fastboot` from
Android platform-tools and to the real Magisk app on the phone. If they are missing, `--setup` tells you
how to install them (or installs them via your package manager).

## iOS (jailbreak) — front-end only
iOS has no ADB, fastboot, bootloader unlock, or Magisk, so it is **not** a rooting target for the
Android workflow. "Rooting" iOS means **jailbreaking**, which is chip- and iOS-version-specific.

- `alpharooter --ios` — **read-only** detection via `libimobiledevice` (model, iOS version) plus an
  honest advisory. It does not modify the device.
- `alpharooter --payloads` — **read-only**, chip-aware explanation of the jailbreak payload chain
  (DFU → checkm8 BootROM pwn → early-boot payload → bootstrap → loader + tweak runtime), so you know
  what each stage does to the device before consenting. It is documentation only: **no payload or
  exploit code ships in this repo** — every stage described runs inside the backend you install.
  `--jailbreak` shows the same explanation before its typed confirmation.
- `alpharooter --jailbreak` — detects an open-source backend you installed yourself and launches it,
  after a typed `JAILBREAK` confirmation. Alpharooter ships **no exploit code** and downloads nothing.

Supported backends (install from their official sources):
| Backend | Coverage | Host |
|---|---|---|
| `palera1n` | A5–A11 (checkm8 bootrom) | Linux / macOS |
| `checkra1n` | A5–A11 (checkm8 bootrom) | Linux / macOS |

Reality: **A12 and newer have no public bootrom jailbreak**, and many modern iOS versions on older
chips have none either. `--jailbreak` refuses to pretend otherwise; check canijailbreak.com for your
exact device + iOS version. You can pass extra backend flags with `AR_JB_ARGS`, e.g.
`AR_JB_ARGS='-l -v' alpharooter --jailbreak`.

## Required hardware and software

Run `alpharooter --doctor` at any time to see exactly what's present/missing, and `alpharooter --setup`
to provision the software side. Physical hardware cannot be installed — you must supply it.

### Physical hardware (you provide)
| Need | Why |
|---|---|
| The **target Android phone** (that you own) | The device being rooted |
| A **USB data cable** (not charge-only) | ADB, and mandatory for fastboot flashing |
| A **computer** (Linux/macOS/Windows) | Fastboot flashing is USB-only; a PC is the reliable path |
| **USB-OTG adapter** + host-mode support | Only if you insist on phone-to-phone from Termux (often unreliable) |
| **Wi-Fi/LAN** (or BT tether) | Wireless ADB for detect/patch only |
| Windows PC *or* Linux/macOS + Heimdall | Samsung Download-mode flashing |
| USB cable (+ maybe test points) | MediaTek BROM via mtkclient |

### Software (auto-provisioned by `--setup`, audited by `--doctor`)
Simply running the tool also checks/installs the core dependencies it can (you'll see prompts;
`-y` accepts them all non-interactively) and caches the Magisk APK before a root run. `--setup`
installs the fuller set via your package manager (or official Google platform-tools), and
`--setup -y` / `-y` accepts every prompt:
- `adb` + `fastboot` (Android platform-tools) — the core requirement.
- `libusb`, `usbutils` (`lsusb`) — USB access/debugging.
- `python3` + `pip`, `mtkclient` — MediaTek BROM backend (dump / write / seccfg unlock). mtkclient is not
  on PyPI; `--setup` installs it from the official `bkerler/mtkclient` GitHub repo.
- `heimdall` — Samsung Download-mode flash backend on Linux/macOS (Odin is Windows-only).
- `libimobiledevice` + `usbmuxd` — iOS detection (`--ios` / `--jailbreak`).
- **Magisk APK** — downloaded from the official `topjohnwu/Magisk` GitHub release, cached locally, and
  `adb install`ed to the target when missing (override with `MAGISK_APK=/path/Magisk.apk`). The APK
  binary is not committed to this repo.
- Linux **udev rules** — non-root `adb`/`fastboot` USB access.
- Termux: `android-tools`, `termux-api`, and optionally `termux-adb` (rootless USB-OTG).
- iOS jailbreak backends `palera1n`/`checkra1n` — **not bundled or auto-downloaded** (no exploits
  shipped); install the one you want from its official source, then use `--jailbreak`.

Provisions software only — you still must supply the devices, cables, and (for fastboot) USB host.

The tool only ever invokes these real programs; there are no bundled fakes or emulators.

## Uninstall
```bash
rm -f "${PREFIX:-$HOME/.local}/bin/alpharooter"
rm -rf "${PREFIX:-$HOME/.local/share}/alpharooter"   # Termux uses $PREFIX/share
```

## Disclaimer
Use only on devices you own. Rooting can void warranties, trip security features, and brick hardware.
You are responsible for what you flash. Provided under the MIT License, without warranty.
