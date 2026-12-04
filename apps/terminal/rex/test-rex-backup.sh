#!/usr/bin/env bash
# Offline tests for the Rex backup and restore module.
# Uses isolated temp fixtures and never reads or modifies live Rex config.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

for command in python3 rsync jq; do
  command -v "$command" >/dev/null || fail "required command missing: $command"
done

[[ -x "$SCRIPT_DIR/backup.sh" ]] || fail "missing executable backup.sh"
[[ -x "$SCRIPT_DIR/install.sh" ]] || fail "missing executable install.sh"

test_root="$(mktemp -d)"
trap 'rm -rf "$test_root"' EXIT

new_fixture() {
  local name="$1"
  fixture="$test_root/$name"
  module="$fixture/repo/apps/terminal/rex"
  home="$fixture/home"
  xdg_config="$home/.config"
  lua_dir="$xdg_config/rex"
  app_support="$home/Library/Application Support/com.superlogical.rex"
  shortcuts_file="$app_support/Shortcuts/shortcuts.json"
  prefs_plist="$home/Library/Preferences/com.superlogical.rex.plist"
  config="$module/config"
  log="$fixture/run.log"
  mkdir -p "$module" "$home"
  cp "$REPO_ROOT/_helpers.sh" "$fixture/repo/_helpers.sh"
  cp "$SCRIPT_DIR/backup.sh" "$SCRIPT_DIR/install.sh" "$SCRIPT_DIR/sync-config.py" "$module/"
}

put_file() {
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "$2" > "$1"
}

write_sample_plist() {
  local target="$1"
  mkdir -p "$(dirname "$target")"
  python3 - "$target" <<'PY'
import datetime, json, plistlib, sys

themes = [
    {
        "appearance": "dark",
        "createdAt": 818109472.213522,
        "id": "custom-vesper",
        "name": "Vesper",
        "palette": {"background": {"red": 0.06, "green": 0.06, "blue": 0.06, "alpha": 1.0}},
        "source": {"ghosttyFile": {"fileName": "Vesper"}},
    }
]

data = {
    # Durable user preferences
    "Workspace.darkThemeID": "custom-vesper",
    "Workspace.sidebarCollapsed": False,
    "Workspace.tabIconCount": 3,
    "Workspace.terminalFontName": "Geist Mono",
    "Workspace.terminalFontPointSize": 16.0,
    "Workspace.customThemes": json.dumps(themes, separators=(",", ":")).encode("utf-8"),
    "rex.agents.names-sessions": True,
    "rex.server.run-mode": "bundled",
    "rex.server.web-client-origin-patterns": ["https://rex.superlogical.com"],
    # Volatile / machine-local / Cocoa / Sparkle / sync state that must be excluded
    "NSWindow Frame Workspace": "0 0 1720 1410 0 0 3440 1410 ",
    "NSOSPLastRootDirectory": b"bookmark-bytes-with-local-path",
    "SUAutomaticallyUpdate": True,
    "SULastCheckTime": datetime.datetime(2026, 12, 4, 17, 0, 0),
    "Onboarding.firstRun": "done",
    "QuickTerminal.session.v1": b'{"sessionID":"session:1"}',
    "RexSync.servers": b'{"formatVersion":1,"records":[{"host":"private.example"}]}',
    "Shortcuts.newSessionSwapPrompt": "asked",
    "Workspace.activityGroupingResetToPriority": True,
    "Workspace.hasDismissedRaisedTextContrastNotice": True,
    "Workspace.lastFocusedSession": b'{"sessionID":"session:2"}',
    "Workspace.mutedTabs": ["tab-1"],
    "Workspace.openWindows": ["win-1"],
    "Workspace.programActivitySeen": {
        "announcements": [
            {
                "date": datetime.datetime(2026, 12, 4, 17, 0, 0),
                "message": "approve Read: /home/alice/secret.txt",
            }
        ]
    },
    "Workspace.quickTerminalHostID": "host-uuid-1",
    "Workspace.sessionOrder": ["session:1"],
    "Workspace.sidebarHostFilter": "host-uuid-1",
    "Workspace.sidebarShownHostIDs": ["host-uuid-1"],
    "Workspace.unreadMarks": ["block:1"],
    "Workspace.ThemeRuntime.didChange": 42,
    "rex.client.label": "Alice-MacBook",
    "rex.hosts.remote": ["ssh://alice@box"],
    "rex.local-server.cached-route.v1": {
        "endpoint": "unix:///home/alice/Library/Application%20Support/rex/server.sock",
        "serverInstanceID": "329a82cd-8c78-45e5-ac4a-e4ffea0b50d0",
    },
    "rex.server.downloaded-version": "2275",
    "rex.server.source-checkout-path": "/home/alice/src/rex",
    "rex.server.tailnet-control-url": "https://headscale.internal",
    "rex.server.tailnet-hostname": "alice-mac",
    "rex.server.tailnet-tags": ["tag:dev"],
    "rex.sync.hosts-migrated.v1": True,
    "rex.tailnet.sign-in": True,
}

with open(sys.argv[1], "wb") as f:
    plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
PY
}

