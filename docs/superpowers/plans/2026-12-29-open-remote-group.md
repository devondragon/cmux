# Open a Remote Group Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One click opens a paired Mac's whole workspace group on the laptop, and that group then follows the host (DMX-19, GitHub #39).

**Architecture:** A followed group is an ordinary `WorkspaceGroup` with a small saved record of which host group it follows. A pure planner in `CmuxWorkspaces` compares that record, the local group and the host's current list, and returns what to change. A follower in `Sources/RemoteMac` runs the planner whenever a paired host's list changes and applies the result, one change at a time per host.

**Tech Stack:** Swift 6.0, SwiftUI and AppKit, SwiftPM, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-29-open-remote-group-design.md`. Read it with this plan. Where they differ, the spec wins.

## Global Constraints

- Branch `feature/DMX-19-open-remote-workspace-group`, PR into `classic`. Never merge `main` or `upstream/main`. Pass `origin/classic` as the base ref.
- No Co-Authored-By or other attribution lines. Commits, docs and the PR are public: no work details, real host names or addresses.
- macOS 14.0 deployment target, Swift 6.0 syntax. No new third-party dependency.
- New logic in new files, one type per file. Edits to upstream files are small and marked `// Fork:`.
- No locks, Combine, singletons, namespace enums or free functions in new code. No sleep to let state settle. DocC on public package symbols.
- User-facing strings use `String(localized:defaultValue:)` in all 9 macOS locales (`scripts/localize-changes --base origin/classic`). No em dashes.
- Following does no work when no group is followed.
- Nothing the laptop does to a followed group may close anything on the host. Nothing but `+`, New Workspace and their commands may make anything there.
- iPhones and My Devices behave as before.
- An older dmux must still read the session and the saved groups.
- Never disable or loosen a test. Never quit, kill or replace official cmux or dmux. No bare `xcodebuild`.
- New `Sources/` files: `scripts/wire-app-sources.py`, then `scripts/normalize-pbxproj.py`. New `cmuxTests/` files: `scripts/sync-test-wiring`. Check `Package.resolved` for unwanted changes before each commit.

Commands:

- PKG: `swift test --package-path Packages/macOS/<package> --filter <suite>`. Takes seconds.
- APP: `CMUX_DEV_BACKEND_MODE=local scripts/dmux/test-unit.sh -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/cmux-dmx19-tests" -only-testing:cmuxTests/<suite> test`. The first build takes about 25 minutes. Run one at a time, with several `-only-testing` flags. A run with zero tests is a failure. Suites inside `extension MobileHostAuthorizationTests` run with `-only-testing:cmuxTests/MobileHostAuthorizationTests`.

Every task: write its tests, see them fail for the stated reason, commit them, implement, run them and the listed older suites until they pass, commit.

## Review Focus

- The user closes a workspace of the group while the rest is still opening: it stays closed, and the others still open (Task 4).
- `+` is clicked twice quickly: two workspaces are made on the host, and each opens once here (Task 6).
- The host renames and ungroups at almost the same time, so its workspaces arrive without a group before the group is gone: the laptop's group keeps its members (Tasks 2 and 4).
- The laptop's window is full (`SessionPersistencePolicy.maxWorkspacesPerWindow`): what fits opens, and the message names the rest (Task 4).
- Two paired hosts have groups with the same name: each gets its own group here (Task 4).

## Decisions made while planning

- **When a list counts as current.** `DeviceLink.terminalList == .current` is set after a fetch on the current connection, and that fetch brings workspaces and groups together. Deltas after it are current too.
- **Workspaces and groups arrive as separate events.** Before the follower removes or closes anything, it calls `DeviceLink.fetchNow()` and plans again from the answer, which has both from one moment. No delay is needed.
- **Closed here** is worked out, not watched. A workspace that the record says was opened, that the host still has, and that isn't in the local group any more was closed or moved out by the user. This covers every way of closing one.
- **A host that lost its session.** The follower notes per connection whether a list had the group or any workspace the record knows. Until one did, nothing closes.
- **What a paired Mac's create request does with a group.** It takes the path of the host's own `workspace.group.new_workspace`, which already uses the group's placement and directory. The iPhone path isn't touched.
- **Entry points for new workspaces** ask one method first, `startWorkspaceOnHost(inFollowedGroup:of:)`. Only New Local Workspace doesn't ask.

## Files

