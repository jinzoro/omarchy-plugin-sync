#!/usr/bin/env python3
"""Plugin Sync backend.

Everything that touches disk, git, the Omarchy CLI, or the clipboard lives
here. The QML panel only starts this script with an argument array and reads
one JSON object (or one JSON line per event) back from stdout.

No network calls of our own: the only clone is `omarchy plugin add`, which is
the official, validated installer. Export files carry https git URLs only,
never credentials, SSH agents, tokens, or local paths.

Commands:
  list                         installed third-party plugins
  export [--out PATH] [--include-layout] [--text]
  preview (--file PATH | --text JSON)
  import (--file PATH | --text JSON) [--dry-run] [--pin] [--restore-layout]
  browse [PATH]                bounded home-directory file picker
  copy --text TEXT             write text to the Wayland clipboard
  paste                        read bounded text from the clipboard
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlsplit

PLUGIN_ID = "jinzoro.plugin-sync"
FORMAT = "omarchy-plugin-sync"
SCHEMA_VERSION = 1
MAX_FILE_BYTES = 2 * 1024 * 1024
MAX_PLUGINS = 300
MAX_STR = 512
MAX_ARG_TEXT = 256 * 1024
SECTIONS = ("left", "centerBegin", "center", "centerEnd", "tray", "right")
ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")


class SyncError(Exception):
    """A user-facing error, safe to print in the panel."""


def emit(obj):
    print(json.dumps(obj, ensure_ascii=False, separators=(",", ":")), flush=True)


def text(value, limit=MAX_STR):
    """Bound and flatten untrusted text before it reaches QML."""
    return " ".join(str(value if value is not None else "").split())[:limit]


def run(argv, *, timeout=30, check=True, input_text=None):
    try:
        proc = subprocess.run(
            [str(a) for a in argv],
            input=input_text,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=timeout,
            check=False,
        )
    except FileNotFoundError:
        raise SyncError("required command is missing: " + str(argv[0]))
    except subprocess.TimeoutExpired:
        raise SyncError("command timed out: " + text(argv[0]))
    if check and proc.returncode != 0:
        lines = [line for line in (proc.stderr or proc.stdout or "").splitlines() if line.strip()]
        raise SyncError(text(lines[-1] if lines else "command failed: " + str(argv[0])))
    return proc


def run_json(argv, *, timeout=30):
    proc = run(argv, timeout=timeout)
    try:
        value = json.loads(proc.stdout)
    except (ValueError, TypeError):
        raise SyncError("could not read JSON from " + str(argv[0]))
    return value


def home():
    return Path(os.path.expanduser("~")).resolve()


def plugins_dir():
    return home() / ".config" / "omarchy" / "plugins"


def shell_config():
    """Effective shell.json via the shell IPC, with a file fallback."""
    try:
        value = run_json(["omarchy-shell", "shell", "listShellConfig"], timeout=10)
        if isinstance(value, dict):
            return value
    except SyncError:
        pass
    path = home() / ".config" / "omarchy" / "shell.json"
    try:
        if path.is_file() and path.stat().st_size <= MAX_FILE_BYTES:
            with path.open("r", encoding="utf-8") as handle:
                value = json.load(handle)
            if isinstance(value, dict):
                return value
    except (OSError, ValueError):
        pass
    return {}


def read_manifest(path):
    try:
        candidate = Path(path)
        if candidate.is_symlink() or not candidate.is_file() or candidate.stat().st_size > 64 * 1024:
            return {}
        with candidate.open("r", encoding="utf-8") as handle:
            value = json.load(handle)
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError):
        return {}


def portable_url(url):
    """Only plain https URLs with no credentials or query data are portable."""
    value = str(url or "")
    if not value or len(value) > MAX_STR or any(ord(ch) < 32 for ch in value):
        return False
    try:
        parts = urlsplit(value)
    except ValueError:
        return False
    return (
        parts.scheme == "https"
        and bool(parts.netloc)
        and parts.username is None
        and parts.password is None
        and not parts.query
        and not parts.fragment
        and parts.path.count("/") >= 1
    )


def git_info(directory):
    """Return (url, commit, reason) for a plugin checkout."""
    path = Path(directory)
    if path.is_symlink():
        return "", "", "symlinked development plugin"
    if not path.is_dir():
        return "", "", "plugin folder is missing"
    if not (path / ".git").exists():
        return "", "", "no git checkout"
    remote = run(["git", "-C", str(path), "config", "--get", "remote.origin.url"], check=False, timeout=10)
    head = run(["git", "-C", str(path), "rev-parse", "HEAD"], check=False, timeout=10)
    url = text(remote.stdout.strip()) if remote.returncode == 0 else ""
    commit = text(head.stdout.strip()) if head.returncode == 0 else ""
    if not url:
        return "", "", "no git remote"
    if not COMMIT_RE.match(commit):
        return "", "", "no readable commit"
    if not portable_url(url):
        return url, commit, "remote is not a plain HTTPS URL"
    return url, commit, ""


def bar_placement(config, plugin_id):
    layout = config.get("bar", {}).get("layout", {}) if isinstance(config, dict) else {}
    if not isinstance(layout, dict):
        return None
    for section in SECTIONS:
        entries = layout.get(section)
        if not isinstance(entries, list):
            continue
        for index, entry in enumerate(entries):
            if not isinstance(entry, dict):
                continue
            if text(entry.get("id")) != plugin_id:
                continue
            settings = {k: v for k, v in entry.items() if k != "id"}
            if len(json.dumps(settings, ensure_ascii=False, default=str)) > 4096:
                settings = {}
            return {"section": section, "index": index, "settings": settings}
    return None


def discover():
    listing = run_json(["omarchy", "plugin", "list", "--json"])
    catalog = run_json(["omarchy", "plugin", "catalog"])
    if not isinstance(listing, list) or not isinstance(catalog, list):
        raise SyncError("Omarchy did not return a plugin list")
    by_id = {text(item.get("id")): item for item in catalog if isinstance(item, dict)}
    config = shell_config()
    rows = []
    for item in listing:
        if not isinstance(item, dict):
            continue
        plugin_id = text(item.get("id"))
        if item.get("firstParty") is True or plugin_id.startswith("omarchy.") or not ID_RE.match(plugin_id):
            continue
        meta = by_id.get(plugin_id, {})
        source = text(meta.get("sourceDir") or (plugins_dir() / plugin_id))
        manifest = read_manifest(meta.get("manifestPath") or (Path(source) / "manifest.json"))
        url, commit, reason = git_info(source)
        rows.append({
            "id": plugin_id,
            "name": text(manifest.get("name") or item.get("name") or plugin_id),
            "author": text(manifest.get("author") or "unknown"),
            "version": text(manifest.get("version") or (commit[:7] if commit else "unknown"), 64),
            "enabled": item.get("enabled") is True,
            "clonedFrom": text(item.get("clonedFrom") or ""),
            "gitUrl": url,
            "commit": commit,
            "portable": reason == "",
            "reason": reason,
            "bar": bar_placement(config, plugin_id),
        })
    rows.sort(key=lambda row: row["id"])
    return rows, config


def export_entries(rows, config, include_layout):
    entries = []
    for row in rows:
        if not row["portable"]:
            continue
        entry = {
            "id": row["id"],
            "name": row["name"],
            "author": row["author"],
            "version": row["version"],
            "enabled": row["enabled"],
            "gitUrl": row["gitUrl"],
            "commit": row["commit"],
        }
        if row["bar"]:
            entry["bar"] = row["bar"]
        entries.append(entry)
    payload = {
        "format": FORMAT,
        "schemaVersion": SCHEMA_VERSION,
        "generatedAt": datetime.now(timezone.utc).replace(microsecond=0).isoformat(),
        "generator": PLUGIN_ID,
        "plugins": entries,
    }
    if include_layout:
        layout = {}
        for entry in entries:
            placement = entry.get("bar")
            if not placement:
                continue
            section = placement["section"]
            layout.setdefault(section, []).append({
                "id": entry["id"],
                "index": placement["index"],
                "settings": placement.get("settings", {}),
            })
        for section in layout:
            layout[section].sort(key=lambda value: value["index"])
        payload["barLayout"] = layout
    skipped = [
        {"id": row["id"], "name": row["name"], "reason": row["reason"]}
        for row in rows
        if not row["portable"]
    ]
    return payload, skipped


def validate_payload(payload):
    """Validate an export before preview or import. Returns normalized entries."""
    if not isinstance(payload, dict):
        raise SyncError("This file is not a Plugin Sync export.")
    if payload.get("format") != FORMAT:
        raise SyncError("This file is not a Plugin Sync export.")
    if payload.get("schemaVersion") != SCHEMA_VERSION:
        raise SyncError("This export uses an unsupported version.")
    raw = payload.get("plugins")
    if not isinstance(raw, list):
        raise SyncError("The export has no plugin list.")
    if len(raw) > MAX_PLUGINS:
        raise SyncError("The export has too many plugins.")
    entries = []
    seen = set()
    for item in raw:
        if not isinstance(item, dict):
            raise SyncError("One plugin entry is not an object.")
        plugin_id = text(item.get("id"))
        if not ID_RE.match(plugin_id) or plugin_id.startswith("omarchy."):
            raise SyncError("An entry has an invalid plugin id.")
        url = text(item.get("gitUrl"), MAX_STR)
        commit = text(item.get("commit"), 64)
        if not portable_url(url):
            raise SyncError("'" + plugin_id + "' has no portable HTTPS git URL.")
        if not COMMIT_RE.match(commit):
            raise SyncError("'" + plugin_id + "' has no valid commit.")
        enabled = item.get("enabled") is True
        bar = item.get("bar")
        placement = None
        if bar is not None:
            if not isinstance(bar, dict) or bar.get("section") not in SECTIONS:
                raise SyncError("'" + plugin_id + "' has an invalid bar placement.")
            index = bar.get("index", 0)
            if not isinstance(index, int) or isinstance(index, bool) or index < 0 or index > 999:
                raise SyncError("'" + plugin_id + "' has an invalid bar index.")
            placement = {"section": bar["section"], "index": index}
        duplicate = plugin_id in seen
        seen.add(plugin_id)
        entries.append({
            "id": plugin_id,
            "name": text(item.get("name") or plugin_id),
            "author": text(item.get("author") or "unknown"),
            "version": text(item.get("version") or commit[:7], 64),
            "enabled": enabled,
            "gitUrl": url,
            "commit": commit,
            "bar": placement,
            "duplicate": duplicate,
        })
    return entries


def preview_entries(entries, installed_ids):
    preview = []
    for entry in entries:
        if entry["duplicate"]:
            action, reason = "conflict", "Duplicate id in this export"
        elif entry["id"] in installed_ids:
            action, reason = "skip", "Already installed"
        else:
            action, reason = "install", "" if entry["enabled"] else "Will install but keep it disabled"
        row = dict(entry)
        row["action"] = action
        row["reason"] = reason
        preview.append(row)
    summary = {
        "install": sum(1 for row in preview if row["action"] == "install"),
        "skip": sum(1 for row in preview if row["action"] == "skip"),
        "conflict": sum(1 for row in preview if row["action"] == "conflict"),
    }
    return preview, summary


def load_payload(args):
    if getattr(args, "text", None) is not None:
        raw = args.text
        if len(raw) > MAX_ARG_TEXT:
            raise SyncError("The pasted text is too large.")
    elif getattr(args, "file", None):
        path = Path(args.file).expanduser()
        if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_FILE_BYTES:
            raise SyncError("Choose a regular plugins.json file under 2 MiB.")
        with path.open("r", encoding="utf-8") as handle:
            raw = handle.read(MAX_FILE_BYTES + 1)
        if len(raw) > MAX_FILE_BYTES:
            raise SyncError("That file is too large.")
    else:
        raise SyncError("Choose a plugins.json file or paste the export text.")
    try:
        return json.loads(raw)
    except ValueError:
        raise SyncError("That file is not valid JSON.")


def installed_ids():
    listing = run_json(["omarchy", "plugin", "list", "--json"])
    if not isinstance(listing, list):
        raise SyncError("Omarchy did not return a plugin list")
    return {text(item.get("id")) for item in listing if isinstance(item, dict)}


def write_export(payload, destination):
    path = Path(destination).expanduser()
    if path.exists() and (path.is_symlink() or not path.is_file()):
        raise SyncError("Choose a regular file for the export.")
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    body = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
    fd, temporary = tempfile.mkstemp(prefix=".plugin-sync-", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            os.fchmod(handle.fileno(), 0o600)
            handle.write(body)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    return path, len(body.encode("utf-8"))


def cmd_list(_args):
    rows, _config = discover()
    emit({
        "ok": True,
        "plugins": rows,
        "counts": {
            "total": len(rows),
            "portable": sum(1 for row in rows if row["portable"]),
            "enabled": sum(1 for row in rows if row["enabled"]),
        },
    })
    return 0


def cmd_export(args):
    rows, config = discover()
    payload, skipped = export_entries(rows, config, args.include_layout)
    if args.text:
        sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
        return 0
    path, size = write_export(payload, args.out)
    emit({
        "ok": True,
        "path": str(path),
        "bytes": size,
        "exported": len(payload["plugins"]),
        "skipped": skipped,
        "includeLayout": args.include_layout,
    })
    return 0


def cmd_preview(args):
    payload = load_payload(args)
    entries = validate_payload(payload)
    preview, summary = preview_entries(entries, installed_ids())
    warnings = []
    if isinstance(payload.get("barLayout"), dict) and payload.get("barLayout"):
        warnings.append("This export also contains bar layout positions.")
    emit({
        "ok": True,
        "preview": preview,
        "summary": summary,
        "warnings": warnings,
        "hasLayout": isinstance(payload.get("barLayout"), dict) and bool(payload.get("barLayout")),
    })
    return 0


def cmd_import(args):
    payload = load_payload(args)
    entries = validate_payload(payload)
    preview, summary = preview_entries(entries, installed_ids())
    if args.dry_run:
        emit({"ok": True, "dryRun": True, "preview": preview, "summary": summary})
        return 0

    failed = 0
    installed = 0
    for row in preview:
        if row["action"] != "install":
            emit({"event": "progress", "id": row["id"], "status": "skipped", "reason": row["reason"]})
            continue
        emit({"event": "progress", "id": row["id"], "status": "installing", "reason": ""})
        target = plugins_dir() / row["id"]

        # Build the install command (without --enable initially)
        command = ["omarchy", "plugin", "add", row["gitUrl"], "--yes"]
        result = run(command, check=False, timeout=240)
        if result.returncode != 0:
            lines = [line for line in (result.stderr or result.stdout or "").splitlines() if line.strip()]
            reason = text(lines[-1] if lines else "could not install plugin")
            failed += 1
            emit({"event": "progress", "id": row["id"], "status": "failed", "reason": reason})
            continue

        # If pinning is requested, checkout the specific commit before enabling.
        # A plugin is only enabled when the requested commit can actually be
        # verified and checked out; otherwise it stays disabled so an unpinned
        # checkout can never be activated by this import.
        pin_verified = True
        if args.pin:
            if not row["commit"]:
                pin_verified = False
            else:
                check = run(["git", "-C", str(target), "cat-file", "-e", row["commit"] + "^{commit}"],
                            check=False, timeout=20)
                if check.returncode != 0:
                    pin_verified = False
                    emit({"event": "progress", "id": row["id"], "status": "warning",
                          "reason": "Saved commit is not in this repo; using its latest commit"})
                else:
                    checkout = run(["git", "-C", str(target), "checkout", "--detach", "--quiet", row["commit"]],
                                   check=False, timeout=20)
                    if checkout.returncode == 0:
                        run(["omarchy-shell", "shell", "rescanPlugins"], check=False, timeout=20)
                        emit({"event": "progress", "id": row["id"], "status": "pinned", "reason": ""})
                    else:
                        pin_verified = False
                        emit({"event": "progress", "id": row["id"], "status": "warning",
                              "reason": "Could not check out the saved commit"})

        # Now enable the plugin if requested (after pinning, if applicable).
        # Never enable when a requested pin could not be verified.
        if row["enabled"] and pin_verified:
            enable_command = ["omarchy", "plugin", "enable", row["id"]]
            enable_result = run(enable_command, check=False, timeout=60)
            if enable_result.returncode != 0:
                lines = [line for line in (enable_result.stderr or enable_result.stdout or "").splitlines() if line.strip()]
                reason = text(lines[-1] if lines else "could not enable plugin")
                failed += 1
                emit({"event": "progress", "id": row["id"], "status": "failed", "reason": reason})
                continue

        installed += 1
        emit({"event": "progress", "id": row["id"], "status": "installed", "reason": ""})

    layout_moves = 0
    if args.restore_layout and isinstance(payload.get("barLayout"), dict):
        current = shell_config()
        enabled_ids = {row["id"] for row in preview if row["action"] == "install" and row["enabled"]}
        for section in SECTIONS:
            wanted = payload["barLayout"].get(section)
            if not isinstance(wanted, list):
                continue
            for item in wanted:
                if not isinstance(item, dict):
                    continue
                plugin_id = text(item.get("id"))
                if plugin_id not in enabled_ids:
                    continue
                index = item.get("index", 0)
                if not isinstance(index, int) or isinstance(index, bool) or index < 0:
                    continue
                existing = bar_placement(current, plugin_id)
                if existing and existing["section"] == section and existing["index"] == index:
                    continue
                move = run(["omarchy", "bar", "move", plugin_id, "--section", section,
                            "--index", str(index)], check=False, timeout=30)
                if move.returncode == 0:
                    layout_moves += 1
                else:
                    emit({"event": "progress", "id": plugin_id, "status": "warning",
                          "reason": "Could not restore its bar position"})

    emit({
        "event": "summary",
        "installed": installed,
        "skipped": summary["skip"] + summary["conflict"],
        "failed": failed,
        "layoutMoves": layout_moves,
    })
    return 0 if failed == 0 else 2


def cmd_browse(args):
    root = home()
    raw = Path(args.path).expanduser() if args.path else root
    try:
        target = raw.resolve(strict=False)
    except OSError:
        raise SyncError("That folder cannot be opened.")
    if target != root and root not in target.parents:
        raise SyncError("The picker only shows files in your home folder.")
    if target.is_file():
        target = target.parent
    if not target.is_dir():
        raise SyncError("That folder does not exist.")
    entries = []
    try:
        children = sorted(target.iterdir(), key=lambda item: (not item.is_dir(), item.name.lower()))
    except OSError:
        raise SyncError("That folder cannot be read.")
    for child in children:
        if child.name.startswith(".") or child.is_symlink():
            continue
        try:
            is_dir = child.is_dir()
        except OSError:
            continue
        entries.append({"name": text(child.name), "path": str(child), "dir": is_dir})
        if len(entries) >= 300:
            break
    emit({
        "ok": True,
        "path": str(target),
        "parent": str(target.parent) if target != root else str(root),
        "entries": entries,
    })
    return 0


def cmd_copy(args):
    value = str(args.text or "")
    if not value or len(value.encode("utf-8")) > MAX_FILE_BYTES:
        raise SyncError("There is nothing to copy, or it is too large.")
    run(["wl-copy"], input_text=value, timeout=15)
    emit({"ok": True})
    return 0


def cmd_paste(_args):
    proc = run(["wl-paste", "--no-newline"], check=False, timeout=5)
    if proc.returncode != 0:
        raise SyncError("Nothing was copied, or the clipboard is unavailable.")
    value = proc.stdout[:MAX_FILE_BYTES]
    if "\x00" in value:
        raise SyncError("The clipboard does not contain plain text.")
    sys.stdout.write(value)
    sys.stdout.flush()
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(prog="plugin-sync", add_help=True)
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("list")

    export = sub.add_parser("export")
    export.add_argument("--out", default=str(home() / "omarchy-plugins.json"))
    export.add_argument("--include-layout", action="store_true")
    export.add_argument("--text", action="store_true", help="print plugins.json to stdout instead of writing a file")

    preview = sub.add_parser("preview")
    preview.add_argument("--file")
    preview.add_argument("--text")

    importer = sub.add_parser("import")
    importer.add_argument("--file")
    importer.add_argument("--text")
    importer.add_argument("--dry-run", action="store_true")
    importer.add_argument("--pin", action="store_true")
    importer.add_argument("--restore-layout", action="store_true")

    browse = sub.add_parser("browse")
    browse.add_argument("path", nargs="?")

    copy = sub.add_parser("copy")
    copy.add_argument("--text", required=True)

    sub.add_parser("paste")

    args = parser.parse_args(argv)
    handlers = {
        "list": cmd_list,
        "export": cmd_export,
        "preview": cmd_preview,
        "import": cmd_import,
        "browse": cmd_browse,
        "copy": cmd_copy,
        "paste": cmd_paste,
    }
    try:
        return handlers[args.command](args)
    except SyncError as error:
        emit({"ok": False, "error": str(error)})
        return 1
    except KeyboardInterrupt:
        emit({"ok": False, "error": "Cancelled"})
        return 130


if __name__ == "__main__":
    sys.exit(main())
