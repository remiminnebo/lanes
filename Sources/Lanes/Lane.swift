import CoreAudio
import Foundation
import os

let log = Logger(subsystem: "app.lanes", category: "engine")

/// Realtime state shared with the IO thread. Plain memory, no locks: the IO thread adds to the
/// meter and raises the diagnostic peak, the UI reads and clears them. A torn value only
/// nudges a meter.
struct LaneIOState {
    var meter = MeterState()
    var diagnosticPeak: Float = 0
    var cycles: UInt64 = 0
    /// Two Int32 per output buffer: the buffer's first channel within its own device, and that
    /// device's channel count. Lets every device get left and right, not just the first one.
    /// nil: treat all output buffers as one device.
    var outputMap: UnsafeMutablePointer<Int32>?
    var outputMapCount = 0
}

/// One live route: a process tap on an app's processes, mixed down to stereo, inside a private
/// aggregate device made of the target output devices. The first device drives the clock; the
/// HAL resamples the tap and any other device and corrects their clock drift. The IOProc copies
/// the tap's stereo to every device.
///
/// With several devices, the aggregate itself lines them up: it writes each device ahead by that
/// device's reported latency, so Bluetooth (often 200 ms slower than built-in speakers) and the
/// rest play together. Adding "extra latency" to the faster device would make the aggregate
/// write it even earlier, which was measured to put the built-in speakers 0.2 s ahead.
///
/// While the tap runs, the app is muted on its normal output (`mutedWhenTapped`), so its sound
/// comes out of the target devices only.
final class Lane {
    struct Key: Equatable {
        let processes: [AudioObjectID]
        let deviceUIDs: [String]
    }

    enum Failure: Error, CustomStringConvertible {
        case tap(OSStatus), aggregate(OSStatus), ioProc(OSStatus), start(OSStatus), format(String)
        var description: String {
            switch self {
            case .tap(let s): return "Couldn't tap the app (\(s.fourCC))"
            case .aggregate(let s): return "Couldn't open the device (\(s.fourCC))"
            case .ioProc(let s): return "Couldn't attach to the device (\(s.fourCC))"
            case .start(let s): return "Couldn't start audio (\(s.fourCC))"
            case .format(let s): return s
            }
        }
    }

    let key: Key
    let bundleID: String
    private(set) var sampleRate: Double = 0
    let io: UnsafeMutablePointer<LaneIOState>

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    init(bundleID: String, processes: [AudioObjectID], deviceUIDs: [String]) throws {
        self.key = Key(processes: processes, deviceUIDs: deviceUIDs)
        self.bundleID = bundleID
        self.io = .allocate(capacity: 1)
        io.initialize(to: LaneIOState())
        do {
            try start()
        } catch {
            stop()
            throw error
        }
    }

    deinit {
        stop()
        io.pointee.outputMap?.deallocate()
        io.deallocate()
    }

    /// The app's stereo level since the last call.
    func takeLevels() -> StereoLevels {
        withUnsafeMutablePointer(to: &io.pointee.meter) { StereoLevels(taking: $0) }
    }

    var cycles: UInt64 { io.pointee.cycles }

    /// For the diagnostics log: IO cycles so far, the loudest sample since the last call, and
    /// each target device's sample rate.
    func diagnostics() -> (cycles: UInt64, peak: Float, deviceRates: [Double]) {
        let peak = io.pointee.diagnosticPeak
        io.pointee.diagnosticPeak = 0
        let rates = key.deviceUIDs.map { uid in
            CA.deviceID(forUID: uid).map { CA.value($0, kAudioDevicePropertyNominalSampleRate, default: Float64(0)) } ?? 0
        }
        return (io.pointee.cycles, peak, rates)
    }

    /// A device's total output delay in seconds: what it reports, plus its safety offset and
    /// stream latency.
    static func outputLatency(of device: AudioObjectID) -> Double {
        let out = kAudioObjectPropertyScopeOutput
        let rate = CA.value(device, kAudioDevicePropertyNominalSampleRate, default: Float64(0))
        guard rate > 0 else { return 0 }
        let stream = CA.ids(device, kAudioDevicePropertyStreams, scope: out).first
        let frames = CA.value(device, kAudioDevicePropertyLatency, scope: out, default: UInt32(0))
            + CA.value(device, kAudioDevicePropertySafetyOffset, scope: out, default: UInt32(0))
            + (stream.map { CA.value($0, kAudioStreamPropertyLatency, default: UInt32(0)) } ?? 0)
        return Double(frames) / rate
    }