| Where | New | Changed |
| --- | --- | --- |
| `Packages/macOS/CmuxWorkspaces` | `FollowedGroups/FollowedGroup`, `HostGroupList`, `FollowedGroupView`, `FollowedGroupPlan`; `Coordinators/WorkspaceGroupCoordinator+Following` | `WorkspaceGroup`, `SavedWorkspaceGroupContents`, `SavedWorkspaceGroupListing`, `SavedWorkspaceGroupStore` |
| `Packages/macOS/CmuxRemoteMac` | | `RemoteMacRequestRules` |
| `Sources/RemoteMac` | `RemoteMacGroupFollower`, `RemoteMacGroupOpening`, `HostGroupList+Mirror`, `FollowedGroupView+TabManager`, `RemoteMacGroupWorkspaceStarter`, `TerminalController+PairedMacWorkspaceCreate`, `StartupRestoreGate` | `RemoteMacHosts`, `RemoteMacHostList`, `RemoteMacConnectModel`, the Connect views, `AppDelegate+RemoteMac` |
| Upstream files | | `SessionPersistence`, `TabManager`, `AppDelegate`, `SurfaceSocketCommands`, `VerticalTabsSidebar+WorkspaceGroups`, `DeviceSurfaceProvider+Mutations`, `SidebarWorkspaceGroupDialogs`, the group socket commands |
| `cmuxTests` | `RemoteMacGroupTests`, `RemoteMacGroupWorkspaceTests`, `FollowedGroupPersistenceTests` | `RemoteMacConnectModelTests`, `RemoteMacTestHostList` |

---

### Task 1: The record of a followed group

**Files:** Create `FollowedGroup.swift`, `WorkspaceGroupCoordinator+Following.swift`. Modify `WorkspaceGroup.swift`, `Sources/SessionPersistence.swift` (`SessionWorkspaceGroupSnapshot`), `Sources/TabManager.swift` (the three places that map `keepsSortedByName`), `Sources/SavedWorkspaceGroups/TabManager+SavedGroupSnapshot.swift` and `+SavedGroupRestore.swift`. Tests: `FollowedGroupOrderTests` (package), `cmuxTests/FollowedGroupPersistenceTests`.

**Interfaces, produces:**

```swift
public struct FollowedGroup: Codable, Equatable, Sendable {
    public let hostID: String          // RemoteMacID.hex
    public let groupID: String         // as the host sent it
    public var name: String            // the last name, icon, header and order from the host
    public var icon: String?
    public var header: String?
    public var order: [String]         // remote workspace IDs
    public var opened: Set<String>     // opened here since, and not closed by the host
    public var dismissed: Set<String>  // closed or moved out here
}
// WorkspaceGroup and SessionWorkspaceGroupSnapshot: `var follows: FollowedGroup?`, nil by default

extension WorkspaceGroupCoordinator {
    public func setFollowedGroup(groupId: UUID, _ follows: FollowedGroup?)
    /// Puts these members into this order in the places they have now. Other members keep theirs. The header stays first.
    public func arrangeMembers(groupId: UUID, order: [UUID])
    /// Makes the next member the header if `workspaceId` is it. Returns false when there is no other member.
    public func handOverHeader(from workspaceId: UUID) -> Bool
}
// TabManager forwards all three under the same names.
```

