// Draws the app icon (original artwork): a click wheel with a music note and three
// "note" dots on the ring. Usage: swift tools/make_icon.swift Resources/AppIcon.icns
import AppKit

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // macOS-style rounded square with margin
    let inset = s * 0.1, r = s * 0.8
    let tile = CGRect(x: inset, y: inset, width: r, height: r)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: r * 0.225, cornerHeight: r * 0.225, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                  color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(tilePath); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: [NSColor(red: 0.16, green: 0.10, blue: 0.32, alpha: 1).cgColor,
                                 NSColor(red: 0.05, green: 0.04, blue: 0.12, alpha: 1).cgColor] as CFArray,
                        locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])

    // click wheel
    let c = CGPoint(x: s / 2, y: s / 2), outer = r * 0.36, ringW = r * 0.15
    ctx.setLineWidth(ringW)
    ctx.setStrokeColor(NSColor(white: 0.92, alpha: 1).cgColor)
    ctx.addArc(center: c, radius: outer - ringW / 2, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    // three note dots on the ring (rhythm lanes)
    let dotR = ringW * 0.34
    let lanes: [(CGFloat, NSColor)] = [(150, .systemPink), (90, .systemYellow), (30, .systemTeal)]
    for (deg, col) in lanes {
        let a = deg * .pi / 180
        let p = CGPoint(x: c.x + cos(a) * (outer - ringW / 2), y: c.y + sin(a) * (outer - ringW / 2))
        ctx.setFillColor(col.cgColor)
        ctx.fillEllipse(in: CGRect(x: p.x - dotR, y: p.y - dotR, width: dotR * 2, height: dotR * 2))
    }

    // centre button with a music note
    let btn = outer - ringW - r * 0.03
    let g2 = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: [NSColor(red: 1.0, green: 0.45, blue: 0.25, alpha: 1).cgColor,
                                 NSColor(red: 0.85, green: 0.20, blue: 0.55, alpha: 1).cgColor] as CFArray,
                        locations: [0, 1])!
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - btn, y: c.y - btn, width: btn * 2, height: btn * 2)); ctx.clip()
    ctx.drawLinearGradient(g2, start: CGPoint(x: c.x, y: c.y + btn), end: CGPoint(x: c.x, y: c.y - btn), options: [])
    ctx.restoreGState()
    let note = NSAttributedString(string: "♪", attributes: [
        .font: NSFont.systemFont(ofSize: btn * 1.35, weight: .bold),
        .foregroundColor: NSColor.white])
    let ns = note.size()
    note.draw(at: CGPoint(x: c.x - ns.width / 2 - btn * 0.04, y: c.y - ns.height / 2 + btn * 0.02))
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try render(1024).write(to: out.deletingPathExtension().appendingPathExtension("png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", out.path]
try p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")
