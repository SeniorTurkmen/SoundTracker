#if os(macOS)
import CoreAudio
import Foundation
import SoundCore

/// Core Audio implementation of `AudioEngine`.
///
/// Apps whose settings are default are untouched. As soon as an app gets a custom
/// volume, mute, or output device, an `AppAudioTap` is created for its processes.
@MainActor
public final class MacAudioEngine: AudioEngine {
    public private(set) var devices: [AudioDevice] = []
    public private(set) var sessions: [AppAudioSession] = []
    public private(set) var lastError: String?
    public var onChange: (@MainActor () -> Void)?

    private var deviceIDs: [String: AudioObjectID] = [:]
    private var processesByApp: [String: [AudioProcess]] = [:]
    /// Apps that played audio at least once while we were running (keeps the list stable).
    private var seenPlaying: Set<String> = []
    private var desired: [String: AppAudioSettings] = [:]
    private var taps: [String: AppAudioTap] = [:]

    /// The output the user wants as default. Starting or stopping I/O on a Bluetooth
    /// device (e.g. AirPods) makes macOS switch the default to it, sometimes seconds
    /// later, so tap changes can silently undo the user's choice. A switch to a Bluetooth
    /// device whose tap we recently started or stopped is treated as such a side effect
    /// and reverted; any other change is adopted.
    private var preferredDefaultUID: String?
    private var recentTapDevices: [String: ContinuousClock.Instant] = [:]
    private var defaultReasserts = 0
    private static let defaultGuardWindow = Duration.seconds(8)
    private static let maxDefaultReasserts = 10

    private let systemListeners = PropertyListeners()
    private let deviceListeners = PropertyListeners()
    private let processListeners = PropertyListeners()
    private var pendingDeviceRefresh = false
    private var pendingProcessRefresh = false
    private var refreshScheduled = false
    private var isRunning = false
    /// Per-process run-state notifications are not always delivered (seen with Teams
    /// calls, whose audio runs in a helper process), so the run state is also polled.
    private var pollTask: Task<Void, Never>?
    private var lastRunSignature: [AudioObjectID: UInt8] = [:]
    private static let pollInterval = Duration.seconds(1)

    /// Browser tabs reported by the SoundTracker extension, attached to browser sessions.
    private let tabBridge: BrowserTabBridge?

    public init(tabBridge: BrowserTabBridge? = nil) {
        self.tabBridge = tabBridge
    }

