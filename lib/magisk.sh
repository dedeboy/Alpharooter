#!/usr/bin/env bash
# shellcheck shell=bash

AR_WORKDIR="${AR_WORKDIR:-}"

ensure_workdir() {
  [ -n "$AR_WORKDIR" ] && [ -d "$AR_WORKDIR" ] && return 0
  AR_WORKDIR="$(mktemp -d 2>/dev/null || printf '/tmp/alpharooter.%s' "$$")"
  mkdir -p "$AR_WORKDIR" 2>/dev/null || true
  export AR_WORKDIR
}

launch_magisk_app() {
  adb_shell monkey -p com.topjohnwu.magisk -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 \
    || adb_shell am start -n com.topjohnwu.magisk/.ui.MainActivity >/dev/null 2>&1 \
    || true
}

try_dump_boot_from_device() {
  local partition="$1" out="/sdcard/alpharooter_${1}.img"
  DUMPED_IMG=""
  case "${BUILD_TYPE:-}" in
    userdebug|eng) : ;;
    *) return 1 ;;
  esac
  info "Build is ${BUILD_TYPE}; attempting to dump /dev/block/by-name/${partition} via adb root..."
  adb -s "$SERIAL" root >/dev/null 2>&1
  sleep 2
  if ! adb_shell id | grep -q 'uid=0'; then
    warn "adb root not available; cannot dump live partition."
    return 1
  fi
  local src="/dev/block/by-name/${partition}"
  if ! adb_shell "[ -e $src ]" >/dev/null; then
    src="/dev/block/bootdevice/by-name/${partition}"
  fi
  if adb_shell "dd if=$src of=$out bs=4096 2>/dev/null && sync" >/dev/null; then
    local local_img="$AR_WORKDIR/${partition}_stock.img"
    if adb -s "$SERIAL" pull "$out" "$local_img" >/dev/null 2>&1; then
      adb_shell "rm -f $out" >/dev/null
      DUMPED_IMG="$local_img"
      return 0
    fi
  fi
  return 1
}

zip_list_members() {
  local zip="$1"
  if unzip -Z1 "$zip" >/dev/null 2>&1; then
    unzip -Z1 "$zip" 2>/dev/null
  elif have python3; then
    python3 -c 'import sys,zipfile; [print(n) for n in zipfile.ZipFile(sys.argv[1]).namelist()]' "$zip" 2>/dev/null
  else
    unzip -l "$zip" 2>/dev/null | awk 'NR>3 && NF>=4 && $1 ~ /^[0-9-]+$/ {print $NF}'
  fi
}

extract_boot_from_zip() {
  local zip="$1" part="$2" out want member inner found
  EXTRACTED_IMG=""
  have unzip || { warn "unzip is required to extract a boot image from a zip."; return 1; }
  ensure_workdir
  out="$AR_WORKDIR/extract"
  rm -rf "$out"; mkdir -p "$out" || return 1
  want="${part}.img"

  member="$(zip_list_members "$zip" | grep -E "(^|/)${want}$" | head -n1)"
  if [ -z "$member" ]; then
    inner="$(zip_list_members "$zip" | grep -E '(^|/)image-.*\.zip$' | head -n1)"
    if [ -n "$inner" ]; then
      info "Factory archive detected; opening inner archive $inner"
      unzip -oq "$zip" "$inner" -d "$out" || return 1
      member="$(zip_list_members "$out/$inner" | grep -E "(^|/)${want}$" | head -n1)"
      if [ -n "$member" ]; then
        unzip -oq "$out/$inner" "$member" -d "$out" || return 1
      fi
    fi
  else
    unzip -oq "$zip" "$member" -d "$out" || return 1
  fi

  found="$(find "$out" -type f -name "$want" 2>/dev/null | head -n1)"
  [ -n "$found" ] || { warn "Could not find $want inside $zip"; return 1; }
  cp -f "$found" "$AR_WORKDIR/${part}_stock_extracted.img" || return 1
  EXTRACTED_IMG="$AR_WORKDIR/${part}_stock_extracted.img"
  ok "Extracted ${part} image: $EXTRACTED_IMG"
  return 0
}

obtain_boot_image() {
  local partition="$1"
  local provided="${2:-}"
  STOCK_IMG=""

  if [ -n "$provided" ]; then
    if [ -f "$provided" ]; then
      case "$provided" in
        *.zip|*.ZIP)
          if extract_boot_from_zip "$provided" "$partition" && [ -n "$EXTRACTED_IMG" ]; then
            STOCK_IMG="$EXTRACTED_IMG"; return 0
          fi
          warn "Could not extract ${partition}.img from $provided; pass the .img directly."
          ;;
        *) STOCK_IMG="$provided"; return 0 ;;
      esac
    else
      warn "File not found: $provided"
    fi
  fi

  if try_dump_boot_from_device "$partition" && [ -n "$DUMPED_IMG" ]; then
    ok "Dumped stock ${partition} from device: $DUMPED_IMG"
    STOCK_IMG="$DUMPED_IMG"; return 0
  fi

  step "Provide the stock ${partition} image"
  detail "Download the exact firmware for your build (${ANDROID_VERSION:-?} / ${DEVICE_CODENAME:-?}) from the vendor,"
  detail "then extract ${partition}.img. It MUST match your current build or the phone may not boot."
  local path
  path="$(ask "Path to stock ${partition}.img")"
  path="$(trim "$path")"
  path="${path/#\~/$HOME}"
  [ -n "$path" ] || die "No image path provided."
  [ -f "$path" ] || die "No such file: $path"
  STOCK_IMG="$path"
  return 0
}

