import Foundation
import Network

/// Message-oriented wrapper around a framed `NWConnection`. All callbacks run on the main actor.
@MainActor
final class RemoteChannel {
    let connection: NWConnection
    var onReady: (() -> Void)?
    /// Transient problem (e.g. host unreachable); Network.framework keeps retrying.
    var onWaiting: ((NWError) -> Void)?
    var onMessage: ((RemoteMessage) -> Void)?
    /// Called exactly once. `nil` means a clean close.
    var onClose: ((NWError?) -> Void)?

    private var isClosed = false

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.handle(state) }
        }
        connection.start(queue: .main)
        receiveNext()
    }

    func send(_ message: RemoteMessage) {
        guard !isClosed, let data = try? message.encoded() else { return }
        let metadata = NWProtocolFramer.Message(definition: MessageFramer.definition)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    /// Closes without invoking `onClose`.
    func cancel() {
        onClose = nil
        close(nil)
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            onReady?()
        case .waiting(let error):
            // A TLS failure never recovers by retrying (wrong pairing code).
            if case .tls = error { close(error) } else { onWaiting?(error) }
        case .failed(let error):
            close(error)
        case .cancelled:
            close(nil)
        default:
            break
        }
    }

    private func receiveNext() {
        connection.receiveMessage { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                if let data, !data.isEmpty, let message = try? RemoteMessage.decode(data) {
                    self.onMessage?(message)
                }
                if let error {
                    self.close(error)
                } else {
                    self.receiveNext()
                }
            }
        }
    }

    private func close(_ error: NWError?) {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        let callback = onClose
        onClose = nil
        callback?(error)
    }
}
