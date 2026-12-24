# Saved Workspace Groups Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close a sidebar workspace group in one action, keep it on disk, and reopen it days later in a new or current window with its agents asleep until viewed.

**Architecture:** A generic store actor in `CmuxWorkspaces` keeps one JSON file per group. A main-actor `SavedWorkspaceGroupController` in the app target runs the close and open flows, and every menu, palette, shortcut, socket and CLI entry calls it. New windows use the existing `createMainWindow(sessionWindowSnapshot:)`. The current window uses a new additive restore in a `TabManager` extension.

**Tech Stack:** Swift 6.0, SwiftUI and AppKit, SwiftPM packages, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-22-saved-workspace-groups-design.md`

## Global Constraints

- Branch `feature/dmx-6-saved-workspace-groups`, PR into `classic`. Never merge `main` or `upstream/main`. Pass `origin/classic` as the base ref.
- No Co-Authored-By or other attribution lines on commits or the PR.
- Issue, PR, commits and docs are public: no work details. "Tribe" is allowed as an example group name.
- New logic in new files, one type per file. Edits to existing files are small and marked `// Fork:`.
- Swift 6.0 compatible. No locks, Combine, singletons, namespace enums or free functions in new code. DocC on public package symbols.
- User-facing strings use `String(localized:defaultValue:)` with all 9 macOS locales. Run `scripts/localize-changes --base origin/classic`. No em dashes in strings.
- Menu titles: `Close and Save Group` (header menu), `Close and Save Workspace Group` and `Open Saved Workspace Group…` (File menu and palette).
- Files: `~/Library/Application Support/cmux/saved-workspace-groups-<bundle id>/<group id>.json`, mode 0600, folder 0700, atomic writes, format version 1.
- At most 128 workspaces per window (`SessionPersistencePolicy.maxWorkspacesPerWindow`).
- Never quit, kill or replace official cmux or dmux. Native builds are tagged and set `CMUX_DEV_BACKEND_MODE=local`. No bare `xcodebuild`.
- New `cmuxTests/` files: `scripts/sync-test-wiring`. New `Sources/` files: `scripts/wire-app-sources.py`, then `scripts/normalize-pbxproj.py`.

Test commands, called PKG and APP below:

- PKG: `swift test --package-path <package> --filter <suite>`
- APP: `CMUX_DEV_BACKEND_MODE=local ./scripts/test-unit.sh -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/cmux-dmx6-tests" -only-testing:cmuxTests/<suite> test`

The first APP build took about 25 minutes on earlier work. Package suites can run beside each other; APP runs share one DerivedData folder, so run one at a time. A run that executes zero tests is a failure.

## Review Focus

- A workspace dragged into the group while the save is being written: it stays open and ungrouped, and is not lost (Task 3).
- Close or Open triggered twice in quick succession: the second does nothing, with no duplicate group (Tasks 3 and 4).
- A project folder deleted while the group was away: the workspace still opens (Task 4).
- Two saved groups with the same name: both are listed, and the CLI asks for an ID (Tasks 1 and 6).
- The app quits after a group is reopened but before every workspace has been viewed: the unviewed agents are still saved as asleep (Task 2).

## File Map

| File | Responsibility |
| --- | --- |
| `Packages/macOS/CmuxWorkspaces/Sources/CmuxWorkspaces/SavedGroups/SavedWorkspaceGroup.swift` | File contents, generic over the snapshot |
| `.../SavedGroups/SavedWorkspaceGroupListing.swift` | One row of the saved list |
| `.../SavedGroups/SavedWorkspaceGroupStoreError.swift` | Store errors |
| `.../SavedGroups/SavedWorkspaceGroupStore.swift` | The actor |
| `Sources/SavedWorkspaceGroups/SavedWorkspaceGroupOpenPreparation.swift` | Puts agents to sleep in a snapshot about to be opened |
| `Sources/SavedWorkspaceGroups/Workspace+SavedGroupAgentHold.swift` | The hold on waking |
| `Sources/SavedWorkspaceGroups/SavedWorkspaceGroupBusyRule.swift` | Whether one tab counts as busy |
| `Sources/SavedWorkspaceGroups/SavedWorkspaceGroupCloseReview.swift` | What closing would stop or lose |
| `Sources/SavedWorkspaceGroups/TabManager+SavedGroupSnapshot.swift` | Review and snapshot of one group |
| `Sources/SavedWorkspaceGroups/TabManager+SavedGroupRestore.swift` | Additive restore into a live window |
| `Sources/SavedWorkspaceGroups/SavedWorkspaceGroupHosting.swift` | Protocol for the app services the controller needs |
| `Sources/SavedWorkspaceGroups/AppDelegate+SavedWorkspaceGroups.swift` | `AppDelegate` conformance and entry-point helpers |
| `Sources/SavedWorkspaceGroups/SavedWorkspaceGroupController.swift` | Close, open, list and delete |
| `Sources/SavedWorkspaceGroups/SavedWorkspaceGroupError.swift` and the result types | Controller errors and results |
| `Sources/SavedWorkspaceGroups/SavedWorkspaceGroupDialogs.swift` | Close confirmation, delete confirmation, errors |
| `Sources/SavedWorkspaceGroups/SavedWorkspaceGroupPicker*.swift` | Picker model, view and window |
| `Sources/TerminalController+SavedWorkspaceGroups.swift` | Socket methods |
| `CLI/CMUXCLI+SavedWorkspaceGroups.swift` | CLI subcommands |

