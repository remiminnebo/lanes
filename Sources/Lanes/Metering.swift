import Combine
import CoreAudio
import Foundation
import os

// MARK: - Realtime side

/// Written by an IO thread, read and cleared by the UI 30 times a second. Unsynchronised on
/// purpose: a lost or torn update only nudges a meter for one frame.
struct MeterState {
    var peakL: Float = 0, peakR: Float = 0
    var squaresL: Float = 0, squaresR: Float = 0
    var frames = 0
}

/// Measures the first two channels of an IO cycle's input; a mono input feeds both sides.
/// Allocation-free, safe on the IO thread.
func measure(_ input: UnsafePointer<AudioBufferList>, into m: inout MeterState) {
    let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    var left: UnsafePointer<Float>?, leftStride = 0
    var right: UnsafePointer<Float>?, rightStride = 0
    var frames = Int.max
    var base = 0
    for b in buffers where b.mData != nil && b.mNumberChannels > 0 {
        let n = Int(b.mNumberChannels)
        let samples = UnsafePointer(b.mData!.assumingMemoryBound(to: Float.self))
        if left == nil, base + n > 0 { left = samples.advanced(by: 0 - base); leftStride = n; frames = min(frames, Int(b.mDataByteSize) / (4 * n)) }
        if right == nil, base <= 1, base + n > 1 { right = samples.advanced(by: 1 - base); rightStride = n; frames = min(frames, Int(b.mDataByteSize) / (4 * n)) }
        base += n
    }
    guard let left, frames != Int.max else { return }
    let r = right ?? left
    let rs = right == nil ? leftStride : rightStride
    var pl = m.peakL, pr = m.peakR, sl: Float = 0, sr: Float = 0
    for i in 0..<frames {
        let a = left[i * leftStride], b = r[i * rs]
        pl = max(pl, abs(a)); pr = max(pr, abs(b))
        sl += a * a; sr += b * b
    }
    m.peakL = pl; m.peakR = pr
    m.squaresL += sl; m.squaresR += sr
    m.frames += frames
}

/// Linear stereo levels for one UI frame.
struct StereoLevels {
    var peakL: Float = 0, peakR: Float = 0
    var rmsL: Float = 0, rmsR: Float = 0

    init() {}

    /// Reads and clears what the IO thread gathered since the last call.
    init(taking state: UnsafeMutablePointer<MeterState>) {
        let s = state.pointee
        state.pointee = MeterState()
        peakL = s.peakL; peakR = s.peakR
        if s.frames > 0 {
            rmsL = (s.squaresL / Float(s.frames)).squareRoot()
            rmsR = (s.squaresR / Float(s.frames)).squareRoot()
        }
    }

    /// Two independent signals playing on the same device: power adds, the larger peak wins.
    func combined(with o: StereoLevels) -> StereoLevels {
        var c = StereoLevels()
        c.peakL = max(peakL, o.peakL); c.peakR = max(peakR, o.peakR)
        c.rmsL = (rmsL * rmsL + o.rmsL * o.rmsL).squareRoot()
        c.rmsR = (rmsR * rmsR + o.rmsR * o.rmsR).squareRoot()
        return c
    }

    func scaled(by gain: Float) -> StereoLevels {
        var c = self
        c.peakL *= gain; c.peakR *= gain; c.rmsL *= gain; c.rmsR *= gain
        return c
    }
}

// MARK: - Device meter

/// Listens to everything apps send to one output device, without changing it: an unmuted tap
/// of that device's output stream, across all processes (minus Lanes and the apps it reroutes, which are counted
/// from their own lanes) in an aggregate of its own, with no speaker attached. Runs only while
/// the panel is open.
final class DeviceMeter {
    struct Key: Equatable {
        let deviceUID: String
        let excluded: [AudioObjectID]
    }

    let key: Key
    private let state: UnsafeMutablePointer<MeterState>
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    init(deviceUID: String, excluding excluded: [AudioObjectID]) throws {
        key = Key(deviceUID: deviceUID, excluded: excluded)
        state = .allocate(capacity: 1)
        state.initialize(to: MeterState())
        do { try start() } catch { stop(); throw error }
    }

    deinit {
        stop()
        state.deallocate()
    }

    func take() -> StereoLevels { StereoLevels(taking: state) }

