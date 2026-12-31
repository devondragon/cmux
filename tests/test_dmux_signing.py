#!/usr/bin/env python3
"""Tests for scripts/dmux/team-id.sh and scripts/dmux/signing-identity.sh."""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts" / "dmux"
IDENTITY = ROOT / "Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/Fork/DmuxIdentity.swift"
TEAM = re.search(r'static let teamIdentifier = "([^"]+)"', IDENTITY.read_text()).group(1)
OTHER = "0" * 40 + "|Developer ID Application: Someone (OTHERTEAM0)"
OURS = "1" * 40 + f"|Developer ID Application: Someone ({TEAM})"
DEVELOPMENT = "2" * 40 + f"|Apple Development: Someone ({TEAM})"


class SigningTests(unittest.TestCase):
    def identity(self, *certificates: str, args: tuple[str, ...] = (), **env: str) -> subprocess.CompletedProcess:
        """Run signing-identity.sh with a `security` that lists `certificates`."""
        with tempfile.TemporaryDirectory() as folder:
            security = Path(folder) / "security"
            lines = [f"echo '  {i}) {c.split('|')[0]} \"{c.split('|')[1]}\"'" for i, c in enumerate(certificates, 1)]
            security.write_text("\n".join(["#!/bin/sh", *lines, f"echo '     {len(certificates)} valid identities found'"]))
            security.chmod(0o755)
            clean = {k: v for k, v in os.environ.items() if k != "DMUX_SIGN_IDENTITY"}
            return subprocess.run(
                [str(SCRIPTS / "signing-identity.sh"), *args],
                env=dict(clean, DMUX_SECURITY_TOOL=str(security), **env), capture_output=True, text=True,
            )

    def test_team_id_is_the_swift_constant(self) -> None:
        result = subprocess.run([str(SCRIPTS / "team-id.sh")], capture_output=True, text=True)
        self.assertEqual((result.returncode, result.stdout.strip()), (0, TEAM))

    def test_takes_the_certificate_of_the_forks_team(self) -> None:
        for args in ((), ("--release",)):
            result = self.identity(OTHER, DEVELOPMENT, OURS, args=args)
            self.assertEqual((result.returncode, result.stdout.strip()), (0, "1" * 40))

    def test_a_local_build_takes_another_certificate_with_a_warning(self) -> None:
        result = self.identity(OTHER)
        self.assertEqual((result.returncode, result.stdout.strip()), (0, "0" * 40))
        self.assertIn("Computer Use", result.stderr)

    def test_a_local_build_without_a_certificate_is_ad_hoc(self) -> None:
        self.assertEqual(self.identity(DEVELOPMENT).stdout.strip(), "-")

    def test_a_release_needs_the_forks_team(self) -> None:
        for certificates in ((), (OTHER,), (DEVELOPMENT,)):
            result = self.identity(*certificates, args=("--release",))
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            self.assertIn(TEAM, result.stderr)

    def test_an_override_for_a_release_must_be_the_forks_certificate(self) -> None:
        name = OURS.split("|")[1]
        for override in ("1" * 40, name):
            result = self.identity(OTHER, OURS, args=("--release",), DMUX_SIGN_IDENTITY=override)
            self.assertEqual((result.returncode, result.stdout.strip()), (0, override))
        for override in ("0" * 40, "-", OTHER.split("|")[1]):
            result = self.identity(OTHER, OURS, args=("--release",), DMUX_SIGN_IDENTITY=override)
            self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.identity(DMUX_SIGN_IDENTITY="anything").stdout.strip(), "anything")


if __name__ == "__main__":
    unittest.main()
