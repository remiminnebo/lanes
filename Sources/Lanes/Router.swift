import AppKit
import Combine
import CoreAudio

/// Keeps the wished-for routes (app → device) and makes them true whenever apps and devices
/// come and go. A route survives restarts, a device switching off, or the app quitting: it
/// waits, and starts again on its own when both are back.
@MainActor
final class Router: ObservableObject {
    /// Route target meaning "every connected speaker and headphone".
    static let allOutputs = "*all*"

    enum Status: Equatable {
        case routing(sampleRate: Double, outputs: Int)
        case direct                 // target is already the system output: nothing to do
        case waitingForDevice
        case waitingForApp
        case needsPermission
        case failed(String)
    }

    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var systemOutputUID: String?
    @Published private(set) var status: [String: Status] = [:]
    @Published private(set) var permission = AudioCapturePermission.current
    @Published private(set) var routes: [String: String] {
        didSet { defaults.set(routes, forKey: "routes") }
    }
    @Published private(set) var volumes: [String: DeviceVolume] = [:]

    /// The panel's meters. Owned here, observed only by the meter views.
    let board = MeterBoard()

    /// Names remembered for devices and apps that aren't around right now.
    private var deviceNames: [String: String] { didSet { defaults.set(deviceNames, forKey: "deviceNames") } }
    private var appNames: [String: String] { didSet { defaults.set(appNames, forKey: "appNames") } }

    private var lanes: [String: Lane] = [:]
    private var meters: [String: DeviceMeter] = [:]
    private var metering = false
    private var volumeTouched: [String: Date] = [:]
    private let defaults = UserDefaults.standard
    private var pending: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    init() {
        routes = defaults.dictionary(forKey: "routes") as? [String: String] ?? [:]
        deviceNames = defaults.dictionary(forKey: "deviceNames") as? [String: String] ?? [:]
        appNames = defaults.dictionary(forKey: "appNames") as? [String: String] ?? [:]
        listen()
        reconcile()
        log.info("launch · permission \(String(describing: self.permission), privacy: .public) · routes \(self.routes, privacy: .public)")
        if defaults.bool(forKey: "diagnostics") { startDiagnostics() }
    }

