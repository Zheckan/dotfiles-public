#!/usr/bin/env bash
source "$(cd "$(dirname "$0")/../../.." && pwd)/_helpers.sh"

log_section "Rex — Install"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SNAPSHOT_DIR="$SCRIPT_DIR/config"
XDG_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
REX_LUA_DIR="$XDG_CONFIG_DIR/rex"
REX_CONFIG_FILE="${REX_CONFIG:-}"
REX_SUPPORT_DIR="${REX_APP_SUPPORT_DIR:-$HOME/Library/Application Support/com.superlogical.rex}"
REX_SHORTCUTS_FILE="$REX_SUPPORT_DIR/Shortcuts/shortcuts.json"
REX_PLIST_EXPLICIT=false
if [[ -n "${REX_PREFERENCES_PLIST:-}" ]]; then
  REX_PLIST="$REX_PREFERENCES_PLIST"
  REX_PLIST_EXPLICIT=true
else
  REX_PLIST="$HOME/Library/Preferences/com.superlogical.rex.plist"
fi

if [[ ! -d "$SNAPSHOT_DIR" ]]; then
  log_warn "Rex config snapshot not found at $SNAPSHOT_DIR (skipping)."
  exit 0
fi

require_command python3

restore_args=(
  restore
  --snapshot-dir "$SNAPSHOT_DIR"
  --rex-config "$REX_CONFIG_FILE"
  --lua-dir "$REX_LUA_DIR"
  --shortcuts-file "$REX_SHORTCUTS_FILE"
  --prefs-plist "$REX_PLIST"
  --backup-root "$REX_SUPPORT_DIR/.dotfiles-restore-backups"
)
if [[ "$REX_PLIST_EXPLICIT" == true ]]; then
  restore_args+=(--explicit-plist-override)
fi

restore_output="$(python3 "$SCRIPT_DIR/sync-config.py" "${restore_args[@]}")"
backup_dir=""
while IFS= read -r line; do
  if [[ "$line" == BACKUP_DIR=* ]]; then
    backup_dir="${line#BACKUP_DIR=}"
  fi
done <<< "$restore_output"

if [[ -n "$backup_dir" ]]; then
  log_info "Restored Rex config; replaced files saved under $backup_dir"
else
  log_info "Restored Rex config."
fi

log_manual "If Rex is running, quit and reopen it so restored preferences take effect."
log_manual "Sign into Tailnet and re-add remote hosts in Rex if you use remote sessions."
