import AppKit
import ScreenCaptureKit
import VoiceInputCore

/// One display grabbed at native resolution: its AppKit frame plus the captured pixels.
struct ScreenShot {
    let frame: CGRect
    let image: CGImage
}

enum ScreenGrabError: LocalizedError {
    case permission
    case noDisplay

    var errorDescription: String? {
        switch self {
        case .permission:
            return "需要「屏幕录制」权限才能截图。"
        case .noDisplay:
            return "没有可截图的显示器。"
        }
    }
}

/// Whole-display grabs through ScreenCaptureKit (`SCScreenshotManager`, macOS 14+), one
/// image per `NSScreen`, so a multi-monitor selection always crops the right panel.
@MainActor
enum ScreenGrabber {
    static func grab() async throws -> [ScreenShot] {
        guard ScreenCaptureAccess.isGranted else { throw ScreenGrabError.permission }
        let content = try await SCShareableContent.current
        var shots: [ScreenShot] = []
        for screen in NSScreen.screens {
            guard let displayID = displayID(of: screen),
                  let display = content.displays.first(where: { $0.displayID == displayID }) else {
                continue
            }
            if let image = try? await capture(display) {
                shots.append(ScreenShot(frame: screen.frame, image: image))
            }
        }
        guard !shots.isEmpty else {
            throw ScreenCaptureAccess.isGranted ? ScreenGrabError.noDisplay : ScreenGrabError.permission
        }
        return shots
    }

    private static func capture(_ display: SCDisplay) async throws -> CGImage {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        // Native panel resolution: the crop math then needs no resampling at all.
        config.width = Int(display.width)
        config.height = Int(display.height)
        config.showsCursor = false
        return try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? ScreenGrabError.noDisplay)
                }
            }
        }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(truncating: number)
    }
}
