#!/usr/bin/env bash
# shellcheck shell=bash

detect_environment() {
  ENV_KIND="unknown"
  case "$(uname -s 2>/dev/null)" in
    Linux)
      if [ -n "${TERMUX_VERSION:-}" ] || [ -d "/data/data/com.termux/files/usr" ]; then
        ENV_KIND="termux"
      else
        ENV_KIND="linux"
      fi
      ;;
    Darwin) ENV_KIND="macos" ;;
    MINGW*|MSYS*|CYGWIN*) ENV_KIND="windows" ;;
  esac
  export ENV_KIND
  resolve_backends
}

adbp() { run_timeout 10 "${ADB_BIN:-adb}" -s "$SERIAL" shell getprop "$1" 2>/dev/null | tr -d '\r\n'; }

adb_shell() { adb -s "$SERIAL" shell "$@" 2>/dev/null | tr -d '\r'; }

host_is_android() {
  [ -n "${TERMUX_VERSION:-}" ] && return 0
  [ -d "/data/data/com.termux/files/usr" ] && return 0
  [ -x "/system/bin/getprop" ] && return 0
  [ -f "/system/build.prop" ] && return 0
  return 1
}

local_getprop() {
  if have getprop; then
    getprop "$1" 2>/dev/null | tr -d '\r\n'
  elif [ -x "/system/bin/getprop" ]; then
    "/system/bin/getprop" "$1" 2>/dev/null | tr -d '\r\n'
  elif [ -r "/system/build.prop" ] && [ "$1" = "ro.product.device" ]; then
    sed -n 's/^ro\.product\.device=//p' "/system/build.prop" 2>/dev/null | head -n1 | tr -d '\r\n'
  else
    printf ''
  fi
}

assert_not_self() {
  [ "${DEVICE_MODE:-}" = "adb" ] || return 0
  local override="${ALLOW_SELF:-0}" self_like=0 reason=""

  case "${SERIAL:-}" in
    *127.0.0.1*|*localhost*|*\[::1\]*|*::1*)
      self_like=1
      reason="ADB target '${SERIAL}' is a localhost/TCP connection"
      ;;
  esac

  if host_is_android; then
    local ldev lfp lser tdev tfp tser
    ldev="$(local_getprop ro.product.device)"
    lfp="$(local_getprop ro.build.fingerprint)"
    lser="$(local_getprop ro.serialno)"
    tdev="$(adbp ro.product.device)"
    tfp="$(adbp ro.build.fingerprint)"
    tser="$(adbp ro.serialno)"

    if [ -n "$lser" ] && [ -n "$tser" ] && [ "$lser" = "$tser" ]; then
      self_like=1; reason="ADB serial matches this host's serial ($lser)"
    elif [ -n "$ldev" ] && [ "$ldev" = "$tdev" ] && \
         { [ -z "$lfp" ] || [ -z "$tfp" ] || [ "$lfp" = "$tfp" ]; }; then
      self_like=1; reason="connected device ($tdev) matches this host ($ldev)"
    fi
  fi

  if [ "$self_like" = "1" ]; then
    err "Self-target guard tripped: $reason."
    if [ "$override" = "1" ]; then
      warn "ALLOW_SELF=1 is set — continuing on this device anyway."
      return 0
    fi
    bullet "The connected device appears to be THIS phone (the one running Alpharooter)."
    bullet "Alpharooter will not run destructive actions against its own host."
    bullet "Connect the *other* phone over USB (Termux: USB-OTG via termux-usb) and retry."
    bullet "If you truly intend to operate on this device, re-run with ALLOW_SELF=1."
    return 1
  fi
  return 0
}

adb_ready_devices() {
  run_timeout 5 "${ADB_BIN:-adb}" devices 2>/dev/null | awk 'NR>1 && $2=="device"{print $1}'
}

fastboot_ready_devices() {
  run_timeout 5 "${FASTBOOT_BIN:-fastboot}" devices 2>/dev/null | awk 'NF>=2{print $1}'
}

adb_other_devices() {
  run_timeout 5 "${ADB_BIN:-adb}" devices 2>/dev/null | awk 'NR>1 && $2!="" && $2!="device"{print $1" ("$2")"}'
}

