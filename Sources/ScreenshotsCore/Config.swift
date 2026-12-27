import AppKit

/// Конфиг — плоский файл `ключ = значение`. Неизвестные ключи и битые значения не роняют
/// приложение: остаётся значение по умолчанию, а проблема попадает в `problems`.
public struct Config: Equatable {
    public var hotkey = HotkeySpec(keyCode: 21, command: true, shift: true, option: false, control: false)
    public var hotkeyScreen = HotkeySpec(keyCode: 20, command: true, shift: true, option: false, control: false)
    public var saveDir = "~/Pictures/Screenshots"
    public var fileName = "'Screenshot' yyyy-MM-dd 'at' HH.mm.ss"
    public var tool = Tool.arrow
    public var colors = ["ff3b30", "ffcc00", "34c759", "007aff", "000000"].map { NSColor(hex: $0)! }
    public var lineWidth: CGFloat = 4
    public var fontSize: CGFloat = 20
    public var outline = true
    public var launchAtLogin = false
    public var problems: [String] = []

    public init() {}

    public var saveURL: URL { URL(fileURLWithPath: (saveDir as NSString).expandingTildeInPath, isDirectory: true) }

    public static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/macos-screenshots/macos-screenshots.conf")

    public static let template = """
    # macos-screenshots — конфиг. Перечитывается сам при сохранении файла.

    # Модификаторы: cmd, shift, option, control. Клавиша: буква, цифра или f1–f12.
    # hotkey — область, hotkey_screen — весь экран, на котором курсор.
    hotkey = cmd+shift+4
    hotkey_screen = cmd+shift+3

    save_dir = ~/Pictures/Screenshots
    # Шаблон имени (формат DateFormatter, литералы в апострофах)
    file_name = 'Screenshot' yyyy-MM-dd 'at' HH.mm.ss

    # Инструмент сразу после выделения: rect, oval, arrow, text, callout, select
    tool = arrow

    # Первый цвет — по умолчанию
    colors = ff3b30, ffcc00, 34c759, 007aff, 000000
    line_width = 4
    font_size = 20
    # Белая обводка, чтобы пометки читались на любом фоне
    outline = true

    launch_at_login = false

    """

    public static func load(from url: URL = fileURL) -> Config {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? template.write(to: url, atomically: true, encoding: .utf8)
        }
        do { return parse(try String(contentsOf: url, encoding: .utf8)) } catch {
            var c = Config()
            c.problems = ["\(url.path): \(error.localizedDescription)"]
            return c
        }
    }

    public static func parse(_ text: String) -> Config {
        var c = Config()
        for (n, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, c.apply(parts[0], parts[1]) else {
                c.problems.append("строка \(n + 1): \(line)")
                continue
            }
        }
        return c
    }

    private mutating func apply(_ key: String, _ v: String) -> Bool {
        func bool() -> Bool? { ["true": true, "yes": true, "false": false, "no": false][v.lowercased()] }
        func size(_ range: ClosedRange<Double>) -> CGFloat? { Double(v).flatMap { range.contains($0) ? CGFloat($0) : nil } }
        switch key {
        case "hotkey": guard let x = HotkeySpec(v) else { return false }; hotkey = x
        case "hotkey_screen": guard let x = HotkeySpec(v) else { return false }; hotkeyScreen = x
        case "save_dir": guard !v.isEmpty else { return false }; saveDir = v
        case "file_name": guard !v.isEmpty else { return false }; fileName = v
        case "tool": guard let x = Tool(rawValue: v) else { return false }; tool = x
        case "colors":
            let xs = v.split(separator: ",").map { NSColor(hex: $0.trimmingCharacters(in: .whitespaces)) }
            guard !xs.isEmpty, !xs.contains(nil) else { return false }
            colors = xs.compactMap { $0 }
        case "line_width": guard let x = size(1...40) else { return false }; lineWidth = x
        case "font_size": guard let x = size(8...200) else { return false }; fontSize = x
        case "outline": guard let x = bool() else { return false }; outline = x
        case "launch_at_login": guard let x = bool() else { return false }; launchAtLogin = x
        default: return false
        }
        return true
    }
}

public struct HotkeySpec: Equatable {
    public var keyCode: UInt16
    public var command, shift, option, control: Bool

    public init(keyCode: UInt16, command: Bool, shift: Bool, option: Bool, control: Bool) {
        self.keyCode = keyCode
        self.command = command; self.shift = shift; self.option = option; self.control = control
    }

    /// Физические коды клавиш: хоткей не зависит от текущей раскладки.
    static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26,
        "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111,
    ]

    public init?(_ s: String) {
        self.init(keyCode: .max, command: false, shift: false, option: false, control: false)
        for p in s.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch p {
            case "cmd", "command": command = true
            case "shift": shift = true
            case "option", "alt", "opt": option = true
            case "control", "ctrl": control = true
            default:
                guard keyCode == .max, let code = Self.codes[p] else { return nil }
                keyCode = code
            }
        }
        // Голая буква как глобальный хоткей отобрала бы её у всех приложений.
        let isFunction = keyCode >= 96
        guard keyCode != .max, isFunction || command || option || control else { return nil }
    }

    public var display: String {
        let key = Self.codes.first { $0.value == keyCode }?.key.uppercased() ?? "?"
        return (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
    }
}

extension NSColor {
    public convenience init?(hex: String) {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}