    // MARK: Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        let onDevices: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.scheduleRefresh(devices: true) }
        }
        let onProcesses: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.scheduleRefresh(processes: true) }
        }
        systemListeners.add(.system, kAudioHardwarePropertyDevices, handler: onDevices)
        systemListeners.add(.system, kAudioHardwarePropertyDefaultOutputDevice, handler: onDevices)
        systemListeners.add(.system, kAudioHardwarePropertyProcessObjectList, handler: onProcesses)
        if let tabBridge {
            tabBridge.onChange = { [weak self] in
                guard let self, isRunning else { return }
                attachTabs()
                onChange?()
            }
            do { try tabBridge.start() } catch { setError("\(error)") }
        }
        refreshDevices()
        refreshProcesses()
        reconcileAll()
        onChange?()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                self?.pollRunState()
            }
        }
    }

    private func pollRunState() {
        guard isRunning else { return }
        let signature = ProcessService.runStateSignature()
        if signature != lastRunSignature { scheduleRefresh(processes: true) }
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        pollTask?.cancel()
        pollTask = nil
        systemListeners.removeAll()
        deviceListeners.removeAll()
        processListeners.removeAll()
        tabBridge?.stop()
        taps.removeAll() // deinit tears down taps → original audio restored
        preferredDefaultUID = nil
    }

    // MARK: Devices

    public func setVolume(_ volume: Float, forDevice uid: String) {
        guard let id = deviceIDs[uid] else { return }
        perform { try DeviceService.setVolume(volume, of: id) }
        updateLocalDevice(uid) { $0.volume = volume }
    }

    public func setMuted(_ muted: Bool, forDevice uid: String) {
        guard let id = deviceIDs[uid] else { return }
        perform { try DeviceService.setMuted(muted, of: id) }
        updateLocalDevice(uid) { $0.isMuted = muted }
    }

    public func setDefaultOutput(_ uid: String) {
        guard let id = deviceIDs[uid] else { return }
        preferredDefaultUID = uid
        defaultReasserts = 0
        perform { try DeviceService.setDefaultOutput(id) }
        markDefault(uid)
        onChange?()
        // The default-device listener triggers refresh + reconcile.
    }

    // MARK: Apps

    public func apply(_ settings: AppAudioSettings, toApp bundleID: String) {
        desired[bundleID] = settings == .default ? nil : settings
        reconcile(bundleID)
    }

    // MARK: Browser tabs

    public func setMuted(_ muted: Bool, forTab tabID: String, inApp bundleID: String) {
        tabBridge?.setMuted(muted, tabID: tabID) // onChange follows through the bridge
    }

    public func setVolume(_ volume: Float, forTab tabID: String, inApp bundleID: String) {
        tabBridge?.setVolume(volume, tabID: tabID)
    }

    private func attachTabs() {
        let tabs = tabBridge?.tabsByBrowser ?? [:]
        for index in sessions.indices {
            sessions[index].tabs = tabs[sessions[index].bundleID] ?? []
        }
    }

    // MARK: Refresh

    private func scheduleRefresh(devices: Bool = false, processes: Bool = false) {
        guard isRunning else { return }
        pendingDeviceRefresh = pendingDeviceRefresh || devices
        pendingProcessRefresh = pendingProcessRefresh || processes
        guard !refreshScheduled else { return }
        refreshScheduled = true
        // Coalesce bursts of notifications (e.g. Bluetooth connect fires many).
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self else { return }
            refreshScheduled = false
            if pendingDeviceRefresh { refreshDevices() }
            if pendingProcessRefresh { refreshProcesses() }
            pendingDeviceRefresh = false
            pendingProcessRefresh = false
            reconcileAll()
            onChange?()
        }
    }

    private func refreshDevices() {
        let found = DeviceService.outputDevices()
        devices = found.map(\.device)
        deviceIDs = Dictionary(found.map { ($0.device.uid, $0.id) }, uniquingKeysWith: { a, _ in a })

        deviceListeners.removeAll()
        let handler: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.scheduleRefresh(devices: true) }
        }
        for (id, _) in found {
            for selector in DeviceService.observedDeviceSelectors {
                deviceListeners.add(id, selector, scope: kAudioObjectPropertyScopeOutput, handler: handler)
            }
            deviceListeners.add(id, kAudioDevicePropertyDeviceIsAlive, handler: handler)
        }
        enforcePreferredDefault()
    }

    private func enforcePreferredDefault() {
        guard let current = devices.first(where: \.isDefault)?.uid, current != preferredDefaultUID else { return }
        let now = ContinuousClock.now
        recentTapDevices = recentTapDevices.filter { $0.value > now }
        if let preferred = preferredDefaultUID, let id = deviceIDs[preferred],
           recentTapDevices[current] != nil,
           devices.first(where: { $0.uid == current })?.transport == .bluetooth,
           defaultReasserts < Self.maxDefaultReasserts {
            defaultReasserts += 1
            perform { try DeviceService.setDefaultOutput(id) }
            markDefault(preferred)
            return
        }
        // Changed elsewhere (System Settings, device plugged in or removed).
        preferredDefaultUID = current
        defaultReasserts = 0
    }

    private func noteTapDevice(_ uid: String) {
        recentTapDevices[uid] = .now + Self.defaultGuardWindow
    }

    private func markDefault(_ uid: String) {
        for i in devices.indices { devices[i].isDefault = devices[i].uid == uid }
    }

    private func refreshProcesses() {
        lastRunSignature = ProcessService.runStateSignature()
        let processes = ProcessService.audioProcesses()
        processesByApp = Dictionary(grouping: processes, by: \.appBundleID)
        // Input counts too: during a call an app may only be capturing at first.
        for (bundleID, group) in processesByApp
        where group.contains(where: { $0.isRunningOutput || $0.isRunningInput }) {
            seenPlaying.insert(bundleID)
        }

        processListeners.removeAll()
        let handler: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.scheduleRefresh(processes: true) }
        }
        for process in processes {
            processListeners.add(process.objectID, kAudioProcessPropertyIsRunningOutput, handler: handler)
            processListeners.add(process.objectID, kAudioProcessPropertyIsRunningInput, handler: handler)
        }

        sessions = processesByApp.compactMap { bundleID, group in
            let isPlaying = group.contains(where: \.isRunningOutput)
            guard isPlaying || seenPlaying.contains(bundleID) || desired[bundleID] != nil else { return nil }
            return AppAudioSession(
                bundleID: bundleID,
                name: group[0].appName,
                processIDs: group.map(\.pid).sorted(),
                isPlaying: isPlaying
            )
        }
        // Forget apps that quit.
        seenPlaying.formIntersection(processesByApp.keys)
        attachTabs()
    }

    // MARK: Reconcile

    private func reconcileAll() {
        let bundleIDs = Set(taps.keys).union(desired.keys)
        for bundleID in bundleIDs { reconcile(bundleID) }
    }

    private func reconcile(_ bundleID: String) {
        let settings = desired[bundleID] ?? .default
        let processObjects = Set(processesByApp[bundleID]?.map(\.objectID) ?? [])

        guard isRunning, settings.requiresProcessing, !processObjects.isEmpty else {
            removeTap(bundleID)
            return
        }

        // Routed device missing (unplugged) → fall back to the system default, keep the preference.
        let targetUID: String? = {
            if let uid = settings.outputDeviceUID, deviceIDs[uid] != nil { return uid }
            if let uid = preferredDefaultUID, deviceIDs[uid] != nil { return uid }
            return devices.first(where: \.isDefault)?.uid
        }()
        guard let targetUID else {
            removeTap(bundleID)
            return
        }

        if let tap = taps[bundleID], tap.processObjectIDs == processObjects, tap.outputDeviceUID == targetUID {
            tap.setGain(settings.effectiveGain)
            return
        }

        removeTap(bundleID) // tear down the old tap before creating a new one
        noteTapDevice(targetUID)
        do {
            taps[bundleID] = try AppAudioTap(
                bundleID: bundleID,
                processObjectIDs: processObjects,
                outputDeviceUID: targetUID,
                gain: settings.effectiveGain
            )
            setError(nil)
        } catch {
            setError("\(bundleID): \(error)")
        }
    }

    private func removeTap(_ bundleID: String) {
        guard let tap = taps.removeValue(forKey: bundleID) else { return }
        noteTapDevice(tap.outputDeviceUID)
    }

    // MARK: Helpers

    private func perform(_ body: () throws -> Void) {
        do { try body() } catch { setError("\(error)") }
    }

    /// Notifies asynchronously and only on change, so a persistent failure
    /// can't loop through `onChange → store.sync → apply → reconcile`.
    private func setError(_ message: String?) {
        guard lastError != message else { return }
        lastError = message
        Task { @MainActor [weak self] in self?.onChange?() }
    }

    private func updateLocalDevice(_ uid: String, _ body: (inout AudioDevice) -> Void) {
        guard let i = devices.firstIndex(where: { $0.uid == uid }) else { return }
        body(&devices[i])
        onChange?()
    }
}
#endif
