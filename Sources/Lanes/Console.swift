import SwiftUI

// The mixing-desk pieces: LED bar meters, a fader, a mute key, and the output strip that holds
// them. Each output is drawn as a small piece of hardware: a dark inset panel, the way a
// desk's meter bridge sits apart from the surface around it.

// MARK: - Scale

/// Meter scale in dBFS. Like a desk's meter, it spends most of its length on the top 24 dB,
/// where music lives, and squeezes the quiet end.
enum MeterScale {
    private static let marks: [(db: Float, x: Float)] = [
        (-60, 0), (-48, 0.1), (-36, 0.2), (-24, 0.34), (-18, 0.44),
        (-12, 0.58), (-9, 0.67), (-6, 0.77), (-3, 0.88), (0, 1),
    ]
    static let labels: [Float] = [-48, -36, -24, -18, -12, -6, -3, 0]

    static func position(_ db: Float) -> Float {
        guard db > marks[0].db else { return 0 }
        for i in 1..<marks.count where db <= marks[i].db {
            let a = marks[i - 1], b = marks[i]
            return a.x + (db - a.db) / (b.db - a.db) * (b.x - a.x)
        }
        return 1
    }

    static func decibels(at x: Float) -> Float {
        guard x > 0 else { return marks[0].db }
        for i in 1..<marks.count where x <= marks[i].x {
            let a = marks[i - 1], b = marks[i]
            return a.db + (x - a.x) / (b.x - a.x) * (b.db - a.db)
        }
        return 0
    }
}

enum LED {
    static let green = Color(red: 0.25, green: 0.88, blue: 0.45)
    static let amber = Color(red: 1.0, green: 0.73, blue: 0.08)
    static let red = Color(red: 1.0, green: 0.26, blue: 0.21)
    static let panel = Color(red: 0.045, green: 0.05, blue: 0.055)
    static let ink = Color.white.opacity(0.42)

    /// Green to -18 dBFS, amber to -6, red above: the usual digital-desk zones.
    static func color(_ db: Float) -> Color { db < -18 ? green : db < -6 ? amber : red }
}

// MARK: - Meter

/// A stereo LED bar meter. The fully lit body is the RMS level (how loud it sounds), the
/// half-lit tip runs up to the peak, one segment stays behind as the peak hold, and a red lamp
/// at the end of each row catches clipping.
struct LEDMeter: View {
    enum Style { case full, compact }

    let reading: StereoReading
    let style: Style

    var body: some View {
        Canvas { ctx, size in
            switch style {
            case .full: drawFull(ctx, size)
            case .compact: drawCompact(ctx, size)
            }
        }
        .frame(height: style == .full ? 30 : 7)
        .frame(width: style == .compact ? 44 : nil)
        .accessibilityElement()
        .accessibilityLabel("Level")
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        let db = max(reading.left.peak, reading.right.peak)
        return db <= MeterReading.floor ? "Silent" : "Peak \(Int(db.rounded())) decibels"
    }

    private func drawFull(_ ctx: GraphicsContext, _ size: CGSize) {
        let gutter: CGFloat = 11, lampSpace: CGFloat = 10
        let width = size.width - gutter - lampSpace
        let rowHeight: CGFloat = 5, rowGap: CGFloat = 3
        let rows: [(String, MeterReading, CGFloat)] = [("L", reading.left, 0), ("R", reading.right, rowHeight + rowGap)]

        // Glow first, under the crisp segments: lit LEDs bleed a little light, as real ones do.
        ctx.drawLayer { glow in
            glow.addFilter(.blur(radius: 2.2))
            glow.opacity = 0.6
            for (_, r, y) in rows {
                drawSegments(glow, reading: r, x: gutter, y: y, width: width, height: rowHeight, count: 36, litOnly: true)
            }
        }
        for (label, r, y) in rows {
            ctx.draw(Text(label).font(.system(size: 7, weight: .semibold, design: .monospaced)).foregroundColor(LED.ink),
                     at: CGPoint(x: 3.5, y: y + rowHeight / 2))
            drawSegments(ctx, reading: r, x: gutter, y: y, width: width, height: rowHeight, count: 36, litOnly: false)
            let lamp = Path(roundedRect: CGRect(x: size.width - 6, y: y, width: 6, height: rowHeight), cornerRadius: 1.2)
            ctx.fill(lamp, with: .color(r.clip > 0 ? LED.red : LED.red.opacity(0.16)))
        }

        // dB scale under the rows. Minus signs dropped, as on hardware: it's all below zero.
        let labelY = rowHeight * 2 + rowGap + 8
        for db in MeterScale.labels {
            let x = gutter + CGFloat(MeterScale.position(db)) * width
            let text = Text(db == 0 ? "0" : "\(Int(-db))")
                .font(.system(size: 7, weight: .medium, design: .monospaced))
                .foregroundColor(db >= -6 ? LED.red.opacity(0.7) : LED.ink)
            ctx.draw(text, at: CGPoint(x: min(x, gutter + width - 3), y: labelY))
        }
    }

