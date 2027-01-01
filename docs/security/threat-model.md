# cmux threat model outline

Reviewed against source revision `ccefb63aa84` on 2026-10-06. This is a starting
map for security review, not a penetration-test report or a claim that every
control has been verified in production. [SECURITY.md](../../SECURITY.md)
defines vulnerability reporting and supported versions.

## Scope and assumptions

The scope is the macOS terminal and embedded browser, CLI and local automation,
SSH and remote daemons, iOS access to Macs, access between paired Macs, cmux
Cloud and its dashboard, published previews, and build/update distribution. TUI
clients and alternate transports share these review goals but need their own
implementation evidence. Unreleased architectures and historical audits do not
establish guarantees for the version a user has installed.

cmux runs shells and agents with the authority available to those processes.
The desktop app is not a sandbox for untrusted commands, repositories, shell
configuration, or agents. Approving an agent or giving it terminal/automation
access delegates real authority; workspace and pane separation are not OS
security isolation. A fully compromised user account, running app, or operating
system can defeat protections that depend on that host. This limitation does
not excuse cross-user, remote-to-local, or tenant-boundary violations.

## Assets and adversaries

Protect shell execution authority; source files, terminal contents and session
state; account tokens and device private keys; browser sessions and clipboard
data; team membership and VM access; service availability; and the integrity of
distributed software and updates.

Consider an unauthenticated network caller, a malicious or former team member,
a hostile remote host, a compromised paired device, a local process or different
OS user, malicious web or terminal content, a crafted repository, and a
compromised dependency, build account, or service operator. Treat model output,
webpages, filenames, and terminal escape sequences as untrusted input even when
they arrive through an authenticated connection.

## Trust boundaries and data flow

```mermaid
flowchart LR
    Content[Untrusted terminal output, repositories and webpages] --> App[cmux app and browser]
    Local[Local CLI and automation clients] --> Socket[Local control socket]
    Socket --> App
    App --> Shell[Shells and agents with user authority]
    App <-->|SSH and scoped remote commands| Remote[Remote host and daemon]
    Clients[Native Mac and iOS clients] -->|Authenticated requests| Control[cmux control service]
    Dashboard[Browser dashboard] -->|Authenticated HTTPS and WebSocket requests| Control
    Control -->|Discovery and access decisions| Host[Host admission checks]
    Clients <-->|Direct or relayed encrypted peer traffic| Host
    Control -->|Tenant and resource authorization| VM[Cloud VM and publications]
    Laptop[Paired Mac] <-->|Direct TLS with a key on each Mac| Paired[Paired Mac listener and request checks]
    Paired -->|Listed requests only| App
    Build[Source, dependencies, build and signing] -->|Software and updates| App
```

Each arrow crossing a process, host, account, tenant, or service boundary needs
its own validation. Discovering a device or knowing an object ID is not
authorization. Transport encryption protects a connection; it does not decide
which commands or resources the peer may use. The control service is trusted
to make access decisions: encrypted peer traffic does not remove that trust.
Relay infrastructure can observe connection metadata and affect availability
even when it cannot read encrypted peer payloads. A paired Mac connects without
the control service or a cmux relay, so the pairings file on the host decides
which keys may connect.

## Threats and review requirements

The protections below are requirements to check, not blanket assertions that
every path already enforces them. The source map identifies existing controls
and places to collect evidence.

