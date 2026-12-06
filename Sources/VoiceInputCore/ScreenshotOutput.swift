import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Naming and destination rules for saved screenshots.
public enum ScreenshotNaming {
    public static let prefix = "Screenshot"

    /// `Screenshot-YYYYMMDD-HHmmss.png`, built from components instead of `DateFormatter`
    /// so the result never depends on the user's locale or a cached formatter.
    public static func fileName(
        date: Date,
        timeZone: TimeZone = .current,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        var c = calendar
        c.timeZone = timeZone
        let g = c.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let date = pad(g.year ?? 1970, 4) + pad(g.month ?? 1) + pad(g.day ?? 1)
        let time = pad(g.hour ?? 0) + pad(g.minute ?? 0) + pad(g.second ?? 0)
        return "\(prefix)-\(date)-\(time).png"
    }

    /// `a.png` → `a-1.png` → `a-2.png`, so two captures in the same second never
    /// overwrite each other.
    public static func uniqueURL(_ url: URL, exists: (URL) -> Bool) -> URL {
        guard exists(url) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let dir = url.deletingLastPathComponent()
        var index = 1
        while index < 1000 {
            let name = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !exists(candidate) { return candidate }
            index += 1
        }
        return url
    }

    public static func uniqueURL(_ url: URL, fileManager: FileManager = .default) -> URL {
        uniqueURL(url, exists: { fileManager.fileExists(atPath: $0.path) })
    }

    /// `~/Desktop/Screenshot-…png` — shorter and friendlier in a toast than an absolute path.
    public static func displayPath(_ url: URL, home: String = NSHomeDirectory()) -> String {
        let root = home.hasSuffix("/") ? String(home.dropLast()) : home
        guard url.path.hasPrefix(root + "/") else { return url.path }
        return "~" + url.path.dropFirst(root.count)
    }

    private static func pad(_ value: Int, _ width: Int = 2) -> String {
        let text = String(value)
        return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
    }
}

/// Where quick saves land: Desktop, else Pictures, else the user's home folder.
public enum ScreenshotDestination {
    public static func directory(
        fileManager: FileManager = .default,
        home: String = NSHomeDirectory()
    ) -> URL {
        for search in [FileManager.SearchPathDirectory.desktopDirectory, .picturesDirectory] {
            if let url = fileManager.urls(for: search, in: .userDomainMask).first,
               fileManager.fileExists(atPath: url.path) {
                return url
            }
        }
        return URL(fileURLWithPath: home, isDirectory: true)
    }
}

/// PNG encoding, cropping and writing — ImageIO only, so it also runs headless in tests.
public enum ScreenshotPNG {
    public static func data(from image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    @discardableResult
    public static func write(_ image: CGImage, to url: URL) -> Bool {
        guard let data = data(from: image) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    /// Crop a captured display image to a pixel rect. Rejects a rect that falls partly
    /// outside the image instead of letting `cropping(to:)` shift it silently.
    public static func crop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        guard rect.minX >= 0, rect.minY >= 0,
              rect.maxX <= CGFloat(image.width), rect.maxY <= CGFloat(image.height),
              rect.width >= 1, rect.height >= 1 else {
            return nil
        }
        return image.cropping(to: rect)
    }

    /// Draw a `CGImage` upright inside an AppKit flipped (`isFlipped == true`) `CGContext`.
    /// CoreGraphics draws images bottom-up relative to the current CTM, so an already-flipped
    /// view context must be unflipped around `rect` before calling `CGContext.draw`.
    public static func drawUprightInFlippedContext(_ image: CGImage, in rect: CGRect, on ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: rect.origin.y + rect.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: CGPoint(x: rect.origin.x, y: 0), size: rect.size))
        ctx.restoreGState()
    }
}

/// Clipboard write for the ⌘C / Enter path. TIFF is added because a few older readers
/// still ignore the PNG type.
public enum ScreenshotClipboard {
    @discardableResult
    public static func copy(_ image: CGImage) -> Bool {
        guard let png = ScreenshotPNG.data(from: image) else { return false }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(data: png)?.representation(using: .tiff, properties: [:]) {
            item.setData(tiff, forType: .tiff)
        }
        let board = NSPasteboard.general
        guard board.clearContents() != 0 else { return false }
        return board.writeObjects([item])
    }

    @discardableResult
    public static func copyText(_ text: String) -> Bool {
        let board = NSPasteboard.general
        guard board.clearContents() != 0 else { return false }
        return board.setString(text, forType: .string)
    }
}
