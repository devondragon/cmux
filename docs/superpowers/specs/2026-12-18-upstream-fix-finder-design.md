# Upstream fix finder (DMX-2)

## Intent

dmux is based on upstream cmux `v0.65.2.2`; upstream `main` has moved on by
thousands of commits toward 2.0, mostly CI, web and fleet work. Devon wants a
quick periodic check that lists upstream fixes worth cherry-picking onto
`classic`, without reading the whole history.

## Approaches

1. **Chosen: a Python script that filters, then test-applies.** Filter by title
   and paths, then try each candidate with a no-commit cherry-pick in a
   temporary worktree. Matches the repo's other tooling.
2. A title-only list. Rejected: most fix titles touch files that no longer
   exist on `classic` or don't apply.

## Design

- `scripts/dmux/find-upstream-fixes.py`. Fetches `upstream/main` unless
  `--no-fetch`; range is the fork point (`git merge-base classic upstream/main`)
  to `upstream/main`, non-merge commits, optional `--since <date>`.
- Candidate: fix-like title; every changed path exists on `classic`; at least
  one path outside `.github/`, `web/`, `docs/`, `scripts/ci/`, `.claude/`.
- Skips commits already on `classic` (same patch id, or named in a
  `(cherry picked from commit <sha>)` line) and SHAs listed in
  `scripts/dmux/upstream-skipped.txt` (one SHA per line, `#` comments).
- Each candidate is tried with `git cherry-pick --no-commit` in a temporary
  worktree of `classic`, reset between tries, removed at the end. The user's
  checkout is never touched and nothing is committed.
- Output: table of SHA, date, clean/conflict, file count, title; app-code
  fixes (`Sources/`, `CLI/`, `Packages/`, `Resources/`) first. `--json` for
  machine-readable output.
- Taking a fix stays manual: `git cherry-pick -x <sha>` on a branch off
  `classic`.

## Non-goals

- No automatic cherry-picking, branching or PRs.
- No tracking of upstream release branches; `main` only.
