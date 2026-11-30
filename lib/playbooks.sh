#!/usr/bin/env bash
# shellcheck shell=bash

reconnect_wait() {
  local want="${1:-adb}"
  step "Waiting for device"
  bullet "Connect/enable as needed; the phone must show the RSA authorization prompt."
  local i=0
  while [ "$i" -lt 120 ]; do
    detect_mode
    if [ "$DEVICE_MODE" = "$want" ]; then
      ok "Device detected ($want): $SERIAL"; return 0
    fi
    sleep 2; i=$((i+2))
  done
  return 1
}

chipset_family() {
  local p; p="$(lower "${PLATFORM:-}")"
  local h; h="$(lower "${HARDWARE:-}")"
  case "$p$h" in
    *mt[0-9]*|*mediatek*|*helio*) printf 'mediatek' ;;
    *sm[0-9]*|*msm*|*sdm*|*qcom*|*kona*|*kalama*|*taro*|*waipio*) printf 'qualcomm' ;;
    *exynos*|*universal*) printf 'exynos' ;;
    *rk[0-9]*|*rockchip*) printf 'rockchip' ;;
    *) printf 'unknown' ;;
  esac
}

try_fastboot_unlock() {
  local -a cmds=(
    "flashing unlock"
    "oem unlock"
    "flashing unlock_critical"
    "oem unlock-go"
  )
  local c
  for c in "${cmds[@]}"; do
    info "Trying: fastboot $c"
    # shellcheck disable=SC2086
    if fastboot -s "$SERIAL" $c 2>&1 | tee "$AR_WORKDIR/fbunlock.log" | grep -qiE 'okay|unlocked|success'; then
      ok "Unlock command accepted."
      return 0
    fi
    if grep -qi 'already unlocked' "$AR_WORKDIR/fbunlock.log" 2>/dev/null; then
      ok "Device reports already unlocked."
      return 0
    fi
  done
  return 1
}

fastboot_unlock_guided() {
  ensure_workdir
  fastboot_available || die "fastboot missing; install platform-tools or termux-fastboot."

  step "Bootloader unlock (this WIPES all user data)"
  bullet "Make sure 'OEM unlocking' is enabled in Developer options."
  if [ "${OEM_UNLOCK_ALLOWED:-}" = "0" ]; then
    warn "sys.oem_unlock_allowed=0 — OEM unlocking is disabled in Developer options."
    bullet "Enable it, then re-run."
    return 1
  fi
  warn "Unlocking the bootloader erases the device and may void the warranty."
  if ! confirm_typed "Proceed to unlock the bootloader?" "UNLOCK"; then
    warn "Unlock cancelled."
    return 1
  fi

  if [ "$DEVICE_MODE" = "adb" ]; then
    adb -s "$SERIAL" reboot bootloader >/dev/null 2>&1 || true
  fi
  wait_for_fastboot || die "Device did not enter fastboot."
  detect_mode; gather_fastboot_info

  if [ "${FB_UNLOCKED:-}" = "yes" ]; then
    ok "Bootloader already unlocked."; return 0
  fi

  if try_fastboot_unlock; then
    bullet "Some devices ask you to confirm on-screen with Volume keys; do that now."
    info "Rebooting..."
    fastboot -s "$SERIAL" reboot >/dev/null 2>&1 || true
    sleep 5
    return 0
  fi

  warn "Automatic unlock did not succeed. Confirm on the device screen (Volume Up/Down + Power)."
  bullet "If a warning screen appears, follow its prompts."
  bullet "If it still refuses, the vendor may gate unlocking (account wait, region lock, carrier)."
  return 1
}

