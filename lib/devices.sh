#!/usr/bin/env bash
# shellcheck shell=bash
#
# Bundled, best-effort device-support database. Read-only guidance; it never
# changes device state. Used to enrich the report and next-step advice.

device_db_path() {
  if [ -n "${AR_DATA_DIR:-}" ]; then printf '%s' "$AR_DATA_DIR/devices.tsv"; return; fi
  printf '%s' "${AR_ROOT:-.}/data/devices.tsv"
}

device_db_lookup() {
  DB_METHOD=""; DB_PARTITION=""; DB_FIRMWARE=""; DB_NOTES=""
  local db; db="$(device_db_path)"
  [ -r "$db" ] || return 1

  local m_codename m_model m_brand
  m_codename="$(lower "${DEVICE_CODENAME:-}")"
  m_model="$(lower "${MODEL:-}")"
  m_brand="$(lower "${BRAND:-}")"
  [ -n "$m_codename$m_model$m_brand" ] || return 1

  local tokens method part firmware notes
  while IFS=$'\t' read -r tokens method part firmware notes; do
    case "$tokens" in ''|'#'*) continue ;; esac
    local tok matched=0
    local IFS=','
    for tok in $tokens; do
      tok="$(lower "$tok")"
      [ -n "$tok" ] || continue
      case "$m_codename" in *"$tok"*) matched=1; break ;; esac
      case "$m_model"    in *"$tok"*) matched=1; break ;; esac
      case "$m_brand"    in *"$tok"*) matched=1; break ;; esac
    done
    if [ "$matched" = "1" ]; then
      DB_METHOD="$method"; DB_PARTITION="$part"; DB_FIRMWARE="$firmware"; DB_NOTES="$notes"
      return 0
    fi
  done < "$db"
  return 1
}
