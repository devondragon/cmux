# Stalled-agent badge (DMX-5)

## Why

With several agents running, a silent agent looks the same whether it is
working, stuck or waiting. Devon wants the sidebar to say when a running agent
has gone quiet, so a stuck session is noticed in minutes, not hours.

## What Devon approved (2026-12-21)

- A running agent with no activity for 5 minutes gets an amber "Quiet 6m"
  on its workspace row. The badge clears on the agent's next event.
- The threshold is a setting. 0 turns the badge off.
- A long tool call (a Bash command, a subagent) is not "quiet": Claude Code
  reports every tool call's end, on success and on failure.
- An optional notification when the badge appears, off by default.
- Claude Code and Codex, wherever dmux already tracks the agent as running.
- Waiting for input or permission is already shown and is out of scope.

## Non-goals

- Detecting a hung tool call. A command that never returns keeps the agent
  "busy" by design; the badge is for a model turn that stopped producing
  events.
- Dock panels. Only sidebar workspace rows get the badge.
- Changing the agent lifecycle phases or the journal.

## Design

**Activity clock.** `AgentQuietClock` (CmuxAgentJournal package, pure value
type) keeps, per surface and agent key, the time of the last event, whether
the agent is running or waiting on the user, and the set of open tool-call
IDs:

- `PreToolUse` adds its tool-call ID, `PostToolUse` and `PostToolUseFailure`
  remove theirs. IDs make a repeated event harmless: Claude's tool start
  reaches the journal twice, from its hook and again from Feed telemetry.
- A tool event without an ID only refreshes the time. The Feed telemetry
  copy of a tool start has no ID, so counting it would leave a call open
  forever.
- A permission prompt or question (`needsInput`) pauses the clock and keeps
  the open tool calls, because an approved command keeps running after it.
- Any other phase, or a cleared lifecycle, removes the entry.
- Quiet time is `now - lastEvent` while running with no open tool call,
  otherwise none.

**Feeding it.** `AgentJournalLifecycleCenter.reduceIngest` already returns a
`LifecycleApplication` for every attributed, non-subagent event. It gains the
event's `nativeEvent` and its request identity (the tool-call ID). `apply`
(main actor) passes the panel, agent key, workspace id, phase, native event
and tool-call ID to `AgentQuietMonitor.shared`. Startup replay passes no
native event and starts the clock at the time of the apply.

**Claude hooks.** `PostToolUse` (every tool) and `PostToolUseFailure` run the
queued subcommand `post-tool-use`. It is an allowed Claude queued subcommand,
best-effort telemetry like `pre-tool-use`, and delivers as
`hooks feed --source claude`, so the payload's own `hook_event_name` decides
success or failure, and the bridge forwards `tool_use_id` as the request
identity. The journal reconciler already keeps a late tool event from
reopening a finished turn (only a tool start can) and from clearing a pending
"Needs input". Codex reports both tool events the same way.
The PushNotification bridge stays. The wrapper's standard settings string in
`Resources/bin/cmux-claude-wrapper` is updated to the same bytes. Codex
already reports both tool events.

**Monitor.** `AgentQuietMonitor` (app, `@MainActor`) owns the clock, records
the workspace of each panel, and runs a 30-second timer while any running
entry exists. Each tick it finds workspaces whose quiet minute count changed,
posts `agentQuietStateDidChange` with their ids, and sends the optional
notification once per quiet stretch. `ContentView` listens and calls
`scheduleWorkspaceSnapshotRefresh(workspaceId:)`.

**Badge.** `SidebarAgentQuietDecorator` rewrites a status entry whose
`workState` is `.running` and whose key has a quiet time at or past the
threshold: the value becomes "Quiet 6m" (whole minutes) and the color becomes
amber `#FF9500`, unless the entry already has the error color `#FF453A`. It
runs before the DMX-4 usage decoration, so the usage text follows it:
`Quiet 6m · Opus 4.8 · 420K/1M · 42%`, and the context-fill colors still win
at 70 and 90 percent. The threshold is part of `PresentationKey`, so changing
it rebuilds cached rows at once.

**Settings.**

- `sidebar.agentQuietMinutes`: Int, default 5, range 0...60, 0 is off.
  Stepper row in Settings > Sidebar.
- `sidebar.agentQuietNotification`: Bool, default false. Toggle row,
  disabled when the minutes are 0.

Both follow the existing wiring for sidebar keys (catalog, JSON path support,
supported paths, template, schema, all-keys reference, settings UI, search
index and aliases, localization).

**Notification.** Delivered through `AgentNotificationDelivery` with
category `.other`, gated by the new setting. Title: the workspace title.
Body: "No agent activity for N minutes".

## Approaches considered

- **Status entry timestamps.** `SidebarStatusEntry.timestamp` is set on the
  first "Running" write and not on later identical writes, so it cannot tell
  a quiet agent from a busy one. Rejected.
- **Hibernation controller's lifecycle timestamps.** Private, and gated by
  the hibernation feature. Rejected.
- **Clock in the journal consumer's reducer state.** It already has
  `newestOccurredAtMs`, but that state lives in a detached task and does not
  know open tool calls. A separate main-actor monitor fed from `apply` is
  smaller and keeps the journal untouched. Chosen.

## Left to the builder

File placement, the exact timer mechanism, and test names.
