import UIKit

enum CompactKeyboardLayout {
    case pinyin
    case english
    case symbols
    case numericDecimal
}

protocol CompactKeyboardViewDelegate: AnyObject {
    func compactKeyboardDidTapVoiceToggle()
    func compactKeyboardDidTapBackToVoice()
    func compactKeyboardInsertText(_ text: String)
    func compactKeyboardDeleteBackward()
    func compactKeyboardBeginContinuousDelete()
    func compactKeyboardEndContinuousDelete()
    func compactKeyboardMoveCursor(by offset: Int)
    func compactKeyboardReturn()
    func compactKeyboardDismiss()
}

/// Full-height offline Chinese Pinyin + English + Symbols keyboard for refining & editing
/// dictated text inside the Voice Input iOS keyboard extension.
final class CompactKeyboardView: UIView {
    weak var delegate: CompactKeyboardViewDelegate?

    private(set) var layout: CompactKeyboardLayout = .pinyin
    private var previousTextLayout: CompactKeyboardLayout = .pinyin
    private var isShifted = false

    // Offline Pinyin composing state (lazy-loaded on first Pinyin use to keep startup instant)
    private lazy var pinyinEngine: PinyinEngine = {
        let engine = PinyinEngine.loadBundled(bundle: Bundle(for: CompactKeyboardView.self))
        if let saved = VoiceInputAppGroup.sharedDefaults.dictionary(forKey: Self.userFreqKey) as? [String: Int] {
            engine.loadUserFrequency(saved)
        }
        return engine
    }()
    private static let userFreqKey = "ios.pinyinUserFreq"
    private var composingInput = ""
    private var currentCandidates: [PinyinCandidate] = []
    private var isCandidateGridExpanded = false

    private let topHairline = UIView()
    private let topBar = UIView()
    private let voiceToggleButton = UIButton(type: .system)
    private let voiceStatusDot = UIView()
    private let voiceMicIcon = UIImageView(image: UIImage(systemName: "mic"))
    private let voiceStatusLabel = UILabel()
    private let langToggleButton = UIButton(type: .system)
    private let cursorLeftButton = UIButton(type: .system)
    private let cursorRightButton = UIButton(type: .system)
    private let collapseToVoiceButton = UIButton(type: .system)

    private var voiceAccessRestricted = false
    private var lastVoiceStatus: VoiceIPCStatusSnapshot?
    private var voiceDotPulsing = false

    private let candidateBar = UIView()
    private let candidateBottomHairline = UIView()
    private let composingBadge = UIButton(type: .system)
    private let candidateScrollClipView = TrailingFadeContainerView()
    private let candidateScrollView = UIScrollView()
    private let candidateStack = UIStackView()
    private let expandGridButton = UIButton(type: .system)

    private let keysStack = UIStackView()
    private let candidateGridOverlay = UIScrollView()
    private let candidateGridStack = UIStackView()

    private let lightImpact = UIImpactFeedbackGenerator(style: .light)

