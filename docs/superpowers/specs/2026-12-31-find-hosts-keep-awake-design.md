# Finding hosts and keeping a host awake (DMX-11, last step)

Status: approved on December 31, 2026. GitHub #19.

## Why

Pairing with another Mac means typing its address. And a host that goes to sleep
can't be reached. These are the two parts of DMX-11 that are still missing.

## Goals

- The laptop lists the Macs it can pair with. The user picks one and types only
  the code.
- A host on power can stay reachable without changing the Mac's energy settings.

## Non-goals

- Waking a host that is asleep.
- Finding a host with a custom port over Tailscale. Its address can be typed.
- A central service for finding Macs.

## What would make this a failure

- Everyone on a café or office network can see that a Mac accepts dmux
  connections, although nobody is pairing.
- dmux contacts other people's Macs on a shared Tailscale network.
- A problem with the search stops a host from listening, or stops the user from
  typing an address.
- A laptop's battery runs down because of the new setting.

## Finding hosts

**Pair with Another Mac…** lists the Macs it finds, and "Other address" with a
text field. The code goes below.

On the local network:

- A host announces itself with Bonjour (`_dmux-pair._tcp`) **only while it shows
  a code that still works**. The announcement holds the Mac's name, its `.local`
  name and the port.
- macOS may ask once on each Mac for access to the local network. If the user
  says no, Tailscale and typed addresses still work, and the form says where to
  allow it.

Over Tailscale:

- dmux asks the Tailscale app on this Mac for the list of devices. It checks the
  ones that are online, run macOS and belong to the same Tailscale login, on
  port 47611. Devices of other people and devices with tags are never contacted.
- Such a host is listed even if it shows no code yet.

In both cases:

- The laptop connects, lets TLS prove the host's key, and closes the connection
  without sending a message. Hosts with dmux 1.0 answer this too. It uses a new key
  each time, so a stranger's device can't recognize the laptop.
- This Mac isn't listed. Neither is a host that is paired already, unless the
  host no longer has the pairing.
- A host found both ways is listed once, with its Tailscale address, because that
  works from anywhere, and its name there, because others can't change that one.
- A Mac stays in the list until the form closes, so the rows don't jump.
- Until the user chooses something or begins to type, the form selects a Mac that
  shows a code, or else the first one.
- The search runs only while the form is open, and only if policy allows
  connecting to other Macs.

An announcement makes the search look only on the local network, never at
Tailscale's addresses.
What is found is a hint and grants nothing. Anyone on the network can announce a
Mac with any name. Pairing still needs the code, and the laptop saves a host only
if the host proves that it knows the code too.

## Keeping the host awake

Settings > Remote Macs gets **Keep this Mac awake for remote connections**. It is
off by default and saved.

- It works only while dmux is listening for paired Macs and the Mac is on power.
  It doesn't matter whether a Mac is connected.
- The display can still sleep. Closing the lid still puts the Mac to sleep unless
  an external display is connected, and the setting says so.
- It is separate from **Keep Mac Awake** in the menu bar. Neither turns the other
  off.
- Only dmux's own windows can change it, like the other settings on that page.

## Approaches considered

| Approach | Trade-off |
| --- | --- |
| **Announce only while a code is shown** (chosen) | A host is invisible the rest of the time. It appears a moment after the code does. |
| Announce whenever connections are allowed | It appears sooner, but everyone on the network can see it all the time. The code is needed anyway. |
| Announce through the existing listener | Less code, but if macOS refuses the announcement, the listener can fail too. The announcement is separate instead. |
| Turn on the menu bar's Keep Mac Awake | One switch, but that one isn't saved, works on battery, and would be turned off by either owner. |

## Testing

Automated: the announcement begins and ends with the code, the listener and the
setting; the choice of Tailscale devices; merging, filtering and selection; the
power rule; and that nothing is searched while the form is closed.

By hand on two Macs:

- Pair over the local network and over Tailscale by picking the host.
- Connect from another network, type, open a group, and change networks.
- Use the usual shortcuts in remote workspaces.
- Leave the host idle past its sleep time with the setting on, and with it off.
