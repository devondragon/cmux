@testable import CmuxRemoteMac
import CryptoKit
import Foundation
import Network

/// An attacker between two Macs. It ends TLS on both sides with its own key and passes the messages on.
struct Relay: Sendable {
    let port: NWEndpoint.Port
    /// How many bytes went from the laptop to the host.
    let forwarded: AsyncStream<Int>
    private let listener: LoopbackListener

    init(to host: NWEndpoint.Port) async throws {
        let tls = RemoteMacTLS(identity: RemoteMacIdentity(privateKey: P256.Signing.PrivateKey()))
        let listener = try await LoopbackListener(using: tls.parameters { _ in true })
        let (forwarded, count) = AsyncStream<Int>.makeStream()
        self.listener = listener
        self.forwarded = forwarded
        port = listener.port
        Task {
            for await connection in listener.connections {
                let laptop = LoopbackConnection(starting: connection)
                guard let parameters = try? tls.parameters(accepts: { _ in true }) else { return laptop.close() }
                let onward = LoopbackConnection(to: host, using: parameters)
                defer {
                    laptop.close()
                    onward.close()
                }
                guard (try? await laptop.waitUntilReady()) != nil,
                      (try? await onward.waitUntilReady()) != nil,
                      let question = try? await laptop.receive() else { continue }
                count.yield(question.count)
                try? await onward.send(question)
                guard let answer = try? await onward.receive() else { continue }
                try? await laptop.send(answer)
            }
            count.finish()
        }
    }

    func stop() { listener.stop() }
}