---

### Task 1: Store

**Files:**
- Create: the four `SavedGroups/` package files above
- Test: `Packages/macOS/CmuxWorkspaces/Tests/CmuxWorkspacesTests/SavedGroups/SavedWorkspaceGroupStoreTests.swift`

**Interfaces (produces):**

```swift
public struct SavedWorkspaceGroup<Snapshot: Codable & Sendable>: Codable, Sendable, Identifiable {
    public static var currentFormatVersion: Int { 1 }
    public let formatVersion: Int
    public let id: UUID              // the sidebar group's id
    public var name: String
    public var workspaceCount: Int
    public var savedAt: Date
    public var closedItsWindow: Bool
    public var snapshot: Snapshot
    public init(id: UUID, name: String, workspaceCount: Int, savedAt: Date, closedItsWindow: Bool, snapshot: Snapshot)
}
public struct SavedWorkspaceGroupListing: Sendable, Equatable, Identifiable {
    public let id: UUID; public let name: String?; public let workspaceCount: Int?
    public let savedAt: Date; public let isReadable: Bool
}
public enum SavedWorkspaceGroupStoreError: Error, Equatable, Sendable {
    case notFound(UUID), unreadable(UUID), newerFormat(UUID), writeFailed(String)
}
public actor SavedWorkspaceGroupStore<Snapshot: Codable & Sendable> {
    public init(directory: URL)
    public func list() -> [SavedWorkspaceGroupListing]
    public func load(id: UUID) throws -> SavedWorkspaceGroup<Snapshot>
    public func save(_ group: SavedWorkspaceGroup<Snapshot>) throws
    public func delete(id: UUID) throws
}
```

- [ ] **Step 1: Write the failing tests** with a small Codable stub snapshot and a temporary folder per test:
  - `saveThenLoadReturnsTheSameGroup`: every field matches.
  - `listIsNewestFirstAndKeepsDuplicateNames`: three groups, two named "Tribe"; ids come back in `savedAt` order.
  - `missingFolderListsNothing`: `list()` is `[]` and the folder is not created.
  - `damagedFileIsListedAsUnreadableAndOthersStillLoad`: `isReadable == false`, `name == nil`; the other group loads; `load` throws `.unreadable(id)`.
  - `newerFormatIsNotOpenedOrReplaced`: a file with `"formatVersion": 2` lists as unreadable, `load` and `save` for that id throw `.newerFormat(id)`, and the bytes are unchanged.
  - `savingOverADamagedFileThrowsAndKeepsIt`: `.unreadable(id)`, bytes unchanged.
  - `unwritableFolderThrowsWriteFailed`: the folder path is an existing regular file.
  - `filesArePrivate`: file mode `0o600`, folder mode `0o700`.
  - `deleteRemovesReadableAndDamagedFiles`; deleting an unknown id throws `.notFound(id)`.
- [ ] **Step 2: Run** PKG `Packages/macOS/CmuxWorkspaces`, `SavedWorkspaceGroupStoreTests`. Expect a compile failure.
- [ ] **Step 3: Implement.** Encode and decode inside `SessionSnapshotCodingStack().run`, because real snapshots nest deeply. Read `formatVersion` first through a header-only `Decodable`, so a newer file is recognized even if its snapshot does not decode. The id of an unreadable file comes from its file name and `savedAt` from its modification date. Ignore files whose name is not a UUID.
- [ ] **Step 4: Run again.** Expect all to pass.
- [ ] **Step 5: Commit** `Add a store for saved workspace groups (DMX-6)`.

