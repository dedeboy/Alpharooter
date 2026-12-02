#!/usr/bin/env bash
# shellcheck shell=bash

have_any() {
  local c
  for c in "$@"; do have "$c" && return 0; done
  return 1
}

have_bin() { type -P "$1" >/dev/null 2>&1; }

resolve_backends() {
  local want_adb="${AR_ADB:-}" want_fb="${AR_FASTBOOT:-}"
  if [ -z "$want_adb" ]; then
    if [ "${ENV_KIND:-}" = "termux" ] && have_bin termux-adb; then
      want_adb="termux-adb"
    else
      want_adb="adb"
    fi
  fi
  if [ -z "$want_fb" ]; then
    if [ "${ENV_KIND:-}" = "termux" ] && have_bin termux-fastboot; then
      want_fb="termux-fastboot"
    else
      want_fb="fastboot"
    fi
  fi
  ADB_BIN="$want_adb"; FASTBOOT_BIN="$want_fb"
  export ADB_BIN FASTBOOT_BIN
}

adb_available()      { [ -n "${ADB_BIN:-}" ] && have_bin "$ADB_BIN"; }
fastboot_available() { [ -n "${FASTBOOT_BIN:-}" ] && have_bin "$FASTBOOT_BIN"; }

adb()      { command "$ADB_BIN" "$@"; }
fastboot() { command "$FASTBOOT_BIN" "$@"; }

detect_pkg_mgr() {
  if [ -n "${TERMUX_VERSION:-}" ] || [ -d "/data/data/com.termux/files/usr" ]; then
    printf 'pkg'; return
  fi
  if have apt-get; then printf 'apt'
  elif have pacman; then printf 'pacman'
  elif have dnf; then printf 'dnf'
  elif have apk; then printf 'apk'
  elif have brew; then printf 'brew'
  else printf 'none'; fi
}

compute_sudo() {
  if [ "$(id -u 2>/dev/null)" = "0" ]; then SUDO=""
  elif have sudo; then SUDO="sudo"
  else SUDO=""; fi
  export SUDO
}

pkg_install() {
  local mgr; mgr="$(detect_pkg_mgr)"; compute_sudo
  case "$mgr" in
    pkg)    pkg install -y "$@" ;;
    apt)    $SUDO apt-get update && $SUDO apt-get install -y "$@" ;;
    pacman) $SUDO pacman -S --needed --noconfirm "$@" ;;
    dnf)    $SUDO dnf install -y "$@" ;;
    apk)    $SUDO apk add "$@" ;;
    brew)   brew install "$@" ;;
    *)      return 1 ;;
  esac
}

resolve_pkg() {
  local comp="$1" mgr="$2"
  case "$comp" in
    android-tools)
      case "$mgr" in
        apt) echo android-sdk-platform-tools ;;
        pacman|dnf|apk|pkg) echo android-tools ;;
        brew) echo android-platform-tools ;;
      esac ;;
    python)
      case "$mgr" in apt|dnf|apk) echo python3 ;; pacman|brew|pkg) echo python ;; esac ;;
    pip)
      case "$mgr" in
        apt|dnf) echo python3-pip ;; pacman) echo python-pip ;; apk) echo py3-pip ;;
        brew|pkg) echo "" ;;
      esac ;;
    libusb)
      case "$mgr" in apt) echo libusb-1.0-0 ;; dnf) echo libusb1 ;; *) echo libusb ;; esac ;;
    heimdall)
      case "$mgr" in apt) echo heimdall-flash ;; pacman|dnf|brew) echo heimdall ;; *) echo "" ;; esac ;;
    usbutils)
      case "$mgr" in pkg) echo "" ;; *) echo usbutils ;; esac ;;
    libimobiledevice)
      case "$mgr" in
        apt) echo libimobiledevice-utils ;;
        pacman|dnf|brew|apk) echo libimobiledevice ;;
        *) echo "" ;;
      esac ;;
    usbmuxd)
      case "$mgr" in
        apt|pacman|dnf) echo usbmuxd ;;
        *) echo "" ;;
      esac ;;
    udev-rules)
      case "$mgr" in apt) echo android-sdk-platform-tools-common ;; pacman) echo android-udev ;; *) echo "" ;; esac ;;
  esac
}

