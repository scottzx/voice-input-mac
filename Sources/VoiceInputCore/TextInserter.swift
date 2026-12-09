import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import VoiceInputShared

public final class TextInserter {
    private var savedPasteboardItems: [NSPasteboardItem]?
    private var lastPasteChangeCount: Int?
    private var restoreWorkItem: DispatchWorkItem?
    private var opQueue: [InlineTextOperation] = []
    private var isProcessingOp = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private let pasteSettleSeconds: TimeInterval
    private let backspaceSettleProvider: (Int) -> TimeInterval
    private let deleteExecutor: ((Int) -> Bool)?
    private let insertExecutor: ((String) -> Bool)?

    public init() {
        self.pasteSettleSeconds = 0.075
        self.backspaceSettleProvider = Self.backspaceSettleDelay(for:)
        self.deleteExecutor = nil
        self.insertExecutor = nil
    }

    init(
        pasteSettleSeconds: TimeInterval,
        backspaceSettleProvider: @escaping (Int) -> TimeInterval,
        deleteExecutor: @escaping (Int) -> Bool,
        insertExecutor: @escaping (String) -> Bool
    ) {
        self.pasteSettleSeconds = pasteSettleSeconds
        self.backspaceSettleProvider = backspaceSettleProvider
        self.deleteExecutor = deleteExecutor
        self.insertExecutor = insertExecutor
    }

    public static func backspaceSettleDelay(for deleteCount: Int) -> TimeInterval {
        guard deleteCount > 0 else { return 0 }
        // Scale settle delay with backspace count so Chromium/Electron editors finish processing
        // all synthetic Backspace events before ⌘V pastes replacement text.
        return min(0.24, max(0.06, Double(deleteCount) * 0.003 + 0.04))
    }

    public var hasPendingOperations: Bool {
        isProcessingOp || !opQueue.isEmpty
    }

    /// Suspends on the main actor until all queued inline insert/replace operations have finished
    /// posting and settled in the target editor.
    @MainActor
    public func waitUntilIdle() async {
        guard hasPendingOperations else { return }
        await withCheckedContinuation { continuation in
            idleWaiters.append(continuation)
        }
    }

    public var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    public func promptAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static let syntheticEventMagic: Int64 = 0x56494D

    /// Insert at the current caret. True means the write was requested, not acknowledged by the app.
    @discardableResult
    public func insert(_ text: String) -> Bool {
        Self.insert(text, isTrusted: isTrusted, viaAX: insertViaAX, viaClipboard: pasteViaClipboard)
    }

