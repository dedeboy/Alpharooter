#!/usr/bin/env bash
# shellcheck shell=bash

is_wireless() {
  case "${SERIAL:-}" in
    *:*) ;;
    *) return 1 ;;
  esac
  case "${SERIAL:-}" in
    *localhost*|*127.0.0.1*|*::1*) return 1 ;;
  esac
  return 0
}

connection_kind() {
  if [ "${DEVICE_MODE:-}" = "fastboot" ]; then
    printf 'USB (fastboot)'
  elif is_wireless; then
    printf 'wireless (ADB/TCP)'
  else
    printf 'USB (ADB)'
  fi
}

device_ip() {
  local ip=""
  ip="$(adb_shell ip route | awk '/wlan/{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')"
  ip="$(printf '%s' "$ip" | tr -d '\n')"
  if [ -z "$ip" ]; then
    ip="$(adb_shell ip -f inet addr show wlan0 \
      | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | head -n1 | tr -d '\n')"
  fi
  printf '%s' "$ip"
}

wireless_flash_limitation() {
  local img="$1" partition="$2"
  warn "This device is connected wirelessly; fastboot flashing is USB-only."
  bullet "Your patched image is local: $img"
  bullet "Wireless ADB can do everything except the boot-partition flash itself."
  bullet "To finish, plug this phone into USB, then run:"
  detail "alpharooter --flash \"$img\" --partition $partition"
  bullet "If USB-OTG host mode is unavailable on this phone, use a PC for the flash."
}

cmd_connect() {
  detect_environment
  ensure_tools
  require_adb
  local target="${1:-}"
  if [ -z "$target" ]; then
    target="$(ask 'Host:port to connect (e.g. 192.168.1.50:5555; any reachable IP incl. BT tether)')"
    target="$(trim "$target")"
  fi
  [ -n "$target" ] || die "No host:port given."
  info "adb connect $target"
  adb connect "$target" || die "adb connect failed."
  sleep 1
  run_timeout 5 "${ADB_BIN:-adb}" devices
  if run_timeout 5 "${ADB_BIN:-adb}" devices 2>/dev/null | awk '{print $1}' | grep -qx "$target"; then
    ok "Connected to $target"
  else
    warn "Not shown as connected. Check the phone is on the same network (Wi-Fi/LAN/Bluetooth tether) and adbd is listening."
  fi
  bullet "Next: alpharooter --detect"
}

cmd_pair() {
  detect_environment
  ensure_tools
  require_adb
  local target="${1:-}" code="${2:-}"
  [ -n "$target" ] || target="$(ask 'Pairing host:port (from Wireless debugging > Pair device with pairing code)')"
  target="$(trim "$target")"
  [ -n "$code" ]   || code="$(ask '6-digit pairing code')"
  code="$(trim "$code")"
  [ -n "$target" ] && [ -n "$code" ] || die "Need host:port and pairing code."
  info "adb pair $target"
  adb pair "$target" "$code" || die "adb pair failed."
  ok "Paired. Now connect with: alpharooter --connect <host:port from the Wireless debugging screen>"
}

cmd_tcpip() {
  detect_environment
  ensure_tools
  need_device_or_exit || exit 1
  local port="${1:-5555}"
  is_wireless && die "Device is already connected wirelessly ($SERIAL)."
  info "Switching adb on the USB device to TCP port $port..."
  adb -s "$SERIAL" tcpip "$port" || die "adb tcpip failed (needs USB + USB debugging)."
  sleep 2
  local ip; ip="$(device_ip)"
  if [ -n "$ip" ]; then
    ok "Device IP: $ip"
    bullet "Connect wirelessly: alpharooter --connect ${ip}:${port}"
  else
    warn "Could not read the device IP automatically; find it in Wi-Fi settings."
    bullet "Then: alpharooter --connect <phone-ip>:${port}"
  fi
}

cmd_disconnect() {
  detect_environment
  ensure_tools
  require_adb
  local target="${1:-}"
  if [ -n "$target" ]; then
    adb disconnect "$target" || true
    ok "Disconnected $target"
  else
    adb disconnect >/dev/null 2>&1 || true
    ok "Disconnected all wireless ADB sessions."
  fi
}