ensure_magisk_app() {
  [ "$DEVICE_MODE" = "adb" ] || return 0
  if adb_shell pm list packages | grep -qi 'com.topjohnwu.magisk'; then
    MAGISK_APP="yes"; return 0
  fi
  warn "The Magisk app is not installed on the device."
  bullet "Magisk's 'Select and Patch a File' step needs the official Magisk app installed."

  local apk=""
  if [ -n "${MAGISK_APK:-}" ]; then
    if [ -f "$MAGISK_APK" ]; then apk="$MAGISK_APK"; else warn "MAGISK_APK not found: $MAGISK_APK"; fi
  fi
  if [ -z "$apk" ]; then
    apk="$(magisk_cache_apk)"
    if [ ! -s "$apk" ]; then
      info "Magisk APK not cached; fetching the official release..."
      fetch_magisk_apk && apk="$MAGISK_APK_PATH" || apk=""
    fi
  fi
  if [ -z "$apk" ] || [ ! -f "$apk" ]; then
    if want "Provide a local Magisk .apk path instead?" n; then
      apk="$(ask "Path to Magisk .apk")"
      apk="$(trim "$apk")"
      apk="${apk/#\~/$HOME}"
    fi
  fi
  if [ -n "$apk" ] && [ -f "$apk" ]; then
    if want "Install the Magisk app on the device via adb?" y; then
      if adb -s "$SERIAL" install -r "$apk" >/dev/null 2>&1; then
        ok "Magisk app installed."
        MAGISK_APP="yes"
        return 0
      fi
      err "adb install failed (check 'Install unknown apps'/signature)."
    fi
  fi
  warn "Cannot patch without the Magisk app. Install the official Magisk APK, then re-run."
  return 1
}

push_and_patch_with_magisk() {
  local img="$1"
  local remote="/sdcard/Download/alpharooter_stock.img"
  ensure_magisk_app || return 1
  step "Copying stock image to the phone"
  adb -s "$SERIAL" push "$img" "$remote" >/dev/null 2>&1 || { err "adb push failed"; return 1; }
  ok "Pushed to $remote"

  step "Patch it with the Magisk app (on the phone)"
  bullet "Open Magisk Manager."
  bullet "Tap Install > 'Select and Patch a File'."
  bullet "Choose Download/alpharooter_stock.img."
  bullet "Magisk writes magisk_patched-*.img into Download/."
  if confirm "Open Magisk now?" y; then launch_magisk_app; fi
  printf '\n'
  pause_enter
}

pull_patched_image() {
  step "Locating the patched image"
  PATCHED_IMG=""
  local remote
  remote="$(adb_shell 'ls -t /sdcard/Download/magisk_patched-*.img 2>/dev/null | head -n1' | head -n1)"
  if [ -z "$remote" ]; then
    warn "No magisk_patched-*.img found in /sdcard/Download."
    local manual
    manual="$(ask "Enter full path on phone to the patched image")"
    remote="$(trim "$manual")"
  fi
  [ -n "$remote" ] || { err "No patched image; aborting."; return 1; }
  local local_img="$AR_WORKDIR/magisk_patched.img"
  adb -s "$SERIAL" pull "$remote" "$local_img" >/dev/null 2>&1 || { err "Could not pull $remote"; return 1; }
  ok "Pulled patched image: $local_img"
  PATCHED_IMG="$local_img"
  return 0
}

wait_for_fastboot() {
  local i=0
  while [ "$i" -lt 90 ]; do
    if run_timeout 5 "${FASTBOOT_BIN:-fastboot}" devices 2>/dev/null | grep -q .; then return 0; fi
    sleep 1; i=$((i+1))
  done
  return 1
}

wait_for_adb() {
  local i=0
  while [ "$i" -lt 90 ]; do
    if run_timeout 5 "${ADB_BIN:-adb}" devices 2>/dev/null | awk '$2=="device"' | grep -q .; then return 0; fi
    sleep 1; i=$((i+1))
  done
  return 1
}

compute_flash_target() {
  local part="$1"
  if [ -n "${FB_SLOT:-}" ]; then
    printf '%s_%s' "$part" "$FB_SLOT"
  elif [ -n "${SLOT_SUFFIX:-}" ]; then
    printf '%s%s' "$part" "$SLOT_SUFFIX"
  else
    printf '%s' "$part"
  fi
}