- [ ] **Step 1: Write the failing tests.** Order, with members `[H, a, L, b, c]` where `L` is local: `arrangeMembers(order: [c, a, b])` gives `[H, c, L, a, b]`. With `keepsSortedByName` on, `arrangeMembers` changes nothing and the option stays on. `arrangeMembers` ignores IDs that aren't members. `handOverHeader(from: H)` makes `a` the header and keeps the group; for a lone member it returns false. Persistence: a group with `follows` comes back equal after a session snapshot, after a saved copy, and from Recently Closed; a snapshot JSON without the key decodes with `follows == nil`; a snapshot JSON with it decodes with a struct that lacks the key (an older dmux). `ungroupWorkspaceGroup` leaves no record behind.
- [ ] **Step 2: Run them.** PKG `CmuxWorkspaces` `FollowedGroupOrderTests`, APP `FollowedGroupPersistenceTests`. Expected: compile errors for the missing names. Add empty stubs, then see the assertions fail.
- [ ] **Step 3: Implement.** Arrange through the model's existing `arrangeMembers(of:_:)` in `WorkspacesModel+GroupSorting.swift`, made internal, and publish the moves as `publishMoves` in `+Sorting` does.
- [ ] **Step 4: Run them again**, with all of `CmuxWorkspaces` and the APP suites whose names start with `SavedWorkspaceGroup`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: remember which host group a group follows`.

### Task 2: The planner

**Files:** Create `HostGroupList.swift`, `FollowedGroupView.swift`, `FollowedGroupPlan.swift` in `CmuxWorkspaces/FollowedGroups/`. Test: `FollowedGroupPlanTests`.

**Interfaces, consumes:** `FollowedGroup`. **Produces:**

```swift
public struct HostGroupList: Equatable, Sendable {
    public struct Group: Equatable, Sendable { public let name: String; public let icon: String?; public let header: String? }
    public struct Workspace: Equatable, Sendable { public let id: String; public let groupID: String?; public let hasTerminals: Bool }
    public let group: Group?             // nil when the host doesn't list it
    public let workspaces: [Workspace]   // all of the host's, in its order
}
public struct FollowedGroupView: Equatable, Sendable {
    public let members: [String]         // remote members of the local group, in its order
    public let joinable: Set<String>     // open in the same window, in no group
    public let elsewhere: Set<String>    // open in another group or window
}
public struct FollowedGroupPlan: Equatable, Sendable {
    public var record: FollowedGroup
    public var name: String?             // nil: leave it
    public var icon: String??            // nil: leave it
    public var header: String?
    public var opens: [String]           // in host order
    public var joins: [String]
    public var leaves: [String]          // stay open, leave the group
    public var closes: [String]
    public var order: [String]           // the wanted order of all remote members afterwards
    public var removesAnything: Bool { get }   // leaves or closes
    public init(record: FollowedGroup, list: HostGroupList, view: FollowedGroupView, hasSeenGroup: Bool)
}
```

- [ ] **Step 1: Write the failing tests**, one per rule. `record` opened `a, b, c` in order `a, b, c`:
  - Nothing changed: no opens, joins, leaves or closes, `name == nil`, `header == nil`, `order == view.members`, record unchanged.
  - The host adds `d` after `a`: `opens == ["d"]`, `order == ["a", "d", "b", "c"]`. The record doesn't have `d` in `opened` (the follower adds it once it is open).
  - `d` has no terminals: not opened. Once it has one: opened.
  - `b` isn't in `view.members`, and the host has it: `dismissed == ["b"]`, not opened, not joined even when it is in `joinable`.
  - `b` is in `dismissed` and also in `view.members`: it leaves `dismissed` and is in `opened`.
  - `b` is listed without a group: `leaves == ["b"]`. `b` isn't listed: `closes == ["b"]`, and it leaves `opened`. If it is listed again later, it is in `opens`.
  - `d` in `joinable`: `joins == ["d"]`. `d` in `elsewhere`: neither.
  - The host's name differs from `record.name`: `name` is the host's. The same name as in the record: nil, whatever the local one is. The same for icon and header. A header that isn't open here: nil, and the record keeps the old one.
  - The host's order of known workspaces changed: `order` is the host's. Unchanged, with a local order `c, a, b`: `order == ["c", "a", "b"]`.
  - `group == nil`, all workspaces listed without a group: nothing leaves. With `b` missing: only `closes == ["b"]`.
  - `hasSeenGroup == false` and neither the group nor `a, b, c` listed: an empty plan.
  - A workspace whose `groupID` is the followed one while `group == nil`: nothing changes for it.
- [ ] **Step 2: Run.** PKG `FollowedGroupPlanTests`. Expected: FAIL.
- [ ] **Step 3: Implement** `init`. No I/O and no app types.
- [ ] **Step 4: Run again.** Expected: PASS.
- [ ] **Step 5: Commit** `feat: plan what a followed group has to change`.

### Task 3: The host's side

**Files:** Create `TerminalController+PairedMacWorkspaceCreate.swift`, `StartupRestoreGate.swift`. Modify `RemoteMacRequestRules.swift`, `MobileHostService.swift` (one branch in the paired path), `AppDelegate.swift` (`didAttemptStartupSessionRestore`), `AppDelegate+RemoteMac.swift`, `RemoteMacController.swift`, `docs/security/threat-model.md`. Tests: `RemoteMacRequestRulesTests`, `RemoteMacHostTests`, `RemoteMacGroupWorkspaceTests` (new, host part).

**Interfaces, produces:**

```swift
// Allowlist: "workspace.create": ["title", "focus", "group_id"]
extension TerminalController {
    /// Makes a workspace in one of this Mac's groups, as `workspace.group.new_workspace` does. Same answer as `workspace.create`.
    func createWorkspaceForPairedMac(params: [String: Any]) -> V2CallResult
}
@MainActor final class StartupRestoreGate { func open(); func wait() async }   // open() may come first or twice
// RemoteMacController.start(whenHostIsReady: @escaping @MainActor () async -> Void)
```

- [ ] **Step 1: Write the failing tests.**
  - The rules allow `workspace.create` with `title, focus, group_id`, and refuse it with `cwd`, `command`, `placement`, `group_placement` or `group_reference`.
  - A paired create with `group_id` puts the workspace in that group, in its header's directory, at the placement its own `+` would use, without selecting it, and answers with `created_workspace_id`.
  - An unknown `group_id`, one that isn't a string, and a group that itself follows another Mac: an error, and no new workspace. Without `group_id`: as before.
  - An iPhone's create with `group_id` still goes to the top (guards the older path).
  - A host whose gate is closed doesn't listen with the setting on. After `open()` it listens. The laptop's side starts at once either way.
- [ ] **Step 2: Run.** PKG `CmuxRemoteMac`, APP `MobileHostAuthorizationTests`. Expected: FAIL for the new cases only.
- [ ] **Step 3: Implement.** Call `controlCreateWorkspaceInGroup` for the group part. Open the gate from a `didSet` on `didAttemptStartupSessionRestore`, and at launch when no restore will be attempted. The threat model gets one sentence: a paired Mac can choose the group of a workspace it makes, and gains nothing it can't do in a terminal.
- [ ] **Step 4: Run again.** Expected: PASS.
- [ ] **Step 5: Commit** `feat: let a paired Mac make a workspace in a group`.

### Task 4: The follower

**Files:** Create `RemoteMacGroupFollower.swift`, `RemoteMacGroupOpening.swift`, `HostGroupList+Mirror.swift`, `FollowedGroupView+TabManager.swift`. Modify `RemoteMacHosts.swift`, `RemoteMacHostList.swift`, `SurfaceSocketCommands.swift` (`openExistingRemoteWorkspace` gets `host: SurfaceCatalog.NewWorkspaceHost = .app`). Test: `RemoteMacGroupTests` (new, in `extension MobileHostAuthorizationTests`, `.serialized, .exclusiveAppContext`, set up like `RemoteMacHostsTests`).

**Interfaces, consumes:** Tasks 1 and 2. **Produces:**

```swift
struct RemoteMacGroupOpening: Equatable { let groupID: UUID?; let failed: [String] }   // names, cleaned for display

