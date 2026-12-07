# Rex

Manages reusable configuration for [Rex](https://rex.superlogical.com) (`com.superlogical.rex`) under `config/`.
The app itself installs through `cask "rex-app"` in `apps/Brewfile`, and agent skills/hooks installed by `rex skill setup` are backed up by the existing `apps/ai-tools/agents/` and `apps/ai-tools/claude/` modules.

## Backup

```bash
./backup.sh
./test-rex-backup.sh
```

`backup.sh` runs `sync-config.py` into a temporary staging directory and only updates `config/` after every source passes validation.

Captured when present:

- Lua scripts under `${XDG_CONFIG_HOME:-$HOME/.config}/rex/` (or the file pointed to by `REX_CONFIG`), stored in `config/lua/`.
- UI-managed keybindings from `~/Library/Application Support/com.superlogical.rex/Shortcuts/shortcuts.json`, stored in `config/shortcuts.json`.
- Durable user preferences from `~/Library/Preferences/com.superlogical.rex.plist` (`Workspace.*` settings and an explicit allowlist of portable `rex.*` settings), stored in `config/preferences.json`.
- Custom themes from `Workspace.customThemes` in that plist, decoded from JSON bytes into `config/custom-themes.json`.

Excluded:

- Server runtime, sockets, session snapshots, host IDs, and Tailscale node keys (`~/Library/Application Support/rex/`).
- Downloaded server binaries (`~/Library/Application Support/com.superlogical.rex/RexServer/`).
- Caches (`~/Library/Caches/com.superlogical.rex/`).
- Non-Lua files in `~/.config/rex/` such as `ssh_config`, `terminfo-hosts`, and `.env` files.
- Cocoa (`NS*`), Sparkle (`SU*`), onboarding, QuickTerminal frame/session state, `RexSync.servers`, `Workspace.programActivitySeen`, host/window/session IDs, and machine-local `rex.*` keys (`rex.client.label`, `rex.hosts.remote`, cached routes, Tailnet hostnames/tags/control URLs).

Backup fails closed if `python3` is missing, any Lua or JSON or plist input is invalid, a symlink appears in the captured paths, or a recognizable credential token is found. On failure, the previous `config/` snapshot stays untouched. If none of the Rex config paths exist on the machine, backup skips cleanly without removing an existing snapshot.

## Restore

```bash
./install.sh
```

Restore is additive and keeps local files such as `ssh_config`, `terminfo-hosts`, and `RexServer/` intact.
Preferences and custom themes merge into `~/Library/Preferences/com.superlogical.rex.plist` without dropping existing non-managed keys, then refresh `cfprefsd` via `defaults import` on macOS.
Any file or plist replaced during restore is backed up first under `~/Library/Application Support/com.superlogical.rex/.dotfiles-restore-backups/`.

After restore:

- Quit and reopen Rex if it was already running so restored preferences take effect.
- Sign into Tailnet and re-add remote hosts if you use remote sessions.
