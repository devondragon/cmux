# Workspace Groups

Workspace groups let you nest workspaces into collapsible named sections in the sidebar. Each group has an implicit "anchor workspace," a customizable `+` button for spawning new workspaces inside it, and right-click actions for renaming, pinning, ungrouping, and editing its configuration.

## Concepts

### Anchor workspace

Every group is owned by exactly one workspace called the **anchor**. The group header in the sidebar IS the anchor's representation — there is no separate row for it. Clicking the header name area focuses the anchor's panels. Clicking the chevron toggles collapse.

When a group is created from existing workspaces, the first listed workspace becomes the anchor and no extra terminal is created. An empty group gets a new generated anchor. The anchor's working directory is inherited from the first selected workspace (when grouping a selection) or from the active workspace (when creating via the CLI without `--cwd`). A generated anchor that is still an untouched shell is skipped when you click the header name area and the first real member is focused instead.

Closing the anchor workspace closes only that workspace and **promotes the group's next member to be the new anchor**, so the group and its other members stay intact (the promoted member then shows the group name as the header). When the anchor is the group's only workspace, the group is removed. To flatten a group back into ungrouped workspaces, use **Ungroup**; to close every workspace in a group, use **Delete Group**.

### Group identity

A group has a `name`, `iconSymbol` (an SF Symbol, default `folder.fill`), and an optional `customColor` (hex string). Automation can also provide an `external_id` (or `idempotency_key`) as a caller-owned identity scoped to the window. Repeating `workspace.group.create` with that identity returns the existing group instead of creating another anchor. Names are not identities: users may have multiple groups with the same name.

The current anchor carries explicit provenance. Only an anchor created by cmux can be removed through the guarded anchor-cleanup option; a user-selected or promoted anchor is never inferred to be disposable.

### Pinning

Groups can be pinned independently of individual workspace pins. Pinned top-level rows, whether individual workspaces or groups, stay above unpinned rows. Within each tier, groups and workspaces keep the order you drag them into.

The sidebar layout, top to bottom:
1. Pinned top-level rows (workspaces and groups).
2. Unpinned top-level rows (workspaces and groups).

## Creating a group

### From the keyboard (`⌃⌘G` or `⌘⇧G`)

Press `⌃⌘G` to create a new empty workspace group. cmux inserts a fresh anchor workspace as the group header and auto-names it `Group 1`, `Group 2`, … (rename anytime via the header context menu).

Select two or more workspaces in the sidebar, press `⌘⇧G`. The first selected workspace becomes the anchor; all selected workspaces become children without creating an extra terminal. The group is auto-named `Group 1`, `Group 2`, … (rename anytime via the header context menu). `⌘⇧G` collides with React Grab's default; the group handler only consumes the chord when there is an explicit sidebar multi-selection of at least two workspaces, so React Grab still fires in single-selection and browser/terminal contexts. Rebind in Settings → Keyboard if you'd rather the two not share a key.

Single-tab groups are not created from the shortcut. Use the workspace context menu's **New Group from Workspace** entry for that.

### From a workspace context menu

Right-click any workspace in the sidebar, choose **New Empty Workspace Group** for an anchor-only group, **New Group from Workspace** for a group containing that workspace, or **New Group from Selection** when multiple workspaces are selected. The blank area below the sidebar list also offers **New Empty Workspace Group**. Same auto-naming behavior as the shortcuts.

### From the group header context menu

Right-click an existing group's header for: **Rename Group…**, **Pin / Unpin Group**, **Sort Workspaces by Name** and **Keep Sorted by Name** (see [Sorting a group by name](#sorting-a-group-by-name)), **Edit Group Config…** (opens `~/.config/cmux/cmux.json`), **Open Workspace Groups Docs**, **Ungroup Workspaces**, **Save Group** (if the group is not saved), **Close and Save Group**, **Delete Group**. Ungroup Workspaces keeps the workspaces and removes only the group container. Delete Group closes the group header workspace and every workspace inside the group; if the group contains child workspaces, it prompts for confirmation first. Save Group and Close and Save Group keep a copy you can open later, and Delete Group deletes that copy too; see [Saving a group](#saving-a-group).

### From the `+` button on a group header