@MainActor final class RemoteMacGroupFollower {
    init(catalog: SurfaceCatalog, managers: @escaping @MainActor () -> [TabManager])
    /// The host published something. Returns at once.
    func listChanged(on host: PairedHost, provider: DeviceSurfaceProvider)
    func connectionEnded(_ id: RemoteMacID)
    /// Opens the group, or selects it and brings back what was closed here.
    func open(groupID: String, on host: PairedHost, provider: DeviceSurfaceProvider, in manager: TabManager,
              progress: @escaping @MainActor (_ done: Int, _ total: Int) -> Void) async throws -> RemoteMacGroupOpening
    /// Opens one workspace of a followed group now, unless it is open. Used for `+` and for Open on a single workspace.
    func show(workspaceID: String, on host: PairedHost, provider: DeviceSurfaceProvider, select: Bool) async throws -> UUID
}
// RemoteMacHostList and RemoteMacHosts:
func openGroup(_ groupID: String, on id: RemoteMacID, progress: @escaping @MainActor (Int, Int) -> Void) async throws -> RemoteMacGroupOpening
// RemoteMacHosts.open(workspaceID:on:focus:) selects a workspace that is open already.
```

- [ ] **Step 1: Write the failing tests** with a real host over loopback:
  - Open a group of three with a split in one: the same names, order, header and split, one local group whose `follows` names the host and group, the header selected. An icon name that macOS doesn't know gives the default icon.
  - One of three fails: two open, `failed` has its name. All fail: an error, no group. A workspace without a terminal is left out, and the host has no new terminal. One is open already: no second copy, and it is in the group. A full window: what fits opens, the rest is in `failed`.
  - A workspace is closed here while the others open: it stays closed.
  - Each row of the spec's table, changed on the host while connected, and again while the host is away and then back.
  - The selection and the first responder don't change when a workspace arrives.
  - Closed here: it stays closed after a rename on the host, a reconnect and `laptop.restart()`. Open Group brings it back. So does Open for that workspace, into the group. The same after moving it out of the group or to another window here, where it stays.
  - The host closes a workspace that has a local shell added to its view: the shell and the workspace stay. The host closes the only workspace of a window: the window closes.
  - The host's header leaves the group, and the user moves the header out here: the group stays, with the next header.
  - The host ungroups: the local group and its members stay. It comes back under the same ID: it is followed again.
  - After a reconnect, a list without the group and its workspaces closes nothing. A later list with them is followed again.
  - Nothing here closes anything on the host: close a member, `deleteWorkspaceGroup`, close the window. Compare the host's panels before and after.
  - Removing the pairing here closes the remote members, keeps a local one, and clears `follows`. A removal by the host keeps the group.
  - Two hosts with groups of the same name give two groups.
  - Without a followed group, `listChanged` reads no window's tabs (count the calls to `managers`).
- [ ] **Step 2: Run.** APP `MobileHostAuthorizationTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** One task per host works through changes in order, and a change during the work causes one more pass. Order of a pass: plan; if `removesAnything`, `fetchNow()` and plan again; name and icon; joins and opens; leaves (after `handOverHeader`, and when that returns false the group ends with its last workspace); closes; header; `arrangeMembers`; store the record. Put an ID into `opened` right after its workspace joined the group, and read the local group again after every `await`. Close only the host's panes, as `RemoteMacHosts.closePanes(of:)` does, limited to one workspace. Create workspaces in the group's own window through the new `host` parameter. A failed open is logged without its name and stays out of `opened`.
- [ ] **Step 4: Run again**, with `DeviceTerminalMirrorTests`, `DockSessionPersistenceTests` and the `SavedWorkspaceGroup` suites. Expected: PASS.
- [ ] **Step 5: Commit** in parts: opening, following, single workspaces.

