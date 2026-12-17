import UIKit

enum KeyboardDisplayMode {
    case voiceBar
    case typing
}

final class KeyboardViewController: UIInputViewController {
    private enum Height {
        /// Compact single-row voice capsule bar (iOS appends its own ~55pt bottom bar on Face ID devices).
        static let voice: CGFloat = 52
        /// Balanced iOS-native typing keyboard (36pt toolbar + 52pt candidate bar + 4×44pt key rows with 11pt spacing).
        /// The candidate bar is taller than a native strip so the five primary choices are 44pt tap targets.
        static let typing: CGFloat = 308
    }

    private let voiceBarView = VoiceBarView()
    private let compactKeyboardView = CompactKeyboardView()
    private let notificationBridge = DarwinNotificationBridge()

    private var heightConstraint: NSLayoutConstraint?
    private var activeSubviewConstraints: [NSLayoutConstraint] = []
    private var mode: KeyboardDisplayMode = .voiceBar
    private let inlineEditor = InlineUtteranceEditor()
    private var deleteRepeatTimer: Timer?
    private var freshnessTimer: Timer?
    private var resultSyncTimer: Timer?
    private var commandAckTimer: Timer?
    private var isViewVisible = false
    private var isJumpingToHost = false

    override func viewDidLoad() {
        super.viewDidLoad()
        if let inputView {
            inputView.backgroundColor = .clear
            if #available(iOS 16.0, *) {
                inputView.allowsSelfSizing = true
            }
        } else {
            view.backgroundColor = .clear
        }
        setupSubviewHierarchy()
        wireDelegates()
        logKeyboard("keyboard viewDidLoad hasFullAccess=\(hasFullAccess)")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        isJumpingToHost = false
        subscribeNotifications()
        refreshStatusUI()
        consumePendingResultIfNeeded()
        syncKeyboardTypeLayout()
        voiceBarView.setShowsGlobe(needsInputModeSwitchKey)
        if !hasFullAccess {
            mode = .typing
        }
        updateFullAccessUI()
        activateHeightConstraintIfNeeded()
        applyMode(mode, animated: false)
        startFreshnessTimer()
        if hasFullAccess {
            let status = VoiceIPCStore.shared.readStatus()
            if status.isSessionFresh() {
                let cmd = sendCommand(.keyboardAppeared)
                scheduleLivenessCheck(for: cmd, baselineUpdatedAt: status.updatedAt, autoWakeOnTimeout: false)
            }
        }
        logKeyboard("keyboard viewWillAppear hasFullAccess=\(hasFullAccess)")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isViewVisible = true
        subscribeNotifications()
        refreshStatusUI()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isViewVisible = false
        // Critical: detach Darwin observers immediately so a hidden/cached UIInputViewController
        // instance can never steal IPC results from the next visible keyboard instance.
        notificationBridge.stopAll()
        stopFreshnessTimer()
        stopResultSyncTimer()
        stopCommandAckTimer()
        stopContinuousDelete()
        compactKeyboardView.commitPendingCompositionIfNeeded()
        inlineEditor.commitActive()
        if hasFullAccess, !isJumpingToHost, VoiceIPCStore.shared.readStatus().isSessionFresh() {
            sendCommand(.keyboardDismissed)
        }
        logKeyboard("keyboard viewWillDisappear jumping=\(isJumpingToHost)")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isViewVisible = false
        notificationBridge.stopAll()
        stopFreshnessTimer()
        stopResultSyncTimer()
        stopCommandAckTimer()
    }

    override func updateViewConstraints() {
        activateHeightConstraintIfNeeded()
        super.updateViewConstraints()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        syncKeyboardTypeLayout()
    }

    private func syncKeyboardTypeLayout() {
        let type = textDocumentProxy.keyboardType ?? .default
        switch type {
        case .numberPad, .decimalPad, .phonePad, .numbersAndPunctuation:
            compactKeyboardView.applyLayout(.numericDecimal)
            if mode == .voiceBar {
                applyMode(.typing, animated: true)
            }
        default:
            compactKeyboardView.applyPreferredLayout(for: type)
        }
    }

    private func setupSubviewHierarchy() {
        voiceBarView.translatesAutoresizingMaskIntoConstraints = false
        compactKeyboardView.translatesAutoresizingMaskIntoConstraints = false
        mountActiveModeView(.voiceBar)
    }

    /// Mounts ONLY the active mode view into `view` so a hidden full keyboard's vertical AutoLayout
    /// constraints can never stretch the compact voice-only bar height.
    private func mountActiveModeView(_ targetMode: KeyboardDisplayMode) {
        let activeView: UIView = (targetMode == .voiceBar) ? voiceBarView : compactKeyboardView
        let inactiveView: UIView = (targetMode == .voiceBar) ? compactKeyboardView : voiceBarView

        if inactiveView.superview != nil {
            NSLayoutConstraint.deactivate(activeSubviewConstraints)
            activeSubviewConstraints.removeAll()
            inactiveView.removeFromSuperview()
        }

        if activeView.superview == nil {
            view.addSubview(activeView)
            activeSubviewConstraints = [
                activeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                activeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                activeView.topAnchor.constraint(equalTo: view.topAnchor),
                activeView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ]
            NSLayoutConstraint.activate(activeSubviewConstraints)
        }
        activeView.isHidden = false
    }

    private func wireDelegates() {
        voiceBarView.delegate = self
        compactKeyboardView.delegate = self
    }

    private func subscribeNotifications() {
        notificationBridge.observe(VoiceDarwinNotification.status) { [weak self] in
            self?.stopCommandAckTimer()
            self?.refreshStatusUI()
        }
        notificationBridge.observe(VoiceDarwinNotification.result) { [weak self] in
            self?.consumePendingResultIfNeeded()
        }
    }

    private func activateHeightConstraintIfNeeded() {
        guard let host = inputView ?? view else { return }
        if heightConstraint == nil {
            let c = host.heightAnchor.constraint(equalToConstant: Height.voice)
            c.priority = UILayoutPriority(999)
            c.isActive = true
            heightConstraint = c
        }
    }

    private func applyMode(_ newMode: KeyboardDisplayMode, animated: Bool) {
        mode = newMode
        let target = newMode == .voiceBar ? Height.voice : Height.typing
        mountActiveModeView(newMode)
        heightConstraint?.constant = target

        let updates: () -> Void = {
            self.inputView?.superview?.layoutIfNeeded()
            self.view.superview?.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.22, animations: updates)
        } else {
            updates()
        }
    }

    private func refreshStatusUI() {
        guard isViewVisible else { return }
        let status = VoiceIPCStore.shared.readStatus()
        voiceBarView.apply(status: status)
        compactKeyboardView.apply(voiceStatus: status)
        updateResultSyncTimer(for: status)
        // Always drain pending results when visible — even if a Darwin notification was dropped
        // or coalesced by iOS while the keyboard extension resumed.
        consumePendingResultIfNeeded()
        updateRestoreButtonVisibility()
    }

    private func updateFullAccessUI() {
        let restricted = !hasFullAccess
        voiceBarView.setFullAccessHintVisible(restricted, onVoiceBar: mode == .voiceBar)
        compactKeyboardView.setFullAccessHintVisible(restricted)
    }

    private func consumePendingResultIfNeeded() {
        guard isViewVisible, hasFullAccess else { return }
        let pending = VoiceIPCStore.shared.consumePendingResults()
        guard !pending.isEmpty else { return }

        for result in pending {
            let stage: UtteranceStage
            switch result.stage {
            case .partial: stage = .partial
            case .draft: stage = .draft
            case .final: stage = .final
            }
            var mismatchBeforeTail: String?
            if let op = inlineEditor.apply(
                utteranceId: result.utteranceId,
                stage: stage,
                rawASR: result.rawASR,
                text: result.finalText,
                usedLLM: result.usedLLM,
                verifyTrailingText: { [weak self] oldText in
                    guard let self else { return false }
                    let matched = self.verifyTrailingContext(oldText)
                    if !matched {
                        let before = self.textDocumentProxy.documentContextBeforeInput ?? "<nil>"
                        mismatchBeforeTail = String(before.suffix(24))
                    }
                    return matched
                }
            ) {
                execute(op, stage: result.stage.rawValue)
            } else if let mismatchBeforeTail, result.stage == .final {
                logKeyboard("final skip mismatch beforeTail='\(mismatchBeforeTail)' targetLen=\(result.finalText.count)")
            }
        }
        updateRestoreButtonVisibility()
    }

    private func verifyTrailingContext(_ oldText: String) -> Bool {
        guard let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty else {
            return false
        }
        if before.hasSuffix(oldText) {
            return true
        }
        // Some host apps truncate `documentContextBeforeInput` to the trailing ~40-80 chars.
        if before.count >= 8 && oldText.hasSuffix(before) {
            return true
        }
        return false
    }

    private func execute(_ op: InlineTextOperation, stage: String) {
        switch op {
        case .insert(let text):
            textDocumentProxy.insertText(text)
            logKeyboard("\(stage) insert +\(text.count)")
        case .replace(let deleteCount, let insertText):
            for _ in 0..<deleteCount {
                textDocumentProxy.deleteBackward()
            }
            if !insertText.isEmpty {
                textDocumentProxy.insertText(insertText)
            }
            logKeyboard("\(stage) replace -\(deleteCount)/+\(insertText.count)")
        }
    }

    private func logKeyboard(_ message: String) {
        guard hasFullAccess else { return }
        let logsDir = VoiceInputAppGroup.containerURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let logURL = logsDir.appendingPathComponent("keyboard.log")
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        var existing = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        existing.append(line)
        let lines = existing.split(separator: "\n", omittingEmptySubsequences: true).suffix(50)
        try? (lines.joined(separator: "\n") + "\n").write(to: logURL, atomically: true, encoding: .utf8)
    }

    private func updateRestoreButtonVisibility() {
        if let last = inlineEditor.lastCommitted,
           last.usedLLM,
           last.rawASR != last.finalText {
            voiceBarView.setRestoreVisible(true)
        } else {
            voiceBarView.setRestoreVisible(false)
        }
    }

    @discardableResult
    private func sendCommand(_ action: VoiceIPCCommand.Action, boolValue: Bool? = nil) -> VoiceIPCCommand {
        let command = VoiceIPCCommand(action: action, boolValue: boolValue)
        VoiceIPCStore.shared.sendCommand(command)
        return command
    }

    /// Detects a manually killed or suspended host app whose stale `status.json` still looks fresh.
    /// If the host neither consumes `command` nor publishes newer status within `timeout`,
    /// marks the stale snapshot inactive and (when triggered by a voice tap) jumps to wake the host app.
    private func scheduleLivenessCheck(
        for command: VoiceIPCCommand,
        baselineUpdatedAt: Date,
        autoWakeOnTimeout: Bool,
        timeout: TimeInterval = 0.55
    ) {
        stopCommandAckTimer()
        commandAckTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.commandAckTimer = nil
            guard self.isViewVisible, self.hasFullAccess, !self.isJumpingToHost else { return }
            if VoiceIPCStore.shared.isCommandConsumed(command.id) {
                return
            }
            let latest = VoiceIPCStore.shared.readStatus()
            if latest.updatedAt > baselineUpdatedAt {
                self.refreshStatusUI()
                return
            }
            self.logKeyboard("host unresponsive for \(command.action.rawValue) -> mark inactive (autoWake=\(autoWakeOnTimeout))")
            VoiceIPCStore.shared.markSessionInactiveIfUnchanged(expectedUpdatedAt: baselineUpdatedAt)
            self.refreshStatusUI()
            if autoWakeOnTimeout {
                self.openHostApp(autostart: true)
            }
        }
    }

    private func stopCommandAckTimer() {
        commandAckTimer?.invalidate()
        commandAckTimer = nil
    }

    private func openHostApp(autostart: Bool) {
        stopCommandAckTimer()
        isJumpingToHost = true
        VoiceIPCStore.shared.markWakeRequested()
        var components = URLComponents()
        components.scheme = VoiceInputAppGroup.urlScheme
        components.host = "activate"
        if autostart {
            components.queryItems = [URLQueryItem(name: "autostart", value: "1")]
        }
        guard let url = components.url else { return }
        openURL(url)
    }

    private func openURL(_ url: URL) {
        // Walk the responder chain to UIApplication and invoke the modern iOS 18+ 3-arg
        // `open(_:options:completionHandler:)` natively (100% arm64e PAC-safe, no IMP cast).
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                logKeyboard("wake UIApplication.open -> \(url.absoluteString)")
                application.open(url, options: [:]) { [weak self] ok in
                    self?.logKeyboard("wake UIApplication.open result=\(ok)")
                }
                return
            }
            responder = current.next
        }
        logKeyboard("wake fallback extensionContext.open -> \(url.absoluteString)")
        extensionContext?.open(url) { [weak self] ok in
            self?.logKeyboard("wake extensionContext.open result=\(ok)")
        }
    }

    private func handleDictationTap() {
        if !hasFullAccess {
            applyMode(.typing, animated: true)
            updateFullAccessUI()
            return
        }
        let status = VoiceIPCStore.shared.readStatus()
        if status.isSessionFresh() {
            let cmd: VoiceIPCCommand
            switch status.state {
            case .listening, .capturing:
                cmd = sendCommand(.stopDictation)
            default:
                cmd = sendCommand(.startDictation)
            }
            scheduleLivenessCheck(for: cmd, baselineUpdatedAt: status.updatedAt, autoWakeOnTimeout: true)
        } else {
            openHostApp(autostart: true)
        }
    }

    private func deleteBackwardOnce() {
        inlineEditor.commitActive()
        textDocumentProxy.deleteBackward()
    }

    private func startContinuousDelete() {
        stopContinuousDelete()
        deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            self?.deleteBackwardOnce()
        }
    }

    private func stopContinuousDelete() {
        deleteRepeatTimer?.invalidate()
        deleteRepeatTimer = nil
    }

    private func startFreshnessTimer() {
        stopFreshnessTimer()
        freshnessTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            self?.refreshStatusUI()
        }
    }

    private func stopFreshnessTimer() {
        freshnessTimer?.invalidate()
        freshnessTimer = nil
    }

    private func updateResultSyncTimer(for status: VoiceIPCStatusSnapshot) {
        let shouldPoll = isViewVisible && hasFullAccess && status.isSessionFresh() && status.state.isBusy
        if shouldPoll {
            guard resultSyncTimer == nil else { return }
            resultSyncTimer = Timer.scheduledTimer(withTimeInterval: 0.30, repeats: true) { [weak self] _ in
                self?.consumePendingResultIfNeeded()
            }
        } else {
            stopResultSyncTimer()
        }
    }

    private func stopResultSyncTimer() {
        resultSyncTimer?.invalidate()
        resultSyncTimer = nil
    }

    deinit {
        notificationBridge.stopAll()
        stopContinuousDelete()
        stopFreshnessTimer()
        stopResultSyncTimer()
        stopCommandAckTimer()
    }
}

