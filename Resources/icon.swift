// swift Resources/icon.swift <каталог.iconset> — рисует иконку приложения.
import AppKit
let dir = CommandLine.arguments[1]
for (pt, k) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let n = CGFloat(pt * k)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(n), pixelsHigh: Int(n), bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let r = CGRect(x: 0, y: 0, width: n, height: n).insetBy(dx: n * 0.1, dy: n * 0.1)
    NSGradient(starting: NSColor(srgbRed: 1, green: 0.42, blue: 0.33, alpha: 1), ending: NSColor(srgbRed: 0.88, green: 0.13, blue: 0.2, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: r, xRadius: n * 0.18, yRadius: n * 0.18), angle: -90)
    let frame = NSBezierPath(roundedRect: r.insetBy(dx: n * 0.11, dy: n * 0.11), xRadius: n * 0.03, yRadius: n * 0.03)
    frame.lineWidth = n * 0.022
    frame.setLineDash([n * 0.06, n * 0.04], count: 2, phase: 0)
    NSColor.white.withAlphaComponent(0.75).setStroke()
    frame.stroke()
    let conf = NSImage.SymbolConfiguration(pointSize: n * 0.34, weight: .semibold).applying(.init(paletteColors: [.white]))
    let s = NSImage(systemSymbolName: "scissors", accessibilityDescription: nil)!.withSymbolConfiguration(conf)!
    s.draw(in: CGRect(x: (n - s.size.width) / 2, y: (n - s.size.height) / 2, width: s.size.width, height: s.size.height))
    try! rep.representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: "\(dir)/icon_\(pt)x\(pt)\(k == 2 ? "@2x" : "").png"))
}