Hover over a group header to reveal a trailing `+` button. Click to create a new workspace in the group at the anchor's cwd. Right-click for **New Workspace in Group**, **Edit Group Config…**, and **Open Workspace Groups Docs**.

Pressing `⌘N` while the active workspace is a group anchor or group member also creates the workspace inside that group. The default group placement is **After current**: from a regular group member, the new workspace lands right after the active member; from the anchor/header, it lands at the top of the group. A group with **Keep Sorted by Name** on ignores the placement and puts the workspace in its sorted place.

## Sorting a group by name

Right-click a group's header for two sort commands:

- **Sort Workspaces by Name** sorts the group once. It is dimmed when the group has fewer than two workspaces besides its header.
- **Keep Sorted by Name** sorts the group now and again whenever something changes that decides a workspace's place. A checkmark shows that it is on. It is off by default and set separately for each group. Turning it off leaves the order as it is.

Workspaces are sorted by the name shown in the sidebar, the way Finder sorts files: `Task 2` comes before `Task 10`, and upper and lower case are treated alike. The header stays first, then come the pinned workspaces and then the others, each sorted among themselves. Workspaces with the same name keep their order. Nothing outside the group moves.

While **Keep Sorted by Name** is on, cmux sorts the group again when:

- a workspace is created in the group or joins it, by any route;
- a workspace gets a custom name or loses it, including names that an agent or a script sets;
- a workspace is pinned or unpinned;
- another workspace becomes the header.

A title that a running program changes does not sort the group again, so workspaces without a custom name do not jump around while they work. Such a workspace can be out of order until the next sort. A notification does not move a workspace inside the group either, but it still moves the group up as before.

Changing the order inside the group yourself, by dragging, with **Move Up**, **Move Down** or **Move to Top**, or from the CLI or socket, turns the option off and keeps your order. Dragging a workspace into or out of the group or moving the whole group does not turn it off.

## Saving a group

A saved group has a copy on disk, so you can close a project and bring it back days later. The group stays saved until you delete it, whether it is open or closed. There are two ways to save one:

- **Save Group** saves a group and leaves it open. It is in the group header's context menu, the File menu and the command palette, and it is `cmux workspace-group save` in the CLI. The menus offer it only for a group that is not saved yet. If some workspaces can't be saved, cmux names them.
- **Close and Save Group** saves a group and then closes it. It is in the same places, and it is `cmux workspace-group close` in the CLI.