| Boundary | Threat and impact | Required protection and verification |
| --- | --- | --- |
| Terminal or repository content to execution | Escape sequences, pasted text, metadata or configuration become unintended commands; hostile output spoofs trusted UI. | Keep data separate from commands; inspect quoting, paste and URL handling, configuration execution, and renderer parsing. Test hostile inputs and user-consent boundaries. |
| Local client to automation socket | Another process reads terminals or controls shells beyond the configured access. | Enforce the selected socket mode, file permissions and connection authorization, including mode changes and reconnects. Automation access is powerful; test denied callers as well as intended clients. |
| Remote host to local app | An authenticated remote caller invokes local commands or accesses another workspace. | Deny unlisted relay methods, reject command-bearing parameters, and scope object IDs to the remote session. Test aliases, new parameters and lifecycle transitions. |
| Device discovery to host admission | Stolen/replayed credentials, stale permissions or a revoked peer gain terminal access. | Bind identity proof and authorization to their intended scope; recheck admission and revocation, including offline caches and legacy paths. Possession of a public endpoint ID alone must grant no access. |
| Paired Mac to host | An unpaired or removed Mac connects, someone on the network completes a pairing, or a paired Mac gets access that mirroring doesn't need. Terminal access lets a paired Mac run any command as the host's user. | Listen only while the setting is on and policy allows it. Prove both keys on every connection, make pairing codes random, short-lived and single-use, and refuse unlisted requests and parameters. Recheck the pairing, setting and policy on every request, and close live connections when access ends. Test wrong, expired and used codes, a relay between the Macs, a different key at a known address, and removal during and after connecting. |
| Account/team to Cloud resource | A caller changes an ID or reuses stale membership to reach another tenant's VM, files or terminal. | Authorize the actor and target server-side for each operation; test cross-user/team requests, deletion, revocation, caches and reconnects. |
| Browser or preview to privileged service | Script injection, forged requests, unsafe redirects, proxy abuse or exposed previews leak credentials or bridge into local/network authority. | Enforce origin and session boundaries, explicit publication access, scoped capabilities, safe redirects and destination validation. Test unauthenticated and wrong-team access. |
| Secrets and private state to storage or diagnostics | Tokens, keys, terminal contents or personal data escape through logs, caches, backups or uploaded evidence. | Minimize collection, protect secrets in platform storage, redact before upload, and test sign-out, migration, restore and deletion paths. Do not assume all application data is encrypted. |
| Network/content to resource usage | Connection, output or parsing floods exhaust client/service resources or grow bills. | Bound input, queues, connections and retries; enforce quotas at the authority that owns the resource and test cancellation and cleanup. |
| Source/build to user installation | A dependency, workflow, signing key or update feed distributes attacker code. | Restrict publishing authority, separate untrusted build inputs from secrets, and verify artifact provenance, signing and update validation. Test recovery and key replacement separately from successful release builds. |

## Existing source and review anchors

- [Socket modes and permissions](../../Packages/macOS/CmuxSettings/Sources/CmuxSettings/Values/SocketControlMode.swift)
  include disabled, restricted, automation, password and `allowAll` modes.
  `allowAll` sets world-accessible socket permissions and expands local trust;
  inspect the effective configuration when assessing exposure.
  [Connection authorization](../../Packages/macOS/CmuxControlSocket/Sources/CmuxControlSocket/Server/)
  implements the other part of this boundary.
- [Remote relay policy](../../Packages/macOS/CmuxRemoteWorkspace/Sources/CmuxRemoteWorkspace/Relay/RemoteRelayCommandPolicy.swift)
  rejects unlisted methods and scopes targets.
  The [relay review guide](../../skills/cmux-socket-policy/references/remote-relay-authorization.md)
  explains the required negative tests when extending it.
- The [device transport audit](../iroh-v2/SECURITY-AUDIT.md) describes identity
  proof, host admission and protected persistence, with explicit limits around
  legacy peers, signed-device verification and deployed revisions. Its historical
  test results must not be treated as current deployment evidence.
- The [paired Mac listener](../../Packages/macOS/CmuxRemoteMac/Sources/CmuxRemoteMac/Network/RemoteMacListener.swift)
  checks both addresses, the number of unfinished handshakes, the setting and
  policy before TLS starts. TLS then proves the laptop's key, and the listener
  looks that key up before it accepts a connection. See also the
  [address rules](../../Packages/macOS/CmuxRemoteMac/Sources/CmuxRemoteMac/Network/RemoteMacAddressRules.swift)
  and [TLS settings](../../Packages/macOS/CmuxRemoteMac/Sources/CmuxRemoteMac/Identity/RemoteMacTLS.swift).
- [Pairing codes](../../Packages/macOS/CmuxRemoteMac/Sources/CmuxRemoteMac/Pairing/PairingCode.swift)
  hold 80 random bits, and each proof covers both Macs' keys.
  [Pairing offers](../../Packages/macOS/CmuxRemoteMac/Sources/CmuxRemoteMac/Pairing/PairingOffers.swift)
  keep the code in memory, for one use within 10 minutes. Views that show or take
  a code carry [a mark](../../Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/WindowCapture/WindowCaptureProtection.swift)
  that keeps their windows out of the app's own screenshots and recordings.
- The laptop [finds hosts](../../Packages/macOS/CmuxRemoteMac/Sources/CmuxRemoteMac/Discovery/RemoteMacFinder.swift)
  only while its pairing form is open. A host
  [announces itself](../../Packages/macOS/CmuxRemoteMac/Sources/CmuxRemoteMac/Discovery/RemoteMacAnnouncer.swift)
  on the local network only while it shows a code that works. Announcements are
  not authenticated and grant nothing: the laptop reads a `.local` name and a port
  from one, applies the address rules without Tailscale's ranges, and asks for the
  key. It uses a new key of its own each time, so nobody can recognize the laptop
  by it. Pairing still needs the code. On Tailscale, the laptop looks only at Macs
  with its own login.
- The [pairings file](../../Packages/macOS/CmuxRemoteMac/Sources/CmuxRemoteMac/Pairings/PairedMacStore.swift)
  is read again for each decision. A missing file means no pairings, and a file
  that can't be read or trusted refuses every Mac.
