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
- `UserPromptSubmit` and `SessionStart` forget open tool calls: an
  interrupted turn (Esc) ends without a tool end or Stop.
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
best-effort telemetry like `pre-tool-use`, and delivers to
`claude-hook post-tool-use`. That handler resolves the target like
`pre-tool-use` and journals one observation: `agent.state.changed` with no
declared phase, the payload's own event name (`PostToolUse` or
`PostToolUseFailure`) and `tool_use_id` as the request identity. It sets no
status and makes no Feed item. An observation moves no phase, so a tool end
can neither reopen a finished turn nor clear "Needs input".

Supporting changes found in review:

- The Feed bridge was rejected: its classifier has no Claude
  `PostToolUseFailure` and reports it as `PreToolUse`, and every tool end
  would add a Feed item.
- The Feed telemetry copy of a tool event now carries `tool_use_id` as
  `request_id`, so a subagent's `agent_id` is never taken as a tool-call ID.
- Queue compaction of oversized payloads (tool output over 64 KiB) keeps
  `tool_use_id`.

The PushNotification bridge stays. The wrapper's standard settings string in
`Resources/bin/cmux-claude-wrapper` is updated to the same bytes. Codex
already reports both tool events through the Feed with `tool_use_id`.

**Monitor.** `AgentQuietMonitor` (app, `@MainActor`) tracks only `claude_code`
and `codex`, the agents whose tool starts and ends both carry an ID. It owns
the clock, records the workspace of each panel, and runs a 30-second timer
while any agent is tracked. Each tick it drops panels that no longer exist
(the journal projection also drops them when it finds a panel gone), finds
workspaces whose quiet minute count changed,
posts `agentQuietStateDidChange` with their ids, and sends the optional
notification once per quiet stretch. `ContentView` listens and calls
`scheduleWorkspaceSnapshotRefresh(workspaceId:)`. Any activity on an agent
whose row is, or could already be, showing "Quiet" announces its workspace at
once, so the badge clears without waiting for a tick.

**Badge.** `SidebarAgentQuietDecorator` rewrites a status entry whose
`workState` is `.running` (or, for Codex and other agents that set no work
state, whose icon is the running `bolt.fill`) and whose key has a quiet time
at or past the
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
Body: "No agent activity for N min" (avoids "1 minutes").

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