playbook_fastboot_magisk() {
  step "Fastboot + Magisk path"
  info "This path works for Pixel, OnePlus, Motorola, Nothing, Fairphone, Sony and other"
  info "devices whose bootloader can be unlocked with fastboot."

  if [ "$DEVICE_MODE" = "none" ]; then
    reconnect_wait adb || die "No device; connect with USB debugging on."
  fi
  run_detection

  if [ "$DEVICE_MODE" = "fastboot" ]; then
    warn "Device is in fastboot mode; Magisk patching needs Android booted (ADB)."
    bullet "Already have a patched image? Use: alpharooter --flash /path/to/magisk_patched.img"
    if confirm "Reboot to Android now to do the Magisk patch?" y; then
      fastboot -s "$SERIAL" reboot >/dev/null 2>&1 || true
      reconnect_wait adb || { warn "Could not reach Android. Use --flash with a ready patched image, or retry."; return 1; }
      run_detection
    else
      return 1
    fi
  fi

  if [ "$ROOTED" = "yes" ]; then
    ok "Already rooted ($ROOT_MANAGER${MAGISK_VERSION:+ v$MAGISK_VERSION})."
    confirm "Re-patch / update Magisk anyway?" n || return 0
  fi

  if [ "$BOOTLOADER" != "unlocked" ] && [ "$DEVICE_MODE" = "adb" ]; then
    warn "Bootloader appears locked."
    if confirm "Run guided bootloader unlock now?" y; then
      fastboot_unlock_guided || { warn "Unlock not completed; stopping."; return 1; }
      reconnect_wait adb || { warn "Finish device setup after wipe, then re-run 'alpharooter --root'."; return 1; }
      run_detection
    else
      warn "Cannot continue without an unlocked bootloader."; return 1
    fi
  fi

  if [ "$BOOTLOADER" = "locked" ]; then
    warn "Bootloader still reports locked. Unlock it first."; return 1
  fi

  magisk_patch_flow "${1:-}"

  step "Post-root checklist"
  bullet "Open Magisk > verify 'Installed' shows a version."
  bullet "Install a root checker, or run: adb shell su -c id  (expect uid=0)."
  bullet "Do NOT take OTA updates while rooted; they can soft-brick. Re-patch after updates."
}

# ---------------------------------------------------------------------------
# MediaTek mtkclient backend (BROM) — automates real installed `mtk` only.
# ---------------------------------------------------------------------------

mtk_guide_brom() {
  step "Enter MediaTek BROM mode"
  bullet "1. Power the phone OFF completely (unplug USB)."
  bullet "2. Hold Volume Up + Volume Down together."
  bullet "3. While holding, plug in the USB cable."
  bullet "4. Keep holding ~5 seconds, then release."
  detail "Some units need test points / EDL force — see the mtkclient wiki for your board."
}

mtk_dump_partition() {
  local part="$1" out="$2"
  ensure_workdir
  mtk_guide_brom
  info "Waiting for BROM (run mtk r $part ...) — re-plug if it hangs."
  if mtk_run r "$part" "$out"; then
    if [ -s "$out" ]; then
      ok "Dumped $part -> $out ($(wc -c <"$out" | tr -d ' ') bytes)"
      return 0
    fi
    err "mtkclient reported success but $out is empty."
    return 1
  fi
  err "mtkclient failed to dump $part."
  bullet "Confirm BROM mode, libusb permissions (udev), and that the SoC is supported."
  return 1
}

mtk_write_partition() {
  local part="$1" img="$2"
  [ -f "$img" ] || { err "No image: $img"; return 1; }
  ensure_workdir
  mtk_guide_brom
  step "Writing $part via mtkclient"
  bullet "Image: $img"
  warn "Writing the wrong image can hard-brick the device. Image must match this exact unit."
  if ! confirm_typed "WRITE $(basename "$img") to partition '$part'?" "FLASH"; then
    warn "Aborted before write."
    return 1
  fi
  if mtk_run w "$part" "$img"; then
    ok "mtkclient write to $part completed."
    return 0
  fi
  err "mtkclient write failed."
  return 1
}

mtk_try_unlock() {
  step "mtkclient seccfg unlock (best-effort)"
  warn "Not all SoCs/brands allow this. May wipe data. High brick risk on wrong boards."
  if ! confirm_typed "Attempt 'mtk da seccfg unlock'?" "UNLOCK"; then
    info "Skipped unlock."
    return 1
  fi
  mtk_guide_brom
  if mtk_run da seccfg unlock; then
    ok "seccfg unlock command completed — power on and re-check OEM unlocking / fastboot."
    return 0
  fi
  err "seccfg unlock failed (unsupported or blocked on this unit)."
  return 1
}