    private static let chineseQuickPunctuation = ["，", "。", "？", "！", "、", "：", "；", "“", "”", "（", "）", "—"]
    private static let englishQuickPunctuation = [".", ",", "?", "!", "-", "_", "/", "@", ":", "'", "\""]

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
        applyLayout(.pinyin)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
        applyLayout(.pinyin)
    }

    /// Commits any pending Pinyin buffer (e.g. when returning to voice bar or dismissing keyboard).
    func commitPendingCompositionIfNeeded() {
        guard !composingInput.isEmpty else { return }
        if let top = currentCandidates.first {
            selectCandidate(top)
        } else {
            let raw = composingInput.replacingOccurrences(of: "'", with: "")
            clearComposition()
            if !raw.isEmpty {
                delegate?.compactKeyboardInsertText(raw)
            }
        }
    }

    func clearComposition() {
        composingInput = ""
        currentCandidates = []
        isCandidateGridExpanded = false
        candidateGridOverlay.isHidden = true
        refreshCandidateStrip()
    }

    func setFullAccessHintVisible(_ visible: Bool) {
        voiceAccessRestricted = visible
        refreshVoiceButtonAppearance()
    }

    func apply(voiceStatus: VoiceIPCStatusSnapshot) {
        lastVoiceStatus = voiceStatus
        refreshVoiceButtonAppearance()
    }

    private func setup() {
        backgroundColor = .clear

        topHairline.backgroundColor = YiJieTheme.keyboardBarHairlineUI
        topHairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topHairline)

        // In-place voice dictation button with small live status indicator light
        voiceToggleButton.layer.cornerRadius = 15
        voiceToggleButton.layer.cornerCurve = .continuous
        voiceToggleButton.layer.borderWidth = 1
        voiceToggleButton.addTarget(self, action: #selector(toggleInPlaceVoice), for: .touchUpInside)
        voiceToggleButton.accessibilityIdentifier = "keyboardVoiceToggle"

        voiceStatusDot.layer.cornerRadius = 4
        voiceStatusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            voiceStatusDot.widthAnchor.constraint(equalToConstant: 8),
            voiceStatusDot.heightAnchor.constraint(equalToConstant: 8),
        ])

        voiceMicIcon.contentMode = .scaleAspectFit
        voiceMicIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        voiceMicIcon.setContentHuggingPriority(.required, for: .horizontal)
        voiceMicIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        voiceStatusLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        voiceStatusLabel.lineBreakMode = .byTruncatingTail
        voiceStatusLabel.setContentHuggingPriority(.required, for: .horizontal)
        voiceStatusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let voiceInner = UIStackView(arrangedSubviews: [voiceStatusDot, voiceMicIcon, voiceStatusLabel])
        voiceInner.axis = .horizontal
        voiceInner.spacing = 5
        voiceInner.alignment = .center
        voiceInner.isUserInteractionEnabled = false
        voiceInner.translatesAutoresizingMaskIntoConstraints = false
        voiceToggleButton.addSubview(voiceInner)
        NSLayoutConstraint.activate([
            voiceInner.leadingAnchor.constraint(equalTo: voiceToggleButton.leadingAnchor, constant: 10),
            voiceInner.trailingAnchor.constraint(equalTo: voiceToggleButton.trailingAnchor, constant: -10),
            voiceInner.centerYAnchor.constraint(equalTo: voiceToggleButton.centerYAnchor),
            voiceToggleButton.heightAnchor.constraint(equalToConstant: 30),
        ])
        refreshVoiceButtonAppearance()

        configureLangToggleButton()
        langToggleButton.addTarget(self, action: #selector(toggleLanguage), for: .touchUpInside)

        configureCursorButton(cursorLeftButton, systemName: "chevron.left", action: #selector(moveCursorLeft))
        configureCursorButton(cursorRightButton, systemName: "chevron.right", action: #selector(moveCursorRight))
        configureCursorButton(collapseToVoiceButton, systemName: "chevron.down", action: #selector(backVoice))
        collapseToVoiceButton.accessibilityLabel = "收起键盘，切换纯语音栏"
        collapseToVoiceButton.accessibilityIdentifier = "collapseToVoice"

        let topSpacer = UIView()
        topSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let rightTools = UIStackView(arrangedSubviews: [cursorLeftButton, cursorRightButton, collapseToVoiceButton])
        rightTools.axis = .horizontal
        rightTools.spacing = 4
        rightTools.alignment = .center

        let topRow = UIStackView(arrangedSubviews: [voiceToggleButton, langToggleButton, topSpacer, rightTools])
        topRow.axis = .horizontal
        topRow.spacing = 6
        topRow.alignment = .center
        topRow.translatesAutoresizingMaskIntoConstraints = false

        topBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topBar)
        topBar.addSubview(topRow)

        // Candidate & Quick Punctuation Bar (44pt)
        candidateBar.translatesAutoresizingMaskIntoConstraints = false
        candidateBar.backgroundColor = .clear
        addSubview(candidateBar)

        candidateBottomHairline.backgroundColor = YiJieTheme.keyboardBarHairlineUI
        candidateBottomHairline.translatesAutoresizingMaskIntoConstraints = false
        candidateBar.addSubview(candidateBottomHairline)

        composingBadge.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        composingBadge.setTitleColor(YiJieTheme.keyboardTextPrimaryUI, for: .normal)
        composingBadge.backgroundColor = YiJieTheme.keyboardComposingBgUI
        composingBadge.layer.cornerRadius = 8
        composingBadge.layer.cornerCurve = .continuous
        composingBadge.layer.borderWidth = 1
        composingBadge.layer.borderColor = YiJieTheme.keyboardComposingBorderUI.cgColor
        composingBadge.contentEdgeInsets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        composingBadge.addTarget(self, action: #selector(commitRawComposing), for: .touchUpInside)
        composingBadge.isHidden = true
        composingBadge.setContentHuggingPriority(.required, for: .horizontal)
        composingBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        composingBadge.translatesAutoresizingMaskIntoConstraints = false
        candidateBar.addSubview(composingBadge)

        candidateScrollClipView.backgroundColor = .clear
        candidateScrollClipView.clipsToBounds = true
        candidateScrollClipView.translatesAutoresizingMaskIntoConstraints = false
        candidateBar.addSubview(candidateScrollClipView)

        candidateScrollView.showsHorizontalScrollIndicator = false
        candidateScrollView.alwaysBounceHorizontal = true
        candidateScrollView.clipsToBounds = true
        candidateScrollView.translatesAutoresizingMaskIntoConstraints = false
        candidateScrollClipView.addSubview(candidateScrollView)

        candidateStack.axis = .horizontal
        candidateStack.spacing = 6
        candidateStack.alignment = .center
        candidateStack.translatesAutoresizingMaskIntoConstraints = false
        candidateScrollView.addSubview(candidateStack)

        expandGridButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        expandGridButton.tintColor = YiJieTheme.keyboardTextMutedUI
        expandGridButton.addTarget(self, action: #selector(toggleCandidateGrid), for: .touchUpInside)
        expandGridButton.isHidden = true
        expandGridButton.translatesAutoresizingMaskIntoConstraints = false
        candidateBar.addSubview(expandGridButton)

        // Key rows stack (4 spacious rows)
        keysStack.axis = .vertical
        keysStack.spacing = 9
        keysStack.distribution = .fillEqually
        keysStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keysStack)

        // Expanded candidate grid overlay (covers key area when browsing many homophones)
        candidateGridOverlay.backgroundColor = YiJieTheme.keyboardBarBgUI
        candidateGridOverlay.showsVerticalScrollIndicator = true
        candidateGridOverlay.isHidden = true
        candidateGridOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(candidateGridOverlay)

        candidateGridStack.axis = .vertical
        candidateGridStack.spacing = 6
        candidateGridStack.translatesAutoresizingMaskIntoConstraints = false
        candidateGridOverlay.addSubview(candidateGridStack)

        NSLayoutConstraint.activate([
            topHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            topHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            topHairline.topAnchor.constraint(equalTo: topAnchor),
            topHairline.heightAnchor.constraint(equalToConstant: 1),

            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.topAnchor.constraint(equalTo: topHairline.bottomAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 42),

            topRow.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 8),
            topRow.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -8),
            topRow.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            cursorLeftButton.widthAnchor.constraint(equalToConstant: 32),
            cursorLeftButton.heightAnchor.constraint(equalToConstant: 30),
            cursorRightButton.widthAnchor.constraint(equalToConstant: 32),
            cursorRightButton.heightAnchor.constraint(equalToConstant: 30),
            collapseToVoiceButton.widthAnchor.constraint(equalToConstant: 32),
            collapseToVoiceButton.heightAnchor.constraint(equalToConstant: 30),

            candidateBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            candidateBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            candidateBar.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            candidateBar.heightAnchor.constraint(equalToConstant: 44),

            candidateBottomHairline.leadingAnchor.constraint(equalTo: candidateBar.leadingAnchor),
            candidateBottomHairline.trailingAnchor.constraint(equalTo: candidateBar.trailingAnchor),
            candidateBottomHairline.bottomAnchor.constraint(equalTo: candidateBar.bottomAnchor),
            candidateBottomHairline.heightAnchor.constraint(equalToConstant: 0.5),

            composingBadge.leadingAnchor.constraint(equalTo: candidateBar.leadingAnchor, constant: 8),
            composingBadge.centerYAnchor.constraint(equalTo: candidateBar.centerYAnchor),

            expandGridButton.trailingAnchor.constraint(equalTo: candidateBar.trailingAnchor, constant: -6),
            expandGridButton.centerYAnchor.constraint(equalTo: candidateBar.centerYAnchor),
            expandGridButton.widthAnchor.constraint(equalToConstant: 30),
            expandGridButton.heightAnchor.constraint(equalToConstant: 30),

            candidateScrollClipView.leadingAnchor.constraint(equalTo: candidateBar.leadingAnchor, constant: 8),
            candidateScrollClipView.trailingAnchor.constraint(equalTo: expandGridButton.leadingAnchor, constant: -4),
            candidateScrollClipView.topAnchor.constraint(equalTo: candidateBar.topAnchor),
            candidateScrollClipView.bottomAnchor.constraint(equalTo: candidateBottomHairline.topAnchor),

            candidateScrollView.leadingAnchor.constraint(equalTo: candidateScrollClipView.leadingAnchor),
            candidateScrollView.trailingAnchor.constraint(equalTo: candidateScrollClipView.trailingAnchor),
            candidateScrollView.topAnchor.constraint(equalTo: candidateScrollClipView.topAnchor),
            candidateScrollView.bottomAnchor.constraint(equalTo: candidateScrollClipView.bottomAnchor),

            candidateStack.leadingAnchor.constraint(equalTo: candidateScrollView.contentLayoutGuide.leadingAnchor),
            candidateStack.trailingAnchor.constraint(equalTo: candidateScrollView.contentLayoutGuide.trailingAnchor),
            candidateStack.topAnchor.constraint(equalTo: candidateScrollView.contentLayoutGuide.topAnchor),
            candidateStack.bottomAnchor.constraint(equalTo: candidateScrollView.contentLayoutGuide.bottomAnchor),
            candidateStack.heightAnchor.constraint(equalTo: candidateScrollView.frameLayoutGuide.heightAnchor),

            keysStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            keysStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            keysStack.topAnchor.constraint(equalTo: candidateBar.bottomAnchor, constant: 8),
            keysStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),

            candidateGridOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            candidateGridOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            candidateGridOverlay.topAnchor.constraint(equalTo: candidateBar.bottomAnchor),
            candidateGridOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),

            candidateGridStack.leadingAnchor.constraint(equalTo: candidateGridOverlay.contentLayoutGuide.leadingAnchor, constant: 8),
            candidateGridStack.trailingAnchor.constraint(equalTo: candidateGridOverlay.contentLayoutGuide.trailingAnchor, constant: -8),
            candidateGridStack.topAnchor.constraint(equalTo: candidateGridOverlay.contentLayoutGuide.topAnchor, constant: 8),
            candidateGridStack.bottomAnchor.constraint(equalTo: candidateGridOverlay.contentLayoutGuide.bottomAnchor, constant: -8),
            candidateGridStack.widthAnchor.constraint(equalTo: candidateGridOverlay.frameLayoutGuide.widthAnchor, constant: -16),
        ])
    }

    private func configureLangToggleButton() {
        var config = UIButton.Configuration.filled()
        config.title = layout == .english ? "英文/拼" : "拼音/英"
        config.baseBackgroundColor = YiJieTheme.keyboardIdlePillBgUI
        config.baseForegroundColor = YiJieTheme.keyboardTextPrimaryUI
        config.background.strokeColor = YiJieTheme.keyboardIdlePillBorderUI
        config.background.strokeWidth = 1
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        langToggleButton.configuration = config
    }

    private func refreshVoiceButtonAppearance() {
        if voiceAccessRestricted {
            voiceToggleButton.backgroundColor = YiJieTheme.keyboardIdlePillBgUI
            voiceToggleButton.layer.borderColor = YiJieTheme.keyboardIdlePillBorderUI.cgColor
            voiceStatusDot.backgroundColor = YiJieTheme.keyboardTextMutedUI.withAlphaComponent(0.55)
            voiceMicIcon.image = UIImage(systemName: "lock.fill")
            voiceMicIcon.tintColor = YiJieTheme.keyboardTextMutedUI
            voiceStatusLabel.text = "需完全访问"
            voiceStatusLabel.textColor = YiJieTheme.keyboardTextPrimaryUI
            setVoiceDotPulsing(false)
            return
        }

        guard let status = lastVoiceStatus, status.isSessionFresh() else {
            voiceToggleButton.backgroundColor = YiJieTheme.keyboardSleepingPillBgUI
            voiceToggleButton.layer.borderColor = YiJieTheme.keyboardSleepingPillBorderUI.cgColor
            voiceStatusDot.backgroundColor = YiJieTheme.keyboardTextMutedUI.withAlphaComponent(0.55)
            voiceMicIcon.image = UIImage(systemName: "bolt.fill")
            voiceMicIcon.tintColor = YiJieTheme.keyboardSleepingPillTextUI
            voiceStatusLabel.text = "唤醒语音"
            voiceStatusLabel.textColor = YiJieTheme.keyboardSleepingPillTextUI
            setVoiceDotPulsing(false)
            return
        }

        switch status.state {
        case .listening, .capturing:
            voiceToggleButton.backgroundColor = YiJieTheme.keyboardRecordingPillBgUI
            voiceToggleButton.layer.borderColor = YiJieTheme.keyboardRecordingPillBorderUI.cgColor
            voiceStatusDot.backgroundColor = YiJieTheme.keyboardRecordingMicUI
            voiceMicIcon.image = UIImage(systemName: "mic.fill")
            voiceMicIcon.tintColor = YiJieTheme.keyboardRecordingMicUI
            voiceStatusLabel.text = status.state == .capturing ? "收音中" : "聆听中"
            voiceStatusLabel.textColor = YiJieTheme.keyboardRecordingPillTextUI
            setVoiceDotPulsing(true)
        case .transcribing, .polishing:
            voiceToggleButton.backgroundColor = YiJieTheme.keyboardIdlePillBgUI
            voiceToggleButton.layer.borderColor = YiJieTheme.keyboardIdlePillBorderUI.cgColor
            voiceStatusDot.backgroundColor = YiJieTheme.keyboardVoicePolishingDotUI
            voiceMicIcon.image = UIImage(systemName: "sparkles")
            voiceMicIcon.tintColor = YiJieTheme.keyboardVoicePolishingDotUI
            voiceStatusLabel.text = status.state == .polishing ? "润色中" : "识别中"
            voiceStatusLabel.textColor = YiJieTheme.keyboardTextPrimaryUI
            setVoiceDotPulsing(true)
        default:
            voiceToggleButton.backgroundColor = YiJieTheme.keyboardIdlePillBgUI
            voiceToggleButton.layer.borderColor = YiJieTheme.keyboardIdlePillBorderUI.cgColor
            voiceStatusDot.backgroundColor = YiJieTheme.keyboardVoiceReadyDotUI
            voiceMicIcon.image = UIImage(systemName: "mic.fill")
            voiceMicIcon.tintColor = YiJieTheme.keyboardTextPrimaryUI
            voiceStatusLabel.text = "语音输入"
            voiceStatusLabel.textColor = YiJieTheme.keyboardTextPrimaryUI
            setVoiceDotPulsing(false)
        }
    }

    private func setVoiceDotPulsing(_ pulsing: Bool) {
        guard pulsing != voiceDotPulsing else { return }
        voiceDotPulsing = pulsing
        voiceStatusDot.layer.removeAnimation(forKey: "voiceDotPulse")
        guard pulsing else {
            voiceStatusDot.alpha = 1
            return
        }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0
        anim.toValue = 0.30
        anim.duration = 0.65
        anim.autoreverses = true
        anim.repeatCount = .infinity
        voiceStatusDot.layer.add(anim, forKey: "voiceDotPulse")
    }

    private func configureCursorButton(_ button: UIButton, systemName: String, action: Selector) {
        button.setImage(UIImage(systemName: systemName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)), for: .normal)
        button.tintColor = YiJieTheme.keyboardTextPrimaryUI
        button.backgroundColor = YiJieTheme.keyboardIdlePillBgUI
        button.layer.cornerRadius = 8
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = 1
        button.layer.borderColor = YiJieTheme.keyboardKeyBorderUI.cgColor
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    func applyPreferredLayout(for keyboardType: UIKeyboardType) {
        switch keyboardType {
        case .numberPad, .decimalPad, .phonePad, .numbersAndPunctuation:
            applyLayout(.numericDecimal)
        case .emailAddress, .URL, .asciiCapable:
            applyLayout(.english)
        default:
            applyLayout(previousTextLayout)
        }
    }

    func applyLayout(_ newLayout: CompactKeyboardLayout) {
        if layout == .pinyin && newLayout != .pinyin {
            commitPendingCompositionIfNeeded()
        }
        layout = newLayout
        if newLayout == .pinyin || newLayout == .english {
            previousTextLayout = newLayout
        }
        isShifted = false
        isCandidateGridExpanded = false
        candidateGridOverlay.isHidden = true
        configureLangToggleButton()

        keysStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch newLayout {
        case .pinyin:
            buildWeightedRows([
                rowSpec(["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]),
                rowSpec(["a", "s", "d", "f", "g", "h", "j", "k", "l"], sideInset: 14),
                [
                    KeySpec(id: "'", title: "分词", weight: 1.45, style: .special),
                    KeySpec(id: "z", title: "z"), KeySpec(id: "x", title: "x"),
                    KeySpec(id: "c", title: "c"), KeySpec(id: "v", title: "v"),
                    KeySpec(id: "b", title: "b"), KeySpec(id: "n", title: "n"),
                    KeySpec(id: "m", title: "m"),
                    KeySpec(id: "backspace", title: "⌫", weight: 1.45, style: .special),
                ],
                [
                    KeySpec(id: "123", title: "符/数", weight: 1.5, style: .special),
                    KeySpec(id: "lang", title: "英", weight: 1.25, style: .special),
                    KeySpec(id: "space", title: "空格", weight: 4.4, style: .normal),
                    KeySpec(id: "return", title: "换行", weight: 2.0, style: .primary),
                ],
            ])

        case .english:
            buildWeightedRows([
                rowSpec(["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]),
                rowSpec(["a", "s", "d", "f", "g", "h", "j", "k", "l"], sideInset: 14),
                [
                    KeySpec(id: "⇧", title: "⇧", weight: 1.45, style: .special),
                    KeySpec(id: "z", title: "z"), KeySpec(id: "x", title: "x"),
                    KeySpec(id: "c", title: "c"), KeySpec(id: "v", title: "v"),
                    KeySpec(id: "b", title: "b"), KeySpec(id: "n", title: "n"),
                    KeySpec(id: "m", title: "m"),
                    KeySpec(id: "backspace", title: "⌫", weight: 1.45, style: .special),
                ],
                [
                    KeySpec(id: "123", title: "123", weight: 1.5, style: .special),
                    KeySpec(id: "lang", title: "拼", weight: 1.25, style: .special),
                    KeySpec(id: "space", title: "space", weight: 4.4, style: .normal),
                    KeySpec(id: "return", title: "换行", weight: 2.0, style: .primary),
                ],
            ])

        case .symbols:
            buildWeightedRows([
                rowSpec(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]),
                rowSpec(["，", "。", "？", "！", "、", "：", "；", "“", "”", "~"]),
                [
                    KeySpec(id: "（", title: "（"), KeySpec(id: "）", title: "）"),
                    KeySpec(id: "【", title: "【"), KeySpec(id: "】", title: "】"),
                    KeySpec(id: "《", title: "《"), KeySpec(id: "》", title: "》"),
                    KeySpec(id: "-", title: "-"), KeySpec(id: "/", title: "/"),
                    KeySpec(id: "@", title: "@"),
                    KeySpec(id: "backspace", title: "⌫", weight: 1.4, style: .special),
                ],
                [
                    KeySpec(id: "backText", title: previousTextLayout == .english ? "ABC" : "拼音", weight: 1.6, style: .special),
                    KeySpec(id: ".", title: ".", weight: 1.0, style: .normal),
                    KeySpec(id: "space", title: "空格", weight: 4.2, style: .normal),
                    KeySpec(id: "return", title: "换行", weight: 2.0, style: .primary),
                ],
            ])

        case .numericDecimal:
            buildWeightedRows([
                rowSpec(["1", "2", "3"]),
                rowSpec(["4", "5", "6"]),
                rowSpec(["7", "8", "9"]),
                [
                    KeySpec(id: ".", title: "."),
                    KeySpec(id: "0", title: "0"),
                    KeySpec(id: "backspace", title: "⌫", style: .special),
                    KeySpec(id: "return", title: "完成", style: .primary),
                ],
            ])
        }

        refreshCandidateStrip()
    }

    // MARK: - Key Row Builder

    private enum KeyStyle {
        case normal
        case special
        case primary
    }

    private struct KeySpec {
        let id: String
        let title: String
        var weight: CGFloat = 1.0
        var style: KeyStyle = .normal
    }

    private func rowSpec(_ keys: [String], sideInset: CGFloat = 0) -> [KeySpec] {
        _ = sideInset
        return keys.map { KeySpec(id: $0, title: $0) }
    }

    private func buildWeightedRows(_ rows: [[KeySpec]]) {
        for (rowIndex, row) in rows.enumerated() {
            let container = UIView()
            let h = UIStackView()
            h.axis = .horizontal
            h.spacing = 5
            h.alignment = .fill
            h.distribution = .fill
            h.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(h)

            let horizontalInset: CGFloat = (rowIndex == 1 && row.count == 9) ? 14 : 0
            NSLayoutConstraint.activate([
                h.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: horizontalInset),
                h.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -horizontalInset),
                h.topAnchor.constraint(equalTo: container.topAnchor),
                h.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])

            var firstButton: UIButton?
            var firstWeight: CGFloat = 1.0
            for spec in row {
                let btn = makeKey(spec: spec)
                h.addArrangedSubview(btn)
                if let anchor = firstButton {
                    let ratio = spec.weight / firstWeight
                    btn.widthAnchor.constraint(equalTo: anchor.widthAnchor, multiplier: ratio).isActive = true
                } else {
                    firstButton = btn
                    firstWeight = spec.weight
                }
            }
            keysStack.addArrangedSubview(container)
        }
    }

    private func makeKey(spec: KeySpec) -> UIButton {
        let button = UIButton(type: .system)
        switch spec.style {
        case .primary:
            button.backgroundColor = YiJieTheme.keyboardPrimaryKeyBgUI
            button.setTitleColor(YiJieTheme.keyboardTextPrimaryUI, for: .normal)
            button.layer.borderWidth = 0.75
            button.layer.borderColor = YiJieTheme.keyboardPrimaryKeyBorderUI.cgColor
        case .special:
            button.backgroundColor = YiJieTheme.keyboardSpecialKeyBgUI
            button.setTitleColor(YiJieTheme.keyboardTextPrimaryUI, for: .normal)
            button.layer.borderWidth = 0.75
            button.layer.borderColor = YiJieTheme.keyboardKeyBorderUI.cgColor
        case .normal:
            button.backgroundColor = YiJieTheme.keyboardKeyBgUI
            button.setTitleColor(YiJieTheme.keyboardTextPrimaryUI, for: .normal)
            button.layer.borderWidth = 0.5
            button.layer.borderColor = YiJieTheme.keyboardKeyBorderUI.cgColor
        }
        button.layer.cornerRadius = YiJieTheme.Radius.control
        button.layer.cornerCurve = .continuous
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        button.layer.shadowRadius = 0.5
        button.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.28 : 0.14

        let fontSize: CGFloat
        if spec.id == "space" || spec.id == "return" || spec.id == "123" || spec.id == "backText" || spec.id == "'" || spec.id == "lang" {
            fontSize = 14
        } else {
            fontSize = 18
        }
        button.titleLabel?.font = .systemFont(ofSize: fontSize, weight: spec.style == .primary ? .semibold : .medium)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.78
        button.titleLabel?.lineBreakMode = .byClipping
        button.setTitle(displayTitle(for: spec.id, fallback: spec.title), for: .normal)
        button.accessibilityIdentifier = spec.id
        button.addTarget(self, action: #selector(keyTouchDown(_:)), for: .touchDown)
        button.addTarget(self, action: #selector(keyTouchUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        button.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)

        if spec.id == "backspace" {
            button.setTitle(nil, for: .normal)
            button.setImage(UIImage(systemName: "delete.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)), for: .normal)
            button.tintColor = YiJieTheme.keyboardTextPrimaryUI
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(deleteLongPress(_:)))
            longPress.minimumPressDuration = 0.35
            button.addGestureRecognizer(longPress)
        }
        return button
    }

    // MARK: - Pinyin Composition & Candidate Strip

    private func updatePinyinQuery() {
        let result = pinyinEngine.query(composingInput, limit: 36)
        currentCandidates = result.candidates
        if !result.displayPinyin.isEmpty {
            composingBadge.setTitle(result.displayPinyin, for: .normal)
            composingBadge.isHidden = false
        } else {
            composingBadge.isHidden = true
        }
        refreshCandidateStrip()
    }

    private func refreshCandidateStrip() {
        candidateStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        candidateScrollView.setContentOffset(.zero, animated: false)

        let isComposing = layout == .pinyin && !composingInput.isEmpty
        composingBadge.isHidden = !isComposing
        expandGridButton.isHidden = !(isComposing && currentCandidates.count > 5)
        expandGridButton.setImage(
            UIImage(systemName: isCandidateGridExpanded ? "chevron.up" : "chevron.down"),
            for: .normal
        )

        // Adjust scrollView leading inset dynamically when composingBadge is visible
        let badgePadding: CGFloat = isComposing ? (composingBadge.intrinsicContentSize.width + 10) : 0
        candidateScrollView.contentInset = UIEdgeInsets(top: 0, left: badgePadding, bottom: 0, right: 16)
        candidateScrollView.setContentOffset(CGPoint(x: -badgePadding, y: 0), animated: false)

        if isComposing {
            for (index, cand) in currentCandidates.enumerated() {
                let btn = makeCandidateButton(cand, isTop: index == 0, index: index)
                candidateStack.addArrangedSubview(btn)
            }
            if isCandidateGridExpanded {
                rebuildCandidateGrid()
            }
        } else {
            let quickSymbols = (layout == .english) ? Self.englishQuickPunctuation : Self.chineseQuickPunctuation
            for sym in quickSymbols {
                let btn = UIButton(type: .system)
                btn.setTitle(sym, for: .normal)
                btn.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
                btn.setTitleColor(YiJieTheme.keyboardTextPrimaryUI, for: .normal)
                btn.backgroundColor = YiJieTheme.keyboardIdlePillBgUI
                btn.layer.cornerRadius = 8
                btn.layer.cornerCurve = .continuous
                btn.layer.borderWidth = 0.75
                btn.layer.borderColor = YiJieTheme.keyboardKeyBorderUI.cgColor
                btn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
                btn.accessibilityIdentifier = sym
                btn.addTarget(self, action: #selector(quickPunctuationTapped(_:)), for: .touchUpInside)
                candidateStack.addArrangedSubview(btn)
            }
        }
    }

    private func makeCandidateButton(_ candidate: PinyinCandidate, isTop: Bool, index: Int) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(candidate.text, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 16, weight: isTop ? .semibold : .regular)
        btn.setTitleColor(YiJieTheme.keyboardTextPrimaryUI, for: .normal)
        btn.backgroundColor = isTop ? YiJieTheme.keyboardPrimaryKeyBgUI : YiJieTheme.keyboardIdlePillBgUI
        btn.layer.cornerRadius = 8
        btn.layer.cornerCurve = .continuous
        btn.layer.borderWidth = 0.75
        btn.layer.borderColor = (isTop ? YiJieTheme.keyboardPrimaryKeyBorderUI : YiJieTheme.keyboardKeyBorderUI).cgColor
        btn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 11, bottom: 5, right: 11)
        btn.tag = index
        btn.addTarget(self, action: #selector(candidateTapped(_:)), for: .touchUpInside)
        return btn
    }

    private func rebuildCandidateGrid() {
        candidateGridStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let perRow = 5
        var idx = 0
        while idx < currentCandidates.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 6
            row.distribution = .fillEqually
            for offset in 0..<perRow {
                let candIdx = idx + offset
                if candIdx < currentCandidates.count {
                    let cand = currentCandidates[candIdx]
                    let btn = makeCandidateButton(cand, isTop: candIdx == 0, index: candIdx)
                    btn.heightAnchor.constraint(equalToConstant: 40).isActive = true
                    row.addArrangedSubview(btn)
                } else {
                    row.addArrangedSubview(UIView())
                }
            }
            candidateGridStack.addArrangedSubview(row)
            idx += perRow
        }
    }

    private func selectCandidate(_ candidate: PinyinCandidate) {
        lightImpact.impactOccurred()
        delegate?.compactKeyboardInsertText(candidate.text)
        if !candidate.isFallbackASCII {
            pinyinEngine.recordSelection(candidate.text)
            VoiceInputAppGroup.sharedDefaults.set(pinyinEngine.exportUserFrequency(), forKey: Self.userFreqKey)
        }

        let consumed = min(candidate.consumedCount, composingInput.count)
        let remaining = String(composingInput.dropFirst(consumed))
        composingInput = remaining
        isCandidateGridExpanded = false
        candidateGridOverlay.isHidden = true

        if composingInput.isEmpty {
            currentCandidates = []
            refreshCandidateStrip()
        } else {
            updatePinyinQuery()
        }
    }

    // MARK: - Actions

    private func displayTitle(for id: String, fallback: String) -> String {
        if layout == .english, id.count == 1, id.first?.isLetter == true {
            return isShifted ? id.uppercased() : id
        }
        return fallback
    }

    @objc private func keyTouchDown(_ sender: UIButton) {
        sender.alpha = 0.72
    }

    @objc private func keyTouchUp(_ sender: UIButton) {
        sender.alpha = 1.0
    }

    @objc private func keyTapped(_ sender: UIButton) {
        guard let id = sender.accessibilityIdentifier else { return }
        lightImpact.impactOccurred()
        switch id {
        case "⇧":
            isShifted.toggle()
            refreshEnglishLetterCase()
        case "123":
            applyLayout(.symbols)
        case "backText":
            applyLayout(previousTextLayout)
        case "lang":
            toggleLanguage()
        case "backspace":
            handleBackspaceTap()
        case "'":
            if layout == .pinyin, !composingInput.isEmpty, composingInput.last != "'" {
                composingInput.append("'")
                updatePinyinQuery()
            } else {
                delegate?.compactKeyboardInsertText("'")
            }
        case "space":
            if layout == .pinyin, !composingInput.isEmpty {
                if let top = currentCandidates.first {
                    selectCandidate(top)
                } else {
                    commitRawComposing()
                }
            } else {
                delegate?.compactKeyboardInsertText(" ")
            }
        case "return":
            if layout == .pinyin, !composingInput.isEmpty {
                commitRawComposing()
            } else {
                delegate?.compactKeyboardReturn()
            }
        default:
            if layout == .pinyin, id.count == 1, let ch = id.first, ch.isASCII, ch.isLetter {
                composingInput.append(ch.lowercased())
                updatePinyinQuery()
                return
            }
            let out = displayTitle(for: id, fallback: id)
            delegate?.compactKeyboardInsertText(out)
            if isShifted, layout == .english, id.count == 1, id.first?.isLetter == true {
                isShifted = false
                refreshEnglishLetterCase()
            }
        }
    }

    private func handleBackspaceTap() {
        if layout == .pinyin, !composingInput.isEmpty {
            composingInput.removeLast()
            if composingInput.isEmpty {
                clearComposition()
            } else {
                updatePinyinQuery()
            }
        } else {
            delegate?.compactKeyboardDeleteBackward()
        }
    }

    @objc private func candidateTapped(_ sender: UIButton) {
        let index = sender.tag
        guard index >= 0, index < currentCandidates.count else { return }
        selectCandidate(currentCandidates[index])
    }

    @objc private func commitRawComposing() {
        guard !composingInput.isEmpty else { return }
        let raw = composingInput.replacingOccurrences(of: "'", with: "")
        clearComposition()
        if !raw.isEmpty {
            delegate?.compactKeyboardInsertText(raw)
        }
    }

    @objc private func quickPunctuationTapped(_ sender: UIButton) {
        guard let sym = sender.accessibilityIdentifier else { return }
        lightImpact.impactOccurred()
        delegate?.compactKeyboardInsertText(sym)
    }

    @objc private func toggleCandidateGrid() {
        isCandidateGridExpanded.toggle()
        candidateGridOverlay.isHidden = !isCandidateGridExpanded
        if isCandidateGridExpanded {
            rebuildCandidateGrid()
        }
        expandGridButton.setImage(
            UIImage(systemName: isCandidateGridExpanded ? "chevron.up" : "chevron.down"),
            for: .normal
        )
    }

    @objc private func toggleLanguage() {
        applyLayout(layout == .english ? .pinyin : .english)
    }

    @objc private func moveCursorLeft() {
        commitPendingCompositionIfNeeded()
        lightImpact.impactOccurred()
        delegate?.compactKeyboardMoveCursor(by: -1)
    }

    @objc private func moveCursorRight() {
        commitPendingCompositionIfNeeded()
        lightImpact.impactOccurred()
        delegate?.compactKeyboardMoveCursor(by: 1)
    }

    private func refreshEnglishLetterCase() {
        for container in keysStack.arrangedSubviews {
            guard let h = container.subviews.first as? UIStackView else { continue }
            for view in h.arrangedSubviews {
                guard let btn = view as? UIButton, let id = btn.accessibilityIdentifier else { continue }
                if id.count == 1, id.first?.isLetter == true {
                    btn.setTitle(displayTitle(for: id, fallback: id), for: .normal)
                }
            }
        }
    }

    @objc private func toggleInPlaceVoice() {
        lightImpact.impactOccurred()
        commitPendingCompositionIfNeeded()
        delegate?.compactKeyboardDidTapVoiceToggle()
    }

    @objc private func backVoice() {
        commitPendingCompositionIfNeeded()
        delegate?.compactKeyboardDidTapBackToVoice()
    }

    @objc private func deleteLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            if layout == .pinyin, !composingInput.isEmpty {
                clearComposition()
            } else {
                delegate?.compactKeyboardDeleteBackward()
                delegate?.compactKeyboardBeginContinuousDelete()
            }
        case .ended, .cancelled, .failed:
            delegate?.compactKeyboardEndContinuousDelete()
        default:
            break
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        configureLangToggleButton()
        refreshVoiceButtonAppearance()
        composingBadge.layer.borderColor = YiJieTheme.keyboardComposingBorderUI.cgColor
        cursorLeftButton.layer.borderColor = YiJieTheme.keyboardKeyBorderUI.cgColor
        cursorRightButton.layer.borderColor = YiJieTheme.keyboardKeyBorderUI.cgColor
        collapseToVoiceButton.layer.borderColor = YiJieTheme.keyboardKeyBorderUI.cgColor
        applyLayout(layout)
    }
}

/// Transparent trailing-edge alpha fade container that works over `.clear` translucent system backdrops
/// and keeps its mask frame synced with its own bounds (never clipping to `.zero`).
private final class TrailingFadeContainerView: UIView {
    private let fadeMask = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        fadeMask.colors = [
            UIColor.black.cgColor,
            UIColor.black.cgColor,
            UIColor.clear.cgColor,
        ]
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 24, bounds.height > 0 else {
            layer.mask = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = bounds
        let fadeStart = max(0, (bounds.width - 16) / bounds.width)
        fadeMask.locations = [0, NSNumber(value: Double(fadeStart)), 1]
        if layer.mask !== fadeMask {
            layer.mask = fadeMask
        }
        CATransaction.commit()
    }
}
