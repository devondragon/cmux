# Pairing with another Mac (DMX-11, step 2)

GitHub issue: #19. It stays open after this step.

## Why

Devon wants to sit at a laptop and work in the live dmux workspaces on another
Mac, over the local network or Tailscale, without a cmux account and without
cmux's servers. Step 1 proved that typing through a mirrored terminal feels
local. It used one fixed key in a file and exists only in debug builds.

This step makes the connection safe to ship. A paired Mac can type into a
terminal, so it can run any command as the host's user. The design decides who
gets that access, how they prove it, and how it ends.

"Host" is the Mac whose workspaces are used. "Laptop" is the Mac connecting to
it.

## Goals

- Pair two Macs once with a code shown on the host, then connect without a
  prompt.
- Encrypt the connection, with each Mac proving its own key.
- Refuse an unpaired or removed Mac before it can send any request.
- Limit a paired Mac to the requests that mirroring uses.
- End a removed Mac's live connection immediately.
- Work over the local network and Tailscale, signed out, with no request to
  cmux's servers.
- Delete the prototype.

## Non-goals

- Finding hosts automatically. That is step 3. Here the address is typed.
- Opening a whole workspace group at once. That is step 4.
- The setting that keeps the host awake, which is a later step.
- Connecting over the open internet without Tailscale or another VPN.
- Protecting a host from the Mac it paired with. Terminal access is full
  access to the host user's account.
- Protecting either Mac from other software already running as the same user.
  An agent in a terminal can already edit any file the user can, including the
  list of pairings or `~/.ssh/authorized_keys`.
- Pairing with iPhones, or changes to the account-based Devices feature, which
  is off in dmux.

## What would make this a failure

- A Mac that is not paired reads or controls anything.
- A removed Mac keeps a working connection, or can reconnect.
- Someone on the network pairs without having seen the code.
- A request added to the host later becomes available to paired Macs without
  anyone deciding that it should.
- dmux's CLI, automation socket or configuration files offer a way to turn on
  access or add a pairing.
- dmux asks for keychain permission after every rebuild.

## What Devon decided

From the ticket:

- Both Macs run dmux. They exchange keys once, using a one-time code.
- Each Mac keeps its own private key and the other Mac's public key.
- Either Mac can remove a pairing. Removing it on the host ends any live
  connection.
- "Allow connections from my other Macs" is off by default.
- Terminals resize to the Mac in use, and the link reconnects by itself. A Mac
  is in use for a terminal once its user focuses it there or types into it. A
  terminal that is only open there keeps its size.

On December 27, 2026:

- Approach A below, a long code.
- Access is one-way. Pairing lets the laptop control the host, not the reverse.
- A paired Mac can use only what mirroring needs. Everything else is refused.
- The host accepts only local network and Tailscale addresses, and only while
  the setting is on.
- Agents and scripts on the laptop may use the host's terminals while it is
  connected.
- This ships in normal builds, off by default.

## Approaches considered

All three use TLS 1.3 with a key pair on each Mac. They differ in how the two
Macs learn each other's public key.

Approach A, a long code, is the chosen one. The host shows 16 characters for 10
minutes, and the user types or pastes them on the laptop. The code is too long
to guess, even for someone who posed as the host and kept the laptop's
message, so standard cryptography is enough. The cost is typing 16 characters once per pair.

In approach B, the user compares digits. Both Macs show the same 6 digits and
the user confirms on each. Nothing is typed, but both screens must be in view,
and confirming without comparing defeats the check.

Approach C is a short code. The user types 6 digits. That is safe only with a
password-authenticated key exchange, which CryptoKit does not have. It would
add a dependency or hand-written cryptography.

## Behavior

Items marked "(my call)" were not discussed with Devon.

### On the host

Settings gets a new "Remote Macs" page under Remote & Devices (my call). The
existing Devices page is tied to a cmux account and stays as it is.