detect_mode() {
  DEVICE_MODE="none"
  SERIAL=""
  local adevs fdevs
  adevs=""; fdevs=""
  adb_available && adevs="$(adb_ready_devices)"
  fastboot_available && fdevs="$(fastboot_ready_devices)"

  if [ -n "$adevs" ]; then
    DEVICE_MODE="adb"
    SERIAL="$(printf '%s\n' "$adevs" | head -n1)"
    local count; count=$(printf '%s\n' "$adevs" | grep -c . )
    if [ "$count" -gt 1 ]; then
      warn "Multiple ADB devices detected:"
      printf '%s\n' "$adevs" | while IFS= read -r d; do bullet "$d"; done
      local pick; pick="$(ask "Enter serial to use" "$SERIAL")"
      [ -n "$pick" ] && SERIAL="$pick"
    fi
  elif [ -n "$fdevs" ]; then
    DEVICE_MODE="fastboot"
    SERIAL="$(printf '%s\n' "$fdevs" | head -n1)"
    local count; count=$(printf '%s\n' "$fdevs" | grep -c . )
    if [ "$count" -gt 1 ]; then
      warn "Multiple fastboot devices detected:"
      printf '%s\n' "$fdevs" | while IFS= read -r d; do bullet "$d"; done
    fi
  fi
  export DEVICE_MODE SERIAL
}

gather_adb_info() {
  MANUFACTURER="$(adbp ro.product.manufacturer)"
  BRAND="$(adbp ro.product.brand)"
  MODEL="$(adbp ro.product.model)"
  DEVICE_CODENAME="$(adbp ro.product.device)"
  ANDROID_VERSION="$(adbp ro.build.version.release)"
  SDK="$(adbp ro.build.version.sdk)"
  PLATFORM="$(adbp ro.board.platform)"
  HARDWARE="$(adbp ro.hardware)"
  SOC_MANUFACTURER="$(adbp ro.soc.manufacturer)"
  SOC_MODEL="$(adbp ro.soc.model)"
  ABI="$(adbp ro.product.cpu.abi)"
  BUILD_TYPE="$(adbp ro.build.type)"
  BUILD_TAGS="$(adbp ro.build.tags)"
  VBMETA_STATE="$(adbp ro.boot.verifiedbootstate)"
  FLASH_LOCKED="$(adbp ro.boot.flash.locked)"
  SLOT_SUFFIX="$(adbp ro.boot.slot_suffix)"
  OEM_UNLOCK_ALLOWED="$(adbp sys.oem_unlock_allowed)"
}

gather_fastboot_info() {
  local out
  out="$(run_timeout 10 "${FASTBOOT_BIN:-fastboot}" -s "$SERIAL" getvar unlocked 2>&1)"
  FB_UNLOCKED="$(printf '%s' "$out" | sed -n 's/.*unlocked:[[:space:]]*//p' | head -n1 | tr -d '\r')"
  out="$(run_timeout 10 "${FASTBOOT_BIN:-fastboot}" -s "$SERIAL" getvar current-slot 2>&1)"
  FB_SLOT="$(printf '%s' "$out" | sed -n 's/.*current-slot:[[:space:]]*//p' | head -n1 | tr -d '\r')"
  out="$(run_timeout 10 "${FASTBOOT_BIN:-fastboot}" -s "$SERIAL" getvar product 2>&1)"
  FB_PRODUCT="$(printf '%s' "$out" | sed -n 's/.*product:[[:space:]]*//p' | head -n1 | tr -d '\r')"
  out="$(run_timeout 10 "${FASTBOOT_BIN:-fastboot}" -s "$SERIAL" getvar secure 2>&1)"
  FB_SECURE="$(printf '%s' "$out" | sed -n 's/.*secure:[[:space:]]*//p' | head -n1 | tr -d '\r')"
}

interpret_bootloader() {
  BOOTLOADER="unknown"
  case "$FLASH_LOCKED" in
    0) BOOTLOADER="unlocked" ;;
    1) BOOTLOADER="locked" ;;
  esac
  case "$VBMETA_STATE" in
    orange|yellow) [ "$BOOTLOADER" = "unknown" ] && BOOTLOADER="unlocked" ;;
    green)         [ "$BOOTLOADER" = "unknown" ] && BOOTLOADER="locked" ;;
  esac
  if [ "$DEVICE_MODE" = "fastboot" ] && [ -n "${FB_UNLOCKED:-}" ]; then
    case "$FB_UNLOCKED" in
      yes|true|1) BOOTLOADER="unlocked" ;;
      no|false|0) BOOTLOADER="locked" ;;
    esac
  fi
}

