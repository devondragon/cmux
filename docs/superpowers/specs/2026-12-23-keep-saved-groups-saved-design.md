# Keep a saved workspace group saved while it's open (DMX-13)

GitHub issue: #22. Builds on
`docs/superpowers/specs/2026-12-22-saved-workspace-groups-design.md` (DMX-6).

## Why

Opening a saved group removes its saved copy. If the window is then closed
instead of using Close and Save Group, the group survives only in Recently
Closed, which drops old entries. Devon wants a saved group to stay saved until
it is deleted, like a Safari tab group.

This replaces the DMX-6 rule that a group is either open or saved.

## Goals

- A saved group keeps its saved copy while it is open, and the copy follows
  the group.
- Closing the window keeps the group without a separate save step.
- An automatic save never replaces a good copy with an empty or partial one.

## Non-goals

- Saving groups that Devon did not choose to save.
- A mark in the sidebar on groups that are saved, or a list of saved groups
  there.
- Versions or undo for saved copies.
- Making SSH, Cloud or remote tmux workspaces savable.
- Syncing saved groups between machines.

## What would make this a failure

- A saved copy that loses workspaces, agents or scrollback without Devon
  closing or changing anything.
- A closed workspace that keeps coming back.
- Typing delays from saving.
- Large edits to upstream files.

## What Devon decided (2026-12-23)

- Approach A below.
- **How a group becomes saved.** A new Save Group command saves a group without
  closing it. Close and Save Group still saves too. From then on the group
  stays saved until it is deleted.
- **Ungroup** leaves the saved copy's contents as they were, and the copy stops
  updating.
- **Closing the last workspace** leaves that workspace in the copy.
- **Moving a workspace to another group** removes it from this copy and adds it
  to the other group's copy if that group is saved.
- **SSH and Cloud workspaces.** Closing the window names them and asks first.
  They go to Recently Closed as today, along with everything else in the
  window that is not in a saved group. If the final save fails, the whole
  window goes there.
- **Delete Group** also deletes the saved copy, after asking. In the CLI it
  refuses for a saved group unless `--force` is given.

From the ticket: the picker marks groups that are open, and choosing one
switches to it. Closing one workspace removes it from the saved group.

## Approaches considered

- **A. Save from the session autosave. Chosen.** Every 8 seconds the app
  captures its windows if something changed. Saved groups are written from that
  same capture, so there is no second capture on the main thread and few edits
  to upstream files. A change reaches the copy in about 8 seconds, or up to
  about a minute if it is one that the autosave does not notice by itself.
- **B. A separate saver that reacts to each change.** It saves about 6 seconds
  sooner, but captures everything twice and needs hooks in many upstream files,
  which makes cherry-picks conflict more often.
- **C. Save only on window close and quit.** The least code, but a crash loses
  changes to the copy, and the ticket asks for saving while the group is open.

## Behavior

Items marked "(my call)" were not discussed with Devon.

### Becoming saved

- **Save Group** is in the group header's context menu, the File menu and the
  command palette, and is `cmux workspace-group save <group>` in the CLI. The
  File menu and palette act on the selected workspace's group, like Close and
  Save Group. The menus offer it only for a group that is not saved (my call).
- It saves with scrollback, closes nothing and stops nothing, so it never asks.
  If some workspaces cannot be saved, a message names them (my call). The CLI
  prints them. A group with nothing that can be saved is refused, and so is one
  past the workspace or tab limit, as in Close and Save Group.
- Close and Save Group keeps its name and behavior, except for which earlier
  workspaces it keeps (see "What a save contains").
- Opening a saved group no longer changes or removes its copy.

### Automatic saves

- A group is saved automatically while it is open and has a saved copy that
  this build can read.
- The copy is written only if something in it changed: a workspace, tab, split,
  page, draft, name, or the group's own name, color, icon, order, pin, collapsed
  state or sort setting. The DMX-6 comparison that ignores output, titles and
  status decides this. Selecting another workspace alone does not cause a write,
  but the next write records it (my call).
- Automatic saves do not capture scrollback, because that is slow and runs on
  the main thread. They keep the scrollback that the copy already has for each
  terminal that is still there. A tab can get a new id when a group opens, and
  its scrollback must survive that too. It also follows a tab that moves to
  another workspace of the group, or into or out of a Dock.
- Scrollback is captured on Save Group, Close and Save Group, window close and
  a normal quit.
- A failed automatic save leaves the earlier copy, is logged, and is tried
  again on the next autosave. There is no dialog (my call). A copy that is
  damaged or has a newer format is read again only after the file or the group
  changed.
- A group that grows past a limit stops updating and keeps its last copy until
  it is back within the limit (my call).

### What a save contains

A save holds the group's open workspaces that can be saved, plus any workspace
of the earlier copy that dmux has not seen leave. In detail:

