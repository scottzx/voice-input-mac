import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import VoiceInputShared

public final class TextInserter {
    private struct QueuedOperation {
        let operation: InlineTextOperation
        let expectedDeletedText: String?
    }

    private var savedPasteboardItems: [NSPasteboardItem]?
    private var lastPasteChangeCount: Int?
    private var restoreWorkItem: DispatchWorkItem?
    private var opQueue: [QueuedOperation] = []
    private var isProcessingOp = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private let pasteSettleSeconds: TimeInterval
    private let backspaceBatchSize: Int
    private let backspaceBatchDelaySeconds: TimeInterval
    private let backspaceSettleProvider: (Int) -> TimeInterval
    private let selectTrailingExecutor: ((String) -> Bool)?
    private let readBeforeCaretExecutor: ((Int) -> String?)?
    private let deleteExecutor: ((Int) -> Bool)?
    private let insertExecutor: ((String) -> Bool)?
    public private(set) var lastReplaceMode: String = ""
    public private(set) var lastInsertMode: String = ""

    public init() {
        self.pasteSettleSeconds = 0.075
        self.backspaceBatchSize = 8
        self.backspaceBatchDelaySeconds = 0.012
        self.backspaceSettleProvider = Self.backspaceSettleDelay(for:)
        self.selectTrailingExecutor = nil
        self.readBeforeCaretExecutor = nil
        self.deleteExecutor = nil
        self.insertExecutor = nil
    }

    init(
        pasteSettleSeconds: TimeInterval,
        backspaceBatchSize: Int = 8,
        backspaceBatchDelaySeconds: TimeInterval = 0.005,
        backspaceSettleProvider: @escaping (Int) -> TimeInterval,
        selectTrailingExecutor: ((String) -> Bool)? = nil,
        readBeforeCaretExecutor: ((Int) -> String?)? = nil,
        deleteExecutor: @escaping (Int) -> Bool,
        insertExecutor: @escaping (String) -> Bool
    ) {
        self.pasteSettleSeconds = pasteSettleSeconds
        self.backspaceBatchSize = max(1, backspaceBatchSize)
        self.backspaceBatchDelaySeconds = max(0, backspaceBatchDelaySeconds)
        self.backspaceSettleProvider = backspaceSettleProvider
        self.selectTrailingExecutor = selectTrailingExecutor
        self.readBeforeCaretExecutor = readBeforeCaretExecutor
        self.deleteExecutor = deleteExecutor
        self.insertExecutor = insertExecutor
    }

    public static func backspaceSettleDelay(for deleteCount: Int) -> TimeInterval {
        guard deleteCount > 0 else { return 0 }
        // Conservative settle delay for apps where AX range selection & readback are unavailable.
        return min(0.60, max(0.08, Double(deleteCount) * 0.008 + 0.05))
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

    /// Insert at the current caret. Prefers verified native Accessibility direct write
    /// (`kAXSelectedTextAttribute`), falling back to clipboard `⌘V` when the target app does not
    /// expose verifiable AX text or ignores AX writes (e.g. Electron / Chromium / WeChat).
    @discardableResult
    public func insert(_ text: String) -> Bool {
        var usedMode = ""
        let ok = Self.insert(
            text,
            isTrusted: isTrusted,
            viaAX: { [weak self] value in
                guard let self else { return false }
                let wrote = self.insertViaAX(value)
                if wrote { usedMode = "axDirect" }
                return wrote
            },
            viaClipboard: { [weak self] value in
                guard let self else { return false }
                let pasted = self.pasteViaClipboard(value)
                if pasted { usedMode = "clipboard" }
                return pasted
            }
        )
        if !usedMode.isEmpty {
            lastInsertMode = usedMode
        }
        return ok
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
            // Explicitly clear modifier flags so a held ⌘/⌥ hotkey can never turn Backspace into
            // ⌘+Backspace (delete whole line) or ⌥+Backspace (delete word).
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
        }
        return true
    }