### Task 2: Agents stay asleep until their tab is viewed

**Files:**
- Create: `SavedWorkspaceGroupOpenPreparation.swift`, `Workspace+SavedGroupAgentHold.swift`
- Modify: `Sources/SessionPersistence.swift` (`SessionWorkspaceSnapshot`), `Sources/Workspace.swift` (`restoreSessionSnapshot` ~229, stored flag beside `agentHibernationAutoResumePresentationVisible` ~4898, `setAgentHibernationAutoResumePresentationVisible` ~12354, `applyTabSelectionNow` ~14143)
- Test: `cmuxTests/SavedWorkspaceGroupAgentTests.swift`

**Interfaces (produces):**

```swift
// SessionWorkspaceSnapshot
var holdsAgentsAsleepUntilShown: Bool? = nil   // set only on a snapshot being opened

struct SavedWorkspaceGroupOpenPreparation: Sendable {
    let autoResumesAgents: Bool
    let now: Date
    func prepare(_ workspace: SessionWorkspaceSnapshot) -> SessionWorkspaceSnapshot
}
// Workspace
func holdAgentsAsleepUntilShown()
```

`prepare` sets `holdsAgentsAsleepUntilShown = true` and rewrites every terminal panel, in the workspace and in its `dock`. The first matching row wins:

| Terminal | Result |
| --- | --- |
| `tmuxStartCommand` or `claudeBackgroundViewer` is set | unchanged |
| No agent after `Workspace.restorableAgentForSessionRestore(agent, resumeBinding:)`, and no agent-hook binding | unchanged |
| `autoResumesAgents == false`, or `resumeCommand == nil`, or `hibernationLaunchFidelityProblem != nil`, or there is only a binding | shell |
| `hibernation != nil`, or `wasAgentRunning != false` | asleep |
| otherwise (the user had exited it) | shell |

"Shell" means `hibernation = nil`, `wasAgentRunning = false`, and `autoResume = false` on any `resumeBinding` and `managedAgentResumeBinding` that is an agent-hook binding. The last part makes `NormallyEndedClaudeResumePolicy` decline. "Asleep" keeps an existing `hibernation` and otherwise sets both of its times to `now`.

The hold sets a stored `holdsAgentsAsleep` flag and `agentHibernationAutoResumePresentationVisible = false`. While it is set, `applyTabSelectionNow` does not wake. `setAgentHibernationAutoResumePresentationVisible(true)` clears it before waking the visible panels. `resumeAgentHibernation` itself is unchanged, so the Resume button and `cmux agent wake` still work.

- [ ] **Step 1: Write the failing tests.** Build agents the way `testRestoreDoesNotRunResumeBindingForHibernatedSnapshot` in `cmuxTests/SessionPersistenceTests.swift` does.
  - `preparationFollowsTheTable`: parameterized over each row, with Claude and Codex, asserting `hibernation`, `wasAgentRunning` and `autoResume`.
  - `preparationCoversDockPanels`.
  - `selectedAgentStaysAsleepInAWorkspaceThatIsNotShown`: the sleeping agent is the focused, selected tab. After restore, and again after yielding for deferred focus work, `isAgentHibernated == true` and `debugInitialInputMetadata().hasInitialInput == false`.
  - `everyPaneStaysAsleepInASplit`: two panes, both asleep.
  - `showingTheWorkspaceWakesOnlyVisibleAgents`: after `setAgentHibernationAutoResumePresentationVisible(true)`, the visible one is awake and the one behind another tab is asleep.
  - `selectingATabAfterShowingWakesIt`.
  - `wakingUsesTheRestoreCommand`: startup input contains ` restore claude <session id>`, the path with the ownership check.
  - `exitedClaudeComesBackAsAShell`: `wasAgentRunning = false`, `hadActivePromptTurn = false`, binding `autoResume = true`; after prepare and restore there is no initial input and the agent is still available to resume by hand.
  - `unviewedAgentsAreSavedAsleepAgain`: `sessionSnapshot` of a held workspace still has `hibernation`.
  - `ordinaryRestoreStillWakesTheSelectedAgent`: without the marker, behavior is unchanged.
