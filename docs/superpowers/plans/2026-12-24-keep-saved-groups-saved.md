# Keep Saved Groups Saved Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A saved workspace group keeps its saved copy while it is open, the copy follows the group, and closing the window keeps the group (DMX-13, GitHub #22).

**Architecture:** A main-actor `SavedWorkspaceGroupSaver` receives the captures the app already makes (session autosave, window close, quit) and turns each saved group in them into a `SavedWorkspaceGroupCapture`. A write queue applies captures per group, in order and off the main thread: load the copy, merge by the spec's rules, compare, save. `SavedWorkspaceGroupController` stays the only entry point for menus, palette, socket and CLI.

**Tech Stack:** Swift 6.0, SwiftUI and AppKit, SwiftPM packages, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-23-keep-saved-groups-saved-design.md`. Rule numbers below are the ones under "What a save contains".

## Global Constraints

- Branch `feature/dmx-13-keep-saved-group-saved-while-open`, PR into `classic`. Never merge `main` or `upstream/main`. Pass `origin/classic` as the base ref.
- No Co-Authored-By or other attribution lines on commits or the PR. Issue, PR, commits and docs are public: no work details.
- New logic in new files, one type per file. Edits to upstream files are small and marked `// Fork:`.
- Swift 6.0 compatible. No locks, Combine, singletons, namespace enums or free functions in new code. DocC on public package symbols.
- User-facing strings use `String(localized:defaultValue:)` with all 9 macOS locales (`scripts/localize-changes --base origin/classic`). No em dashes in strings.
- The copy's format version stays 1 and new fields are optional. Never regenerate the `SavedWorkspaceGroupFormatTests` fixture.
- A capture for a copy never reconciles resume bindings a second time (`reconcilesResumeBindings: false`, or reuse the session capture).
- Limits: 128 workspaces per window, 512 tabs per workspace or Dock.
- Never disable or loosen a test. Change an existing test only where the spec changes the behavior it checks, and list those tests in the PR.
- Never quit, kill or replace official cmux or dmux. No bare `xcodebuild`. No tagged or install build for this ticket; Devon asks for one after several tickets.
- New `cmuxTests/` files: `scripts/sync-test-wiring`. New `Sources/` files: `scripts/wire-app-sources.py`, then `scripts/normalize-pbxproj.py`.

Test commands, called PKG and APP below:

- PKG: `swift test --package-path <package> --filter <suite>`
- APP: `CMUX_DEV_BACKEND_MODE=local ./scripts/test-unit.sh -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/cmux-dmx13-tests" -only-testing:cmuxTests/<suite> test`

The first APP build takes about 25 minutes. APP runs share one DerivedData folder, so run one at a time. A run that executes zero tests is a failure.

Every task follows the same steps: write its tests, run them and see them fail for the stated reason, implement, run them and the listed older suites until they pass, commit.

## Review Focus

- The app quits after a group opened but before its agents were viewed, with automatic saves in between: the copy still has the agents (Task 3).
- A group that Restore Previous Launch brought back as "not saved" is open at the next quit: after the relaunch it still does not overwrite the newer copy (Task 3).
- The user closes a workspace and chooses the group in the picker within a second: it does not come back (Task 4).
- The window closes while an automatic save of the same group is still writing: the copy ends with the window's contents (Task 6).
- Two windows close one after the other, and the first write fails: only the first window goes to Recently Closed whole (Task 6).

## Decisions made while planning

- **Tabs are matched by `stableSurfaceId`, then by `id`.** Restoring keeps the stable id even when the tab gets a new id.
- **A workspace that came back blank gets a new stable id** (rule 3). It keeps the saved one today, so its empty contents would replace the good ones after the next launch.
- **"Not saved" groups carry a flag**, `ignoresSavedCopy`, on the live group and in the session file. Restore Previous Launch sets it as the spec says. Reopening a window from Recently Closed always sets it if the group has a copy, because the entry can be older than the copy. Save Group clears it.
- **Choosing a group in the picker whose open version has that flag** only switches to it. Nothing from the copy is added to it.
- **AppleScript window closes** go through the same question as the red button, because they use `performClose`.
- **Delete Group from the socket** answers once the workspaces are closed. If removing the copy then fails, the app shows the message; the response does not.
- **A quit waits at most 2 seconds** for the writes.

## File Map

New files are in `Sources/SavedWorkspaceGroups/` unless a path is given.

