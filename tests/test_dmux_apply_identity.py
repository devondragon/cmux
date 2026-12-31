#!/usr/bin/env python3
"""Tests for scripts/dmux/apply-identity.py."""

from __future__ import annotations

import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "dmux" / "apply-identity.py"
UPDATES = ROOT / "Packages/macOS/CmuxUpdater/Sources/CmuxUpdater/Fork/DmuxUpdates.swift"

UPSTREAM = {
    "CFBundleName": "cmux",
    "CFBundleIdentifier": "com.cmuxterm.app",
    "CFBundleShortVersionString": "0.65.2",
    "CFBundleVersion": "113",
    "CFBundleURLTypes": [
        {"CFBundleURLName": "com.cmuxterm.app.web", "CFBundleURLSchemes": ["http", "https"]},
        {"CFBundleURLName": "com.cmuxterm.app.auth", "CFBundleURLSchemes": ["dmux"]},
    ],
    "SUEnableAutomaticChecks": True,
    "SUFeedURL": "https://github.com/manaflow-ai/cmux/releases/latest/download/appcast.xml",
    "SUPublicEDKey": "upstream",
}


class ApplyIdentityTests(unittest.TestCase):
    def run_script(self, *args: str) -> tuple[int, dict]:
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "dmux.app"
            (app / "Contents").mkdir(parents=True)
            plist = app / "Contents" / "Info.plist"
            plist.write_bytes(plistlib.dumps(UPSTREAM))
            result = subprocess.run([sys.executable, str(SCRIPT), str(app), *args], capture_output=True)
            return result.returncode, plistlib.loads(plist.read_bytes())

    def test_local_build_is_dmux_without_updates(self) -> None:
        code, info = self.run_script()
        self.assertEqual(code, 0)
        self.assertEqual(info["CFBundleIdentifier"], "com.devondragon.dmux")
        self.assertEqual(info["CFBundleShortVersionString"], "0.65.2")
        self.assertFalse(info["SUEnableAutomaticChecks"])
        self.assertNotIn("devondragon", info["SUFeedURL"])

    def test_release_has_its_version_and_feed(self) -> None:
        code, info = self.run_script("--version", "1.2.3", "--build", "20603", "--public-key", "key")
        self.assertEqual(code, 0)
        self.assertEqual((info["CFBundleShortVersionString"], info["CFBundleVersion"]), ("1.2.3", "20603"))
        self.assertTrue(info["SUEnableAutomaticChecks"])
        self.assertFalse(info["SUAutomaticallyUpdate"])
        self.assertEqual(info["SUPublicEDKey"], "key")
        # The app turns updates on only for exactly this feed.
        swift = re.search(r'static let feedURL = "([^"]+)"', UPDATES.read_text())
        self.assertEqual(info["SUFeedURL"], swift.group(1))

    def test_never_claims_web_links_or_names_a_home_folder(self) -> None:
        _, info = self.run_script()
        schemes = [s for entry in info["CFBundleURLTypes"] for s in entry["CFBundleURLSchemes"]]
        self.assertEqual(schemes, ["dmux"])
        self.assertEqual(info["CFBundleURLTypes"][0]["CFBundleURLName"], "com.devondragon.dmux.auth")
        self.assertNotIn("/Users/", str(info))

    def test_refuses_half_a_release(self) -> None:
        for args in (["--version", "1.2.3"], ["--version", "1.2", "--build", "1", "--public-key", "k"]):
            code, info = self.run_script(*args)
            self.assertNotEqual(code, 0)
            self.assertEqual(info, UPSTREAM)


if __name__ == "__main__":
    unittest.main()