mtk_patch_via_device() {
  # After a dump: boot Android if possible and run the normal Magisk patch, then write back.
  local stock="$1" part="$2"
  step "Patch dumped $part with Magisk"
  bullet "Stock image: $stock"
  bullet "Options:"
  bullet "  A) If Android still boots: enable adb, then re-run 'alpharooter --root' and pass this file."
  bullet "  B) Patch on another rooted phone with Magisk ('Select and Patch a File')."
  bullet "  C) Keep the stock dump safe for recovery: $stock"
  echo
  if [ "$DEVICE_MODE" = "adb" ]; then
    if confirm "Device is in Android/ADB now — run Magisk patch flow with this dump?" y; then
      magisk_patch_flow "$stock"
      return $?
    fi
  fi
  local patched
  patched="$(ask "Path to magisk_patched image (empty to skip write)")"
  patched="$(trim "$patched")"
  patched="${patched/#\~/$HOME}"
  if [ -n "$patched" ] && [ -f "$patched" ]; then
    mtk_write_partition "$part" "$patched"
    return $?
  fi
  info "No write performed. Stock dump kept at: $stock"
  return 0
}

playbook_mediatek_backend() {
  step "mtkclient BROM backend"
  if ! mtkclient_present; then
    warn "mtkclient is not installed."
    bullet "Install: python3 -m pip install --user mtkclient"
    bullet "Also needs: libusb + udev (run 'alpharooter --setup')."
    if want "Install mtkclient via pip now?" y; then
      have python3 || install_component python || return 1
      info "python3 -m pip install --user mtkclient"
      python3 -m pip install --user mtkclient || { err "pip install failed."; return 1; }
      ok "mtkclient installed."
    else
      return 1
    fi
  fi
  mtk_bin >/dev/null || { err "mtkclient still not runnable."; return 1; }
  ok "mtkclient entry: $(mtk_bin)"

  local part="${PATCH_PARTITION:-boot}"
  # Prefer init_boot on SDK 33+ when we know it.
  if [ "${SDK:-0}" -ge 33 ] 2>/dev/null; then part="init_boot"; fi

  echo
  info "Choose an action:"
  bullet "1) Best-effort seccfg unlock, then try standard fastboot/Magisk"
  bullet "2) Dump stock $part via BROM (then patch)"
  bullet "3) Write an already-patched $part image via BROM"
  bullet "4) Cancel"
  local choice
  choice="$(ask "Choice (1-4)" "2")"
  case "$choice" in
    1)
      mtk_try_unlock || true
      if confirm "Reboot/check for fastboot path now?" y; then
        playbook_fastboot_magisk "${1:-}"
      fi
      ;;
    2)
      ensure_workdir
      local dump="$AR_WORKDIR/${part}_stock_mtk.img"
      if mtk_dump_partition "$part" "$dump"; then
        STOCK_IMG="$dump"
        mtk_patch_via_device "$dump" "$part"
      fi
      ;;
    3)
      local img
      img="$(ask "Path to patched $part image")"
      img="$(trim "$img")"
      img="${img/#\~/$HOME}"
      [ -n "$img" ] || die "No image path."
      mtk_write_partition "$part" "$img"
      ;;
    *) info "Cancelled."; return 0 ;;
  esac
}

# ---------------------------------------------------------------------------
# Samsung Heimdall backend — flashes real installed `heimdall` only.
# ---------------------------------------------------------------------------

heimdall_in_download_mode() {
  have heimdall || have heimdall-flash || return 1
  heimdall_run detect >/dev/null 2>&1
}

heimdall_guide_download() {
  step "Enter Samsung Download mode"
  bullet "1. Power off the phone."
  bullet "2. Hold Vol Down + Vol Up, then connect USB (or Vol Down + Bixby on older units)."
  bullet "3. On the warning screen, long-press Vol Up to continue."
  bullet "Unlocking the bootloader trips Knox permanently on most models."
}

