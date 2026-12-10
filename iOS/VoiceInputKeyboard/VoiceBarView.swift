import UIKit

protocol VoiceBarViewDelegate: AnyObject {
    func voiceBarDidTapTyping()
    func voiceBarDidTapGlobe(sourceView: UIView)
    func voiceBarDidLongPressGlobe(sourceView: UIView)
    func voiceBarDidTapDictation()
    func voiceBarDidTogglePolish(_ enabled: Bool)
    func voiceBarDidRestoreRawASR()
    func voiceBarDidDeleteBackward()
    func voiceBarDidBeginContinuousDelete()
    func voiceBarDidEndContinuousDelete()
    func voiceBarDidReturn()
}

final class VoiceBarView: UIView {
    weak var delegate: VoiceBarViewDelegate?

    private let topHairline = UIView()
    private let typingButton = UIButton(type: .system)
    private let globeButton = UIButton(type: .system)
    private let dictationButton = UIButton(type: .system)
    private let micIconView = UIImageView(image: UIImage(systemName: "mic.fill"))
    private let statusLabel = UILabel()
    private let levelStack = UIStackView()
    private let levelBars: [UIView] = (0..<5).map { _ in UIView() }
    private let polishButton = UIButton(type: .system)
    private let restoreButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let returnButton = UIButton(type: .system)
    private let accessBanner = UILabel()

    private var polishEnabled = true
    private var isRecording = false
    private var isSleeping = false
    private var accessHintVisible = false
    private var pulseLayer: CALayer?
    private var barHeightConstraints: [NSLayoutConstraint] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = .clear