    private func start() throws {
        // 1. Tap the app's processes. Private: only Lanes sees it. Muted: the app goes quiet
        //    on its own device for as long as we read from the tap.
        let tap = CATapDescription(stereoMixdownOfProcesses: key.processes)
        tap.uuid = UUID()
        tap.name = "Lanes · \(bundleID)"
        tap.isPrivate = true
        tap.muteBehavior = .mutedWhenTapped
        var status = AudioHardwareCreateProcessTap(tap, &tapID)
        guard status == noErr else { throw Failure.tap(status) }

        // 2. A private aggregate: the target devices' outputs, clocked by the first one, plus the
        //    tap as input with drift compensation (the tap runs on the app's original device clock).
        let devices = key.deviceUIDs.compactMap { uid in CA.deviceID(forUID: uid).map { (uid: uid, id: $0) } }
        guard !devices.isEmpty else { throw Failure.format("Device not connected") }

        let latencies = devices.map { Lane.outputLatency(of: $0.id) }   // for the log
        let subDevices: [[String: Any]] = devices.enumerated().map { i, device in
            i == 0 ? [kAudioSubDeviceUIDKey: device.uid]
                   : [kAudioSubDeviceUIDKey: device.uid, kAudioSubDeviceDriftCompensationKey: true]
        }

        let aggregateUID = Inventory.ownAggregatePrefix + UUID().uuidString
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Lanes · \(bundleID)",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: devices[0].uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: subDevices,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tap.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        guard status == noErr else { throw Failure.aggregate(status) }

        let inputs = CA.ids(aggregateID, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        let outputs = CA.ids(aggregateID, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        for stream in inputs + outputs {
            guard let f = CA.streamFormat(stream) else { continue }
            let isFloat32 = f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
            guard isFloat32 else { throw Failure.format("Unsupported device format") }
        }
        guard !outputs.isEmpty else { throw Failure.format("Device has no outputs") }
        sampleRate = CA.value(aggregateID, kAudioDevicePropertyNominalSampleRate, default: Float64(0))
        buildOutputMap(devices: devices.map(\.id), aggregateOutputs: outputs.count)

        // 3. The IOProc.
        status = AudioDeviceCreateIOProcID(aggregateID, laneIOProc, UnsafeMutableRawPointer(io), &procID)
        guard status == noErr, let procID else { throw Failure.ioProc(status) }

        // 4. Use only the tap's input streams (they come after the devices' own). The devices'
        //    inputs (the microphone on AirPods and most headsets) stay off, so Bluetooth doesn't
        //    drop to headset quality.
        let deviceInputCount = devices.reduce(0) {
            $0 + CA.ids($1.id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).count
        }
        if deviceInputCount > 0, inputs.count > deviceInputCount {
            setInputStreamUsage(procID: procID, total: inputs.count, enabledFrom: deviceInputCount)
        }

        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw Failure.start(status) }

        let delays = zip(devices, latencies).map { "\($0.uid) \(Int($1 * 1000)) ms" }.joined(separator: ", ")
        let lead = CA.value(aggregateID, kAudioDevicePropertySafetyOffset, scope: kAudioObjectPropertyScopeOutput, default: UInt32(0))
        log.info("lane up: \(self.bundleID, privacy: .public) → [\(delays, privacy: .public)] · \(self.key.processes.count) processes · \(inputs.count) in / \(outputs.count) out streams · \(self.sampleRate) Hz · writes \(lead) frames ahead")
    }

    /// The aggregate lists its output streams device by device, in sub-device order. Record,
    /// for each, where it sits inside its own device so the IOProc can give every device L and R.
    private func buildOutputMap(devices: [AudioObjectID], aggregateOutputs: Int) {
        var map: [Int32] = []
        for device in devices {
            let counts = CA.ids(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput).map {
                Int32(CA.streamFormat($0)?.mChannelsPerFrame ?? 0)
            }
            let total = counts.reduce(0, +)
            var offset: Int32 = 0
            for n in counts {
                map += [offset, total]
                offset += n
            }
        }
        guard map.count / 2 == aggregateOutputs else {
            log.error("output map skipped: \(map.count / 2) device streams vs \(aggregateOutputs) aggregate streams")
            return
        }
        let buffer = UnsafeMutablePointer<Int32>.allocate(capacity: map.count)
        buffer.initialize(from: map, count: map.count)
        io.pointee.outputMap = buffer
        io.pointee.outputMapCount = map.count / 2
    }

    private func setInputStreamUsage(procID: AudioDeviceIOProcID, total: Int, enabledFrom first: Int) {
        // AudioHardwareIOProcStreamUsage is variable length: { void* mIOProc; UInt32 n; UInt32 on[n] }.
        let size = MemoryLayout<UnsafeRawPointer>.size + MemoryLayout<UInt32>.size * (1 + total)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { raw.deallocate() }
        raw.storeBytes(of: unsafeBitCast(procID, to: UnsafeRawPointer.self), as: UnsafeRawPointer.self)
        raw.storeBytes(of: UInt32(total), toByteOffset: 8, as: UInt32.self)
        for i in 0..<total {
            raw.storeBytes(of: UInt32(i >= first ? 1 : 0), toByteOffset: 12 + 4 * i, as: UInt32.self)
        }
        var addr = CA.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        let status = AudioObjectSetPropertyData(aggregateID, &addr, 0, nil, UInt32(size), raw)
        if status != noErr {
            log.error("stream usage not set: \(status.fourCC, privacy: .public)")
        }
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
            log.info("lane down: \(self.bundleID, privacy: .public)")
        }
    }
}

