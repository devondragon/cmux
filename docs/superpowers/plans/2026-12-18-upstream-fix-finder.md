# Upstream Fix Finder Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** `scripts/dmux/find-upstream-fixes.py` lists upstream fixes that could be cherry-picked onto `classic`, and whether each applies cleanly (DMX-2).

**Architecture:** Pure functions for filtering (`is_fix_title`, `is_candidate`, `already_on_classic`), git plumbing through `subprocess`, a temporary `git worktree` for trial cherry-picks.

**Tech Stack:** Python 3 standard library, git.

**Spec:** `docs/superpowers/specs/2026-12-18-upstream-fix-finder-design.md`

## Global Constraints

- Never modify the caller's checkout; never commit; always remove the temporary worktree (also on error).
- Skip list path: `scripts/dmux/upstream-skipped.txt`.
- Excluded-only path prefixes: `.github/`, `web/`, `docs/`, `scripts/ci/`, `.claude/`.

## Review Focus

- A commit that renames or deletes a file: every path the commit touches must exist on `classic`, else it is not a candidate. (Task 1 test.)
- A candidate already picked with `-x`: skipped. (Task 1 test.)
- A conflicting cherry-pick: reported as conflict and the worktree is clean for the next try. (Task 1 test.)
- Empty range or no candidates: prints a clear "no candidates" line, exit 0. (Task 1 test.)
- Interrupted run: temporary worktree still removed (`try/finally`).

---

### Task 1: The script

**Files:**
- Create: `scripts/dmux/find-upstream-fixes.py`, `scripts/dmux/upstream-skipped.txt`
- Test: `tests/test_dmux_find_upstream_fixes.py` (unittest; builds a throwaway git repo with a `classic` branch and an `upstream` remote)

- [ ] **Step 1: Write the failing tests:** `test_fix_title_detection`, `test_candidate_requires_paths_on_classic`, `test_skips_cherry_picked_and_skip_listed`, `test_reports_clean_and_conflict`, `test_no_candidates_message`.
- [ ] **Step 2: Run** `python3 tests/test_dmux_find_upstream_fixes.py`. Expected: fails (script missing).
- [ ] **Step 3: Implement** the script with a `main(argv, repo)` entry point.
- [ ] **Step 4: Run** the tests. Expected: pass. Then run the script for real: `scripts/dmux/find-upstream-fixes.py --no-fetch`. Expected: a table of candidates.
- [ ] **Step 5: Commit**, then add the test to the fork notes and open the PR closing DMX-2 (#5).