install_component() {
  local comp="$1" mgr pkg
  mgr="$(detect_pkg_mgr)"
  if [ "$mgr" = "none" ]; then
    warn "No supported package manager found for '$comp'."
    return 1
  fi
  pkg="$(resolve_pkg "$comp" "$mgr")"
  if [ -z "$pkg" ]; then
    warn "No package mapping for '$comp' on '$mgr'; install it manually."
    return 1
  fi
  info "Installing $comp -> $pkg ($mgr)"
  pkg_install "$pkg" || { err "Install failed for $comp."; return 1; }
  ok "$comp installed."
}

ensure_tools() {
  prepend_bundled_tools
  resolve_backends
  local missing=0
  adb_available      || { warn "adb backend not found (${ADB_BIN:-adb})"; missing=1; }
  fastboot_available || { warn "fastboot backend not found (${FASTBOOT_BIN:-fastboot})"; missing=1; }
  [ "$missing" -eq 0 ] && { ok "adb + fastboot present"; return 0; }

  info "How to install platform-tools:"
  http_hint

  if [ -n "${TERMUX_VERSION:-}" ] && want "Install android-tools now via pkg?" y; then
    install_component android-tools
  elif [ "${ENV_KIND:-}" = "linux" ] && want "Install android-tools now (may need sudo)?" y; then
    install_component android-tools
  elif [ "${ENV_KIND:-}" = "macos" ] && have brew && want "Install via brew now?" y; then
    install_component android-tools
  fi

  prepend_bundled_tools
  resolve_backends
  hash -r 2>/dev/null || true

  if ! adb_available || ! fastboot_available; then
    warn "platform-tools still missing."
    if want "Download the official Google platform-tools now (~15MB)?" y; then
      fetch_platform_tools
      resolve_backends
    fi
  fi

  adb_available && fastboot_available && ok "platform-tools ready"
}

drivers_hint() {
  case "${ENV_KIND:-}" in
    windows)
      step "Windows USB drivers (required for adb/fastboot)"
      bullet "Install the Google USB Driver via Android SDK Manager, or your OEM's USB driver package."
      bullet "Some devices need a WinUSB/bootloader driver (use Zadig to bind WinUSB to the fastboot interface)."
      bullet "After installing, replug USB and accept any driver/authorization prompt."
      ;;
    macos)
      detail "macOS needs no extra USB driver for adb/fastboot."
      ;;
    linux)
      detail "Linux needs udev rules (not a driver): run 'alpharooter --setup' and install them for non-root USB access."
      ;;
    termux)
      detail "Termux talks to USB via termux-usb (USB-OTG); no PC-style driver is involved."
      ;;
  esac
}

require_adb() {
  adb_available || die "adb backend missing (${ADB_BIN:-adb}). Run 'alpharooter --setup'."
}

tools_dir() {
  if [ -n "${AR_TOOLS_DIR:-}" ]; then printf '%s' "$AR_TOOLS_DIR"; return; fi
  if [ -n "${TERMUX_VERSION:-}" ]; then
    printf '%s' "${PREFIX:-/data/data/com.termux/files/usr}/share/alpharooter/tools"
  else
    printf '%s' "$HOME/.local/share/alpharooter/tools"
  fi
}

prepend_bundled_tools() {
  local d; d="$(tools_dir)/platform-tools"
  if [ -d "$d" ]; then
    case ":$PATH:" in
      *":$d:"*) : ;;
      *) PATH="$d:$PATH"; export PATH ;;
    esac
  fi
}

