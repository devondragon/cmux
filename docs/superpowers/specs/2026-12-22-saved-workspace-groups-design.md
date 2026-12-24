# Saved workspace groups (DMX-6)

GitHub issue: #9.

## Why

Devon keeps one sidebar group of workspaces per area of work and wants to put
a whole area away for a weekend or time off, then bring it back days later
with the same workspaces, tabs and splits. The model is a browser's saved tab
groups. Today, closing a group loses it: Delete Group puts each workspace in
Recently Closed as a separate entry, the group itself is not kept, and that
list drops old entries once it holds 100 workspaces or 500 items.

Example used below: a group named "Tribe" is closed on Friday and reopened on
Monday.

## Goals

- Close a group in one action and get it back later, however much later.
- Reopen the workspaces, their order, tabs, splits, working directories,
  browser and markdown tabs, and the group's name, color, icon, pin and
  collapsed state.
- Bring agents back without starting them all at once.
- Never lose a group: a failed save closes nothing, and a failed reopen keeps
  the saved copy.

## Non-goals

- Fixed templates that open the same way every time, or two open copies of
  one saved group.
- Restarting dev servers or other ordinary commands.
- Importing groups from official cmux, or exporting and sharing saved groups.
  DMX-10 covers import and stays deferred.
- Syncing saved groups between machines, or showing them in the mobile app.
- A list of closed groups in the sidebar. It can be added later on top of the
  same store.

## What would make this a failure

- A group that closed but cannot be reopened.
- Two tabs writing to the same Claude or Codex session.
- Reopening a large group starting every agent at once.
- Changes to shared code that make upstream cherry-picks conflict often.

## What Devon decided (2026-12-22)

- **Unit.** The saved unit is an existing sidebar group.
- **Open or closed.** A saved group stays saved while it is open, as described
  in [the DMX-13 design](2026-12-23-keep-saved-groups-saved-design.md).
- **Agents.** Agents that were running come back asleep. Each one resumes when
  its tab is viewed.
- **Reopening.** File > Open Saved Workspace Group... shows a list of saved
  groups with a choice of new window (the default) or the current window.
- **No sidebar list.** Saved groups are reached from menus, the command
  palette and the CLI.
- **Approach A** below.

Devon also approved these proposals:

- "Close and Save Group" sits in the group header's right-click menu, the File
  menu, the command palette and the CLI. Delete Group is unchanged.
- If the group is all that is in its window, the window closes too, and
  reopening in a new window restores its size and position. If it is the only
  window, the window stays with a fresh workspace.
- Closing asks first only if an agent is mid-task or a command is running, and
  names what would stop.
- Reopening has an assignable shortcut with no default key.
- Saved groups live in their own storage in the Application Support folder
  dmux uses, survive a reinstall and never expire.

## Approaches considered

- **A. Own storage, one restore route per target. Chosen.** A saved group is a
  window snapshot that holds only that group. New window passes it to the
  code that already restores windows at launch. Current window uses one new
  function that adds workspaces to a live window and rebuilds the group. There
  are two routes to test, but the default is the well-used one and most new
  code is in new files.
- **B. Own storage, always restore into a new window.** Current Window would
  then move each workspace across with the existing move command. This has one
  restore route, but a window appears and vanishes, the group has to be rebuilt
  after the move anyway, and a failure halfway splits the group across two
  windows.
- **C. A group entry in Recently Closed.** This needs the least new storage code,
  but the list evicts old entries and has a clear command, so groups would need
  exemptions from both, in a file upstream maintains.

Saved layouts (`cmux layout`) were ruled out earlier. A layout covers one
workspace, drops commands, and turns markdown and file preview tabs into
blank terminals.

## Behavior

Items marked "(my call)" were not discussed with Devon.

### Closing

1. Collect the group's workspaces, including its anchor.
2. Check for busy work. A terminal with a tracked agent is busy only while the
   agent is working. An agent waiting at its prompt, waiting for input or
   already asleep is not busy. The app does not know the state of an agent
   that just started or resumed. The agent's hook record decides then: idle or
   waiting for input is not busy, and any other record, or none, is. Claude
   records idle when it starts or resumes, but the agent index skips a session
   that has no transcript yet, so a new one is busy until its first message.
   Claude also reports a start after it compacts a conversation, often in the
   middle of a turn. That start keeps the recorded state, so an agent that is
   working still counts as busy.
   Other agents record an unknown state, so they are busy until their first
   turn. The check loads a fresh agent index, because a cached one can be
   older than a resume. If that takes too long, or the record is about another
   process than the one the tab tracks, the record does not count and the
   agent is busy. Any other tab is busy when closing it would warn
   today: a running command or unsaved edits. If anything is busy, one dialog
   lists each workspace and what would stop. Cancel changes nothing.