- [ ] **Step 2: Wire the new files and run** APP `SavedWorkspaceGroupAgentTests`. Expect a compile failure.
- [ ] **Step 3: Implement.** In `Workspace.restoreSessionSnapshot`, start the hold right after the `acceptsRestoredSession` guard when the marker is true. `sessionSnapshot` never writes the marker.
- [ ] **Step 4: Run** APP for `SavedWorkspaceGroupAgentTests`, `SessionPersistenceTests`, `DockSessionPersistenceTests` and `ClaudeBackgroundSessionRestoreTests`, as several `-only-testing` flags in one call. Expect all to pass.
- [ ] **Step 5: Commit** `Keep agents asleep when a saved group opens (DMX-6)`.

### Task 3: Close and save

**Files:**
- Create: `SavedWorkspaceGroupBusyRule.swift`, `SavedWorkspaceGroupCloseReview.swift`, `TabManager+SavedGroupSnapshot.swift`, `SavedWorkspaceGroupHosting.swift`, `AppDelegate+SavedWorkspaceGroups.swift`, `SavedWorkspaceGroupController.swift`, `SavedWorkspaceGroupError.swift`
- Modify: `Sources/AppDelegate.swift` (own the controller; add `persistSessionForSavedGroups()` beside the private save functions ~4821), `Sources/SessionSnapshotPersistenceWriter.swift`
- Test: `cmuxTests/SavedWorkspaceGroupCloseTests.swift`

**Interfaces:** consumes Task 1. Produces:

```swift
typealias SavedSidebarGroup = SavedWorkspaceGroup<SessionWindowSnapshot>

struct SavedWorkspaceGroupBusyRule: Sendable {
    func isBusy(shellIsAtPrompt: Bool, isAsleep: Bool,
                agentState: AgentHibernationLifecycleState?, warnsOnClose: Bool) -> Bool
}
struct SavedWorkspaceGroupCloseReview: Equatable, Sendable {
    struct Item: Equatable, Sendable { let workspaceTitle: String; let tabTitle: String }
    let groupId: UUID; let groupName: String; let workspaceCount: Int
    let busy: [Item]; let unsavableWorkspaceTitles: [String]
    var needsConfirmation: Bool { !busy.isEmpty || !unsavableWorkspaceTitles.isEmpty }
}
enum SavedWorkspaceGroupError: Error {
    case groupNotFound, nothingToSave, tooManyWorkspaces(limit: Int)
    case needsConfirmation(SavedWorkspaceGroupCloseReview)
    case alreadyInProgress, storage(SavedWorkspaceGroupStoreError)
}
struct SavedWorkspaceGroupCloseResult: Sendable { let groupId: UUID; let closedWorkspaceCount: Int; let closedWindow: Bool }

@MainActor protocol SavedWorkspaceGroupHosting: AnyObject {
    func loadResumeIndexes() async -> ProcessDetectedResumeIndexes
    func canCloseWindow(owning manager: TabManager) -> Bool
    func closeWindow(owning manager: TabManager) -> Bool
    func windowShell(for manager: TabManager, keepingFrame: Bool) -> SessionWindowSnapshot
    func persistSession() -> Bool
    // Task 4 adds the members used by opening.
}
@MainActor @Observable final class SavedWorkspaceGroupController {
    init(store: SavedWorkspaceGroupStore<SessionWindowSnapshot>, host: any SavedWorkspaceGroupHosting)
    func closeReview(groupId: UUID, in manager: TabManager) -> SavedWorkspaceGroupCloseReview?
    func close(groupId: UUID, in manager: TabManager, confirmed: Bool) async throws -> SavedWorkspaceGroupCloseResult
    func listings() async -> [SavedWorkspaceGroupListing]
    func delete(id: UUID) async throws
}
```

Busy rule, first match wins: asleep is not busy; shell at its prompt is not busy; with an agent state, `running`, `backgroundWorkPending` and `unknown` are busy while `idle` and `needsInput` are not; otherwise `warnsOnClose`.

- `agentState` is nil unless the panel has a tracked agent. Read it with `agentHibernationLifecycleState(panelId:fallback:)`, and from `agentRuntimeByPanelId` for a Dock.
- `warnsOnClose` is `panelNeedsConfirmClose(panelId:)`, or `dockPanelNeedsConfirmClose(_:)` for a Dock.

A workspace cannot be saved when `!isRestorableInSessionSnapshot` or `isRemoteWorkspace`.

`close` runs in this order:

