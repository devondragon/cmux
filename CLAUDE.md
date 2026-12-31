# cmux agent notes

## Fork notes (devondragon/cmux)

This repository is a personal fork that keeps the cmux 0.x line (pre-2.0) alive.
These notes take precedence over the upstream rules below wherever they conflict.

- Base all work on `classic`, the default branch. It starts at upstream tag
  `v0.65.2.2`. Branch from `classic` and open PRs into `classic`.
- `main` mirrors upstream manaflow-ai/cmux and carries the 2.0 direction. Never
  merge `main` or `upstream/main` into `classic`, and do not run
  `scripts/merge-main.sh`, which merges main into the current branch.
- To take an upstream fix, run `scripts/dmux/find-upstream-fixes.py` to list
  candidates and whether each applies cleanly (`--all-app` adds app commits whose
  title does not say "fix"), then `git cherry-pick -x <sha>`
  onto a branch off `classic`. Record fixes you decide not to take in
  `scripts/dmux/upstream-skipped.txt`. The `upstream` remote is fetch-only and
  fetches only `main`. Test: `python3 tests/test_dmux_find_upstream_fixes.py`.
- Where tooling takes a base ref, pass `origin/classic` instead of `origin/main`,
  for example `python3 scripts/verify-local.py --affected origin/classic`.
- Upstream team process does not apply here: the cmuxterm-hq fleet and its links,
  `dev-build` and `full-ci` labels, `gh-merge-green`, the review-subagent merge gate,
  merge freezes, CLA Assistant, searching or crediting upstream PRs, and
  `cmux notify`. Merging into `classic` is the fork owner's call.
- Still follow: scoped local verification, tagged dev builds, never touching the
  running `/Applications/cmux.app`, Swift 6.0 compatibility, localization, the
  test-wiring rules and the area skills.
- The fork ships as **dmux** (`com.devondragon.dmux`, see `DmuxIdentity` in
  CmuxFoundation), installed at `/Applications/dmux.app` beside official cmux.
  The app treats that id as an isolated, locally built channel: its own socket
  (`/tmp/cmux-staging-dmux.sock`), no upstream updates, its own settings file
  (`~/.config/dmux/cmux.json`). Build and install with
  `scripts/dmux/build-and-install.sh`; import the official app's state once with
  `scripts/dmux/import-from-cmux.sh`. Never quit or replace the official app or
  dmux for the user; the scripts refuse to run while they are open.
- Releases (notarized DMG, own update feed) are made with `scripts/dmux/release.sh`;
  see [docs/dmux-releases.md](docs/dmux-releases.md). `publish` needs the user's
  explicit yes. Never push a tag that starts with `v`.
- `cmux ssh` needs `cmux-tui`, built from this repository by
  `scripts/dmux/build-cmux-tui.sh` for releases and local builds. A commit that
  changes `cmux-tui`, `ghostty` or that script means a new build of about 15 minutes. Building it
  on this Mac is fine; `cmux-tui/AGENTS.md` forbids it for upstream only. Test:
  `python3 tests/test_dmux_build_cmux_tui.py`.
- The team that signs dmux is `DmuxIdentity.teamIdentifier` in Swift and
  `scripts/dmux/signing-identity.sh --team` for scripts. Tests compare the two:
  `python3 tests/test_dmux_apply_identity.py` and
  `python3 tests/test_dmux_signing_identity.py`.
- Run app tests with `scripts/dmux/test-unit.sh`, which takes the arguments of
  `scripts/test-unit.sh`. It signs the test app with the Developer ID
  certificate, so macOS doesn't ask for folder and privacy access again after
  every build.
- Windows of app tests are invisible; `TEST_RUNNER_CMUX_SHOW_TEST_WINDOWS=1` shows them.
- Fork code changes are marked with a `// Fork:` comment. Keep them small and
  local so upstream cherry-picks apply cleanly.

## Upstream notes

