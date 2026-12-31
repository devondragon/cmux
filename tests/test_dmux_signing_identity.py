#!/usr/bin/env python3
"""Tests for scripts/dmux/signing-identity.sh with a stand-in for `security`."""

from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "dmux" / "signing-identity.sh"
TEAM = subprocess.check_output(["bash", str(SCRIPT), "--team"], text=True).strip()
OTHER = f'  1) AAAA "Developer ID Application: Someone (OTHERTEAM1)"\n'
OURS = f'  2) BBBB "Developer ID Application: Someone ({TEAM})"\n'
DEVELOPMENT = f'  3) CCCC "Apple Development: Someone ({TEAM})"\n'


class SigningIdentityTests(unittest.TestCase):
    def run_script(self, identities: str, *args: str, **env: str) -> subprocess.CompletedProcess:
        with tempfile.TemporaryDirectory() as folder:
            listing = Path(folder) / "identities"
            listing.write_text(identities)
            security = Path(folder) / "security"
            security.write_text(f'#!/bin/bash\n/bin/cat "{listing}"\n')
            security.chmod(0o755)
            script = Path(folder) / "script.sh"
            script.write_text(SCRIPT.read_text().replace("/usr/bin/security", str(security)))
            clean = {k: v for k, v in os.environ.items() if k != "DMUX_SIGN_IDENTITY"}
            return subprocess.run(["bash", str(script), *args], capture_output=True, text=True, env={**clean, **env})

    def test_prefers_the_team_of_dmux(self) -> None:
        for args in ([], ["--release"]):
            self.assertEqual(self.run_script(OTHER + OURS, *args).stdout.strip(), "BBBB")

    def test_release_refuses_every_other_certificate(self) -> None:
        result = self.run_script(OTHER + DEVELOPMENT, "--release", DMUX_SIGN_IDENTITY="AAAA")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")

    def test_local_builds_fall_back(self) -> None:
        self.assertEqual(self.run_script(OTHER + DEVELOPMENT).stdout.strip(), "AAAA")
        self.assertEqual(self.run_script(DEVELOPMENT).stdout.strip(), "-")
        self.assertEqual(self.run_script(OTHER, DMUX_SIGN_IDENTITY="mine").stdout.strip(), "mine")


if __name__ == "__main__":
    unittest.main()
