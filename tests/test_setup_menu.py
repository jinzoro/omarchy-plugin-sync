"""Offline tests for the guarded Super+Space menu entry editor."""

import importlib.util
import io
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("setup_menu", ROOT / "bin" / "setup-menu.py")
menu = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(menu)


class MenuTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name, "omarchy-menu.jsonc")
        self.original = '{\n  // keep this comment\n  "about": {"label": "About"},\n}\n'
        self.path.write_text(self.original, encoding="utf-8")
        self.patcher = patch.object(menu, "MENU", self.path)
        self.patcher.start()
        self.addCleanup(self.patcher.stop)

    def run_action(self, action):
        out = io.StringIO()
        with redirect_stdout(out):
            code = menu.main(["setup-menu.py", action])
        return code, out.getvalue()

    def test_enable_is_idempotent_and_preserves_comments(self):
        self.assertEqual(self.run_action("enable")[0], 0)
        first = self.path.read_text(encoding="utf-8")
        self.assertIn("// keep this comment", first)
        self.assertIn(menu.START, first)
        self.assertIn('"jinzoro.plugin-sync"', first)
        self.assertEqual(self.run_action("enable")[0], 0)
        self.assertEqual(self.path.read_text(encoding="utf-8"), first)

    def test_disable_removes_only_guarded_block(self):
        self.run_action("enable")
        self.assertEqual(self.run_action("disable")[0], 0)
        result = self.path.read_text(encoding="utf-8")
        self.assertNotIn("plugin-sync-menu", result)
        self.assertIn("// keep this comment", result)
        menu.loads_jsonc(result)

    def test_status_reflects_the_block(self):
        code, output = self.run_action("status")
        self.assertEqual(code, 0)
        self.assertIn('"enabled": false', output)
        self.run_action("enable")
        code, output = self.run_action("status")
        self.assertEqual(code, 0)
        self.assertIn('"enabled": true', output)


if __name__ == "__main__":
    unittest.main()
