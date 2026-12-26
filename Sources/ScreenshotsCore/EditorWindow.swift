import AppKit

/// Обычное окно со снимком: сверху инструменты, ниже картинка.
public final class EditorWindow: NSWindow, NSWindowDelegate {
    public let editor: EditorView
    public var onClosed: (EditorWindow) -> Void = { _ in }
    static let barHeight: CGFloat = 46
    private let bar: Toolbar

    /// `origin` — где снимок был на экране (глобальные координаты): окно открывается так,
    /// чтобы картинка осталась на том же месте, если хватает места.
    public init(shot: CGImage, scale: CGFloat, origin: CGRect, visible: CGRect, config: Config, clipboard: Clipboard) {
        let editor = EditorView(shot: shot, scale: scale, config: config, clipboard: clipboard)
        self.editor = editor
        bar = Toolbar(colors: config.colors) { [weak editor] in editor?.perform($0) }
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        super.init(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(white: 0.13, alpha: 1)
        delegate = self

        let content = ContentView(bar: bar, editor: editor)
        contentView = content
        contentMinSize = CGSize(width: bar.frame.width + 12, height: Self.barHeight + 60)
        setFrame(Self.place(image: editor.area.size, at: origin, minWidth: contentMinSize.width, minHeight: contentMinSize.height,
                            chrome: frameRect(forContentRect: .zero).height, visible: visible), display: false)
        content.needsLayout = true

        editor.onStatus = { [weak self] _ in self?.title = self?.editor.title ?? "" }
        editor.onToolChanged = { [weak self] in self?.syncBar() }
        editor.onClose = { [weak self] in self?.performClose(nil) }
        title = editor.title
        syncBar()
        makeFirstResponder(editor)
    }

    private func syncBar() { bar.update(tool: editor.tool, color: editor.color) }

    static func place(image: CGSize, at origin: CGRect, minWidth: CGFloat, minHeight: CGFloat, chrome: CGFloat, visible: CGRect) -> CGRect {
        let top = chrome + barHeight
        let k = min(1, visible.width / image.width, (visible.height - top) / image.height)
        let w = max(minWidth, (image.width * k).rounded(.up)), h = max(minHeight + chrome, (image.height * k).rounded(.up) + top)
        let x = origin.midX - w / 2, y = origin.maxY + top - h
        return CGRect(x: max(visible.minX, min(visible.maxX - w, x)).rounded(), y: max(visible.minY, min(visible.maxY - h, y)).rounded(), width: w, height: h)
    }

    public func windowDidBecomeKey(_ n: Notification) { editor.recheckClipboard() }
    public func windowWillClose(_ n: Notification) {
        editor.endEditing()   // недописанный текст тоже должен попасть в буфер
        onClosed(self)
    }
}

private final class ContentView: NSView {
    let bar: Toolbar, editor: EditorView

    init(bar: Toolbar, editor: EditorView) {
        self.bar = bar
        self.editor = editor
        super.init(frame: .zero)
        addSubview(bar)
        addSubview(editor)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let top = EditorWindow.barHeight, room = CGSize(width: bounds.width, height: bounds.height - top)
        guard room.width > 0, room.height > 0 else { return }
        bar.setFrameOrigin(CGPoint(x: ((bounds.width - bar.frame.width) / 2).rounded(), y: 4))
        let s = editor.area.size, k = min(1, room.width / s.width, room.height / s.height)
        let w = s.width * k, h = s.height * k
        editor.place(CGRect(x: ((room.width - w) / 2).rounded(), y: top + ((room.height - h) / 2).rounded(), width: w, height: h))
    }
}