run_backup() {
  HOME="$home" \
  XDG_CONFIG_HOME="$xdg_config" \
  REX_CONFIG="${rex_config_override:-}" \
  REX_APP_SUPPORT_DIR="$app_support" \
  REX_PREFERENCES_PLIST="$prefs_plist" \
  /bin/bash "$module/backup.sh" > "$log" 2>&1
}

run_install() {
  HOME="$1" \
  XDG_CONFIG_HOME="$1/.config" \
  REX_CONFIG="${rex_config_override:-}" \
  REX_APP_SUPPORT_DIR="$1/Library/Application Support/com.superlogical.rex" \
  REX_PREFERENCES_PLIST="$1/Library/Preferences/com.superlogical.rex.plist" \
  /bin/bash "$module/install.sh" > "$log" 2>&1
}

backup_succeeds() {
  if ! run_backup; then
    cat "$log" >&2
    fail "backup failed unexpectedly"
  fi
}

backup_fails() {
  if run_backup; then
    cat "$log" >&2
    fail "unsafe backup succeeded"
  fi
}

install_succeeds() {
  if ! run_install "$1"; then
    cat "$log" >&2
    fail "install failed unexpectedly"
  fi
}

assert_file() {
  [[ -f "$1" ]] || fail "expected file: $1"
}

assert_absent() {
  [[ ! -e "$1" && ! -L "$1" ]] || fail "unexpected path: $1"
}

assert_json() {
  jq -e "$2" "$1" >/dev/null || fail "unexpected JSON in $1: $(cat "$1")"
}

assert_no_text() {
  if grep -Fq -- "$2" "$1"; then
    fail "unexpected text '$2' in $1"
  fi
}