Keep repo-wide decisions here; procedures belong in [CONTRIBUTING.md](CONTRIBUTING.md),
[area instructions](#area-instructions) and [task skills](skills/README.md).
Read the matching skill before changing an area, then only the references needed.

**Manaflow AI team members and their agents:** read the private [cmuxterm-hq CLAUDE.md](https://github.com/manaflow-ai/cmuxterm-hq/blob/main/CLAUDE.md) and [AGENTS.md](https://github.com/manaflow-ai/cmuxterm-hq/blob/main/AGENTS.md) before fleet or CI work. They are the entry point for fleet builds, CI routing, agent coordination, and landing rules. Start fleet work at [Fleet and CI: start here](https://github.com/manaflow-ai/cmuxterm-hq/blob/main/build-fleet/FLEET-AND-CI.md). External contributors can ignore this block; those links return 404 for them.

## Verification and isolation

- Before committing, setup or a native build, [choose scoped verification](skills/cmux-testing/references/local-vs-ci-validation.md).
  Start with `python3 scripts/verify-local.py`; docs and portable tooling need no app build.
  Run repository commands only in a [trusted checkout](docs/contributor-verification.md#trust-boundary),
  including `verify-local.py --help`, `--list` and `--repo`. Push does not run checks for you.
- Use [CONTRIBUTING.md](CONTRIBUTING.md#getting-started) for setup. Outside cmuxterm-hq-created
  checkouts, set `CMUX_DEV_BACKEND_MODE=local` for dev builds. Follow [tagged builds](skills/cmux-dev-workflow/references/tagged-builds.md)
  for commands and cache reuse; team fleet tasks start at
  [Fleet and CI: start here](https://github.com/manaflow-ai/cmuxterm-hq/blob/main/build-fleet/FLEET-AND-CI.md).
  Never use bare `xcodebuild` or an untagged `cmux DEV.app`. Clean up only your own tags.
- A same-repo app PR gets a fleet dogfood build and link comment only while it has the
  `dev-build` label. Add it when someone will dogfood the PR, not by default; under load
  the fleet builds the newest push, and the comment says how to build a skipped commit.
- Never quit, kill, relaunch, replace or launch-profile the user's running cmux
  (`/Applications/cmux.app`, `com.cmuxterm.app`), including through a Release build or
  another bundle with that ID. Never set `CMUX_ALLOW_REPLACING_RUNNING_CMUX`; only the
  user may. Reproduce in a tagged build and attach profiling to its PID.
- Dogfood through `CMUX_TAG=<tag> scripts/cmux-debug-cli.sh`, never `/tmp/cmux-cli`.
  Never report raw `.app` paths or `file://` URLs.
- App-linked code (`Sources/`, `CLI/`, `TunnelExtension/` and their packages) must
  remain [Swift 6.0 compatible](skills/cmux-architecture/references/swift-6-0-compatibility.md).

## Area instructions

Read these before working in their scope; nested files may not load automatically:

- `ios/` or `Packages/iOS/`: [ios/AGENTS.md](ios/AGENTS.md).
- `web/` or any cmux Cloud database work: [web/AGENTS.md](web/AGENTS.md).
- `cmux-tui/`: [cmux-tui/AGENTS.md](cmux-tui/AGENTS.md).

## Contributions and publication

Before fixing a bug or adding a feature, search open upstream PRs by symptom or
issue number. Prefer landing an outside contributor's existing PR; push fixups
only when maintainer edits are allowed, and explain the changes. If using their
approach in your own PR, credit them in every such commit with `Co-authored-by`
using their commit email, link your PR from theirs and thank them. Let a human
close it; never close an outside PR without a human-written explanation.

The server directories listed in [LICENSE](LICENSE) (`web/`, `workers/ci-artifacts/`,
`workers/iroh-v2/`, `workers/presence/`, `services/iroh-relay-minter/`,
`cmux-tui/relays/cloudflare-do/`) use the Business Source License, which needs
every outside author's CLA grant. Do not merge a PR that changes those
directories while CLA Assistant is red, and do not copy an outside
contributor's work there under a `Co-authored-by` trailer unless that person
has signed the CLA. Keep code that ships in the macOS or iOS app out of those
directories.

Read [STYLE.md](STYLE.md) before drafting or revising issues, PR descriptions,
RFCs or progress updates. Fill the PR's `## Changelog` section with one
`Added`/`Changed`/`Fixed`/`Removed` line for user-visible changes, otherwise `none`.
Do not edit `CHANGELOG.md` in feature PRs; release tooling owns it.

## CI, review and merge

- Commit the failing behavioral regression before its fix; record the same
  focused command's red and green results ([testing policy](skills/cmux-testing/SKILL.md#reproduce-and-repair)).
- Check executed tests on the current SHA; green skipped jobs do not establish coverage.
  Add `full-ci` only for a user-requested or agreed broad validation plan,
  naming the extra lanes and why ([CI coverage](skills/cmux-testing/references/pr-ci-coverage.md)).
- Keep branches current locally with `scripts/merge-main.sh`; follow
  [the merge-main guide](docs/ci/merge-main.md) and never force-push over its merge.
- A first implementation pass ends with passed scoped verification and an open PR;
  do not watch CI or run speculative reviews by default.
- Before merging, use a [review subagent](skills/cmux-review/SKILL.md), correctness
  first; a second model is not a review gate. Wait for checks relevant to the
  change; disclose skipped verification on the PR. `main` is nightly: fix forward,
  do not revert.
- App/runtime/UI merges require the user’s explicit approval after dogfood **or a direct merge directive**
  (`merge`, `merge it`, `auto-merge`; not `finish`, `lgtm` or `ship it`). Follow
  [dogfood, re-dogfood and merge receipts](skills/cmux-review/SKILL.md#dogfood-and-merge).
  Notify with `cmux notify` when a socket is available.

## Implementation rules by task

Use these existing owners instead of duplicating their checklists here:

| Touching | Read before editing |
| --- | --- |
| Typing paths, SwiftUI list/store boundaries, rendering, find layering, UTTypes or OS-specific bugs | [cmux-debugging](skills/cmux-debugging/SKILL.md) |
| Packages, workspace groups, lockfiles or feature flags | [cmux-architecture](skills/cmux-architecture/SKILL.md) |
| Submodules or GhosttyKit | [cmux-ghostty](skills/cmux-ghostty/SKILL.md) |
| User-facing strings, docs or help | [cmux-localization](skills/cmux-localization/SKILL.md); report the localization audit |
| New cmux shortcuts | [cmux-keyboard-shortcuts](skills/cmux-keyboard-shortcuts/SKILL.md) |
| Tests or target wiring | [cmux-testing](skills/cmux-testing/SKILL.md); run `scripts/sync-test-wiring` after adding, renaming or deleting a `cmuxTests/` file |
| Multiple entrypoints or a bug that tests previously missed | [cmux-shared-behavior](skills/cmux-shared-behavior/SKILL.md); share action/mutation paths, verify every entrypoint, and cover the missed repro |

## Remote CLI relay

For v2 socket methods and remote CLI changes, read [relay authorization](skills/cmux-socket-policy/references/remote-relay-authorization.md).
`RemoteRelayCommandPolicy` defaults to deny. Allowlist only for a needed remote
flow, scoped to the session's objects; command-bearing params stay denied on
every method. The PR must analyze local command/content
execution, access to unowned objects and local-state exposure, and include the
required policy tests and ID scoping. Unsafe local effects must be redesigned.
Never allowlist terminal spawn/respawn without live verification that it executes
on the remote host. An allowlist addition without this analysis blocks review.
