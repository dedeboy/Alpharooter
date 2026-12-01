#!/usr/bin/env bash
# shellcheck shell=bash
#
# Read-only iOS detection + honest jailbreak advisory.
# Alpharooter does NOT jailbreak iOS and ships no exploit code. "Rooting" iOS
# means jailbreaking, which is version-/chip-specific; a universal tool does
# not (and cannot) exist. This module only reports what a connected device is
# and which category of public tooling might apply, so you can verify safely.
#
# Hardening: UDIDs and ProductTypes are pattern-validated; display strings are
# stripped of control characters; no device state is modified (read-only keys).

ios_sanitize() {
  printf '%s' "$1" | tr -d '\000-\010\013\014\016-\037\177'
}

ios_valid_udid() {
  case "$1" in
    ''|*[!0-9A-Fa-f-]*) return 1 ;;
  esac
  local n=${#1}
  [ "$n" -ge 8 ] && [ "$n" -le 64 ]
}

ios_valid_product() {
  case "$1" in
    iPhone[0-9]*,[0-9]*|iPad[0-9]*,[0-9]*|iPod[0-9]*,[0-9]*|AppleTV[0-9]*,[0-9]*) return 0 ;;
    *) return 1 ;;
  esac
}

# Shared with jailbreak.sh when both are sourced (jailbreak loaded after ios
# in alpharooter); keep names prefixed to avoid collisions with Android helpers.
ios_info_key() {
  local udid="$1" key="$2" val
  case "$key" in
    ProductType|ProductVersion|BuildVersion|HardwareModel|DeviceClass|CPUArchitecture) ;;
    *) printf ''; return 1 ;;
  esac
  ios_valid_udid "$udid" || { printf ''; return 1; }
  val="$(run_timeout 8 ideviceinfo -u "$udid" -k "$key" 2>/dev/null)" || { printf ''; return 1; }
  ios_sanitize "$val"
}

ios_list_udids() {
  have idevice_id || return 1
  local line
  while IFS= read -r line; do
    line="$(ios_sanitize "$line")"
    ios_valid_udid "$line" && printf '%s\n' "$line"
  done < <(run_timeout 8 idevice_id -l 2>/dev/null)
}

ios_jailbreak_advisory() {
  local p="$1"
  if [ -z "$p" ] || ! ios_valid_product "$p"; then
    warn "ProductType missing or unrecognized — cannot classify this device."
    bullet "Jailbreak availability depends strictly on the installed iOS version and chip."
    bullet "Check canijailbreak.com and the relevant official project for your exact combo."
    bullet "Alpharooter does not perform or automate iOS jailbreaks."
    return 0
  fi
  case "$p" in
    iPhone6,*|iPhone7,*|iPhone8,*|iPhone9,*|iPhone10,[1-6]| \
    iPad4,*|iPad5,*|iPad6,*|iPad7,1|iPad7,2|iPad7,3|iPad7,4|iPad7,5|iPad7,6|iPad7,11|iPad7,12| \
    iPod7,1|iPod9,1|AppleTV5,3|AppleTV6,2)
      ok "Chip is in the A7–A11 (checkm8 bootrom) class."
      bullet "Bootrom-based tools (e.g. palera1n / checkra1n) may cover it regardless of iOS version."
      bullet "Confirm current device + iOS support on the official project page before doing anything."
      ;;
    *)
      warn "No bootrom shortcut applies to ${p} (A12+ or unsupported model)."
      bullet "Jailbreak availability depends strictly on the installed iOS version and chip."
      bullet "Many recent iOS versions/devices have NO public jailbreak."
      bullet "Check canijailbreak.com and the relevant official project for your exact combo."
      ;;
  esac
  bullet "Alpharooter does not perform or automate iOS jailbreaks."
  bullet "Run 'alpharooter --payloads' for a stage-by-stage explanation of the payload chain."
}

cmd_ios() {
  detect_environment
  step "iOS device scan (read-only, informational)"
  warn "I cannot root/jailbreak iOS. There is no universal iOS root; iOS has no ADB/fastboot/Magisk."
  bullet "No exploit code or payloads are bundled or downloaded."
  echo

  if ! have_any idevice_id ideviceinfo; then
    info "Install libimobiledevice to read iOS device details:"
    bullet "Debian/Ubuntu: sudo apt install libimobiledevice-utils"
    bullet "Arch:         sudo pacman -S libimobiledevice usbmuxd"
    bullet "Fedora:       sudo dnf install libimobiledevice usbmuxd"
    bullet "macOS:        brew install libimobiledevice"
    bullet "Windows:      install iTunes + libimobiledevice binaries"
    bullet "Termux/phone: iOS tooling needs a PC; termux-adb is Android-only."
    return 0
  fi

  local ids
  ids="$(ios_list_udids)"
  if [ -z "$ids" ]; then
    warn "No iOS device detected via USB."
    bullet "Unlock the device and tap 'Trust This Computer' when prompted."
    bullet "Ensure usbmuxd is running (Linux) and the cable carries data."
    return 0
  fi

  local count=0
  while IFS= read -r udid; do
    [ -n "$udid" ] || continue
    ios_valid_udid "$udid" || continue
    count=$((count+1))
    local product version build model cls
    product="$(ios_info_key "$udid" ProductType)"
    version="$(ios_info_key "$udid" ProductVersion)"
    build="$(ios_info_key "$udid" BuildVersion)"
    model="$(ios_info_key "$udid" HardwareModel)"
    cls="$(ios_info_key "$udid" DeviceClass)"
    if [ -n "$product" ] && ! ios_valid_product "$product"; then
      warn "Ignoring unexpected ProductType on $udid."
      product=""
    fi
    step "${product:-iOS device} (iOS ${version:-?}, build ${build:-?})"
    bullet "Hardware: ${model:-unknown}${cls:+ / $cls}"
    bullet "UDID: $udid"
    ios_jailbreak_advisory "$product"
    echo
  done <<<"$ids"

  if [ "$count" -eq 0 ]; then
    warn "idevice_id returned entries but none passed UDID validation."
    return 1
  fi
  info "Advisory only ($count device(s)). Verify against canijailbreak.com and the official project page."
}
