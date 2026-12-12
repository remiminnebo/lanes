import AppKit
import CoreAudio

/// An output device the user can send an app to.
struct OutputDevice: Identifiable, Hashable {
    enum Kind { case bluetooth, builtIn, airPlay, usb, virtual, other }

    let id: AudioObjectID
    let uid: String
    let name: String
    let kind: Kind

    var symbol: String {
        switch kind {
        case .bluetooth: return "headphones"
        case .builtIn: return "laptopcomputer"
        case .airPlay: return "airplayaudio"
        case .usb: return "cable.connector"
        case .virtual: return "waveform"
        case .other: return "hifispeaker"
        }
    }
}

/// One app as CoreAudio sees it: the app plus every helper process that plays audio for it
/// (Chrome's audio service, Safari's WebKit GPU process, Electron helpers, ...).
struct AudioApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let pid: pid_t
    let isRegularApp: Bool
    var processObjects: [AudioObjectID]
    var isPlaying: Bool

    var id: String { bundleID }
    var icon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }
}

enum Inventory {
    static let ownAggregatePrefix = "app.lanes.aggregate."

    static func outputDevices() -> [OutputDevice] {
        CA.ids(CA.system, kAudioHardwarePropertyDevices).compactMap { id in
            guard !CA.ids(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput).isEmpty,
                  let uid = CA.string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(ownAggregatePrefix),
                  CA.value(id, kAudioDevicePropertyIsHidden, default: UInt32(0)) == 0
            else { return nil }
            let name = CA.string(id, kAudioObjectPropertyName) ?? uid
            return OutputDevice(id: id, uid: uid, name: name, kind: kind(of: id))
        }
    }

    private static func kind(of device: AudioObjectID) -> OutputDevice.Kind {
        switch CA.value(device, kAudioDevicePropertyTransportType, default: UInt32(0)) {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return .virtual
        default: return .other
        }
    }

    /// Groups every CoreAudio process object under the app responsible for it.
    static func audioApps() -> [AudioApp] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var byPID: [pid_t: AudioApp] = [:]

        for object in CA.ids(CA.system, kAudioHardwarePropertyProcessObjectList) {
            let pid = CA.value(object, kAudioProcessPropertyPID, default: pid_t(-1))
            guard pid > 0 else { continue }
            let owner = Responsibility.responsiblePID(for: pid)
            guard owner != ownPID, let app = NSRunningApplication(processIdentifier: owner),
                  let bundleID = app.bundleIdentifier else { continue }
            let playing = CA.value(object, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0

            if var existing = byPID[owner] {
                existing.processObjects.append(object)
                existing.isPlaying = existing.isPlaying || playing
                byPID[owner] = existing
            } else {
                byPID[owner] = AudioApp(
                    bundleID: bundleID,
                    name: app.localizedName ?? bundleID,
                    pid: owner,
                    isRegularApp: app.activationPolicy == .regular,
                    processObjects: [object],
                    isPlaying: playing
                )
            }
        }

        // Two instances of the same app (rare) collapse into one row, keyed by bundle ID.
        var byBundle: [String: AudioApp] = [:]
        for app in byPID.values {
            if var existing = byBundle[app.bundleID] {
                existing.processObjects += app.processObjects
                existing.isPlaying = existing.isPlaying || app.isPlaying
                byBundle[app.bundleID] = existing
            } else {
                byBundle[app.bundleID] = app
            }
        }
        return byBundle.values.map { app in
            var app = app
            app.processObjects.sort()
            return app
        }
    }
}

/// Maps helper processes (Chrome Helper, com.apple.WebKit.GPU, ...) to the app the user sees.
enum Responsibility {
    private typealias Fn = @convention(c) (pid_t) -> pid_t
    private static let fn: Fn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: Fn.self)
    }()

    static func responsiblePID(for pid: pid_t) -> pid_t {
        if let fn {
            let owner = fn(pid)
            if owner > 0 { return owner }
        }
        return pid
    }
}