    /// Executes a shared `InlineTextOperation` in strict FIFO order so a subsequent utterance's
    /// insert/replace can never overtake an earlier replace's delayed paste or clobber the clipboard.
    ///
    /// When `expectedDeletedText` is provided for `.replace`, prefers atomic AX range selection +
    /// a single `⌘V` (zero synthetic Backspaces), falling back to paced Backspace batches verified
    /// via AX readback before pasting.
    @discardableResult
    public func apply(_ operation: InlineTextOperation, expectedDeletedText: String? = nil) -> Bool {
        if deleteExecutor == nil && insertExecutor == nil && !isTrusted {
            return false
        }
        opQueue.append(QueuedOperation(operation: operation, expectedDeletedText: expectedDeletedText))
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
        let item = opQueue.removeFirst()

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
        let runSelectTrailing: (String) -> Bool = { [weak self] target in
            guard let self else { return false }
            if let custom = self.selectTrailingExecutor { return custom(target) }
            if self.deleteExecutor != nil || self.insertExecutor != nil { return false }
            return self.selectTrailingTextViaAX(target)
        }
        let runReadBeforeCaret: (Int) -> String? = { [weak self] maxChars in
            guard let self else { return nil }
            if let custom = self.readBeforeCaretExecutor { return custom(maxChars) }
            if self.deleteExecutor != nil || self.insertExecutor != nil { return nil }
            return self.readTextBeforeCaret(maxChars: maxChars)
        }

        switch item.operation {
        case .insert(let text):
            guard !text.isEmpty else {
                drainOperationQueue()
                return
            }
            lastInsertMode = ""
            _ = runInsert(text)
            let delay = (lastInsertMode == "axDirect") ? 0 : pasteSettleSeconds
            scheduleNextOp(after: delay)

        case .replace(let deleteCount, let insertText):
            // Fast path: atomically select the exact trailing text via AX and replace via verified
            // `kAXSelectedTextAttribute` (zero clipboard, zero Backspaces), falling back to a single ⌘V.
            if deleteCount > 0,
               let expected = item.expectedDeletedText,
               !expected.isEmpty,
               runSelectTrailing(expected) {
                if insertText.isEmpty {
                    if deleteExecutor == nil && insertExecutor == nil && insertViaAX("") {
                        lastReplaceMode = "axDirect"
                        scheduleNextOp(after: 0)
                    } else {
                        lastReplaceMode = "axSelect"
                        _ = runDelete(1)
                        scheduleNextOp(after: 0.05)
                    }
                } else {
                    lastInsertMode = ""
                    _ = runInsert(insertText)
                    lastReplaceMode = (lastInsertMode == "axDirect") ? "axDirect" : "axSelect"
                    let delay = (lastInsertMode == "axDirect") ? 0 : pasteSettleSeconds
                    scheduleNextOp(after: delay)
                }
                return
            }

            // Fallback path: send Backspaces in paced batches, then wait until AX readback confirms
            // deletion finished (or a scaled settle timeout elapses) before pasting `insertText`.
            lastReplaceMode = "backspace"
            let maxRead = max(200, deleteCount + 30)
            let beforeSnapshot = (deleteCount > 0) ? runReadBeforeCaret(maxRead) : nil
            let expectedAfterDelete: String?
            if let beforeSnapshot,
               let expected = item.expectedDeletedText,
               !expected.isEmpty,
               beforeSnapshot.hasSuffix(expected) {
                expectedAfterDelete = String(beforeSnapshot.dropLast(expected.count))
            } else {
                expectedAfterDelete = nil
            }

            sendBackspacesPaced(remaining: deleteCount, runDelete: runDelete) { [weak self] in
                guard let self else { return }
                let finishReplace = { [weak self] in
                    guard let self else { return }
                    if insertText.isEmpty {
                        self.drainOperationQueue()
                    } else {
                        _ = runInsert(insertText)
                        self.scheduleNextOp(after: self.pasteSettleSeconds)
                    }
                }

                if let expectedAfterDelete, let beforeSnapshot {
                    let maxWait = min(1.5, max(0.35, Double(deleteCount) * 0.015))
                    let deadline = Date().addingTimeInterval(maxWait)
                    self.waitForDeletionSettled(
                        expectedPrefix: expectedAfterDelete,
                        expectedMaxLength: beforeSnapshot.count - (item.expectedDeletedText?.count ?? deleteCount),
                        maxRead: maxRead,
                        deadline: deadline,
                        readBeforeCaret: runReadBeforeCaret,
                        completion: finishReplace
                    )
                } else {
                    let bsDelay = self.backspaceSettleProvider(deleteCount)
                    if bsDelay <= 0 {
                        finishReplace()
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + bsDelay, execute: finishReplace)
                    }
                }
            }
        }
    }

    private func sendBackspacesPaced(
        remaining: Int,
        runDelete: @escaping (Int) -> Bool,
        completion: @escaping () -> Void
    ) {
        guard remaining > 0 else {
            completion()
            return
        }
        let batch = min(remaining, backspaceBatchSize)
        _ = runDelete(batch)
        let left = remaining - batch
        guard left > 0 else {
            completion()
            return
        }
        if backspaceBatchDelaySeconds <= 0 {
            DispatchQueue.main.async { [weak self] in
                self?.sendBackspacesPaced(remaining: left, runDelete: runDelete, completion: completion)
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + backspaceBatchDelaySeconds) { [weak self] in
                self?.sendBackspacesPaced(remaining: left, runDelete: runDelete, completion: completion)
            }
        }
    }

    private func waitForDeletionSettled(
        expectedPrefix: String,
        expectedMaxLength: Int,
        maxRead: Int,
        deadline: Date,
        readBeforeCaret: @escaping (Int) -> String?,
        completion: @escaping () -> Void
    ) {
        if let current = readBeforeCaret(maxRead) {
            let anchor = String(expectedPrefix.suffix(12))
            if current.count <= expectedMaxLength && (anchor.isEmpty || current.hasSuffix(anchor)) {
                completion()
                return
            }
        }
        if Date() >= deadline {
            completion()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.020) { [weak self] in
            self?.waitForDeletionSettled(
                expectedPrefix: expectedPrefix,
                expectedMaxLength: expectedMaxLength,
                maxRead: maxRead,
                deadline: deadline,
                readBeforeCaret: readBeforeCaret,
                completion: completion
            )
        }
    }

    /// Selects `expectedText` immediately preceding the caret via Accessibility and verifies the
    /// host control actually updated `kAXSelectedTextAttribute` to match `expectedText`.
    /// Restores the collapsed caret and returns `false` if the control ignores AX selection writes.
    private func selectTrailingTextViaAX(_ expectedText: String) -> Bool {
        guard isTrusted, !expectedText.isEmpty, let element = focusedElement(), !isSecureElement(element) else {
            return false
        }
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
              let fullText = valueRef as? String else {
            return false
        }
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef else {
            return false
        }
        var caretRange = CFRange(location: 0, length: 0)
        guard CFGetTypeID(rangeRef) == AXValueGetTypeID(),
              AXValueGetValue(rangeRef as! AXValue, .cfRange, &caretRange),
              caretRange.length == 0 else {
            return false
        }
        let nsText = fullText as NSString
        let expectedUTF16Len = (expectedText as NSString).length
        let caretUTF16 = caretRange.location
        guard caretUTF16 >= expectedUTF16Len, caretUTF16 <= nsText.length else {
            return false
        }
        let targetRange = NSRange(location: caretUTF16 - expectedUTF16Len, length: expectedUTF16Len)
        let actualSlice = nsText.substring(with: targetRange)
        guard actualSlice == expectedText else {
            return false
        }

        var cfSelect = CFRange(location: targetRange.location, length: targetRange.length)
        guard let selectVal = AXValueCreate(.cfRange, &cfSelect),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, selectVal) == .success else {
            return false
        }
        if readSelectionViaAX() == expectedText {
            return true
        }
        // Control ignored or mangled AX selection; restore collapsed caret before falling back.
        var restore = CFRange(location: caretUTF16, length: 0)
        if let restoreVal = AXValueCreate(.cfRange, &restore) {
            _ = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, restoreVal)
        }
        return false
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
        // Prefer verified native Accessibility direct write (zero clipboard touch, zero ⌘V flicker).
        // `viaAX` must read back and confirm mutation so silent Electron/Web no-ops fall back to paste.
        if viaAX(text) { return true }
        return viaClipboard(text)
    }

    enum AXDirectWriteOutcome: Equatable {
        case verified
        case unchangedFallbackToPaste
        case mutatedDoNotDoubleInsert
    }

    /// Evaluates whether setting `kAXSelectedTextAttribute` to `writtenText` actually mutated the control.
    /// - `.verified`: value & slice match the expected post-write state.
    /// - `.unchangedFallbackToPaste`: value & selection did not change at all (silent Chromium/Electron no-op) → safe to fall back to `⌘V`.
    /// - `.mutatedDoNotDoubleInsert`: control changed (e.g. normalized newlines/auto-formatted) → treat as applied to avoid double insertion.
    static func evaluateAXDirectWrite(
        writtenText: String,
        beforeValue: String,
        beforeRange: NSRange,
        afterValue: String,
        afterRange: NSRange
    ) -> AXDirectWriteOutcome {
        let beforeNS = beforeValue as NSString
        let afterNS = afterValue as NSString
        let writtenNS = writtenText as NSString
        let expectedLen = beforeNS.length - beforeRange.length + writtenNS.length
        let expectedCaret = beforeRange.location + writtenNS.length

        if afterNS.length == expectedLen,
           expectedCaret <= afterNS.length,
           afterRange.length == 0,
           afterRange.location == expectedCaret {
            let slice = afterNS.substring(with: NSRange(location: beforeRange.location, length: writtenNS.length))
            if slice == writtenText {
                return .verified
            }
        }

        if afterValue == beforeValue && afterRange == beforeRange {
            return .unchangedFallbackToPaste
        }
        return .mutatedDoNotDoubleInsert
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
        guard isTrusted, let element = focusedElement(), !isSecureElement(element) else { return false }

        var isSettable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &isSettable) == .success,
              isSettable.boolValue else {
            return false
        }

        // Require readable pre-write value & selection range so we can verify the write actually landed
        // instead of trusting a silent `.success` from Electron/Chromium webviews.
        guard let beforeSnapshot = readAXValueAndRange(element) else {
            return false
        }

        // Guard against bogus out-of-bounds AX ranges before mutating.
        let beforeNSLen = (beforeSnapshot.value as NSString).length
        guard beforeSnapshot.range.location >= 0,
              beforeSnapshot.range.length >= 0,
              beforeSnapshot.range.location + beforeSnapshot.range.length <= beforeNSLen else {
            return false
        }

        // If deleting an empty selection, nothing to do.
        if text.isEmpty && beforeSnapshot.range.length == 0 {
            return true
        }

        let setStatus = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFString
        )
        guard setStatus == .success else { return false }

        guard let afterSnapshot = readAXValueAndRange(element) else {
            return false
        }

        switch Self.evaluateAXDirectWrite(
            writtenText: text,
            beforeValue: beforeSnapshot.value,
            beforeRange: beforeSnapshot.range,
            afterValue: afterSnapshot.value,
            afterRange: afterSnapshot.range
        ) {
        case .verified, .mutatedDoNotDoubleInsert:
            return true
        case .unchangedFallbackToPaste:
            return false
        }
    }

    private func readAXValueAndRange(_ element: AXUIElement) -> (value: String, range: NSRange)? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
              let value = valueRef as? String else {
            return nil
        }
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef,
              CFGetTypeID(rangeRef) == AXValueGetTypeID() else {
            return nil
        }
        var cfRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange),
              cfRange.location >= 0,
              cfRange.length >= 0 else {
            return nil
        }
        return (value, NSRange(location: cfRange.location, length: cfRange.length))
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
