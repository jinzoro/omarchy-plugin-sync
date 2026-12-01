"""Offline tests for the Plugin Sync helper. No network, no real plugin changes."""

import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("plugin_sync", ROOT / "bin" / "plugin-sync.py")
sync = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(sync)

COMMIT = "a" * 40
COMMIT2 = "b" * 40


def payload(entries=None, layout=None):
    value = {
        "format": sync.FORMAT,
        "schemaVersion": 1,
        "plugins": entries if entries is not None else [
            {
                "id": "dev.one", "name": "One", "author": "A", "version": "1.0.0",
                "enabled": True, "gitUrl": "https://github.com/a/one.git", "commit": COMMIT,
            }
        ],
    }
    if layout is not None:
        value["barLayout"] = layout
    return value


def result(argv, rc=0, stdout="", stderr=""):
    return subprocess.CompletedProcess(argv, rc, stdout, stderr)


class PortabilityTests(unittest.TestCase):
    def test_only_plain_https_is_portable(self):
        self.assertTrue(sync.portable_url("https://github.com/a/b.git"))
        for url in (
            "http://github.com/a/b.git",
            "ssh://git@github.com/a/b.git",
            "git@github.com:a/b.git",
            "https://user:token@github.com/a/b.git",
            "https://github.com/a/b.git?token=x",
            "ext::sh -c whoami",
            "/home/me/repo",
        ):
            self.assertFalse(sync.portable_url(url), url)

    def test_validate_rejects_unsafe_entries(self):
        for change in (
            {"format": "other"},
            {"schemaVersion": 2},
            {"plugins": [dict(payload()["plugins"][0], id="omarchy.clock")]},
            {"plugins": [dict(payload()["plugins"][0], gitUrl="ssh://git@github.com/a/b.git")]},
            {"plugins": [dict(payload()["plugins"][0], commit="nope")]},
        ):
            bad = dict(payload(), **change)
            with self.assertRaises(sync.SyncError):
                sync.validate_payload(bad)

    def test_duplicate_is_a_conflict_and_installed_is_skipped(self):
        entries = payload()["plugins"]
        entries = entries + [dict(entries[0])]
        preview, summary = sync.preview_entries(sync.validate_payload(payload(entries)), set())
        self.assertEqual([row["action"] for row in preview], ["install", "conflict"])
        self.assertEqual(summary["conflict"], 1)

        preview, summary = sync.preview_entries(sync.validate_payload(payload()), {"dev.one"})
        self.assertEqual(preview[0]["action"], "skip")
        self.assertEqual(summary["install"], 0)


class ExportTests(unittest.TestCase):
    def test_export_skips_local_plugins_and_can_include_layout(self):
        rows = [
            {
                "id": "dev.one", "name": "One", "author": "A", "version": "1",
                "enabled": True, "gitUrl": "https://github.com/a/one.git", "commit": COMMIT,
                "portable": True, "reason": "",
                "bar": {"section": "right", "index": 2, "settings": {}},
            },
            {
                "id": "local.tool", "name": "Local", "author": "Me", "version": "0",
                "enabled": True, "gitUrl": "", "commit": "",
                "portable": False, "reason": "no git checkout", "bar": None,
            },
        ]
        body, skipped = sync.export_entries(rows, {"bar": {"layout": {}}}, True)
        self.assertEqual([entry["id"] for entry in body["plugins"]], ["dev.one"])
        self.assertEqual(skipped[0]["reason"], "no git checkout")
        self.assertEqual(body["barLayout"]["right"][0]["index"], 2)
        self.assertNotIn("token", json.dumps(body))

    def test_export_text_is_valid_json(self):
        rows, _ = [], {}
        with patch.object(sync, "discover", return_value=(rows, {})), patch.object(
            sync, "write_export", return_value=(Path("/tmp/x"), 2)
        ):
            out = io.StringIO()
            with redirect_stdout(out):
                self.assertEqual(sync.cmd_export(SimpleNamespace(out="/tmp/x", include_layout=False, text=True)), 0)
        self.assertEqual(json.loads(out.getvalue())["plugins"], [])


