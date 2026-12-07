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
    private var pulseLayer: CALayer?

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

        statusLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        statusLabel.textColor = .label
        statusLabel.text = "轻点说话"
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        levelStack.axis = .horizontal
        levelStack.spacing = 3
        levelStack.alignment = .center
        for bar in levelBars {
            bar.backgroundColor = .systemBlue
            bar.layer.cornerRadius = 1.5
            bar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                bar.widthAnchor.constraint(equalToConstant: 3),
                bar.heightAnchor.constraint(equalToConstant: 6),
            ])
            levelStack.addArrangedSubview(bar)
        }

        let mic = UIImageView(image: UIImage(systemName: "mic.fill"))
        mic.tintColor = .systemBlue
        mic.setContentHuggingPriority(.required, for: .horizontal)

        let centerStack = UIStackView(arrangedSubviews: [mic, statusLabel, levelStack])
        centerStack.axis = .horizontal
        centerStack.spacing = 8
        centerStack.alignment = .center
        centerStack.isUserInteractionEnabled = false
        dictationButton.addSubview(centerStack)
        centerStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            centerStack.centerXAnchor.constraint(equalTo: dictationButton.centerXAnchor),
            centerStack.centerYAnchor.constraint(equalTo: dictationButton.centerYAnchor),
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
        accessBanner.numberOfLines = 2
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
            accessBanner.topAnchor.constraint(equalTo: topAnchor, constant: 2),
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
        statusLabel.text = status.statusText.isEmpty ? status.state.shortLabel : status.statusText
        polishEnabled = status.polishEnabled
        updatePolishBadge()
        updateAudioLevel(status.audioLevel)
        let recording = status.state == .listening || status.state == .capturing
        setRecordingAppearance(recording)
    }

    func setRestoreVisible(_ visible: Bool) {
        restoreButton.isHidden = !visible
    }

    func updateAudioLevel(_ level: Float) {
        let clamped = max(0, min(1, level))
        for (index, bar) in levelBars.enumerated() {
            let threshold = Float(index + 1) / Float(levelBars.count)
            let active = clamped >= threshold * 0.55
            bar.backgroundColor = active
                ? (isRecording ? .systemRed : .systemBlue)
                : .tertiaryLabel
            let h: CGFloat = active ? CGFloat(8 + index * 2) : 6
            bar.constraints.first { $0.firstAttribute == .height }?.constant = h
        }
    }

    private func updatePolishBadge() {
        polishButton.alpha = polishEnabled ? 1 : 0.45
        polishButton.layer.borderWidth = polishEnabled ? 1.5 : 0
        polishButton.layer.borderColor = UIColor.systemBlue.cgColor
    }

    private func setRecordingAppearance(_ recording: Bool) {
        guard recording != isRecording else { return }
        isRecording = recording
        pulseLayer?.removeFromSuperlayer()
        pulseLayer = nil
        if recording {
            dictationButton.backgroundColor = .systemRed.withAlphaComponent(0.18)
            let pulse = CALayer()
            pulse.backgroundColor = UIColor.systemRed.withAlphaComponent(0.25).cgColor
            pulse.cornerRadius = dictationButton.layer.cornerRadius
            pulse.frame = dictationButton.bounds
            dictationButton.layer.insertSublayer(pulse, at: 0)
            pulseLayer = pulse
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 0.35
            anim.toValue = 0.9
            anim.duration = 0.55
            anim.autoreverses = true
            anim.repeatCount = .infinity
            pulse.add(anim, forKey: "pulse")
        } else {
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
