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
import shutil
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
SHA = re.compile(r"^[0-9a-f]{7,40}$")
GITLINK_MODE = "160000"


@dataclass
class Candidate:
    sha: str
    date: str
    title: str
    files: list[str]
    added_files: int
    touches_app_code: bool
    touches_submodule: bool
    # "clean", "conflict", or "already-applied" (the pick changes nothing).
    status: str = ""


def is_fix_title(title: str) -> bool:
    """Whether a commit title reads like a fix ("Fix ...", "fix(cli): ...", "fixes ...")."""
    return FIX_TITLE.search(title) is not None


def is_candidate(changes: list[tuple[str, str]], classic_files: set[str]) -> bool:
    """Every modified or deleted path exists on classic, at least one of them is
    outside CI/web/docs, and added files (usually new tests) are allowed."""
    existing = [path for status, path in changes if status != "A"]
    if not existing or not all(path in classic_files for path in existing):
        return False
    return not all(path.startswith(EXCLUDED_PREFIXES) for path in existing)


def git(repo: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", "-C", str(repo), *args], check=check, capture_output=True, text=True)


def read_skip_list(path: Path) -> set[str]:
    """SHAs (7 to 40 hex characters) from the first token of each line."""
    if not path.exists():
        return set()
    shas = set()
    for number, line in enumerate(path.read_text().splitlines(), start=1):
        tokens = line.split("#", 1)[0].split()
        if not tokens:
            continue
        if SHA.match(tokens[0].lower()):
            shas.add(tokens[0].lower())
        else:
            print(f"warning: {path}:{number}: not a 7-40 character SHA, ignored: {tokens[0]}", file=sys.stderr)
    return shas


def matches_any(sha: str, prefixes: set[str]) -> bool:
    return any(sha.startswith(prefix) for prefix in prefixes)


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


def commit_changes(repo: Path, sha: str) -> tuple[list[tuple[str, str]], bool]:
    """(status, path) pairs with renames split into delete + add, and whether
    any change is a submodule (gitlink) pin."""
    output = git(repo, "diff-tree", "--no-commit-id", "-r", "--raw", "--no-renames", sha).stdout
    changes = []
    touches_submodule = False
    for line in output.splitlines():
        if not line.startswith(":"):
            continue
        meta, path = line.split("\t", 1)
        old_mode, new_mode, _, _, status = meta[1:].split()
        touches_submodule = touches_submodule or GITLINK_MODE in (old_mode, new_mode)
        changes.append((status[0], path))
    return changes, touches_submodule


def try_cherry_picks(repo: Path, base: str, candidates: list[Candidate]) -> None:
    """Set `status` on each candidate using a throwaway worktree of `base`."""
    if not candidates:
        return
    parent = Path(tempfile.mkdtemp(prefix="dmux-upstream-fixes-"))
    worktree = parent / "classic"
    try:
        git(repo, "worktree", "add", "--quiet", "--detach", str(worktree), base)
        for candidate in candidates:
            result = git(worktree, "cherry-pick", "--no-commit", candidate.sha, check=False)
            if result.returncode != 0:
                candidate.status = "conflict"
            elif git(worktree, "diff", "--cached", "--quiet", "HEAD", check=False).returncode == 0:
                candidate.status = "already-applied"
            else:
                candidate.status = "clean"
            git(worktree, "cherry-pick", "--quit", check=False)
            git(worktree, "reset", "--quiet", "--hard", "HEAD")
            git(worktree, "clean", "-fdq")
    finally:
        if worktree.exists():
            removed = git(repo, "worktree", "remove", "--force", str(worktree), check=False)
            if removed.returncode != 0:
                print(f"warning: could not remove temporary worktree {worktree}: {removed.stderr.strip()}", file=sys.stderr)
        git(repo, "worktree", "prune", check=False)
        shutil.rmtree(parent, ignore_errors=True)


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
        changes, touches_submodule = commit_changes(repo, sha)
        if not is_candidate(changes, classic_files):
            continue
        paths = [path for _, path in changes]
        candidates.append(Candidate(
            sha=sha,
            date=date,
            title=title,
            files=paths,
            added_files=sum(1 for status, _ in changes if status == "A"),
            touches_app_code=any(path.startswith(APP_PREFIXES) for path in paths),
            touches_submodule=touches_submodule,
        ))
    try_cherry_picks(repo, base, candidates)
    order = {"clean": 0, "conflict": 1, "already-applied": 2}
    candidates.sort(key=lambda c: (not c.touches_app_code, order.get(c.status, 3), c.date))
    return candidates


def print_table(candidates: list[Candidate]) -> None:
    if not candidates:
        print("No upstream fix candidates.")
        return
    clean = sum(1 for c in candidates if c.status == "clean")
    print(f"{len(candidates)} upstream fix candidates, {clean} apply cleanly to classic (each tried alone).")
    print("App-code fixes first. Take one with: git cherry-pick -x <sha>\n")
    print(f"{'SHA':<12} {'DATE':<10} {'STATUS':<15} {'FILES':>9}  TITLE")
    for c in candidates:
        files = f"{len(c.files)}" + (f" (+{c.added_files} new)" if c.added_files else "")
        flags = ("" if c.touches_app_code else "  [tooling]") + ("  [submodule]" if c.touches_submodule else "")
        print(f"{c.sha[:12]:<12} {c.date:<10} {c.status:<15} {files:>9}  {c.title}{flags}")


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

    try:
        if not args.no_fetch and "/" in args.upstream_ref:
            remote = args.upstream_ref.split("/", 1)[0]
            git(args.repo, "fetch", "--quiet", remote)
        candidates = find_candidates(args.repo, args.base_branch, args.upstream_ref, args.skip_file, args.since)
    except subprocess.CalledProcessError as error:
        command = " ".join(error.cmd if isinstance(error.cmd, list) else [str(error.cmd)])
        print(f"error: `{command}` failed: {(error.stderr or '').strip()}", file=sys.stderr)
        return 1
    if args.json:
        print(json.dumps([asdict(c) for c in candidates], indent=2))
    else:
        print_table(candidates)
    return 0


if __name__ == "__main__":
    sys.exit(main())
