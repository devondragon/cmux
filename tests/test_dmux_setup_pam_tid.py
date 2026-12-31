#!/usr/bin/env python3
"""Tests for scripts/setup-pam-tid.sh on copies of the policy files.

The app reads the policy as the user, so everyone has to be able to read it.
With a strict umask such as 077, `cp` leaves a file that only root can read.
"""

from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "setup-pam-tid.sh"
TEMPLATE = "# sudo_local: local config file\n#auth       sufficient     pam_tid.so\n"
ENABLED = "auth       sufficient     pam_tid.so"


class SetupPamTidTests(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.policy = self.folder / "sudo_local"
        template = self.folder / "sudo_local.template"
        template.write_text(TEMPLATE)
        template.chmod(0o444)
        text = SCRIPT.read_text()
        self.assertIn("$(id -u)", text)
        self.assertIn("/etc/pam.d/", text)
        self.script = self.folder / "setup.sh"
        self.script.write_text(text.replace("$(id -u)", "0").replace("/etc/pam.d/", f"{self.folder}/"))

    def run_setup(self) -> str:
        result = subprocess.run(
            ["/bin/bash", str(self.script)], capture_output=True, text=True, preexec_fn=lambda: os.umask(0o077)
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def assert_enabled_and_readable(self) -> None:
        self.assertIn(ENABLED, self.policy.read_text().splitlines())
        self.assertEqual(self.policy.stat().st_mode & 0o777, 0o444)

    def test_everyone_can_read_a_new_policy(self) -> None:
        self.assertIn("enabled", self.run_setup())
        self.assert_enabled_and_readable()

    def test_a_second_run_repairs_a_policy_that_only_root_can_read(self) -> None:
        self.policy.write_text(ENABLED + "\n")
        self.policy.chmod(0o400)
        self.assertIn("already enabled", self.run_setup())
        self.assert_enabled_and_readable()

    def test_other_entries_stay(self) -> None:
        self.policy.write_text("auth       optional       other.so\n")
        self.run_setup()
        self.assertIn("auth       optional       other.so", self.policy.read_text())
        self.assert_enabled_and_readable()


if __name__ == "__main__":
    unittest.main()