    /// `defaults write app.lanes.Lanes diagnostics -bool true`: every 2 s, log each lane's IO
    /// cycles, loudest sample, and the target device's sample rate (a Bluetooth headset that
    /// drops to 16 or 24 kHz has switched to its low-quality call mode).
    private func startDiagnostics() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                for (bundleID, lane) in self.lanes {
                    let d = lane.diagnostics()
                    let rates = d.deviceRates.map { "\(Int($0))" }.joined(separator: "/")
                    log.info("diag \(bundleID, privacy: .public): cycles \(d.cycles) peak \(d.peak) devices \(rates, privacy: .public) Hz")
                }
            }
        }
    }

    // MARK: Intent

    func route(_ bundleID: String, to deviceUID: String?) {
        if let deviceUID {
            routes[bundleID] = deviceUID
            if let app = apps.first(where: { $0.bundleID == bundleID }) { appNames[bundleID] = app.name }
        } else {
            routes.removeValue(forKey: bundleID)
        }
        reconcile()
    }

    func setSystemOutput(_ deviceUID: String) {
        guard let id = CA.deviceID(forUID: deviceUID) else { return }
        CA.setDefaultOutputDevice(id)
        reconcile()
    }

    /// For video: make the app's device the system output and let the app follow it, so the
    /// browser knows the real Bluetooth latency and keeps lip-sync.
    func promoteToSystemOutput(_ bundleID: String) {
        guard let uid = routes[bundleID], uid != Router.allOutputs else { return }
        setSystemOutput(uid)
        route(bundleID, to: nil)
    }

    func requestPermission() {
        if permission == .denied { return AudioCapturePermission.openSettings() }
        AudioCapturePermission.ask { [weak self] answer in
            self?.permission = answer
            self?.reconcile()
        }
    }

    func refreshPermission() {
        let now = AudioCapturePermission.current
        if now != permission {
            permission = now
            reconcile()
        }
    }

    // MARK: Reading

    func deviceName(_ uid: String) -> String {
        if uid == Router.allOutputs { return "All outputs" }
        return devices.first { $0.uid == uid }?.name ?? deviceNames[uid] ?? "Unknown device"
    }

    func appName(_ bundleID: String) -> String {
        apps.first { $0.bundleID == bundleID }?.name ?? appNames[bundleID] ?? bundleID
    }

    func isConnected(_ uid: String) -> Bool { !targets(for: uid).isEmpty }

    /// The devices a route plays on right now. "All outputs" means every speaker and headphone:
    /// built-in, Bluetooth, USB, HDMI. Not AirPlay (seconds of delay would hold every other
    /// device back to match) and not virtual devices. Built-in goes first: its clock is the
    /// steadiest, so it leads the others.
    func targets(for route: String) -> [String] {
        guard route == Router.allOutputs else { return devices.contains { $0.uid == route } ? [route] : [] }
        let speakers = devices.filter { [.builtIn, .bluetooth, .usb, .other].contains($0.kind) }
        return (speakers.filter { $0.kind == .builtIn } + speakers.filter { $0.kind != .builtIn }).map(\.uid)
    }

    // MARK: Volume

    func setVolume(_ uid: String, _ scalar: Float) {
        guard let device = devices.first(where: { $0.uid == uid }), var volume = volumes[uid] else { return }
        DeviceVolume.set(device.id, scalar: scalar)
        volume.scalar = scalar
        volume.decibels = DeviceVolume.decibels(device.id, scalar)
        volumes[uid] = volume
        volumeTouched[uid] = Date()   // don't let a refresh snap the fader back mid-drag
    }

    func toggleMute(_ uid: String) {
        guard let device = devices.first(where: { $0.uid == uid }), let volume = volumes[uid], volume.canMute else { return }
        DeviceVolume.setMuted(device.id, !volume.muted)
        volumes[uid] = DeviceVolume.read(device.id) ?? volume
    }

    /// Picks up volume changes made elsewhere (volume keys, Control Center).
    func refreshVolumes() {
        var next: [String: DeviceVolume] = [:]
        for device in devices {
            if let touched = volumeTouched[device.uid], Date().timeIntervalSince(touched) < 1.2, let current = volumes[device.uid] {
                next[device.uid] = current
            } else if let volume = DeviceVolume.read(device.id) {
                next[device.uid] = volume
            }
        }
        if next != volumes { volumes = next }
    }

    // MARK: Metering

    /// On while the panel is open: every output gets a meter tap, and the board runs.
    func setMetering(_ on: Bool) {
        guard on != metering else { return }
        metering = on
        reconcileMeters()
        if on {
            board.start { [weak self] in self?.takeLevels() ?? [:] }
        } else {
            board.stop()
        }
    }

    private func reconcileMeters() {
        guard metering, permission == .authorized else {
            meters.values.forEach { $0.stop() }
            meters.removeAll()
            return
        }
        // Lanes' own audio and the apps it reroutes are counted from their lanes instead.
        let own = CA.processObject(for: ProcessInfo.processInfo.processIdentifier).map { [$0] } ?? []
        let excluded = Array(Set(own + lanes.values.flatMap(\.key.processes))).sorted()
        for device in devices {
            let key = DeviceMeter.Key(deviceUID: device.uid, excluded: excluded)
            if meters[device.uid]?.key == key { continue }
            meters[device.uid]?.stop()
            meters[device.uid] = try? DeviceMeter(deviceUID: device.uid, excluding: excluded)
        }
        for uid in meters.keys where !devices.contains(where: { $0.uid == uid }) {
            meters[uid]?.stop()
            meters[uid] = nil
        }
    }

    /// One frame of levels: "app:<bundle ID>" for each live lane, "dev:<UID>" for each output.
    /// Pre-fader: a laptop at a third of its volume is 35 dB down, and a post-fader meter would
    /// barely flicker. The fader shows the volume; the meter shows the signal. Each source is
    /// read once, since reading clears it.
    private func takeLevels() -> [String: StereoLevels] {
        var out: [String: StereoLevels] = [:]
        var laneLevels: [String: StereoLevels] = [:]
        for (bundleID, lane) in lanes {
            let levels = lane.takeLevels()
            laneLevels[bundleID] = levels
            out["app:" + bundleID] = levels
        }
        for device in devices {
            var levels = meters[device.uid]?.take() ?? StereoLevels()
            for (bundleID, lane) in lanes where lane.key.deviceUIDs.contains(device.uid) {
                levels = levels.combined(with: laneLevels[bundleID] ?? StereoLevels())
            }
            out["dev:" + device.uid] = levels
        }
        return out
    }

    /// Refreshes only the "is playing" flags, for the open popover.
    func refreshPlaying() {
        let fresh = Inventory.audioApps()
        let playing = Dictionary(fresh.map { ($0.bundleID, $0.isPlaying) }, uniquingKeysWith: { $0 || $1 })
        var changed = false
        let updated = apps.map { app -> AudioApp in
            var app = app
            let now = playing[app.bundleID] ?? false
            if now != app.isPlaying { app.isPlaying = now; changed = true }
            return app
        }
        if changed { apps = updated }
        if Set(fresh.map(\.processObjects)) != Set(apps.map(\.processObjects)) { scheduleReconcile() }
    }

    var activeLaneCount: Int {
        status.values.filter { if case .routing = $0 { return true } else { return false } }.count
    }

    // MARK: Reconcile

    private func listen() {
        let selectors = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyProcessObjectList,
        ]
        for selector in selectors {
            var addr = CA.address(selector)
            AudioObjectAddPropertyListenerBlock(CA.system, &addr, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleReconcile() }
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleReconcile() }
            })
        }
    }

    /// Bursts of changes (a device connecting fires several) settle into one pass.
    private func scheduleReconcile() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func reconcile() {
        devices = Inventory.outputDevices()
        apps = Inventory.audioApps()
        let systemID = CA.defaultOutputDevice()
        systemOutputUID = devices.first { $0.id == systemID }?.uid
        for device in devices where deviceNames[device.uid] != device.name { deviceNames[device.uid] = device.name }

        var next: [String: Status] = [:]
        for (bundleID, deviceUID) in routes {
            let current = lanes[bundleID]
            func drop() { current?.stop(); lanes[bundleID] = nil }

            guard permission == .authorized else { drop(); next[bundleID] = .needsPermission; continue }
            let targets = targets(for: deviceUID)
            guard !targets.isEmpty else { drop(); next[bundleID] = .waitingForDevice; continue }
            guard let app = apps.first(where: { $0.bundleID == bundleID }) else { drop(); next[bundleID] = .waitingForApp; continue }
            if targets.count == 1, targets[0] == systemOutputUID, !defaults.bool(forKey: "alwaysTap") { drop(); next[bundleID] = .direct; continue }

            let key = Lane.Key(processes: app.processObjects, deviceUIDs: targets)
            if let current, current.key == key {
                next[bundleID] = .routing(sampleRate: current.sampleRate, outputs: targets.count)
                continue
            }
            do {
                // Build the new lane before dropping the old one, so the app isn't heard on
                // its old device in between.
                let lane = try Lane(bundleID: bundleID, processes: key.processes, deviceUIDs: targets)
                current?.stop()
                lanes[bundleID] = lane
                next[bundleID] = .routing(sampleRate: lane.sampleRate, outputs: targets.count)
            } catch {
                drop()
                log.error("lane failed: \(bundleID, privacy: .public): \(String(describing: error), privacy: .public)")
                next[bundleID] = .failed(String(describing: error))
            }
        }
        for bundleID in lanes.keys where routes[bundleID] == nil {
            lanes[bundleID]?.stop()
            lanes[bundleID] = nil
        }
        status = next
        refreshVolumes()
        reconcileMeters()
    }

    func shutdown() {
        for lane in lanes.values { lane.stop() }
        lanes.removeAll()
        for meter in meters.values { meter.stop() }
        meters.removeAll()
    }
}
