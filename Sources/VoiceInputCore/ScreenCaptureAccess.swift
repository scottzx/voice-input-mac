import AppKit
import CoreGraphics
import Foundation

/// Screen Recording permission probes. `CGDisplayCreateImage` / ScreenCaptureKit both
/// return a desktop-picture-only image without this grant, so the app checks up front
/// and points the user at the right pane instead of silently capturing black.
public enum ScreenCaptureAccess {
    public static var isGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Shows the system prompt. First-time grants still need an app relaunch, so callers
    /// must re-read `isGranted` instead of trusting the return value alone.
    @discardableResult
    public static func request() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