    /// Sends `count` synthetic Backspace (`kVK_Delete`) keystrokes tagged with `syntheticEventMagic`.
    @discardableResult
    public func deleteBackward(count: Int) -> Bool {
        guard count > 0 else { return true }
        guard isTrusted, let source = CGEventSource(stateID: .privateState) else { return false }
        let keyCode = CGKeyCode(kVK_Delete)
        for _ in 0..<count {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
                return false
            }
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
        }
        return true
    }

    /// Executes a shared `InlineTextOperation` in strict FIFO order so a subsequent utterance's
    /// insert/replace can never overtake an earlier replace's delayed paste or clobber the clipboard.
    @discardableResult
    public func apply(_ operation: InlineTextOperation) -> Bool {
        if deleteExecutor == nil && insertExecutor == nil && !isTrusted {
            return false
        }
        opQueue.append(operation)
        if !isProcessingOp {
            drainOperationQueue()
        }
        return true
    }

    private func drainOperationQueue() {
        guard !opQueue.isEmpty else {
            isProcessingOp = false
            let waiters = idleWaiters
            idleWaiters.removeAll(keepingCapacity: true)
            for waiter in waiters {
                waiter.resume()
            }
            return
        }
        isProcessingOp = true
        let operation = opQueue.removeFirst()

        let runDelete: (Int) -> Bool = { [weak self] count in
            guard let self else { return false }
            if let custom = self.deleteExecutor { return custom(count) }
            return self.deleteBackward(count: count)
        }
        let runInsert: (String) -> Bool = { [weak self] text in
            guard let self else { return false }
            if let custom = self.insertExecutor { return custom(text) }
            return self.insert(text)
        }

        switch operation {
        case .insert(let text):
            guard !text.isEmpty else {
                drainOperationQueue()
                return
            }
            _ = runInsert(text)
            scheduleNextOp(after: pasteSettleSeconds)

        case .replace(let deleteCount, let insertText):
            if deleteCount > 0 {
                _ = runDelete(deleteCount)
            }
            let bsDelay = backspaceSettleProvider(deleteCount)
            if insertText.isEmpty {
                scheduleNextOp(after: bsDelay)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + bsDelay) { [weak self] in
                    guard let self else { return }
                    _ = runInsert(insertText)
                    self.scheduleNextOp(after: self.pasteSettleSeconds)
                }
            }
        }
    }

    private func scheduleNextOp(after delay: TimeInterval) {
        if delay <= 0 {
            DispatchQueue.main.async { [weak self] in
                self?.drainOperationQueue()
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.drainOperationQueue()
            }
        }
    }

    /// Reads up to `maxChars` immediately preceding the caret in the focused AX control.
    /// Returns `nil` if the control is secure or does not expose value + selection range.
    public func readTextBeforeCaret(maxChars: Int = 200) -> String? {
        guard isTrusted, let element = focusedElement(), !isSecureElement(element) else { return nil }
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
              let fullText = valueRef as? String else {
            return nil
        }
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef else {
            return nil
        }
        var cfRange = CFRange(location: 0, length: 0)
        guard CFGetTypeID(rangeRef) == AXValueGetTypeID(),
              AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange) else {
            return nil
        }
        let nsText = fullText as NSString
        let caretUTF16 = max(0, min(cfRange.location, nsText.length))
        let startUTF16 = max(0, caretUTF16 - maxChars * 2)
        let slice = nsText.substring(with: NSRange(location: startUTF16, length: caretUTF16 - startUTF16))
        return String(slice.suffix(maxChars))
    }

    static func insert(
        _ text: String,
        isTrusted: Bool,
        viaAX: (String) -> Bool,
        viaClipboard: (String) -> Bool
    ) -> Bool {
        guard !text.isEmpty else { return true }
        guard isTrusted else { return false }
        // Chromium web editors may acknowledge AXSelectedText without inserting.
        // Paste first so the editor receives its normal paste/input events.
        // Only fall back when no paste event was posted; never insert twice.
        if viaClipboard(text) { return true }
        return viaAX(text)
    }

    /// Read currently selected text. Prefers Accessibility, falls back to simulated ⌘C.
    public func readSelection() -> String? {
        if let ax = readSelectionViaAX(), !ax.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ax
        }
        return readSelectionViaClipboard()
    }

    /// Read the currently focused element's selection via Accessibility. Nil if no focus or no selection.
    public func readSelectionViaAX() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let copy = AXUIElementCopyAttributeValue(
            system,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard copy == .success, let focusedRef else { return nil }
        let element = unsafeBitCast(focusedRef, to: AXUIElement.self)
        var selectionRef: CFTypeRef?
        let sel = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            &selectionRef
        )
        guard sel == .success, let selectionRef else { return nil }
        let raw = unsafeBitCast(selectionRef, to: CFString.self) as String
        return raw.isEmpty ? nil : raw
    }

    /// Read selection by simulating ⌘C and observing the pasteboard.
    public func readSelectionViaClipboard() -> String? {
        guard isTrusted else { return nil }
        let board = NSPasteboard.general
        let initialChangeCount = board.changeCount

        guard sendCopyShortcut() else { return nil }

        let start = Date()
        while board.changeCount == initialChangeCount && Date().timeIntervalSince(start) < 0.15 {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        guard board.changeCount != initialChangeCount else {
            return nil
        }

        let copied = board.string(forType: .string)
        guard let copied, !copied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return copied
    }

    private func sendCopyShortcut() -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        let cmdKey = CGKeyCode(kVK_Command)
        let cKey = CGKeyCode(kVK_ANSI_C)
        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: cmdKey, keyDown: true),
              let cDown = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: true),
              let cUp = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: cmdKey, keyDown: false) else {
            return false
        }
        cDown.flags = .maskCommand
        cUp.flags = .maskCommand
        cmdDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
        cDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
        cUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
        cmdUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)

        cmdDown.post(tap: .cgSessionEventTap)
        cDown.post(tap: .cgSessionEventTap)
        cUp.post(tap: .cgSessionEventTap)
        cmdUp.post(tap: .cgSessionEventTap)
        return true
    }

    public struct FocusedFieldSnapshot: Equatable, Sendable {
        public let value: String
        public let isSecure: Bool
        public let bundleIdentifier: String?

        public init(value: String, isSecure: Bool, bundleIdentifier: String?) {
            self.value = value
            self.isSecure = isSecure
            self.bundleIdentifier = bundleIdentifier
        }
    }

    /// True when the focused control is a secure/password field; false when unknown or AX is unavailable.
    public func isFocusedFieldSecure() -> Bool {
        guard isTrusted, let element = focusedElement() else { return false }
        return isSecureElement(element)
    }

    /// Read-only Accessibility snapshot of the currently focused text control for
    /// short-window correction observation. Never reads secure/password fields.
    public func readFocusedFieldSnapshot(maxLength: Int = 20_000) -> FocusedFieldSnapshot? {
        guard isTrusted, let element = focusedElement() else { return nil }
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if isSecureElement(element) {
            return FocusedFieldSnapshot(value: "", isSecure: true, bundleIdentifier: bundleID)
        }
        var valueRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            element,
            kAXValueAttribute as CFString,
            &valueRef
        )
        guard status == .success, let valueRef, let str = valueRef as? String else {
            return nil
        }
        guard str.count <= maxLength else { return nil }
        return FocusedFieldSnapshot(value: str, isSecure: false, bundleIdentifier: bundleID)
    }

    private func isSecureElement(_ element: AXUIElement) -> Bool {
        for attr in [kAXRoleAttribute, kAXSubroleAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
               let text = ref as? String {
                let lower = text.lowercased()
                if lower.contains("secure") || lower.contains("password") {
                    return true
                }
            }
        }
        return false
    }

    private func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let copy = AXUIElementCopyAttributeValue(
            system,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard copy == .success, let focusedRef else { return nil }
        return unsafeBitCast(focusedRef, to: AXUIElement.self)
    }

    private func insertViaAX(_ text: String) -> Bool {
        let system = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let copy = AXUIElementCopyAttributeValue(
            system,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard copy == .success, let focusedRef else { return false }
        let element = unsafeBitCast(focusedRef, to: AXUIElement.self)
        let set = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFString
        )
        return set == .success
    }

    private func pasteViaClipboard(_ text: String) -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return false
        }

        let board = NSPasteboard.general
        // Preserve the user's original clipboard across back-to-back streaming pastes.
        if savedPasteboardItems == nil || board.changeCount != lastPasteChangeCount {
            savedPasteboardItems = board.pasteboardItems?.map { item in
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) {
                        copy.setData(data, forType: type)
                    }
                }
                return copy
            } ?? []
        }
        let originalItems = savedPasteboardItems ?? []
        board.clearContents()
        guard board.setString(text, forType: .string) else {
            board.writeObjects(originalItems)
            savedPasteboardItems = nil
            lastPasteChangeCount = nil
            return false
        }
        let changeCount = board.changeCount
        lastPasteChangeCount = changeCount
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)

        restoreWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            defer {
                self.savedPasteboardItems = nil
                self.lastPasteChangeCount = nil
                self.restoreWorkItem = nil
            }
            // A newer copy operation belongs to the user; do not overwrite it.
            guard board.changeCount == changeCount else { return }
            board.clearContents()
            if !originalItems.isEmpty {
                board.writeObjects(originalItems)
            }
        }
        restoreWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
        return true
    }
}