```
Remote Macs

  Allow connections from my other Macs            [ on ]
  Paired Macs can use your terminals, so they can run any command on this Mac.
  Address                    studio             Tailscale (recommended)
                             100.101.102.103    Tailscale
                             studio.local       Same network only

  Macs that can connect to this one
    Devon's MacBook Air    connected now             [Remove...]
    [Pair a Mac...]

  Macs this one can connect to
    None. Choose File > Connect to Remote dmux Host...
```

"Pair a Mac..." shows the code, a Copy button and the time left:

```
  On the other Mac, choose File > Connect to Remote dmux Host...
  and enter an address and the code shown below.

  You and any agents on that Mac will be able to run commands on this one.

      studio             Tailscale (recommended)
      100.101.102.103    Tailscale
      studio.local       Same network only
      K7QX-92MD-4HTP-W3RC        [Copy]      9:41 left

                                                [Cancel]
```

- The Tailscale name comes from this Mac's name server, which is asked for the
  name of this Mac's own Tailscale address. dmux shows the short name if
  looking it up gives that address, or else the full name if that one does.
- The code works once. It stops working after 10 minutes, when the sheet is
  closed, when the setting is turned off, or when dmux quits. It exists only
  in memory.
- When a Mac pairs, the sheet shows its name and the code stops working.
- A wrong code doesn't cancel the real one (my call). Otherwise anyone on the
  network could block pairing, and 80 random bits can't be guessed in 10
  minutes.
- Turning the setting off ends every connection from a paired Mac and keeps
  the pairings.
- Remove asks for confirmation, then ends that Mac's connections and refuses
  it from then on.

### On the laptop

"File > Connect to Remote dmux Host..." (also in the command palette) opens
one window:

```
Connect to Remote dmux Host

  Studio          studio.local         connected
      api server          3 terminals          [Open]
      Website
          Website         1 terminal           [Open]
          docs            2 terminals          [Open]
      release notes       1 terminal           [Open]

  [Pair with Another Mac...]
```

- "Pair with Another Mac..." asks for an address and a code. Case, spaces
  and hyphens in the code don't matter.
- Choosing a paired Mac connects without a prompt and lists its workspaces.
  "Open" mirrors one as a local workspace, as the prototype did.
- Workspaces in one of the host's groups are listed below a heading with the
  group's name, which has no button.
- A paired Mac's address can be edited without pairing again (my call),
  because the key identifies the host and the address only locates it.
- The link reconnects by itself while dmux runs. After dmux restarts, it
  reconnects to a Mac if any of that Mac's workspaces were open (my call).
  Session restore brings those panes back as placeholders, and they fill in
  only once their Mac is registered. With none open, dmux connects to nothing
  until the user chooses a Mac.
- Remove deletes the pairing here and asks the host to delete it too (my
  call). If the host can't be reached, the laptop says that the host still
  lists this Mac.
- Removing on the laptop also closes that Mac's mirrored panes there (my
  call). The link ends first, so nothing closes on the host.
- When the host removes the laptop, the mirrored panes stay open with their
  last output and say that this Mac is no longer paired (my call).

### Messages for failed connections

Each of these stops the automatic retries, because retrying can't fix it:

- The host no longer has this Mac paired: pair again.
- A different key answered at this address: "This isn't the Mac you paired
  with." There is no button to continue anyway. To accept a new key, the user
  removes the pairing and pairs again.
- The two dmux versions can't talk to each other: update the older one.
- An organization's policy blocks the connection.

An unreachable host is retried, as it is today. So is a host that answers but
can't accept anyone right now, for example because it can't read its list of
pairings. A code that is wrong, expired
or already used gives one message for all three cases, so the host reveals
nothing about its state.

## Security design

### Keys

Each Mac has one P-256 key pair per installed app, created when it is first
needed. The private key is in the login keychain. dmux is signed without the
entitlement that the newer data-protection keychain requires. A test on
December 27, 2026 showed that a second build signed with the same Developer ID
reads the login keychain item without a prompt, and that an ad-hoc build is
refused.

