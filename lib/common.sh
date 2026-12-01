#!/usr/bin/env bash
# shellcheck shell=bash

AR_VERSION="1.0.0"
AR_NAME="Alpharooter"

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[34m'; C_CYAN=$'\033[36m'; C_MAGENTA=$'\033[35m'
else
  C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""
  C_YELLOW=""; C_BLUE=""; C_CYAN=""; C_MAGENTA=""
fi

have() { command -v "$1" >/dev/null 2>&1; }

info()  { printf '%s[*]%s %s\n' "$C_CYAN" "$C_RESET" "$*"; }
ok()    { printf '%s[+]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn()  { printf '%s[!]%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; }
err()   { printf '%s[x]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
step()  { printf '\n%s==> %s%s\n' "$C_BOLD$C_MAGENTA" "$*" "$C_RESET"; }
bullet(){ printf '    %s- %s%s\n' "$C_DIM" "$*" "$C_RESET"; }
detail(){ printf '      %s%s%s\n' "$C_DIM" "$*" "$C_RESET"; }

die() { err "$*"; exit 1; }

# Run an EXECUTABLE (not a shell function) with a cap; $ADB_BIN/$FASTBOOT_BIN,
# never the adb()/fastboot() wrappers — `timeout` cannot exec shell functions.
run_timeout() {
  local secs="$1"; shift
  if have timeout; then timeout "$secs" "$@"; else "$@"; fi
}

confirm() {
  local prompt="${1:-Continue?}" default="${2:-n}" reply
  local hint="[y/N]"; [ "$default" = "y" ] && hint="[Y/n]"
  printf '%s%s%s %s%s%s ' "$C_BOLD" "$prompt" "$C_RESET" "$C_DIM" "$hint" "$C_RESET"
  read -r reply || reply=""
  [ -z "$reply" ] && reply="$default"
  case "$reply" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

want() {
  local prompt="${1:-Continue?}" default="${2:-n}"
  if [ "${AUTO_YES:-0}" = "1" ]; then
    printf '%s[*]%s %s -> yes (auto)\n' "$C_CYAN" "$C_RESET" "$prompt"
    return 0
  fi
  confirm "$prompt" "$default"
}

confirm_typed() {
  local prompt="$1" word="$2" reply
  printf '%s%s%s\n' "$C_BOLD" "$prompt" "$C_RESET"
  printf 'Type %s%s%s to continue (anything else aborts): ' "$C_RED$C_BOLD" "$word" "$C_RESET"
  read -r reply || reply=""
  [ "$reply" = "$word" ]
}

pause_enter() {
  printf '%sPress Enter to continue...%s' "$C_DIM" "$C_RESET"
  read -r _ || true
}

ask() {
  local prompt="$1" default="${2:-}" reply
  if [ -n "$default" ]; then
    printf '%s%s%s [%s]: ' "$C_BOLD" "$prompt" "$C_RESET" "$default" >&2
  else
    printf '%s%s%s: ' "$C_BOLD" "$prompt" "$C_RESET" >&2
  fi
  read -r reply || reply=""
  [ -z "$reply" ] && reply="$default"
  printf '%s' "$reply"
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

http_hint() {
  case "${ENV_KIND:-unknown}" in
    termux) detail "Termux: pkg install android-tools" ;;
    linux)  detail "Debian/Ubuntu: sudo apt install android-sdk-platform-tools adb fastboot" ; detail "Arch: sudo pacman -S android-tools ; Fedora: sudo dnf install android-tools" ;;
    macos)  detail "macOS: brew install android-platform-tools" ;;
    windows) detail "Windows: install platform-tools from developer.android.com, use WSL/Git-Bash" ;;
    *)      detail "Install Android platform-tools (adb + fastboot) for your OS." ;;
  esac
}
