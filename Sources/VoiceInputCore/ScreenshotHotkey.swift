import AppKit
import Carbon.HIToolbox
import Foundation

/// Global ⌃A hotkey registered through Carbon, so it fires no matter which app is
/// frontmost. Kept separate from `HotkeyMonitor`: that one watches the dictation and
/// polish chords with NSEvent monitors and never claims a modifier combination, so the
/// two paths cannot interfere.
public final class ScreenshotHotkey {
    /// Bare ⌃A. Carbon matches the modifier set exactly, so ⌘⌃A / ⌃⇧A / ⌃⌥A keep
    /// belonging to the frontmost app.
    public static let keyCode: UInt32 = UInt32(kVK_ANSI_A)
    public static let carbonModifiers: UInt32 = UInt32(controlKey)
    /// Same key as an `NSEvent.keyCode`, for the local-monitor fallback path.
    public static let nibKeyCode: UInt16 = UInt16(kVK_ANSI_A)

    public var onTrigger: (() -> Void)?
    public private(set) var isRegistered = false

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let hotKeyID = EventHotKeyID(signature: OSType(0x5649_5348), id: 1) // 'VISH'

    public init() {}

    @discardableResult
    public func register() -> Bool {
        unregister()
        installHandler()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            Self.keyCode,
            Self.carbonModifiers,
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }
        hotKeyRef = ref
        isRegistered = true
        return true
    }

    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        isRegistered = false
    }

    deinit { unregister() }

    /// True only for a bare ⌃A: Control held, ⌘/⌥/⇧ absent. Caps lock is ignored so a
    /// user with the light on still gets the screenshot.
    public static func matchesControlA(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard keyCode == nibKeyCode else { return false }
        let flags = modifiers
            .intersection(.deviceIndependentFlagsMask)
            .subtracting(.capsLock)
        return flags == .control
    }

    private func installHandler() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var ref: EventHandlerRef?
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            Self.eventCallback,
            1,
            &spec,
            userData,
            &ref
        )
        if status == noErr {
            handlerRef = ref
        }
    }

    private static let eventCallback: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else { return noErr }
        var received = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &received
        )
        guard status == noErr else { return status }
        let hotkey = Unmanaged<ScreenshotHotkey>.fromOpaque(userData).takeUnretainedValue()
        hotkey.deliver(received)
        return noErr
    }

    private func deliver(_ id: EventHotKeyID) {
        guard id.signature == hotKeyID.signature, id.id == hotKeyID.id else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onTrigger?()
        }
    }
}
