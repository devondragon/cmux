# Open a whole workspace group from another Mac (DMX-19)

GitHub issue: #39. This is step 4 of #19. It builds on pairing, which is in
`2026-12-27-pair-macs-design.md`.

## Why

Devon works in groups of workspaces. After pairing, a laptop can open a host's
workspaces, but only one at a time and without their group. One click should
bring over the whole group, and it should stay the same group while work moves
between the two Macs.

"Host" is the Mac whose workspaces are used. "Laptop" is the Mac connecting to
it. A "followed group" is a group on the laptop that was opened from a host.

## Goals

- Open a host's group with one click, with every workspace, terminal tab and
  split in place, in the host's order.
- Keep the laptop's group in step with the host while it is open.
- Make a new workspace in a followed group on the host, in the same group.
- Never open the same workspace twice.
- Bring the group back and reconnect it after either Mac restarts, and after it
  was saved and closed.

## Non-goals

- Sending group changes from the laptop to the host: its name, order or
  members. Adding a workspace is the one exception.
- Opening a whole window, or tabs that aren't terminals.
- Indicators for remote workspaces and groups. That is DMX-18.
- Groups for My Devices or Cloud machines.

## What would make this a failure

- Something the user does to the group on the laptop closes or stops work on
  the host, apart from closing a tab or a split pane, which already does.
- A workspace that the user closed on the laptop comes back by itself.
- A host that is restarting, or a dropped connection, empties the laptop's
  group.
- The laptop makes terminals or workspaces on the host that nobody asked for.
- `+` in a followed group gives a shell on the laptop without saying so.
- A new workspace takes the focus while the user is typing.

## What Devon decided

- The laptop's group follows the host. New workspaces, names and order come
  over by themselves, and what was closed on the laptop stays closed.
- `+` and New Workspace in a followed group make the workspace on the host, in
  the same group. If the host is away, they say so and make nothing.
- A local workspace can still be dragged into a followed group, and stays local.
- Closing the group on the laptop closes only the views.
- A followed group can be saved like any other. When it is opened again, it
  reconnects and follows the host again.
- Approach 1 below.

## Approaches considered

1. **A follower on the laptop, for paired Macs only. Chosen.** The host already
   sends its groups, and which workspaces are in them. A new part of the laptop
   compares that with the local group and applies the difference. Nearly all of
   it is code of the fork, and the host needs one new parameter. It works in
   one direction.
2. **In the shared mirroring code.** My Devices would get groups too, but it is
   off in dmux, and the larger changes to upstream files would conflict with
   fixes taken from there.
3. **Two-way sync.** The group would behave the same on both Macs. It needs
   several new requests that a paired Mac may send, handling of conflicting
   changes, and by far the most work.

A name change on the laptop could later be sent to the host without redoing
approach 1.

## Behavior

### Opening

```
Connect to Remote dmux Host

  Studio          studio.local         connected
      api server          3 terminals          [Open]
      Website             3 workspaces         [Open Group]
          Website         1 terminal           [Open]
          docs            2 terminals          [Open]
          blog            1 terminal           [Open]
```

- "Open Group" makes a group in the window where a single workspace would open,
  with the host's name and icon for it. The host's header workspace is the
  header here too.
- Workspaces open one after another, and the window shows progress. The group's
  header workspace is selected when it is there. If the user has selected
  something else in the meantime, the selection stays (my call).
- If a workspace can't be opened, the others still open, and the Connect window
  stays and names the ones that failed. If none opens, no group is made.
- A workspace without a terminal is left out, because opening it would make a
  terminal on the host (my call). It joins when it gets one.
- A workspace of the group that is already open on the laptop is used as it is.
  It moves into the new group, unless the user put it in another group or it is
  in another window. Then it stays where it is and is not opened again (my
  call).
- "Open Group" for a group that is already open selects it, and opens again the
  workspaces that were closed on the laptop.
- "Open" for a single workspace that is already open selects it instead of
  making a second copy. If its group is followed, a workspace that was closed on
  the laptop goes back into that group.

### Following the host

While the host is connected, the laptop applies these changes. After it
reconnects it applies whatever changed in the meantime.