# Extract boot/init_boot from an Odin-style tar/tar.gz (Magisk AP output).
heimdall_extract_boot_from_tar() {
  local tarfile="$1" part="$2"
  EXTRACTED_IMG=""
  ensure_workdir
  local out="$AR_WORKDIR/heimdall_extract"
  rm -rf "$out"; mkdir -p "$out" || return 1
  case "$tarfile" in
    *.tar|*.tar.gz|*.tgz|*.tar.md5|*.zip)
      if have tar; then
        tar -xf "$tarfile" -C "$out" 2>/dev/null || true
      elif have unzip; then
        unzip -oq "$tarfile" -d "$out" 2>/dev/null || true
      else
        err "Need tar or unzip to open $tarfile"
        return 1
      fi
      ;;
    *)
      # bare image
      if [ -f "$tarfile" ]; then EXTRACTED_IMG="$tarfile"; return 0; fi
      return 1
      ;;
  esac
  local want="${part}.img" found
  found="$(find "$out" -type f \( -name "$want" -o -name "$part.img" \) 2>/dev/null | head -n1)"
  if [ -z "$found" ] && [ "$part" = "boot" ]; then
    found="$(find "$out" -type f -name 'init_boot.img' 2>/dev/null | head -n1)"
    [ -n "$found" ] && part="init_boot"
  fi
  [ -n "$found" ] || { err "No ${part}.img inside $(basename "$tarfile")"; return 1; }
  EXTRACTED_IMG="$found"
  ok "Extracted $part from archive: $found"
  return 0
}

# Map image role -> heimdall partition flag (uppercase).
heimdall_part_flag() {
  case "$1" in
    boot) printf 'BOOT' ;;
    init_boot) printf 'INIT_BOOT' ;;
    vbmeta) printf 'VBMETA' ;;
    dtbo) printf 'DTBO' ;;
    system) printf 'SYSTEM' ;;
    *) printf '%s' "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')" ;;
  esac
}

heimdall_flash_image() {
  local part="$1" img="$2"
  local flag
  flag="$(heimdall_part_flag "$part")"
  [ -f "$img" ] || { err "No image: $img"; return 1; }
  step "Heimdall flash --$flag"
  bullet "Image: $img"
  warn "Wrong image for this model can bootloop or soft-brick."
  if ! confirm_typed "Flash $flag with $(basename "$img")?" "FLASH"; then
    warn "Aborted."
    return 1
  fi
  if heimdall_run flash "--$flag" "$img"; then
    ok "Heimdall flashed $flag."
    return 0
  fi
  err "Heimdall flash --$flag failed."
  bullet "Run 'heimdall detect' and 'heimdall print-pit' to verify the device and partition names."
  return 1
}

heimdall_flash_from_archive() {
  local archive="$1" part="$2"
  heimdall_extract_boot_from_tar "$archive" "$part" || return 1
  # If extraction picked init_boot automatically, flag accordingly.
  local use_part="$part"
  case "$(basename "$EXTRACTED_IMG")" in
    init_boot.img) use_part="init_boot" ;;
    boot.img) use_part="boot" ;;
  esac
  heimdall_flash_image "$use_part" "$EXTRACTED_IMG"
}