1. Refuse if this group is already being closed or opened.
2. Build the review. Throw `needsConfirmation` unless confirmed.
3. `await loadResumeIndexes()`.
4. Take `workspaceGrouping.deletionConfirmation(groupId:)` and the snapshot together, with no `await` between them.
5. If a readable saved copy exists, append its workspaces whose `stableId` is not in the open group.
6. `await store.save`. On an error, stop with everything still open.
7. If the window's current workspaces are all in the confirmation and `canCloseWindow` is true, call `closeWindow`. Otherwise call `deleteWorkspaceGroup(confirmed:recordHistory: false)`.
8. `persistSession()`.

The saved snapshot is `windowShell` with its `tabManager` replaced by the group's workspaces and one `SessionWorkspaceGroupSnapshot`, `dock = nil`, and `selectedWorkspaceIndex` set to the selected member or nil. `keepingFrame` is false unless the window will close; it clears `frame`, `display` and `configFrames`.

`canCloseWindow` is true when another main window exists and this window's Dock has no panels. `closeWindow` calls `closeMainWindow(windowId:recordHistory: false)`. `persistSession` saves without scrollback, waits for the writer, and returns whether the file was written. Add `persistAndWait(_:persistedGeometryData:) -> Bool` to the writer for this.

- [ ] **Step 1: Write the failing tests.** Use a stub host, a temporary store, and `WorkspaceGroupTests.makeTabManager()` as the model for managers.
  - `busyRule`: parameterized over all five agent states and the plain-terminal cases.
  - `closeSavesThenRemovesTheGroup`: file has the name, color, icon, pin, collapsed state, order and `anchorMemberIndex`; the group and members are gone; other workspaces are untouched.
  - `failedSaveClosesNothing`: store folder is a regular file; tabs and groups are unchanged.
  - `busyGroupNeedsConfirmation`: throws with the tab named, nothing written; with `confirmed: true` it closes.
  - `remoteWorkspaceIsNamedAndLeftOut`; a group of only such workspaces throws `nothingToSave`.
  - `closedWorkspacesAreNotInRecentlyClosed`: `ClosedItemHistoryStore.shared` count is unchanged.
  - `wholeWindowGroupClosesTheWindow` keeps the frame; `lastWindowStaysOpenWithAFreshWorkspace` leaves one ungrouped workspace; `sharedWindowStaysOpen` saves no frame.
  - `workspaceAddedDuringTheSaveStaysOpen`: `loadResumeIndexes` returns, then a tab joins while `save` is awaited (inject through the stub); it is open and ungrouped.
  - `secondCloseWhileSavingIsRefused`: `alreadyInProgress`, one file.
  - `closingKeepsWorkspacesStillWaitingInTheSavedCopy`.
  - `emptyPinnedGroupCanBeSaved`; `moreThan128WorkspacesIsRefused` (check the count rule without creating 129 terminals).
- [ ] **Step 2: Run** APP `SavedWorkspaceGroupCloseTests`. Expect a compile failure.
- [ ] **Step 3: Implement.** Resolve the folder with the bundle id rule in `ClosedItemHistoryStore.defaultHistoryFileURL`. Under automated tests, use a temporary folder.
- [ ] **Step 4: Run** APP for `SavedWorkspaceGroupCloseTests`, `WorkspaceGroupTests` and `ClosedMainWindowRoutingTests`. Expect all to pass.
- [ ] **Step 5: Commit** `Close and save a workspace group (DMX-6)`.

### Task 4: Reopen

**Files:**
- Create: `TabManager+SavedGroupRestore.swift`, `SavedWorkspaceGroupDestination.swift`, `SavedWorkspaceGroupOpenResult.swift`
- Modify: `SavedWorkspaceGroupController.swift`, `SavedWorkspaceGroupHosting.swift`, `AppDelegate+SavedWorkspaceGroups.swift`
- Test: `cmuxTests/SavedWorkspaceGroupOpenTests.swift`

**Interfaces:** consumes Tasks 1 to 3. Produces:

```swift
enum SavedWorkspaceGroupDestination { case newWindow, window(TabManager) }
struct SavedWorkspaceGroupOpenResult: Sendable {
    let openedGroupIds: [UUID]; let missingWorkspaceTitles: [String]
}
// SavedWorkspaceGroupController
func open(ids: [UUID], destination: SavedWorkspaceGroupDestination, activate: Bool) async throws -> SavedWorkspaceGroupOpenResult
// SavedWorkspaceGroupHosting
func liveManagers() -> [TabManager]
func openWindow(_ snapshot: SessionWindowSnapshot, activate: Bool) -> (manager: TabManager, panelIdsByWorkspace: [[UUID: UUID]])?
func activate(_ manager: TabManager)
// TabManager: returns the indices of `workspaces` that opened
func restoreSavedGroup(_ group: SessionWorkspaceGroupSnapshot, workspaces: [SessionWorkspaceSnapshot],
                       selecting index: Int?, excludingStableIdentities: Set<UUID>, excludingWorkspaceIds: Set<UUID>) -> [Int]
```

`open` loads every group before changing anything, then prepares each workspace with Task 2, using `AgentSessionAutoResumeSettings.isEnabled()`.

- **Already open:** if a live manager has a group with that id, restore only the workspaces whose `stableId` is not live, into that window, whatever the destination.
- **New window:** join the remaining groups into one snapshot in the order of `ids`, renumbering the first group's selected index, with `windowId = nil`. The frame comes from the first group with `closedItsWindow`. Open it with `remapClosedPanelHistoryFromSessionSnapshot: false` and the live identity sets, as `restoreClosedItem` does for a window.
- **Current window:** call `restoreSavedGroup` once per group.
- **Workspace limit:** throw `tooManyWorkspaces` before opening anything.

A workspace counts as missing when its snapshot has restorable panels and none came back, or it is absent. For each group, call `persistSession()`. If that returns true, delete the saved copy, or save it again with only the missing workspaces. If it returns false, leave the copy alone.

`restoreSavedGroup` follows `restoreClosedWorkspace` for creation, identity, customization and cleanup of a failed workspace, with these differences:

- It appends to the end and calls `normalizeWorkspaceGroupContiguity()` once.
- It adds the `WorkspaceGroup` before the members' `groupId` is checked. The group takes the anchor from `anchorMemberIndex`, then `anchorWorkspaceId`, then the first member.
- It restores each workspace's `dock`.
- It writes no focus history per workspace, and selects once at the end.

- [ ] **Step 1: Write the failing tests:**
  - `currentWindowRoundTrip`: two workspaces with a split, a browser tab and a markdown tab. Order, directories, group details and anchor match; the window's earlier tabs keep their ids and order; the saved file is gone.
  - `newWindowRoundTrip`: the same checks through the stub's `openWindow`, backed by a real `TabManager.restoreSessionSnapshot`.
  - `pinnedGroupGoesAfterOtherPinnedGroups`.
  - `workspaceDockComesBackInTheCurrentWindow`.
  - `selectsTheWorkspaceThatWasSelected`, or the anchor when there was none.
  - `takenIdsGetNewOnes`: a live workspace already uses the saved `workspaceId`; both exist and the anchor is right.
  - `noAgentStartsOnEitherRoute`: three workspaces, each with a selected running agent; every one is asleep after opening.
  - `twoGroupsOpenInOneWindow` in list order.
  - `partialReopenKeepsOnlyTheMissingWorkspaces`, then `openingAgainAddsThemToTheOpenGroup` and removes the file.
  - `alreadyOpenGroupIsSelectedNotDuplicated`.
  - `failedSessionWriteKeepsTheSavedCopy`.
  - `secondOpenWhileOpeningIsRefused`.
  - `deletedFolderStillOpens`: the saved directory does not exist; the workspace and its tab open.
  - `openPastTheWorkspaceLimitChangesNothing`; `unreadableGroupChangesNothing`, also when another selected group is readable.
- [ ] **Step 2: Run** APP `SavedWorkspaceGroupOpenTests`. Expect a compile failure.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** APP for `SavedWorkspaceGroupOpenTests`, `SavedWorkspaceGroupCloseTests`, `ReopenLastClosedTests` and `TabManagerSessionSnapshotTests`. Expect all to pass.
- [ ] **Step 5: Commit** `Reopen a saved workspace group (DMX-6)`.

### Task 5: Menus, palette, shortcut and picker

