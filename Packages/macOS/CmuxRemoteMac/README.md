# CmuxRemoteMac

Pairing and connecting two Macs that run dmux. A paired laptop can use the
host's live workspaces, which means it can run commands there, so treat every
change here as security code. The design is in
`docs/superpowers/specs/2026-12-27-pair-macs-design.md`.

The package has no UI and reads no settings. The app passes in keys, stores,
clocks and callbacks.

## How two Macs prove who they are

Each Mac has one P-256 key. `RemoteMacID` is the SHA-256 of the public key, and
it is the only thing a Mac checks. `RemoteMacTLS` puts the key in a self-signed
certificate, because TLS needs one, and ignores the certificate's name and
dates. TLS 1.3 is the only version, both sides must present a certificate, and
sessions can't be resumed.

## How a Mac gets in

`RemoteMacListener` runs on the host and `RemoteMacDialer` on the laptop. The
listener checks each connection in this order, and a failed check closes it:

1. The addresses of both ends (`RemoteMacAddressRules`), before TLS starts.
2. Two unfinished handshakes per address and eight in total.
3. `isAllowed`, for settings and policy.
4. TLS, which proves the laptop's key but accepts any.
5. One message (`RemoteMacHello`) of at most 4096 bytes: connect, pair or unpair.
   TLS and the message together get five seconds.

The host then sends one `RemoteMacAnswer`. Only a "connect" from a key in the
pairings file is accepted and handed to `serve`. From then on the connection
belongs to the app. `stop()` closes only the ones that are still in their handshake.

The laptop talks only to the key it stored for a host. While pairing it has none, so
it sends a proof that is useless to anyone in between, and trusts the host only after
checking the host's own proof.

## Tests

```sh
swift test --package-path Packages/macOS/CmuxRemoteMac
```

Tests make their own keys in memory and connect over 127.0.0.1, so they need no
keychain, second Mac or running app:

```swift
let host = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
let laptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
let listener = try await LoopbackListener(using: RemoteMacTLS(identity: host).parameters { $0 == laptop.id })
let client = LoopbackConnection(
    to: listener.port,
    using: try RemoteMacTLS(identity: laptop).parameters { $0 == host.id }
)
```

`Tests/CmuxRemoteMacTests/Support/` has these helpers. Every wait has a
deadline, and running out of time is a different error from a refused
connection. `AdmissionHost` is a whole host with a pairings file, a code and a
listener on 127.0.0.1. Its clock stands still until a test moves it. No test listens on
other addresses, because macOS could then ask about the firewall.