1. A workspace leaves the copy only if dmux saw it open in this group since
   launch and it is not in the group any more. Closing it, moving it to another
   group and removing it from the group all count. What dmux saw is forgotten
   when the group ends, for example by Ungroup. If the group is then opened
   while some of its old workspaces are open on their own, those stay where they
   are, as today, and also stay in the copy (my call).
2. A workspace that is in the copy but never opened in this launch stays. This
   covers a workspace that failed to restore and one that a partial open left
   out.
3. A workspace that came back without any of its tabs counts as not opened. Its
   saved contents stay.
4. A workspace that is open but cannot be saved now, for example because it
   became an SSH workspace, keeps its earlier saved contents if it has any
   (my call).
5. A save with no workspaces never replaces a copy that has some. Closing the
   last workspace therefore leaves it in the copy, also in a pinned group,
   which stays open and empty. The next workspace added to that group replaces
   it. After a relaunch it is kept beside the new one instead, because dmux
   cannot tell a closed workspace from one that failed to restore (my call). A
   pinned group that was saved empty stays saved empty.
6. The session capture leaves out windows and workspaces past its limits. One
   that is open but not in the capture keeps its earlier contents.

Workspaces are matched by stable id, as in DMX-6.

These rules also apply to Close and Save Group. Today it keeps every workspace
of the earlier copy that is not open, which would bring back closed ones.

Nothing is saved automatically:

- before the app has finished restoring its windows, or while Restore Previous
  Launch runs;
- while the group is being opened, closed or deleted by another action;
- from a capture made without looking for running agents first, because it could
  drop the agents from the copy.

The saves on window close and quit are different. They cannot always wait for
that search, so they use the agents the app already knows about. If such a
capture shows no agent in a terminal where the copy has one, the copy's agent is
kept. Automatic saves search first, so the copy is normally seconds old. An
agent that started in the last seconds before the close can come back as a
shell, and one that exited then can come back asleep (my call).

**Restore Previous Launch** can bring back an older version of a group. It
updates the copy only if the group is not already open and its copy was not
written since this launch or after the session that is restored. Otherwise the
restored group counts as not saved: it gets no automatic saves, closing its
window puts it in Recently Closed, and Save Group replaces the copy with it (my
call).

- A copy counts as written after the session if its file changed more than 10
  seconds after the session was captured. A quit writes the copies just after
  that capture, so a smaller difference says nothing. The file's date decides,
  and the copy is not read.
- The same rule for the dates applies when the app starts with the backup or an
  archived launch because its last session is missing or cannot be used.
- A normal start uses the same rule with 2 minutes instead of 10 seconds. An
  unchanged session is written again only after about a minute, so a copy can be
  that much newer, for example after Save Group and then a crash. The rules above
  handle that. A larger difference means that saves of the session failed or were
  held back, and then the copy wins.
- `cmux restore-session --from` opens a session from another install or a file.
  Group ids can be the same there, and the dates say nothing about the copies
  here. So every group that has a copy counts as not saved, and so does one that
  is open. A window from Recently Closed follows the same rule.

### When a group ends

- **Ungroup**, and anything else that ends the group while its workspaces stay
  open, such as removing the header workspace from the group or moving it to
  another window, leaves the copy as last saved. There is no dialog.
- **Closing the last workspace** of an unpinned group ends the group, and the
  copy keeps the workspace. If several workspaces close within one autosave
  interval, the copy can keep all of them (my call). It never keeps fewer than
  one.
- **Delete Group** always asks for a saved group, and the dialog says that the
  saved copy goes too. The workspaces go to Recently Closed as today. If the
  copy cannot be deleted, a message says so and the group stays in the picker.
  For a group that is not saved, Delete Group is unchanged.

### Closing a window

- The window's saved groups are saved with scrollback, together with the
  window's size and position, and reopening one restores them. Recently Closed
  already captures the window with scrollback at this point, so the groups come
  from that capture.
- For a window with a saved group, every way of closing it by hand asks first if
  a command is running or an agent is working. Today Close Window asks, but the
  red close button closes at once while another window is open. It asks once,
  with the existing dialog. Windows without a saved group are unchanged (my
  call).
- If a saved group in the window has workspaces that cannot be saved, the dialog
  always appears and names them.
- Recently Closed gets the window without the workspaces that were saved. An
  SSH or Cloud workspace of a saved group is in that entry, outside its group,
  so reopening it does not bring the group back half empty (my call). Tabs in the
  window's own Dock stay in the entry too. If only they are left, the entry
  reopens with them and a new workspace (my call). If nothing is left, there is
  no entry.
- The entry is added after the write. If the write fails, the whole window goes
  to Recently Closed, as today.
