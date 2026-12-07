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
        backgroundColor = .secondarySystemBackground

        typingButton.setImage(UIImage(systemName: "keyboard"), for: .normal)
        typingButton.tintColor = .label
        typingButton.addTarget(self, action: #selector(tapTyping), for: .touchUpInside)

        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.tintColor = .label
        globeButton.addTarget(self, action: #selector(tapGlobe), for: .touchUpInside)
        globeButton.isHidden = true

        dictationButton.backgroundColor = .tertiarySystemFill
        dictationButton.layer.cornerRadius = 22
        dictationButton.layer.cornerCurve = .continuous
        dictationButton.addTarget(self, action: #selector(tapDictation), for: .touchUpInside)

        statusLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        statusLabel.textColor = .label
        statusLabel.text = "轻点说话"
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        levelStack.axis = .horizontal
        levelStack.spacing = 3
        levelStack.alignment = .center
        barHeightConstraints.removeAll()
        for bar in levelBars {
            bar.backgroundColor = .label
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

        micIconView.tintColor = .label
        micIconView.setContentHuggingPriority(.required, for: .horizontal)
        micIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        levelStack.setContentHuggingPriority(.required, for: .horizontal)
        levelStack.setContentCompressionResistancePriority(.required, for: .horizontal)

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
            dictationButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        configureBadge(polishButton, title: "润")
        polishButton.addTarget(self, action: #selector(tapPolish), for: .touchUpInside)

        configureBadge(restoreButton, title: "原")
        restoreButton.addTarget(self, action: #selector(tapRestore), for: .touchUpInside)
        restoreButton.isHidden = true

        deleteButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        deleteButton.tintColor = .label
        deleteButton.addTarget(self, action: #selector(tapDelete), for: .touchUpInside)
        let deleteLongPress = UILongPressGestureRecognizer(target: self, action: #selector(deleteLongPress(_:)))
        deleteLongPress.minimumPressDuration = 0.35
        deleteButton.addGestureRecognizer(deleteLongPress)

        let globeLongPress = UILongPressGestureRecognizer(target: self, action: #selector(globeLongPress(_:)))
        globeLongPress.minimumPressDuration = 0.45
        globeButton.addGestureRecognizer(globeLongPress)

        returnButton.setImage(UIImage(systemName: "return"), for: .normal)
        returnButton.tintColor = .label
        returnButton.addTarget(self, action: #selector(tapReturn), for: .touchUpInside)

        accessBanner.font = .systemFont(ofSize: 11)
        accessBanner.textColor = .secondaryLabel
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
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            dictationButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            accessBanner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            accessBanner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            accessBanner.topAnchor.constraint(equalTo: topAnchor, constant: 4),
        ])

        updatePolishBadge()
    }

    private func configureBadge(_ button: UIButton, title: String) {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.baseBackgroundColor = .tertiarySystemFill
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 8)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .bold)
            return out
        }
        button.configuration = config
    }

    func setShowsGlobe(_ shows: Bool) {
        globeButton.isHidden = !shows
    }

    func setFullAccessHintVisible(_ visible: Bool, onVoiceBar: Bool) {
        accessBanner.isHidden = !visible
        accessBanner.text = visible
            ? (onVoiceBar
                ? "开启完全访问以启用后台语音与润色"
                : "开启「允许完全访问」后可使用语音润色")
            : nil
    }

    func apply(status: VoiceIPCStatusSnapshot) {
        polishEnabled = status.polishEnabled
        updatePolishBadge()

        let alive = status.isSessionFresh()
        if !alive {
            isSleeping = true
            setRecordingAppearance(false)
            statusLabel.text = "后台已休眠 · 轻点唤醒"
            statusLabel.textColor = .secondaryLabel
            micIconView.image = UIImage(systemName: "bolt.fill")
            micIconView.tintColor = .secondaryLabel
            levelStack.isHidden = true
            dictationButton.backgroundColor = .tertiarySystemFill
            dictationButton.layer.borderWidth = 0
            updateAudioLevel(0)
            return
        }

        isSleeping = false
        levelStack.isHidden = false
        dictationButton.layer.borderWidth = 0
        statusLabel.text = status.statusText.isEmpty ? status.state.shortLabel : status.statusText
        let recording = status.state == .listening || status.state == .capturing
        statusLabel.textColor = recording ? .systemBackground : .label
        micIconView.image = UIImage(systemName: recording ? "mic.fill" : "mic")
        micIconView.tintColor = recording
            ? UIColor(red: 0.96, green: 0.34, blue: 0.30, alpha: 1.0)
            : .label
        setRecordingAppearance(recording)
        updateAudioLevel(status.audioLevel)
    }

    func setRestoreVisible(_ visible: Bool) {
        restoreButton.isHidden = !visible
    }

    func updateAudioLevel(_ level: Float) {
        let normalized = max(0, min(1, level))
        // Center-peaked organic 5-bar envelope; monochrome crisp contrast (no red-on-blue clash).
        let weights: [Float] = [0.55, 0.85, 1.0, 0.85, 0.55]
        let thresholds: [Float] = [0.06, 0.18, 0.34, 0.52, 0.72]
        let activeColor: UIColor = isRecording ? .systemBackground : .label
        let inactiveColor: UIColor = isRecording
            ? UIColor.systemBackground.withAlphaComponent(0.32)
            : .tertiaryLabel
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
        config.baseBackgroundColor = polishEnabled ? .label : .tertiarySystemFill
        config.baseForegroundColor = polishEnabled ? .systemBackground : .secondaryLabel
        polishButton.configuration = config
        polishButton.alpha = 1
        polishButton.layer.borderWidth = 0
    }

    private func setRecordingAppearance(_ recording: Bool) {
        guard recording != isRecording else { return }
        isRecording = recording
        pulseLayer?.removeFromSuperlayer()
        pulseLayer = nil
        if recording {
            // Crisp dark ink pill (white in dark mode) with subtle breathe — zero harsh red/blue clash.
            dictationButton.backgroundColor = .label
            let pulse = CALayer()
            pulse.backgroundColor = UIColor.label.withAlphaComponent(0.18).cgColor
            pulse.cornerRadius = dictationButton.layer.cornerRadius
            pulse.frame = dictationButton.bounds
            dictationButton.layer.insertSublayer(pulse, at: 0)
            pulseLayer = pulse
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 0.0
            anim.toValue = 0.35
            anim.duration = 0.75
            anim.autoreverses = true
            anim.repeatCount = .infinity
            pulse.add(anim, forKey: "pulse")
        } else if !isSleeping {
            dictationButton.backgroundColor = .tertiarySystemFill
        }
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
