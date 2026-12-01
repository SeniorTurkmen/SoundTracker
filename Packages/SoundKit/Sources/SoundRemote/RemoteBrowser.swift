import Foundation
import Network
import Observation

/// Finds Macs running SoundTracker on the local network (Bonjour).
@MainActor
@Observable
public final class RemoteBrowser {
    public struct Host: Identifiable, Hashable, Sendable {
        public var id: String { name }
        public let name: String
        public let endpoint: NWEndpoint
    }

    public private(set) var hosts: [Host] = []
    public private(set) var error: String?

    @ObservationIgnored private var browser: NWBrowser?

    public init() {}

    public func start() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: RemoteProtocol.serviceType, domain: nil), using: parameters)
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.handle(state) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts = results.compactMap { result -> Host? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return Host(name: name, endpoint: result.endpoint)
            }
            MainActor.assumeIsolated {
                self?.hosts = hosts.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        hosts = []
    }

    private func handle(_ state: NWBrowser.State) {
        switch state {
        case .ready:
            error = nil
        case .waiting(let error):
            self.error = Self.describe(error)
        case .failed(let error):
            self.error = Self.describe(error)
            // Browsers can fail after network changes; start over.
            stop()
            start()
        default:
            break
        }
    }

    static func describe(_ error: NWError) -> String {
        // kDNSServiceErr_PolicyDenied: the user declined local network access.
        if case .dns(let code) = error, code == -65570 {
            return "Yerel ağ izni gerekli. Ayarlar > Gizlilik ve Güvenlik > Yerel Ağ bölümünden SoundTracker'a izin ver."
        }
        return "Ağ taranamıyor: \(error.localizedDescription)"
    }
}