- Reopening the group right after the close works as after Close and Save
  Group: resume claims of the stopped agents are released, and opening waits
  for their processes to exit.
- Closing a window from the CLI or socket saves the same way. It already refuses
  a busy window without `force`, and now also refuses one whose saved groups have
  workspaces that cannot be saved (my call).
- Closing the last window quits the app. The groups come back with the app, so
  the extra question about SSH workspaces does not appear (my call).

### Quitting and crashing

- A normal quit also writes the saved groups, with scrollback, from the capture
  made for the session. A failure or a slow disk must not block the quit; the
  earlier copy then stays.
- After a crash the app restores its own session as today. The saved copy is as
  recent as the last automatic save.
- A launch that does not restore the session, for example one that opens a
  folder, leaves every copy untouched. Those groups are closed and can be opened
  from the picker.

### The picker

```
Open Saved Workspace Group

  > Tribe            13 workspaces    Closed Friday at 8:45 PM
    Side projects     4 workspaces    Closed December 2 at 6:10 PM
  > dmux              6 workspaces    Open

  [Delete...]          [Cancel] [Current Window] [New Window]
```

- An open group shows "Open" in place of the closing time.
- "Closed" means when the group closed. When a group ends or its window closes,
  the copy's date is updated even if nothing else changed, also after Ungroup.
  After a crash it is the time of the last save (my call).
- Closed groups come first, newest first, then open ones, newest first. The
  newest closed group is selected at the start (my call).
- Choosing an open group brings its window forward and selects the group,
  whichever button is used. Workspaces that never opened are tried again, as
  today. A workspace that was just closed must not come back because the copy
  was not updated yet. The exception is an open group that is empty: its copy
  still has the last workspace, the picker lists it, and choosing the group
  brings it back (my call).
- Opening several groups, some of them open, switches to the open ones and
  opens the rest.
- Deleting an open group in the picker deletes only the saved copy. The dialog
  says that the group stays open and is no longer saved.

### Command line and socket

- New: `cmux workspace-group save <group>`, socket method
  `workspace.group.save`.
- `cmux workspace-group saved` marks open groups, also in its JSON.
- `cmux workspace-group delete <group> --close-workspaces` fails for a saved
  group and says why, unless `--force` is given. With `--force` it closes the
  workspaces and deletes the copy. Without `--close-workspaces` the command
  ungroups, as today, and leaves the copy. The socket method
  `workspace.group.delete` and the group action that deletes follow the same
  rule with a `force` parameter.
- `delete-saved` on an open group deletes only the copy.
- The new method and parameter stay out of the remote relay allowlist and the
  mobile capability list.

## Constraints

- Every entry point uses the same save, close, open and delete actions
  (`cmux-shared-behavior`), through `SavedWorkspaceGroupController`.
- New logic goes in new files. Edits to upstream files are small and marked
  `// Fork:`. App code stays Swift 6.0 compatible. All new text is localized.
- The file format does not change. Any new field must be optional, and the
  `SavedWorkspaceGroupFormatTests` fixture must not be regenerated.
- A capture for a saved copy must not reconcile resume bindings a second time.
  Each reconcile counts a missed search for a plain `ssh` command, and a few
  misses drop the command. Reusing the session capture avoids this.
- A copy that cannot be read, or that a newer dmux wrote, is never overwritten.
- Writes for one group are applied in order, so an older automatic save cannot
  land after the save made when its window closed.
- Comparing and encoding run off the main thread.
- `docs/workspace-groups.md` and the "Open or closed" part of the DMX-6 design
  are updated in the same pull request.

## Testing

Automated tests cover:

- Each rule under "What a save contains", including a partial open, a
  workspace that came back blank and a workspace closed right after launch.
- No automatic save during startup restore, or from a capture without agents.
- Scrollback kept across automatic saves, also when tab ids changed on opening.
- Ungroup, closing the last workspace in a pinned and an unpinned group, and
  moving a workspace between two saved groups.
- Window close: the copy, the Recently Closed entry, a failed write, several
  saved groups in one window, tabs in the window's Dock, and the dialog text for
  SSH workspaces. The dialog appears once for the red button and for Close
  Window.
- Restore Previous Launch, a start with an earlier session and an import, with a
  group that is open and with one whose copy is newer.
- An agent that the window-close capture misses but the copy has.
- Delete Group and its CLI form for saved and unsaved groups.
- The picker rows, their order, and switching to an open group.
- An automatic save that finishes late does not replace a newer copy.

By hand, at the next batch build: save a group with Claude sessions, close its
window, and reopen it; close a workspace and open the picker at once; quit and
relaunch; kill the test app and relaunch.

## Left to the builder

Type and file names, message wording, how the capture reaches the saver, how
the app knows which groups are saved without reading the folder each time, how
tab ids are matched for scrollback, and how long a quit may wait for the write.