extension KeyboardViewController: VoiceBarViewDelegate {
    func voiceBarDidTapTyping() {
        inlineEditor.commitActive()
        applyMode(.typing, animated: true)
        updateFullAccessUI()
    }

    func voiceBarDidTapGlobe(sourceView: UIView) {
        inlineEditor.commitActive()
        advanceToNextInputMode()
    }

    func voiceBarDidLongPressGlobe(sourceView: UIView) {
        handleInputModeList(from: sourceView, with: UIEvent())
    }

    func voiceBarDidTapDictation() {
        handleDictationTap()
    }

    func voiceBarDidTogglePolish(_ enabled: Bool) {
        guard hasFullAccess else {
            refreshStatusUI()
            return
        }
        sendCommand(.setPolishEnabled, boolValue: enabled)
    }

    func voiceBarDidRestoreRawASR() {
        if let op = inlineEditor.restoreLastRawASR(verifyTrailingText: { [weak self] oldText in
            self?.verifyTrailingContext(oldText) ?? false
        }) {
            execute(op, stage: "restore")
        }
        voiceBarView.setRestoreVisible(false)
    }

    func voiceBarDidDeleteBackward() {
        deleteBackwardOnce()
    }

    func voiceBarDidBeginContinuousDelete() {
        startContinuousDelete()
    }