3. Some workspaces cannot be saved. These are the ones a session snapshot
   skips, such as a remote tmux mirror, and any SSH or Cloud workspace,
   because closing one ends its remote session and a later reattach would
   probably fail. The dialog names them and says they will not come back (my
   call). A group with nothing that can be saved is refused.
4. Build the snapshot with scrollback, using a fresh agent index so an agent
   started moments ago is included.
5. Write it to disk. If the write fails, show the error and close nothing. If
   the user changed anything in the group meanwhile, such as a draft, a title
   or the layout, write it again, three times at most, and then give up.
   Terminal output, status text and page titles do not count as changes,
   because a busy group could then never close.
6. Close the workspaces without adding them to Recently Closed, which would
   create a second way to reopen the same agent sessions (my call).
7. Close the window if nothing else is in it. A tab in the window's own Dock
   counts as something else, so that window stays, with a fresh workspace (my
   call). The app never quits because a group was closed.

A pinned group closes without an extra confirmation, because nothing is lost
(my call). An empty pinned group can be saved too.

### Reopening

```
Open Saved Workspace Group

  > Tribe            13 workspaces    closed Friday
    Side projects     4 workspaces    closed December 2

  [Delete...]          [Cancel] [Current Window] [New Window]
```

- The list is sorted newest first. Return or a double-click opens in a new
  window. Escape cancels. With nothing saved, the list says so and explains how
  to save a group (my call).
- Several groups can be selected. They open together in one window, in list
  order, so a window that held two groups can be brought back in one step (my
  call).
- Delete asks for confirmation, because it is permanent (my call).
- **New window** uses the saved size and position only when the group's window
  closed with it. Otherwise the window is placed like any new window.
- **Current window** is the one that was active when the command ran. The group
  goes after the existing groups, or after the pinned ones if it is pinned.
  Everything already in the window stays as it was.
- The workspace that was selected in the group is selected again. If there is
  none, the anchor is selected. The selected workspace's visible agent resumes
  at once because it is being viewed.
- Workspaces, tabs and the group get their old IDs where those are free, and new
  ones where they are not, as session restore does today.

Agents:

- An agent that was running or already asleep at close comes back asleep. An
  agent the user had exited comes back as a shell that can be resumed by
  hand. This differs from an app relaunch, which can resume a Claude session
  that ended normally (`shouldAutoResumeNormallyEndedClaude`), so the copy being
  opened has auto-resume turned off for that session.
- These rules also cover agents in a workspace's Dock.
- Restoring must not count as viewing. Today, restore selects a tab in every
  pane, and selecting a sleeping agent's tab wakes it
  (`Workspace.applyTabSelectionNow`), even in a workspace nobody is looking
  at. Opening a saved group needs a hold on waking that lasts until the
  workspace is first shown, because some focus work runs after the restore has
  finished. Session snapshots record the hold while it lasts, so after a
  relaunch the agents in a workspace nobody has looked at are still asleep. A
  workspace without the hold restores as it did before.
- With `terminal.autoResumeAgentSessions` off, every agent comes back as a
  shell to resume by hand (my call).
- An agent whose launch command cannot be reproduced cannot use the sleeping
  state. It comes back as a shell to resume by hand (my call), so that reopening
  never starts agents in the background.
- Waking an agent must go through the existing ownership check, so a session
  that is already live elsewhere is not resumed a second time. That check also
  refuses a session that was resumed less than a minute ago, or whose old
  process has not exited yet, and leaves a plain shell. So closing a group
  releases the resume claims of the agents it stopped, and opening the group
  again first waits up to five seconds for their processes to exit. An agent
  that was asleep at close keeps its claim, which can only belong to another tab.
- A tab that was viewing a Claude background session (`claude attach`)
  reattaches when the group opens, as it does after a relaunch. Marking it
  asleep would resume the session as a second writer (my call).
- Any Claude session that its background daemon still runs also reattaches,
  including one that was asleep at close.
- A terminal with a detected tmux attach reattaches when the group opens,
  unless Claude's daemon runs its session.

Scrollback follows the session snapshot rule. A shell at its prompt keeps its
scrollback. A terminal with a command still running does not, and agents
redraw their own conversation when they resume.

### When something goes wrong