| File | Responsibility |
| --- | --- |
| `SavedWorkspaceGroupCapture.swift` | One group as captured, and what the merge needs to know about it |
| `SavedWorkspaceGroupCapture+Merge.swift` | Rules 1 to 6, scrollback and agent carry-over |
| `SavedWorkspaceGroupPresence.swift` | Which groups are saved, what was seen open in them, what was written since launch |
| `SavedWorkspaceGroupWriteQueue.swift` | Ordered writes per group |
| `SavedWorkspaceGroupSaver.swift` | Turns app captures into group captures |
| `SavedWorkspaceGroupCaptureSource.swift` | Where a session capture came from |
| `SavedWorkspaceGroupWindowClose.swift` | The question, and the trimmed Recently Closed entry |
| `SavedWorkspaceGroupSaveResult.swift` | Result of Save Group |
| `SavedWorkspaceGroupDeleteFlow.swift` | Delete Group with its dialog |
| `SavedWorkspaceGroupController.swift`, `...OpenOperation.swift`, `...CloseOperation.swift`, picker, dialog and socket files | Changed |
| `Packages/macOS/CmuxWorkspaces/.../SavedWorkspaceGroupStore.swift` | Adds `savedIds()` |
| `WorkspaceGroup` (CmuxWorkspaces), `SessionWorkspaceGroupSnapshot` | Add the flag |
| `Sources/AppDelegate.swift`, `Sources/Workspace.swift`, `Sources/TabManager.swift` | Small hooks |

---

### Task 1: What a save contains

**Files:**
- Create: `SavedWorkspaceGroupCapture.swift`, `SavedWorkspaceGroupCapture+Merge.swift`
- Modify: `TabManager+SavedGroupSnapshot.swift` (share the comparison)
- Test: `cmuxTests/SavedWorkspaceGroupMergeTests.swift`

**Interfaces (produces):**

```swift
struct SavedWorkspaceGroupCapture: Sendable {
    var group: SessionWorkspaceGroupSnapshot
    /// Open workspaces that can be saved, in sidebar order.
    var workspaces: [SessionWorkspaceSnapshot]
    /// Stable ids seen in this group since launch that are not in it now.
    var departedStableIds: Set<UUID>
    /// The window without workspaces and Dock.
    var shell: SessionWindowSnapshot
    var selectedStableId: UUID?
    var closesWindow: Bool
    var hasScrollback: Bool
    /// Whether running agents were searched for just before the capture.
    var hasFreshAgents: Bool
    /// Save Group on a group that ignores its copy: nothing of the copy is kept.
    var replacesCopy: Bool
    var exceedsTabLimit: Bool
    var capturedAt: Date

    /// The copy to write, or `nil` if the earlier one already says the same.
    /// Always returns a copy when `closesWindow` or `replacesCopy` is true.
    func merged(into earlier: SavedSidebarGroup?) throws(SavedWorkspaceGroupError) -> SavedSidebarGroup?
}
extension SavedSidebarGroup {
    /// The workspaces of this copy that a save must keep (rules 1, 2, 4, 5 and 6).
    func workspacesToKeep(capturedStableIds: Set<UUID>, departedStableIds: Set<UUID>) -> [SessionWorkspaceSnapshot]
}
```

`workspacesToKeep` keeps a workspace that has no stable id, or that is neither captured nor departed. If nothing is captured and nothing would be kept, it returns every workspace of the copy. An open workspace that cannot be saved, or that the capture left out, is in neither set, so it is kept. Kept workspaces follow the captured ones.

- [ ] **Step 1: Write the failing tests.** Build snapshots with a private fixture `workspace(_ name:, stableId:, terminals:)`. One test per line:

| Test | Assertion |
| --- | --- |
| `closedWorkspaceLeavesTheCopy` | copy A, B; capture A; departed B: names are `["A"]` |
| `workspaceNeverSeenStays` | copy A, B; capture A; departed empty: `["A", "B"]`, with B's contents equal to the copy's |
| `unsavableWorkspaceKeepsItsEarlierContents` | same input as an SSH workspace gives: `["A", "B"]` |
| `lastWorkspaceStays` | copy A; capture none; departed A: returns `nil` |
| `nextWorkspaceReplacesTheClosedOne` | copy A; capture C; departed A: `["C"]` |
| `groupSavedEmptyStaysEmpty` | copy without workspaces; capture none: returns `nil` |
| `outputAloneIsNotAChange` | only title, status, scrollback and selection differ: returns `nil` |
| `groupDetailsAreChanges` (parameterized: name, color, icon, pin, collapsed, sort setting, workspace order) | returns a copy with the new value |
| `selectionIsRecordedWithTheNextChange` | rename and selection change: `selectedWorkspaceIndex` is the new one |
| `scrollbackSurvivesALayoutSave` (parameterized: same tab id; new tab id with the same `stableSurfaceId`; Dock terminal) | the terminal's scrollback equals the copy's |
| `newScrollbackWins` | `hasScrollback` true: the capture's text is saved |
| `staleCaptureKeepsTheAgent` | `hasFreshAgents` false and no agent captured: `agent`, `hibernation`, `resumeBinding`, `managedAgentResumeBinding`, `claudeBackgroundViewer` and `wasAgentRunning` equal the copy's |
| `freshCaptureDropsAnAgentThatExited` | `hasFreshAgents` true: `agent == nil` |
| `replacingKeepsNothing` | `replacesCopy` true: only captured workspaces |
| `closingTheWindowAlwaysWrites` | unchanged contents: `savedAt == capturedAt`, `closedItsWindow`, frame from the shell |
| `pastALimitThrows` | 129 workspaces after merging throws `.tooManyWorkspaces(limit: 128)`; `exceedsTabLimit` throws `.tooManyTabs(limit: 512)` |
| `anchorIsRemappedOrBecomesTheUsers` | the anchor index counts in the merged list; a missing anchor gives provenance `user`, as in `savedGroupSnapshot(of:members:keeping:resumeIndexes:)` |

