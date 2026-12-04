#!/usr/bin/env python3
"""Stage filtered Rex configuration for backup and restore it additively."""
from __future__ import annotations

import argparse
import datetime
import json
import math
import os
from pathlib import Path
import plistlib
import pwd
import re
import shutil
import subprocess
import sys
import tempfile

EXCLUDED_LUA_ENTRIES = frozenset({
    ".DS_Store",
    ".git",
    "node_modules",
    "__pycache__",
    ".venv",
    "venv",
    "ssh_config",
    "terminfo-hosts",
})

# Durable rex.* preferences safe to carry across machines.
# All other rex.* keys (host labels, remote SSH hosts, cached socket routes,
# Tailnet control URLs/hostnames/tags, downloaded versions, sync state) are
# excluded by default.
REX_ALLOWED_KEYS = frozenset({
    "rex.agents.names-sessions",
    "rex.client.remoteControl",
    "rex.developer-mode-enabled",
    "rex.fullScreenTabBar",
    "rex.fullScreenToolbar",
    "rex.server.automatic-restart-enabled",
    "rex.server.block-plugin-reload-enabled",
    "rex.server.run-mode",
    "rex.server.tailnet-allow-tailnet-members",
    "rex.server.tailnet-enabled",
    "rex.server.version-channel",
    "rex.server.web-client-origin-patterns",
    "rex.tailscale.opacity",
})

# Volatile, runtime, or host-specific Workspace.* keys excluded from preferences.json.
WORKSPACE_EXCLUDED_KEYS = frozenset({
    "Workspace.customThemes",
    "Workspace.activityGroupingResetToPriority",
    "Workspace.hasDismissedRaisedTextContrastNotice",
    "Workspace.lastFocusedSession",
    "Workspace.mutedTabs",
    "Workspace.openWindows",
    "Workspace.programActivitySeen",
    "Workspace.quickTerminalHostID",
    "Workspace.sessionOrder",
    "Workspace.sidebarHostFilter",
    "Workspace.sidebarShownHostIDs",
    "Workspace.unreadMarks",
})

KNOWN_SECRET = re.compile(
    rb"(?:sk-(?:ant-|proj-|live-|test-)?|ctx7sk-|gh[pousr]_|github_pat_|xox[baprs]-)[A-Za-z0-9_-]{20,}"
    rb"|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----"
)


class SafeSyncError(Exception):
    """Error with a message guaranteed free of live config values."""


def check_no_known_secrets(contents: bytes, label: str) -> None:
    if KNOWN_SECRET.search(contents):
        raise SafeSyncError(f"possible credential detected in {label}")


def is_json_compatible(value: object) -> bool:
    if value is None or isinstance(value, (bool, int, str)):
        return True
    if isinstance(value, float):
        return math.isfinite(value)
    if isinstance(value, (bytes, bytearray, datetime.datetime)):
        return False
    if isinstance(value, list):
        return all(is_json_compatible(item) for item in value)
    if isinstance(value, dict):
        return all(isinstance(k, str) and is_json_compatible(v) for k, v in value.items())
    return False


def is_durable_preference(key: str, value: object) -> bool:
    if key in REX_ALLOWED_KEYS:
        return is_json_compatible(value)
    if key.startswith("Workspace."):
        if key in WORKSPACE_EXCLUDED_KEYS:
            return False
        if key.endswith("DidChange") or key.endswith(".didChange"):
            return False
        return is_json_compatible(value)
    return False


def strict_equal(left: object, right: object) -> bool:
    if type(left) is not type(right):
        return False
    if isinstance(left, list):
        return len(left) == len(right) and all(strict_equal(a, b) for a, b in zip(left, right))
    if isinstance(left, dict):
        return left.keys() == right.keys() and all(strict_equal(left[k], right[k]) for k in left)
    return left == right


def atomic_write_bytes(target: Path, data: bytes, mode: int | None = None) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=target.parent, prefix=f".{target.name}.tmp.")
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
        if mode is not None:
            os.chmod(tmp_path, mode)
        os.replace(tmp_path, target)
    except BaseException:
        tmp_path.unlink(missing_ok=True)
        raise


