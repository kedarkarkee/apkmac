// Renders the ApkMac app icon into an .iconset directory.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // macOS squircle-ish tile with margin.
    let inset = s * 0.1
    let tile = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    NSGradient(starting: NSColor(red: 0.27, green: 0.85, blue: 0.53, alpha: 1),
               ending: NSColor(red: 0.05, green: 0.55, blue: 0.38, alpha: 1))!.draw(in: path, angle: -90)

    // A friendly robot head.
    NSColor.white.setFill()
    let headW = tile.width * 0.56, headH = tile.height * 0.30
    let head = NSRect(x: tile.midX - headW / 2, y: tile.minY + tile.height * 0.30, width: headW, height: headH)
    let dome = NSBezierPath()
    dome.move(to: NSPoint(x: head.minX, y: head.minY))
    dome.appendArc(withCenter: NSPoint(x: head.midX, y: head.minY), radius: headW / 2, startAngle: 180, endAngle: 0, clockwise: true)
    dome.close()
    dome.fill()
    // antennae
    for side in [-1.0, 1.0] {
        let a = NSBezierPath()
        a.lineWidth = s * 0.025
        a.lineCapStyle = .round
        let base = NSPoint(x: head.midX + side * headW * 0.22, y: head.minY + headW * 0.42)
        a.move(to: base)
        a.line(to: NSPoint(x: base.x + side * headW * 0.12, y: base.y + headW * 0.16))
        NSColor.white.setStroke()
        a.stroke()
    }
    // eyes
    NSColor(red: 0.05, green: 0.55, blue: 0.38, alpha: 1).setFill()
    for side in [-1.0, 1.0] {
        let r = headW * 0.05
        NSBezierPath(ovalIn: NSRect(x: head.midX + side * headW * 0.2 - r, y: head.minY + headW * 0.2 - r, width: 2 * r, height: 2 * r)).fill()
    }
    // play badge
    NSColor.white.setFill()
    let br = tile.width * 0.13
    let badgeCenter = NSPoint(x: tile.midX, y: tile.minY + tile.height * 0.18)
    let tri = NSBezierPath()
    tri.move(to: NSPoint(x: badgeCenter.x - br * 0.6, y: badgeCenter.y + br * 0.7))
    tri.line(to: NSPoint(x: badgeCenter.x + br * 0.8, y: badgeCenter.y))
    tri.line(to: NSPoint(x: badgeCenter.x - br * 0.6, y: badgeCenter.y - br * 0.7))
    tri.close()
    tri.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