- [ ] **Step 2:** APP `SavedWorkspaceGroupMergeTests`. Expected: does not compile, `SavedWorkspaceGroupCapture` is missing.
- [ ] **Step 3: Implement.** Reuse `savedGroupContents()` for workspaces; compare the group details with an encoded `SessionWorkspaceGroupSnapshot` whose anchor ids are cleared. A layout save (`closesWindow` false) keeps the earlier copy's frame out: `closedItsWindow = false`, no frame, display or config frames. A capture has "no agent" when both `agent` and `resumeBinding` are `nil`.
- [ ] **Step 4:** APP `SavedWorkspaceGroupMergeTests`, then `SavedWorkspaceGroupFormatTests` and `SavedWorkspaceGroupCloseTests`. Expected: pass.
- [ ] **Step 5:** Commit `Add the rules for updating a saved group's copy (DMX-13)`.

### Task 2: What was seen open, and the "not saved" flag

**Files:**
- Create: `SavedWorkspaceGroupPresence.swift`
- Modify: `SavedWorkspaceGroupStore.swift`; `WorkspaceGroup` and `SessionWorkspaceGroupSnapshot` (every place that copies `keepsSortedByName`, including moves between windows); `Sources/Workspace.swift` near `private(set) var stableId`; `TabManager.restoreSessionSnapshot`
- Test: `cmuxTests/SavedWorkspaceGroupPresenceTests.swift`, `SavedWorkspaceGroupStoreTests.swift`

**Interfaces (produces):**

```swift
struct SavedWorkspaceGroupPresence {
    private(set) var savedIds: Set<UUID>
    private(set) var writtenSinceLaunch: Set<UUID>
    init(savedIds: Set<UUID>)
    /// Records the members of every open group that is saved and does not ignore its copy.
    /// - Returns: The groups that were open at the last call and are not any more. Their record is forgotten.
    mutating func update(open: [UUID: Set<UUID>]) -> Set<UUID>
    func departed(from id: UUID, openNow: Set<UUID>) -> Set<UUID>
    mutating func didWrite(_ id: UUID)   // also makes it saved
    mutating func didDelete(_ id: UUID)
}
public nonisolated func savedIds() -> Set<UUID>   // store: file names only, empty if the folder cannot be listed
public var ignoresSavedCopy: Bool                 // WorkspaceGroup, default false
var ignoresSavedCopy: Bool?                       // SessionWorkspaceGroupSnapshot, true or nil
var cameBackWithoutTabs: Bool                     // Workspace, default false
func takeFreshStableId()                          // Workspace, also clears cameBackWithoutTabs
```

- [ ] **Step 1: Write the failing tests.**
  - `departedIsWhatWasSeenAndLeft`: update with A, B, then `departed(openNow: [A]) == [B]`.
  - `endingAGroupForgetsIt`: update with the group, then without it: returns `[id]`; after another update with A only, `departed(openNow: [A])` is empty.
  - `movingToAnotherWindowIsNotAnEnd`: the id stays in `open`: returns empty.
  - `savedIdsReadNoContents` (store): a readable, a damaged and a non-UUID file: the two UUIDs.
  - `ignoringTheCopySurvivesTheSession`: capture and restore a window with a flagged group: `ignoresSavedCopy == true`; an unflagged group encodes no key.
  - `blankWorkspaceIsMarked`: restore a workspace whose tabs all fail (as `SavedWorkspaceGroupOpenTests` does): `cameBackWithoutTabs`; after `takeFreshStableId()` the id differs from the saved one.
- [ ] **Step 2:** PKG `Packages/macOS/CmuxWorkspaces` `SavedWorkspaceGroupStoreTests` and APP `SavedWorkspaceGroupPresenceTests`. Expected: do not compile.
- [ ] **Step 3: Implement.** In `restoreSessionSnapshot`, set `cameBackWithoutTabs` for a snapshot with a `groupId` when `cameBack(withPanelIds:)` is false. Saved copies never store `ignoresSavedCopy`, and the comparison from Task 1 clears it.
- [ ] **Step 4:** Both suites and all of `CmuxWorkspaces` pass.
- [ ] **Step 5:** Commit `Track which saved groups are open and what left them (DMX-13)`.

### Task 3: Automatic saves

