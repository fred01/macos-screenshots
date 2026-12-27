import AppKit
import ScreenshotsCore
import ServiceManagement

/// Неактивирующая панель: ловит клавиатуру, но не уводит фокус у приложения под ней.
final class OverlayPanel: NSPanel {
    init(screen: NSScreen, view: SelectionView) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        isOpaque = true
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        contentView = view
        setFrame(screen.frame, display: false)
        makeFirstResponder(view)
    }

    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var config = Config.load()
    private var item: NSStatusItem!
    private var hotkeys: GlobalHotkeys!
    private var watcher: FileWatcher!
    private var panels: [OverlayPanel] = []
    private var editors: [EditorWindow] = []
    private var previousApp: NSRunningApplication?
    private var capturing = false
    private var askedForAccess = false
    private var busy: [HotkeySpec] = []
    private var signals: [DispatchSourceSignal] = []
    private let clipboard = Clipboard()

    func applicationDidFinishLaunching(_ n: Notification) {
        allowBackgroundCursor()
        buildMainMenu()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.menu = NSMenu()
        item.menu!.delegate = self
        hotkeys = GlobalHotkeys { [weak self] in $0 == 0 ? self?.captureArea() : self?.captureScreen() }
        apply()
        watcher = FileWatcher(Config.fileURL.path) { [weak self] in
            self?.config = Config.load()
            self?.apply()
        }
        // killall и logout тоже должны вернуть системе её хоткей.
        for s in [SIGTERM, SIGINT, SIGHUP] {
            signal(s, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
            src.setEventHandler { NSApp.terminate(nil) }
            src.resume()
            signals.append(src)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.dismiss()
        }
        if !CGPreflightScreenCaptureAccess() { requestAccess() }
    }

    func applicationWillTerminate(_ n: Notification) { SystemHotkeys.restore() }

    private func apply() {
        let wanted = [config.hotkey, config.hotkeyScreen]
        SystemHotkeys.yield(to: wanted)
        busy = hotkeys.register(wanted)
        // Не забирать у системы то, что сами не смогли занять.
        if !busy.isEmpty { SystemHotkeys.yield(to: wanted.filter { !busy.contains($0) }) }
        let ok = config.problems.isEmpty && busy.isEmpty
        item.button?.image = NSImage(systemSymbolName: ok ? "scissors" : "exclamationmark.triangle", accessibilityDescription: "macos-screenshots")

        let login = SMAppService.mainApp
        do {
            if config.launchAtLogin, login.status != .enabled { try login.register() }
            if !config.launchAtLogin, login.status == .enabled { try login.unregister() }
        } catch { config.problems.append("launch_at_login: \(error.localizedDescription)") }
    }

    // MARK: Съёмка

    @objc private func captureArea() { capture(NSScreen.screens) { [weak self] in self?.show($0) } }

    /// Весь экран под курсором — сразу в буфер и в окно.
    @objc private func captureScreen() {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? .main else { return }
        capture([screen]) { [weak self] shots in
            guard let (_, image) = shots.first else { return }
            self?.openEditor(image, CGFloat(image.width) / screen.frame.width, CGRect(origin: .zero, size: screen.frame.size), screen)
        }
    }

    private func capture(_ screens: [NSScreen], then: @escaping ([(NSScreen, CGImage)]) -> Void) {
        guard panels.isEmpty, !capturing else { return }
        guard CGPreflightScreenCaptureAccess() else { return requestAccess() }
        capturing = true
        Task { @MainActor in
            defer { capturing = false }
            do { then(try await Capture.shoot(screens)) } catch {
                NSLog("macos-screenshots: capture failed: \(error)")
                let a = NSAlert()
                a.messageText = "Не удалось снять экран"
                a.informativeText = error.localizedDescription
                NSApp.activate()
                a.runModal()
            }
        }
    }

    private func show(_ shots: [(NSScreen, CGImage)]) {
        // У скрытого по ⌘H приложения панели не показались бы.
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        for (screen, image) in shots {
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size), shot: image)
            view.onCancel = { [weak self] in self?.dismiss() }
            view.onSelect = { [weak self] crop, scale, area in
                self?.dismiss()
                self?.openEditor(crop, scale, area, screen)
            }
            let panel = OverlayPanel(screen: screen, view: view)
            // Выделяем на одном мониторе — остальные размораживаем.
            view.onStart = { [weak self, weak panel] in
                self?.panels.filter { $0 !== panel }.forEach { $0.close() }
                self?.panels.removeAll { $0 !== panel }
            }
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        (panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first)?.makeKey()
        NSCursor.crosshair.set()
    }

    private func dismiss() {
        panels.forEach { $0.close() }
        panels = []
        NSCursor.arrow.set()
    }

    // MARK: Окна

    private func openEditor(_ crop: CGImage, _ scale: CGFloat, _ area: CGRect, _ screen: NSScreen) {
        let f = screen.frame
        let origin = CGRect(x: f.minX + area.minX, y: f.maxY - area.maxY, width: area.width, height: area.height)
        let w = EditorWindow(shot: crop, scale: scale, origin: origin, visible: screen.visibleFrame, config: config, clipboard: clipboard)
        w.onClosed = { [weak self] in self?.editorClosed($0) }
        editors.append(w)
        if !NSApp.isActive { previousApp = NSWorkspace.shared.frontmostApplication }
        // Только обычное приложение видно в ⌘Tab и доке; без окон снова живём в меню-баре.
        NSApp.setActivationPolicy(.regular)
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func editorClosed(_ w: EditorWindow) {
        editors.removeAll { $0 === w }
        guard editors.isEmpty else { return }
        let back = NSApp.isActive ? previousApp : nil
        previousApp = nil
        // После закрытия окна, а не внутри него.
        DispatchQueue.main.async {
            guard self.editors.isEmpty else { return }
            if let back { NSApp.yieldActivation(to: back); back.activate() }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @objc private func closeAll() { editors.forEach { $0.performClose(nil) } }

    /// Клавиши в основном ловит сам редактор, меню — чтобы команды было видно.
    private func buildMainMenu() {
        let main = NSMenu()
        func menu(_ title: String, _ items: [(String, Selector, String, AnyObject?)]) {
            let m = NSMenu(title: title)
            for (t, sel, key, target) in items { m.addItem(withTitle: t, action: sel, keyEquivalent: key).target = target }
            let i = NSMenuItem()
            i.submenu = m
            main.addItem(i)
        }
        menu("macos-screenshots", [
            ("Скрыть", #selector(NSApplication.hide(_:)), "h", NSApp),
            // ⌘Q по привычке не должен убивать хоткей; совсем выйти можно из меню-бара.
            ("Закрыть все снимки", #selector(closeAll), "q", self),
        ])
        menu("Файл", [
            ("Сохранить", #selector(EditorView.saveDocument(_:)), "s", nil),
            ("Закрыть", #selector(NSWindow.performClose(_:)), "w", nil),
        ])
        menu("Правка", [
            ("Отменить", #selector(EditorView.undo(_:)), "z", nil),
            ("Вернуть", #selector(EditorView.redo(_:)), "Z", nil),
            ("Скопировать", #selector(EditorView.copy(_:) as (EditorView) -> (Any?) -> Void), "c", nil),
        ])
        menu("Окно", [("Свернуть", #selector(NSWindow.performMiniaturize(_:)), "m", nil)])
        NSApp.mainMenu = main
        NSApp.windowsMenu = main.items.last?.submenu
    }

    private func requestAccess() {
        // Системный запрос показывается один раз; дальше остаётся только открыть настройки.
        if !askedForAccess, !CGRequestScreenCaptureAccess() { askedForAccess = true; return }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    // MARK: Меню

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        var problems = config.problems.map { "Конфиг: \($0)" }
        problems += busy.map { "\($0.display) уже занято" }
        if !CGPreflightScreenCaptureAccess() { problems.append("Нет доступа к записи экрана") }
        if !problems.isEmpty {
            problems.forEach { add("⚠️ \($0)", nil) }
            menu.addItem(.separator())
        }
        add("Снять область  \(config.hotkey.display)", #selector(captureArea))
        add("Снять экран  \(config.hotkeyScreen.display)", #selector(captureScreen))
        add("Открыть папку", #selector(openFolder))
        add("Открыть конфиг", #selector(openConfig))
        menu.addItem(.separator())
        add("Выйти", #selector(quit))
    }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: config.saveURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(config.saveURL)
    }

    @objc private func openConfig() {
        // У .conf обычно нет приложения по умолчанию, поэтому явно — текстовый редактор.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-t", Config.fileURL.path]
        try? p.run()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