fetch_platform_tools() {
  local dir; dir="$(tools_dir)"
  mkdir -p "$dir" 2>/dev/null || { err "Cannot create $dir"; return 1; }
  local url
  case "$(uname -s 2>/dev/null)" in
    Darwin) url="https://dl.google.com/android/repository/platform-tools-latest-darwin.zip" ;;
    MINGW*|MSYS*|CYGWIN*) url="https://dl.google.com/android/repository/platform-tools-latest-windows.zip" ;;
    Linux) url="https://dl.google.com/android/repository/platform-tools-latest-linux.zip" ;;
    *) err "Unsupported OS for automatic platform-tools download."; return 1 ;;
  esac
  if ! have unzip; then
    warn "unzip is required to extract platform-tools."
    if want "Install unzip via your package manager?" y; then
      pkg_install unzip || true
    fi
    have unzip || { err "unzip still missing; cannot extract."; return 1; }
  fi
  local zip="$dir/platform-tools.zip"
  info "Downloading $url"
  if have curl; then
    curl -fL --retry 2 "$url" -o "$zip" || { err "Download failed."; return 1; }
  elif have wget; then
    wget -O "$zip" "$url" || { err "Download failed."; return 1; }
  else
    err "Need curl or wget to download platform-tools."; return 1
  fi
  rm -rf "$dir/platform-tools"
  unzip -oq "$zip" -d "$dir" || { err "Extraction failed."; rm -f "$zip"; return 1; }
  rm -f "$zip"
  prepend_bundled_tools
  hash -r 2>/dev/null || true
  if [ -x "$dir/platform-tools/adb" ] || [ -x "$dir/platform-tools/adb.exe" ]; then
    ok "Installed official platform-tools to $dir/platform-tools"
    return 0
  fi
  err "adb not found after extraction."
  return 1
}

magisk_cache_apk() {
  printf '%s' "$(tools_dir)/magisk/Magisk.apk"
}