**Files:**
- Create: `SavedWorkspaceGroupWriteQueue.swift`, `SavedWorkspaceGroupSaver.swift`, `SavedWorkspaceGroupCaptureSource.swift`
- Modify: `SavedWorkspaceGroupController.swift` (owns the saver), `Sources/AppDelegate.swift`: `saveSessionSnapshot` and the autosave `save` closure (~1363), `completeSessionRestoreOperation`, `restorePreviousSessionSnapshot`; `Sources/AppDelegate+ClosedItemHistory.swift` (`.window` case)
- Test: `cmuxTests/SavedWorkspaceGroupAutosaveTests.swift`

**Interfaces (produces):**

```swift
enum SavedWorkspaceGroupCaptureSource { case automatic, quit }

@MainActor final class SavedWorkspaceGroupWriteQueue {
    typealias Outcome = Result<SavedSidebarGroup?, SavedWorkspaceGroupError>   // nil: nothing to write
    init(store: SavedWorkspaceGroupStore<SessionWindowSnapshot>)
    @discardableResult func save(_ capture: SavedWorkspaceGroupCapture) -> Task<Outcome, Never>
    /// Sets the date the picker shows. Does nothing if the copy is gone or unreadable.
    @discardableResult func markClosed(_ id: UUID, at date: Date) -> Task<Void, Never>
    @discardableResult func delete(_ id: UUID, revision: SavedWorkspaceGroupRevision?) -> Task<SavedWorkspaceGroupError?, Never>
    func wait(for ids: Set<UUID>) async
    /// - Returns: Whether everything finished in time.
    func waitForAll(within limit: Duration) async -> Bool
}

@MainActor final class SavedWorkspaceGroupSaver {
    let queue: SavedWorkspaceGroupWriteQueue
    private(set) var presence: SavedWorkspaceGroupPresence
    /// Groups that another action is opening, closing or deleting. Set by the controller.
    var groupsInProgress: Set<UUID>
    /// Reads the open windows. Gives blank workspaces a new stable id, and marks
    /// groups that ended as closed now, except those in `groupsInProgress`.
    func noteOpenGroups()
    /// `source` is `nil` for a capture that must not write.
    func sessionWasCaptured(_ session: AppSessionSnapshot, source: SavedWorkspaceGroupCaptureSource?, hasFreshAgents: Bool)
    /// Flags groups that are open, or whose copy was written since launch.
    func preparingToRestorePreviousLaunch(_ session: AppSessionSnapshot) -> AppSessionSnapshot
    /// Flags every group that has a copy.
    func preparingToReopenClosedWindow(_ window: SessionWindowSnapshot) -> SessionWindowSnapshot
    func isSaved(_ groupId: UUID, in manager: TabManager) -> Bool   // has a copy and does not ignore it
}
```

`saveSessionSnapshot` gains `savedGroups: SavedWorkspaceGroupCaptureSource? = nil // Fork` and calls `sessionWasCaptured` once the snapshot is built. The autosave closure passes `.automatic`. `hasFreshAgents` is `surfaceResumeBindingIndex?.isAvailable == true`.

- [ ] **Step 1: Write the failing tests**, with real `TabManager`s and the stub host (move `StubSavedWorkspaceGroupHost` to its own file, `cmuxTests/StubSavedWorkspaceGroupHost.swift`, and let tests set `liveManagers`):
  - `changeReachesTheCopy`: rename a workspace, capture `.automatic` with fresh agents, `waitForAll`: the copy has the new name.
  - `captureThatMustNotWrite` (parameterized: `source` nil; `hasFreshAgents` false; group in progress; group not saved; group ignoring its copy): the file's bytes are unchanged.
  - `workspaceClosedRightAfterLaunchLeaves`: `noteOpenGroups()`, close B, capture: the copy has no B.
  - `blankWorkspaceKeepsItsSavedContents`: mark B blank, `noteOpenGroups()`, capture twice: the copy still has B's saved tabs.
  - `workspacesPastTheCaptureLimitStay`: remove B from the session snapshot while it is open: B stays.
  - `movingBetweenSavedGroups`: B leaves copy 1 and is in copy 2.
  - `sleepingAgentsStayInTheCopy`: open a copy with an agent, do not view it, capture: the copy has the agent.
  - `restoredEarlierVersionDoesNotOverwrite` (parameterized: group open; copy written since launch) and `restoredGroupFollowsAnUntouchedCopy`.
  - `ignoringTheCopyOutlivesARelaunch`: session round trip of a flagged group into a new saver, capture: bytes unchanged.
  - `ungroupKeepsContentsAndSetsTheDate`: contents equal, `savedAt` is now.
  - `writesKeepTheirOrder`: queue 20 captures with names 1 to 20 without waiting: the copy says 20.
  - `failedWriteIsRetried`: folder read-only, capture, restore the mode, capture again: saved.
  - `unreadableCopyIsNotOverwritten` (damaged, newer format): bytes unchanged.
