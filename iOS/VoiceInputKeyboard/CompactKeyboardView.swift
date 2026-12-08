import UIKit

enum CompactKeyboardLayout {
    case qwerty
    case symbols
    case numericDecimal
}

protocol CompactKeyboardViewDelegate: AnyObject {
    func compactKeyboardDidTapBackToVoice()
    func compactKeyboardInsertText(_ text: String)
    func compactKeyboardDeleteBackward()
    func compactKeyboardBeginContinuousDelete()
    func compactKeyboardEndContinuousDelete()
    func compactKeyboardReturn()
    func compactKeyboardDismiss()
}

final class CompactKeyboardView: UIView {
    weak var delegate: CompactKeyboardViewDelegate?

    private(set) var layout: CompactKeyboardLayout = .qwerty
    private var isShifted = false

    private let topHairline = UIView()
    private let topBar = UIView()
    private let backVoiceButton = UIButton(type: .system)
    private let hintLabel = UILabel()
    private let topDeleteButton = UIButton(type: .system)
    private let keysStack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
        applyLayout(.qwerty)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
        applyLayout(.qwerty)
    }

    private func setup() {
        backgroundColor = YiJieTheme.keyboardBarBgUI

        topHairline.backgroundColor = YiJieTheme.keyboardBarHairlineUI
        topHairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topHairline)

        var backConfig = UIButton.Configuration.filled()
        backConfig.title = "返回语音条"
        backConfig.image = UIImage(systemName: "mic.fill")
        backConfig.imagePadding = 5
        backConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        backConfig.baseBackgroundColor = YiJieTheme.keyboardPolishOnBgUI
        backConfig.baseForegroundColor = YiJieTheme.keyboardPolishOnFgUI
        backConfig.cornerStyle = .capsule
        backConfig.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 11, bottom: 5, trailing: 11)
        backConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        backVoiceButton.configuration = backConfig
        backVoiceButton.addTarget(self, action: #selector(backVoice), for: .touchUpInside)

        hintLabel.font = .systemFont(ofSize: 12, weight: .medium)
        hintLabel.textColor = YiJieTheme.textMutedUI
        hintLabel.textAlignment = .center

        topDeleteButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        topDeleteButton.tintColor = YiJieTheme.textPrimaryUI
        topDeleteButton.addTarget(self, action: #selector(deleteKey), for: .touchUpInside)
        let deleteLongPress = UILongPressGestureRecognizer(target: self, action: #selector(deleteLongPress(_:)))
        deleteLongPress.minimumPressDuration = 0.35
        topDeleteButton.addGestureRecognizer(deleteLongPress)

        topBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topBar)
        topBar.addSubview(backVoiceButton)
        topBar.addSubview(hintLabel)
        topBar.addSubview(topDeleteButton)
        backVoiceButton.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        topDeleteButton.translatesAutoresizingMaskIntoConstraints = false

        keysStack.axis = .vertical
        keysStack.spacing = 6
        keysStack.distribution = .fillEqually
        keysStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keysStack)

        NSLayoutConstraint.activate([
            topHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            topHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            topHairline.topAnchor.constraint(equalTo: topAnchor),
            topHairline.heightAnchor.constraint(equalToConstant: 1),
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            topBar.heightAnchor.constraint(equalToConstant: 34),
            backVoiceButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 8),
            backVoiceButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            topDeleteButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -8),
            topDeleteButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            hintLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backVoiceButton.trailingAnchor, constant: 6),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: topDeleteButton.leadingAnchor, constant: -6),
            keysStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            keysStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            keysStack.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 6),
            keysStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    func applyPreferredLayout(for keyboardType: UIKeyboardType) {
        switch keyboardType {
        case .numberPad, .decimalPad, .phonePad, .numbersAndPunctuation:
            applyLayout(.numericDecimal)
        default:
            applyLayout(.qwerty)
        }
    }

    func applyLayout(_ layout: CompactKeyboardLayout) {
        self.layout = layout
        isShifted = false
        keysStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch layout {
        case .qwerty:
            hintLabel.text = "英文"
            buildRows([
                ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
                ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
                ["⇧", "z", "x", "c", "v", "b", "n", "m", ".", ","],
                ["123", "🎤", "space", "return"],
            ])
        case .symbols:
            hintLabel.text = "符号"
            buildRows([
                ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
                ["#", ".", ",", "?", "!", "'", "+", "=", "*", "%"],
                ["ABC", "space", "return"],
            ])
        case .numericDecimal:
            hintLabel.text = "数字"
            buildRows([
                ["1", "2", "3"],
                ["4", "5", "6"],
                ["7", "8", "9"],
                [".", "0", "-", "return"],
            ])
        }
    }

    private func buildRows(_ rows: [[String]]) {
        for row in rows {
            let h = UIStackView()
            h.axis = .horizontal
            h.spacing = 5
            h.distribution = .fillEqually
            for key in row {
                h.addArrangedSubview(makeKey(title: key))
            }
            keysStack.addArrangedSubview(h)
        }
    }

    private func makeKey(title: String) -> UIButton {
        let button = UIButton(type: .system)
        let isReturn = title == "return"
        let isSpecial = title == "⇧" || title == "123" || title == "ABC" || title == "🎤"
        button.backgroundColor = isReturn
            ? YiJieTheme.keyboardPolishOnBgUI
            : (isSpecial ? YiJieTheme.keyboardSpecialKeyBgUI : YiJieTheme.keyboardKeyBgUI)
        button.setTitleColor(
            isReturn ? YiJieTheme.keyboardPolishOnFgUI : YiJieTheme.textPrimaryUI,
            for: .normal
        )
        button.layer.cornerRadius = YiJieTheme.Radius.control
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = isReturn ? 0 : 1
        button.layer.borderColor = YiJieTheme.keyboardKeyBorderUI.cgColor
        button.titleLabel?.font = .systemFont(ofSize: title == "space" ? 14 : 16, weight: .medium)
        button.setTitle(displayTitle(for: title), for: .normal)
        button.accessibilityIdentifier = title
        button.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)
        if title == "space" {
            button.setTitle("空格", for: .normal)
        }
        if title == "return" {
            button.setTitle("↵", for: .normal)
        }
        return button
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        for row in keysStack.arrangedSubviews {
            guard let h = row as? UIStackView else { continue }
            for view in h.arrangedSubviews {
                guard let btn = view as? UIButton, btn.accessibilityIdentifier != "return" else { continue }
                btn.layer.borderColor = YiJieTheme.keyboardKeyBorderUI.cgColor
            }
        }
    }

    private func displayTitle(for raw: String) -> String {
        if raw.count == 1, raw != ".", raw != ",", raw.first?.isLetter == true {
            return isShifted ? raw.uppercased() : raw
        }
        return raw
    }

    @objc private func keyTapped(_ sender: UIButton) {
        guard let id = sender.accessibilityIdentifier else { return }
        switch id {
        case "⇧":
            isShifted.toggle()
            refreshLetterCase()
        case "123":
            applyLayout(.symbols)
        case "ABC":
            applyLayout(.qwerty)
        case "🎤":
            delegate?.compactKeyboardDidTapBackToVoice()
        case "space":
            delegate?.compactKeyboardInsertText(" ")
        case "return":
            delegate?.compactKeyboardReturn()
        default:
            let out = displayTitle(for: id)
            delegate?.compactKeyboardInsertText(out)
            if isShifted, layout == .qwerty, id.count == 1, id.first?.isLetter == true {
                isShifted = false
                refreshLetterCase()
            }
        }
    }

    private func refreshLetterCase() {
        for row in keysStack.arrangedSubviews {
            guard let h = row as? UIStackView else { continue }
            for view in h.arrangedSubviews {
                guard let btn = view as? UIButton, let id = btn.accessibilityIdentifier else { continue }
                if id.count == 1, id.first?.isLetter == true {
                    btn.setTitle(displayTitle(for: id), for: .normal)
                }
            }
        }
    }

    @objc private func backVoice() { delegate?.compactKeyboardDidTapBackToVoice() }
    @objc private func deleteKey() { delegate?.compactKeyboardDeleteBackward() }

    @objc private func deleteLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            delegate?.compactKeyboardDeleteBackward()
            delegate?.compactKeyboardBeginContinuousDelete()
        case .ended, .cancelled, .failed:
            delegate?.compactKeyboardEndContinuousDelete()
        default:
            break
        }
    }
}
