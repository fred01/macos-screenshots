import AppKit

/// Снимок с пометками внутри окна. Система координат (bounds) — точки снимка,
/// frame может быть меньше: большой снимок ужимается под окно.
public final class EditorView: NSView, NSTextViewDelegate {
    typealias State = [Annotation]
    enum Drag {
        case draw
        case moveAnnotation(Int)
        case handle(Int, Int)
    }

    var onClose: () -> Void = {}
    var onStatus: (String) -> Void = { _ in }
    var onToolChanged: () -> Void = {}

    let shot: CGImage
    let pixelScale: CGFloat
    let area: CGRect
    let config: Config
    let clipboard: Clipboard

    private(set) var state = State()
    private var history: [State] = []
    private var cursor = 0
    private(set) var tool: Tool
    private(set) var color: NSColor
    private var lineWidth: CGFloat
    private var selected: Int?
    private var drag: Drag?
    private var downAt = CGPoint.zero, lastAt = CGPoint.zero
    private var copiedAt: Int?   // changeCount буфера сразу после нашей записи
    private var status = "" { didSet { onStatus(title) } }

    private(set) var editor: NSTextView?
    private var editing: Int?

    private let backdrop = NSView()
    private let canvas = CanvasView()

    public init(shot: CGImage, scale: CGFloat, config: Config, clipboard: Clipboard) {
        self.shot = shot
        self.config = config
        self.clipboard = clipboard
        pixelScale = scale
        area = CGRect(x: 0, y: 0, width: CGFloat(shot.width) / scale, height: CGFloat(shot.height) / scale)
        tool = config.tool
        color = config.colors[0]
        lineWidth = config.lineWidth
        super.init(frame: area)
        autoresizesSubviews = false
        clipsToBounds = true

        backdrop.frame = area
        backdrop.wantsLayer = true
        backdrop.layer!.contents = shot
        backdrop.layer!.contentsGravity = .resize
        addSubview(backdrop)
        canvas.frame = area
        canvas.owner = self
        addSubview(canvas)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        commit()
    }

    required init?(coder: NSCoder) { fatalError() }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    // MARK: Отображение

    var title: String { "\(shot.width) × \(shot.height)" + (status.isEmpty ? "" : "  ·  \(status)") }

    /// Точек снимка в одной точке экрана: ручки не должны мельчать вместе с картинкой.
    private var unit: CGFloat { frame.width > 0 ? area.width / frame.width : 1 }

    func place(_ r: CGRect) {
        frame = r
        bounds = area
        canvas.needsDisplay = true
    }

    private func refresh() {
        canvas.needsDisplay = true
        onToolChanged()
    }

    fileprivate func paint() {
        for (i, a) in state.enumerated() { a.draw(hidingText: i == editing) }
        if let i = selected, i != editing {
            if state[i].hasText { dashed(state[i].textRect.insetBy(dx: -4, dy: -4)) }
            state[i].handles.forEach { knob($0, .controlAccentColor) }
        }
        if let editor { dashed(editor.frame.insetBy(dx: -4, dy: -4)) }
    }

    private func knob(_ p: CGPoint, _ fill: NSColor) {
        let path = NSBezierPath(ovalIn: CGRect(x: p.x - 4 * unit, y: p.y - 4 * unit, width: 8 * unit, height: 8 * unit))
        fill.setFill(); path.fill()
        NSColor.black.withAlphaComponent(0.5).setStroke(); path.stroke()
    }

    private func dashed(_ r: CGRect) {
        let path = NSBezierPath(rect: r)
        path.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke(); path.stroke()
    }

    // MARK: Состояние и буфер

    /// Зафиксировать изменение: в историю и сразу в буфер.
    private func commit() {
        if cursor > 0, history[cursor - 1] == state { return }
        history.removeLast(history.count - cursor)
        history.append(state)
        cursor = history.count
        pushToClipboard()
    }

    private func pushToClipboard() {
        guard let image = rendered() else { return }
        status = "копирую…"
        clipboard.put(image, scale: pixelScale) { [weak self] ok in
            guard let self else { return }
            copiedAt = ok ? clipboard.changeCount : nil
            // Не затирать более свежее «сохранено» и подобное.
            if !ok { status = "не удалось скопировать" } else if status == "копирую…" { status = "в буфере" }
        }
        refresh()
    }

    /// Окно живёт долго: пока им не пользовались, в буфер могли положить другое.
    func recheckClipboard() {
        if let copiedAt, copiedAt != clipboard.changeCount {
            self.copiedAt = nil
            status = ""
        }
    }

    private func rendered() -> CGImage? {
        Export.render(shot, scale: pixelScale, selection: area, annotations: state)
    }

    private func travel(_ step: Int) {
        endEditing()
        guard (1...max(1, history.count)).contains(cursor + step), !history.isEmpty else { return }
        cursor += step
        state = history[cursor - 1]
        selected = nil
        pushToClipboard()
    }

