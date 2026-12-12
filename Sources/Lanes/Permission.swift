import AppKit
import Foundation

/// "System Audio Recording" permission (TCC service kTCCServiceAudioCapture).
///
/// There is no public API to ask whether it was granted, and a tap without it delivers silence
/// while still muting the app, which would make the app go quiet everywhere. So Lanes checks
/// first, through the same private TCC calls Apple's own sample code relies on, and only
/// creates taps once the answer is yes. If the calls are missing, Lanes assumes yes.
enum AudioCapturePermission: Equatable {
    case authorized, denied, undetermined

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void

    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let preflight: Preflight? = dlsym(tcc, "TCCAccessPreflight").map { unsafeBitCast($0, to: Preflight.self) }
    private static let request: Request? = dlsym(tcc, "TCCAccessRequest").map { unsafeBitCast($0, to: Request.self) }

    static var current: AudioCapturePermission {
        guard let preflight else { return .authorized }
        switch preflight(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .undetermined
        }
    }

    static func ask(_ done: @escaping (AudioCapturePermission) -> Void) {
        guard let request else { return done(.authorized) }
        request(service, nil) { granted in
            DispatchQueue.main.async { done(granted ? .authorized : .denied) }
        }
    }

    static func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
        NSWorkspace.shared.open(url)
    }
}