playbook_samsung_heimdall() {
  step "Samsung Heimdall backend (Linux/macOS)"
  if ! have heimdall && ! have heimdall-flash; then
    warn "Heimdall not installed."
    bullet "Debian/Ubuntu: sudo apt install heimdall-flash"
    bullet "Arch:          sudo pacman -S heimdall"
    bullet "macOS:         brew install heimdall"
    bullet "Windows: use Odin instead (Heimdall is not the Windows path)."
    if [ "${ENV_KIND:-}" = "linux" ] || [ "${ENV_KIND:-}" = "macos" ]; then
      if want "Install Heimdall now via package manager?" y; then
        install_component heimdall || return 1
      else
        return 1
      fi
    else
      return 1
    fi
  fi
  ok "Heimdall: $(heimdall_bin)"

  heimdall_guide_download
  echo
  if ! heimdall_in_download_mode; then
    warn "Heimdall does not see a device in Download mode yet."
    info "Waiting — connect in Download mode, then we re-check."
    local i=0
    while [ "$i" -lt 6 ]; do
      heimdall_in_download_mode && break
      sleep 2; i=$((i+1))
    done
    if ! heimdall_in_download_mode; then
      err "No Download-mode device. Fix cable/drivers and re-run."
      return 1
    fi
  fi
  ok "Download-mode device detected."

  echo
  info "Choose an action:"
  bullet "1) Flash Magisk-patched AP tar (extract boot/init_boot, flash that partition)"
  bullet "2) Flash a bare boot/init_boot image you already have"
  bullet "3) Flash multiple images (repeat paths: part=path)"
  bullet "4) Cancel"
  local choice
  choice="$(ask "Choice (1-4)" "1")"
  case "$choice" in
    1)
      local ap
      ap="$(ask "Path to magisk_patched .tar (AP)")"
      ap="$(trim "$ap")"
      ap="${ap/#\~/$HOME}"
      [ -n "$ap" ] || die "No archive path."
      [ -f "$ap" ] || die "No such file: $ap"
      local part="${PATCH_PARTITION:-boot}"
      heimdall_flash_from_archive "$ap" "$part" || return 1
      ;;
    2)
      local img part
      part="$(ask "Partition (boot|init_boot)" "${PATCH_PARTITION:-boot}")"
      part="$(trim "$part")"
      img="$(ask "Path to image")"
      img="$(trim "$img")"
      img="${img/#\~/$HOME}"
      [ -f "$img" ] || die "No such image: $img"
      heimdall_flash_image "$part" "$img" || return 1
      ;;
    3)
      local spec n=0
      while true; do
        spec="$(ask "part=path (empty to stop)")"
        spec="$(trim "$spec")"
        [ -n "$spec" ] || break
        case "$spec" in
          *=*)
            local p="${spec%%=*}" f="${spec#*=}"
            f="${f/#\~/$HOME}"
            heimdall_flash_image "$p" "$f" || warn "Failed: $spec"
            n=$((n+1))
            ;;
          *) warn "Expected part=path, got: $spec" ;;
        esac
        [ "$n" -ge 8 ] && break
      done
      [ "$n" -gt 0 ] || info "Nothing flashed."
      ;;
    *) info "Cancelled."; return 0 ;;
  esac

  echo
  info "When Download mode is done: long-press power / 'heimdall reset' if offered, then boot."
  bullet "First boot after Magisk can take several minutes."
  bullet "Open Magisk to finish setup; do not take OTAs while rooted."
}

playbook_samsung() {
  step "Samsung path"
  warn "Samsung does not root over ADB. You need Download mode + Odin (Windows) or Heimdall (Linux/macOS)."
  bullet "Also: unlocking trips Knox permanently on most models (Samsung Pay / Secure Folder / some banking apps stop working)."
  echo
  info "High-level steps:"
  bullet "1. Enable Developer options > OEM unlocking."
  bullet "2. Power off. Hold Vol Up + Vol Down, then connect USB -> Download mode."
  bullet "3. Long-press Vol Up to unlock the bootloader (wipes data, trips Knox)."
  bullet "4. Download exact firmware for your model/CSC (Frija or samloader)."
  bullet "5. Copy the AP file to the phone, patch it with Magisk (Install > Select and Patch a File)."
  bullet "6. Flash the resulting magisk_patched AP via Odin (AP slot, plus stock BL/CP/HOME_CSC) or Heimdall."
  bullet "7. First boot is slow; then open Magisk to finish setup."
  echo
  detail "Model: ${MODEL:-?}  Codename: ${DEVICE_CODENAME:-?}  Android: ${ANDROID_VERSION:-?}"

  if have heimdall || have heimdall-flash; then
    ok "Heimdall detected."
    if confirm "Automate flash with Heimdall now?" y; then
      playbook_samsung_heimdall
      return $?
    fi
  else
    if [ "${ENV_KIND:-}" = "linux" ] || [ "${ENV_KIND:-}" = "macos" ]; then
      detail "Install Heimdall for guided flashing: apt install heimdall-flash / brew install heimdall"
      if confirm "Install and run the Heimdall backend now?" n; then
        playbook_samsung_heimdall
        return $?
      fi
    fi
    detail "Odin is Windows-only; Heimdall is the cross-platform equivalent."
  fi
}