// MARK: - Realtime

/// Runs on the HAL's IO thread: no allocation, no locks, no Objective-C.
private let laneIOProc: AudioDeviceIOProc = { _, _, input, _, output, _, context in
    guard let context else { return noErr }
    let state = context.assumingMemoryBound(to: LaneIOState.self)
    measure(input, into: &state.pointee.meter)
    let peak = mix(input: input, output: output, map: state.pointee.outputMap, mapCount: state.pointee.outputMapCount)
    state.pointee.cycles &+= 1
    if peak > state.pointee.diagnosticPeak { state.pointee.diagnosticPeak = peak }
    return noErr
}

/// Copies float32 input channels to float32 output channels, device by device: each device's
/// first two channels get left and right. Input buffers switched off by stream usage arrive with
/// a NULL pointer and are skipped. Stereo to a mono device is averaged; extra channels on
/// surround devices stay silent.
private func mix(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>,
                 map: UnsafeMutablePointer<Int32>?, mapCount: Int) -> Float {
    let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    let outs = UnsafeMutableAudioBufferListPointer(output)

    var inChannels = 0
    var inFrames = Int.max
    for b in ins where b.mData != nil && b.mNumberChannels > 0 {
        inChannels += Int(b.mNumberChannels)
        inFrames = min(inFrames, Int(b.mDataByteSize) / (4 * Int(b.mNumberChannels)))
    }
    var outChannels = 0
    for b in outs { outChannels += Int(b.mNumberChannels) }

    // Finds the buffer and interleave stride holding a given input channel.
    func source(_ channel: Int) -> (UnsafePointer<Float>, Int)? {
        var base = 0
        for b in ins where b.mData != nil && b.mNumberChannels > 0 {
            let n = Int(b.mNumberChannels)
            if channel < base + n {
                return (UnsafePointer(b.mData!.assumingMemoryBound(to: Float.self)).advanced(by: channel - base), n)
            }
            base += n
        }
        return nil
    }

    var peak: Float = 0
    var outBase = 0
    for i in 0..<outs.count {
        let b = outs[i]
        let n = Int(b.mNumberChannels)
        defer { outBase += n }
        // Where this buffer sits inside its device, and how many channels that device has.
        let (deviceBase, deviceChannels) = map != nil && i < mapCount
            ? (Int(map![2 * i]), Int(map![2 * i + 1]))
            : (outBase, outChannels)
        guard let data = b.mData, n > 0 else { continue }
        memset(data, 0, Int(b.mDataByteSize))
        guard inChannels > 0 else { continue }
        let out = data.assumingMemoryBound(to: Float.self)
        let frames = min(Int(b.mDataByteSize) / (4 * n), inFrames)

        for c in 0..<n {
            let channel = deviceBase + c
            if deviceChannels == 1, inChannels >= 2, let (l, ls) = source(0), let (r, rs) = source(1) {
                for f in 0..<frames {
                    let s = 0.5 * (l[f * ls] + r[f * rs])
                    out[f * n + c] = s
                    peak = max(peak, abs(s))
                }
            } else if let (src, stride) = source(inChannels == 1 ? 0 : channel) {
                for f in 0..<frames {
                    let s = src[f * stride]
                    out[f * n + c] = s
                    peak = max(peak, abs(s))
                }
            }
        }
    }
    return peak
}