        topHairline.backgroundColor = YiJieTheme.keyboardBarHairlineUI
        topHairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topHairline)

        typingButton.setImage(UIImage(systemName: "keyboard"), for: .normal)
        typingButton.tintColor = YiJieTheme.keyboardTextPrimaryUI
        typingButton.addTarget(self, action: #selector(tapTyping), for: .touchUpInside)
        pinIconHitTarget(typingButton)

        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.tintColor = YiJieTheme.keyboardTextPrimaryUI
        globeButton.addTarget(self, action: #selector(tapGlobe), for: .touchUpInside)
        globeButton.isHidden = true
        pinIconHitTarget(globeButton)

        dictationButton.backgroundColor = YiJieTheme.keyboardIdlePillBgUI
        dictationButton.layer.cornerRadius = 20
        dictationButton.layer.cornerCurve = .continuous
        dictationButton.layer.borderWidth = 1
        dictationButton.layer.borderColor = YiJieTheme.keyboardIdlePillBorderUI.cgColor
        dictationButton.addTarget(self, action: #selector(tapDictation), for: .touchUpInside)

        statusLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        statusLabel.textColor = YiJieTheme.keyboardTextPrimaryUI
        statusLabel.text = "轻点说话"
        statusLabel.lineBreakMode = .byTruncatingHead
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        levelStack.axis = .horizontal
        levelStack.spacing = 3
        levelStack.alignment = .center
        barHeightConstraints.removeAll()
        for bar in levelBars {
            bar.backgroundColor = YiJieTheme.keyboardTextMutedUI
            bar.layer.cornerRadius = 1.5
            bar.translatesAutoresizingMaskIntoConstraints = false
            let heightConstraint = bar.heightAnchor.constraint(equalToConstant: 5)
            barHeightConstraints.append(heightConstraint)
            NSLayoutConstraint.activate([
                bar.widthAnchor.constraint(equalToConstant: 3),
                heightConstraint,
            ])
            levelStack.addArrangedSubview(bar)
        }

        micIconView.tintColor = YiJieTheme.keyboardTextPrimaryUI
        micIconView.setContentHuggingPriority(.required, for: .horizontal)
        micIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        levelStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        levelStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let centerStack = UIStackView(arrangedSubviews: [micIconView, statusLabel, levelStack])
        centerStack.axis = .horizontal
        centerStack.spacing = 7
        centerStack.alignment = .center
        centerStack.isUserInteractionEnabled = false
        dictationButton.addSubview(centerStack)
        centerStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            centerStack.centerXAnchor.constraint(equalTo: dictationButton.centerXAnchor),
            centerStack.centerYAnchor.constraint(equalTo: dictationButton.centerYAnchor),
            centerStack.leadingAnchor.constraint(greaterThanOrEqualTo: dictationButton.leadingAnchor, constant: 12),
            centerStack.trailingAnchor.constraint(lessThanOrEqualTo: dictationButton.trailingAnchor, constant: -12),
            dictationButton.heightAnchor.constraint(equalToConstant: 40),
        ])

        configureIconBadge(polishButton, systemName: "sparkles", accessibilityLabel: "AI 润色")
        polishButton.addTarget(self, action: #selector(tapPolish), for: .touchUpInside)

        configureIconBadge(restoreButton, systemName: "arrow.uturn.backward", accessibilityLabel: "还原识别原文")
        restoreButton.addTarget(self, action: #selector(tapRestore), for: .touchUpInside)
        restoreButton.isHidden = true
        updateRestoreBadge()

        deleteButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        deleteButton.tintColor = YiJieTheme.keyboardTextPrimaryUI
        deleteButton.addTarget(self, action: #selector(tapDelete), for: .touchUpInside)
        pinIconHitTarget(deleteButton)
        let deleteLongPress = UILongPressGestureRecognizer(target: self, action: #selector(deleteLongPress(_:)))
        deleteLongPress.minimumPressDuration = 0.35
        deleteButton.addGestureRecognizer(deleteLongPress)

        let globeLongPress = UILongPressGestureRecognizer(target: self, action: #selector(globeLongPress(_:)))
        globeLongPress.minimumPressDuration = 0.45
        globeButton.addGestureRecognizer(globeLongPress)

        returnButton.setImage(UIImage(systemName: "return"), for: .normal)
        returnButton.tintColor = YiJieTheme.keyboardTextPrimaryUI
        returnButton.addTarget(self, action: #selector(tapReturn), for: .touchUpInside)
        pinIconHitTarget(returnButton)

        accessBanner.font = .systemFont(ofSize: 11, weight: .medium)
        accessBanner.textColor = YiJieTheme.keyboardTextMutedUI
        accessBanner.textAlignment = .center
        accessBanner.numberOfLines = 1
        accessBanner.isHidden = true

        let rightStack = UIStackView(arrangedSubviews: [polishButton, restoreButton, deleteButton, returnButton])
        rightStack.axis = .horizontal
        rightStack.spacing = 4
        rightStack.alignment = .center

        let leftStack = UIStackView(arrangedSubviews: [typingButton, globeButton])
        leftStack.axis = .horizontal
        leftStack.spacing = 4
        leftStack.alignment = .center

        let row = UIStackView(arrangedSubviews: [leftStack, dictationButton, rightStack])
        row.axis = .horizontal
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        addSubview(accessBanner)
        accessBanner.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            topHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            topHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            topHairline.topAnchor.constraint(equalTo: topAnchor),
            topHairline.heightAnchor.constraint(equalToConstant: 1),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topHairline.bottomAnchor, constant: 3),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            dictationButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            accessBanner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            accessBanner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            accessBanner.topAnchor.constraint(equalTo: topAnchor, constant: 4),
        ])

        updatePolishBadge()
    }

    private func configureIconBadge(_ button: UIButton, systemName: String, accessibilityLabel: String) {
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: systemName)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        config.baseBackgroundColor = YiJieTheme.keyboardPolishOffBgUI
        config.baseForegroundColor = YiJieTheme.keyboardPolishOffFgUI
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 7, bottom: 7, trailing: 7)
        button.configuration = config
        button.accessibilityLabel = accessibilityLabel
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 32),
            button.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    func setShowsGlobe(_ shows: Bool) {
        globeButton.isHidden = !shows
        refreshLevelVisibility()
    }

    func setFullAccessHintVisible(_ visible: Bool, onVoiceBar _: Bool) {
        accessHintVisible = visible
        accessBanner.isHidden = true
        accessBanner.text = nil
        if visible {
            statusLabel.text = "需开启完全访问"
            statusLabel.textColor = YiJieTheme.keyboardTextPrimaryUI
            levelStack.isHidden = true
        }
    }

    func apply(status: VoiceIPCStatusSnapshot) {
        polishEnabled = status.polishEnabled
        updatePolishBadge()

        let alive = status.isSessionFresh()
        if !alive {
            isSleeping = true
            setRecordingAppearance(false)
            statusLabel.text = "后台已休眠 · 轻点唤醒"
            statusLabel.textColor = YiJieTheme.keyboardSleepingPillTextUI
            micIconView.image = UIImage(systemName: "bolt.fill")
            micIconView.tintColor = YiJieTheme.keyboardSleepingPillTextUI
            levelStack.isHidden = true
            dictationButton.backgroundColor = YiJieTheme.keyboardSleepingPillBgUI
            dictationButton.layer.borderWidth = 1
            dictationButton.layer.borderColor = YiJieTheme.keyboardSleepingPillBorderUI.cgColor
            updateAudioLevel(0)
            applyAccessHintIfNeeded()
            return
        }

        isSleeping = false
        statusLabel.text = status.statusText.isEmpty ? status.state.shortLabel : status.statusText
        let recording = status.state == .listening || status.state == .capturing
        statusLabel.textColor = recording ? YiJieTheme.keyboardRecordingPillTextUI : YiJieTheme.keyboardTextPrimaryUI
        micIconView.image = UIImage(systemName: recording ? "mic.fill" : "mic")
        micIconView.tintColor = recording ? YiJieTheme.keyboardRecordingMicUI : YiJieTheme.keyboardTextPrimaryUI
        setRecordingAppearance(recording)
        if !recording {
            dictationButton.backgroundColor = YiJieTheme.keyboardIdlePillBgUI
            dictationButton.layer.borderWidth = 1
            dictationButton.layer.borderColor = YiJieTheme.keyboardIdlePillBorderUI.cgColor
        }
        updateAudioLevel(status.audioLevel)
        refreshLevelVisibility()
        applyAccessHintIfNeeded()
    }

    func setRestoreVisible(_ visible: Bool) {
        restoreButton.isHidden = !visible
        refreshLevelVisibility()
    }

    private func pinIconHitTarget(_ button: UIButton) {
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 36),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func refreshLevelVisibility() {
        if isSleeping || accessHintVisible {
            levelStack.isHidden = true
            return
        }
        let textCount = statusLabel.text?.count ?? 0
        let accessoryVisible = !globeButton.isHidden || !restoreButton.isHidden
        levelStack.isHidden = textCount > 8 || accessoryVisible
    }

    private func applyAccessHintIfNeeded() {
        guard accessHintVisible else { return }
        statusLabel.text = "需开启完全访问"
        statusLabel.textColor = YiJieTheme.keyboardTextPrimaryUI
        accessBanner.isHidden = true
        levelStack.isHidden = true
    }

    func updateAudioLevel(_ level: Float) {
        let normalized = max(0, min(1, level))
        let weights: [Float] = [0.55, 0.85, 1.0, 0.85, 0.55]
        let thresholds: [Float] = [0.06, 0.18, 0.34, 0.52, 0.72]
        let activeColor: UIColor = isRecording ? YiJieTheme.keyboardRecordingLevelUI : YiJieTheme.keyboardTextPrimaryUI
        let inactiveColor: UIColor = isRecording
            ? YiJieTheme.keyboardRecordingLevelUI.withAlphaComponent(0.28)
            : YiJieTheme.keyboardTextMutedUI.withAlphaComponent(0.32)
        for (index, bar) in levelBars.enumerated() {
            let active = normalized >= thresholds[index]
            let height = 5 + CGFloat(normalized * weights[index]) * 18
            bar.backgroundColor = active ? activeColor : inactiveColor
            if index < barHeightConstraints.count {
                barHeightConstraints[index].constant = active ? max(7, height) : 5
            }
        }
    }

    private func updatePolishBadge() {
        var config = polishButton.configuration ?? UIButton.Configuration.filled()
        config.baseBackgroundColor = polishEnabled ? YiJieTheme.keyboardPolishOnBgUI : YiJieTheme.keyboardPolishOffBgUI
        config.baseForegroundColor = polishEnabled ? YiJieTheme.keyboardPolishOnFgUI : YiJieTheme.keyboardPolishOffFgUI
        config.background.strokeColor = polishEnabled ? YiJieTheme.keyboardPolishOnBorderUI : YiJieTheme.keyboardPolishOffBorderUI
        config.background.strokeWidth = 1
        polishButton.configuration = config
        polishButton.accessibilityValue = polishEnabled ? "已开启" : "已关闭"
        polishButton.alpha = 1
    }

    private func updateRestoreBadge() {
        var config = restoreButton.configuration ?? UIButton.Configuration.filled()
        config.baseBackgroundColor = YiJieTheme.keyboardIdlePillBgUI
        config.baseForegroundColor = YiJieTheme.keyboardTextPrimaryUI
        config.background.strokeColor = YiJieTheme.keyboardIdlePillBorderUI
        config.background.strokeWidth = 1
        restoreButton.configuration = config
    }

    private func setRecordingAppearance(_ recording: Bool) {
        guard recording != isRecording else { return }
        isRecording = recording
        pulseLayer?.removeFromSuperlayer()
        pulseLayer = nil
        if recording {
            // Deep emerald recording pill with terracotta mic & subtle champagne-gold breathe.
            dictationButton.backgroundColor = YiJieTheme.keyboardRecordingPillBgUI
            dictationButton.layer.borderWidth = 1
            dictationButton.layer.borderColor = YiJieTheme.keyboardRecordingPillBorderUI.cgColor
            let pulse = CALayer()
            pulse.backgroundColor = YiJieTheme.keyboardRecordingPulseUI.cgColor
            pulse.cornerRadius = dictationButton.layer.cornerRadius
            pulse.frame = dictationButton.bounds
            dictationButton.layer.insertSublayer(pulse, at: 0)
            pulseLayer = pulse
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 0.0
            anim.toValue = 0.42
            anim.duration = 0.85
            anim.autoreverses = true
            anim.repeatCount = .infinity
            pulse.add(anim, forKey: "pulse")
        } else if !isSleeping {
            dictationButton.backgroundColor = YiJieTheme.keyboardIdlePillBgUI
            dictationButton.layer.borderWidth = 1
            dictationButton.layer.borderColor = YiJieTheme.keyboardIdlePillBorderUI.cgColor
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        if isSleeping {
            dictationButton.layer.borderColor = YiJieTheme.keyboardSleepingPillBorderUI.cgColor
        } else if isRecording {
            dictationButton.layer.borderColor = YiJieTheme.keyboardRecordingPillBorderUI.cgColor
            pulseLayer?.backgroundColor = YiJieTheme.keyboardRecordingPulseUI.cgColor
        } else {
            dictationButton.layer.borderColor = YiJieTheme.keyboardIdlePillBorderUI.cgColor
        }
        updatePolishBadge()
        updateRestoreBadge()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pulseLayer?.frame = dictationButton.bounds
        pulseLayer?.cornerRadius = dictationButton.layer.cornerRadius
    }

    @objc private func tapTyping() { delegate?.voiceBarDidTapTyping() }
    @objc private func tapGlobe() { delegate?.voiceBarDidTapGlobe(sourceView: globeButton) }
    @objc private func tapDictation() { delegate?.voiceBarDidTapDictation() }
    @objc private func tapPolish() {
        polishEnabled.toggle()
        updatePolishBadge()
        delegate?.voiceBarDidTogglePolish(polishEnabled)
    }
    @objc private func tapRestore() { delegate?.voiceBarDidRestoreRawASR() }
    @objc private func tapDelete() { delegate?.voiceBarDidDeleteBackward() }
    @objc private func tapReturn() { delegate?.voiceBarDidReturn() }

    @objc private func deleteLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            delegate?.voiceBarDidDeleteBackward()
            delegate?.voiceBarDidBeginContinuousDelete()
        case .ended, .cancelled, .failed:
            delegate?.voiceBarDidEndContinuousDelete()
        default:
            break
        }
    }

    @objc private func globeLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        delegate?.voiceBarDidLongPressGlobe(sourceView: globeButton)
    }
}