playbook_xiaomi() {
  step "Xiaomi / Redmi / POCO path"
  warn "Xiaomi gates unlocking behind Mi Unlock + account binding."
  info "High-level steps:"
  bullet "1. Enable Developer options > Mi Unlock status > bind your Mi account to the device."
  bullet "2. Wait the required period (commonly 168 hours / 7 days; varies by region/build)."
  bullet "3. Use Mi Unlock (Windows) or 'fastboot oem unlock' after binding to unlock (wipes data)."
  bullet "4. Then follow the fastboot + Magisk path."
  detail "Model: ${MODEL:-?}  Codename: ${DEVICE_CODENAME:-?}"
  echo
  if [ "$DEVICE_MODE" = "adb" ] && [ "$BOOTLOADER" = "unlocked" ]; then
    ok "Bootloader already unlocked — continuing to fastboot + Magisk."
    playbook_fastboot_magisk "${1:-}"
  else
    if confirm "Bootloader already unlocked? Continue to fastboot + Magisk now?" n; then
      playbook_fastboot_magisk "${1:-}"
    else
      warn "Complete Mi Unlock first, then run 'alpharooter --root' again."
    fi
  fi
}

playbook_mediatek() {
  step "MediaTek path"
  warn "Many MediaTek devices have no official unlock. Options depend on the model."
  bullet "If Developer options has 'OEM unlocking' AND 'fastboot oem unlock' works, use the fastboot path."
  bullet "Otherwise, mtkclient (BROM mode) can read/write partitions and unlock on some SoCs."
  detail "SoC: ${SOC_MODEL:-${PLATFORM:-?}}  Codename: ${DEVICE_CODENAME:-?}"
  echo
  if [ "$DEVICE_MODE" = "adb" ] && [ "$BOOTLOADER" = "unlocked" ]; then
    ok "Bootloader unlocked — continuing to fastboot + Magisk."
    playbook_fastboot_magisk "${1:-}"
    return
  fi
  if [ "$BOOTLOADER" = "unlocked" ]; then
    playbook_fastboot_magisk "${1:-}"
    return
  fi

  if mtkclient_present || confirm "Use the mtkclient BROM backend (install if needed)?" y; then
    playbook_mediatek_backend "${1:-}"
    return $?
  fi
  if confirm "Try the standard fastboot + Magisk path anyway?" n; then
    playbook_fastboot_magisk "${1:-}"
  fi
}

playbook_generic() {
  step "Generic path"
  detail "Manufacturer: ${MANUFACTURER:-?}  Model: ${MODEL:-?}  Codename: ${DEVICE_CODENAME:-?}"
  detail "SoC family: $(chipset_family)  Android: ${ANDROID_VERSION:-?}  Bootloader: ${BOOTLOADER:-?}"
  echo
  if [ "$BOOTLOADER" = "unlocked" ]; then
    ok "Bootloader is unlocked — trying fastboot + Magisk."
    playbook_fastboot_magisk "${1:-}"
    return
  fi
  warn "No vendor-specific automation for this device."
  bullet "If 'OEM unlocking' exists and fastboot unlock works, choose the fastboot path."
  bullet "Otherwise search XDA for your exact codename (${DEVICE_CODENAME:-unknown}) — rootability varies."
  bullet "Some devices/carriers are not rootable; there may be no method."
  if confirm "Attempt the fastboot + Magisk path (only if unlockable)?" n; then
    playbook_fastboot_magisk "${1:-}"
  fi
}

playbook_router() {
  local mfr brand
  mfr="$(lower "${MANUFACTURER:-}")"
  brand="$(lower "${BRAND:-}")"
  local bootimg="${1:-}"

  case "$mfr" in
    *samsung*) playbook_samsung ;;
    *xiaomi*|*redmi*|*poco*|*blackshark*) playbook_xiaomi "$bootimg" ;;
    *google*|*oneplus*|*motorola*|*nothing*|*fairphone*|*sony*|*asus*|*essential*|*nokia*|*oppo*|*realme*|*vivo*|*lg*|*htc*)
      playbook_fastboot_magisk "$bootimg" ;;
    *)
      case "$brand" in
        *samsung*) playbook_samsung ;;
        *xiaomi*|*redmi*|*poco*) playbook_xiaomi "$bootimg" ;;
        *) case "$(chipset_family)" in
             mediatek) playbook_mediatek "$bootimg" ;;
             *) playbook_generic "$bootimg" ;;
           esac ;;
      esac ;;
  esac
}
