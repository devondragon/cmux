#!/usr/bin/env python3
"""List upstream cmux fixes that could be cherry-picked onto dmux's `classic`.

dmux is based on upstream `v0.65.2.2`, and upstream `main` has moved on by
thousands of commits, most of them CI, web and fleet work. This script lists
the upstream commits since the fork point that look like fixes and only touch
files that still exist on `classic`, and tries each one with a no-commit
cherry-pick in a temporary worktree to report whether it applies cleanly.

It never changes your checkout and never commits. To take a fix, run
`git cherry-pick -x <sha>` on a branch off `classic`. To stop seeing a fix you
decided not to take, add its SHA to scripts/dmux/upstream-skipped.txt.

Usage: scripts/dmux/find-upstream-fixes.py [--no-fetch] [--since DATE] [--json]
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tempfile
from dataclasses import asdict, dataclass
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SKIP_FILE = REPO_ROOT / "scripts" / "dmux" / "upstream-skipped.txt"
EXCLUDED_PREFIXES = (".github/", "web/", "docs/", "scripts/ci/", ".claude/")
APP_PREFIXES = ("Sources/", "CLI/", "Packages/", "Resources/")
FIX_TITLE = re.compile(r"\b(bug|hot)?fix(e[sd])?\b", re.IGNORECASE)
CHERRY_PICKED = re.compile(r"cherry picked from commit ([0-9a-f]{7,40})")


@dataclass
class Candidate:
    sha: str
    date: str
    title: str
    files: list[str]
    touches_app_code: bool
    applies_cleanly: bool | None = None


def is_fix_title(title: str) -> bool:
    """Whether a commit title reads like a fix ("Fix ...", "fix(cli): ...", "fixes ...")."""
    return FIX_TITLE.search(title) is not None


def is_candidate(paths: list[str], classic_files: set[str]) -> bool:
    """Every changed path exists on classic, and not every path is CI/web/docs."""
    if not paths or not all(path in classic_files for path in paths):
        return False
    return not all(path.startswith(EXCLUDED_PREFIXES) for path in paths)


def git(repo: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", "-C", str(repo), *args], check=check, capture_output=True, text=True)


def read_skip_list(path: Path) -> set[str]:
    if not path.exists():
        return set()
    shas = set()
    for line in path.read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            shas.add(line)
    return shas


def matches_any(sha: str, prefixes: set[str]) -> bool:
    return any(sha.startswith(prefix) or prefix.startswith(sha) for prefix in prefixes)


def already_on_base(repo: Path, base: str, upstream: str) -> set[str]:
    """Upstream SHAs already on the base branch: same patch, or named by `cherry-pick -x`."""
    present = set()
    for line in git(repo, "cherry", base, upstream).stdout.splitlines():
        if line.startswith("- "):
            present.add(line[2:].strip())
    log = git(repo, "log", "--format=%B", base).stdout
    present.update(CHERRY_PICKED.findall(log))
    return present


def upstream_commits(repo: Path, fork_point: str, upstream: str, since: str | None) -> list[tuple[str, str, str]]:
    args = ["log", "--no-merges", "--reverse", "--format=%H%x09%cs%x09%s"]
    if since:
        args.append(f"--since={since}")
    args.append(f"{fork_point}..{upstream}")
    rows = []
    for line in git(repo, *args).stdout.splitlines():
        sha, date, title = line.split("\t", 2)
        rows.append((sha, date, title))
    return rows


def changed_paths(repo: Path, sha: str) -> list[str]:
    output = git(repo, "diff-tree", "--no-commit-id", "-r", "--name-only", "--no-renames", sha).stdout
    return [line for line in output.splitlines() if line]


def try_cherry_picks(repo: Path, base: str, candidates: list[Candidate]) -> None:
    """Set `applies_cleanly` on each candidate using a throwaway worktree of `base`."""
    worktree = Path(tempfile.mkdtemp(prefix="dmux-upstream-fixes-"))
    git(repo, "worktree", "add", "--quiet", "--detach", str(worktree), base)
    try:
        for candidate in candidates:
            result = git(worktree, "cherry-pick", "--no-commit", candidate.sha, check=False)
            candidate.applies_cleanly = result.returncode == 0
            git(worktree, "cherry-pick", "--quit", check=False)
            git(worktree, "reset", "--quiet", "--hard", "HEAD")
            git(worktree, "clean", "-fdq")
    finally:
        git(repo, "worktree", "remove", "--force", str(worktree), check=False)
        git(repo, "worktree", "prune", check=False)


def find_candidates(
    repo: Path, base: str, upstream: str, skip_file: Path, since: str | None
) -> list[Candidate]:
    fork_point = git(repo, "merge-base", base, upstream).stdout.strip()
    classic_files = set(git(repo, "ls-tree", "-r", "--name-only", base).stdout.splitlines())
    skipped = read_skip_list(skip_file)
    present = already_on_base(repo, base, upstream)
    candidates = []
    for sha, date, title in upstream_commits(repo, fork_point, upstream, since):
        if not is_fix_title(title) or matches_any(sha, present) or matches_any(sha, skipped):
            continue
        paths = changed_paths(repo, sha)
        if not is_candidate(paths, classic_files):
            continue
        candidates.append(Candidate(
            sha=sha,
            date=date,
            title=title,
            files=paths,
            touches_app_code=any(path.startswith(APP_PREFIXES) for path in paths),
        ))
    try_cherry_picks(repo, base, candidates)
    candidates.sort(key=lambda c: (not c.touches_app_code, not c.applies_cleanly, c.date))
    return candidates


def print_table(candidates: list[Candidate]) -> None:
    if not candidates:
        print("No upstream fix candidates.")
        return
    clean = sum(1 for c in candidates if c.applies_cleanly)
    print(f"{len(candidates)} upstream fix candidates, {clean} apply cleanly to classic.")
    print("App-code fixes first. Take one with: git cherry-pick -x <sha>\n")
    print(f"{'SHA':<12} {'DATE':<10} {'APPLIES':<8} {'FILES':>5}  TITLE")
    for c in candidates:
        applies = "clean" if c.applies_cleanly else "conflict"
        app = "" if c.touches_app_code else "  [tooling]"
        print(f"{c.sha[:12]:<12} {c.date:<10} {applies:<8} {len(c.files):>5}  {c.title}{app}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--no-fetch", action="store_true", help="use the existing upstream ref without fetching")
    parser.add_argument("--since", help="only commits after this date (git date syntax)")
    parser.add_argument("--json", action="store_true", help="print JSON instead of a table")
    parser.add_argument("--repo", type=Path, default=REPO_ROOT, help=argparse.SUPPRESS)
    parser.add_argument("--upstream-ref", default="upstream/main", help="upstream ref (default upstream/main)")
    parser.add_argument("--base-branch", default="classic", help="branch fixes would land on (default classic)")
    parser.add_argument("--skip-file", type=Path, default=DEFAULT_SKIP_FILE, help="SHAs to leave out, one per line")
    args = parser.parse_args(argv)

    if not args.no_fetch:
        remote = args.upstream_ref.split("/", 1)[0]
        git(args.repo, "fetch", "--quiet", remote)

    candidates = find_candidates(args.repo, args.base_branch, args.upstream_ref, args.skip_file, args.since)
    if args.json:
        print(json.dumps([asdict(c) for c in candidates], indent=2))
    else:
        print_table(candidates)
    return 0


if __name__ == "__main__":
    sys.exit(main())
