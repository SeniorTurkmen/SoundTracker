#if os(macOS)
import CoreAudio
import Foundation

/// Owns a set of Core Audio property listeners and removes them together.
/// Handlers are delivered on the main queue.
final class PropertyListeners {
    private struct Registration {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private var registrations: [Registration] = []

    /// Built in a nonisolated context so the block carries no actor isolation;
    /// Core Audio invokes it on the queue passed below.
    private static func makeBlock(_ handler: @escaping @Sendable () -> Void) -> AudioObjectPropertyListenerBlock {
        { _, _ in handler() }
    }

    func add(_ object: AudioObjectID,
             _ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
             handler: @escaping @Sendable () -> Void) {
        var address = AudioObjectPropertyAddress(selector, scope)
        guard object.has(address) else { return }
        let block = Self.makeBlock(handler)
        guard AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr else { return }
        registrations.append(Registration(object: object, address: address, block: block))
    }

    func removeAll() {
        for var r in registrations {
            AudioObjectRemovePropertyListenerBlock(r.object, &r.address, .main, r.block)
        }
        registrations.removeAll()
    }

    deinit { removeAll() }
}
#endif