    func voiceBarDidEndContinuousDelete() {
        stopContinuousDelete()
    }

    func voiceBarDidReturn() {
        inlineEditor.commitActive()
        textDocumentProxy.insertText("\n")
        if hasFullAccess {
            let status = VoiceIPCStore.shared.readStatus()
            if status.isSessionFresh(), status.state == .listening || status.state == .capturing {
                sendCommand(.stopDictation)
            }
        }
    }
}

extension KeyboardViewController: CompactKeyboardViewDelegate {
    func compactKeyboardDidTapVoiceToggle() {
        handleDictationTap()
    }

    func compactKeyboardDidTapBackToVoice() {
        applyMode(.voiceBar, animated: true)
        updateFullAccessUI()
    }

    func compactKeyboardInsertText(_ text: String) {
        inlineEditor.commitActive()
        textDocumentProxy.insertText(text)
    }

    func compactKeyboardDeleteBackward() {
        deleteBackwardOnce()
    }

    func compactKeyboardBeginContinuousDelete() {
        startContinuousDelete()
    }

    func compactKeyboardEndContinuousDelete() {
        stopContinuousDelete()
    }

    func compactKeyboardMoveCursor(by offset: Int) {
        inlineEditor.commitActive()
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }

    func compactKeyboardReturn() {
        inlineEditor.commitActive()
        textDocumentProxy.insertText("\n")
    }

    func compactKeyboardDismiss() {
        applyMode(.voiceBar, animated: true)
    }
}