captures_lua_shortcuts_and_filtered_preferences() {
  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "client.sidebar.toggle")'
  put_file "$lua_dir/lib/keys.lua" 'return { toggle = "cmd+s" }'
  put_file "$lua_dir/ssh_config" 'Host *'
  put_file "$lua_dir/terminfo-hosts" 'example.internal'
  put_file "$lua_dir/.DS_Store" 'finder-junk'
  put_file "$lua_dir/.env" 'SECRET=do-not-copy'
  put_file "$shortcuts_file" '{"version":1,"layer":{"name":"settings","bindings":[{"action":"client.quick_terminal.toggle","keys":["ctrl+`"],"source":"settings"}]}}'
  put_file "$app_support/RexServer/Versions/Current/rex" 'binary-must-not-copy'
  write_sample_plist "$prefs_plist"

  backup_succeeds

  assert_file "$config/lua/init.lua"
  assert_file "$config/lua/lib/keys.lua"
  cmp -s "$lua_dir/init.lua" "$config/lua/init.lua" || fail "init.lua contents mismatch"
  cmp -s "$lua_dir/lib/keys.lua" "$config/lua/lib/keys.lua" || fail "lib/keys.lua contents mismatch"
  assert_absent "$config/lua/ssh_config"
  assert_absent "$config/lua/terminfo-hosts"
  assert_absent "$config/lua/.DS_Store"
  assert_absent "$config/lua/.env"
  assert_absent "$config/RexServer"

  assert_json "$config/shortcuts.json" '.version == 1 and .layer.bindings[0].action == "client.quick_terminal.toggle" and .layer.bindings[0].keys == ["ctrl+`"]'
  assert_json "$config/preferences.json" '. == {
    "Workspace.darkThemeID": "custom-vesper",
    "Workspace.sidebarCollapsed": false,
    "Workspace.tabIconCount": 3,
    "Workspace.terminalFontName": "Geist Mono",
    "Workspace.terminalFontPointSize": 16.0,
    "rex.agents.names-sessions": true,
    "rex.server.run-mode": "bundled",
    "rex.server.web-client-origin-patterns": ["https://rex.superlogical.com"]
  }'
  assert_json "$config/custom-themes.json" 'length == 1 and .[0].id == "custom-vesper" and .[0].name == "Vesper"'

  if grep -rqE 'alice|329a82cd|headscale|binary-must-not-copy|do-not-copy|finder-junk' "$config"; then
    fail "excluded runtime or personal data leaked into snapshot"
  fi
}

supports_rex_config_override() {
  rex_config_override="$fixture/custom-rex.lua"
  put_file "$rex_config_override" 'rex.bind("alt+cmd+,", "client.config.reload")'

  backup_succeeds
  assert_file "$config/lua/init.lua"
  cmp -s "$rex_config_override" "$config/lua/init.lua" || fail "REX_CONFIG content mismatch"

  local restore_home="$fixture/restore-home"
  mkdir -p "$restore_home"
  rex_config_override="$fixture/restored-rex.lua"
  install_succeeds "$restore_home"
  assert_file "$rex_config_override"
  cmp -s "$config/lua/init.lua" "$rex_config_override" || fail "REX_CONFIG restore mismatch"
  rex_config_override=""
}

preserves_snapshot_on_invalid_shortcuts_json() {
  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "client.sidebar.toggle")'
  put_file "$shortcuts_file" '{"version":1}'
  backup_succeeds
  cp "$config/shortcuts.json" "$fixture/prev-shortcuts.json"

  put_file "$shortcuts_file" '{"broken":"sensitive-shortcut-value",'
  backup_fails
  cmp -s "$config/shortcuts.json" "$fixture/prev-shortcuts.json" || fail "failed backup mutated shortcuts snapshot"
  assert_no_text "$log" 'sensitive-shortcut-value'
}

preserves_snapshot_on_corrupt_plist_and_custom_themes() {
  write_sample_plist "$prefs_plist"
  backup_succeeds
  cp "$config/preferences.json" "$fixture/prev-prefs.json"
  cp "$config/custom-themes.json" "$fixture/prev-themes.json"

  printf 'not a plist sensitive-plist-value\n' > "$prefs_plist"
  backup_fails
  cmp -s "$config/preferences.json" "$fixture/prev-prefs.json" || fail "corrupt plist mutated preferences snapshot"
  assert_no_text "$log" 'sensitive-plist-value'

  python3 - "$prefs_plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({"Workspace.customThemes": b'{"invalid":"theme-secret"'}, f)
PY
  backup_fails
  cmp -s "$config/custom-themes.json" "$fixture/prev-themes.json" || fail "corrupt customThemes mutated snapshot"
  assert_no_text "$log" 'theme-secret'
}

refuses_known_secrets_in_config() {
  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "client.sidebar.toggle")'
  backup_succeeds
  cp "$config/lua/init.lua" "$fixture/prev-init.lua"

  printf 'local token = "sk-ant-%030d"\n' 0 > "$lua_dir/init.lua"
  backup_fails
  cmp -s "$config/lua/init.lua" "$fixture/prev-init.lua" || fail "secret leak mutated init.lua snapshot"
  assert_no_text "$log" 'sk-ant-'

  cp "$fixture/prev-init.lua" "$lua_dir/init.lua"
  mkdir -p "$(dirname "$prefs_plist")"
  python3 - "$prefs_plist" <<'PY'
