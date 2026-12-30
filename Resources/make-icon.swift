// Draws SoundMaxxing's icon (Resources/AppIcon.icns): three speakers on a deep gradient, in the shape of
// a macOS app icon. Run: swift Resources/make-icon.swift  (needs macOS 13 or later)
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.iconset")
try? FileManager.default.removeItem(at: out)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    // macOS icon grid: the shape is 824/1024 of the canvas, corner radius about 185/1024.
    let inset = s * 100 / 1024
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: rect, xRadius: s * 185 / 1024, yRadius: s * 185 / 1024)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 10 / 1024)
    shadow.shadowBlurRadius = s * 24 / 1024
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    NSGradient(colors: [NSColor(red: 0.98, green: 0.30, blue: 0.47, alpha: 1),
                        NSColor(red: 0.47, green: 0.25, blue: 0.95, alpha: 1),
                        NSColor(red: 0.12, green: 0.36, blue: 0.98, alpha: 1)])!.draw(in: shape, angle: -55)
    // Soft rings: sound filling the room.
    NSGraphicsContext.current?.saveGraphicsState()
    shape.addClip()
    for (i, alpha) in [(0, 0.16), (1, 0.11), (2, 0.07)] {
        let r = s * (0.30 + 0.17 * CGFloat(i))
        let ring = NSBezierPath(ovalIn: NSRect(x: s / 2 - r, y: s * 0.44 - r, width: 2 * r, height: 2 * r))
        ring.lineWidth = s * 0.022
        NSColor.white.withAlphaComponent(alpha).setStroke()
        ring.stroke()
    }
    NSGraphicsContext.current?.restoreGraphicsState()
    // Three speakers, the middle one larger.
    let config = NSImage.SymbolConfiguration(pointSize: s * 0.30, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: "hifispeaker.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        for (dx, scale, alpha) in [(-0.235, 0.72, 0.85), (0.235, 0.72, 0.85), (0.0, 1.0, 1.0)] {
            let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
            let origin = NSPoint(x: s / 2 + s * dx - size.width / 2, y: s * 0.43 - size.height / 2)
            symbol.draw(in: NSRect(origin: origin, size: size), from: .zero, operation: .sourceOver, fraction: alpha)
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
print("wrote \(out.path)")