flash_patched_image() {
  local img="$1" partition="$2"
  local wireless=0
  is_wireless && wireless=1

  if [ "$DEVICE_MODE" = "adb" ]; then
    if [ "$wireless" = "1" ]; then
      wireless_flash_limitation "$img" "$partition"
      if ! confirm "USB cable now connected to this phone? Continue to flash over USB fastboot?" n; then
        info "Stopped before flashing. Patched image kept at: $img"
        return 1
      fi
    fi
    info "Rebooting to bootloader..."
    adb -s "$SERIAL" reboot bootloader >/dev/null 2>&1 || true
  fi

  step "Waiting for fastboot"
  if ! wait_for_fastboot; then
    die "Device did not enter fastboot. Reboot to bootloader manually and retry."
  fi
  detect_mode
  [ "$DEVICE_MODE" = "fastboot" ] || die "Fastboot device not detected."
  gather_fastboot_info
  interpret_bootloader

  if [ "$BOOTLOADER" = "locked" ]; then
    err "Bootloader is locked. Unlock it before flashing, or the flash will fail/wipe."
    return 1
  fi

  local target
  target="$(compute_flash_target "$partition")"
  step "Flashing $partition to slot '$target'"
  bullet "Image: $img"
  bullet "Command: fastboot flash $target $img"
  warn "Flashing the wrong image for your build can bootloop the device."
  if ! confirm_typed "About to FLASH ${partition}. This modifies the boot partition." "FLASH"; then
    warn "Aborted before flashing."
    return 1
  fi

  if fastboot -s "$SERIAL" flash "$target" "$img"; then
    ok "Flash completed."
  else
    err "fastboot flash failed. If it mentions unknown partition, retry with base name: fastboot flash $partition $img"
    return 1
  fi

  step "Rebooting to system"
  fastboot -s "$SERIAL" reboot >/dev/null 2>&1 || fastboot reboot >/dev/null 2>&1 || true
  info "Waiting for Android to boot (first boot after Magisk can take a few minutes)..."
  if wait_for_adb; then
    sleep 3
    detect_mode; gather_adb_info; detect_root_status; interpret_bootloader
    if [ "$ROOTED" = "yes" ]; then
      ok "Root verified via $ROOT_MANAGER${MAGISK_VERSION:+ v$MAGISK_VERSION}."
    else
      warn "Device booted but root not detected yet. Open Magisk app; if prompted, allow it to finish setup and reboot."
    fi
  else
    warn "Device has not returned to ADB yet. If it bootloops, reflash the stock image with:"
    bullet "fastboot flash $target <stock_${partition}.img>"
  fi
}

cmd_module() {
  local zip="${1:-}"
  [ -n "$zip" ] || die "Usage: alpharooter --module /path/to/module.zip"
  [ -f "$zip" ] || die "No such file: $zip"
  detect_environment
  ensure_tools
  need_device_or_exit || exit 1
  run_detection
  assert_not_self || exit 1
  if [ "$DEVICE_MODE" != "adb" ] || [ "$ROOTED" != "yes" ]; then
    die "Magisk module install needs an ADB-connected, already-rooted (Magisk) device."
  fi
  warn "Install only modules you trust; a bad module can bootloop the device."
  confirm_typed "Install Magisk module '$(basename "$zip")' on $SERIAL?" MODULE || { info "Aborted."; return 0; }
  local remote="/sdcard/Download/$(basename "$zip")"
  step "Pushing module"
  adb -s "$SERIAL" push "$zip" "$remote" >/dev/null 2>&1 || die "adb push failed."
  step "Installing module via Magisk"
  if adb_shell "su -c 'magisk --install-module $remote'"; then
    ok "Module install command completed. Reboot to activate."
  else
    err "magisk --install-module failed; is the device rooted and Magisk installed?"
    return 1
  fi
  if want "Reboot the device now to activate the module?" n; then
    adb -s "$SERIAL" reboot
  fi
}

magisk_patch_flow() {
  ensure_workdir
  local partition="${PATCH_PARTITION:-boot}" provided="${1:-}"
  step "Magisk boot-image workflow (target partition: $partition)"

  obtain_boot_image "$partition" "$provided" || die "No stock image."
  local stock="$STOCK_IMG"
  ok "Using stock image: $stock"

  push_and_patch_with_magisk "$stock" || { warn "Patching aborted."; return 1; }
  pull_patched_image || die "No patched image."
  local patched="$PATCHED_IMG"
  ok "Using patched image: $patched"

  if confirm "Flash the patched image now?" y; then
    flash_patched_image "$patched" "$partition"
  else
    info "Skipped flashing. Your patched image is preserved at:"
    detail "$patched"
    bullet "Flash later: fastboot flash ${partition} \"$patched\""
  fi
}