| On the host | On the laptop |
| --- | --- |
| A workspace is made in the group or joins it | It opens in the group, in the background |
| A workspace leaves the group but stays open | It leaves the group and stays open |
| A workspace closes | Its view closes |
| The group gets a new name or icon | So does the laptop's group |
| The order in the group changes | The remote workspaces take the host's order |
| Another workspace becomes the header | It becomes the header, if it is open here |
| The group is ungrouped | The laptop's group stays as an ordinary group |
| The group is deleted | Its workspaces close, so the views close |
| The group is collapsed or pinned | Nothing. Each Mac has its own |

- A new workspace never changes the selection or the focus.
- When a workspace closes on the host, tabs that the user added to its view on
  the laptop stay, and so does the workspace that holds them (my call). If the
  view was the last thing in its window, the window closes, as it does when a
  pairing is removed.
- When the header workspace leaves the group on either Mac, the next workspace
  becomes the header first. Otherwise the group would be ungrouped.
- A followed group with no workspaces left goes away, like any other group, and
  is then not followed any more (my call). Open Group brings it back.
- Closing a workspace's view on the laptop is remembered with the group, also
  over a restart, until the user opens it again. Moving a remote workspace out
  of the group on the laptop is remembered the same way: it isn't put back.
- A name, icon or order that the user changed on the laptop stays until the
  host changes the same thing. Then the host's version applies.
- Workspaces that the user added to the group on the laptop keep their places
  among the others. With Keep Sorted by Name on, the laptop's sorting applies
  and the host's order is ignored (my call).
- If opening a new workspace fails, dmux logs it and tries again at the next
  change from the host or the next connection. It shows no dialog (my call).

### Never acting on an incomplete list

- The laptop applies changes only from a list that the host sent on the current
  connection, with both its workspaces and its groups. The two arrive
  separately, so a workspace whose group isn't known yet changes nothing.
- A host does not accept connections from paired Macs until it has restored its
  windows. Otherwise it would send an empty list right after starting.
- If the group is missing from the host's list, only workspaces that are also
  missing from it close. If the group appears again under the same ID, the
  laptop follows it again.
- A host can come back without its old session, for example when it was started
  by opening a folder. If the first list after a connection has neither the
  group nor any of its workspaces, nothing closes (my call). The views keep
  their last output, and the user can close them.
- A workspace that disappeared on the host and comes back under the same ID
  opens again, because the user didn't close it here.

### New workspaces

- The group's `+`, New Workspace in Group, and New Workspace while a workspace
  of the group is active all make the workspace on the host. So do the CLI and
  socket commands that make a workspace in a group. They share one path.
- Today New Workspace never starts anything on another Mac because of the
  selection. This changes that for followed groups only. New Local Workspace
  still makes a local one there. A double-click below the last sidebar row did
  so before and still does: it makes a workspace on the host of the selected
  view, outside the group.
- The CLI and socket wait for the host and answer with the laptop's ID for the
  new workspace. They refuse options that the host doesn't take from a paired
  Mac, such as a command or a directory, and name them (my call). Ignoring them
  would break scripts without a sign, and sending them would allow a paired Mac
  more requests.
- The host puts it where its own `+` would, in the working directory that its
  own group would use. Its handler puts it at the top and uses the selected
  workspace's directory today. That changes for paired Macs only, not for
  iPhones. The laptop opens it once, selects it if the command would
  have, and gives it the focus.
- If the host is away or refuses, a message says why, and no workspace is made
  on either Mac.
- A New Workspace action that the user configured to run something else, and
  new browser or Cloud workspaces, stay local as they are today (my call).
- In a group that the host has ungrouped or deleted, `+` makes a local
  workspace, as in any other group.

### Ending

- Closing a workspace, the window or dmux on the laptop, and Delete Group there,
  close only views. Delete Group's question says that the work continues on the
  host.
- Ungroup on the laptop keeps the workspaces and stops following.
- Moving a workspace to another window takes it out of its group, as today. It
  stays open, and it isn't put back.
- Disconnect keeps the group and its last output. Following continues after
  Connect.
- Removing the pairing on the laptop closes the remote workspaces of the group,
  as it does today. Local ones stay, and the group is then an ordinary group.
- When the host removes the laptop, the group stays and its tabs say that this
  Mac is no longer paired. After pairing again, it is followed again.