import plistlib, sys
token = "github_pat_" + ("a" * 30)
with open(sys.argv[1], "wb") as f:
    plistlib.dump({"Workspace.terminalStartupCommand": f"export TOKEN={token}"}, f)
PY
  backup_fails
  assert_absent "$config/preferences.json"
  assert_no_text "$log" 'github_pat_'
}

refuses_symlinks_in_lua_and_shortcuts() {
  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "client.sidebar.toggle")'
  put_file "$shortcuts_file" '{"version":1}'
  backup_succeeds
  cp "$config/lua/init.lua" "$fixture/prev-init.lua"
  cp "$config/shortcuts.json" "$fixture/prev-shortcuts.json"

  put_file "$fixture/outside-secret" 'do-not-follow'
  rm "$lua_dir/init.lua"
  ln -s "$fixture/outside-secret" "$lua_dir/init.lua"
  backup_fails
  cmp -s "$config/lua/init.lua" "$fixture/prev-init.lua" || fail "lua symlink mutated snapshot"

  cp "$fixture/prev-init.lua" "$lua_dir/init.lua"
  rm "$shortcuts_file"
  ln -s "$fixture/outside-secret" "$shortcuts_file"
  backup_fails
  cmp -s "$config/shortcuts.json" "$fixture/prev-shortcuts.json" || fail "shortcuts symlink mutated snapshot"

  rm "$shortcuts_file"
  mkdir -p "$(dirname "$prefs_plist")"
  ln -s "$fixture/outside-secret" "$prefs_plist"
  backup_fails
  cmp -s "$config/lua/init.lua" "$fixture/prev-init.lua" || fail "plist symlink mutated snapshot"

  rm "$prefs_plist"
  rex_config_override="$fixture/symlinked-rex.lua"
  ln -s "$fixture/outside-secret" "$rex_config_override"
  backup_fails
  cmp -s "$config/lua/init.lua" "$fixture/prev-init.lua" || fail "REX_CONFIG symlink mutated snapshot"
  rex_config_override=""
}

preserves_snapshot_without_python() {
  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "client.sidebar.toggle")'
  backup_succeeds
  cp "$config/lua/init.lua" "$fixture/prev-init.lua"

  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "changed")'
  mkdir -p "$fixture/empty-bin"
  ln -s "$(command -v dirname)" "$fixture/empty-bin/dirname"
  if HOME="$home" XDG_CONFIG_HOME="$xdg_config" REX_APP_SUPPORT_DIR="$app_support" REX_PREFERENCES_PLIST="$prefs_plist" PATH="$fixture/empty-bin" /bin/bash "$module/backup.sh" > "$log" 2>&1; then
    fail "backup succeeded without python3"
  fi
  cmp -s "$config/lua/init.lua" "$fixture/prev-init.lua" || fail "missing python3 mutated snapshot"
}

repeat_backup_is_stable_and_propagates_deletions() {
  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "client.sidebar.toggle")'
  put_file "$lua_dir/extra.lua" 'return {}'
  put_file "$shortcuts_file" '{"version":1}'
  write_sample_plist "$prefs_plist"
  backup_succeeds

  cp "$config/preferences.json" "$fixture/prev-prefs.json"
  cp "$config/custom-themes.json" "$fixture/prev-themes.json"
  touch -t 200001010000 "$config/preferences.json"
  backup_succeeds
  cmp -s "$config/preferences.json" "$fixture/prev-prefs.json" || fail "repeat backup changed preferences.json"
  cmp -s "$config/custom-themes.json" "$fixture/prev-themes.json" || fail "repeat backup changed custom-themes.json"

  rm "$lua_dir/extra.lua" "$shortcuts_file"
  backup_succeeds
  assert_absent "$config/lua/extra.lua"
  assert_absent "$config/shortcuts.json"
}

