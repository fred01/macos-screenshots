import AppKit
import ImageIO
import UniformTypeIdentifiers

public enum Export {
    /// Вырезать область из снимка экрана и нарисовать пометки в родном разрешении.
    /// `scale` — пикселей снимка на точку экрана.
    public static func render(_ screen: CGImage, scale: CGFloat, selection: CGRect, annotations: [Annotation]) -> CGImage? {
        let px = CGRect(x: selection.minX * scale, y: selection.minY * scale,
                        width: selection.width * scale, height: selection.height * scale).integral
            .intersection(CGRect(x: 0, y: 0, width: screen.width, height: screen.height))
        guard px.width >= 1, px.height >= 1, let crop = screen.cropping(to: px) else { return nil }
        guard let ctx = CGContext(data: nil, width: Int(px.width), height: Int(px.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(crop, in: CGRect(origin: .zero, size: px.size))
        ctx.translateBy(x: 0, y: px.height)
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -px.minX / scale, y: -px.minY / scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        annotations.forEach { $0.draw() }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// DPI в метаданных, чтобы retina-снимок вставлялся в документы в натуральном размере.
    public static func png(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        let dpi = 72 * scale
        CGImageDestinationAddImage(dst, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? data as Data : nil
    }

    public static func save(_ png: Data, config: Config, now: Date = Date()) throws -> URL {
        let dir = config.saveURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = config.fileName
        let base = f.string(from: now).replacingOccurrences(of: "/", with: "-")
        for n in 1... {
            let url = dir.appendingPathComponent(n == 1 ? "\(base).png" : "\(base) (\(n)).png")
            do {
                try png.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists { continue }
        }
        fatalError("unreachable")
    }
}

/// Кладёт PNG в буфер. Кодирование в фоне; устаревшие кадры отбрасываются,
/// так что в буфере всегда оказывается последнее состояние.
public final class Clipboard {
    private let board: NSPasteboard
    private let queue = DispatchQueue(label: "macos-screenshots.clipboard", qos: .userInitiated)
    private var generation = 0

    public init(board: NSPasteboard = .general) { self.board = board }

    var changeCount: Int { board.changeCount }

    public func put(_ image: CGImage, scale: CGFloat, done: @escaping (Bool) -> Void = { _ in }) {
        generation += 1
        let mine = generation
        queue.async {
            let png = Export.png(image, scale: scale)
            DispatchQueue.main.async {
                guard mine == self.generation else { return }
                guard let png else { return done(false) }
                self.board.clearContents()
                done(self.board.setData(png, forType: .png))
            }
        }
    }
}