### Restarting

- The laptop saves with the group which host and which group it follows, the
  last name, icon and order it got from the host, and which workspaces were
  closed or moved out here. It comes back with the session, including Reopen for
  a window in Recently Closed.
- After a restart, the group and its workspaces appear at once with
  placeholders, as single remote workspaces do. They fill in when the host is
  connected.

### Saving

Workspaces of a paired Mac can already be saved with a group, and they reconnect
when it is opened. A saved copy of a followed group also keeps what the laptop
stores about following (see "Restarting").

- Save Group, Close and Save Group, automatic saves and the saves on window
  close and quit work as for any group. Nothing closes on the host.
- Closing the group to save it doesn't count as closing its workspaces on the
  laptop. They all come back.
- When a saved group is opened, its workspaces show placeholders until the host
  is connected. Then the group takes over what changed on the host in the
  meantime, as after a restart. A workspace that closed there goes away, and a
  new one opens.
- If the pairing is gone, the tabs say so, and the group follows again after
  pairing with the same Mac.
- Only one group on the laptop follows a given host group. Open Group opens the
  saved copy if there is one that is closed, and opens again what was closed on
  the laptop (my call). If another group already follows the host's group, a
  saved copy that is opened stays an ordinary group (my call).
- A copy that an older dmux wrote, or one that it opens, has no record of
  following and gives an ordinary group.

## Security

- The host's allowlist for paired Macs gets one more parameter: the group for
  `workspace.create`. The group must exist, or the host makes nothing. A paired
  Mac can already run any command in a terminal, so this gives it nothing new,
  but the threat model lists it.
- Everything the laptop learns about groups is already sent. No other request
  or event is added.
- Names and icons from the host are treated as untrusted. Names use the existing
  cleaning. An icon that isn't a known symbol gives the default icon.
- The number of workspaces that one group can open is limited to what a window
  can hold (my call). The rest is named in the message.

## Constraints

- Fork code goes in its own files. Changes in upstream files are small and
  marked `// Fork:`.
- Swift 6.0, macOS 14, and strings in the 9 languages of the Mac app.
- Following does its work only when a host's list changed. It must cost nothing
  when no group is followed.

## Testing

Automated, with a real host and laptop in one process as in
`RemoteMacHostsTests`:

- Open a group: order, header, splits, a failure in the middle, a workspace
  without a terminal, some workspaces open already.
- Each row of the table above, and closing on the laptop followed by each of
  them.
- A reconnect with changes in between. A list with workspaces but no groups yet.
  A host that starts with its windows not restored, and one that comes back
  without its session.
- A restart of the laptop with a followed group, and with a workspace that was
  closed here.
- `+`: once on both Macs, the host away, the group gone, an unknown group.
- Nothing on the host closes when the laptop closes a workspace, the group or
  the window.
- The allowlist with the new parameter.
- Save, close and reopen: the host unchanged, changed in between, away, and
  unpaired. A saved copy together with Open Group.

By hand on two Macs:

- Open a group of about 20 workspaces. Watch how long it takes and whether
  typing stays fast.
- Work on both sides for a while: add, rename, reorder and close.
- Restart each Mac's dmux with the group open.
- Close and Save Group, change the group on the host, and open it again.
- Pair once more, because pairing changed after its last test on two Macs.

## Done when

- [ ] A group opens on the laptop with every workspace that has a terminal, and
      its tabs and splits, in place.
- [ ] Opening it again makes no duplicates.
- [ ] The changes in the table reach the laptop by themselves.
- [ ] `+` makes a workspace on the host, in the group, and it shows on both Macs.
- [ ] Closing a workspace, the group or the window on the laptop leaves the
      host's work running.
- [ ] After a restart of either dmux, the group comes back and is followed.
- [ ] After Close and Save Group, the group opens again and is followed.

## Left to the builder

- Where the record of a followed group is stored, as long as an older dmux can
  still read the session and the saved groups.
- How local workspaces keep their places when the host's order changes, as long
  as they don't jump to the start or the end.
- The wording of messages, following the existing ones in the Connect window.
- Whether terminals of workspaces that aren't visible connect at once or when
  they are first shown. Decide it after measuring a group of 20.