    func perform(_ action: Toolbar.Action) {
        switch action {
        case .tool(let t):
            endEditing()
            tool = t
            if t != .select { selected = nil }
        case .color(let c):
            color = c
            if let i = editing {
                state[i].color = c
                editor?.textColor = c
                editor?.insertionPointColor = c
            } else if let i = selected {
                state[i].color = c
                commit()
            }
        case .copy:
            endEditing()
            pushToClipboard()
        case .save:
            endEditing()
            save()
        case .undo: travel(-1)
        }
        refresh()
        if area.contains(lastAt) { updateCursor(lastAt) }
    }

    private func save() {
        do {
            guard let image = rendered(), let png = Export.png(image, scale: pixelScale) else { throw CocoaError(.fileWriteUnknown) }
            status = "сохранено: \(try Export.save(png, config: config).lastPathComponent)"
        } catch {
            status = "не сохранилось: \(error.localizedDescription)"
            NSSound.beep()
        }
    }

    // MARK: Мышь

    private func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) <= 8 * unit }

    /// Что произойдёт, если нажать в точке p. Используется и для нажатия, и для курсора.
    private func target(at p: CGPoint, grabbing: Bool) -> Drag? {
        guard grabbing else { return .draw }
        if let i = selected, let h = state[i].handles.firstIndex(where: { near($0, p) }) { return .handle(i, h) }
        return state.lastIndex(where: { $0.hit(p) }).map { .moveAnnotation($0) }
    }

    private func grabbing(_ e: NSEvent) -> Bool { tool == .select || e.modifierFlags.contains(.command) }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(area.width, p.x)), y: max(0, min(area.height, p.y)))
    }

    public override func mouseDown(with e: NSEvent) {
        let p = clamped(convert(e.locationInWindow, from: nil))
        downAt = p; lastAt = p
        let wasEditing = editing != nil
        endEditing()
        drag = target(at: p, grabbing: grabbing(e))
        switch drag {
        case .draw where tool == .text:
            drag = nil
            if let i = state.lastIndex(where: { $0.hasText && $0.textRect.contains(p) }) { return beginEditing(i) }
            if wasEditing { return refresh() }   // клик мимо просто завершает ввод
            var a = make(.text, p)
            a.a.y -= a.textRect.height / 2
            state.append(a)
            beginEditing(state.count - 1)
        case .draw: state.append(make(tool, p))
        case .moveAnnotation(let i):
            selected = i
            if e.clickCount == 2, state[i].hasText { drag = nil; beginEditing(i) }
        case nil: selected = nil
        case .handle: break
        }
        refresh()
    }

    private func make(_ kind: Tool, _ p: CGPoint) -> Annotation {
        Annotation(kind: kind, a: p, b: p, color: color, width: lineWidth, fontSize: config.fontSize, outline: config.outline)
    }

    public override func mouseDragged(with e: NSEvent) {
        guard let drag else { return }
        let p = clamped(convert(e.locationInWindow, from: nil))
        let step = CGSize(width: p.x - lastAt.x, height: p.y - lastAt.y)
        lastAt = p
        let shift = e.modifierFlags.contains(.shift)

        switch drag {
        case .draw:
            let i = state.count - 1, kind = state[i].kind
            state[i].b = !shift ? p : kind == .rect || kind == .oval ? Geometry.square(downAt, p) : Geometry.snapped(downAt, p)
        case .moveAnnotation(let i): state[i].move(by: step)
        case .handle(let i, let h): state[i].setHandle(h, to: p)
        }
        refresh()
    }

    public override func mouseUp(with e: NSEvent) {
        guard let finished = drag else { return }
        drag = nil
        let p = clamped(convert(e.locationInWindow, from: nil))
        let moved = hypot(p.x - downAt.x, p.y - downAt.y)
        switch finished {
        case .draw:
            if moved < 4 { state.removeLast(); return refresh() }
            if tool == .callout { beginEditing(state.count - 1) } else { commit() }
        case .moveAnnotation, .handle: commit()
        }
        refresh()
        updateCursor(p)
    }

    public override func mouseMoved(with e: NSEvent) {
        lastAt = convert(e.locationInWindow, from: nil)
        updateCursor(lastAt, grabbing: grabbing(e))
    }

    public override func mouseExited(with e: NSEvent) {
        lastAt = CGPoint(x: -1, y: -1)
        NSCursor.arrow.set()
    }

    private func updateCursor(_ p: CGPoint, grabbing: Bool? = nil) {
        if let editor, editor.frame.contains(p) { return NSCursor.iBeam.set() }
        switch target(at: p, grabbing: grabbing ?? (tool == .select)) {
        case .moveAnnotation: NSCursor.openHand.set()
        case .handle: NSCursor.pointingHand.set()
        case .draw: (tool == .text ? NSCursor.iBeam : .crosshair).set()
        case nil: NSCursor.arrow.set()
        }
    }

    // MARK: Ввод текста

    private func beginEditing(_ i: Int) {
        let a = state[i]
        editing = i
        selected = nil
        let t = NSTextView(frame: a.textRect)
        t.isRichText = false
        t.drawsBackground = false
        t.textContainerInset = .zero
        t.textContainer?.lineFragmentPadding = 0
        t.textContainer?.widthTracksTextView = false
        t.textContainer?.size = CGSize(width: 1e5, height: 1e5)
        t.font = a.font
        t.textColor = a.color
        t.insertionPointColor = a.color
        t.allowsUndo = true
        // Автозамены в подписи к скриншоту только мешают.
        t.isAutomaticQuoteSubstitutionEnabled = false
        t.isAutomaticDashSubstitutionEnabled = false
        t.isAutomaticTextReplacementEnabled = false
        t.isAutomaticSpellingCorrectionEnabled = false
        t.isContinuousSpellCheckingEnabled = false
        t.string = a.text
        t.delegate = self
        addSubview(t)
        editor = t
        layoutEditor()
        window?.makeFirstResponder(t)
        t.selectAll(nil)
        refresh()
    }

    public func textDidChange(_ n: Notification) {
        guard let i = editing, let editor else { return }
        state[i].text = editor.string
        layoutEditor()
        canvas.needsDisplay = true
    }

    private func layoutEditor() {
        guard let i = editing, let editor else { return }
        var r = state[i].textRect
        r.size.width += 2   // место для каретки
        editor.frame = r
    }

    public func textView(_ t: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { t.insertNewlineIgnoringFieldEditor(nil) } else { endEditing() }
            return true
        case #selector(cancelOperation(_:)), #selector(insertTab(_:)):
            endEditing()
            return true
        default: return false
        }
    }

    func endEditing() {
        guard let i = editing, let editor else { return }
        editing = nil
        self.editor = nil
        state[i].text = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
        editor.delegate = nil
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
        if !state[i].text.isEmpty {
            state[i].pullText(into: area)
        } else if state[i].kind == .callout {
            state[i].kind = .arrow   // не подписали — остаётся просто стрелка
        } else {
            state.remove(at: i)
        }
        commit()
        refresh()
    }

    // MARK: Команды главного меню

    @objc public func copy(_ sender: Any?) { perform(.copy) }
    @objc public func saveDocument(_ sender: Any?) { perform(.save) }
    @objc public func undo(_ sender: Any?) { travel(-1) }
    @objc public func redo(_ sender: Any?) { travel(1) }

    // MARK: Клавиатура — по физическим кодам, чтобы работало в любой раскладке

    public override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.type == .keyDown, e.modifierFlags.contains(.command) else { return false }
        let shift = e.modifierFlags.contains(.shift)
        if let editor {
            switch e.keyCode {
            case 0: editor.selectAll(nil); return true
            case 6: shift ? editor.undoManager?.redo() : editor.undoManager?.undo(); return true
            case 7: editor.cut(nil); return true
            case 9: editor.pasteAsPlainText(nil); return true
            case 8 where editor.selectedRange().length > 0: editor.copy(nil); return true
            default: break
            }
        }
        guard drag == nil else { return true }
        switch e.keyCode {
        case 8: perform(.copy)
        case 1: perform(.save)
        case 6: travel(shift ? 1 : -1); refresh()
        case 13: onClose()
        default: return false
        }
        return true
    }

    public override func keyDown(with e: NSEvent) {
        guard drag == nil else { return }
        let step: CGFloat = e.modifierFlags.contains(.shift) ? 10 : 1
        switch e.keyCode {
        case 53: onClose()
        case 9, 29: perform(.tool(.select))
        case 15, 18: perform(.tool(.rect))
        case 31, 19: perform(.tool(.oval))
        case 0, 20: perform(.tool(.arrow))
        case 17, 21: perform(.tool(.text))
        case 37, 23: perform(.tool(.callout))
        case 8:
            let i = config.colors.firstIndex(of: color) ?? -1
            perform(.color(config.colors[(i + 1) % config.colors.count]))
        case 33: thickness(-1)
        case 30: thickness(1)
        case 51, 117:
            guard let i = selected else { return }
            selected = nil
            state.remove(at: i)
            commit()
        case 123: nudge(-step, 0)
        case 124: nudge(step, 0)
        case 125: nudge(0, step)
        case 126: nudge(0, -step)
        default: break
        }
    }

    private func thickness(_ d: CGFloat) {
        lineWidth = max(1, min(40, lineWidth + d))
        if let i = selected {
            if state[i].hasText { state[i].fontSize = max(8, state[i].fontSize + d * 2) }
            state[i].width = max(1, min(40, state[i].width + d))
            commit()
        }
        status = "толщина \(Int(selected.map { state[$0].width } ?? lineWidth))"
        refresh()
    }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        guard let i = selected else { return }
        state[i].move(by: CGSize(width: dx, height: dy))
        commit()
    }
}

/// Прозрачный слой с пометками; мышь пропускает владельцу.
private final class CanvasView: NSView {
    weak var owner: EditorView?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { owner?.paint() }
}
