#!/usr/bin/env bash
source "$(cd "$(dirname "$0")/../../.." && pwd)/_helpers.sh"

log_section "Rex — Backup"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
XDG_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
REX_LUA_DIR="$XDG_CONFIG_DIR/rex"
REX_CONFIG_FILE="${REX_CONFIG:-}"
REX_SUPPORT_DIR="${REX_APP_SUPPORT_DIR:-$HOME/Library/Application Support/com.superlogical.rex}"
REX_SHORTCUTS_FILE="$REX_SUPPORT_DIR/Shortcuts/shortcuts.json"
REX_PLIST="${REX_PREFERENCES_PLIST:-$HOME/Library/Preferences/com.superlogical.rex.plist}"

has_source=false
if [[ -n "$REX_CONFIG_FILE" ]]; then
  if [[ -e "$REX_CONFIG_FILE" || -L "$REX_CONFIG_FILE" ]]; then
    has_source=true
  fi
elif [[ -e "$REX_LUA_DIR" || -L "$REX_LUA_DIR" ]]; then
  has_source=true
fi

if [[ -e "$REX_SHORTCUTS_FILE" || -L "$REX_SHORTCUTS_FILE" ]]; then
  has_source=true
fi

if [[ -e "$REX_PLIST" || -L "$REX_PLIST" ]]; then
  has_source=true
fi

if [[ "$has_source" == false ]]; then
  log_info "Rex config not found (skipping)."
  exit 0
fi

# Nothing reaches the committed snapshot until every selected file is prepared.
require_command python3
require_command rsync

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

if ! python3 "$SCRIPT_DIR/sync-config.py" stage \
  --staging-dir "$stage" \
  --rex-config "$REX_CONFIG_FILE" \
  --lua-dir "$REX_LUA_DIR" \
  --shortcuts-file "$REX_SHORTCUTS_FILE" \
  --prefs-plist "$REX_PLIST"; then
  log_error "Rex backup refused; previous snapshot kept. See errors above."
  exit 1
fi

chmod 0755 "$stage"
ensure_dir "$SCRIPT_DIR/config"
rsync -ac --delete "$stage/" "$SCRIPT_DIR/config/"
log_info "Rex config backed up; server runtime, Tailscale state, and machine-local prefs excluded."
