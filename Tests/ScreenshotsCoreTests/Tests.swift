import AppKit
import ImageIO
import Testing
@testable import ScreenshotsCore

@Suite struct ConfigTests {
    @Test func templateEqualsDefaults() {
        #expect(Config.parse(Config.template) == Config())
    }

    @Test func badLinesAreReportedAndIgnored() {
        let c = Config.parse("hotkey = a\nfont_size = 5000\nwat = 1\nline_width = 7")
        #expect(c.problems.count == 3)
        #expect(c.hotkey == Config().hotkey && c.fontSize == 20 && c.lineWidth == 7)
    }

    @Test func screenHotkey() {
        #expect(Config().hotkeyScreen.display == "⇧⌘3")
        #expect(Config.parse("hotkey_screen = cmd+f6").hotkeyScreen.display == "⌘F6")
    }

    @Test func hotkeys() {
        #expect(HotkeySpec("ctrl+alt+f5")?.display == "⌃⌥F5")
        #expect(HotkeySpec("cmd+") == nil || HotkeySpec("cmd+")?.keyCode != .max)
        #expect(HotkeySpec("cmd+a+b") == nil)
    }
}

/// Снимок 800×600 точек, 2x: левая половина серая, правая синяя, верхние 20 точек зелёные.
private func sample() -> CGImage {
    let ctx = CGContext(data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(NSColor(hex: "808080")!.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 1200))
    ctx.setFillColor(NSColor(hex: "0000ff")!.cgColor); ctx.fill(CGRect(x: 800, y: 0, width: 800, height: 1200))
    ctx.setFillColor(NSColor(hex: "00ff00")!.cgColor); ctx.fill(CGRect(x: 0, y: 1160, width: 1600, height: 40))
    return ctx.makeImage()!
}

/// Шлёт события вьюхе в её собственных координатах.
@MainActor struct Hand {
    let view: NSView

    private func mouse(_ t: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ m: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.mouseEvent(with: t, location: view.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: m, timestamp: 0,
                           windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    func drag(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ m: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: mouse(.leftMouseDown, x0, y0, m))
        view.mouseDragged(with: mouse(.leftMouseDragged, (x0 + x1) / 2, (y0 + y1) / 2, m))
        view.mouseDragged(with: mouse(.leftMouseDragged, x1, y1, m))
        view.mouseUp(with: mouse(.leftMouseUp, x1, y1, m))
    }

    func click(_ x: CGFloat, _ y: CGFloat) {
        view.mouseDown(with: mouse(.leftMouseDown, x, y, []))
        view.mouseUp(with: mouse(.leftMouseUp, x, y, []))
    }

    /// Символ намеренно русский: важен только физический код.
    func key(_ code: UInt16, _ m: NSEvent.ModifierFlags = []) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: view.window!.windowNumber,
                                 context: nil, characters: "ф", charactersIgnoringModifiers: "ф", isARepeat: false, keyCode: code)!
        if !view.performKeyEquivalent(with: e) { view.keyDown(with: e) }
    }
}

@MainActor final class Rig {
    let window: EditorWindow
    let board = NSPasteboard(name: .init("macos-screenshots-test-\(UUID().uuidString)"))
    var closed = false
    var view: EditorView { window.editor }
    var hand: Hand { Hand(view: view) }

    init(visible: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080), _ tune: (inout Config) -> Void = { _ in }) {
        _ = NSApplication.shared
        var c = Config()
        tune(&c)
        window = EditorWindow(shot: sample(), scale: 2, origin: CGRect(x: 300, y: 200, width: 800, height: 600), visible: visible,
                              config: c, clipboard: Clipboard(board: board))
        window.onClosed = { [weak self] _ in self?.closed = true }
        window.contentView!.layoutSubtreeIfNeeded()
    }

    deinit { board.releaseGlobally() }

    func type(_ s: String) { view.editor?.insertText(s, replacementRange: NSRange(location: 0, length: 0)) }

    func copied(after count: Int) async throws -> NSBitmapImageRep {
        for _ in 0..<300 where board.changeCount == count || board.data(forType: .png) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(board.changeCount != count, "буфер не обновился")
        return try #require(board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
    }

    func snapshot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SNAPSHOTS_DIR"], let v = window.contentView?.superview,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }
}

private func hex(_ r: NSBitmapImageRep, _ x: Int, _ y: Int) -> String {
    let p = r.bitmapData! + y * r.bytesPerRow + x * r.bitsPerPixel / 8
    return String(format: "%02x%02x%02x", p[0], p[1], p[2])
}

@Suite(.serialized) @MainActor struct SelectionTests {
    final class Result { var image: CGImage?; var area = CGRect.zero; var cancelled = false }

    private func make() -> (Hand, Result, NSWindow) {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600), out = Result()
        let v = SelectionView(frame: frame, shot: sample())
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = v
        v.onSelect = { out.image = $0; out.area = $2 }
        v.onCancel = { out.cancelled = true }
        return (Hand(view: v), out, w)
    }

    @Test func cropsInNativeResolution() throws {
        let (h, out, w) = make()
        defer { w.close() }
        h.drag(500, 110, 300, 10)   // и справа налево тоже
        let img = NSBitmapImageRep(cgImage: try #require(out.image))
        #expect(img.pixelsWide == 400 && img.pixelsHigh == 200)
        #expect(hex(img, 5, 5) == "00ff00" && hex(img, 5, 100) == "808080" && hex(img, 395, 100) == "0000ff")
    }

    @Test func clickIsNotASelectionAndEdgesClamp() {
        let (h, out, w) = make()
        defer { w.close() }
        h.click(100, 100)
        #expect(out.image == nil && !out.cancelled)
        h.drag(700, 500, 900, 700)
        #expect(out.area == CGRect(x: 700, y: 500, width: 100, height: 100))
        h.key(53)
        #expect(out.cancelled)
    }
}

