import SoundRemote
import SwiftUI

struct ConnectView: View {
    let model: MobileModel
    @State private var pairingHost: RemoteBrowser.Host?

    private var engine: RemoteAudioEngine { model.engine }

    var body: some View {
        NavigationStack {
            List {
                if let failure = currentFailure {
                    Section {
                        Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    if model.browser.hosts.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Mac aranıyor…").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(model.browser.hosts) { host in
                        Button { select(host) } label: { hostRow(host) }
                            .disabled(connectingHost != nil)
                    }
                } header: {
                    Text("Ağdaki Mac'ler")
                } footer: {
                    Text("Mac'te SoundTracker menüsünden \"iPhone / iPad'den kontrol\" seçeneğini aç. İki cihaz aynı Wi‑Fi ağında olmalı.")
                }

                if let error = model.browser.error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("SoundTracker")
            .sheet(item: $pairingHost) { host in
                PairingSheet(hostName: host.name) { code in
                    pairingHost = nil
                    model.connect(to: host, code: code)
                }
            }
            .onAppear { model.browser.start() }
            .onChange(of: model.browser.hosts) { autoConnect() }
            .onChange(of: engine.connectionState) { _, state in
                handle(state)
            }
        }
    }

    private func hostRow(_ host: RemoteBrowser.Host) -> some View {
        HStack {
            Label(host.name, systemImage: "laptopcomputer")
                .foregroundStyle(.primary)
            Spacer()
            if connectingHost == host.name {
                ProgressView()
            } else if model.pairing.code(for: host.name) != nil {
                Image(systemName: "key.fill").foregroundStyle(.secondary).imageScale(.small)
            }
        }
    }

    private var connectingHost: String? {
        if case .connecting(let host) = engine.connectionState { host } else { nil }
    }

    private var currentFailure: RemoteAudioEngine.Failure? {
        if case .failed(_, let failure) = engine.connectionState { failure } else { nil }
    }

    private func select(_ host: RemoteBrowser.Host) {
        if let code = model.pairing.code(for: host.name) {
            model.connect(to: host, code: code)
        } else {
            pairingHost = host
        }
    }

    private func autoConnect() {
        guard !model.didAutoConnect, engine.connectionState == .idle,
              let last = model.pairing.lastHost,
              let host = model.browser.hosts.first(where: { $0.name == last }),
              let code = model.pairing.code(for: last) else { return }
        model.didAutoConnect = true
        model.connect(to: host, code: code)
    }

    private func handle(_ state: RemoteAudioEngine.ConnectionState) {
        switch state {
        case .connected:
            model.didAutoConnect = true
        case .failed(let hostName, .wrongPairingCode):
            // Code changed on the Mac: forget it and ask again.
            model.pairing.removeCode(for: hostName)
            pairingHost = model.browser.hosts.first { $0.name == hostName }
        default:
            break
        }
    }
}

struct PairingSheet: View {
    let hostName: String
    let onSubmit: (String) -> Void
    @State private var code = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text("\(hostName) üzerindeki SoundTracker menüsünde görünen 6 haneli kodu gir.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)

                TextField("000000", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .font(.system(size: 40, weight: .semibold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    .onChange(of: code) { _, value in
                        let digits = String(value.filter(\.isNumber).prefix(6))
                        if digits != value { code = digits }
                    }

                Button {
                    onSubmit(code)
                } label: {
                    Text("Bağlan").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(code.count != 6)
            }
            .padding(24)
            .navigationTitle("Eşleştir")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Vazgeç") { dismiss() }
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }
}
