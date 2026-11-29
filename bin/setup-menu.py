#!/usr/bin/env python3
"""Manage Plugin Sync's opt-in Super+Space menu entry.

The Omarchy menu is JSONC and user-owned. This script edits only the block
between its two marker comments, keeps every other entry and comment intact,
validates the result, and writes atomically with a backup.
"""

from __future__ import annotations

import json
import os
import re
import sys
import tempfile
from pathlib import Path

MENU = Path.home() / ".config" / "omarchy" / "extensions" / "omarchy-menu.jsonc"
START = "  // plugin-sync-menu-start\n"
END = "  // plugin-sync-menu-end\n"
BLOCK = re.compile(re.escape(START) + r".*?" + re.escape(END), re.S)
ENTRY = {
    "icon": "󰏖",
    "label": "Plugin Sync",
    "description": "Export and import your third-party plugins",
    "aliases": ["plugin sync", "pluginsync", "sync plugins"],
    "action": "omarchy-shell shell toggle jinzoro.plugin-sync",
}
COMMENT = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*')


def strip_comments(raw):
    return COMMENT.sub(lambda match: "" if match.group().startswith("//") else match.group(), raw)


def loads_jsonc(raw):
    """Parse JSONC with trailing commas, without touching commas inside strings."""
    cleaned = strip_comments(raw)
    result = []
    in_string = False
    escaped = False
    index = 0
    while index < len(cleaned):
        char = cleaned[index]
        if in_string:
            result.append(char)
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == '"':
                in_string = False
            index += 1
            continue
        if char == '"':
            in_string = True
            result.append(char)
            index += 1
            continue
        if char == ",":
            lookahead = index + 1
            while lookahead < len(cleaned) and cleaned[lookahead].isspace():
                lookahead += 1
            if lookahead < len(cleaned) and cleaned[lookahead] in "}]":
                index += 1
                continue
        result.append(char)
        index += 1
    return json.loads("".join(result))


def render(raw, enabled):
    base = BLOCK.sub("", raw)
    if not enabled:
        return base
    block = START + '  "jinzoro.plugin-sync": ' + json.dumps(ENTRY, ensure_ascii=False) + "\n" + END
    close = base.rfind("}")
    if close < 0:
        raise ValueError("The Omarchy menu file has no closing brace.")
    prefix = base[:close].rstrip()
    clean = strip_comments(prefix).rstrip()
    if clean and clean[-1] not in "{,":
        if prefix.splitlines()[-1].lstrip().startswith("//"):
            prefix += "\n"
        prefix += ","
    return prefix + "\n" + block + base[close:]


def main(argv):
    if len(argv) != 2 or argv[1] not in ("enable", "disable", "status"):
        print("usage: setup-menu.py enable|disable|status", file=sys.stderr)
        return 2
    action = argv[1]
    try:
        raw = MENU.read_text(encoding="utf-8") if MENU.exists() else "{\n}\n"
        has_block = bool(BLOCK.search(raw))
        if action == "status":
            print(json.dumps({"enabled": has_block}))
            return 0
        result = render(raw, action == "enable")
        loads_jsonc(result)
        if result == raw:
            print(json.dumps({"enabled": has_block}))
            return 0
        MENU.parent.mkdir(parents=True, exist_ok=True)
        mode = MENU.stat().st_mode if MENU.exists() else 0o600
        backup = MENU.with_suffix(MENU.suffix + ".bak.plugin-sync")
        if MENU.exists():
            backup.write_text(raw, encoding="utf-8")
        fd, temporary = tempfile.mkstemp(prefix=".plugin-sync-menu-", dir=str(MENU.parent))
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                os.fchmod(handle.fileno(), mode & 0o777)
                handle.write(result)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, MENU)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
        print(json.dumps({"enabled": action == "enable"}))
        return 0
    except (OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
