@testable import CmuxRemoteMac
import CryptoKit
import Foundation
import Network

/// A host that proves its key and then gives whatever answer a test wants.
struct AnsweringHost: Sendable {
    let identity = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
    let port: NWEndpoint.Port
    /// The purpose of each message that arrived.
    let purposes: AsyncStream<RemoteMacHello.Purpose>
    private let listener: LoopbackListener

    /// - Parameter answer: Gets the purpose and the laptop's ID. Nil closes without an answer.
    init(answer: @escaping @Sendable (RemoteMacHello.Purpose, RemoteMacID) -> RemoteMacAnswer?) async throws {
        let tls = RemoteMacTLS(identity: identity)
        let listener = try await LoopbackListener(using: tls.parameters { _ in true })
        let (purposes, received) = AsyncStream<RemoteMacHello.Purpose>.makeStream()
        self.listener = listener
        self.purposes = purposes
        port = listener.port
        Task {
            for await connection in listener.connections {
                let peer = LoopbackConnection(starting: connection)
                defer { peer.close() }
                guard (try? await peer.waitUntilReady()) != nil,
                      let laptop = tls.peerID(of: connection),
                      var bytes = try? await peer.receive(),
                      let hello = try? RemoteMacFrameCoder().message(RemoteMacHello.self, from: &bytes) else { continue }
                received.yield(hello.purpose)
                if let answer = answer(hello.purpose, laptop), let frame = try? RemoteMacFrameCoder().frame(answer) {
                    try? await peer.send(frame)
                }
            }
            received.finish()
        }
    }

    var paired: PairedHost {
        PairedHost(id: identity.id, profile: AdmissionHost.profile, address: address, pairedAt: .now)
    }

    var address: RemoteMacAddress { RemoteMacAddress(host: "127.0.0.1", port: port.rawValue) }

    func stop() { listener.stop() }
}