    private func start() throws {
        // Everything except the excluded processes, on this device's first output stream only.
        // (A global tap with `deviceUID` set afterwards still hears every device.)
        let tap = CATapDescription(excludingProcesses: key.excluded, deviceUID: key.deviceUID, stream: 0)
        tap.uuid = UUID()
        tap.name = "Lanes meter"
        tap.isPrivate = true
        tap.muteBehavior = .unmuted
        var status = AudioHardwareCreateProcessTap(tap, &tapID)
        guard status == noErr else { throw Lane.Failure.tap(status) }

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Lanes meter",
            kAudioAggregateDeviceUIDKey: Inventory.ownAggregatePrefix + "meter." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [] as [Any],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tap.uuid.uuidString]],
        ]
        status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        guard status == noErr else { throw Lane.Failure.aggregate(status) }
        status = AudioDeviceCreateIOProcID(aggregateID, meterIOProc, UnsafeMutableRawPointer(state), &procID)
        guard status == noErr, let procID else { throw Lane.Failure.ioProc(status) }
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw Lane.Failure.start(status) }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
                self.procID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }
}

private let meterIOProc: AudioDeviceIOProc = { _, _, input, _, _, _, context in
    guard let context else { return noErr }
    measure(input, into: &context.assumingMemoryBound(to: MeterState.self).pointee)
    return noErr
}

// MARK: - UI side: meter ballistics

/// One channel as a meter shows it, in dBFS.
struct MeterReading: Equatable {
    static let floor: Float = -70

    var rms = MeterReading.floor        // the body of the bar, VU-like
    var peak = MeterReading.floor       // the bar's bright tip, peak programme
    var hold = MeterReading.floor       // the single segment left behind at the last peak
    var holdTime: Double = 0
    var clip: Double = 0                // seconds the clip lamp stays lit

    var isSilent: Bool { peak <= Self.floor && hold <= Self.floor && clip == 0 }

    mutating func update(peak p: Float, rms r: Float, dt: Double) {
        let peakDB = Self.decibels(p), rmsDB = Self.decibels(r)
        let step = Float(dt)
        // Peak: instant attack, falls 20 dB a second (close to a broadcast PPM).
        peak = peakDB >= peak ? peakDB : max(peakDB, peak - 20 * step)
        // RMS: smoothed rise, slower fall: reads like a VU needle.
        rms = rmsDB >= rms ? rms + (rmsDB - rms) * 0.45 : max(rmsDB, rms - 11 * step)
        // Peak hold: sits for 1.6 s, then drops away.
        if peakDB >= hold {
            hold = peakDB; holdTime = 1.6
        } else if holdTime > 0 {
            holdTime -= dt
        } else {
            hold = max(peak, hold - 30 * step)
        }
        // Clip lamp: anything within 0.1 dB of full scale.
        clip = p >= 0.9886 ? 2 : max(0, clip - dt)
    }

    static func decibels(_ x: Float) -> Float {
        x > 0.0000316 ? max(floor, 20 * log10(x)) : floor
    }
}

struct StereoReading: Equatable {
    var left = MeterReading()
    var right = MeterReading()
    var isSilent: Bool { left.isSilent && right.isSilent }
}

/// Drives every meter in the panel at 30 frames a second. Only the meter views observe it, so
/// the rest of the panel doesn't redraw with them.
@MainActor
final class MeterBoard: ObservableObject {
    @Published private(set) var readings: [String: StereoReading] = [:]
    private var timer: Timer?
    private var source: (() -> [String: StereoLevels])?
    private let frame = 1.0 / 30

    func start(_ source: @escaping () -> [String: StereoLevels]) {
        self.source = source
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: frame, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        readings = [:]
    }

    func reading(_ key: String) -> StereoReading { readings[key] ?? StereoReading() }

    private func tick() {
        guard let source else { return }
        let levels = source()
        var next = readings
        for key in Set(levels.keys).union(readings.keys) {
            let l = levels[key] ?? StereoLevels()
            var r = next[key] ?? StereoReading()
            r.left.update(peak: l.peakL, rms: l.rmsL, dt: frame)
            r.right.update(peak: l.peakR, rms: l.rmsR, dt: frame)
            next[key] = (levels[key] == nil && r.isSilent) ? nil : r
        }
        if next != readings { readings = next }
    }
}
