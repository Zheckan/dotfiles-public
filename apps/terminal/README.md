# Terminal

Manages terminal emulator configurations for [Ghostty](https://ghostty.org) and [Rex](https://rex.superlogical.com).

## Modules

- `ghostty/`: copies `~/Library/Application Support/com.mitchellh.ghostty/config`.
- `rex/`: backs up Lua config (`~/.config/rex/*.lua` or `REX_CONFIG`), UI shortcuts (`~/Library/Application Support/com.superlogical.rex/Shortcuts/shortcuts.json`), filtered durable preferences, and custom themes from `com.superlogical.rex.plist`. See `rex/README.md` for details.

## Install

```bash
./install.sh
```

Runs both `ghostty/install.sh` and `rex/install.sh`.

## Backup

```bash
./ghostty/backup.sh
./rex/backup.sh
```

Master `backup.sh` invokes both leaf scripts directly.