### Task 5: Open Group in the Connect window

**Files:** Modify `RemoteMacConnectModel.swift`, `RemoteMacConnectView.swift`, `RemoteMacConnectGroupView.swift`, `RemoteMacConnectRootView.swift`, `RemoteMacConnectRow.swift`. Tests: `RemoteMacConnectModelTests`, `RemoteMacTestHostList`.

**Interfaces, consumes:** `RemoteMacHostList.openGroup`. **Produces:** `RemoteMacConnectModel.openGroup(_ groupID: String, on host: RemoteMacID) async`, `openingGroup: (id: String, done: Int, total: Int)?` as a small `Equatable` struct.

- [ ] **Step 1: Write the failing tests.** `openGroup` reports progress and runs `onOpened` when nothing failed. With failures it keeps the window and shows one notice: "2 workspaces of Website couldn't be opened: docs, blog." With one: "docs of Website couldn't be opened." While a workspace or a group opens, no other can. A thrown error gives the same message as for a single workspace. The heading shows "3 workspaces", or "1 workspace".
- [ ] **Step 2: Run.** APP `MobileHostAuthorizationTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** The heading's columns line up with those of a workspace line. The button is "Open Group", its accessibility label "Open the group Website". While it opens, "2 of 5" replaces the button. Translate the strings with `skills/cmux-localization`.
- [ ] **Step 4: Run again.** Render the window with a group, one that is opening and one with failures, in light and dark, and look at the images. Expected: PASS, nothing cut off with long names.
- [ ] **Step 5: Commit** `feat: open a host's whole group from the Connect window`.

### Task 6: New workspaces in a followed group

**Files:** Create `RemoteMacGroupWorkspaceStarter.swift`. Modify `DeviceSurfaceProvider+Mutations.swift` (`createRemoteWorkspace(name:groupID:)`), `VerticalTabsSidebar+WorkspaceGroups.swift:477`, `AppDelegate.swift` (about 9115, 9794, 18266 and `performNewLocalWorkspaceAction`), `TerminalController+ControlWorkspaceGroupContext.swift`, `TerminalController+WorkspaceCreate.swift`. Test: `RemoteMacGroupWorkspaceTests`.

**Interfaces, consumes:** Task 3's request, `RemoteMacGroupFollower.show`. **Produces:**

```swift
extension AppDelegate {
    /// Starts making the workspace on the host. Returns false when the group follows no host group that is still there.
    func startWorkspaceOnHost(inFollowedGroup groupID: UUID, of manager: TabManager) -> Bool
}
@MainActor final class RemoteMacGroupWorkspaceStarter {
    func create(inFollowedGroup groupID: UUID, of manager: TabManager, title: String?, select: Bool) async throws -> UUID
}
```

