#!/usr/bin/env python3
"""Tests for scripts/dmux/find-upstream-fixes.py (DMX-2).

Each test builds a throwaway git repository with a `classic` branch and an
`upstream-main` branch that share a fork point, then runs the script against
it with `--no-fetch`.
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "dmux" / "find-upstream-fixes.py"


def load_script():
    spec = importlib.util.spec_from_file_location("find_upstream_fixes", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), *args], check=True, capture_output=True, text=True
    ).stdout.strip()


def commit(repo: Path, message: str, files: dict[str, str]) -> str:
    for name, content in files.items():
        path = repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        git(repo, "add", name)
    git(repo, "commit", "-q", "-m", message)
    return git(repo, "rev-parse", "HEAD")


class FindUpstreamFixesTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self.tmp.name) / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "-q", "-b", "classic")
        git(self.repo, "config", "user.email", "test@example.invalid")
        git(self.repo, "config", "user.name", "Test")
        commit(self.repo, "fork point", {
            "Sources/a.swift": "a\n",
            "Sources/b.swift": "b\n",
            "Sources/c.swift": "c\n",
            "Sources/d.swift": "d\n",
            ".github/ci.yml": "ci\n",
        })
        git(self.repo, "branch", "upstream-main")
        # classic diverges on b.swift so upstream's b fix conflicts.
        commit(self.repo, "dmux change to b", {"Sources/b.swift": "b dmux\n"})
        git(self.repo, "checkout", "-q", "upstream-main")
        self.clean_fix = commit(self.repo, "Fix crash in a", {"Sources/a.swift": "a fixed\n"})
        self.ci_fix = commit(self.repo, "ci: fix flaky job", {".github/ci.yml": "ci fixed\n"})
        self.conflict_fix = commit(self.repo, "fix: b crash", {"Sources/b.swift": "b upstream\n"})
        self.feature = commit(self.repo, "Add a feature", {"Sources/a.swift": "a feature\n"})
        self.new_file_fix = commit(self.repo, "Fix with a new file", {"Sources/new.swift": "new\n"})
        self.picked_fix = commit(self.repo, "Fix c", {"Sources/c.swift": "c fixed\n"})
        self.skipped_fix = commit(self.repo, "Fix d", {"Sources/d.swift": "d fixed\n"})
        git(self.repo, "checkout", "-q", "classic")
        git(self.repo, "cherry-pick", "-x", self.picked_fix)
        self.skip_file = Path(self.tmp.name) / "skipped.txt"
        self.skip_file.write_text(f"# not wanted\n{self.skipped_fix}\n")
        self.module = load_script()

    def tearDown(self):
        self.tmp.cleanup()

    def run_json(self, *extra: str) -> list[dict]:
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = self.module.main([
                "--no-fetch", "--repo", str(self.repo),
                "--upstream-ref", "upstream-main", "--base-branch", "classic",
                "--skip-file", str(self.skip_file), "--json", *extra,
            ])
        self.assertEqual(code, 0)
        return json.loads(output.getvalue())

    def test_fix_title_detection(self):
        for title in ["Fix crash in a", "fix: b crash", "fix(cli): stop walk", "terminal: fixes blank tabs"]:
            self.assertTrue(self.module.is_fix_title(title), title)
        for title in ["Add a feature", "Prefix the label", "ci: bump runner"]:
            self.assertFalse(self.module.is_fix_title(title), title)

    def test_candidate_requires_paths_on_classic(self):
        classic_files = {"Sources/a.swift", ".github/ci.yml"}
        self.assertTrue(self.module.is_candidate(["Sources/a.swift"], classic_files))
        self.assertFalse(self.module.is_candidate(["Sources/new.swift"], classic_files))
        self.assertFalse(self.module.is_candidate([".github/ci.yml"], classic_files))
        self.assertFalse(self.module.is_candidate([], classic_files))

    def test_skips_cherry_picked_and_skip_listed(self):
        shas = {row["sha"] for row in self.run_json()}
        self.assertNotIn(self.picked_fix, shas)
        self.assertNotIn(self.skipped_fix, shas)
        self.assertNotIn(self.ci_fix, shas)
        self.assertNotIn(self.feature, shas)
        self.assertNotIn(self.new_file_fix, shas)

    def test_reports_clean_and_conflict(self):
        rows = {row["sha"]: row for row in self.run_json()}
        self.assertEqual(set(rows), {self.clean_fix, self.conflict_fix})
        self.assertTrue(rows[self.clean_fix]["applies_cleanly"])
        self.assertFalse(rows[self.conflict_fix]["applies_cleanly"])
        self.assertEqual(git(self.repo, "status", "--porcelain"), "")
        self.assertEqual(git(self.repo, "rev-parse", "--abbrev-ref", "HEAD"), "classic")
        self.assertNotIn("dmux-upstream-fixes", git(self.repo, "worktree", "list"))

    def test_no_candidates_message(self):
        self.skip_file.write_text(f"{self.skipped_fix}\n{self.clean_fix}\n{self.conflict_fix}\n")
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = self.module.main([
                "--no-fetch", "--repo", str(self.repo),
                "--upstream-ref", "upstream-main", "--base-branch", "classic",
                "--skip-file", str(self.skip_file),
            ])
        self.assertEqual(code, 0)
        self.assertIn("No upstream fix candidates", output.getvalue())


if __name__ == "__main__":
    unittest.main()