class ImportTests(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.events = []
        self.entries = [
            dict(payload()["plugins"][0]),
            {
                "id": "dev.two", "name": "Two", "author": "B", "version": "2",
                "enabled": False, "gitUrl": "https://github.com/b/broken.git", "commit": COMMIT2,
            },
            {
                "id": "dev.three", "name": "Three", "author": "C", "version": "3",
                "enabled": True, "gitUrl": "https://github.com/c/three.git", "commit": COMMIT2,
            },
        ]

    def fake_run(self, argv, **kwargs):
        argv = [str(a) for a in argv]
        self.calls.append(argv)
        if argv[:4] == ["omarchy", "plugin", "add", "https://github.com/b/broken.git"]:
            return result(argv, 1, "", "git URL unreachable")
        return result(argv, 0, "", "")

    def import_args(self, **overrides):
        values = dict(file=None, text=json.dumps(payload(self.entries)), dry_run=False,
                      pin=False, restore_layout=False)
        values.update(overrides)
        return SimpleNamespace(**values)

    def run_import(self, installed=(), args=None, config=None):
        with patch.object(sync, "run", side_effect=self.fake_run), \
             patch.object(sync, "installed_ids", return_value=set(installed)), \
             patch.object(sync, "shell_config", return_value=config or {}), \
             patch.object(sync, "emit", side_effect=self.events.append):
            return sync.cmd_import(args or self.import_args())

    def test_failure_does_not_stop_later_plugins_and_only_enabled_are_enabled(self):
        code = self.run_import()
        self.assertEqual(code, 2)  # one failure reported
        adds = [call for call in self.calls if call[:3] == ["omarchy", "plugin", "add"]]
        enables = [call for call in self.calls if call[:3] == ["omarchy", "plugin", "enable"]]
        self.assertEqual(len(adds), 3)
        # No --enable on add anymore; enable is a separate command
        self.assertNotIn("--enable", adds[0])
        self.assertNotIn("--enable", adds[1])
        self.assertNotIn("--enable", adds[2])
        self.assertEqual(len(enables), 2)  # only enabled plugins get enable command
        summary = [event for event in self.events if event.get("event") == "summary"][0]
        self.assertEqual((summary["installed"], summary["failed"]), (2, 1))
        statuses = [event["status"] for event in self.events if event.get("event") == "progress"]
        self.assertEqual(statuses.count("installed"), 2)
        self.assertEqual(statuses.count("failed"), 1)

    def test_second_import_is_a_no_op(self):
        self.run_import()
        self.calls.clear()
        self.events.clear()
        code = self.run_import(installed={"dev.one", "dev.two", "dev.three"})
        self.assertEqual(code, 0)
        adds = [call for call in self.calls if call[:3] == ["omarchy", "plugin", "add"]]
        self.assertEqual(adds, [])
        summary = [event for event in self.events if event.get("event") == "summary"][0]
        self.assertEqual((summary["installed"], summary["skipped"]), (0, 3))

    def test_pin_checks_out_saved_commit(self):
        self.run_import(args=self.import_args(pin=True))
        checkouts = [call for call in self.calls if "checkout" in call]
        self.assertEqual(len(checkouts), 2)
        self.assertIn(COMMIT, checkouts[0])

    def test_layout_restore_is_idempotent(self):
        layout = {"right": [{"id": "dev.one", "index": 4, "settings": {}}]}
        config = {"bar": {"layout": {"right": [{"id": "dev.one"}]}}}
        args = self.import_args(text=json.dumps(payload(self.entries, layout)), restore_layout=True)
        self.run_import(args=args, config=config)
        moves = [call for call in self.calls if call[:3] == ["omarchy", "bar", "move"]]
        self.assertEqual(len(moves), 1)
        self.assertIn("4", moves[0])

        self.calls.clear()
        self.events.clear()
        already = {"bar": {"layout": {"right": [
            {"id": "other"}, {"id": "other"}, {"id": "other"}, {"id": "other"}, {"id": "dev.one"}
        ]}}}
        args = self.import_args(text=json.dumps(payload(self.entries, layout)), restore_layout=True)
        self.run_import(args=args, config=already)
        moves = [call for call in self.calls if call[:3] == ["omarchy", "bar", "move"]]
        self.assertEqual(moves, [])

    def test_dry_run_never_installs(self):
        self.run_import(args=self.import_args(dry_run=True))
        self.assertEqual(self.calls, [])
        self.assertTrue(self.events[0]["dryRun"] is True)


class FilePickerTests(unittest.TestCase):
    def test_browse_stays_in_home_and_lists_entries(self):
        with tempfile.TemporaryDirectory(dir=str(sync.home())) as folder:
            Path(folder, "notes.txt").write_text("hello")
            Path(folder, "sub").mkdir()
            out = []
            with patch.object(sync, "emit", side_effect=out.append):
                self.assertEqual(sync.cmd_browse(SimpleNamespace(path=folder)), 0)
            names = [entry["name"] for entry in out[0]["entries"]]
            self.assertEqual(names, ["sub", "notes.txt"])
            with self.assertRaises(sync.SyncError):
                sync.cmd_browse(SimpleNamespace(path="/etc"))


if __name__ == "__main__":
    unittest.main()
