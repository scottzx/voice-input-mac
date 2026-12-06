import AppKit
import Combine
import VoiceInputCore

/// Owns the ⌃A quick-screenshot feature end to end: hotkey registration, the Screen
/// Recording permission path, the overlay session and its feedback pill.
/// `AppState` only holds one of these, so the feature merges without touching audio code.
@MainActor
final class ScreenshotCoordinator: ObservableObject {
    static let enabledKey = "quickScreenshotEnabled"

    @Published private(set) var enabled = true
    @Published private(set) var screenRecordingGranted = false
    @Published private(set) var hotkeyRegistered = false

    /// Mirrors the latest message into the menu/HUD status line.
    var onStatus: (@MainActor (String) -> Void)?

    private let hotkey = ScreenshotHotkey()
    private var session: ScreenshotSession?
    private var toast: ScreenshotToast?
    private var grabbing = false

    init() {
        enabled = (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool) ?? true
        screenRecordingGranted = ScreenCaptureAccess.isGranted
    }

    /// Called from `AppState.bootstrap()`.
    func bootstrap() {
        // `ScreenshotHotkey.onTrigger` is a plain (non-isolated) callback, so hop to the
        // main actor exactly like the dictation hotkeys do in `AppState`.
        hotkey.onTrigger = { [weak self] in
            Task { @MainActor in self?.start() }
        }
        applyHotkey()
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        applyHotkey()
    }

    func refreshPermission() {
        screenRecordingGranted = ScreenCaptureAccess.isGranted
    }

    /// Manual entry point (menu / settings); works even with the hotkey switched off.
    func start() {
        guard session == nil, !grabbing else { return }
        guard ScreenCaptureAccess.isGranted else {
            screenRecordingGranted = false
            requestScreenRecording()
            return
        }
        screenRecordingGranted = true
        grabbing = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.grabbing = false }
            do {
                let shots = try await ScreenGrabber.grab()
                guard self.session == nil else { return }
                let session = ScreenshotSession(shots: shots)
                session.onFinished = { [weak self] in self?.session = nil }
                session.onMessage = { [weak self] text, isError in self?.announce(text, isError: isError) }
                self.session = session
                session.present()
            } catch {
                self.announce(error.localizedDescription, isError: true)
            }
        }
    }

    /// Asks TCC, then tells the user exactly which pane to tick. The first grant only
    /// takes effect after a relaunch, so the message says so instead of retrying silently.
    func requestScreenRecording(openSettings: Bool = false) {
        ScreenCaptureAccess.request()
        refreshPermission()
        if screenRecordingGranted {
            announce("已获得屏幕录制权限", isError: false)
        } else {
            announce("截图需要「屏幕录制」权限：系统设置 › 隐私与安全性 › 屏幕录制，勾选 Voice Input 后重新打开本应用", isError: true)
            if openSettings {
                ScreenCaptureAccess.openSettings()
            }
        }
    }

    private func applyHotkey() {
        guard enabled else {
            hotkey.unregister()
            hotkeyRegistered = false
            return
        }
        hotkeyRegistered = hotkey.register()
        if !hotkeyRegistered {
            announce("⌃A 快捷键注册失败（可能已被其它 App 占用），可先用菜单里的「快速截图」", isError: true)
        }
    }

    private func announce(_ text: String, isError: Bool) {
        if toast == nil {
            toast = ScreenshotToast()
        }
        toast?.show(text, isError: isError)
        onStatus?(text)
    }
}

/// Compact feedback pill ("已复制截图到剪贴板" / "已保存到 ~/Desktop/…"). Frame-based like
/// `HUDController`: variable-width text in a borderless panel is fragile with SwiftUI.
@MainActor
final class ScreenshotToast {
    private static let height: CGFloat = 30
    private static let font = NSFont.systemFont(ofSize: 12, weight: .medium)

    private var panel: NSPanel?
    private var label: NSTextField?
    private var work: DispatchWorkItem?

    func show(_ text: String, isError: Bool) {
        work?.cancel()
        let panel = ensure()
        guard let label else { return }
        label.stringValue = text
        label.textColor = isError ? .systemYellow : .labelColor
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font]
        let textWidth = (text as NSString).size(withAttributes: attributes).width
        let size = NSSize(width: min(620, max(160, textWidth + 34)), height: Self.height)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        if let screen {
            let visible = screen.visibleFrame
            panel.setFrame(
                NSRect(x: visible.midX - size.width / 2, y: visible.minY + 44, width: size.width, height: size.height),
                display: true
            )
        }
        panel.orderFrontRegardless()
        let work = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
        self.work = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 4.0 : 1.8), execute: work)
    }

    private func ensure() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: Self.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 200, height: Self.height))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = Self.height / 2
        effect.layer?.masksToBounds = true
        effect.autoresizingMask = [.width, .height]

        let label = NSTextField(labelWithString: "")
        label.font = Self.font
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.drawsBackground = false
        label.isSelectable = false
        label.refusesFirstResponder = true
        label.frame = NSRect(x: 17, y: (Self.height - 16) / 2, width: 166, height: 16)
        label.autoresizingMask = [.width]

        effect.addSubview(label)
        panel.contentView = effect
        self.panel = panel
        self.label = label
        return panel
    }
}
