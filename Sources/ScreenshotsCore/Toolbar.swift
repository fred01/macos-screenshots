import AppKit

final class Toolbar: NSView {
    enum Action { case tool(Tool), color(NSColor), undo, copy, save }

    private let action: (Action) -> Void
    private var tools: [Tool: BarButton] = [:]
    private var dots: [(NSColor, BarButton)] = []

    override var isFlipped: Bool { true }

    init(colors: [NSColor], action: @escaping (Action) -> Void) {
        self.action = action
        super.init(frame: .zero)

        var x: CGFloat = 5
        func add(_ image: NSImage?, _ tip: String, width: CGFloat = 30, _ a: Action) -> BarButton {
            let b = BarButton(frame: CGRect(x: x, y: 5, width: width, height: 28))
            b.image = image
            b.toolTip = tip
            b.setAccessibilityLabel(tip)
            b.handler = { [weak self] in self?.action(a) }
            addSubview(b)
            x += width
            return b
        }
        func symbol(_ name: String) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        }
        let specs: [(Tool, String, String)] = [
            (.select, "cursorarrow", "Двигать и править — V (или держать ⌘)"),
            (.rect, "rectangle", "Прямоугольник — R"),
            (.oval, "oval", "Овал — O"),
            (.arrow, "arrow.up.right", "Стрелка — A"),
            (.text, "textformat", "Текст — T"),
            (.callout, "text.bubble", "Текст со стрелкой — L: тянуть от подписи к цели"),
        ]
        for (t, name, tip) in specs { tools[t] = add(symbol(name), tip, .tool(t)) }
        x += 8
        for c in colors { dots.append((c, add(nil, "Цвет — C", width: 22, .color(c)))) }
        x += 8
        _ = add(symbol("arrow.uturn.backward"), "Отменить — ⌘Z", .undo)
        _ = add(symbol("square.and.arrow.down"), "Сохранить в файл — ⌘S", .save)
        _ = add(symbol("doc.on.doc"), "Скопировать ещё раз — ⌘C", .copy)
        setFrameSize(CGSize(width: x + 5, height: 38))
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(tool: Tool, color: NSColor) {
        for (t, b) in tools {
            b.layer!.backgroundColor = t == tool ? NSColor.controlAccentColor.cgColor : nil
        }
        for (c, b) in dots { b.image = Self.dot(c, chosen: c == color) }
    }

    private static func dot(_ c: NSColor, chosen: Bool) -> NSImage {
        NSImage(size: CGSize(width: 20, height: 20), flipped: false) { r in
            c.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 4, dy: 4)).fill()
            NSColor.white.withAlphaComponent(chosen ? 1 : 0.35).setStroke()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: chosen ? 1.5 : 4, dy: chosen ? 1.5 : 4))
            ring.lineWidth = chosen ? 2 : 1
            ring.stroke()
            return true
        }
    }
}

final class BarButton: NSButton {
    var handler: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = .white
        refusesFirstResponder = true
        wantsLayer = true
        layer!.cornerRadius = 6
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}