A new key is created only when the keychain says there isn't one. If the
keychain is locked or refuses access, dmux shows the error and does not listen
or connect. Replacing the key silently would break every pairing.

The certificate TLS needs is self-signed, built in memory from the key at
launch, and never used for its name or dates. A Mac's identity is the SHA-256
of its public key.

### Connection

- TLS 1.3 only, with both sides presenting a certificate.
- The laptop accepts only the public key it stored for that host. While
  pairing it has none stored, so it accepts any key, sends only the pairing
  message, and trusts the key only after step 5 below.
- On the host, TLS proves which key the laptop holds. The host then looks up
  that key in its list of paired Macs.
- After TLS, the laptop sends one message with the protocol version and its
  purpose: connect, pair or unpair. The message has a size limit and a short
  time limit. The host answers before anything else happens.
- Only an accepted "connect" from a paired key reaches the code that handles
  requests. "Unpair" removes only the key that sent it. An unpaired key that
  asks to connect gets a fixed "not paired" answer and the connection closes.
- TLS session resumption and early data are off, so every connection proves
  its key again.
- An unpaired key is refused after TLS, not during it, for two reasons (my
  call). A TLS refusal looks like a dropped connection to the laptop, which
  would then retry forever and never say "pair again." Accepting unknown keys
  only while a code is showing would also tell anyone on the network that
  pairing is open. The refusal comes from the host's pinned key, so nobody
  else can fake it.
- No account token or placeholder token is sent. The host already ignores
  tokens on this path, and the shared client has a mode in which the transport
  proves the peer.

### Pairing

The code is 16 characters from a 32-character alphabet without look-alikes,
which is 80 random bits from the system generator.

1. The laptop connects and learns the host's public key. Neither side trusts
   the other yet.
2. The laptop sends `HMAC-SHA256(code, "laptop" || host key || laptop key)`
   with a version label in the input, and its name.
3. The host computes the same value from the keys it saw in TLS and compares
   them in constant time. If they differ, it answers
   "code not accepted" and closes the connection.
4. The host uses up the code, saves the laptop's key and replies with an HMAC
   over the same inputs, with "host" in place of "laptop". The reply also
   carries the host's name and instance tag. The mirroring code names the host
   by its key's ID, so another Mac can't claim it. It checks that ID and the
   tag on every connection and saves both with restored panes.
5. The laptop checks the reply and saves the host's key and details.

Someone relaying the connection has to present their own key, so the two sides
compute different values and pairing fails. Someone posing as the host
receives one HMAC and can test guesses against it offline, but 80 bits is out
of reach, and the code works once.

An unpaired key can send only that first message, once per connection. It never
reaches request handling. The answer to "pair" is "code not accepted" whether no
code is showing or the code is wrong.

If the connection drops between steps 4 and 5, the host may list a laptop that
doesn't know it is paired. The laptop asks it to forget the pairing. If that
fails too, the laptop says that the host may still list it. Pairing again with
a new code replaces that entry.

### What a paired Mac can request

The host checks each request in one place, before any handler and before event
subscriptions. Paired Macs get an explicit list there. It names the parameters
too, because several requests can do more than mirroring asks of them. These
are the requests the mirroring code sends today:

| Purpose | Requests | Limit |
| --- | --- | --- |
| Link | `mobile.host.status`, `mobile.events.probe`, `mobile.events.subscribe`, `mobile.sync.fetch` | Only the event topics in `DeviceLink.eventTopics` |
| Terminals | `mobile.terminal.create`, `.close`, `.rename`, `.input`, `.replay`, `.viewport`, `.reattach`, `.size_policy.set`, `.participant.disconnect` | Only parameters the client sends |
| Workspaces | `workspace.create`, `workspace.close`, `workspace.action` | Create takes a title, focus, and one of the host's groups (since DMX-19). Action takes only `rename` and `clear_name` |
| Layout | `device.workspace.layout`, `device.workspace.layout.apply`, `device.workspace.terminal.create` | Only parameters the client sends. The handler checks them for changes but not for reads |
| Notifications | `notification.feed.list`, `notification.feed.mark_read` | |

