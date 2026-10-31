// Draws the Fingers app icon (three fingertips on a trackpad) and writes AppIcon.icns.
// Usage: swift scripts/make-icon.swift <output.icns>
import AppKit

let output = CommandLine.arguments.dropFirst().first ?? "AppIcon.icns"
let work = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Fingers.iconset")
try? FileManager.default.removeItem(at: work)
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws on a 1024×1024 canvas scaled to `size` pixels.
func render(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

    // macOS icon grid: 824pt rounded square centred on the canvas.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.35))
    ctx.addPath(tile)
    ctx.setFillColor(color(0x1B1D22))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: nil, colors: [color(0x353943), color(0x16181C)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // The trackpad surface.
    let pad = CGPath(roundedRect: CGRect(x: 212, y: 300, width: 600, height: 424), cornerWidth: 56, cornerHeight: 56, transform: nil)
    ctx.addPath(pad)
    ctx.setFillColor(color(0x4A4F5A, 0.55))
    ctx.fillPath()
    ctx.addPath(pad)
    ctx.setStrokeColor(color(0xFFFFFF, 0.12))
    ctx.setLineWidth(4)
    ctx.strokePath()

    // Three fingertips, each with a soft glow.
    for (x, y, r) in [(380.0, 560.0, 58.0), (548.0, 610.0, 48.0), (660.0, 470.0, 40.0)] {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 60, color: color(0xFF7A2F, 0.85))
        ctx.setFillColor(color(0xFF7A2F))
        ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        ctx.restoreGState()
        ctx.setFillColor(color(0xFFD2B3, 0.9))
        ctx.fillEllipse(in: CGRect(x: x - r * 0.45, y: y - r * 0.2, width: r * 0.7, height: r * 0.7))
    }
    ctx.restoreGState()

    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: work.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: work.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", work.path, "-o", output]
try iconutil.run()
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