detect_root_status() {
  ROOTED="no"
  ROOT_MANAGER=""
  MAGISK_APP="no"
  MAGISK_VERSION=""

  if [ "$DEVICE_MODE" = "adb" ]; then
    if run_timeout 8 "$ADB_BIN" -s "$SERIAL" shell 'su -c id' 2>/dev/null | grep -q 'uid=0'; then
      ROOTED="yes"
      ROOT_MANAGER="su"
      local v
      v="$(run_timeout 8 "$ADB_BIN" -s "$SERIAL" shell 'su -c "magisk -V"' 2>/dev/null | tr -d '\r\n')"
      if printf '%s' "$v" | grep -Eq '^[0-9]'; then
        ROOT_MANAGER="magisk"
        MAGISK_VERSION="$v"
      fi
    fi
    if adb shell pm list packages 2>/dev/null | grep -qi 'com.topjohnwu.magisk'; then
      MAGISK_APP="yes"
    fi
  fi
}

choose_patch_partition() {
  local sdk="${SDK:-0}"
  if [ -n "${PATCH_PARTITION_OVERRIDE:-}" ]; then
    PATCH_PARTITION="$PATCH_PARTITION_OVERRIDE"; return
  fi
  if [ "$DEVICE_MODE" = "fastboot" ] && [ -n "${FB_SLOT:-}" ]; then
    SLOT_SUFFIX="_${FB_SLOT}"
  fi
  if printf '%s' "$sdk" | grep -Eq '^[0-9]+$' && [ "$sdk" -ge 33 ]; then
    PATCH_PARTITION="init_boot"
  else
    PATCH_PARTITION="boot"
  fi
}

print_report() {
  step "Device report"
  printf '  %-22s %s\n' "Environment"    "${ENV_KIND:-unknown}"
  printf '  %-22s %s\n' "Connection mode" "$DEVICE_MODE"
  printf '  %-22s %s\n' "Link"            "$(connection_kind)"
  printf '  %-22s %s\n' "Serial"           "${SERIAL:-<none>}"
  if [ "$DEVICE_MODE" = "adb" ]; then
    printf '  %-22s %s\n' "Manufacturer"   "${MANUFACTURER:-?}"
    printf '  %-22s %s\n' "Brand"          "${BRAND:-?}"
    printf '  %-22s %s\n' "Model"          "${MODEL:-?}"
    printf '  %-22s %s\n' "Codename"       "${DEVICE_CODENAME:-?}"
    printf '  %-22s %s\n' "Android"        "${ANDROID_VERSION:-?} (SDK ${SDK:-?})"
    printf '  %-22s %s\n' "SoC"            "${SOC_MANUFACTURER:-?} ${SOC_MODEL:-}${PLATFORM:+ / $PLATFORM}"
    printf '  %-22s %s\n' "ABI"            "${ABI:-?}"
    printf '  %-22s %s\n' "Build type"     "${BUILD_TYPE:-?} (${BUILD_TAGS:-?})"
    printf '  %-22s %s\n' "Verified boot"  "${VBMETA_STATE:-?}"
    printf '  %-22s %s\n' "Flash locked"   "${FLASH_LOCKED:-?}"
    printf '  %-22s %s\n' "OEM unlock OK"  "${OEM_UNLOCK_ALLOWED:-?}"
    printf '  %-22s %s\n' "Slot"           "${SLOT_SUFFIX:-none}"
    printf '  %-22s %s\n' "Bootloader"     "$BOOTLOADER"
    printf '  %-22s %s\n' "Rooted"         "$ROOTED${ROOT_MANAGER:+ via $ROOT_MANAGER}${MAGISK_VERSION:+ v$MAGISK_VERSION}"
    printf '  %-22s %s\n' "Magisk app"     "$MAGISK_APP"
    if device_db_lookup; then
      printf '  %-22s %s\n' "DB method"     "$DB_METHOD"
      [ -n "$DB_PARTITION" ] && printf '  %-22s %s\n' "DB partition" "$DB_PARTITION"
      [ -n "$DB_FIRMWARE" ] && printf '  %-22s %s\n' "Firmware source" "$DB_FIRMWARE"
    fi
  elif [ "$DEVICE_MODE" = "fastboot" ]; then
    printf '  %-22s %s\n' "Fastboot product" "${FB_PRODUCT:-?}"
    printf '  %-22s %s\n' "Bootloader"       "$BOOTLOADER (fastboot unlocked=${FB_UNLOCKED:-?})"
    printf '  %-22s %s\n' "Secure boot"      "${FB_SECURE:-?}"
    printf '  %-22s %s\n' "Current slot"     "${FB_SLOT:-none}"
  fi
  printf '\n'
}

