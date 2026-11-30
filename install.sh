#!/usr/bin/env bash
#
# Alpharooter installer - works on Termux, Linux and macOS.
# Copies the toolkit into a stable location and links 'alpharooter' onto PATH.
#
set -euo pipefail

SRC="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"

if [ -n "${TERMUX_VERSION:-}" ] || [ -d "/data/data/com.termux/files/usr" ]; then
  BIN_DIR="${PREFIX:-/data/data/com.termux/files/usr}/bin"
  SHARE_DIR="${PREFIX:-/data/data/com.termux/files/usr}/share/alpharooter"
else
  BIN_DIR="${AR_BIN_DIR:-$HOME/.local/bin}"
  SHARE_DIR="${AR_SHARE_DIR:-$HOME/.local/share/alpharooter}"
fi

printf '[*] Source: %s\n' "$SRC"
printf '[*] Install dir: %s\n' "$SHARE_DIR"
printf '[*] Binary link: %s/alpharooter\n' "$BIN_DIR"

mkdir -p "$SHARE_DIR" "$BIN_DIR"

for item in alpharooter install.sh lib data README.md LICENSE; do
  [ -e "$SRC/$item" ] || continue
  rm -rf "$SHARE_DIR/$item"
  cp -R "$SRC/$item" "$SHARE_DIR/$item"
done

chmod +x "$SHARE_DIR/alpharooter" "$SHARE_DIR/install.sh" 2>/dev/null || true
ln -sf "$SHARE_DIR/alpharooter" "$BIN_DIR/alpharooter"

printf '[+] Installed. Run: alpharooter --help\n'
case ":$PATH:" in
  *":$BIN_DIR:"*) : ;;
  *) printf '[!] Add to PATH: export PATH="%s:$PATH"\n' "$BIN_DIR" ;;
esac