@Suite(.serialized) @MainActor struct EditorTests {
    @Test func openingCopiesAtOnce() async throws {
        let r = Rig()
        let img = try await r.copied(after: 0)
        #expect(img.pixelsWide == 1600 && img.size == CGSize(width: 800, height: 600))   // 144 dpi
    }

    @Test func everyChangeRecopiesAndUndoRestores() async throws {
        let r = Rig()
        #expect(hex(try await r.copied(after: 0), 240, 400) == "808080")
        var n = r.board.changeCount
        r.hand.key(15)
        r.hand.drag(120, 120, 280, 280)
        #expect(hex(try await r.copied(after: n), 240, 400) == "ff3b30")
        n = r.board.changeCount
        r.hand.key(6, .command)
        #expect(hex(try await r.copied(after: n), 240, 400) == "808080")
        n = r.board.changeCount
        r.hand.key(6, [.command, .shift])
        #expect(hex(try await r.copied(after: n), 240, 400) == "ff3b30")
        for _ in 0..<3 { r.hand.key(6, .command) }
        #expect(r.view.state.isEmpty)
    }

    @Test func rapidEditsLeaveLatestInClipboard() async throws {
        let r = Rig()
        r.hand.key(15)
        for i in 0..<5 { r.hand.drag(110 + CGFloat(i) * 10, 120, 290, 280) }
        try await Task.sleep(for: .milliseconds(700))
        let img = try await r.copied(after: 0)
        for i in 0..<5 { #expect(hex(img, 220 + i * 20, 400) == "ff3b30") }
    }

    @Test func calloutTypingAndEmptyCallout() throws {
        let r = Rig()
        r.hand.key(37)
        r.hand.drag(150, 100, 350, 300)
        try #require(r.view.editor != nil)
        r.type("Привет")
        r.snapshot("editing")
        r.hand.click(60, 340)
        #expect(r.view.editor == nil && r.view.state.map(\.text) == ["Привет"])
        r.hand.drag(200, 60, 400, 60)
        r.hand.click(60, 340)
        #expect(r.view.state.last?.kind == .arrow)
    }

    @Test func textToolSecondClickOnlyCommits() {
        let r = Rig()
        r.hand.key(17)
        r.hand.click(790, 200)
        r.type("у края")
        r.hand.click(100, 300)
        #expect(r.view.state.count == 1 && r.view.editor == nil)
        #expect(r.view.state[0].textRect.maxX <= 800)
        r.hand.click(100, 300)
        r.hand.click(100, 200)
        #expect(r.view.state.count == 1)   // пустой текст не остаётся
    }

    @Test func moveAndDelete() {
        let r = Rig()
        r.hand.drag(150, 150, 250, 250)
        r.hand.drag(200, 200, 210, 220, .command)
        #expect(r.view.state[0].a == CGPoint(x: 160, y: 170))
        r.hand.key(9)
        r.hand.click(210, 220)
        r.hand.key(51)
        #expect(r.view.state.isEmpty)
    }

    @Test func bigShotFitsAndMouseStillMaps() {
        let r = Rig(visible: CGRect(x: 0, y: 0, width: 600, height: 500))
        #expect(r.window.frame.width <= 600 && r.window.frame.height <= 500)
        #expect(r.view.frame.width < 600 && abs(r.view.frame.width / r.view.frame.height - 800.0 / 600) < 0.01)
        r.hand.drag(100, 100, 700, 500)
        let a = r.view.state[0]
        #expect(abs(a.a.x - 100) < 0.01 && abs(a.b.x - 700) < 0.01 && abs(a.b.y - 500) < 0.01)
    }

    @Test func imageStaysWhereItWas() {
        let r = Rig()
        let onScreen = r.window.convertToScreen(r.view.convert(r.view.bounds, to: nil))
        #expect(onScreen == CGRect(x: 300, y: 200, width: 800, height: 600))
    }

    @Test func closingCommitsUnfinishedText() {
        let r = Rig()
        r.hand.key(17)
        r.hand.click(100, 300)
        r.type("не дописал")
        r.window.close()
        #expect(r.closed && r.view.state.map(\.text) == ["не дописал"])
    }

    @Test func staleClipboardLabelIsDropped() async throws {
        let r = Rig()
        _ = try await r.copied(after: 0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(r.window.title.hasSuffix("в буфере"))
        r.board.clearContents()
        r.view.recheckClipboard()
        #expect(r.window.title == "1600 × 1200")
    }

    @Test func saveKeepsWindowAndNeverOverwrites() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macos-screenshots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = Rig { $0.saveDir = dir.path; $0.fileName = "'same'" }
        r.hand.key(1, .command)
        r.hand.key(1, .command)
        _ = try await r.copied(after: 0)
        #expect(!r.closed && r.window.title.contains("сохранено"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["same (2).png", "same.png"])
        let bad = Rig { $0.saveDir = "/dev/null/x" }
        bad.hand.key(1, .command)
        #expect(bad.window.title.contains("не сохранилось"))
    }

    @Test func gallery() async throws {
        let r = Rig(), h = r.hand
        h.key(15); h.drag(60, 70, 260, 170)
        h.key(31); h.drag(500, 70, 740, 210)
        h.key(0); h.drag(100, 500, 240, 240)
        h.key(17); h.click(480, 520)
        r.type("Просто текст\nв две строки")
        r.view.perform(.tool(.callout))
        h.drag(400, 380, 600, 230)
        r.type("Вот здесь ошибка")
        r.view.perform(.tool(.select))
        h.click(400, 380)
        try await Task.sleep(for: .milliseconds(400))
        r.snapshot("window")
    }
}