suggest_next_step() {
  step "Suggested next step"
  if [ "$DEVICE_MODE" = "none" ]; then
    warn "No device detected."
    bullet "Connect the target phone by USB, enable Developer options + USB debugging, then authorize the RSA prompt."
    bullet "Old devices: also enable 'USB debugging (Security settings)' if present."
    bullet "If it is in bootloader/download mode, ensure fastboot drivers are installed."
    if [ "${ENV_KIND:-}" = "windows" ]; then
      bullet "Windows: install the Google/OEM USB driver (and WinUSB via Zadig for some devices). Run 'alpharooter --doctor'."
    fi
    bullet "No USB? Use wireless ADB: 'alpharooter --pair' (Android 11+), then '--connect'; or '--tcpip' from USB."
    bullet "Wi-Fi is the fast path; Bluetooth tethering only supplies an IP for the same ADB/TCP link. Neither can flash."
    if [ "${ENV_KIND:-}" = "termux" ]; then
      bullet "Termux: plain adb/fastboot CANNOT see USB-OTG without root — run 'alpharooter --setup' to install termux-adb (used automatically)."
      bullet "Also needed: the Termux:API app (F-Droid) + 'pkg install termux-api'; then 'termux-usb -l' lists the device and requests access."
      bullet "After that 'termux-adb devices' should list it; first listing can lag ~60s (termux-api issue) — 'termux-adb kill-server' and replug to retry."
      bullet "If the phone/kernel lacks USB host mode, use a PC — plain adb cannot drive another phone."
    fi
    return
  fi

  if [ "$DEVICE_MODE" = "adb" ]; then
    if [ "$ROOTED" = "yes" ]; then
      ok "This device already appears rooted ($ROOT_MANAGER)."
      bullet "Run 'alpharooter --status' to inspect, or 'alpharooter --root' to re-patch/update."
      return
    fi
    if [ "$BOOTLOADER" = "locked" ]; then
      case "$(lower "${MANUFACTURER:-}")" in
        samsung) bullet "Samsung: unlock in Download mode (long-press Vol Up) then flash Magisk-patched AP via Odin/Heimdall." ;;
        xiaomi*|redmi*|poco*) bullet "Xiaomi: bind account in Mi Unlock, wait 168h, then 'fastboot oem unlock'." ;;
        google) bullet "Pixel: enable 'OEM unlocking' in Developer options, then run 'fastboot flashing unlock' (wipes data)." ;;
        *) bullet "Enable OEM unlocking / unlock the bootloader first; if unavailable, this model may not be rootable." ;;
      esac
      bullet "Run 'alpharooter --root' for a guided walkthrough."
    else
      ok "Bootloader looks unlocked. You can patch the boot image with Magisk."
      if is_wireless; then
        bullet "Wireless link: detection/patching/verification work over Wi-Fi, but the final boot flash needs USB fastboot."
      fi
      bullet "Run 'alpharooter --root' to start the guided Magisk workflow."
    fi
  fi

  if [ "$DEVICE_MODE" = "fastboot" ]; then
    if [ "$BOOTLOADER" = "locked" ]; then
      bullet "Unlock the bootloader first: 'fastboot flashing unlock' or vendor-specific command (wipes data)."
    else
      ok "Fastboot + unlocked bootloader: ready to flash a Magisk-patched image."
      bullet "Run 'alpharooter --root' (make sure your patched image is ready)."
    fi
  fi
}

run_detection() {
  detect_mode
  if [ "$DEVICE_MODE" = "adb" ]; then
    gather_adb_info
    detect_root_status
  elif [ "$DEVICE_MODE" = "fastboot" ]; then
    gather_fastboot_info
  fi
  interpret_bootloader
  choose_patch_partition
}