- [ ] **Step 2:** APP `SavedWorkspaceGroupAutosaveTests`. Expected: does not compile.
- [ ] **Step 3: Implement.**
  - The queue chains one task per group; load, merge, compare and save run off the main thread. It remembers an encoded digest of the last capture applied per group and skips the load when the next one is the same, so an unchanged large group is not decoded every 8 seconds. A failure clears the digest. Failures are logged with `Logger`, group id public, reason private.
  - A successful write or `markClosed` calls `presence.didWrite`; a delete calls `presence.didDelete`.
  - `completeSessionRestoreOperation` calls `noteOpenGroups()` before its own session save, which passes no source.
- [ ] **Step 4:** The suite passes, and so do the older `SavedWorkspaceGroup*` suites and `cmuxTests` suites whose names contain `SessionAutosave` or `SessionPersistence`.
- [ ] **Step 5:** Commit `Save open groups from the session autosave (DMX-13)`.

### Task 4: Opening and Close and Save keep the copy

**Files:**
- Modify: `SavedWorkspaceGroupController.swift`, `SavedWorkspaceGroupOpenOperation.swift`, `SavedWorkspaceGroupOpenResult.swift`, `SavedWorkspaceGroupCloseOperation.swift`, `SavedWorkspaceGroupMessage+OpenResult.swift`, `SavedWorkspaceGroupSocketHandler.swift`, `CLI/CMUXCLI+SavedWorkspaceGroups.swift`
- Test: `SavedWorkspaceGroupOpenTests.swift`, `SavedWorkspaceGroupCloseTests.swift`, `SavedWorkspaceGroupPickerTests.swift`, `CLISavedWorkspaceGroupTests.swift`

**Interfaces:** Consumes the saver. `SavedWorkspaceGroupOpenResult` loses `keptGroupIds` and `groupsNeedingCopy`; the controller loses its `groupsNeedingCopy`. The JSON field `still_saved` stays and is always `true`.

- [ ] **Step 1: Write the failing tests.**
  - `openingKeepsTheCopy`: after `open`, the file's bytes are unchanged (single group, several groups, partial open).
  - `workspaceJustClosedDoesNotComeBack`: open, close B, `open` again at once without a capture: B is not open, the group is selected.
  - `workspaceThatNeverOpenedIsTriedAgain`: B failed at first: it opens now.
  - `emptyPinnedGroupGetsItsLastWorkspaceBack`: close the only workspace, `open`: it is open again.
  - `groupOpenedAfterUngroupKeepsStrays`: ungroup, close B, open: B opens, A stays outside the group, and after a capture the copy has A and B.
  - `flaggedGroupIsOnlySelected`: nothing is added to it.
  - `closeAndSaveDropsClosedWorkspaces`: open A and B, close B, Close and Save: `["A"]`.
  - `closeAndSaveKeepsWhatNeverOpened`: `["A", "B"]`.
  - `closeAndSaveReplacesAnEarlierVersion`: a flagged group: only its own workspaces.
- [ ] **Step 2:** APP on the three app suites. Expected: `openingKeepsTheCopy` fails because the file is gone; `closeAndSaveDropsClosedWorkspaces` returns A and B.
- [ ] **Step 3: Implement.** Delete `removeOpenWorkspaces`. `makePlans` leaves out departed workspaces unless the open group is empty. Keep `persistSession(keepingScrollbackOf:)`, which protects a crash right after opening. `makeCopy` uses `workspacesToKeep`. Open, close and delete call `noteOpenGroups()` first, wait for the queue on their groups, register in `groupsInProgress`, and call `noteOpenGroups()` again at the end. Close calls `presence.didWrite`. Remove the "still in the saved list" texts from the message, the CLI and `Localizable.xcstrings`. Older tests that expect the copy to be deleted now expect it to stay.
- [ ] **Step 4:** The four suites pass (the CLI suite with `-only-testing:cmuxCLITests/CLISavedWorkspaceGroupTests`).
- [ ] **Step 5:** Commit `Keep a saved group's copy when it opens (DMX-13)`.

### Task 5: Save Group

**Files:**
- Create: `SavedWorkspaceGroupSaveResult.swift`
- Modify: the controller; `AppDelegate+SavedWorkspaceGroupMenus.swift`; `SidebarGroupHeaderRowView.swift`, `SidebarGroupHeaderRowModel.swift`, `SidebarWorkspaceGroupHeaderView.swift`, `VerticalTabsSidebar+WorkspaceGroups.swift` (beside `onCloseAndSave`); `Sources/cmuxApp.swift` (~1009); `ContentView+SavedWorkspaceGroupCommandPalette.swift`
- Test: `cmuxTests/SavedWorkspaceGroupSaveTests.swift`

**Interfaces (produces):**

