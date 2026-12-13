import AppKit
import CryptoKit
import ImageIO

/// A local thumbnail for one shelf row. Never change the signed bundle or its cloud icon.
struct ShelfCover {
    let file: URL

    init(_ entry: LibraryEntry, root: URL = Paths.support) {
        let identity = [entry.path, entry.bundleID, entry.titleID ?? ""].joined(separator: "\0")
        let name = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        file = root.appendingPathComponent("ShelfCovers", isDirectory: true).appendingPathComponent(name + ".png")
    }

    func read() -> NSImage? {
        guard let data = try? Data(contentsOf: file), let image = NSImage(data: data), image.isValid else { return nil }
        return image
    }

    func replace(with input: URL?) throws {
        let fm = FileManager.default
        guard let input else {
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            return
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512
        ]
        guard input.isFileURL,
              let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw CocoaError(.fileReadCorruptFile) }
        let side = min(image.width, image.height)
        let bounds = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
        guard side > 0, let square = image.cropping(to: bounds),
              let data = NSBitmapImageRep(cgImage: square).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileReadCorruptFile) }
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }
}
