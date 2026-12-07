import UIKit

enum KeyboardDisplayMode {
    case voiceBar
    case typing
}

final class KeyboardViewController: UIInputViewController {
    private enum Height {
        static let voice: CGFloat = 78
        static let typing: CGFloat = 224
    }

    private let voiceBarView = VoiceBarView()
    private let compactKeyboardView = CompactKeyboardView()
    private let notificationBridge = DarwinNotificationBridge()

    private var heightConstraint: NSLayoutConstraint?
    private var mode: KeyboardDisplayMode = .voiceBar
    private var lastInsertedResult: (rawASR: String, finalText: String, usedLLM: Bool)?
    private var deleteRepeatTimer: Timer?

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
        subscribeNotifications()
        refreshStatusUI()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        consumePendingResultIfNeeded()
        refreshStatusUI()
        syncKeyboardTypeLayout()
        voiceBarView.setShowsGlobe(needsInputModeSwitchKey)
        if !hasFullAccess {
            mode = .typing
        }
        updateFullAccessUI()
        activateHeightConstraintIfNeeded()
        applyMode(mode, animated: false)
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
        view.addSubview(voiceBarView)
        view.addSubview(compactKeyboardView)
        NSLayoutConstraint.activate([
            voiceBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            voiceBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            voiceBarView.topAnchor.constraint(equalTo: view.topAnchor),
            voiceBarView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            compactKeyboardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            compactKeyboardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            compactKeyboardView.topAnchor.constraint(equalTo: view.topAnchor),
            compactKeyboardView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        compactKeyboardView.isHidden = true
    }

    private func wireDelegates() {
        voiceBarView.delegate = self
        compactKeyboardView.delegate = self
    }

    private func subscribeNotifications() {
        notificationBridge.observe(VoiceDarwinNotification.status) { [weak self] in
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
        voiceBarView.isHidden = newMode != .voiceBar
        compactKeyboardView.isHidden = newMode != .typing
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
        let status = VoiceIPCStore.shared.readStatus()
        voiceBarView.apply(status: status)
        updateRestoreButtonVisibility()
    }

    private func updateFullAccessUI() {
        let restricted = !hasFullAccess
        voiceBarView.setFullAccessHintVisible(restricted, onVoiceBar: mode == .voiceBar)
    }

    private func consumePendingResultIfNeeded() {
        guard let result = VoiceIPCStore.shared.consumePendingResult() else { return }
        textDocumentProxy.insertText(result.finalText)
        lastInsertedResult = (result.rawASR, result.finalText, result.usedLLM)
        updateRestoreButtonVisibility()
    }

    private func updateRestoreButtonVisibility() {
        if let last = lastInsertedResult,
           last.usedLLM,
           last.rawASR != last.finalText {
            voiceBarView.setRestoreVisible(true)
        } else {
            voiceBarView.setRestoreVisible(false)
        }
    }

    private func sendCommand(_ action: VoiceIPCCommand.Action, boolValue: Bool? = nil) {
        VoiceIPCStore.shared.sendCommand(VoiceIPCCommand(action: action, boolValue: boolValue))
    }

    private func openHostApp(autostart: Bool) {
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
        let selector = sel_registerName("openURL:")
        var responder: UIResponder? = view
        while let current = responder {
            if current.responds(to: selector) {
                _ = current.perform(selector, with: url)
                return
            }
            responder = current.next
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
            switch status.state {
            case .listening, .capturing:
                sendCommand(.stopDictation)
            default:
                sendCommand(.startDictation)
            }
        } else {
            openHostApp(autostart: true)
        }
    }

    private func deleteBackwardOnce() {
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

    deinit {
        stopContinuousDelete()
    }
}

extension KeyboardViewController: VoiceBarViewDelegate {
    func voiceBarDidTapTyping() {
        applyMode(.typing, animated: true)
        updateFullAccessUI()
    }

    func voiceBarDidTapGlobe(sourceView: UIView) {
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
        guard let last = lastInsertedResult else { return }
        for _ in 0..<last.finalText.count {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(last.rawASR)
        lastInsertedResult = nil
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
        textDocumentProxy.insertText("\n")
    }
}

extension KeyboardViewController: CompactKeyboardViewDelegate {
    func compactKeyboardDidTapBackToVoice() {
        applyMode(.voiceBar, animated: true)
        updateFullAccessUI()
    }

    func compactKeyboardInsertText(_ text: String) {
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

    func compactKeyboardReturn() {
        textDocumentProxy.insertText("\n")
    }

    func compactKeyboardDismiss() {
        applyMode(.voiceBar, animated: true)
    }
}