A saved group can hold 128 workspaces at most, and each workspace 512 tabs plus 512 in its Dock. [Some workspaces can't be saved](#what-does-not-come-back).

### While a saved group is open

The copy follows the group. A few seconds after you add, close, move or rename something in the group, cmux saves it again. Some changes take up to about a minute. These automatic saves keep the scrollback that the copy already has. Save Group, Close and Save Group, closing the window and quitting the app save the current scrollback.

- Closing a workspace, or moving it out of the group, removes it from the copy. If you move it to another saved group, it is added to that group's copy.
- Closing the last workspace leaves it in the copy, so a saved group never becomes empty that way.
- A workspace that did not open, or that came back without its tabs, stays in the copy as it was.
- If an automatic save fails, the earlier copy stays and cmux tries again.
- A group that grows past a limit keeps its last copy until it is within the limit again.

A group can come back in an older version than its copy. It then counts as not saved: the copy stays as it is and does not follow the group. This applies to:

- a group from **Restore Previous Launch**, if the group is already open, or if its copy was saved after that session or since cmux started;
- a group from the session that cmux starts with, if the copy was saved well after that session. This can happen when cmux could not save its last session or has to start with an earlier one, usually after a crash;
- a group from another session file or install, with `cmux restore-session --from`, if the group has a copy or is already open;
- a group in a window from Recently Closed, if the group has a copy or is already open.

Choose Save Group to replace the copy with the open group. Close and Save Group replaces it too.

To get at the copy instead, close the group's window or all of its workspaces, and then open the group from the [list of saved groups](#opening-a-saved-group). While the older version is open, choosing the group in the list only switches to it.

### Closing a saved group

You can close the window. Its saved groups are saved with their scrollback and the window's size and position, and you open them again from the list of saved groups. The rest of the window goes to Recently Closed, and so do SSH and Cloud workspaces of a saved group. The other workspaces [that can't be saved](#what-does-not-come-back) are not kept. A window that has only saved groups adds nothing to Recently Closed. If saving fails, the whole window goes there. If an agent is working, a command is running or a workspace of a saved group can't be saved, cmux asks before the window closes. Closing the last window by hand quits the app, and its groups come back with the app.

You can also use Close and Save Group:

- Nothing closes unless the saved copy was written. If saving fails, the group stays open.
- A change you make while cmux is saving, such as an edited draft or a renamed tab, is saved too. If the group keeps changing, it stays open. What a terminal prints in that moment is not saved.
- If an agent is working, a command is running or a file has unsaved edits, cmux lists what would stop and asks first.
- An agent other than Claude counts as working from when it starts or resumes until its first turn, so cmux asks about it even if it is waiting at its prompt. A new Claude session counts as working until its first message; a resumed one does not.
- If the group is all that is in its window, the window closes too. The last window stays open with a new workspace. So does a window whose own Dock has tabs.
- The closed workspaces do not appear in Recently Closed. The saved copy is the way back.

### Ungrouping or deleting a saved group

**Ungroup Workspaces** keeps the saved copy as it was last saved, and the copy no longer changes.

**Delete Group** closes the workspaces and deletes the saved copy too. It always asks first for a saved group, and Return does not press Delete in that dialog. The workspaces go to Recently Closed, but deleting the copy can't be undone. If the copy can't be deleted, cmux says so and the group stays in the list of saved groups.

To delete only the copy, select the group in the list of saved groups and click **Delete…**. If the group is open, it stays open and is no longer saved.

### Opening a saved group

Choose **File > Open Saved Workspace Group…**, or use the command palette. The command also has a shortcut you can assign in Settings; it has no default key. Pick one or more groups, then **New Window** or **Current Window**. In the CLI, use `cmux workspace-group open`.

The list shows when each group was closed, such as "Closed yesterday at 8:45 PM", or "Open" for a group that is open now. Closed groups come first. Choosing an open group switches to it, whichever button you use. Click the triangle beside a group, or select the group and press the right arrow key, to list its workspaces and how many tabs each one has. The left arrow key hides them again. Tabs in a workspace's Dock are not counted. The list includes the group's anchor workspace, which the sidebar shows only as the group header. You open or delete whole groups, so the workspaces in the list can't be selected.

The group comes back with its name, color, icon, workspaces, splits and tabs, and the workspace that was selected in it is selected again. The group stays saved, and the copy follows it from then on.

- **Some workspaces did not open.** cmux names them. They stay saved, and opening the group again tries only those.
- **The group is already open.** Opening it again selects it and tries the workspaces that did not open before. Nothing is added twice, and workspaces you closed do not come back. If the group is open but empty, its last workspace comes back.
- **Workspaces of the group are open on their own**, for example after Ungroup. Opening the group selects one of them and the group stays saved. Close those workspaces first, then open the group.
- **A saved group can't be read.** The list still shows it. It stays on disk until you delete it.
- **The window already has a group with the same idempotency key.** Both groups are open, but the reopened one loses its key, so the key still names one group. The same happens to the later of two groups that open together.
- An empty group comes back pinned even if it was not, because the app does not keep an unpinned empty group when it restarts.

### Agents

Agents that were running come back asleep. Each one resumes its own conversation when you first view its tab, so opening a large group does not start every agent at once. The tab you land on is being viewed, so its agent resumes right away. Agents in tabs you have not viewed also stay asleep after you quit and reopen the app.

- An agent you had already exited comes back as a shell. You can resume it by hand.
- With **Resume Agent Sessions on Reopen** turned off in Settings, every agent comes back that way.
- An agent whose launch command cannot be reproduced comes back as a shell. So does a tab whose Claude session is also shown by another tab in the same workspace.
- A Claude session that Claude's background daemon still runs reattaches, even if it was asleep when you closed the group.
- A terminal that was attached to a tmux session reattaches when the group opens, unless Claude's daemon runs its session.

### What does not come back

These workspaces can't be saved. Save Group names them after it saved the rest. Closing the group ends them, so cmux names them and asks first:

- SSH workspaces, Cloud workspaces and mirrored remote tmux sessions.
- The `Sign in to <host>` workspace that a remote tmux reconnect opens.
- Workspaces that hold a phone pairing, account sign-in or VPN setup tab.

If you close the window instead, SSH and Cloud workspaces go to Recently Closed. The others in this list are not kept.

These close without a warning. Quitting and reopening the app loses them too:

- Private browser tabs, Cloud file previews and browser extension tabs.
- Images pasted into a text box draft that was not sent.
- A single tab that cannot be restored. The rest of its workspace still opens.

A command that was running is not started again, and its scrollback is not kept. A shell at its prompt keeps its scrollback.

### Where saved groups are stored

Each saved group is one file, `~/Library/Application Support/cmux/saved-workspace-groups-<bundle-id>/<group-id>.json`. Only your user account can read it, because scrollback can contain anything a terminal printed. Reinstalling the app does not remove these files.

## Groups from a paired Mac

After you pair with another Mac in **File > Connect to Remote dmux Host**, that window lists the other Mac's workspaces and groups. **Open Group** opens a whole group on this Mac, with every workspace that has a terminal, and its tabs and splits. From then on the group here follows the group there. Below, the *host* is the Mac where the work runs, for example "Studio".

Both Macs need a version of dmux with followed groups. Update the host first. While it quits, a host with an older version looks as if its workspaces were closed one by one, so their views here can close. They open again after the host has restarted, but a group whose views all closed is gone, and you have to use Open Group again.

Open Group selects a group that is already open, and opens again what you closed in it. If the group isn't open but has a saved copy, it opens that copy.

### What follows the host

While the host is connected, these changes come over by themselves. After a reconnect or a restart, whatever changed in the meantime follows.

| On the host | Here |
| --- | --- |
| A workspace is made in the group or joins it | It opens in the group, in the background |
| A workspace leaves the group | It leaves the group and stays open |
| A workspace closes | Its view closes. Tabs of this Mac that you added to it stay |
| The name, the icon, the order or the header changes | The same changes here |
| The group is ungrouped | The group stays as an ordinary one |
| The group is deleted | Its views close |

Whether the group is collapsed or pinned is up to each Mac. A name, icon or order that you change here stays until the host changes the same thing. With **Keep Sorted by Name** on, the host's order is ignored.

A terminal keeps its size on the host while it is only open here. When you click it or type into it, it gets the size of its pane here, and so do the panes beside it on screen. When someone goes on with it at the host, it gets its size there again. A choice in the size panel here counts as use too. If the host's user chose a size rule for a terminal, it stays, except for **Fit Everyone**: that is also the default, so dmux can't tell that somebody chose it, and changes it to **Follow Latest** when you first use the terminal here.

Nothing you do to the group here closes anything on the host, except closing a single tab or split. A workspace that you close here stays closed until you open it again with Open Group, or with **Open** beside the workspace itself. There is one exception: if the host had taken it out of the group before you closed it, it opens again when the host adds it to the group again. One that you move out of the group stays out until you use Open Group.

You can also drag local workspaces into the group. They stay local, and they keep their places. A local workspace with a tab that you dragged over from the host stays local too. It doesn't stand for the host's workspace, so Open and Open Group still open that one in full.

**Ungroup Workspaces** keeps the workspaces open and ends the following. Removing the pairing closes the remote workspaces and leaves an ordinary group with the local ones.

### New workspaces in a followed group

The group's `+`, **New Workspace in Group**, and `⌘N` or **New Workspace** while a workspace of the group is selected make the workspace on the host, in the same group. The host puts it where its own `+` would, in the directory that its own group uses. Then it opens here and is selected, unless you selected something else in the meantime. Holding `⌘N` down makes only one.

If the host isn't connected or refuses, a message says why, and no workspace is made on either Mac. If the answer gets lost, the message says that it isn't clear whether the workspace was made. If it was, it appears here by itself once the host is connected again. Check that before you try again.

A double-click below the last row of the sidebar is outside every group. If a workspace of the host is selected, it makes the new workspace on the host too, but in no group. If the answer gets lost, such a workspace doesn't appear here by itself. Once the host is connected again, look for it in the list under **File > Connect to Remote dmux Host** before you try again.

**New Local Workspace**, new browser and Cloud workspaces, and a New Workspace action that you configured to do something else stay on this Mac. In a group that no longer exists on the host, `+` makes a local workspace.

`cmux workspace create --group <group-id>` and `cmux workspace-group new-workspace <group-id>` make the workspace on the host too, and print the ID that it has on this Mac:

- The host takes only a name (`--name`) from this Mac, and `--focus` decides what is selected here. Every other option, such as `--command`, `--cwd`, `--env` or a placement, is refused, and the error names it. Nothing is made then.
- The command waits up to 30 seconds for the host and for the workspace to open here. After that, or if the answer gets lost, it exits with an error (`timeout` or `unknown_result`), but the workspace may have been made and can appear later. Look for it before you run the command again.

### Saving and deleting a followed group

A followed group can be saved like any other, and its copy remembers what it follows. Closing it into the copy, closing its window and quitting close only the views. When you open it again, its workspaces wait until the host is connected. Then everything that changed there in the meantime follows. What you had closed here before stays closed.

- If you choose Close and Save Group while workspaces are still being opened from the host, the app finishes that first. So does opening a saved copy.
- If this Mac is no longer paired with the host, the tabs say so. Pair with the same Mac again, and the group follows it again.
- Only one open group follows a group of the host. If you open a saved copy while another group follows it, the copy opens as an ordinary group. While it is open, automatic saves store it that way, so it doesn't follow the next time either.
- If a saved copy can't be read, Open Group makes a new group and leaves the copy as it is.
- A session file that you open with `cmux restore-session --from <path>` gives ordinary groups. A file can't make this Mac follow another one.
- An older version of the app opens the copy as an ordinary group. A copy that an older version wrote gives an ordinary group too.

**Delete Group** closes the views and deletes the saved copy. The question names the Macs where the remote workspaces keep running.

## CLI

All group operations are scriptable via `cmux workspace-group <subcommand>`. The hyphenated form ships first; once the broader `cmux workspace <noun>` namespace lands, `cmux workspace group ...` will be the canonical form with the hyphenated form kept as an alias forever.

### Subcommands

```bash
cmux workspace-group list [--json]
cmux workspace-group create --name "manaflow" [--cwd ~/projects/manaflow] [--from <id>,<id>] [--idempotency-key <key>]
cmux workspace-group ungroup <group-id> [--remove-generated-anchor]
cmux workspace-group delete <group-id>                         # dissolve; keep workspaces
cmux workspace-group delete <group-id> --close-workspaces      # explicitly destructive
cmux workspace-group delete <group-id> --close-workspaces --force  # also for a saved group; deletes its copy
cmux workspace-group rename <group-id> --name "new name"
cmux workspace-group collapse <group-id>
cmux workspace-group expand <group-id>
cmux workspace-group pin <group-id>
cmux workspace-group unpin <group-id>
cmux workspace-group add --group <group-id> --workspace <workspace-id>
cmux workspace-group remove --workspace <workspace-id>
cmux workspace-group set-anchor --group <group-id> --workspace <workspace-id>
cmux workspace-group new-workspace <group-id> [--placement afterCurrent|top|end]
cmux workspace-group save <group-id>                           # save; keep it open
cmux workspace-group close <group-id> [--force]                # save, then close
cmux workspace-group saved [--json]
cmux workspace-group open <saved-group> [--current-window] [--focus|--no-focus]
cmux workspace-group delete-saved <saved-group>
```

`create` returns a group handle (`workspace_group:N` by default). Omitting `--from` creates an anchor-only group; existing workspaces are never inferred from selection or caller context. Pass `--json` for the full structured payload.

Use a stable `--idempotency-key` (or `--external-id`) when more than one controller can reconcile the same logical group. The key is atomic within the target window and is persisted with the group. `--remove-generated-anchor` is an explicit cleanup path for an anchor-only group whose current anchor still has cmux-generated provenance; it refuses groups with child workspaces or user-selected anchors.

`delete` dissolves the group and keeps its workspaces by default. Pass `--close-workspaces` only when you intend to close every member workspace and terminate its processes. The response reports whether the group was dissolved or its workspaces were closed, including the affected count.

For a saved group, `delete` without `--close-workspaces` keeps the saved copy. With `--close-workspaces` it closes nothing and exits with an error, unless you add `--force`. Then it closes the workspaces and deletes the saved copy too. If the copy can't be deleted after that, the command does not report it. The app shows a message if one of its windows can, and the group stays in the list of saved groups.

`save` saves the group and closes nothing. It prints how many workspaces the saved copy has, including earlier ones that stay in it, and names the open workspaces that can't be saved. If the group is open but empty, the copy keeps the workspaces it has. After that, the copy follows the group.

`close` saves the group and closes it. It never shows a dialog. If work would stop or a workspace can't be saved, it lists each one, closes nothing and exits with an error. `--force` closes the group anyway.

You can run `close` in a terminal of the group itself. The command does not count as work in its own tab, unless that tab has a tracked agent. An agent that closes its own group is in the middle of a task, so its tab is listed like any other. This also works in a Dock terminal. The exception applies only when the command's own TTY belongs to the tab that `CMUX_SURFACE_ID` names, so inside tmux, screen or Zellij, in a background job, or without a terminal, `close` lists that tab as usual. The terminal closes with the group, so you do not see the command's result. `cmux workspace-group saved` shows it.

`saved` lists the saved groups with their IDs, newest first. A group that is open shows "Open" in place of the date. `<saved-group>` is one of those IDs, or the group's whole name in any case. If two saved groups share the name, the command lists their IDs and changes nothing. A group that can't be read can still be deleted by its ID.

`open` uses a new window. `--current-window` uses the window that the command runs in, and `--window <id>` uses that window. It switches to the group when you run it yourself and stays in the background when an agent or script runs it; `--focus` and `--no-focus` override that. It exits with an error if the group did not open. `delete-saved` deletes the saved copy without asking. Workspaces that are open stay open.

`cmux close-window` saves the saved groups in the window. Without `--force` it also refuses a window with a saved group that has workspaces that can't be saved.

`save`, `close`, `saved`, `open` and `delete-saved` are refused when they come from a remote host over SSH.

If `save`, `close`, `open` or `delete-saved` times out, the app may still finish the work. Run `cmux workspace-group saved` to check.

The socket methods are:

- `workspace.group.save` (`group_id`, `window_id`)
- `workspace.group.close` (`group_id`, `force`, `caller_surface_id`, `caller_tty`, `window_id`, `workspace_id`)
- `workspace.group.saved`
- `workspace.group.open_saved` (`saved_group`, `current_window`, `focus`, `window_id`, `workspace_id`)
- `workspace.group.delete_saved` (`saved_group`)
- `workspace.group.delete` (`group_id`, `close_workspaces`, `force`)

`window_id` names the window: `save` and `close` look for the group only there, and `open_saved` opens the group there. A group that is already open stays in its own window. A window that is not open is a `not_found` error. `workspace_id` names the caller's workspace. With `current_window`, `open_saved` uses the window of that workspace. `caller_surface_id` is the terminal that a `close` request comes from, and its own command does not count as work. `caller_tty` is the TTY that the client runs in, such as `ttys003`. When it is given, the exception applies only if that TTY belongs to that terminal and no other. The CLI sends both. `caller_surface_id` does not choose a window, and an ID that matches no tab changes nothing.

The `save` result has `saved_workspace_count`, the number of workspaces in the copy, and `unsaved_workspaces`, the titles of the open workspaces that can't be saved. In the `saved` result, `open` says whether a group with that ID is open in any window. That can also be an older version that its copy does not follow.

In the `open_saved` result, `opened` says whether the group is open. `still_saved` is always true, because opening a group never removes its copy. `missing_workspaces` names the workspaces that did not open. `open_outside_group` is true when the group did not open because its workspaces are already open without it.

`workspace.group.delete` with `close_workspaces` answers `confirmation_required` for a saved group unless `force` is `true`. Scripts use this method. The iPhone app deletes groups with `workspace.group.action`, which follows the same rule but is available only on the iPhone's connection, not on the socket. `window.close` without `force` lists workspaces that can't be saved with their saved group in `workspace_ids`, beside those with a running process.

An error's `message` never names a group, workspace, tab or file. Those are in `data`: `busy` and `unsavable` for `needs_confirmation`, `ids` for `ambiguous_name` and `reason` for `storage_error`.

### Examples

Save a group and keep working in it:

```bash
cmux workspace-group save workspace_group:1
```

Put a group away and bring it back in this window:

```bash
cmux workspace-group close workspace_group:1
cmux workspace-group open Tribe --current-window
```

Group two explicitly chosen workspaces under a name:

```bash
cmux workspace-group create --name manaflow --from workspace:1,workspace:2
```

Spin up a new workspace inside an existing group (e.g. wired to a worktree script):

```bash
cmux workspace-group new-workspace workspace_group:1
```

List groups in the focused window:

```bash
cmux workspace-group list
```

## Configuration

Per-group configuration is keyed by the anchor's working directory in `~/.config/cmux/cmux.json` (this surface lands in a follow-up; the file location is reserved). The intent:

```jsonc
{
  "workspaceGroups": {
    // Global default for Cmd-N inside a group, the group header + button, and
    // configured group actions. Per-cwd entries below can override it.
    //   "afterCurrent" (default) - after the active in-group workspace; falls
    //                              back to top when there is no member reference
    //   "top"                    - second slot, right after the anchor
    //   "end"                    - after the trailing member
    "newWorkspacePlacement": "afterCurrent",
    "byCwd": {
      "/Users/you/manaflow/cmux": {
        "color": "#7A4FD8",
        "icon": "ladybug.fill",
        "newWorkspacePlacement": "top",
        "contextMenu": [
          // Entries reference actions defined elsewhere in cmux.json (in the
          // global `actions` block) or built-in actions like "newWorkspace".
          { "action": "newWorktreeAction", "title": "New Worktree" },
          { "action": "newWorkspace" }
        ]
      },
      "~/projects/*": {
        "icon": "leaf.fill",
        "newWorkspacePlacement": "end"
      }
    }
  }
}
```

Matching: keys containing `*` or `?` are globs; otherwise they are path prefixes. Longest match wins.

Resolution order for group new-workspace placement:
1. Explicit `--placement afterCurrent|top|end` on `cmux workspace-group new-workspace`, or `"placement"` in the v2 `workspace.group.new_workspace` params.
2. The per-cwd entry above.
3. Global default via Settings > App > Group New Workspace Placement or `workspaceGroups.newWorkspacePlacement` in `cmux.json` (defaults to `afterCurrent`).

In a group that follows another Mac, that Mac decides where a new workspace goes. See [New workspaces in a followed group](#new-workspaces-in-a-followed-group).

`Cmd-N` inside a group uses the active group workspace as the placement reference. The group header `+` button and CLI path use the anchor as the reference, so `afterCurrent` behaves like `top` there.

## iMessage mode (planned)

When the sidebar is in iMessage mode (latest unread floats to top), the intended behavior for groups is two boolean knobs:

- `sortInsideGroups` (default `true`): workspaces inside each group sort by latest unread; group section position is unchanged.
- `floatGroups` (default `false`): the whole group section reorders by its most-recent unread member.

Neither knob is wired up yet. The current build keeps the sidebar's existing iMessage-mode behavior unchanged regardless of groups, except that a group with **Keep Sorted by Name** on moves up without reordering its workspaces. A follow-up will add the `sidebar.imessageMode.*` keys to `cmux.json`, the schema, and the Settings UI; this section is documented here so the eventual JSON shape is decided up front.

## Persistence

Groups (name, anchor, pin state, collapse state, color, icon, external identity, anchor provenance, whether **Keep Sorted by Name** is on, and which group of a paired Mac it follows) round-trip through `~/Library/Application Support/cmux/session-<bundle-id>.json` alongside workspaces. Membership lives on `Workspace.groupId`. Writes are atomic via the existing `SessionPersistenceStore` rename-into-place pattern.

A group that keeps itself sorted comes back in the order it was saved in and is sorted again at the next change that calls for it. A saved group keeps the option too, and is sorted when you open it.