**Files:**
- Create: `SavedWorkspaceGroupDialogs.swift`, `SavedWorkspaceGroupPickerModel.swift`, `SavedWorkspaceGroupPickerView.swift`, `SavedWorkspaceGroupPickerWindowController.swift`, `scripts/ui-lab/harnesses/saved-group-picker.swift`
- Modify, header menu: `Sources/VerticalTabsSidebar+WorkspaceGroups.swift` ~551, `Sources/Sidebar/AppKitList/Cells/SidebarGroupHeaderRowModel.swift` ~76, `Sources/Sidebar/AppKitList/Cells/SidebarGroupHeaderRowView.swift`, `Sources/SidebarWorkspaceGroupHeaderView.swift` ~450
- Modify, File menu and palette: `Sources/cmuxApp.swift` (open after `openFolder` ~952, close after `closeWorkspace` ~997), `Sources/ContentView.swift` ~7779 and ~9120, `Sources/ContentView+RightSidebarCommandPalette.swift` ~35
- Modify, shortcut `openSavedWorkspaceGroup`: every place `reopenClosedWorkspace` appears in `Sources/KeyboardShortcutSettings.swift`, `Sources/AppDelegate.swift` ~16864, `Sources/AppDelegate+DockShortcutRouting.swift`, `ShortcutAction.swift` and its `+DisplayName`, `+Defaults` (nil) and `+Group` files, `web/data/cmux.schema.json`, `CmuxConfigSchema.generated.swift` (regenerate), `web/data/cmux-shortcuts.ts`, `skills/cmux-settings/references/shortcut-actions.md`
- Test: `cmuxTests/SavedWorkspaceGroupPickerTests.swift`

**Interfaces:** consumes the controller from Tasks 3 and 4. Produces, on `AppDelegate`:

```swift
func closeAndSaveWorkspaceGroup(groupId: UUID, in manager: TabManager)   // review, dialog, close, error alert
func closeAndSaveSelectedWorkspaceGroup(preferredWindow: NSWindow?) -> Bool   // false when the selected workspace has no group
func showOpenSavedWorkspaceGroupPicker(preferredWindow: NSWindow?)
```

All menu, palette and shortcut entries call these three. The picker window captures its target `TabManager` when it opens. If that window has closed by the time Current Window is chosen, the group opens in a new window.

`SavedWorkspaceGroupPickerModel` is `@MainActor @Observable`: `rows`, `selection: Set<UUID>`, `canOpen` (a non-empty selection of readable rows), `canDelete`, `reload()`, `open(in:)`, `deleteSelection()`. The newest readable row starts selected. The closed date shows the weekday within the last 7 days, otherwise month and day; the clock, calendar and locale are injected.

Picker copy: title `Open Saved Workspace Group`; buttons `Delete…`, `Cancel`, `Current Window`, `New Window` (default). Empty state: `No saved groups. To save one, right-click a group in the sidebar and choose Close and Save Group.` An unreadable row reads `Can't be read`. The close dialog title is `Close and save "<name>"?`, with sections `These will stop:` and `These can't be saved and won't come back:`, and buttons `Close and Save` and `Cancel`.

- [ ] **Step 1: Write the failing tests:** newest readable row preselected; multi-select opens in list order; an unreadable row can be deleted but not opened; delete reloads the list; date text at 0, 6, 7 and 40 days; empty state; `openSavedWorkspaceGroup` has no default key and is listed in Settings (follow `cmuxTests/ReopenLastClosedTests.swift` ~676).
- [ ] **Step 2: Run** APP `SavedWorkspaceGroupPickerTests`. Expect a compile failure.
- [ ] **Step 3: Implement**, then localize the strings.
- [ ] **Step 4: Run**, side by side: PKG `Packages/macOS/CmuxSettings`, PKG `Packages/macOS/CmuxSettingsUI`, `python3 scripts/localization_catalog.py check`, and the schema check used for DMX-5. Then APP for `SavedWorkspaceGroupPickerTests`, `ReopenLastClosedTests` and `KeyboardShortcutContextSwiftTests`. Expect all to pass.
- [ ] **Step 5: Render** the picker with `scripts/ui-lab/ui-lab.py saved-group-picker`: three groups, an unreadable row and the empty state, light and dark. Check for clipped text.
- [ ] **Step 6: Commit** `Add menus and a picker for saved workspace groups (DMX-6)`.

### Task 6: Socket, CLI and docs

