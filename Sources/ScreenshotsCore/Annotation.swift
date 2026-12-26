import AppKit

public enum Tool: String, CaseIterable {
    case select, rect, oval, arrow, text, callout
}

/// Пометка. Координаты — точки экрана, начало слева сверху.
/// rect/oval: углы a и b. arrow: хвост a, остриё b. text: левый верхний угол a.
/// callout: центр подписи a, остриё b.
public struct Annotation: Equatable {
    public var kind: Tool
    public var a: CGPoint
    public var b: CGPoint
    public var text = ""
    public var color: NSColor
    public var width: CGFloat
    public var fontSize: CGFloat
    public var outline: Bool

    public init(kind: Tool, a: CGPoint, b: CGPoint, text: String = "", color: NSColor, width: CGFloat, fontSize: CGFloat, outline: Bool) {
        self.kind = kind; self.a = a; self.b = b; self.text = text
        self.color = color; self.width = width; self.fontSize = fontSize; self.outline = outline
    }

    public var hasText: Bool { kind == .text || kind == .callout }
    public var frame: CGRect { CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)) }
    var font: NSFont { .systemFont(ofSize: fontSize, weight: .bold) }

    public var textRect: CGRect {
        let probe = text.isEmpty ? " " : (text.hasSuffix("\n") ? text + " " : text)
        let s = NSAttributedString(string: probe, attributes: [.font: font])
            .boundingRect(with: CGSize(width: 1e5, height: 1e5), options: .usesLineFragmentOrigin).size
        let size = CGSize(width: ceil(s.width), height: ceil(s.height))
        if kind == .callout {
            return CGRect(x: a.x - size.width / 2, y: a.y - size.height / 2, width: size.width, height: size.height)
        }
        return CGRect(origin: a, size: size)
    }

    public mutating func move(by d: CGSize) {
        a.x += d.width; a.y += d.height
        b.x += d.width; b.y += d.height
    }

    /// Сдвинуть подпись внутрь области, если она там помещается: иначе край текста обрежется.
    mutating func pullText(into area: CGRect) {
        let r = textRect, inner = area.insetBy(dx: 4, dy: 4)
        if r.width <= inner.width { a.x += max(0, inner.minX - r.minX) - max(0, r.maxX - inner.maxX) }
        if r.height <= inner.height { a.y += max(0, inner.minY - r.minY) - max(0, r.maxY - inner.maxY) }
    }

    // MARK: Попадание мышью

    /// Точки, за которые можно тянуть; writable-пара к `setHandle`.
    var handles: [CGPoint] {
        switch kind {
        case .rect, .oval: return [a, b, CGPoint(x: a.x, y: b.y), CGPoint(x: b.x, y: a.y)]
        case .arrow: return [a, b]
        case .callout: return [b]
        case .text, .select: return []
        }
    }

    mutating func setHandle(_ i: Int, to p: CGPoint) {
        switch (kind, i) {
        case (.callout, _): b = p
        case (_, 0): a = p
        case (_, 1): b = p
        case (_, 2): a.x = p.x; b.y = p.y
        default: b.x = p.x; a.y = p.y
        }
    }

    func hit(_ p: CGPoint) -> Bool {
        let slop = max(6, width)
        switch kind {
        case .rect: return frame.insetBy(dx: -slop, dy: -slop).contains(p) && !frame.insetBy(dx: slop, dy: slop).contains(p)
        case .oval:
            return CGPath(ellipseIn: frame, transform: nil)
                .copy(strokingWithWidth: slop * 2, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p)
        case .arrow: return Self.distance(p, a, b) <= slop
        case .text: return textRect.insetBy(dx: -4, dy: -4).contains(p)
        case .callout: return textRect.insetBy(dx: -4, dy: -4).contains(p) || Self.distance(p, a, b) <= slop
        case .select: return false
        }
    }

    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
        let t = l2 == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }

    // MARK: Рисование (в текущий flipped NSGraphicsContext)

    func draw(hidingText: Bool = false) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        switch kind {
        case .rect:
            let r = min(width * 1.5, frame.width / 2, frame.height / 2)
            stroke(CGPath(roundedRect: frame, cornerWidth: r, cornerHeight: r, transform: nil), ctx)
        case .oval: stroke(CGPath(ellipseIn: frame, transform: nil), ctx)
        case .arrow: fillArrow(from: a, ctx)
        case .text: if !hidingText { drawText() }
        case .callout:
            // Стрелка выходит из края подписи, а не из-под букв.
            if let start = Self.exit(textRect.insetBy(dx: -6, dy: -3), toward: b) { fillArrow(from: start, ctx) }
            if !hidingText { drawText() }
        case .select: break
        }
    }

    private func stroke(_ path: CGPath, _ ctx: CGContext) {
        if outline {
            ctx.addPath(path); ctx.setLineWidth(width + 3); ctx.setStrokeColor(.white); ctx.strokePath()
        }
        ctx.addPath(path); ctx.setLineWidth(width); ctx.setStrokeColor(color.cgColor); ctx.strokePath()
    }

    private func fillArrow(from s: CGPoint, _ ctx: CGContext) {
        let len = hypot(b.x - s.x, b.y - s.y)
        guard len > 1 else { return }
        let head = min(len * 0.6, 8 + width * 3.5), half = head * 0.55
        let neck = min(width * 0.75, half * 0.5), tail = max(0.5, neck * 0.35)
        let ux = (b.x - s.x) / len, uy = (b.y - s.y) / len
        func pt(_ along: CGFloat, _ side: CGFloat) -> CGPoint {
            CGPoint(x: s.x + ux * along - uy * side, y: s.y + uy * along + ux * side)
        }
        let path = CGMutablePath()
        path.addLines(between: [pt(0, tail), pt(len - head * 0.8, neck), pt(len - head, half), pt(len, 0),
                                pt(len - head, -half), pt(len - head * 0.8, -neck), pt(0, -tail)])
        path.closeSubpath()
        if outline {
            ctx.addPath(path); ctx.setLineWidth(3); ctx.setStrokeColor(.white); ctx.strokePath()
        }
        ctx.addPath(path); ctx.setFillColor(color.cgColor); ctx.fillPath()
    }

    private func drawText() {
        let r = textRect
        let opts: NSString.DrawingOptions = .usesLineFragmentOrigin
        if outline {
            NSAttributedString(string: text, attributes: [
                .font: font, .strokeColor: NSColor.white, .strokeWidth: 300 / fontSize,
            ]).draw(with: r, options: opts)
        }
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]).draw(with: r, options: opts)
    }

    /// Где луч из центра прямоугольника к p пересекает его границу; nil — p внутри.
    static func exit(_ r: CGRect, toward p: CGPoint) -> CGPoint? {
        if r.contains(p) { return nil }
        let dx = p.x - r.midX, dy = p.y - r.midY
        let t = min(dx == 0 ? .infinity : r.width / 2 / abs(dx), dy == 0 ? .infinity : r.height / 2 / abs(dy))
        return CGPoint(x: r.midX + dx * t, y: r.midY + dy * t)
    }
}