Everything else is refused, including chat, browser and simulator streams,
file and artifact reads, phone push keys, agent permission replies and the
debug method list. The list doesn't limit what a paired Mac can do inside a
terminal. It keeps new requests closed by default and avoids access that
bypasses the terminal the host's user can see.

### Ending access

- Each connection carries the identity of the paired key, so removal can find
  every connection it has.
- Removal deletes the pairing first and then closes connections. A connection
  that was being accepted at that moment must end too, so the pairing is
  checked again after the connection is registered.
- The host also checks the pairing on every request, and stops sending events
  to a removed Mac.
- These bans apply at start, at every connection and when a policy arrives
  while connected. On the host: `DisableRemoteControl` and
  `DisableIncomingDeviceAccess`. On the laptop: `DisableDeviceDiscovery`,
  `DisableRemoteConnections`, `DisableRemoteControl` and
  `DisableIrohNetworking`, which are the ones that already block connecting to
  other Macs. While banned, the host doesn't listen, and the setting is locked
  and says why.

### Network

- The host listens only while the setting is on. It uses one fixed port,
  which can be changed in Settings (my call) because two dmux builds on one
  Mac would collide. If the port is taken, Settings says so.
- It refuses a connection before TLS unless both ends have local addresses:
  the private IPv4 ranges, link-local, IPv6 unique local, or Tailscale. A
  Tailscale-range IPv4 peer must arrive on a Tailscale-range address, because
  internet providers use the same range. This refuses connections that a
  router forwards from the internet with their original address.
- A typed name can also resolve to a public IPv6 address, which the host would
  refuse. The laptop tries only the addresses that the host would accept.
- The prototype's limits stay: two unfinished handshakes per address, eight in
  total, five seconds each. Accepted connections count toward the existing
  limit.
- While listening, the host prevents App Nap. A napping host took 2 to 5
  seconds per keystroke in step 1.

### Where the settings live

- Pairings are in a file in dmux's Application Support folder, readable only
  by the user. It holds public keys, names, addresses and dates.
- If that file can't be read, the host accepts nobody and says so. It doesn't
  overwrite the file.
- If a removal can't be saved, access still ends at once, and an error warns
  that the Mac will be able to connect again after a restart.
- The setting, the code and the pairings can be changed only in the app's own
  windows (my call). There is no CLI command, socket method or `cmux.json` key
  for them, because agents and projects can use those.
- The socket methods that capture dmux's own windows, `window.screenshot` and
  `window.record.start`, refuse a window that shows or hosts the Pair sheet or
  the pairing form, and a running recording of it ends. An agent could
  otherwise read the code from an image. The `screenshot` and
  `debug.window.screenshot` commands of debug builds refuse it too.
- Logs contain no code, no HMAC and no full key. Names and addresses are
  marked private.
- The other Mac's own name, and the names of a host's groups and workspaces in
  the Connect window, are stripped of control, text direction and invisible
  characters before they are shown. A Mac's name is cut to 64 characters, and
  the others to 256. Only what is shown changes: IDs are used as received.
  Titles inside an opened workspace get the app's ordinary handling.

### Agents and scripts on the laptop

While the laptop is connected, programs that can use dmux's automation socket
there can also use the host's terminals. From reading the code,
`surface.new_terminal` can open a terminal on the host, and sending text to a
mirrored terminal types into it. Devon chose to allow this, so mirrored
terminals work like local ones for agents and scripts. The Pair sheet on the
host says that agents on the other Mac get this access too.

Blocking it was the alternative. It would keep agents on the laptop out of the
host's workspaces, and every socket command that touches terminals would need
a check.

### Remaining risks

- Anyone who controls the paired laptop, or a copy of its keychain, controls
  the host user's account until the pairing is removed.
