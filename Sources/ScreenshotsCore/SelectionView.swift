import AppKit

enum Geometry {
    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    static func square(_ a: CGPoint, _ p: CGPoint) -> CGPoint {
        let side = max(abs(p.x - a.x), abs(p.y - a.y))
        return CGPoint(x: a.x + (p.x < a.x ? -side : side), y: a.y + (p.y < a.y ? -side : side))
    }

    /// Направление, кратное 45°.
    static func snapped(_ a: CGPoint, _ p: CGPoint) -> CGPoint {
        let len = hypot(p.x - a.x, p.y - a.y), q = CGFloat.pi / 4
        let angle = (atan2(p.y - a.y, p.x - a.x) / q).rounded() * q
        return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
    }

    static func aligned(_ r: CGRect, scale k: CGFloat) -> CGRect {
        let x0 = (r.minX * k).rounded() / k, y0 = (r.minY * k).rounded() / k
        return CGRect(x: x0, y: y0, width: (r.maxX * k).rounded() / k - x0, height: (r.maxY * k).rounded() / k - y0)
    }
}

/// Замороженный экран, на котором выделяют область. Один на монитор.
public final class SelectionView: NSView {
    public var onStart: () -> Void = {}
    public var onCancel: () -> Void = {}
    /// Вырезанный снимок, пикселей на точку, область в координатах этой вьюхи (начало слева сверху).
    public var onSelect: (CGImage, CGFloat, CGRect) -> Void = { _, _, _ in }

    private let shot: CGImage
    private var pixelScale: CGFloat { CGFloat(shot.width) / bounds.width }
    private var anchor: CGPoint?
    private var last = CGPoint.zero
    private var spaceHeld = false
    private var selection = CGRect.zero

    private let backdrop = NSView()
    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let label = NSTextField(labelWithString: "")

    public init(frame: CGRect, shot: CGImage) {
        self.shot = shot
        super.init(frame: frame)
        backdrop.frame = bounds
        backdrop.wantsLayer = true
        backdrop.layer!.contents = shot
        backdrop.layer!.contentsGravity = .resize
        for l in [dim, border] {
            l.frame = bounds
            l.actions = ["path": NSNull(), "fillColor": NSNull()]
            backdrop.layer!.addSublayer(l)
        }
        dim.fillRule = .evenOdd
        border.fillColor = nil
        border.strokeColor = .white
        addSubview(backdrop)

        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.drawsBackground = true
        label.backgroundColor = NSColor.black.withAlphaComponent(0.7)
        label.isHidden = true
        addSubview(label)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func refresh() {
        let path = CGMutablePath()
        path.addRect(bounds)
        border.path = nil
        label.isHidden = anchor == nil
        if anchor != nil {
            let s = selection
            let hole = CGRect(x: s.minX, y: bounds.height - s.maxY, width: s.width, height: s.height)
            path.addRect(hole)
            border.path = CGPath(rect: hole.insetBy(dx: -0.5, dy: -0.5), transform: nil)
            let px = Geometry.aligned(s, scale: pixelScale)
            label.stringValue = " \(Int((px.width * pixelScale).rounded())) × \(Int((px.height * pixelScale).rounded())) "
            label.sizeToFit()
            let y = s.minY - label.frame.height - 6
            label.setFrameOrigin(CGPoint(x: min(s.minX, bounds.width - label.frame.width - 2), y: y < 2 ? s.minY + 6 : y))
        }
        dim.path = path
        dim.fillColor = NSColor.black.withAlphaComponent(anchor == nil ? 0.2 : 0.45).cgColor
    }

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: max(0, min(bounds.width, p.x)), y: max(0, min(bounds.height, p.y)))
    }

    public override func mouseDown(with e: NSEvent) {
        last = point(e)
        anchor = last
        selection = CGRect(origin: last, size: .zero)
        onStart()
        refresh()
    }

    public override func mouseDragged(with e: NSEvent) {
        guard let a = anchor else { return }
        let p = point(e)
        if spaceHeld {
            // Едем целиком и не выходим за экран, чтобы рамка не сплющилась о край.
            let dx = max(-selection.minX, min(bounds.width - selection.maxX, p.x - last.x))
            let dy = max(-selection.minY, min(bounds.height - selection.maxY, p.y - last.y))
            anchor = CGPoint(x: a.x + dx, y: a.y + dy)
            selection = selection.offsetBy(dx: dx, dy: dy)
        } else {
            let end = e.modifierFlags.contains(.shift) ? Geometry.square(a, p) : p
            selection = Geometry.rect(a, end).intersection(bounds)
        }
        last = p
        refresh()
    }

    public override func mouseUp(with e: NSEvent) {
        guard anchor != nil else { return }
        anchor = nil
        let area = Geometry.aligned(selection, scale: pixelScale)
        // Случайный клик: ждём нормального выделения.
        guard area.width >= 3, area.height >= 3,
              let crop = Export.render(shot, scale: pixelScale, selection: area, annotations: []) else { return refresh() }
        onSelect(crop, pixelScale, area)
    }

    public override func mouseMoved(with e: NSEvent) { NSCursor.crosshair.set() }
    public override func rightMouseDown(with e: NSEvent) { onCancel() }
    public override func keyUp(with e: NSEvent) { if e.keyCode == 49 { spaceHeld = false } }
    public override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { onCancel() }
        if e.keyCode == 49 { spaceHeld = true }
    }
}