- [ ] **Step 1: Write the failing tests.**
  - `+`, New Workspace in Group, Cmd-N with a member selected, and with the header selected: one new workspace on the host, in its group; one here, in the local group, selected. Nothing local is made.
  - Twice at once: two on the host, two here.
  - The host is away, refuses, or has an older version without `group_id`: a message that names the host, and nothing new on either side.
  - The host has ungrouped the group: `+` makes a local workspace.
  - New Local Workspace, a new browser workspace and a configured action stay local.
  - `workspace.group.new_workspace` and `workspace.create` with the group answer with the laptop's workspace ID, and select only if asked. With `placement`, `cwd`, `command`, `env`, `layout`, `description` or a reference they answer `invalid_params` and name the option, and nothing is made. The main thread isn't blocked while they wait, and they time out after 30 seconds.
- [ ] **Step 2: Run.** APP `MobileHostAuthorizationTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** Follow `DeviceWorkspaceCreationCoordinator` for the message, but don't share its key, because that drops a second click. For the socket, use the asynchronous reply path that `vm.workspace_open` uses.
- [ ] **Step 4: Run again**, with the existing suites for Cmd-N, group socket commands and `workspace.create`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: make new workspaces of a followed group on its host`.

### Task 7: Saved groups, deleting and documentation

**Files:** Modify `SavedWorkspaceGroupContents.swift`, `SavedWorkspaceGroupListing.swift`, `SavedWorkspaceGroupStore.swift` (a listing says which host group its copy follows), `SessionWindowSnapshot+SavedGroup.swift`, `SavedWorkspaceGroupOpenOperation.swift`, `RemoteMacGroupFollower.swift`, `SidebarWorkspaceGroupDialogs.swift` and its caller, `docs/workspace-groups.md`. Tests: `RemoteMacGroupTests`, `SavedWorkspaceGroupStoreTests`, `SavedWorkspaceGroupOpenTests`, `SavedWorkspaceGroupDeleteTests`.

**Interfaces, consumes:** Tasks 1 and 4. **Produces:** `SavedWorkspaceGroupContents.followedGroup: FollowedGroup?` and `SavedWorkspaceGroupListing.followedGroup: FollowedGroup?`, both nil by default.

- [ ] **Step 1: Write the failing tests.**
  - Close and Save Group on a followed group, then open it: every workspace comes back and fills in, and the group follows. In between, the host added one, closed one and renamed the group: all three are applied. Closing to save marks nothing as closed here, and closes nothing on the host.
  - It opens while the host is away: placeholders, and it follows after the connection. After unpairing: the tabs say so.
  - Open Group with a closed saved copy opens that copy under its own ID, with what was closed here. With a damaged copy it makes a new group.
  - A saved copy that is opened while another group follows the same host group has `follows == nil`.
  - An automatic save keeps the record. A copy without the key opens as an ordinary group.
  - Delete Group on a followed group says: "The remote workspaces keep running on Studio." With only local members it doesn't.
- [ ] **Step 2: Run.** PKG `CmuxWorkspaces`, APP `MobileHostAuthorizationTests` and the `SavedWorkspaceGroup` suites. Expected: FAIL.
- [ ] **Step 3: Implement.** Drop a second follower in `SavedWorkspaceGroupOpenOperation` where `droppingUsedKeys` drops a shared key. Document followed groups in `docs/workspace-groups.md`.
- [ ] **Step 4: Run again.** Expected: PASS.
- [ ] **Step 5: Commit** `feat: keep following a host's group after it was saved`.

### Task 8: Whole-feature check

- [ ] **Step 1: Measure.** With the test host, open a group of 20 workspaces with one terminal each. Record the time until all are in the group and until all show their text, and the time from a key to its echo in one terminal before, during and after. If the echo is more than 50 ms slower during or after, connect the terminals of a workspace only when it is first shown. Otherwise change nothing.
- [ ] **Step 2: Run everything.** All tests of the changed packages, the app suites from the tasks above plus every `Device*`, `MobileHost*` and `Dock*` suite, `python3 scripts/verify-local.py --affected origin/classic`, the localization audit, a tagged build and `scripts/dmux/build-and-install.sh --build-only`.
- [ ] **Step 3: Prepare the two-Mac test** from the spec's "By hand on two Macs" list, with copies of a tagged build under their own bundle IDs.