fetch_magisk_apk() {
  MAGISK_APK_PATH=""
  local apk url json tmp
  apk="$(magisk_cache_apk)"
  if [ -s "$apk" ]; then MAGISK_APK_PATH="$apk"; return 0; fi
  mkdir -p "$(dirname "$apk")" 2>/dev/null || { err "Cannot create $(dirname "$apk")"; return 1; }

  url="${MAGISK_APK_URL:-}"
  if [ -z "$url" ]; then
    json=""
    if have curl; then
      json="$(curl -fsSL --max-time 25 https://api.github.com/repos/topjohnwu/Magisk/releases/latest 2>/dev/null)"
    elif have wget; then
      json="$(wget -qO- --timeout=25 https://api.github.com/repos/topjohnwu/Magisk/releases/latest 2>/dev/null)"
    fi
    url="$(printf '%s\n' "$json" | grep -o '"browser_download_url": *"[^"]*\.apk"' | grep -o 'https[^"]*\.apk' | grep -v 'app-debug' | head -n1)"
    [ -z "$url" ] && url="$(printf '%s\n' "$json" | grep -o 'https[^"]*\.apk' | head -n1)"
  fi
  [ -z "$url" ] && url="https://github.com/topjohnwu/Magisk/releases/latest/download/app-debug.apk"

  info "Downloading official Magisk APK: $url"
  tmp="$apk.part"
  if have curl; then
    curl -fL --retry 2 --max-time 180 "$url" -o "$tmp" || { rm -f "$tmp"; err "Magisk download failed."; return 1; }
  elif have wget; then
    wget -q -O "$tmp" "$url" || { rm -f "$tmp"; err "Magisk download failed."; return 1; }
  else
    err "Need curl or wget to download Magisk."; return 1
  fi
  mv "$tmp" "$apk" || { err "Could not save Magisk APK."; return 1; }
  ok "Magisk APK cached: $apk"
  MAGISK_APK_PATH="$apk"
  return 0
}

ensure_magisk_apk_cached() {
  local apk; apk="$(magisk_cache_apk)"
  [ -s "$apk" ] && return 0
  if want "Download and cache the official Magisk APK now?" y; then
    fetch_magisk_apk && return 0
  fi
  return 1
}

install_udev_rules() {
  [ "${ENV_KIND:-}" = "linux" ] || { warn "udev rules only apply to Linux."; return 1; }
  if ls /etc/udev/rules.d/*android* /usr/lib/udev/rules.d/*android* /lib/udev/rules.d/*android* >/dev/null 2>&1; then
    ok "Android udev rules already present."; return 0
  fi
  if want "Install udev rules from your package manager (needs sudo)?" y; then
    install_component udev-rules && return 0
  fi
  warn "Falling back to writing /etc/udev/rules.d/51-android.rules (needs sudo)."
  if ! want "Write curated 51-android.rules now?" y; then return 1; fi
  compute_sudo
  local tmp; tmp="$(mktemp 2>/dev/null || printf '/tmp/51-android.rules')"
  cat > "$tmp" <<'RULES'
# Alpharooter - Android vendor USB access (non-root adb/fastboot)
ACTION!="add", GOTO="android_rules_end"
SUBSYSTEM!="usb", GOTO="android_rules_end"
ENV{DEVTYPE}!="usb_device", GOTO="android_rules_end"

# Google / Pixel
ATTR{idVendor}=="18d1", MODE="0666", GROUP="plugdev", TAG+="uaccess"
# Samsung
ATTR{idVendor}=="04e8", MODE="0666", GROUP="plugdev", TAG+="uaccess"
# Xiaomi / Redmi / POCO
ATTR{idVendor}=="2717", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="18d1", MODE="0666", GROUP="plugdev", TAG+="uaccess"
# Qualcomm
ATTR{idVendor}=="05c6", MODE="0666", GROUP="plugdev", TAG+="uaccess"
# MediaTek
ATTR{idVendor}=="0e8d", MODE="0666", GROUP="plugdev", TAG+="uaccess"
# OnePlus / BBK (Oppo/Realme/Vivo)
ATTR{idVendor}=="2a70", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="22d9", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="2d95", MODE="0666", GROUP="plugdev", TAG+="uaccess"
# Motorola
ATTR{idVendor}=="22b8", MODE="0666", GROUP="plugdev", TAG+="uaccess"
# Sony
ATTR{idVendor}=="0fce", MODE="0666", GROUP="plugdev", TAG+="uaccess"
# LG / HTC / Huawei / ZTE / Lenovo / Asus / Acer / Nvidia / Intel / Unisoc
ATTR{idVendor}=="1004", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="0bb4", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="12d1", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="19d2", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="17ef", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="0b05", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="0502", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="0955", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="8087", MODE="0666", GROUP="plugdev", TAG+="uaccess"
ATTR{idVendor}=="1782", MODE="0666", GROUP="plugdev", TAG+="uaccess"

LABEL="android_rules_end"
RULES
  if $SUDO cp "$tmp" /etc/udev/rules.d/51-android.rules && \
     { $SUDO udevadm control --reload-rules 2>/dev/null; $SUDO udevadm trigger 2>/dev/null; true; }; then
    ok "Installed /etc/udev/rules.d/51-android.rules"
    bullet "Replug the USB cable (or run: adb kill-server) for it to take effect."
  else
    err "Could not write udev rules (need root/sudo)."
    rm -f "$tmp"; return 1
  fi
  rm -f "$tmp"
}

mtkclient_present() {
  have mtk && return 0
  python3 -c 'import mtkclient' >/dev/null 2>&1 && return 0
  return 1
}

# Resolve the mtkclient entry point (prefer the `mtk` console script).
mtk_bin() {
  if have mtk; then
    printf 'mtk'
    return 0
  fi
  if have python3 && python3 -c 'import mtkclient' >/dev/null 2>&1; then
    printf 'python3 -m mtkclient'
    return 0
  fi
  return 1
}

# Run mtkclient with argv (no shell). Returns 127 if not installed.
mtk_run() {
  local bin
  bin="$(mtk_bin)" || { err "mtkclient not installed. Run: pip install git+https://github.com/bkerler/mtkclient.git"; return 127; }
  # shellcheck disable=SC2086
  $bin "$@"
}

# Install mtkclient (not on PyPI; falls back to the GitHub repo). Returns 1 on failure.
install_mtkclient() {
  have python3 || { err "python3 required for mtkclient"; return 1; }
  if ! python3 -m pip --version >/dev/null 2>&1; then
    info "pip missing; bootstrapping with python3 -m ensurepip --user"
    python3 -m ensurepip --user >/dev/null 2>&1 || install_component pip || true
    python3 -m pip --version >/dev/null 2>&1 || { err "pip unavailable; install pip and re-run."; return 1; }
  fi
  info "python3 -m pip install --user mtkclient"
  if python3 -m pip install --user mtkclient 2>/dev/null && mtkclient_present; then
    ok "mtkclient installed."
    return 0
  fi
  info "Not on PyPI (or incomplete); installing from GitHub"
  info "python3 -m pip install --user git+https://github.com/bkerler/mtkclient.git"
  if python3 -m pip install --user "git+https://github.com/bkerler/mtkclient.git" && mtkclient_present; then
    ok "mtkclient installed."
    return 0
  fi
  err "mtkclient install failed; run manually: pip install git+https://github.com/bkerler/mtkclient.git"
  return 1
}

heimdall_bin() {
  if have heimdall; then printf 'heimdall'; return 0; fi
  if have heimdall-flash; then printf 'heimdall-flash'; return 0; fi
  return 1
}

heimdall_run() {
  local bin
  bin="$(heimdall_bin)" || { err "Heimdall not installed (apt install heimdall-flash)."; return 127; }
  "$bin" "$@"
}

libusb_present() {
  if have pkg-config && pkg-config --exists libusb-1.0 2>/dev/null; then return 0; fi
  if have ldconfig && ldconfig -p 2>/dev/null | grep -qi 'libusb-1.0'; then return 0; fi
  if have brew && brew list libusb >/dev/null 2>&1; then return 0; fi
  return 1
}

doctor_row() {
  local label="$1"; shift
  if have_any "$@"; then
    printf '  %s[+]%s %-16s %s\n' "$C_GREEN" "$C_RESET" "$label" "$(command -v "$1" 2>/dev/null || echo present)"
  else
    printf '  %s[!]%s %-16s %sMISSING%s\n' "$C_YELLOW" "$C_RESET" "$label" "$C_RED" "$C_RESET"
  fi
}

doctor() {
  step "Capability / toolchain audit"
  local mgr; mgr="$(detect_pkg_mgr)"
  printf '  %-16s %s\n' "OS / env"  "${ENV_KIND:-unknown} ($(uname -s 2>/dev/null))"
  printf '  %-16s %s\n' "Package mgr" "$mgr"
  printf '  %-16s %s\n' "Root/sudo"   "$( [ "$(id -u 2>/dev/null)" = 0 ] && echo root || { have sudo && echo sudo || echo none; } )"
  echo
  if adb_available; then
    printf '  %s[+]%s %-16s %s (%s)\n' "$C_GREEN" "$C_RESET" "adb" "$(type -P "$ADB_BIN")" "$ADB_BIN"
  else
    printf '  %s[!]%s %-16s %sMISSING%s (%s)\n' "$C_YELLOW" "$C_RESET" "adb" "$C_RED" "$C_RESET" "${ADB_BIN:-adb}"
  fi
  if fastboot_available; then
    printf '  %s[+]%s %-16s %s (%s)\n' "$C_GREEN" "$C_RESET" "fastboot" "$(type -P "$FASTBOOT_BIN")" "$FASTBOOT_BIN"
  else
    printf '  %s[!]%s %-16s %sMISSING%s (%s)\n' "$C_YELLOW" "$C_RESET" "fastboot" "$C_RED" "$C_RESET" "${FASTBOOT_BIN:-fastboot}"
  fi
  if [ "${ENV_KIND:-}" = "termux" ] && { [ "${ADB_BIN:-}" = "adb" ] || [ "${FASTBOOT_BIN:-}" = "fastboot" ]; }; then
    printf '  %s[!]%s %-16s %s\n' "$C_YELLOW" "$C_RESET" "termux-adb" "not installed — USB-OTG to another phone needs it (host unrooted)"
  fi
  doctor_row python3 python3
  doctor_row pip pip3 pip
  doctor_row heimdall heimdall
  if [ "${ENV_KIND:-}" = "termux" ]; then
    printf '  %s[!]%s %-16s %s\n' "$C_YELLOW" "$C_RESET" "lsusb" "n/a on Termux (root-repo only); use 'termux-usb -l'"
  else
    doctor_row lsusb lsusb
  fi
  doctor_row ideviceinfo ideviceinfo
  doctor_row palera1n palera1n
  doctor_row checkra1n checkra1n
  doctor_row usbmuxd usbmuxd
  local magisk_apk; magisk_apk="$(magisk_cache_apk)"
  if [ -s "$magisk_apk" ]; then
    printf '  %s[+]%s %-16s %s\n' "$C_GREEN" "$C_RESET" "Magisk APK" "$magisk_apk"
  else
    printf '  %s[!]%s %-16s %s\n' "$C_YELLOW" "$C_RESET" "Magisk APK" "not cached (--setup downloads; or MAGISK_APK=/path)"
  fi

  if libusb_present; then
    printf '  %s[+]%s %-16s %s\n' "$C_GREEN" "$C_RESET" "libusb" "present"
  else
    printf '  %s[!]%s %-16s %sMISSING%s (needed by heimdall/mtkclient)\n' "$C_YELLOW" "$C_RESET" "libusb" "$C_RED" "$C_RESET"
  fi
  if mtkclient_present; then
    printf '  %s[+]%s %-16s %s\n' "$C_GREEN" "$C_RESET" "mtkclient" "present"
  else
    printf '  %s[!]%s %-16s %sMISSING%s (MediaTek BROM path)\n' "$C_YELLOW" "$C_RESET" "mtkclient" "$C_RED" "$C_RESET"
  fi
  if [ "${ENV_KIND:-}" = "linux" ]; then
    if ls /etc/udev/rules.d/*android* /usr/lib/udev/rules.d/*android* /lib/udev/rules.d/*android* >/dev/null 2>&1; then
      printf '  %s[+]%s %-16s %s\n' "$C_GREEN" "$C_RESET" "udev rules" "present"
    else
      printf '  %s[!]%s %-16s %sMISSING%s (non-root USB access)\n' "$C_YELLOW" "$C_RESET" "udev rules" "$C_RED" "$C_RESET"
    fi
  fi
  if [ "${ENV_KIND:-}" = "termux" ]; then
    doctor_row termux-usb termux-usb
    doctor_row termux-api termux-api
  fi

  echo
  detect_mode 2>/dev/null || true
  if [ -n "${SERIAL:-}" ]; then
    printf '  %s[+]%s %-16s %s (%s)\n' "$C_GREEN" "$C_RESET" "device" "$SERIAL" "$(connection_kind 2>/dev/null || echo "-")"
  else
    printf '  %s[!]%s %-16s %s\n' "$C_YELLOW" "$C_RESET" "device" "none connected/authorized"
  fi

  echo
  drivers_hint
}

print_hardware_checklist() {
  step "Physical hardware you must provide (cannot be installed)"
  bullet "The target Android phone (one you own)."
  bullet "A USB *data* cable (many charge-only cables do not carry data)."
  bullet "For the flash step: a computer with USB (fastboot is USB-only), or a phone with working USB-OTG host mode."
  bullet "Phone-to-phone on Termux: a USB-OTG adapter + a device that supports USB host mode (often unreliable)."
  bullet "Samsung: a Windows PC for Odin, or Linux/macOS with Heimdall + libusb."
  bullet "MediaTek BROM: USB cable; some units also need test-point/EDL access."
  bullet "Wireless ADB: target and host on the same Wi-Fi/LAN (or Bluetooth tether for the same slow TCP link)."
}

offer_optional_installs() {
  step "Optional components (install what your path needs)"

  if [ -s "$(magisk_cache_apk)" ]; then
    ok "Magisk APK already cached: $(magisk_cache_apk)"
  elif want "Download the official Magisk APK now (cached for device install)?" y; then
    fetch_magisk_apk || warn "Magisk APK not downloaded; supply one with MAGISK_APK=/path/apk"
  fi

  if [ "${ENV_KIND:-}" = "termux" ] && { ! have termux-usb || ! have termux-api; } && want "Install termux-api (USB-OTG helpers)?" y; then
    pkg_install termux-api
  fi
  if [ "${ENV_KIND:-}" = "termux" ]; then
    bullet "Also install the Termux:API *app* (F-Droid); termux-usb/termux-adb use it as the USB bridge."
  fi
  if [ "${ENV_KIND:-}" = "termux" ] && ! have_bin termux-adb; then
    warn "Plain Termux adb/fastboot only see USB when the HOST phone is rooted."
    bullet "termux-adb provides patched termux-adb/termux-fastboot for rootless USB-OTG."
    bullet "Repo: https://github.com/nohajc/termux-adb"
    if want "Install termux-adb now (runs its upstream install.sh, adds apt repo)?" y; then
      if have curl; then
        info "curl -s https://raw.githubusercontent.com/nohajc/termux-adb/master/install.sh | bash"
        curl -fsSL https://raw.githubusercontent.com/nohajc/termux-adb/master/install.sh | bash \
          || err "termux-adb install failed; run the command above manually"
        resolve_backends
      else
        err "curl required; install it or run the upstream installer manually"
      fi
    fi
  fi

  if ! have python3 && want "Install Python 3 (needed for mtkclient)?" y; then
    install_component python
  fi
  if ! have_any pip pip3 && have_any python3 && want "Install pip?" y; then
    install_component pip
  fi
  if ! libusb_present && want "Install libusb (needed by heimdall/mtkclient)?" y; then
    install_component libusb
  fi
  if [ "${ENV_KIND:-}" != "termux" ]; then
    if ! have heimdall && want "Install Heimdall (Samsung flashing on Linux/macOS)?" y; then
      install_component heimdall
    fi
    if ! have lsusb && want "Install usbutils (lsusb, for USB debugging)?" y; then
      install_component usbutils
    fi
    if ! have ideviceinfo && want "Install libimobiledevice (read-only iOS device info)?" y; then
      install_component libimobiledevice
    fi
    if [ "${ENV_KIND:-}" != "macos" ] && ! have usbmuxd && want "Install usbmuxd (iOS USB multiplexer)?" y; then
      install_component usbmuxd
    fi
    if { [ "${ENV_KIND:-}" = "linux" ] || [ "${ENV_KIND:-}" = "macos" ]; } && ! have_any palera1n checkra1n; then
      info "iOS jailbreak uses a backend you install (not bundled, no exploit downloaded):"
      bullet "palera1n  https://github.com/palera1n/palera1n  (A5-A11 bootrom)"
      bullet "checkra1n https://checkra.in                    (A5-A11 bootrom)"
      bullet "After installing one, run: alpharooter --jailbreak"
    fi
    if [ "${ENV_KIND:-}" = "linux" ] && want "Install Android udev rules for non-root USB access?" y; then
      install_udev_rules
    fi
  else
    bullet "Heimdall/iOS tools are PC-side and not packaged for Termux; skipped here."
    bullet "lsusb (usbutils) is root-repo-only on Termux and needs root; use 'termux-usb -l' to list USB devices."
  fi
  if ! mtkclient_present && have_any python3 && want "Install mtkclient (MediaTek BROM toolkit; pip, GitHub fallback)?" y; then
    install_mtkclient
  fi
}
