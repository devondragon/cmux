# Find Hosts and Keep Awake Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The laptop finds the Macs it can pair with, and a host on power can stay awake (DMX-11, GitHub #19).

**Architecture:** `CmuxRemoteMac` gets a finder that merges Bonjour and Tailscale candidates and identifies each one through the existing dialer. `RemoteMacHost` announces itself while a code is open, and holds a second activity while the new setting, the listener and the power source agree. The pairing form shows the findings through its draft.

**Tech Stack:** Swift 6.0, SwiftUI, Network.framework, dns_sd, IOKit power sources, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-31-find-hosts-keep-awake-design.md`

## Global Constraints

- Branch `feature/DMX-11-find-hosts-keep-awake`, PR into `classic`. No attribution lines. Nothing private in commits, docs or the PR.
- macOS 14.0, Swift 6.0 syntax, no new third-party dependency. New types in new files, edits to upstream files marked `// Fork:`. No locks, Combine, singletons or namespace enums.
- Strings in all 9 macOS locales. DocC on public package symbols.
- Tests never search the real network, read the real power source or touch the user's settings.
- Never quit or replace official cmux or dmux. No bare `xcodebuild`.
- After new `Sources/` files: `scripts/wire-app-sources.py`, `scripts/normalize-pbxproj.py`. After new `cmuxTests/` files: `scripts/sync-test-wiring`.

Commands:

- PKG: `swift test --package-path Packages/macOS/<package> --filter <suite>`
- APP: `CMUX_DEV_BACKEND_MODE=local scripts/dmux/test-unit.sh -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/cmux-dmx11-tests" -only-testing:cmuxTests/<suite> test`

Every task: tests first, see them fail, implement, see them pass, commit.

## Review Focus

- The user types an address while a host is found: what they typed stays selected (Task 4).
- The code is used, canceled or expires: the announcement ends (Task 2).
- macOS refuses local network access at first and the user then allows it: the search and the announcement recover without reopening anything (Tasks 1 and 2).
- Tailscale isn't installed, isn't running or prints something else: no error and no row (Task 1).
- The power cable is pulled and plugged in again while the host listens: the activity ends and begins again, and is never held twice (Task 3).

### Task 1: The finder

**Files:** in `Packages/macOS/CmuxRemoteMac`: create `Sources/CmuxRemoteMac/Discovery/{RemoteMacCandidate,RemoteMacFoundHost,RemoteMacFindings,RemoteMacFinder,RemoteMacLocalSearching,RemoteMacLocalSearch,RemoteMacTailscalePeers,RemoteMacPairingService}.swift`, `Tests/CmuxRemoteMacTests/{RemoteMacFinderTests,RemoteMacTailscalePeersTests,RemoteMacPairingServiceTests}.swift`; change `RemoteMacDialer`. In `CmuxCloud`: change `SystemTailscaleStatusProvider` and its tests.

**Produces:**

- `RemoteMacCandidate { name, address: RemoteMacAddress, source: RemoteMacFoundHost.Source }`
- `RemoteMacFoundHost: Identifiable { id: RemoteMacID, name, address, source (.localNetwork/.tailscale), showsCode }`
- `RemoteMacFindings { hosts: [RemoteMacFoundHost], isLocalNetworkDenied: Bool }`
- `protocol RemoteMacLocalSearching { func events() -> AsyncStream<RemoteMacLocalSearchEvent> }` with `.candidates([RemoteMacCandidate])`, `.isDenied(Bool)`
- `RemoteMacFinder(local:tailscaleStatus:clock:identify:).findings() -> AsyncStream<RemoteMacFindings>`; it ends with its consumer
- `RemoteMacDialer.identify(_ address: RemoteMacAddress) async throws -> RemoteMacID`
- `RemoteMacPairingService`: type `_dmux-pair._tcp`, TXT key `address`, a name of at most 63 UTF-8 bytes

