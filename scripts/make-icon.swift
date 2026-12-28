// Draws the app icon (a treemap filling the squircle) and writes AppIcon.icns.
// Usage: swift scripts/make-icon.swift <output-dir>
import AppKit

let outputDir = URL(filePath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources")
let iconset = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }

func render(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // macOS icon grid: 824/1024 body, centered, with a soft shadow.
    let inset = s * 100 / 1024
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = body.width * 0.225
    let squircle = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Light squircle: it only shows through the thin joints between the tiles.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(squircle)
    ctx.setFillColor(color(0.97, 0.97, 0.98).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Treemap tiles fill the whole squircle, echoing the Explorer view: outer edges
    // are cut by the squircle itself, inner edges are separated by a light joint.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let gap = max(1, body.width * 0.026)
    let tileRadius = body.width * 0.05
    let bleed = tileRadius * 2
    let tiles: [(CGRect, NSColor)] = [
        (CGRect(x: 0, y: 0, width: 0.58, height: 1), color(0.27, 0.53, 0.97)),
        (CGRect(x: 0.58, y: 0.45, width: 0.42, height: 0.55), color(0.64, 0.40, 0.94)),
        (CGRect(x: 0.58, y: 0, width: 0.24, height: 0.45), color(0.98, 0.60, 0.25)),
        (CGRect(x: 0.82, y: 0.2, width: 0.18, height: 0.25), color(0.22, 0.75, 0.57)),
        (CGRect(x: 0.82, y: 0, width: 0.18, height: 0.2), color(0.94, 0.38, 0.56)),
    ]
    func edge(outer: Bool) -> CGFloat { outer ? -bleed : gap / 2 }
    for (f, fill) in tiles {
        var rect = CGRect(x: body.minX + f.minX * body.width, y: body.minY + f.minY * body.height,
                          width: f.width * body.width, height: f.height * body.height)
        let left = edge(outer: f.minX == 0), right = edge(outer: f.maxX == 1)
        let bottom = edge(outer: f.minY == 0), top = edge(outer: f.maxY == 1)
        rect = CGRect(x: rect.minX + left, y: rect.minY + bottom,
                      width: rect.width - left - right, height: rect.height - bottom - top)
        let path = CGPath(roundedRect: rect, cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let tileGradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: [fill.blended(withFraction: 0.18, of: .white)!.cgColor,
                                               fill.blended(withFraction: 0.08, of: .black)!.cgColor] as CFArray,
                                      locations: [0, 1])!
        ctx.drawLinearGradient(tileGradient, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
        ctx.restoreGState()
    }
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(size: base).write(to: iconset.appending(path: "icon_\(base)x\(base).png"))
    try render(size: base * 2).write(to: iconset.appending(path: "icon_\(base)x\(base)@2x.png"))
}
try render(size: 1024).write(to: outputDir.appending(path: "AppIcon.png"))

let iconutil = Process()
iconutil.executableURL = URL(filePath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", outputDir.appending(path: "AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(iconutil.terminationStatus == 0 ? "AppIcon.icns écrit dans \(outputDir.path)" : "iconutil a échoué")