- The [paired Mac request list](../../Packages/macOS/CmuxRemoteMac/Sources/CmuxRemoteMac/Requests/RemoteMacRequestRules.swift)
  names each allowed method and its parameters. It checks values only for event
  topics and workspace actions, so review the handlers for the others.
  `connectionAuthorizationError` in
  [MobileHostService](../../Sources/Mobile/MobileHostService.swift) applies it to
  each request before subscriptions and handlers.
  [RemoteMacHost](../../Sources/RemoteMac/RemoteMacHost.swift) rechecks the
  setting, policy and pairing for each request, and closes connections when
  access ends.
- Start a review of paired Mac tests with
  [admission](../../Packages/macOS/CmuxRemoteMac/Tests/CmuxRemoteMacTests/RemoteMacAdmissionTests.swift),
  [the request list](../../Packages/macOS/CmuxRemoteMac/Tests/CmuxRemoteMacTests/RemoteMacRequestRulesTests.swift)
  and [ending access](../../cmuxTests/RemoteMacHostTests.swift). The admission
  tests connect over loopback, so they are not evidence about two Macs on a real
  network.
- [VM authentication](../../web/services/vms/auth.ts),
  [team access](../../web/services/teams/access.ts), and
  [publication security helpers](../../web/services/vm-publications/security.ts)
  are starting points for following authorization through the complete request.
  A helper by itself does not prove every route uses it correctly.
- [App entitlements](../../cmux.entitlements),
  [update configuration](../../Resources/Info.plist), and the
  [release workflow](../../.github/workflows/release.yml) show relevant host and
  distribution authority. Configuration presence is not runtime verification.

## Remaining risks of paired Mac access

This access is newer than the revision named at the top. The fork maintainer
owns these risks, which remain even when every protection above works:

- Whoever controls a paired laptop, or gets its private key from a copy of its
  keychain, controls the host user's account until the pairing is removed. The
  request list does not limit what is typed into a terminal. A paired Mac can
  also choose the group of a workspace that it makes on the host, which gives it
  nothing that it can't do in a terminal.
- Agents and scripts that can use the laptop's automation socket can open host
  terminals and type into mirrored ones while the laptop is connected.
- A host can send hostile terminal output to the laptop, as an SSH server can.
- A host can list thousands of workspaces with terminals that don't exist. When
  the laptop opens that group, it asks for them one by one and can be slow until
  the user deletes the group, closes its window or removes the pairing.
- Devices on the same local or Tailscale network can see the open port. They can
  delay pairing or connecting by using up the unfinished handshakes: two for each
  address and eight in total, for up to five seconds each. One device with
  several addresses, which is easy with IPv6, can hold all eight and keep paired
  Macs out for as long as it goes on.
- While a host shows a code, everyone on its local network can read its name and
  port. Any device there can announce Macs with names of its choice, and can fill
  the ten places for local hosts in the laptop's list. If the user picks a false
  one, pairing fails, because that device doesn't know the code. What it gets is
  one proof, which can't be used with another key, and guessing 80 random bits
  from it isn't practical. It can also make a real Mac look as if it showed a code,
  and give it another name unless it is on Tailscale too.
- An announcement can make the laptop open a TLS connection to any private address,
  which includes a work VPN, and any port. Nothing else is sent, and this happens
  only while the pairing form is open, for at most 30 announced names, each of
  which can lead to several addresses.
- Anyone who can answer at the host's address with another key stops the laptop's
  automatic reconnecting until the user clicks Connect. Whatever makes the
  app refresh the surface catalog also dials once, with the same key check, for
  example `cmux surface ls --refresh`, a socket `surface.catalog` call with
  `ensure_linked`, the Cloud tab's Refresh or a change to a cloud machine there.
  The laptop accepts only the key it stored, so this gives no access.
- Pairing sends the laptop's name to whoever answers at the typed address or is
  chosen from the list, before that Mac has proved that it knows the code.
- The allowed private address ranges include work VPNs, so other devices there
  can reach the port. A Mac that gets a `100.64.0.0/10` address directly from its
  internet provider, and not from Tailscale, also accepts others in that range at
  the address check. The key check still applies to all of them.
- Other software running as the same user can edit the pairings file and so let
  another key connect while the host is listening.

## Maintenance and disclosure

Update this outline when adding an entry point, permission, credential,
transport, publication mode, dependency with execution authority, or release
path. For each change, name the asset and attacker, trace the boundary, record
positive and negative tests, and state the remaining risk and owner.

Keep reproducible, safe architecture explanations public. Track unconfirmed
findings, exploitable gaps, production topology, responder details and incident
evidence privately until coordinated disclosure. See the
[response overview](incident-response.md) for the public workflow.