    private func drawCompact(_ ctx: GraphicsContext, _ size: CGSize) {
        let rowHeight: CGFloat = 2.5
        drawSegments(ctx, reading: reading.left, x: 0, y: 0, width: size.width, height: rowHeight, count: 14, litOnly: false, unlit: .primary)
        drawSegments(ctx, reading: reading.right, x: 0, y: rowHeight + 2, width: size.width, height: rowHeight, count: 14, litOnly: false, unlit: .primary)
    }

    private func drawSegments(_ ctx: GraphicsContext, reading r: MeterReading, x: CGFloat, y: CGFloat,
                              width: CGFloat, height: CGFloat, count: Int, litOnly: Bool, unlit: Color? = nil) {
        let gap: CGFloat = count > 20 ? 1.2 : 1
        let segment = (width - gap * CGFloat(count - 1)) / CGFloat(count)
        let rms = MeterScale.position(r.rms), peak = MeterScale.position(r.peak)
        let holdIndex = r.hold > MeterReading.floor + 1 ? min(count - 1, Int(MeterScale.position(r.hold) * Float(count))) : -1

        for i in 0..<count {
            let lower = Float(i) / Float(count), upper = Float(i + 1) / Float(count)
            let color = LED.color(MeterScale.decibels(at: (lower + upper) / 2))
            let brightness: Double
            if upper <= rms + 0.001 || i == holdIndex { brightness = 1 }
            else if lower < peak { brightness = 0.5 }
            else { brightness = 0 }
            if litOnly && brightness == 0 { continue }

            let rect = CGRect(x: x + CGFloat(i) * (segment + gap), y: y, width: segment, height: height)
            let path = Path(roundedRect: rect, cornerRadius: min(1, height / 3))
            if brightness > 0 {
                ctx.fill(path, with: .color(color.opacity(brightness)))
            } else if let unlit {
                ctx.fill(path, with: .color(unlit.opacity(0.12)))
            } else {
                ctx.fill(path, with: .color(color.opacity(0.11)))
            }
        }
    }
}

/// A meter fed by the board. Only these views observe the board, so only they redraw 30 times
/// a second.
struct LiveMeter: View {
    @EnvironmentObject private var board: MeterBoard
    let key: String
    let style: LEDMeter.Style

    var body: some View {
        LEDMeter(reading: board.reading(key), style: style)
    }
}

// MARK: - Fader

/// A horizontal console fader: a groove, a scale, and a grey cap with a centre line.
/// Drag anywhere on it, or use the arrow keys through accessibility.
struct Fader: View {
    let value: Float
    let enabled: Bool
    let onChange: (Float) -> Void

    private let capWidth: CGFloat = 11

