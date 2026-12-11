"""All client settings and backups stay inside a temporary home."""
from pathlib import Path
import json
import os
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "codex-ime-dictation/scripts"))
import agent_connect as ac


class ClientSetup(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="跨 agent 'test' ")
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        overrides = patch.dict(os.environ, CODEX_HOME="", GROK_HOME="", GEMINI_CLI_HOME="")
        overrides.start()
        self.addCleanup(overrides.stop)
        self.clients = [c for c in ac.PROFILES if ac.tomllib or c not in ("grok", "codex")]

    def path(self, name):
        return self.home / ac.PROFILES[name][1]

    def test_all_profiles_round_trip(self):
        for client in self.clients:
            with self.subTest(client=client):
                path = self.path(client)
                _, _, group = ac.PROFILES[client]
                old = ('# keep this\n[other]\nvalue = 3\n[mcp_servers.test]\ncommand = "test"'
                       if group == "mcp_servers" else
                       json.dumps({"other": 3, group: {"test": {"command": "test"}}}))
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(old)
                original = ac.parse(old, group)
                self.assertEqual(ac.setup(self.home, client, "connect"), "已加入設定")
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                updated = ac.parse(path.read_text(), group)
                value = updated[group].pop(ac.NAME)
                self.assertEqual(value["args"], [str(self.home / ac.BRIDGE), "mcp"])
                self.assertEqual(value.get("type"), "stdio" if client == "vscode" else None)
                self.assertEqual(updated, original)
                mtime = path.stat().st_mtime_ns
                self.assertEqual(ac.setup(self.home, client, "connect"), "已有設定")
                self.assertEqual(path.stat().st_mtime_ns, mtime)
                backups = list(path.parent.glob(".*.agent-connect.bak"))
                self.assertEqual(len(backups), 1)
                self.assertEqual(backups[0].read_text(), old)
                self.assertEqual(stat.S_IMODE(backups[0].stat().st_mode), 0o600)
                ac.setup(self.home, client, "remove")
                self.assertEqual(ac.parse(path.read_text(), group), original)
                if group == "mcp_servers":
                    self.assertEqual(path.read_text(), old)
                self.assertEqual(ac.setup(self.home, client, "remove"), "未設定")

    def test_fresh_and_status_only(self):
        for client in self.clients:
            path = self.path(client)
            self.assertEqual(ac.setup(self.home, client, "status"), "未設定")
            self.assertFalse(path.parent.exists())
            ac.setup(self.home, client, "connect")
            group = ac.PROFILES[client][2]
            self.assertEqual(ac.parse(path.read_text(), group), ac.parse(ac.snippet(self.home, client), group))
            ac.setup(self.home, client, "remove")
            self.assertNotIn(ac.NAME, path.read_text())

    def test_foreign_settings(self):
        for client in self.clients:
            path = self.path(client)
            path.parent.mkdir(parents=True, exist_ok=True)
            raw = ac.snippet(self.home, client).replace("agent_bridge.py", "unknown.py")
            path.write_text(raw)
            for action in ("connect", "remove"):
                with self.assertRaises(ac.SetupError):
                    ac.setup(self.home, client, action)
                self.assertEqual(path.read_text(), raw)

    def test_json_conflicts(self):
        for bad in (b"[]", b'{"mcpServers":null}', b'{"a":false,"a":true}', b'// note\n{}',
                    b'{"mcpServers":{"screen-translate":null}}', b"", b"oops"):
            with self.assertRaises(ac.SetupError):
                ac.plan(self.home, "cursor", bad, "connect")

    def test_missing_toml_library(self):
        with patch.object(ac, "tomllib", None):
            with self.assertRaises(ac.SetupError):
                ac.setup(self.home, "grok", "connect")
            self.assertIn("[mcp_servers.screen-translate]", ac.snippet(self.home, "grok"))

    @unittest.skipUnless(ac.tomllib, "requires Python 3.11")
    def test_edited_toml(self):
        with self.assertRaises(ac.SetupError):
            ac.plan(self.home, "codex", b'mcp_servers = {}', "connect")
        _, config = ac.plan(self.home, "grok", None, "connect")
        with self.assertRaises(ac.SetupError):
            ac.plan(self.home, "grok", config + b"enabled = false\n", "remove")

    def test_links_and_concurrent_change(self):
        path = self.path("cursor")
        path.parent.mkdir()
        target = self.home / "other"
        target.write_bytes(b"{}")
        path.symlink_to(target)
        with self.assertRaises(ac.SetupError):
            ac.setup(self.home, "cursor", "connect")
        self.assertEqual(target.read_bytes(), b"{}")
        with self.assertRaises(ac.SetupError):
            ac.publish(target, b'{"older":1}', b'{"test":1}')
        self.assertEqual(target.read_bytes(), b"{}")
        (self.home / ".gemini").symlink_to(path.parent)
        with self.assertRaises(ac.SetupError):
            ac.setup(self.home, "gemini", "connect")

    def test_missing_relay(self):
        with self.assertRaises(ac.SetupError):
            ac.run_bridge(self.home)

    def test_custom_profile(self):
        with patch.dict(os.environ, {"GROK_HOME": str(self.home / "custom")}):
            with self.assertRaises(ac.SetupError):
                ac.setup(self.home, "grok", "connect")
        self.assertFalse(self.path("grok").exists())

    def test_rpc_with_real_server(self):
        bridge = self.home / ac.BRIDGE
        bridge.parent.mkdir(parents=True)
        bridge.write_bytes(Path(ac.__file__).with_name("agent_bridge.py").read_bytes())
        exe = self.home / ac.BINARY
        exe.parent.mkdir(parents=True)
        exe.write_text('#!/usr/bin/python3\nimport sys, json\ndata=json.load(sys.stdin)\n'
                       'print(json.dumps({"translation":data["target"] + data["text"]}))\n')
        exe.chmod(0o700)
        with patch.dict(os.environ, {"HOME": str(self.home)}):
            self.assertIn("四個", ac.run_bridge(self.home))
            if sys.platform == "darwin":
                sample = "你好\n$HOME\n🙂"
                self.assertEqual(ac.run_bridge(self.home, {"text": sample, "target": "ja"}), "ja" + sample)
                with self.assertRaises(ac.SetupError):
                    ac.run_bridge(self.home, {"text": "", "target": "ja"})


if __name__ == "__main__":
    unittest.main()
