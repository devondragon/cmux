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
connection.
