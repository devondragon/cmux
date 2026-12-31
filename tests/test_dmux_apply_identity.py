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
IDENTITY = ROOT / "Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/Fork/DmuxIdentity.swift"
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
HELPER = {
    "CFBundleName": "cmux Computer Use",
    "CFBundleIdentifier": "com.cmuxterm.cua",
    "CFBundleExecutable": "cmux-cua",
}


def swift_constant(path: Path, name: str) -> str:
    return re.search(rf'static let {name} = "([^"]+)"', path.read_text()).group(1)


class ApplyIdentityTests(unittest.TestCase):
    def run_script(self, *args: str, helper: bool = True) -> tuple[int, dict]:
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "dmux.app"
            (app / "Contents").mkdir(parents=True)
            plist = app / "Contents" / "Info.plist"
            plist.write_bytes(plistlib.dumps(UPSTREAM))
            helper_plist = app / "Contents/Library/cmux Computer Use.app/Contents/Info.plist"
            if helper:
                helper_plist.parent.mkdir(parents=True)
                helper_plist.write_bytes(plistlib.dumps(HELPER))
            result = subprocess.run([sys.executable, str(SCRIPT), str(app), *args], capture_output=True)
            self.helper = plistlib.loads(helper_plist.read_bytes()) if helper else None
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
        self.assertEqual(info["SUFeedURL"], swift_constant(UPDATES, "feedURL"))

    def test_never_claims_web_links_or_names_a_home_folder(self) -> None:
        _, info = self.run_script()
        schemes = [s for entry in info["CFBundleURLTypes"] for s in entry["CFBundleURLSchemes"]]
        self.assertEqual(schemes, ["dmux"])
        self.assertEqual(info["CFBundleURLTypes"][0]["CFBundleURLName"], "com.devondragon.dmux.auth")
        self.assertNotIn("/Users/", str(info))

    def test_the_computer_use_helper_gets_its_own_identity(self) -> None:
        # The app launches only a helper with exactly this ID. Its name stays,
        # because the helper looks for it in its own path.
        expected = dict(HELPER, CFBundleIdentifier=swift_constant(IDENTITY, "computerUseHelperBundleIdentifier"))
        for args in ([], ["--version", "1.2.3", "--build", "20603", "--public-key", "key"]):
            code, info = self.run_script(*args)
            self.assertEqual(code, 0)
            self.assertEqual(self.helper, expected)
            self.assertEqual(info["CFBundleIdentifier"], swift_constant(IDENTITY, "bundleIdentifier"))

    def test_the_app_trusts_the_team_that_signs_it(self) -> None:
        script = ROOT / "scripts" / "dmux" / "signing-identity.sh"
        team = subprocess.check_output([str(script), "--team"], text=True).strip()
        self.assertEqual(swift_constant(IDENTITY, "teamIdentifier"), team)

    def test_refuses_an_app_without_the_helper(self) -> None:
        code, info = self.run_script(helper=False)
        self.assertNotEqual(code, 0)
        self.assertEqual(info, UPSTREAM)

    def test_refuses_half_a_release(self) -> None:
        for args in (["--version", "1.2.3"], ["--version", "1.2", "--build", "1", "--public-key", "k"]):
            code, info = self.run_script(*args)
            self.assertNotEqual(code, 0)
            self.assertEqual(info, UPSTREAM)


if __name__ == "__main__":
    unittest.main()