```swift
struct SavedWorkspaceGroupSaveResult: Sendable { let groupId: UUID; let savedWorkspaceCount: Int; let unsavableTitles: [String] }
// Controller
func save(groupId: UUID, in manager: TabManager) async throws -> SavedWorkspaceGroupSaveResult
func isSaved(groupId: UUID, in manager: TabManager) -> Bool
// AppDelegate
func saveWorkspaceGroup(groupId: UUID, in manager: TabManager)
func canSaveSelectedWorkspaceGroup(preferredWindow: NSWindow?) -> Bool
@discardableResult func saveSelectedWorkspaceGroup(preferredWindow: NSWindow?) -> Bool
```

Titles: `Save Group` (header menu, directly above `Close and Save Group`), `Save Workspace Group` (File menu and palette, id `palette.saveWorkspaceGroup`). Message when some cannot be saved: title `Some workspaces weren't saved`, text `These can't be saved:` and one bullet per workspace.

- [ ] **Step 1: Write the failing tests.** `savesWithScrollbackAndClosesNothing` (copy has scrollback; tabs unchanged; busy terminal does not matter), `reportsWhatCannotBeSaved`, `refusesAGroupWithNothingToSave` (`.nothingToSave`), `refusesPastALimit`, `savingAFlaggedGroupReplacesTheCopy` (flag cleared; a second open version of the group gets the flag), `laterChangesAreSavedAutomatically`, `menuOffersItOnlyForUnsavedGroups` (both header menus, File menu state, palette).
- [ ] **Step 2:** APP `SavedWorkspaceGroupSaveTests`. Expected: does not compile.
- [ ] **Step 3: Implement** with fresh `loadResumeIndexes()` and `savedGroupSnapshot(of:members:keeping:resumeIndexes:)`, then `queue.save`.
- [ ] **Step 4:** The suite and the sidebar group header suites pass.
- [ ] **Step 5:** Commit `Add Save Group (DMX-13)`.

### Task 6: Closing a window, and quitting

**Files:**
- Create: `SavedWorkspaceGroupWindowClose.swift`
- Modify: `Sources/AppDelegate.swift`: `confirmCloseMainWindow`, `closeWindowWithConfirmation`, `handleMainTerminalWindowShouldClose`, `recordClosedWindowHistoryIfNeeded` (~19439), the quit cleanup (~2305) and the power-off observer (~4630); `Sources/ClosedItemHistory.swift` (label)
- Test: `cmuxTests/SavedWorkspaceGroupWindowCloseTests.swift`

**Interfaces (produces):**

```swift
struct SavedWorkspaceGroupWindowClose {
    /// Workspaces of the window's saved groups that cannot be saved. Empty for the last window, whose close quits the app.
    let unsavable: [(id: UUID, title: String)]
    let hasSavedGroups: Bool
    /// Extra text for the Close Window dialog, or `nil`.
    var warning: String? { get }
}
// Saver
func windowCloseReview(of manager: TabManager, isLastWindow: Bool) -> SavedWorkspaceGroupWindowClose
/// Writes the window's saved groups and passes on what belongs in Recently Closed:
/// the rest of the window, all of it if a write failed, or `nil` if nothing is left.
func windowWillClose(_ window: SessionWindowSnapshot, manager: TabManager, agentIndex: RestorableAgentSessionIndex,
                     recordHistory: @escaping @MainActor (SessionWindowSnapshot?) -> Void)
/// For a close that records no history: only marks the groups as closed.
func windowWillCloseWithoutHistory(manager: TabManager)
// Controller
func agentsStopped(_ agents: [SavedWorkspaceGroupStoppedAgent], in groupId: UUID)   // shared with close()
```

Warning text: `These workspaces can't be saved with their group. They go to Recently Closed:` and one bullet per workspace.

- [ ] **Step 1: Write the failing tests** (`.exclusiveAppContext` where a real window is needed; `debugCloseMainWindowConfirmationHandler` counts the questions):
  - `closingSavesTheGroupsAndTrimsHistory`: two saved groups and one loose workspace: both copies have scrollback and the frame; the entry has only the loose workspace.
  - `nothingLeftMeansNoEntry`.
  - `groupIgnoringItsCopyGoesToHistory`: the whole group is in the entry and the copy's bytes are unchanged.
  - `sshWorkspaceGoesToHistoryOutsideItsGroup`: its `groupId` is `nil` and the entry has no group.
  - `dockTabsStayInHistory`: the entry has no workspaces but has the Dock; reopening it gives one new workspace and the Dock's tabs. Its menu detail is `Dock tabs`.
  - `failedWriteKeepsTheWholeWindow`, and `failureInOneWindowDoesNotAffectTheNext`.
  - `closeDuringAnAutomaticSaveWins`: queue an automatic save, close at once: the copy has the window's scrollback.
  - `agentMissedByTheCaptureIsKept`.
  - `groupCanReopenAtOnce`: resume claims released; `open` waits for the write.
  - `asksOnce` (parameterized: red button, Close Window): busy terminal in a saved group: 1 question; cancel leaves the window open.
  - `doesNotAskWithoutReason`: idle saved group, or a busy window without a saved group and another window open: 0 questions from the red button.
  - `alwaysAsksAboutUnsavableWorkspaces`, and `lastWindowDoesNotMentionThem`.
  - `silentCloseOnlySetsTheDate`.
  - `quitSavesWithScrollback`, and `slowDiskDoesNotBlockTheQuit`: `waitForAll(within: .milliseconds(50))` returns `false` while a write is held.
