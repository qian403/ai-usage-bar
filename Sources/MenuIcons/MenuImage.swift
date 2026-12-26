import AppKit
import ImageIO

/// 匯入的圖示：驗證後縮成選單列用的小 PNG，之後不再讀原檔。
public struct MenuImage: Sendable {
    public enum Failure: Error, Equatable { case fileTooLarge, tooManyPixels, unreadable, empty, notSaved }

    /// 選單列圖示的高度與最大寬度（點）。
    public static let height = 18, maxWidth = 72
    public static let maxBytes = 10_000_000, maxPixels = 8192
    private static let scale = 2

    /// 兩倍解析度。
    public let png: Data
    /// 有透明背景而且沒有彩色，只取形狀也看得懂。
    public let suitsTemplate: Bool

    public init(contentsOf url: URL) throws(Failure) {
        // 先看大小再讀，免得把大檔整個載入。
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true, let size = values.fileSize else { throw .unreadable }
        guard size <= Self.maxBytes else { throw .fileTooLarge }
        guard let data = try? Data(contentsOf: url) else { throw .unreadable }
        try self.init(data)
    }

    public init(_ data: Data) throws(Failure) {
        guard data.count <= Self.maxBytes else { throw .fileTooLarge }
        let source = try Self.raster(data) ?? Self.vector(data)
        guard let source, source.size.width > 0, source.size.height > 0 else { throw .unreadable }
        let box = CGSize(width: Self.maxWidth * Self.scale, height: Self.height * Self.scale)
        let ratio = min(box.width / source.size.width, box.height / source.size.height)
        let width = max(1, Int((source.size.width * ratio).rounded())), height = max(1, Int((source.size.height * ratio).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw .unreadable }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        source.draw(in: CGRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1, respectFlipped: false,
                    hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()

        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self), let image = context.makeImage() else { throw .unreadable }
        var isVisible = false, isOpaque = true, isGray = true
        for pixel in 0..<width * height {
            let red = Int(bytes[pixel * 4]), green = Int(bytes[pixel * 4 + 1]), blue = Int(bytes[pixel * 4 + 2]), alpha = bytes[pixel * 4 + 3]
            if alpha > 25 { isVisible = true }
            if alpha < 230 { isOpaque = false }
            if max(red, green, blue) - min(red, green, blue) > 24 { isGray = false }
        }
        guard isVisible else { throw .empty }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw .unreadable }
        (self.png, suitsTemplate) = (png, !isOpaque && isGray)
    }

    public func write(to file: URL) throws(Failure) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: file, options: .atomic)
        } catch { throw .notSaved }
    }

    /// 由存著的 PNG 做出圖示；檔案壞了是 nil。
    public static func icon(_ png: Data, isTemplate: Bool) -> NSImage? {
        guard let rep = NSBitmapImageRep(data: png) else { return nil }
        rep.size = NSSize(width: Double(rep.pixelsWide) / Double(scale), height: Double(rep.pixelsHigh) / Double(scale))
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        image.isTemplate = isTemplate
        return image
    }

    /// 先只看尺寸，再解出縮圖，大圖不會整張攤開在記憶體裡。不是點陣圖時回傳 nil。
    private static func raster(_ data: Data) throws(Failure) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
        guard max(width, height) <= maxPixels else { throw .tooManyPixels }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: maxWidth * scale * 2] as [CFString: Any]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
    /// PDF 的第一頁或 SVG。
    private static func vector(_ data: Data) -> NSImage? { NSImage(data: data).flatMap { $0.isValid ? $0 : nil } }
}
