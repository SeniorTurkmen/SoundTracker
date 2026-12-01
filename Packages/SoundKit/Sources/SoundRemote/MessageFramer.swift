import Foundation
import Network

/// Splits the TLS byte stream into messages: `[UInt32 big-endian length][payload]`.
final class MessageFramer: NWProtocolFramerImplementation {
    static let label = "SoundTracker"
    static let definition = NWProtocolFramer.Definition(implementation: MessageFramer.self)
    /// Snapshots are a few KB and icons ~10 KB; anything huge is a broken or hostile peer.
    static let maximumMessageLength = 4 * 1024 * 1024

    required init(framer: NWProtocolFramer.Instance) {}

    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult { .ready }
    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message,
                      messageLength: Int, isComplete: Bool) {
        framer.writeOutput(data: Self.header(length: messageLength))
        try? framer.writeOutputNoCopy(length: messageLength)
    }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        while true {
            var length = 0
            let hasHeader = framer.parseInput(minimumIncompleteLength: 4, maximumLength: 4) { buffer, _ in
                guard let buffer, buffer.count >= 4 else { return 0 }
                length = Int(UInt32(bigEndian: buffer.loadUnaligned(as: UInt32.self)))
                return 4
            }
            guard hasHeader else { return 4 }
            guard length <= Self.maximumMessageLength else {
                framer.markFailed(error: .posix(.EMSGSIZE))
                return 0
            }
            let message = NWProtocolFramer.Message(definition: Self.definition)
            guard framer.deliverInputNoCopy(length: length, message: message, isComplete: true) else { return 0 }
        }
    }

    static func header(length: Int) -> Data {
        withUnsafeBytes(of: UInt32(length).bigEndian) { Data($0) }
    }
}