- A host can send hostile terminal output to the laptop. That is the same risk
  as SSH to that host. The security review checks that mirrored output can't
  do more on the laptop than output from a local terminal.
- Devices on the same network can see that the port is open and can slow
  pairing or connecting by using up handshakes. The limit of two is for each
  address, and one device can have several, which is easy with IPv6. So a
  single device can hold all eight handshakes and keep paired Macs out for as
  long as it goes on.
- Anyone who can answer at the host's address with another key stops the
  laptop's automatic reconnecting. It stays stopped until the user clicks
  Connect. Whatever makes the app refresh the surface catalog also dials once,
  with the same key check, for example `cmux surface ls --refresh`, a socket
  `surface.catalog` call with `ensure_linked`, the Cloud tab's Refresh or a
  change to a cloud machine there. They get no access, because the laptop still
  accepts only the key it stored.
- Pairing sends the laptop's name to whoever answers at the typed address,
  before that Mac has proved that it knows the code.

## How it fits the existing code

The prototype already feeds a connection into the request handling and
mirroring that the account-based feature uses. This step keeps that and
replaces the key, the listener and the authorization.

- `Sources/RemoteMac/` is rewritten. The prototype, its configuration file,
  its debug menu item and its `debug.remote_mac` socket method are deleted.
- `MobileHostConnectionAuthorizationContext.pairedMac` stops being debug-only
  and carries the key's identity.
- The request list goes in `MobileHostService.connectionAuthorizationError`.
  `MobileHostService.authorizationError` is not loosened.
- The mirroring code has to dial local network addresses, which it doesn't do
  today: `DeviceRouteSelector` and the shared client accept only Tailscale
  addresses for typed routes. The route kind for transports that prove the
  peer avoids that check and sends no token. It takes a 64-digit hexadecimal
  identity, and the SHA-256 of the host's key has that form. The new transport
  looks up the address from the pairing. This needs no change to shared
  packages, so it is the preferred route.
- The code format, HMAC, address rules, request list and pairing file are
  plain logic that can be tested without the app. Which package or folder they
  go in is the builder's choice, following the `cmux-architecture` skill.

## Testing

Automated, over loopback in a test configuration where a real network isn't
needed:

- Pairing succeeds with the right code. It fails with a wrong, expired, used
  or canceled code, and with a relay between the two sides.
- Both sides refuse an unknown key, a missing certificate and TLS 1.2. The
  laptop gets "not paired" from the host and stops retrying.
- An unpaired key can send nothing but the first message, whether or not a
  code is showing.
- A paired Mac's allowed requests are exactly the ones in the table. Unlisted
  names are refused, including made-up ones and every name in the host's
  existing list of methods. That list is written by hand and incomplete, so
  the protection is that the check refuses by default. Extra parameters, other
  workspace actions and other event topics are refused.
- A removed Mac that connected before can't get back in by resuming a TLS
  session.
- Removal ends live connections and event delivery, including for a
  connection accepted during the removal. The same applies to turning the
  setting off and to each policy.
- Address rules, including IPv4 addresses written as IPv6.
- A damaged pairing file, a failed save and a keychain that refuses access.

By hand on two Macs, in a build signed with Developer ID:

- Pair, connect, type and remove, on the local network and on Tailscale,
  signed out.
- Record the connections dmux opens and confirm that none go to cmux's
  servers.
- Rebuild, and confirm that the pairing works without a keychain prompt.
- Note what macOS asks about local network access and the firewall.

## Security review

Before the pull request is ready to merge, a reviewer who did not write the
code reviews the finished diff against this document and
`docs/security/threat-model.md`. The review covers the TLS checks, pairing,
the request list, removal races, storage and logs. Problems it finds are fixed
in this step. The threat model gets a row for this connection.

## Left to the builder

- The port number, exact wording, window layout and file format.
- The wire format of the first message, as long as it has a version and a size
  limit.
- How the listener covers both networks: one listener on all interfaces with
  the address check, or one per address.