- **Some workspaces do not reopen.** Keep the ones that did, name the missing
  ones, and cut the saved copy down to the missing ones. Compare against the
  saved list, because the restore code can drop workspaces without an error.
- **The group is already open.** This happens after a partial reopen, after a
  crash between saving and closing, or after Restore Previous Launch. Opening
  the saved copy adds only the workspaces the open group lacks, selects the
  group, and then removes the saved copy (my call).
- **Closing a group that still has a saved copy.** The new save replaces it,
  and keeps any saved workspace that is not in the open group, so a missing
  workspace is never thrown away (my call).
- **A saved file cannot be read, or a newer dmux wrote it.** The list shows it
  as unreadable. It is never overwritten or removed except by Delete.
- **Too many workspaces.** Session restore handles 128 workspaces per window.
  Refuse to save a larger group, and refuse an open that would take a window
  past the limit. A snapshot also holds 512 tabs per workspace and 512 in its
  Dock and drops the rest without an error, so a group with more is refused.
- **Two groups in one window with the same idempotency key.** The key names one
  group per window, so the reopened group loses it (my call).

A saved copy is removed only after the group is open and the app session has
been written with the group in it. A crash in between leaves both, which the
"already open" rule handles. That session write has no scrollback, so the
scrollback of the reopened terminals goes into the app's crash checkpoints
first. If that fails, the copy stays, also when the group is opened again
while it is open. It goes away as usual once the group has been closed and
saved again, or after a relaunch.

## Storage

- One file per group (my call), so one damaged file cannot affect the others:
  `~/Library/Application Support/cmux/saved-workspace-groups-<bundle id>/<group id>.json`.
  `scripts/dmux/build-and-install.sh` does not touch this folder.
- Each file has a format version, the saved date, whether the window closed
  with the group, and a `SessionWindowSnapshot` holding only the group.
- Writes are atomic. Files are readable only by the user, because scrollback
  can hold anything printed in a terminal.
- The snapshot is stored unchanged. Agents are marked asleep when the group is
  opened, so the current auto-resume setting decides.

## Command line

Names are my call:

```
cmux workspace-group close <group> [--force]
cmux workspace-group saved
cmux workspace-group open <saved group> [--current-window]
cmux workspace-group delete-saved <saved group>
```

- `close` saves the group and closes it. If something is busy or cannot be
  saved, it lists those items and fails unless `--force` is given. It never
  shows a dialog.
- `close` can run in a terminal of the group itself. Its own command does not
  count as busy there, unless the tab has a tracked agent.
- `<saved group>` is an ID or a name. A name shared by two saved groups fails
  and lists their IDs.
- `--current-window` means the caller's window. Focus follows the existing
  socket focus policy for open commands.
- The new socket methods stay out of the remote relay allowlist and the mobile
  capability list.

## Constraints

- Every entry point calls the same close and open actions
  (`cmux-shared-behavior`).
- New logic goes in new files. The exceptions are the menu, shortcut, palette,
  socket and CLI entries, and the hold on waking agents in `Workspace.swift`.
  The store is an `actor` with its folder injected, and follows
  `cmux-architecture`. Edits to upstream files are small and marked `// Fork:`.
- The snapshot types live in the app target, so a store in a package must
  treat the snapshot as opaque data or stay in the app target.
- App code stays Swift 6.0 compatible. All new text is localized.
- `restoreClosedWorkspace` is the closest model for adding a workspace to a
  live window, but it restores one workspace, selects it, records history and
  does not restore that workspace's Dock. The current-window route has to
  handle the Dock and select once, at the end.
- `docs/workspace-groups.md` is updated in the same pull request.

## Testing

Automated tests cover:

- Save and load, a failed write, an unreadable file and a newer version.
- The busy rules, for each agent state and for a plain terminal.
- Both restore routes: order, group details, anchor, ID collisions, and an
  untouched current window.
- Agents asleep after reopening, on both routes, including an agent in the
  selected tab of a workspace that is not showing, and the three cases that
  return a shell.
- A partial reopen, a second open that adds only what is missing, and closing
  a group that still has a saved copy.

By hand, in a tagged dev build: close a group with several Claude sessions,
quit, start again, reopen in a new window and in the current window, and
confirm that no agent process starts until its tab is viewed and that each
resumes its own conversation. Repeat with a group that shares its window, and
with the only group in the only window.

## Left to the builder

Type and file names, the picker's exact layout, whether the store lives in
`CmuxWorkspaces` or the app target, dialog wording, and how the session write
is awaited before a saved copy is removed.