**Files:**
- Create: `Sources/TerminalController+SavedWorkspaceGroups.swift`, `CLI/CMUXCLI+SavedWorkspaceGroups.swift`
- Modify: `Sources/TerminalController+ControlSocketAsync.swift` ~297, `Sources/TerminalController+Capabilities.swift` ~255, `Packages/macOS/CmuxControlSocket/Sources/CmuxControlSocket/Wire/ControlCommandExecutionPolicy.swift` ~121, `CLI/cmux.swift` (`runWorkspaceGroup` ~13281 and help ~22148), `docs/workspace-groups.md`
- Test: `cmuxCLITests/CLISavedWorkspaceGroupTests.swift` (with `cmuxCLITestSupport/CLIWorkspaceGroupSafetyMockServer.swift`), `ControlCommandExecutionPolicyTests.swift`, `Packages/macOS/CmuxRemoteWorkspace/Tests/CmuxRemoteWorkspaceTests/RemoteCLIRelayPolicyTests.swift`

**Interfaces (produces):** socket methods, handled on the async route like `agent.hibernate`:

| Method | Params | Result |
| --- | --- | --- |
| `workspace.group.close` | `group_id`, `force`, window routing | `group_id`, `closed_workspace_count`, `closed_window` |
| `workspace.group.saved` | none | `groups`: `id`, `name`, `workspace_count`, `saved_at`, `readable` |
| `workspace.group.open_saved` | `saved_group` (ID or name), `current_window`, `focus` (default false), window routing | `group_id`, `missing_workspaces` |
| `workspace.group.delete_saved` | `saved_group` | `group_id` |

Error codes: `not_found`, `ambiguous_name` (data has the ids), `needs_confirmation` (data has `busy` and `unsavable`), `in_progress`, `too_many_workspaces`, `nothing_to_save`, `storage_error`, `invalid_params`. Names match exactly, ignoring case. A UUID is tried first.

CLI commands are as in the spec. `open` sends `focus` from `defaultFocusForUserOpen()` and accepts `--focus` and `--no-focus`. `close` without `--force` prints each busy or unsavable item on its own line and exits nonzero.

The four methods stay out of `RemoteRelayCommandPolicy` and `MobileHostService+Capabilities.swift`. They also refuse relayed requests through `controlRemoteRelayDispatchError`, because they close local work and list local state. They are not in `focusIntentV2Methods`.

- [ ] **Step 1: Write the failing tests:** each CLI command sends the method and params above; `--force` maps to `force: true` and is ignored after `--`; `--current-window`; `needs_confirmation` and `ambiguous_name` print their details and exit nonzero; `saved` prints `No saved groups` when empty; the execution policy routes all four to the worker; the relay denies all four.
- [ ] **Step 2: Run** side by side PKG `CmuxControlSocket` `ControlCommandExecutionPolicyTests` and PKG `CmuxRemoteWorkspace` `RemoteCLIRelayPolicyTests`, then the CLI suite. Expect the new cases to fail, except relay denial, which already holds because the policy denies by default.
- [ ] **Step 3: Implement**, localize, and update the help text and `docs/workspace-groups.md` (closing and saving, reopening, agents, what does not come back, storage path, CLI).
- [ ] **Step 4: Run again.** Expect all to pass.
- [ ] **Step 5: Commit** `Add CLI commands for saved workspace groups (DMX-6)`.

### Task 7: Whole-branch checks and PR

- [ ] **Step 1: Run** `python3 scripts/verify-local.py --affected origin/classic` beside the full `CmuxWorkspaces`, `CmuxControlSocket`, `CmuxRemoteWorkspace` and `CmuxSettings` package suites. Then run every APP suite named above in one call. Record how many tests ran. `tests/test_cli_hook_enqueue_wall_clock.py` and `tests/test_claude_hook_push_notification.py` already fail on `classic`.
- [ ] **Step 2: Try it in a tagged build** (`dmx-6`, own data folder) with throwaway Claude sessions:
  - Close a group that is alone in its window, quit, start, and reopen it in a new window. Size and position match.
  - Close a group that shares its window and reopen it with Current Window.
  - Close the only group in the only window.
  - Close with an agent mid-task and with a dev server running. The dialog names both.
  - After each reopen, list `claude` processes under the build's PID before viewing any tab, then view tabs one at a time. Only viewed tabs start an agent, and each resumes its own conversation.
- [ ] **Step 3: Review** the whole branch with a fresh reviewer, correctness first. Fix what it finds and rerun the affected suites.
- [ ] **Step 4: Open the PR** into `classic` with `Closes DMX-6 (#9)`, a Changelog `Added` line, the localization audit, the relay analysis from Task 6, and any skipped check. Merging waits for Devon.