- [ ] Tests for the peers: only online macOS devices with the `UserID` of `Self`; none with tags on either side; the IPv4 address; `HostName`, or else the first label of `DNSName`; damaged input and a stopped backend give none.
- [ ] Tests for the finder: found both ways gives one row with the Tailscale address, `showsCode` and the same position; this Mac is left out and not asked again; a candidate that doesn't answer is tried again after 10 seconds and one that did isn't; at most 10 hosts; `isLocalNetworkDenied` follows; ending the stream ends the search.
- [ ] Test for the dialer: `identify` returns the host's ID, and the host serves nobody and gets no message.
- [ ] Test for `CmuxCloud`: the provider runs `/usr/bin/env TAILSCALE_BE_CLI=1 <program> status --json`. Without that variable the app's program tries to open its window and prints no JSON.
- [ ] Implement. The browser starts again 5 seconds after it fails or waits.

### Task 2: The announcement

**Files:** `PairingOffers`, `RemoteMacSubscribers`; create `Discovery/RemoteMacAnnouncer.swift`; `RemoteMacHost`, `RemoteMacController`, `RemoteMacTestHost`, `RemoteMacHostTests`, `Resources/Info.plist` (`NSBonjourServices`).

**Produces:** `PairingOffers.isOpen() -> AsyncStream<Bool>` (the current value, then changes, including expiry); `RemoteMacAnnouncer.announce(name:address:) async`, which runs until canceled and tries again 5 seconds after an error; `RemoteMacHost` parameter `announce: @MainActor (_ name: String, _ port: UInt16) -> @MainActor () -> Void`.

- [ ] Tests for the offers: open after `start`, closed after `cancel`, a right proof and expiry; a wrong proof changes nothing; a new code restarts the time.
- [ ] Tests for the host: nothing is announced without a code; the announcement has the listener's port; it ends when the code is canceled, when a Mac pairs, and when the setting is turned off; a changed port replaces it.
- [ ] A live test of announcer and browser under a service type of its own, run by hand and not part of the suite.
- [ ] Implement.

### Task 3: Keep awake

**Files:** create `Sources/RemoteMac/RemoteMacPowerSource.swift`; `RemoteMacPreferences`, `RemoteMacHost`, `RemoteMacController`, `RemoteMacSettingsSource`; in `CmuxSettingsUI` the section, snapshot, actions, search entries and strings; tests of each.

**Produces:** `RemoteMacPreferences.keepsAwake` (key `remoteMac.keepsAwake`, default false); `RemoteMacHost.keepsAwake`, `setKeepsAwake(_:)`, parameters `power: @Sendable () -> AsyncStream<Bool>` and `preventSleep` (shaped like the App Nap closure, which becomes `avoidAppNap`); snapshot `keepsAwake`; action `setKeepsAwake: (Bool) -> Void`.

- [ ] Tests: the activity is held only with the setting, the listener and power all on, for each of the three turned off and on again; the setting is saved and off by default; the page shows it, and disables it while connections are off.
- [ ] Implement with `.idleSystemSleepDisabled`. A UPS running on its battery doesn't count as power.

### Task 4: The pairing form

**Files:** `RemoteMacHosts` (`findHosts()`, `Entry.needsPairing`, parameter `makeFinder`, which finds nothing by default), `RemoteMacHostList`, `RemoteMacDialing`, `RemoteMacPairingDraft`, `RemoteMacConnectModel`, `RemoteMacPairingForm`, `RemoteMacConnectRootView`, strings; `RemoteMacConnectModelTests`, test host list and dialer.

**Produces:** `RemoteMacPairingDraft.findings`, `.choice` (`.automatic`, `.found(RemoteMacID)`, `.address`), `.selectedHost: RemoteMacFoundHost?`.

- [ ] Tests: a found host pairs with only a code; automatic selection prefers a Mac that shows a code; a typed address or an explicit choice stays; a paired host is left out unless it needs pairing again; opening the window searches nothing; closing the form, a cancel and a pairing end the search; messages name a found host by its name.
- [ ] Implement. Show the address after the source when two rows have the same name.

### Task 5: Documentation and the whole feature

- [ ] README, `docs/security/threat-model.md`, `docs/managed-device-policies.md`.
- [ ] Localization audit, `python3 scripts/verify-local.py --affected origin/classic`, all remote Mac suites.
- [ ] Try both sides on this Mac with an isolated copy: the announcement, the list, pairing, and `pmset -g assertions`.
- [ ] Independent review of the branch, fixes, then the PR.