    var body: some View {
        GeometryReader { geo in
            let travel = geo.size.width - capWidth
            let x = capWidth / 2 + CGFloat(value) * travel
            let mid = geo.size.height / 2
            ZStack(alignment: .topLeading) {
                // Scale ticks, every tenth; longer at 0, half and full.
                Path { p in
                    for i in 0...10 {
                        let tx = capWidth / 2 + travel * CGFloat(i) / 10
                        let long = i % 5 == 0
                        p.move(to: CGPoint(x: tx, y: mid + 5))
                        p.addLine(to: CGPoint(x: tx, y: mid + (long ? 9 : 7)))
                    }
                }
                .stroke(LED.ink.opacity(0.7), lineWidth: 0.75)

                Capsule().fill(Color.black.opacity(0.75))
                    .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 0.5))
                    .frame(width: travel + 2, height: 3)
                    .offset(x: capWidth / 2 - 1, y: mid - 1.5)
                Capsule().fill(Color.white.opacity(enabled ? 0.35 : 0.1))
                    .frame(width: max(0, x - capWidth / 2), height: 1.5)
                    .offset(x: capWidth / 2, y: mid - 0.75)

                if enabled {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(LinearGradient(colors: [Color(white: 0.95), Color(white: 0.78), Color(white: 0.6)],
                                             startPoint: .top, endPoint: .bottom))
                        .overlay(Rectangle().fill(Color.black.opacity(0.7)).frame(width: 1.5, height: 11))
                        .overlay(RoundedRectangle(cornerRadius: 2.5).stroke(Color.black.opacity(0.4), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
                        .frame(width: capWidth, height: 18)
                        .offset(x: x - capWidth / 2, y: mid - 9)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                guard enabled else { return }
                onChange(Float(max(0, min(1, (g.location.x - capWidth / 2) / travel))))
            })
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: onChange(min(1, value + 0.05))
            case .decrement: onChange(max(0, value - 0.05))
            @unknown default: break
            }
        }
    }
}

// MARK: - Mute

struct MuteKey: View {
    let muted: Bool
    let enabled: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Text("M")
                .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                .frame(width: 18, height: 15)
                .foregroundStyle(muted ? Color.black : Color.secondary)
                .background(RoundedRectangle(cornerRadius: 3.5).fill(muted ? LED.amber : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: 3.5).stroke(muted ? Color.clear : Color.secondary.opacity(0.45), lineWidth: 0.75))
                .shadow(color: muted ? LED.amber.opacity(0.6) : .clear, radius: 3)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(muted ? "Unmute" : "Mute")
        .accessibilityLabel(muted ? "Unmute" : "Mute")
    }
}

// MARK: - Output strip

/// One output device: name, level readout and mute on top; meter bridge and fader below in a
/// dark panel.
struct OutputStrip: View {
    let device: OutputDevice
    let volume: DeviceVolume?
    let isSystemOutput: Bool
    let setVolume: (Float) -> Void
    let toggleMute: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: device.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(device.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                if isSystemOutput {
                    Text("SYSTEM")
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4).padding(.vertical, 1.5)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.5), lineWidth: 0.75))
                }
                Spacer(minLength: 6)
                readout
                MuteKey(muted: volume?.muted ?? false, enabled: volume?.canMute ?? false, toggle: toggleMute)
            }
            VStack(spacing: 4) {
                LiveMeter(key: "dev:" + device.uid, style: .full)
                    .opacity(volume?.muted == true ? 0.3 : 1)
                Rectangle().fill(Color.white.opacity(0.06)).frame(height: 0.5)
                Fader(value: volume?.scalar ?? 0, enabled: volume != nil, onChange: setVolume)
            }
            .padding(.horizontal, 8).padding(.top, 7).padding(.bottom, 2)
            .background(RoundedRectangle(cornerRadius: 7).fill(LED.panel))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.07), lineWidth: 0.75))
            .environment(\.colorScheme, .dark)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    private var readout: some View {
        Group {
            if let volume {
                if volume.muted {
                    Text("MUTED").foregroundStyle(LED.amber)
                } else if let db = volume.decibels {
                    Text(db <= -100 ? "−∞ dB" : String(format: "%@%.1f dB", db < 0 ? "−" : "", abs(db)))
                } else {
                    Text("\(Int((volume.scalar * 100).rounded()))%")
                }
            } else {
                Text("Fixed").foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
        .foregroundStyle(.secondary)
    }
}
