// Draws Lanes' app icon at 1024 px: a console-black squircle holding three LED lanes,
// the same marks as the website's favicon. Run via Resources/icon/make-icon.sh.
import AppKit

let S = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

// Body on Apple's icon grid: 824 px square, 100 px margin, with the standard drop shadow.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(white: 0, alpha: 0.32); shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.set(); rgb(0x0B0D0E).setFill(); squircle.fill()
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.saveGraphicsState()
squircle.addClip()
NSGradient(colors: [rgb(0x23272B), rgb(0x0B0D0E)])!.draw(in: body, angle: -90)
// A hairline highlight along the top edge, like a machined faceplate.
rgb(0xFFFFFF, 0.10).setStroke()
let rim = NSBezierPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), xRadius: 184, yRadius: 184); rim.lineWidth = 3; rim.stroke()

// Three lanes, each a row of LED segments: green, then amber, then red, like the meters.
let seg = 46.0, gap = 12.0, h = 92.0, x0 = 228.0  // 10 LEDs span 568 px, centred on 512
let lanes: [(y: Double, lit: Int)] = [(632, 9), (466, 7), (300, 4)]
for lane in lanes {
    for i in 0..<10 {
        let x = x0 + Double(i) * (seg + gap)
        let color: NSColor = i < 6 ? rgb(0x40E073) : (i < 8 ? rgb(0xFFBA14) : rgb(0xFF4236))
        let r = NSRect(x: x, y: lane.y, width: seg, height: h)
        let led = NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9)
        if i < lane.lit {
            NSGraphicsContext.saveGraphicsState()
            let glow = NSShadow(); glow.shadowColor = color.withAlphaComponent(0.75); glow.shadowBlurRadius = 34; glow.shadowOffset = .zero
            glow.set(); color.setFill(); led.fill()
            NSGraphicsContext.restoreGraphicsState()
        } else {
            color.withAlphaComponent(0.14).setFill(); led.fill()
        }
    }
}
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