preserves_snapshot_when_rex_is_absent() {
  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "client.sidebar.toggle")'
  write_sample_plist "$prefs_plist"
  backup_succeeds
  cp "$config/lua/init.lua" "$fixture/prev-init.lua"
  cp "$config/preferences.json" "$fixture/prev-prefs.json"

  rm -rf "$lua_dir" "$app_support" "$prefs_plist"
  backup_succeeds
  cmp -s "$config/lua/init.lua" "$fixture/prev-init.lua" || fail "absent Rex wiped init.lua snapshot"
  cmp -s "$config/preferences.json" "$fixture/prev-prefs.json" || fail "absent Rex wiped preferences snapshot"
}

restore_is_additive_merges_preferences_and_backs_up_existing() {
  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "client.sidebar.toggle")'
  put_file "$lua_dir/lib/keys.lua" 'return { toggle = "cmd+s" }'
  put_file "$shortcuts_file" '{"version":1,"layer":{"name":"settings","bindings":[{"action":"client.quick_terminal.toggle","keys":["ctrl+`"],"source":"settings"}]}}'
  write_sample_plist "$prefs_plist"
  backup_succeeds

  local restore_home="$fixture/restore-home"
  local r_lua="$restore_home/.config/rex"
  local r_support="$restore_home/Library/Application Support/com.superlogical.rex"
  local r_plist="$restore_home/Library/Preferences/com.superlogical.rex.plist"

  put_file "$r_lua/init.lua" '-- previous init'
  put_file "$r_lua/ssh_config" 'Host local-only'
  put_file "$r_lua/terminfo-hosts" 'keep-me'
  put_file "$r_support/Shortcuts/shortcuts.json" '{"version":1,"old":true}'
  put_file "$r_support/RexServer/marker" 'keep-server-binary'

  mkdir -p "$(dirname "$r_plist")"
  python3 - "$r_plist" <<'PY'
import plistlib, sys
existing = {
    "Workspace.terminalFontPointSize": 12.0,
    "SUAutomaticallyUpdate": True,
    "Onboarding.firstRun": "done",
    "NSWindow Frame Workspace": "0 0 800 600",
    "RexSync.servers": b'{"formatVersion":1,"records":[{"id":"keep"}]}',
}
with open(sys.argv[1], "wb") as f:
    plistlib.dump(existing, f, fmt=plistlib.FMT_BINARY)
PY

  install_succeeds "$restore_home"

  cmp -s "$config/lua/init.lua" "$r_lua/init.lua" || fail "init.lua not restored"
  cmp -s "$config/lua/lib/keys.lua" "$r_lua/lib/keys.lua" || fail "lib/keys.lua not restored"
  assert_file "$r_lua/ssh_config"
  assert_file "$r_lua/terminfo-hosts"
  cmp -s "$config/shortcuts.json" "$r_support/Shortcuts/shortcuts.json" || fail "shortcuts.json not restored"
  assert_file "$r_support/RexServer/marker"

  python3 - "$r_plist" <<'PY'
import json, plistlib, sys
with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)

assert data["Workspace.terminalFontName"] == "Geist Mono"
assert data["Workspace.terminalFontPointSize"] == 16.0 and type(data["Workspace.terminalFontPointSize"]) is float
assert data["Workspace.tabIconCount"] == 3 and type(data["Workspace.tabIconCount"]) is int
assert data["Workspace.sidebarCollapsed"] is False and type(data["Workspace.sidebarCollapsed"]) is bool
assert data["rex.agents.names-sessions"] is True
assert data["rex.server.web-client-origin-patterns"] == ["https://rex.superlogical.com"]

raw_themes = data["Workspace.customThemes"]
assert isinstance(raw_themes, bytes), f"expected bytes, got {type(raw_themes)}"
themes = json.loads(raw_themes.decode("utf-8"))
assert len(themes) == 1 and themes[0]["id"] == "custom-vesper" and themes[0]["name"] == "Vesper"

