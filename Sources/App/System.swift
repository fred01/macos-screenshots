import AppKit
import Carbon.HIToolbox
import ScreenshotsCore
import ScreenCaptureKit

// Приватный SkyLight: публичного способа временно забрать ⌘⇧4 у системы нет.
@_silgen_name("CGSGetSymbolicHotKeyValue")
private func CGSGetSymbolicHotKeyValue(_ id: Int32, _ char: UnsafeMutablePointer<UInt16>, _ key: UnsafeMutablePointer<UInt16>, _ mods: UnsafeMutablePointer<UInt32>) -> Int32
@_silgen_name("CGSIsSymbolicHotKeyEnabled")
private func CGSIsSymbolicHotKeyEnabled(_ id: Int32) -> Bool
@_silgen_name("CGSSetSymbolicHotKeyEnabled")
private func CGSSetSymbolicHotKeyEnabled(_ id: Int32, _ on: Bool) -> Int32
@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSSetConnectionProperty")
private func CGSSetConnectionProperty(_ c: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32

/// Без этого система игнорирует курсор неактивного приложения, а мы намеренно не активируемся.
func allowBackgroundCursor() {
    let c = CGSMainConnectionID()
    _ = CGSSetConnectionProperty(c, c, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
}

/// Отключает системные скриншотные хоткеи, совпавшие с нашим. Отключение переживает процесс,
/// поэтому список лежит в UserDefaults: после падения следующий запуск всё равно вернёт как было.
enum SystemHotkeys {
    private static let key = "disabledSystemHotkeys"
    private static let screenshotIDs: [Int32] = [28, 29, 30, 31, 184]

    static func yield(to specs: [HotkeySpec]) {
        restore()
        let taken = screenshotIDs.filter { id in
            var c: UInt16 = 0, k: UInt16 = 0, m: UInt32 = 0
            guard CGSGetSymbolicHotKeyValue(id, &c, &k, &m) == 0, CGSIsSymbolicHotKeyEnabled(id) else { return false }
            let mods = NSEvent.ModifierFlags(rawValue: UInt(m)).intersection([.command, .shift, .option, .control])
            return specs.contains { $0.keyCode == k && modifiers($0) == mods }
        }
        UserDefaults.standard.set(taken.map(Int.init), forKey: key)
        UserDefaults.standard.synchronize()
        taken.forEach { _ = CGSSetSymbolicHotKeyEnabled($0, false) }
    }

    private static func modifiers(_ s: HotkeySpec) -> NSEvent.ModifierFlags {
        var m: NSEvent.ModifierFlags = []
        if s.command { m.insert(.command) }
        if s.shift { m.insert(.shift) }
        if s.option { m.insert(.option) }
        if s.control { m.insert(.control) }
        return m
    }

    static func restore() {
        (UserDefaults.standard.array(forKey: key) as? [Int] ?? []).forEach { _ = CGSSetSymbolicHotKeyEnabled(Int32($0), true) }
        UserDefaults.standard.removeObject(forKey: key)
    }
}

final class GlobalHotkeys {
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private let fire: (Int) -> Void

    /// Замыкание получает номер сочетания из последнего `register`.
    init(_ fire: @escaping (Int) -> Void) {
        self.fire = fire
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, me in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            Unmanaged<GlobalHotkeys>.fromOpaque(me!).takeUnretainedValue().fire(Int(id.id))
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    /// Возвращает сочетания, которые уже заняты.
    func register(_ specs: [HotkeySpec]) -> [HotkeySpec] {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        var busy: [HotkeySpec] = []
        for (i, s) in specs.enumerated() {
            let mods = (s.command ? cmdKey : 0) | (s.shift ? shiftKey : 0) | (s.option ? optionKey : 0) | (s.control ? controlKey : 0)
            var ref: EventHotKeyRef?
            let duplicate = specs[..<i].contains(s)
            if !duplicate, RegisterEventHotKey(UInt32(s.keyCode), UInt32(mods), EventHotKeyID(signature: 0x5353_4854, id: UInt32(i)),
                                               GetEventDispatcherTarget(), 0, &ref) == noErr, let ref {
                refs.append(ref)
            } else { busy.append(s) }
        }
        return busy
    }
}

enum Capture {
    /// Снять указанные мониторы разом.
    @MainActor static func shoot(_ screens: [NSScreen]) async throws -> [(NSScreen, CGImage)] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let jobs: [(Int, SCDisplay, CGSize)] = screens.enumerated().compactMap { i, s in
            let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            let k = s.backingScaleFactor
            return content.displays.first { $0.displayID == id }
                .map { (i, $0, CGSize(width: s.frame.width * k, height: s.frame.height * k)) }
        }
        let shots = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (i, display, size) in jobs {
                group.addTask {
                    let c = SCStreamConfiguration()
                    c.width = Int(size.width)
                    c.height = Int(size.height)
                    c.showsCursor = false
                    c.captureResolution = .best
                    c.colorSpaceName = CGColorSpace.sRGB
                    let filter = SCContentFilter(display: display, excludingWindows: [])
                    return (i, try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: c))
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        return shots.map { (screens[$0.0], $0.1) }
    }
}

/// Следит за файлом; переживает редакторы, которые сохраняют через переименование.
final class FileWatcher {
    private var source: DispatchSourceFileSystemObject?
    private let path: String
    private let changed: () -> Void

    init(_ path: String, _ changed: @escaping () -> Void) {
        self.path = path
        self.changed = changed
        arm()
    }

    private func arm() {
        source?.cancel()
        source = nil
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.arm() } }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        s.setEventHandler { [weak self] in
            // Дать редактору дописать файл, затем открыть заново: inode мог смениться.
            self?.source?.cancel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self?.arm(); self?.changed() }
        }
        s.setCancelHandler { close(fd) }
        source = s
        s.resume()
    }
}
