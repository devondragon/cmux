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
            "Sources/e.swift": "e\n",
            "Sources/f.swift": "f\n",
            "Sources/g.swift": "g\n",
            ".github/ci.yml": "ci\n",
        })
        sub_sha = git(self.repo, "rev-parse", "HEAD")
        git(self.repo, "update-index", "--add", "--cacheinfo", f"160000,{sub_sha},vendor/sub")
        git(self.repo, "commit", "-q", "-m", "add submodule pin")
        git(self.repo, "branch", "upstream-main")
        # classic diverges on b.swift so upstream's b fix conflicts.
        commit(self.repo, "dmux change to b", {"Sources/b.swift": "b dmux\n"})
        # classic already has upstream's f change, made together with another edit.
        commit(self.repo, "dmux: same f change plus g", {"Sources/f.swift": "f fixed\n", "Sources/g.swift": "g dmux\n"})
        git(self.repo, "checkout", "-q", "upstream-main")
        self.clean_fix = commit(self.repo, "Fix crash in a", {"Sources/a.swift": "a fixed\n"})
        self.ci_fix = commit(self.repo, "ci: fix flaky job", {".github/ci.yml": "ci fixed\n"})
        self.conflict_fix = commit(self.repo, "fix: b crash", {"Sources/b.swift": "b upstream\n"})
        self.feature = commit(self.repo, "Add a feature", {"Sources/a.swift": "a feature\n"})
        self.new_file_fix = commit(self.repo, "Fix with a new file", {"Sources/new.swift": "new\n"})
        self.picked_fix = commit(self.repo, "Fix c", {"Sources/c.swift": "c fixed\n"})
        self.skipped_fix = commit(self.repo, "Fix d", {"Sources/d.swift": "d fixed\n"})
        self.fix_with_test = commit(self.repo, "Fix e and add a regression test", {
            "Sources/e.swift": "e fixed\n",
            "Tests/ETests.swift": "test\n",
        })
        self.already_applied_fix = commit(self.repo, "Fix f", {"Sources/f.swift": "f fixed\n"})
        self.trailer_only_fix = commit(self.repo, "Fix g", {"Sources/g.swift": "g upstream\n"})
        self.patch_only_fix = commit(self.repo, "Fix a second time", {"Sources/a.swift": "a fixed twice\n"})
        git(self.repo, "update-index", "--cacheinfo", f"160000,{self.patch_only_fix},vendor/sub")
        self.submodule_fix = commit(self.repo, "fix: bump the submodule", {"Sources/d.swift": "d fixed\n"})
        git(self.repo, "checkout", "-q", "classic")
        git(self.repo, "cherry-pick", "-x", self.picked_fix)
        # Resolved by hand: different content, so only the -x trailer identifies it.
        commit(self.repo, f"Fix g (dmux version)\n\n(cherry picked from commit {self.trailer_only_fix})", {"Sources/g.swift": "g resolved\n"})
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

    def test_candidate_requires_changed_paths_on_classic(self):
        classic_files = {"Sources/a.swift", ".github/ci.yml"}
        self.assertTrue(self.module.is_candidate([("M", "Sources/a.swift")], classic_files))
        self.assertTrue(self.module.is_candidate([("M", "Sources/a.swift"), ("A", "Tests/ATests.swift")], classic_files))
        self.assertFalse(self.module.is_candidate([("A", "Sources/new.swift")], classic_files))
        self.assertFalse(self.module.is_candidate([("M", "Sources/gone.swift")], classic_files))
        self.assertFalse(self.module.is_candidate([("D", "Sources/gone.swift"), ("A", "Sources/a2.swift")], classic_files))
        self.assertFalse(self.module.is_candidate([("M", ".github/ci.yml")], classic_files))
        self.assertFalse(self.module.is_candidate([], classic_files))

    def test_skips_cherry_picked_and_skip_listed(self):
        shas = {row["sha"] for row in self.run_json()}
        self.assertNotIn(self.picked_fix, shas)
        self.assertNotIn(self.skipped_fix, shas)
        self.assertNotIn(self.ci_fix, shas)
        self.assertNotIn(self.feature, shas)
        self.assertNotIn(self.new_file_fix, shas)
        self.assertNotIn(self.trailer_only_fix, shas)

    def test_patch_id_match_alone_counts_as_on_classic(self):
        git(self.repo, "cherry-pick", self.clean_fix)  # no -x: only the patch id matches
        shas = {row["sha"] for row in self.run_json()}
        self.assertNotIn(self.clean_fix, shas)

    def test_fix_that_adds_a_test_file_is_a_candidate(self):
        rows = {row["sha"]: row for row in self.run_json()}
        self.assertEqual(rows[self.fix_with_test]["status"], "clean")
        self.assertEqual(rows[self.fix_with_test]["added_files"], 1)

    def test_fix_already_present_is_reported_as_applied(self):
        rows = {row["sha"]: row for row in self.run_json()}
        self.assertEqual(rows[self.already_applied_fix]["status"], "already-applied")

    def test_submodule_change_is_flagged(self):
        rows = {row["sha"]: row for row in self.run_json()}
        self.assertTrue(rows[self.submodule_fix]["touches_submodule"])
        self.assertFalse(rows[self.clean_fix]["touches_submodule"])

    def test_skip_file_takes_the_first_token_and_rejects_short_entries(self):
        self.skip_file.write_text(f"{self.skipped_fix} not wanted\n{self.clean_fix[:1]}\nzzzzzzz\n")
        errors = io.StringIO()
        with contextlib.redirect_stderr(errors):
            shas = {row["sha"] for row in self.run_json()}
        self.assertNotIn(self.skipped_fix, shas)
        self.assertIn(self.clean_fix, shas)
        self.assertIn("zzzzzzz", errors.getvalue())

    def test_git_error_prints_git_message_and_exits_1(self):
        errors = io.StringIO()
        with contextlib.redirect_stderr(errors), contextlib.redirect_stdout(io.StringIO()):
            code = self.module.main([
                "--no-fetch", "--repo", str(self.repo),
                "--upstream-ref", "upstream-main", "--base-branch", "nosuch",
            ])
        self.assertEqual(code, 1)
        self.assertIn("nosuch", errors.getvalue())

    def test_reports_clean_and_conflict(self):
        rows = {row["sha"]: row for row in self.run_json()}
        self.assertEqual(rows[self.clean_fix]["status"], "clean")
        self.assertEqual(rows[self.conflict_fix]["status"], "conflict")
        self.assertEqual(git(self.repo, "status", "--porcelain"), "")
        self.assertEqual(git(self.repo, "rev-parse", "--abbrev-ref", "HEAD"), "classic")
        self.assertNotIn("dmux-upstream-fixes", git(self.repo, "worktree", "list"))

    def test_all_app_adds_app_commits_whose_title_does_not_say_fix(self):
        default = {row["sha"]: row for row in self.run_json()}
        everything = {row["sha"]: row for row in self.run_json("--all-app")}
        self.assertNotIn(self.feature, default)
        self.assertFalse(everything[self.feature]["fix_title"])
        self.assertTrue(everything[self.clean_fix]["fix_title"])
        self.assertEqual(set(everything) - set(default), {self.feature})

    def test_table_says_how_many_app_commits_it_left_out(self):
        for skipped in ("", "Fix"):  # also when no candidate is left to list
            if skipped:
                self.skip_file.write_text("\n".join([self.skipped_fix, *self.default_shas]) + "\n")
            else:
                self.default_shas = [row["sha"] for row in self.run_json()]
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.module.main([
                    "--no-fetch", "--repo", str(self.repo),
                    "--upstream-ref", "upstream-main", "--base-branch", "classic",
                    "--skip-file", str(self.skip_file),
                ])
            self.assertIn("1 other app commit", output.getvalue())
            self.assertIn("--all-app", output.getvalue())

    def test_parallel_and_single_worktree_runs_agree(self):
        self.assertEqual(self.run_json("--all-app", "--jobs", "1"), self.run_json("--all-app", "--jobs", "4"))

    def test_no_candidates_message(self):
        self.skip_file.write_text("\n".join([
            self.skipped_fix, self.clean_fix, self.conflict_fix, self.fix_with_test,
            self.already_applied_fix, self.patch_only_fix, self.submodule_fix,
        ]) + "\n")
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
