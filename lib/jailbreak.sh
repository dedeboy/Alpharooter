#!/usr/bin/env bash
# shellcheck shell=bash
#
# iOS jailbreak *front-end* for devices you own. Alpharooter does NOT bundle,
# write, or download exploit payloads. It detects separately-installed, official
# open-source backends (palera1n / checkra1n), checks chip compatibility, and,
# only after explicit confirmation, launches the tool you already have.
#
# Hardening notes:
#   - No exploit code lives in this repo; there is no payload bundle to audit.
#   - Backend must resolve to a regular executable named exactly palera1n/checkra1n.
#   - AR_JB_ARGS is allow-listed (short/long flags only); never eval'd; argv array only.
#   - UDID / ProductType from idevice_id/ideviceinfo are pattern-validated before use.
#   - Display strings are stripped of control characters before printing.
#
# Reality: bootrom (checkm8) coverage is A5-A11 only. A12+ (and many modern iOS
# versions on older chips) have no public bootrom jailbreak; userland jailbreaks
# are version-specific and are not automated here.

# Sanitize a remote/local string for safe terminal display (no control chars).
jb_sanitize() {
  printf '%s' "$1" | tr -d '\000-\010\013\014\016-\037\177'
}

# UDIDs from idevice_id: hex + dashes only, reasonable length.
jb_valid_udid() {
  case "$1" in
    ''|*[!0-9A-Fa-f-]*) return 1 ;;
  esac
  local n=${#1}
  [ "$n" -ge 8 ] && [ "$n" -le 64 ]
}

# ProductType from ideviceinfo: iPhone10,3 / iPad7,5 / iPod9,1 / AppleTV5,3 ...
jb_valid_product() {
  case "$1" in
    iPhone[0-9]*,[0-9]*|iPad[0-9]*,[0-9]*|iPod[0-9]*,[0-9]*|AppleTV[0-9]*,[0-9]*) return 0 ;;
    *) return 1 ;;
  esac
}

# Allow-listed backend argv tokens: optional dashes + [A-Za-z0-9._=,+-]
# Rejects shell metacharacters, spaces inside tokens, globs, etc.
jb_valid_arg_token() {
  case "$1" in
    ''|*[!A-Za-z0-9._=,+-]*) return 1 ;;
    -*|*[0-9A-Za-z]*) return 0 ;;
    *) return 1 ;;
  esac
}

# Parse AR_JB_ARGS into the global array JB_EXTRA (empty if unset/invalid).
# Refuses the whole override if any token fails the allow-list.
jb_parse_extra_args() {
  JB_EXTRA=()
  local raw="${AR_JB_ARGS:-}"
  [ -n "$raw" ] || return 0
  if [ "${#raw}" -gt 512 ]; then
    err "AR_JB_ARGS too long (>512 chars); refusing."
    return 1
  fi
  local -a tokens=()
  # shellcheck disable=SC2206
  tokens=($raw)
  if [ "${#tokens}" -gt 16 ]; then
    err "AR_JB_ARGS has too many tokens (>16); refusing."
    return 1
  fi
  local t
  for t in "${tokens[@]}"; do
    if ! jb_valid_arg_token "$t"; then
      err "AR_JB_ARGS token rejected (allow-list): $t"
      bullet "Allowed: short/long flags like -l -v --flag=value (no shell metacharacters)."
      return 1
    fi
    JB_EXTRA+=("$t")
  done
  return 0
}

