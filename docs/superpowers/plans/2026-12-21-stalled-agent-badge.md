# Stalled-Agent Badge Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Mark a sidebar workspace row "Quiet Nm" in amber when its running agent has produced no events for the configured minutes, without counting long tool calls.

**Architecture:** A pure `AgentQuietClock` tracks last event time and open tool calls per surface and agent key. The journal projection's `apply` feeds a main-actor `AgentQuietMonitor`, which ticks every 30 s, asks the sidebar to refresh changed workspaces, and sends an optional notification. A decorator rewrites the running status entry before the DMX-4 usage decoration.

**Tech Stack:** Swift 6.0, SwiftPM packages, Swift Testing, Python repo tests.

**Spec:** `docs/superpowers/specs/2026-12-21-stalled-agent-badge-design.md`

## Global Constraints

- Mark fork edits with `// Fork:` comments; keep them local.
- Swift 6.0 compatible. US English, no em dashes in strings.
- User-facing strings localized in all 9 macOS locales; avoid "%" in source strings.
- Amber `#FF9500`; error color `#FF453A` is never replaced.
- `sidebar.agentQuietMinutes` Int default 5, range 0...60, 0 off. `sidebar.agentQuietNotification` Bool default false.
- Badge text: "Quiet \(minutes)m" in whole minutes.
- Claude `PostToolUse` (matcher "") and `PostToolUseFailure` (matcher "") run queued subcommand `post-tool-use`; the PushNotification group stays.

## Review Focus

- Parallel tool calls: two PreToolUse then one PostToolUse must still count as busy.
- A dropped PostToolUse (best-effort telemetry) must fail safe: no badge, never a false badge.
- An agent that goes idle or needs input must lose its clock entry, so a later run starts fresh.
- The selected row and the compact status glyph mode must not crash or show stale text.
- Changing the minutes setting must refresh cached rows immediately (PresentationKey).

---

### Task 1: AgentQuietClock

**Files:**
- Create: `Packages/macOS/CmuxAgentJournal/Sources/CmuxAgentJournal/AgentQuietClock.swift`
- Test: `Packages/macOS/CmuxAgentJournal/Tests/CmuxAgentJournalTests/AgentQuietClockTests.swift`

**Interfaces — Produces:**
- `public struct AgentQuietClock: Sendable, Equatable`
- `public mutating func record(surfaceId: String, agentKey: String, isRunning: Bool, nativeEvent: String?, at: Date)`
- `public mutating func remove(surfaceId: String, agentKey: String)`
- `public mutating func removeSurface(_ surfaceId: String)`
- `public func quietDuration(surfaceId: String, agentKey: String, now: Date) -> TimeInterval?`
- `public var isEmpty: Bool`, `public var entries: [Key]` where `Key` has `surfaceId`, `agentKey`.

- [ ] Write tests: busy during open tool, quiet after PostToolUse, parallel tools, failure closes a tool, non-running removes, never below zero, nil native event refreshes time.
- [ ] Run `swift test --package-path Packages/macOS/CmuxAgentJournal --filter AgentQuietClock`; expect compile failure.
- [ ] Implement; rerun; expect pass. Commit.

### Task 2: Claude tool-end hooks

**Files:**
- Modify: `CLI/CMUXCLI+ClaudeHookSettings.swift`, `Resources/bin/cmux-claude-wrapper`, `Packages/macOS/CMUXAgentLaunch/Sources/CMUXAgentLaunch/AgentHookDeliveryPolicy.swift`, `Sources/AgentHookDeliveryEvent.swift`
- Test: `tests/test_claude_wrapper_hooks.py`, `cmuxTests/AgentHookDeliveryQueueTests.swift`, CMUXAgentLaunch policy tests

- [ ] Update the expected hook map in the Python test and add delivery-event tests (`("claude","post-tool-use")` delivers `hooks feed --source claude`, is best-effort). Run; expect failure.
- [ ] Implement in the emitter, the wrapper standard string (same bytes), the policy set and the delivery event. Rerun; expect pass. Commit.

### Task 3: Settings

**Files:** the sidebar key wiring set listed in the spec, plus `Sources/KeyboardShortcutSettingsFileStore.swift` for the Int parse.

**Interfaces — Produces:** `SidebarCatalogSection.agentQuietMinutes` (`DefaultsKey<Int>`), `agentQuietMinutesRange = 0...60`, `agentQuietNotification` (`DefaultsKey<Bool>`), `SidebarWorkspaceDetailSettings.agentQuietMinutes`.

- [ ] Write tests: catalog defaults, JSON file parse accepts 0...60 and rejects 61, anchor resolution for both rows, supported-paths and schema parity. Run; expect failure.
- [ ] Implement wiring, UI rows, curated entries, search, localization. Rerun package, app and Python checks; expect pass. Commit.

### Task 4: Monitor, badge and refresh

**Files:**
- Create: `Sources/Sidebar/AgentQuietMonitor.swift`, `Sources/Sidebar/SidebarAgentQuietDecorator.swift`
- Modify: `Sources/AgentJournalLifecycleCenter+Projection.swift`, `Sources/AgentJournalLifecycleCenter.swift` (pass native event), `Sources/SidebarWorkspaceSnapshotFactory.swift`, `Sources/SidebarWorkspaceSnapshotBuilder.swift`, `Sources/ContentView.swift`
- Test: `cmuxTests/SidebarAgentQuietTests.swift` (new; run `scripts/sync-test-wiring`)

**Interfaces — Consumes:** Task 1 clock, Task 3 settings.
**Produces:** `AgentQuietMonitor.shared.record(panelId:workspaceId:agentKey:phase:nativeEvent:)`, `quietMinutesByStatusKey(workspaceId:thresholdMinutes:now:) -> [String: Int]`, `Notification.Name.agentQuietStateDidChange`; `SidebarAgentQuietDecorator.decorate(_:quietMinutesByStatusKey:) -> [SidebarStatusEntry]`.

- [ ] Write tests: decorator replaces running value with "Quiet 6m" and amber, leaves waiting/subagents entries, keeps error color, no change under threshold; monitor reports minutes only at or past threshold and only for running; threshold in PresentationKey; usage decoration follows the quiet text. Run; expect failure.
- [ ] Implement; rerun; expect pass. Commit.

### Final

- [ ] `python3 scripts/verify-local.py --affected origin/classic`, schema `--check`, parity and supported-paths tests, package suites, affected app suites.
- [ ] Fable whole-branch review, one fix pass, PR with "Closes DMX-5 (#8)".
