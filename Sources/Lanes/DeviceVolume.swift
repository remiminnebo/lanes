import AudioToolbox
import CoreAudio

/// An output device's volume as macOS's own volume control sees it: the "virtual main volume",
/// which works whether the device has one main control (built-in speakers) or one per
/// channel (most Bluetooth speakers), and keeps the balance when set.
struct DeviceVolume: Equatable {
    var scalar: Float           // 0...1, the slider position macOS uses
    var decibels: Float?        // what the device says that position means, if it says
    var muted: Bool
    var canMute: Bool

    /// Amplitude factor for post-fader metering.
    var gain: Float {
        if muted { return 0 }
        if let decibels { return pow(10, decibels / 20) }
        return scalar * scalar      // rough audio taper for devices that report no dB
    }

    private static let output = kAudioObjectPropertyScopeOutput

    static func read(_ device: AudioObjectID) -> DeviceVolume? {
        var addr = CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioHardwareServiceGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return nil }

        var muteAddr = CA.address(kAudioDevicePropertyMute, output)
        var mute: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        let hasMute = AudioObjectGetPropertyData(device, &muteAddr, 0, nil, &size, &mute) == noErr
        var settable: DarwinBoolean = false
        let canMute = hasMute && AudioObjectIsPropertySettable(device, &muteAddr, &settable) == noErr && settable.boolValue

        return DeviceVolume(scalar: value, decibels: decibels(device, value), muted: hasMute && mute != 0, canMute: canMute)
    }

    /// The device's own scalar-to-dB curve, from its main control or else its first channel.
    static func decibels(_ device: AudioObjectID, _ scalar: Float) -> Float? {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalarToDecibels, mScope: output, mElement: element)
            var value = scalar
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr { return value }
        }
        return nil
    }

    static func set(_ device: AudioObjectID, scalar: Float) {
        var addr = CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output)
        var value = max(0, min(1, scalar))
        AudioHardwareServiceSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    static func setMuted(_ device: AudioObjectID, _ muted: Bool) {
        var addr = CA.address(kAudioDevicePropertyMute, output)
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}