def stage_lua_dir(source_dir: Path, dest_dir: Path, root: Path) -> None:
    for child in sorted(source_dir.iterdir()):
        name = child.name
        if name in EXCLUDED_LUA_ENTRIES or name == ".env" or name.startswith(".env."):
            continue
        rel = child.relative_to(root).as_posix()
        if child.is_symlink():
            raise SafeSyncError(f"symlink requires manual review: lua/{rel}")
        if child.is_dir():
            stage_lua_dir(child, dest_dir / name, root)
        elif child.is_file():
            if child.suffix != ".lua":
                continue
            contents = child.read_bytes()
            check_no_known_secrets(contents, f"lua/{rel}")
            target = dest_dir / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(contents)
            shutil.copymode(child, target)


def stage_backup(
    staging_dir: Path,
    rex_config: Path | None,
    lua_dir: Path,
    shortcuts_file: Path,
    prefs_plist: Path,
) -> None:
    # 1. Lua configuration
    if rex_config is not None:
        if rex_config.is_symlink():
            raise SafeSyncError("symlink requires manual review: REX_CONFIG")
        if rex_config.exists():
            if not rex_config.is_file():
                raise SafeSyncError("REX_CONFIG is not a regular file")
            contents = rex_config.read_bytes()
            check_no_known_secrets(contents, "lua/init.lua")
            target = staging_dir / "lua" / "init.lua"
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(contents)
            shutil.copymode(rex_config, target)
    else:
        if lua_dir.is_symlink():
            raise SafeSyncError("symlink requires manual review: lua config directory")
        if lua_dir.exists():
            if not lua_dir.is_dir():
                raise SafeSyncError("lua config path is not a directory")
            stage_lua_dir(lua_dir, staging_dir / "lua", lua_dir)

    # 2. UI-managed shortcuts.json
    if shortcuts_file.parent.is_symlink() or shortcuts_file.is_symlink():
        raise SafeSyncError("symlink requires manual review: shortcuts.json")
    if shortcuts_file.exists():
        if not shortcuts_file.is_file():
            raise SafeSyncError("shortcuts.json is not a regular file")
        try:
            shortcuts_data = json.loads(shortcuts_file.read_text(encoding="utf-8-sig"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise SafeSyncError("shortcuts.json is not valid JSON") from exc
        if not isinstance(shortcuts_data, dict):
            raise SafeSyncError("shortcuts.json root must be a JSON object")
        encoded = (json.dumps(shortcuts_data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")
        check_no_known_secrets(encoded, "shortcuts.json")
        (staging_dir / "shortcuts.json").write_bytes(encoded)

    # 3. Filtered UserDefaults preferences and custom themes
    if prefs_plist.is_symlink():
        raise SafeSyncError("symlink requires manual review: preferences plist")
    if prefs_plist.exists():
        if not prefs_plist.is_file():
            raise SafeSyncError("preferences plist is not a regular file")
        try:
            plist_data = plistlib.loads(prefs_plist.read_bytes())
        except Exception as exc:
            raise SafeSyncError("preferences plist could not be parsed") from exc
        if not isinstance(plist_data, dict):
            raise SafeSyncError("preferences plist root must be a dictionary")

        if "Workspace.customThemes" in plist_data:
            raw_themes = plist_data["Workspace.customThemes"]
            if isinstance(raw_themes, bytes):
                try:
                    themes_text = raw_themes.decode("utf-8")
                except UnicodeDecodeError as exc:
                    raise SafeSyncError("Workspace.customThemes is not valid UTF-8") from exc
            elif isinstance(raw_themes, str):
                themes_text = raw_themes
            else:
                raise SafeSyncError("Workspace.customThemes has unexpected type")
            try:
                themes_data = json.loads(themes_text)
            except json.JSONDecodeError as exc:
                raise SafeSyncError("Workspace.customThemes is not valid JSON") from exc
            if not isinstance(themes_data, list):
                raise SafeSyncError("Workspace.customThemes must be a JSON array")
            themes_encoded = (
                json.dumps(themes_data, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
            ).encode("utf-8")
            check_no_known_secrets(themes_encoded, "custom-themes.json")
            (staging_dir / "custom-themes.json").write_bytes(themes_encoded)

        filtered_prefs = {
            key: value
            for key, value in sorted(plist_data.items())
            if is_durable_preference(key, value)
        }
        if filtered_prefs:
            prefs_encoded = (
                json.dumps(filtered_prefs, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
            ).encode("utf-8")
            check_no_known_secrets(prefs_encoded, "preferences.json")
            (staging_dir / "preferences.json").write_bytes(prefs_encoded)


class LazyBackupDir:
    def __init__(self, backup_root: Path) -> None:
        self._backup_root = backup_root
        self._path: Path | None = None

    @property
    def path(self) -> Path | None:
        return self._path

    def save(self, source: Path, relative_dest: Path) -> None:
        if self._path is None:
            self._backup_root.mkdir(parents=True, exist_ok=True)
            self._path = Path(tempfile.mkdtemp(dir=self._backup_root, prefix="restore."))
        dest = self._path / relative_dest
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, dest)


def should_sync_cfprefsd(prefs_plist: Path, explicit_plist_override: bool) -> bool:
    if sys.platform != "darwin" or explicit_plist_override:
        return False
    real_home = Path(pwd.getpwuid(os.getuid()).pw_dir).resolve()
    live_plist = (real_home / "Library" / "Preferences" / "com.superlogical.rex.plist").resolve()
    return prefs_plist.resolve() == live_plist


def restore_snapshot(
    snapshot_dir: Path,
    rex_config: Path | None,
    lua_dir: Path,
    shortcuts_file: Path,
    prefs_plist: Path,
    backup_root: Path,
    explicit_plist_override: bool,
) -> None:
    if not snapshot_dir.is_dir():
        raise SafeSyncError("snapshot directory does not exist")

    backups = LazyBackupDir(backup_root)

    # 1. Additive Lua restore
    lua_snapshot = snapshot_dir / "lua"
    if lua_snapshot.is_dir():
        if rex_config is not None:
            init_src = lua_snapshot / "init.lua"
            if init_src.is_file():
                desired = init_src.read_bytes()
                if not rex_config.exists() or rex_config.read_bytes() != desired:
                    if rex_config.exists():
                        backups.save(rex_config, Path("lua/init.lua"))
                    atomic_write_bytes(rex_config, desired, mode=init_src.stat().st_mode & 0o777)
        else:
            for src in sorted(lua_snapshot.rglob("*")):
                if not src.is_file():
                    continue
                rel = src.relative_to(lua_snapshot)
                target = lua_dir / rel
                desired = src.read_bytes()
                if target.exists() and target.read_bytes() == desired:
                    continue
                if target.exists():
                    backups.save(target, Path("lua") / rel)
                atomic_write_bytes(target, desired, mode=src.stat().st_mode & 0o777)

    # 2. Shortcuts restore
    shortcuts_src = snapshot_dir / "shortcuts.json"
    if shortcuts_src.is_file():
        desired = shortcuts_src.read_bytes()
        try:
            parsed = json.loads(desired.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise SafeSyncError("snapshot shortcuts.json is not valid JSON") from exc
        if not isinstance(parsed, dict):
            raise SafeSyncError("snapshot shortcuts.json root must be a JSON object")
        if not shortcuts_file.exists() or shortcuts_file.read_bytes() != desired:
            if shortcuts_file.exists():
                backups.save(shortcuts_file, Path("shortcuts.json"))
            atomic_write_bytes(shortcuts_file, desired, mode=0o644)

    # 3. Preferences + customThemes merge into com.superlogical.rex.plist
    prefs_src = snapshot_dir / "preferences.json"
    themes_src = snapshot_dir / "custom-themes.json"

    desired_prefs: dict[str, object] | None = None
    desired_themes: list[object] | None = None

    if prefs_src.is_file():
        try:
            parsed_prefs = json.loads(prefs_src.read_text(encoding="utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise SafeSyncError("snapshot preferences.json is not valid JSON") from exc
        if not isinstance(parsed_prefs, dict):
            raise SafeSyncError("snapshot preferences.json root must be a JSON object")
        desired_prefs = parsed_prefs

    if themes_src.is_file():
        try:
            parsed_themes = json.loads(themes_src.read_text(encoding="utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise SafeSyncError("snapshot custom-themes.json is not valid JSON") from exc
        if not isinstance(parsed_themes, list):
            raise SafeSyncError("snapshot custom-themes.json root must be a JSON array")
        desired_themes = parsed_themes

    if desired_prefs is not None or desired_themes is not None:
        if prefs_plist.is_symlink():
            raise SafeSyncError("symlink requires manual review: preferences plist")
        if prefs_plist.exists():
            try:
                merged = plistlib.loads(prefs_plist.read_bytes())
            except Exception as exc:
                raise SafeSyncError("existing preferences plist could not be parsed") from exc
            if not isinstance(merged, dict):
                raise SafeSyncError("existing preferences plist root must be a dictionary")
            existing_mode = prefs_plist.stat().st_mode & 0o777
        else:
            merged = {}
            existing_mode = 0o600

        plist_changed = not prefs_plist.exists()

        if desired_prefs is not None:
            for key, value in desired_prefs.items():
                if key not in merged or not strict_equal(merged[key], value):
                    merged[key] = value
                    plist_changed = True

        if desired_themes is not None:
            themes_match = False
            existing_raw = merged.get("Workspace.customThemes")
            if isinstance(existing_raw, bytes):
                try:
                    existing_parsed = json.loads(existing_raw.decode("utf-8"))
                    themes_match = strict_equal(existing_parsed, desired_themes)
                except (UnicodeDecodeError, json.JSONDecodeError):
                    themes_match = False
            if not themes_match:
                merged["Workspace.customThemes"] = json.dumps(
                    desired_themes,
                    separators=(",", ":"),
                    sort_keys=True,
                    ensure_ascii=False,
                ).encode("utf-8")
                plist_changed = True

        if plist_changed:
            if prefs_plist.exists():
                backups.save(prefs_plist, Path(prefs_plist.name))
            atomic_write_bytes(prefs_plist, plistlib.dumps(merged, fmt=plistlib.FMT_BINARY), mode=existing_mode)
            if should_sync_cfprefsd(prefs_plist, explicit_plist_override) and shutil.which("defaults"):
                subprocess.run(
                    ["defaults", "import", "com.superlogical.rex", str(prefs_plist)],
                    check=True,
                )

    if backups.path is not None:
        print(f"BACKUP_DIR={backups.path}")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Stage or restore Rex configuration.")
    subparsers = parser.add_subparsers(dest="command", required=True)

    stage = subparsers.add_parser("stage")
    stage.add_argument("--staging-dir", required=True, type=Path)
    stage.add_argument("--rex-config", default="")
    stage.add_argument("--lua-dir", required=True, type=Path)
    stage.add_argument("--shortcuts-file", required=True, type=Path)
    stage.add_argument("--prefs-plist", required=True, type=Path)

    restore = subparsers.add_parser("restore")
    restore.add_argument("--snapshot-dir", required=True, type=Path)
    restore.add_argument("--rex-config", default="")
    restore.add_argument("--lua-dir", required=True, type=Path)
    restore.add_argument("--shortcuts-file", required=True, type=Path)
    restore.add_argument("--prefs-plist", required=True, type=Path)
    restore.add_argument("--backup-root", required=True, type=Path)
    restore.add_argument("--explicit-plist-override", action="store_true")

    return parser


def main(argv: list[str]) -> int:
    args = build_parser().parse_args(argv)
    rex_config = Path(args.rex_config).expanduser() if args.rex_config else None

    if args.command == "stage":
        stage_backup(
            staging_dir=args.staging_dir,
            rex_config=rex_config,
            lua_dir=args.lua_dir,
            shortcuts_file=args.shortcuts_file,
            prefs_plist=args.prefs_plist,
        )
    elif args.command == "restore":
        restore_snapshot(
            snapshot_dir=args.snapshot_dir,
            rex_config=rex_config,
            lua_dir=args.lua_dir,
            shortcuts_file=args.shortcuts_file,
            prefs_plist=args.prefs_plist,
            backup_root=args.backup_root,
            explicit_plist_override=args.explicit_plist_override,
        )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv[1:]))
    except SafeSyncError as error:
        print(f"Rex config sync failed: {error}", file=sys.stderr)
        raise SystemExit(1)
    except (OSError, ValueError, TypeError, subprocess.CalledProcessError) as error:
        print(
            f"Rex config sync failed ({type(error).__name__}); check Rex config files, JSON, plist, and symlinks.",
            file=sys.stderr,
        )
        raise SystemExit(1)