- [ ] **Step 2:** APP `SavedWorkspaceGroupWindowCloseTests`. Expected: does not compile.
- [ ] **Step 3: Implement.**
  - `handleMainTerminalWindowShouldClose`: before the XCTest early return, if the close is not preconfirmed, another main window is open and the window has saved groups, ask when a tab or the window's Dock is busy or `unsavable` is not empty. Under XCTest, ask only if the debug handler is set.
  - `recordClosedWindowHistoryIfNeeded`: a suppressed close calls `windowWillCloseWithoutHistory`, except for groups in progress, which Close and Save handles. Otherwise call `windowWillClose` before the check for an empty window. The app was not asked to record anything while quitting or restoring; keep that.
  - Quit and power-off pass `savedGroups: .quit`, which sets `closesWindow` because the windows do close; both then await `queue.waitForAll(within: .seconds(2))` before `flushPendingSaves()`.
- [ ] **Step 4:** The suite passes, and so do the suites that cover closed-window history, close confirmation and last-window close (`grep -l "debugCloseMainWindowConfirmationHandler\|ClosedWindowHistoryEntry" cmuxTests/*.swift`).
- [ ] **Step 5:** Commit `Save a window's groups when it closes and on quit (DMX-13)`.

### Task 7: Delete Group and the picker

**Files:**
- Create: `SavedWorkspaceGroupDeleteFlow.swift`
- Modify: `VerticalTabsSidebar+WorkspaceGroups.swift` (`onDelete`), `SidebarWorkspaceGroupDialogs.swift`, the controller, `SavedWorkspaceGroupPickerRow.swift`, `...Row+Listing.swift`, `...RowView.swift`, `...PickerModel.swift`, `SavedWorkspaceGroupDialogs.swift`, `scripts/ui-lab/harnesses/saved-group-picker.swift`
- Test: `cmuxTests/SavedWorkspaceGroupDeleteTests.swift`, `SavedWorkspaceGroupPickerTests.swift`, `SavedWorkspaceGroupPickerRowTests.swift`

**Interfaces (produces):**

```swift
// Controller
func openGroupIds() -> Set<UUID>          // calls noteOpenGroups() first
/// Closes the group's workspaces into Recently Closed, then deletes its copy.
func deleteGroup(confirmed: WorkspaceGroupDeletionConfirmation, in manager: TabManager) -> (closedCount: Int, copyDeletion: Task<SavedWorkspaceGroupError?, Never>)
func confirmDeleteWorkspaceGroup(groupName: String, memberCount: Int, deletesSavedCopy: Bool = false) -> Bool
@MainActor struct SavedWorkspaceGroupDeleteFlow {   // what onDelete calls
    let controller: SavedWorkspaceGroupController
    let prompts: any SavedWorkspaceGroupPrompting
    /// Asks if needed, deletes, and says so if the copy could not be deleted.
    func run(confirmation: WorkspaceGroupDeletionConfirmation, in manager: TabManager, window: NSWindow?) async
}
// Picker row
let isOpen: Bool     // the view shows "Open" in place of closedText
```

