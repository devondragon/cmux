import CryptoKit
import Foundation
import Testing
@testable import CmuxRemoteMac

@Suite struct RemoteMacFrameCoderTests {
    private let coder = RemoteMacFrameCoder()
    private let profile = RemoteMacProfile(name: "Studio", deviceID: "device-1", instanceTag: "tag-1")

    @Test func roundTrips() throws {
        let purposes: [RemoteMacHello.Purpose] = [
            .connect, .pair(proof: Data(repeating: 7, count: 32), name: "Air \u{1F4BB}"), .unpair
        ]
        for purpose in purposes {
            let hello = RemoteMacHello(purpose: purpose)
            var buffer = try coder.frame(hello)
            #expect(buffer.prefix(4) == header(buffer.count - 4))
            #expect(try coder.message(RemoteMacHello.self, from: &buffer) == hello)
            #expect(buffer.isEmpty)
        }
        let answers: [RemoteMacAnswer] = [
            .accepted, .paired(proof: Data([1, 2, 3]), profile: profile), .unpaired,
            .notPaired, .codeNotAccepted, .unavailable, .unsupportedVersion(1)
        ]
        for answer in answers {
            var buffer = try coder.frame(answer)
            #expect(try coder.message(RemoteMacAnswer.self, from: &buffer) == answer)
        }
    }

    @Test func waitsForTheWholeFrame() throws {
        let frame = try coder.frame(RemoteMacAnswer.accepted)
        var buffer = Data()
        for byte in frame.dropLast() {
            buffer.append(byte)
            #expect(try coder.message(RemoteMacAnswer.self, from: &buffer) == nil)
        }
        #expect(buffer == frame.dropLast())
        buffer.append(contentsOf: frame.suffix(1))
        #expect(try coder.message(RemoteMacAnswer.self, from: &buffer) == .accepted)
    }

    @Test func refusesALengthOver4096BeforeReadingIt() throws {
        for length in [4097, 0x7FFF_FFFF, 0xFFFF_FFFF] {
            var buffer = header(length)
            #expect(throws: RemoteMacFrameCoder.Failure.tooLong) {
                try coder.message(RemoteMacHello.self, from: &buffer)
            }
        }
        var longest = header(4096)
        #expect(try coder.message(RemoteMacHello.self, from: &longest) == nil)

        let long = RemoteMacHello(purpose: .pair(proof: Data(), name: String(repeating: "a", count: 4096)))
        #expect(throws: RemoteMacFrameCoder.Failure.tooLong) { try coder.frame(long) }
    }

    @Test(arguments: [
        #"{"version":1,"purpose":{"conn"#,
        #"{"version":1,"purpose":{"control":{}}}"#,
        #"{"version":1,"purpose":{}}"#,
        #"{"version":1,"purpose":{"connect":{},"unpair":{}}}"#,
        #"{"version":1,"purpose":{"pair":{"name":"Air"}}}"#,
        #"{"version":1}"#,
        #"{"purpose":{"connect":{}}}"#,
        "[]",
        ""
    ])
    func refusesTruncatedAndUnknownJSON(json: String) throws {
        var buffer = header(json.utf8.count) + Data(json.utf8)
        #expect(throws: DecodingError.self) { try coder.message(RemoteMacHello.self, from: &buffer) }
    }

    /// A later version may word its purposes differently, so the version is checked first.
    @Test(arguments: [
        #"{"version":2,"purpose":{"control":{}}}"#,
        #"{"version":2}"#,
        #"{"version":0,"purpose":{"connect":{}}}"#
    ])
    func reportsAnotherVersion(json: String) throws {
        var buffer = header(json.utf8.count) + Data(json.utf8)
        #expect(throws: RemoteMacHello.UnsupportedVersion.self) {
            try coder.message(RemoteMacHello.self, from: &buffer)
        }
    }

    @Test func keepsBytesAfterTheFrame() throws {
        let extra = Data("already the next protocol".utf8)
        var buffer = try coder.frame(RemoteMacAnswer.accepted) + coder.frame(RemoteMacAnswer.unpaired) + extra
        #expect(try coder.message(RemoteMacAnswer.self, from: &buffer) == .accepted)
        #expect(try coder.message(RemoteMacAnswer.self, from: &buffer) == .unpaired)
        #expect(buffer == extra)
    }

    private func header(_ length: Int) -> Data {
        withUnsafeBytes(of: UInt32(length).bigEndian) { Data($0) }
    }
}
