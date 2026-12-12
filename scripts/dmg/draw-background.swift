// Draws the DMG window background: the site's aluminium, the app icon's place on the left,
// Applications on the right, and an LED lane carrying one into the other.
// Usage: draw-background <out.png> <scale>   (scale 1 → 640×400, 2 → 1280×800)
import AppKit

let scale = Double(CommandLine.arguments[2])!
let W = 640.0, H = 400.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: W, height: H)   // draw in points; the bitmap carries the scale
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
// Finder positions icons from the top-left; AppKit draws from the bottom-left.
func top(_ y: Double) -> Double { H - y }

rgb(0xE3E4E6).setFill()
NSRect(x: 0, y: 0, width: W, height: H).fill()

// The lane between the two icons (icon centres at x 180 and 460, y 180).
let segW = 9.0, gap = 4.0, segH = 14.0, count = 9
let laneWidth = Double(count) * segW + Double(count - 1) * gap
let x0 = 320 - laneWidth / 2, y = top(180) - segH / 2
for i in 0..<count {
    let r = NSRect(x: x0 + Double(i) * (segW + gap), y: y, width: segW, height: segH)
    let led = NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2)
    // Brighter toward Applications, like a level rising.
    let a = 0.25 + 0.75 * Double(i) / Double(count - 1)
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow(); glow.shadowColor = rgb(0x40E073, CGFloat(a * 0.6)); glow.shadowBlurRadius = 6; glow.shadowOffset = .zero
    glow.set(); rgb(0x2FC862, CGFloat(a)).setFill(); led.fill()
    NSGraphicsContext.restoreGraphicsState()
}

let caption = "Drag Lanes into Applications" as NSString
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont(name: "DINAlternate-Bold", size: 15) ?? NSFont.boldSystemFont(ofSize: 15),
    .foregroundColor: NSColor(white: 0, alpha: 0.55),
    .kern: 0.2,
]
let size = caption.size(withAttributes: attrs)
caption.draw(at: NSPoint(x: (W - size.width) / 2, y: top(318)), withAttributes: attrs)

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