# Resolve a backend to an absolute path of a regular executable.
# Only the exact basenames palera1n / checkra1n are accepted.
jb_resolve_backend() {
  local name="$1" path
  case "$name" in
    palera1n|checkra1n) ;;
    *) return 1 ;;
  esac
  path="$(type -P "$name" 2>/dev/null)" || return 1
  [ -n "$path" ] || return 1
  # Must be absolute, no newline/NUL, regular file, executable.
  case "$path" in
    /*) ;;
    *) return 1 ;;
  esac
  case "$path" in
    *$'\n'*|*$'\r'*) return 1 ;;
  esac
  [ -f "$path" ] && [ -x "$path" ] || return 1
  # Refuse obvious injection shapes (spaces alone are OK if quoted later via argv).
  printf '%s' "$path"
  return 0
}

jb_backend() {
  local p
  if p="$(jb_resolve_backend palera1n)"; then
    printf '%s' "palera1n"
    return 0
  fi
  if p="$(jb_resolve_backend checkra1n)"; then
    printf '%s' "checkra1n"
    return 0
  fi
  printf ''
  return 1
}

# checkm8-capable ProductTypes (A7–A11 class used by checkra1n / palera1n).
# A5/A6 hardware can be pwned with older tools but is not covered by these backends.
jb_chip_supported() {
  local p="$1"
  jb_valid_product "$p" || return 1
  case "$p" in
    # iPhone 5s → iPhone X (A7–A11)
    iPhone6,1|iPhone6,2) return 0 ;;
    iPhone7,1|iPhone7,2) return 0 ;;
    iPhone8,1|iPhone8,2|iPhone8,3|iPhone8,4) return 0 ;;
    iPhone9,1|iPhone9,2|iPhone9,3|iPhone9,4) return 0 ;;
    iPhone10,1|iPhone10,2|iPhone10,3|iPhone10,4|iPhone10,5|iPhone10,6) return 0 ;;
    # iPad Air / mini 2–4 / 5–7 / Pro (A7–A11 era)
    iPad4,1|iPad4,2|iPad4,3) return 0 ;;          # Air
    iPad4,4|iPad4,5|iPad4,6) return 0 ;;          # mini 2
    iPad4,7|iPad4,8|iPad4,9) return 0 ;;          # mini 3
    iPad5,1|iPad5,2) return 0 ;;                  # mini 4 (A8)
    iPad5,3|iPad5,4) return 0 ;;                  # Air 2 (A8X)
    iPad6,3|iPad6,4|iPad6,7|iPad6,8) return 0 ;;  # Pro 9.7 / 12.9 (A9/A9X)
    iPad6,11|iPad6,12) return 0 ;;                # iPad 5 (A9)
    iPad7,1|iPad7,2|iPad7,3|iPad7,4) return 0 ;;  # Pro 12.9 2 / Pro 10.5 (A10X)
    iPad7,5|iPad7,6|iPad7,11|iPad7,12) return 0 ;;# iPad 6 / 7 (A10)
    # iPod touch 6/7 (A8 / A10)
    iPod7,1|iPod9,1) return 0 ;;
    # Apple TV 4 / 4K (A8 / A10) — checkra1n-class
    AppleTV5,3|AppleTV6,2) return 0 ;;
    *) return 1 ;;
  esac
}

jb_chip_label() {
  local p="$1"
  case "$p" in
    iPhone6,1|iPhone6,2) printf 'A7 (iPhone 5s)' ;;
    iPhone7,1|iPhone7,2) printf 'A8 (iPhone 6/6+)' ;;
    iPhone8,1|iPhone8,4) printf 'A9 (iPhone 6s/SE)' ;;
    iPhone8,2) printf 'A9 (iPhone 6s+)' ;;
    iPhone8,3) printf 'A9 (iPhone SE)' ;;
    iPhone9,1|iPhone9,3) printf 'A10 (iPhone 7)' ;;
    iPhone9,2|iPhone9,4) printf 'A10 (iPhone 7+)' ;;
    iPhone10,1|iPhone10,4) printf 'A11 (iPhone 8)' ;;
    iPhone10,2|iPhone10,5) printf 'A11 (iPhone 8+)' ;;
    iPhone10,3|iPhone10,6) printf 'A11 (iPhone X)' ;;
    iPad4,*|iPad5,*|iPad6,*|iPad7,1|iPad7,2|iPad7,3|iPad7,4|iPad7,5|iPad7,6|iPad7,11|iPad7,12) printf 'A7–A10X (iPad checkm8 class)' ;;
    iPod7,1) printf 'A8 (iPod touch 6)' ;;
    iPod9,1) printf 'A10 (iPod touch 7)' ;;
    AppleTV5,3) printf 'A8 (Apple TV 4)' ;;
    AppleTV6,2) printf 'A10 (Apple TV 4K)' ;;
    *) printf 'unknown / A12+ (no public bootrom jailbreak)' ;;
  esac
}

jb_backend_install_hint() {
  bullet "palera1n  - official: https://github.com/palera1n/palera1n (Linux/macOS)"
  bullet "checkra1n - official: https://checkra.in (Linux/macOS)"
  bullet "Alpharooter will not auto-download these; install from the official source yourself."
}

# ---------------------------------------------------------------------------
# Payload-chain explanation (read-only education). Alpharooter contains NO
# payload code — this only describes what the user-installed backend does at
# each stage, so you know what happens to the device before you consent.
# ---------------------------------------------------------------------------

jb_payload_explain() {
  local product="${1:-}"
  local chip="unknown device"
  [ -n "$product" ] && chip="$(jb_chip_label "$product")"

  step "iOS jailbreak payload chain (explanation only — no payload code here)"
  warn "Every stage below runs inside the backend YOU installed (palera1n/checkra1n)."
  warn "Alpharooter ships no exploit and no payload; it only explains and orchestrates."
  echo

  bullet "Stage 1 — DFU (Device Firmware Upgrade) mode"
  detail "A built-in Apple recovery state that accepts low-level USB control. The backend walks"
  detail "you through the button sequence on its own screen; Alpharooter never drives it."
  echo

  bullet "Stage 2 — BootROM pwn (checkm8; A5–A11 hardware only)"
  detail "checkm8 is a use-after-free in the BootROM's USB descriptor handling. BootROM lives in"
  detail "silicon, so no iOS update can patch it — that is why A7–A11 hardware is permanently"
  detail "jailbreakable. It yields unsigned code execution before any Apple signature check."
  detail "This exploit lives in the backend project, not in Alpharooter."
  echo

  bullet "Stage 3 — Early-boot payload (PongoOS / kernel patches)"
  detail "Over USB the backend loads a small pre-boot environment that patches kernel security"
  detail "policy (code-signing enforcement, sandbox hooks) before iOS boots, then hands control"
  detail "back to the OS. Nothing touches your user data at this stage."
  echo

  bullet "Stage 4 — Bootstrap installation (the actual 'payload')"
  detail "An open-source base system + package manager (e.g. Procursus: dpkg/apt) is written to"
  detail "the system or preboot volume. This is what people mean by 'the payload': bootstrap"
  detail "files and a loader app — not malware, and reversible by restoring the device."
  echo

  bullet "Stage 5 — Loader app + tweak injection runtime"
  detail "An on-device loader finishes setup (package manager UI). A hook runtime (ElleKit /"
  detail "Substitute / Substrate) lets third-party tweaks modify apps at runtime. Install only"
  detail "tweaks from sources you trust — they run with the device's full privileges."
  echo

  bullet "Persistence and undo"
  detail "BootROM jailbreaks must be re-run after every reboot (tethered/semi-tethered); rootless"
  detail "variants keep the system volume unmodified. A factory restore (DFU + stock firmware)"
  detail "returns the device to stock. Back up before starting; the process can erase data."
  echo

  if [ -n "$product" ] && jb_chip_supported "$product"; then
    ok "This device (${chip}) is in the checkm8 class — stages 2–5 can apply."
    bullet "Confirm current iOS-version support on the backend's official page before proceeding."
  elif [ -n "$product" ]; then
    warn "This device (${chip}) is NOT in the checkm8 class (A12+ or unsupported model)."
    detail "Stage 2 cannot apply here. Any jailbreak would need a version-specific userland"
    detail "exploit from some other project for your exact iOS build — nothing is bundled here."
    bullet "Check canijailbreak.com for your exact device + iOS version."
  else
    warn "No device detected — generic explanation. Stage 2 only applies to A5–A11 hardware."
    bullet "Connect a device (or use --ios) to get a chip-specific verdict."
  fi
}

# List validated UDIDs one per line (drops garbage lines from idevice_id).
jb_list_udids() {
  have idevice_id || return 1
  local line
  while IFS= read -r line; do
    line="$(jb_sanitize "$line")"
    jb_valid_udid "$line" && printf '%s\n' "$line"
  done < <(run_timeout 8 idevice_id -l 2>/dev/null)
}

# Pick a UDID when several are attached (defaults to first valid).
jb_pick_udid() {
  local -a list=()
  local u
  while IFS= read -r u; do
    [ -n "$u" ] && list+=("$u")
  done < <(jb_list_udids)
  if [ "${#list[@]}" -eq 0 ]; then
    printf ''
    return 1
  fi
  if [ "${#list[@]}" -eq 1 ]; then
    printf '%s' "${list[0]}"
    return 0
  fi
  warn "Multiple iOS devices detected:"
  local i=1
  for u in "${list[@]}"; do
    bullet "[$i] $u"
    i=$((i+1))
  done
  local pick
  pick="$(ask "Enter device number (1-${#list[@]})" "1")"
  pick="$(trim "$pick")"
  case "$pick" in
    ''|*[!0-9]*) pick=1 ;;
  esac
  if [ "$pick" -lt 1 ] || [ "$pick" -gt "${#list[@]}" ]; then
    pick=1
  fi
  printf '%s' "${list[$((pick-1))]}"
  return 0
}

# Safe ideviceinfo read: validates key name, sanitizes value.
jb_info_key() {
  local udid="$1" key="$2" val
  case "$key" in
    ProductType|ProductVersion|BuildVersion|HardwareModel|DeviceClass|CPUArchitecture) ;;
    *) printf ''; return 1 ;;
  esac
  jb_valid_udid "$udid" || { printf ''; return 1; }
  val="$(run_timeout 8 ideviceinfo -u "$udid" -k "$key" 2>/dev/null)" || { printf ''; return 1; }
  jb_sanitize "$val"
}

cmd_jailbreak() {
  detect_environment
  step "iOS jailbreak (front-end for a tool you install; no exploit bundled)"
  warn "Only for devices YOU own. Jailbreaking may void warranty and can erase data."
  bullet "Legality varies by country; you are responsible for your device and local law."
  bullet "Alpharooter ships no exploit code and downloads no payloads."
  echo

  if ! have_any idevice_id ideviceinfo; then
    warn "libimobiledevice (ideviceinfo) not found; install it to read the device model."
    bullet "Debian/Ubuntu: sudo apt install libimobiledevice-utils usbmuxd"
    bullet "Arch:         sudo pacman -S libimobiledevice usbmuxd"
    bullet "Fedora:       sudo dnf install libimobiledevice usbmuxd"
    bullet "macOS:        brew install libimobiledevice"
    echo
    info "You can still launch a manually installed backend after installing libimobiledevice."
  fi

  local jb jb_path
  jb="$(jb_backend)"
  if [ -z "$jb" ]; then
    warn "No jailbreak backend installed (palera1n / checkra1n)."
    jb_backend_install_hint
    echo
    info "Then re-run: alpharooter --jailbreak"
    return 0
  fi
  jb_path="$(jb_resolve_backend "$jb")" || die "Backend '$jb' failed path validation."
  ok "Backend detected: $jb ($jb_path)"

  if ! jb_parse_extra_args; then
    die "Fix AR_JB_ARGS and re-run."
  fi

  local udid=""
  if have idevice_id; then
    udid="$(jb_pick_udid || true)"
  fi
  if [ -z "$udid" ]; then
    warn "No iOS device detected over USB."
    bullet "Unlock the phone and tap 'Trust This Computer'."
    bullet "Ensure usbmuxd is running (Linux)."
    bullet "DFU mode is entered later, when the backend tells you to."
    echo
    info "You can still launch the backend manually: $jb_path"
    return 0
  fi
  jb_valid_udid "$udid" || die "Refusing invalid UDID from idevice_id."

  local product version chip
  product="$(jb_info_key "$udid" ProductType)"
  version="$(jb_info_key "$udid" ProductVersion)"
  if [ -n "$product" ] && ! jb_valid_product "$product"; then
    warn "Unexpected ProductType from device; treating as unsupported."
    product=""
  fi
  chip="$(jb_chip_label "$product")"
  step "Target: ${product:-iOS device} (iOS ${version:-?})"
  bullet "SoC: $chip"
  bullet "UDID: $udid"
  echo

  jb_payload_explain "$product"
  echo

  if [ -n "$product" ] && jb_chip_supported "$product"; then
    ok "Chip is in the A7–A11 (checkm8) class that ${jb} supports."
    bullet "Still verify your exact iOS version on the backend's support page."
  else
    warn "This chip is NOT in the A7–A11 bootrom class (${chip})."
    bullet "There may be a version-specific userland jailbreak, or none at all."
    bullet "Check canijailbreak.com before proceeding; this tool won't fake support."
    confirm "Continue anyway and let ${jb} decide?" n || { info "Aborted."; return 0; }
  fi

  local -a cmd=("$jb_path")
  if [ "${#JB_EXTRA[@]}" -gt 0 ]; then
    cmd+=("${JB_EXTRA[@]}")
  elif [ "$jb" = "palera1n" ]; then
    cmd+=(-l)
  else
    cmd+=(-c)
  fi

  step "Command"
  # Print argv safely (one shell-quoted line for copy/paste).
  local quoted=""
  local part
  for part in "${cmd[@]}"; do
    quoted+=$(printf '%q' "$part")' '
  done
  bullet "${quoted% }"
  bullet "Override arguments with AR_JB_ARGS, e.g. AR_JB_ARGS='-l -v' alpharooter --jailbreak"
  warn "This hands control to ${jb}. Follow ITS on-screen prompts (DFU, keys, etc.)."
  confirm_typed "Launch ${jb} on this device? It will take over USB control." JAILBREAK || { info "Aborted; nothing run."; return 0; }

  # Direct argv exec — no shell, no eval, no payload staging.
  "${cmd[@]}"
  local rc=$?
  echo
  if [ "$rc" -eq 0 ]; then
    ok "${jb} finished (exit 0). Verify with the on-device app it installs."
    bullet "If it installed a bootstrap/app, open it on the phone to finish setup."
  else
    err "${jb} exited with status $rc. Re-read its output; usually a mode/DFU/version issue."
  fi
  return 0
}

# Read-only payload-chain explanation for any iOS device (no backend launch).
cmd_payloads() {
  detect_environment
  local product=""
  if have idevice_id && have ideviceinfo; then
    local udid
    udid="$(jb_list_udids | head -n1)"
    if [ -n "$udid" ] && jb_valid_udid "$udid"; then
      product="$(jb_info_key "$udid" ProductType)"
      if [ -n "$product" ] && ! jb_valid_product "$product"; then
        warn "Unexpected ProductType from device; explaining generic chain."
        product=""
      fi
    fi
  else
    bullet "libimobiledevice not installed — showing the generic explanation."
    bullet "Install it to get a chip-specific verdict for a connected device."
  fi
  jb_payload_explain "$product"
}