# Non-managed keys must survive restore untouched.
assert data["SUAutomaticallyUpdate"] is True
assert data["Onboarding.firstRun"] == "done"
assert data["NSWindow Frame Workspace"] == "0 0 800 600"
assert data["RexSync.servers"] == b'{"formatVersion":1,"records":[{"id":"keep"}]}'
PY

  # Pre-restore backups of replaced files and plist must exist.
  local backup_dir
  backup_dir="$(find "$r_support/.dotfiles-restore-backups" -maxdepth 1 -mindepth 1 -type d | head -n 1)"
  [[ -n "$backup_dir" ]] || fail "expected pre-restore backup directory"
  assert_file "$backup_dir/lua/init.lua"
  assert_file "$backup_dir/shortcuts.json"
  assert_file "$backup_dir/com.superlogical.rex.plist"
  grep -Fq -- '-- previous init' "$backup_dir/lua/init.lua" || fail "backed up init.lua has wrong content"

  # Second restore is idempotent and does not create a second backup directory.
  install_succeeds "$restore_home"
  local backup_count
  backup_count="$(find "$r_support/.dotfiles-restore-backups" -maxdepth 1 -mindepth 1 -type d | wc -l | tr -d ' ')"
  [[ "$backup_count" == "1" ]] || fail "expected 1 backup dir after idempotent second install, got $backup_count"
}

restore_into_fresh_home_creates_files_without_backup_dir() {
  put_file "$lua_dir/init.lua" 'rex.bind("cmd+s", "client.sidebar.toggle")'
  put_file "$shortcuts_file" '{"version":1}'
  write_sample_plist "$prefs_plist"
  backup_succeeds

  local fresh_home="$fixture/fresh-home"
  mkdir -p "$fresh_home"
  install_succeeds "$fresh_home"

  cmp -s "$config/lua/init.lua" "$fresh_home/.config/rex/init.lua" || fail "fresh init.lua not restored"
  cmp -s "$config/shortcuts.json" "$fresh_home/Library/Application Support/com.superlogical.rex/Shortcuts/shortcuts.json" || fail "fresh shortcuts.json not restored"
  assert_file "$fresh_home/Library/Preferences/com.superlogical.rex.plist"
  assert_absent "$fresh_home/Library/Application Support/com.superlogical.rex/.dotfiles-restore-backups"
}

master_backup_and_install_reach_rex() {
  grep -Fq '"$DOTFILES_DIR/apps/terminal/rex/backup.sh"' "$REPO_ROOT/backup.sh" \
    || fail "master backup.sh does not invoke apps/terminal/rex/backup.sh"
  grep -Fq '"$DOTFILES_DIR/apps/terminal/install.sh"' "$REPO_ROOT/install.sh" \
    || fail "master install.sh does not invoke apps/terminal/install.sh"
  grep -Fq '"$SCRIPT_DIR/rex/install.sh"' "$REPO_ROOT/apps/terminal/install.sh" \
    || fail "apps/terminal/install.sh does not invoke rex/install.sh"
}

rex_config_override=""
tests=(
  captures_lua_shortcuts_and_filtered_preferences
  supports_rex_config_override
  preserves_snapshot_on_invalid_shortcuts_json
  preserves_snapshot_on_corrupt_plist_and_custom_themes
  refuses_known_secrets_in_config
  refuses_symlinks_in_lua_and_shortcuts
  preserves_snapshot_without_python
  repeat_backup_is_stable_and_propagates_deletions
  preserves_snapshot_when_rex_is_absent
  restore_is_additive_merges_preferences_and_backs_up_existing
  restore_into_fresh_home_creates_files_without_backup_dir
  master_backup_and_install_reach_rex
)

for test in "${tests[@]}"; do
  new_fixture "$test"
  "$test"
  printf 'PASS: %s\n' "$test"
done
printf 'PASS: all %d Rex backup and restore tests\n' "${#tests[@]}"