Texts: Delete Group adds `Its saved copy is deleted too. You can't undo that.` The picker's delete dialog, when an open group is selected: `You can't undo this. Groups that are open stay open and are no longer saved.`

- [ ] **Step 1: Write the failing tests.** `deletingASavedGroupAlwaysAsks` (also empty and unpinned), `deletesWorkspacesAndCopy`, `cancelDeletesNothing`, `copyThatCannotBeDeletedStaysListedWithAMessage`, `unsavedGroupIsUnchanged` (no extra text, no file touched), `openGroupsAreMarkedAndLast` (order: closed newest first, then open newest first), `newestClosedGroupIsSelected`, `choosingAnOpenGroupSwitchesToIt` (New Window and Current Window), `openAndClosedTogether`, `deletingAnOpenGroupInThePickerKeepsItOpen` (and later changes write no copy).
- [ ] **Step 2:** APP on the three suites. Expected: do not compile.
- [ ] **Step 3: Implement.** `listings()` calls `noteOpenGroups()` and waits for its date updates before reading. The model sorts.
- [ ] **Step 4:** The suites pass. Run `scripts/ui-lab/ui-lab.py saved-group-picker` and look at the light and dark images: "Open" lines up with the closing times.
- [ ] **Step 5:** Commit `Mark open groups in the picker and delete the copy with the group (DMX-13)`.

### Task 8: Socket, CLI and docs

**Files:**
- Modify: `SavedWorkspaceGroupSocketCommand.swift`, `SavedWorkspaceGroupSocketHandler.swift`, `TerminalController+SavedWorkspaceGroups.swift`, `TerminalController+ControlSocketAsync.swift`, `TerminalController+Capabilities.swift`, `ControlCommandExecutionPolicy.swift`, `TerminalController+WorkspaceGroupAction.swift`, `TerminalController+ControlWorkspaceGroupContext.swift`, `TerminalControllerControlCommandContext.swift`, `ControlCommandCoordinator+WorkspaceGroupRemoval.swift`, `ControlWorkspaceGroupContext.swift`, `CLI/CMUXCLI+SavedWorkspaceGroups.swift`, `CLI/cmux.swift` (`delete` ~13371 and the usage list ~13294), `docs/workspace-groups.md`, the "Open or closed" part of the DMX-6 design
- Test: `SavedWorkspaceGroupSocketTests.swift`, `CLISavedWorkspaceGroupTests.swift`, `ControlCommandExecutionPolicyTests.swift`, the coordinator's workspace group tests, `RemoteCLIRelayPolicyTests.swift`

**Interfaces (produces):**

```swift
case save(groupId: UUID, manager: TabManager)            // socket command
func controlWorkspaceGroupIsSaved(routing: ControlRoutingSelectors, groupID: UUID) -> Bool   // default false in an extension
```

- `workspace.group.save` takes `group_id` and an optional `window_id`. It answers `group_id`, `saved_workspace_count` and `unsaved_workspaces` (titles).
- `workspace.group.saved` rows gain `open` (Boolean). The CLI prints `Open` in place of the date.
- `workspace.group.delete` with `close_workspaces`, and the `delete` group action, answer `confirmation_required` for a saved group unless `force` is `true`. A `force` that is not a Boolean is `invalid_params`. Message: `This group is saved. Deleting it deletes the saved copy too. Retry with --force.`
- `window.close` without `force` adds the window's unsavable workspaces to `workspace_ids`, unless it is the last window.

- [ ] **Step 1: Write the failing tests.** Socket: `save` success, unsaved titles, unknown group, group not in the named window, relay refusal; `saved` marks open groups; both delete routes refused, forced, and unchanged for an unsaved group; `delete` without `close_workspaces` ungroups and keeps the copy; `window.close` refusal. CLI: arguments and output of `save`, `saved` and `delete --close-workspaces --force`; `--force` after `--` is not a flag. Policy: `workspace.group.save` runs on the worker and the relay denies it, and `force` on `workspace.group.delete` stays denied. `mobileCapabilitiesDoNotListIt`.
- [ ] **Step 2:** PKG `CmuxControlSocket` and `CmuxRemoteWorkspace`, APP `SavedWorkspaceGroupSocketTests`, then the CLI suite. Expected: the new tests fail with `method_not_found` or a missing symbol. The relay tests can pass at once, because the policy denies by default.
- [ ] **Step 3: Implement.** Both delete routes call `controller.deleteGroup`; a failed copy deletion shows the message from Task 7.
- [ ] **Step 4:** All suites above pass.
- [ ] **Step 5: Update the docs.** `docs/workspace-groups.md`: replace "Its saved copy is removed once the group is open", describe Save Group, automatic saves, closing the window, Ungroup, Delete Group and the "Open" mark, and list the new command, method and parameters. In the DMX-6 design, replace "Open or closed" with one sentence and a link to the DMX-13 design.
- [ ] **Step 6:** Commit `Add workspace-group save and protect saved groups in the CLI (DMX-13)`.

### Task 9: Whole-branch checks and PR

- [ ] **Step 1:** `scripts/localize-changes --base origin/classic`. Report the localization audit. No native speaker has reviewed the translations.
- [ ] **Step 2:** `python3 scripts/verify-local.py --affected origin/classic`. Expected: every selected check passes.
- [ ] **Step 3:** Run the affected app suites, all of `CmuxWorkspaces`, `CmuxControlSocket` and `CmuxRemoteWorkspace`. For each failure, run the same test on `origin/classic` in its own worktree before calling it an older failure.
- [ ] **Step 4:** Compare the branch with each line of the ticket and of the spec's Testing section.
- [ ] **Step 5:** `/ccmagic:review-ticket DMX-13`. Fix what it finds, then rerun the affected suites.
- [ ] **Step 6:** Push. Show Devon the PR text and wait for approval before creating it. It has `Closes DMX-13 (#22)`, the older tests whose expectations changed, what was not tried in a running app (the spec's "By hand" list), and the changelog line `Changed: A saved workspace group stays saved while it is open, and closing its window keeps it.`
- [ ] **Step 7:** Check that the review covers the PR's head commit, then move DMX-13 to In Review with the PR link.
