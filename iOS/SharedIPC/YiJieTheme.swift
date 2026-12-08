import SwiftUI
import UIKit

/// YiJie (一芥智能) Design Tokens shared across VoiceInputiOS, VoiceInputKeyboard, and VoiceInputLiveActivity.
/// Pure UIKit/SwiftUI only — zero ASR/LLM dependencies so keyboard extension stays lightweight.
public enum YiJieTheme {
    // MARK: - Radius Tokens
    public enum Radius {
        public static let control: CGFloat = 8
        public static let button: CGFloat = 12
        public static let card: CGFloat = 16
        public static let sheet: CGFloat = 20
        public static let pill: CGFloat = 999
    }

    // MARK: - Color Helpers
    private static func uiHex(_ hex: UInt32, alpha: CGFloat = 1.0) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    private static func adaptive(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        }
    }

    // MARK: - Brand Constants (Fixed)
    public static let emeraldDeepUI = uiHex(0x0E2720)
    public static let emeraldUI = uiHex(0x163B31)
    public static let emeraldMidUI = uiHex(0x1F4E41)
    public static let goldLightUI = uiHex(0xE4C78D)
    public static let goldInkUI = uiHex(0x8A6630)
    public static let goldLineDarkUI = uiHex(0xE4C78D, alpha: 0.34)
    public static let goldHairlineDarkUI = uiHex(0xE4C78D, alpha: 0.18)

    public static let onDarkPrimaryUI = uiHex(0xF4F1E8)
    public static let onDarkBodyUI = uiHex(0xC6D4CE)
    public static let onDarkMutedUI = uiHex(0x8EA59D)

    public static let recordingOnDarkUI = uiHex(0xE0684A)

    // MARK: - Adaptive Surface & Border Tokens (UIKit)
    public static let canvasUI = adaptive(light: uiHex(0xF6F3EA), dark: uiHex(0x0A1C16))
    public static let canvasAltUI = adaptive(light: uiHex(0xEEE9DD), dark: uiHex(0x0E2720))
    public static let surfaceUI = adaptive(light: uiHex(0xFFFFFF), dark: uiHex(0x0E2720))
    public static let elevatedUI = adaptive(light: uiHex(0xFFFFFF), dark: uiHex(0x163B31))
    public static let hairlineUI = adaptive(light: uiHex(0xDFD8C8), dark: goldHairlineDarkUI)
    public static let borderStrongUI = adaptive(light: uiHex(0xCCC3AE), dark: goldLineDarkUI)

    public static let emeraldSoftUI = adaptive(light: uiHex(0xE6EFE9), dark: uiHex(0x8EC9AE, alpha: 0.14))
    public static let emeraldLineUI = adaptive(light: uiHex(0xB6CCC2), dark: uiHex(0x8EC9AE, alpha: 0.34))
    public static let goldSoftUI = adaptive(light: uiHex(0xF5EEE0), dark: uiHex(0xE4C78D, alpha: 0.12))
    public static let goldBorderUI = adaptive(light: uiHex(0xDDCAA5), dark: uiHex(0xE4C78D, alpha: 0.32))

    // MARK: - Adaptive Text Tokens (UIKit)
    public static let textPrimaryUI = adaptive(light: uiHex(0x16231F), dark: onDarkPrimaryUI)
    public static let textBodyUI = adaptive(light: uiHex(0x3D4D47), dark: onDarkBodyUI)
    public static let textMutedUI = adaptive(light: uiHex(0x66756F), dark: onDarkMutedUI)
    public static let accentUI = adaptive(light: emeraldUI, dark: goldLightUI)

    // MARK: - Semantic Status Tokens (UIKit)
    public static let recordingUI = adaptive(light: uiHex(0xB3472E), dark: recordingOnDarkUI)
    public static let successUI = adaptive(light: emeraldMidUI, dark: uiHex(0x8EC9AE))
    public static let successSoftUI = emeraldSoftUI
    public static let warningUI = adaptive(light: uiHex(0xB45309), dark: goldLightUI)
    public static let warningSoftUI = adaptive(light: uiHex(0xFBF1E3), dark: uiHex(0xE4C78D, alpha: 0.14))
    public static let destructiveUI = adaptive(light: uiHex(0x991B1B), dark: uiHex(0xF87171))
    public static let destructiveSoftUI = adaptive(light: uiHex(0xFEF2F2), dark: uiHex(0xF87171, alpha: 0.14))
    public static let destructiveBorderUI = adaptive(light: uiHex(0xFECACA), dark: uiHex(0xF87171, alpha: 0.32))

    // MARK: - Keyboard Specific Tokens (UIKit)
    public static let keyboardBarBgUI = adaptive(light: uiHex(0xF6F3EA), dark: emeraldDeepUI)
    public static let keyboardBarHairlineUI = adaptive(light: uiHex(0xDFD8C8), dark: goldLineDarkUI)
    public static let keyboardIdlePillBgUI = adaptive(light: uiHex(0xFFFFFF), dark: emeraldUI)
    public static let keyboardIdlePillBorderUI = adaptive(light: uiHex(0xCCC3AE), dark: goldLineDarkUI)
    public static let keyboardRecordingPillBgUI = adaptive(light: emeraldDeepUI, dark: emeraldUI)
    public static let keyboardRecordingPillBorderUI = adaptive(light: emeraldMidUI, dark: goldLineDarkUI)
    public static let keyboardSleepingPillBgUI = adaptive(light: uiHex(0xF5EEE0), dark: emeraldUI)
    public static let keyboardSleepingPillBorderUI = adaptive(light: uiHex(0xDDCAA5), dark: goldLineDarkUI)
    public static let keyboardSleepingPillTextUI = adaptive(light: goldInkUI, dark: goldLightUI)
    public static let keyboardPolishOnBgUI = adaptive(light: emeraldDeepUI, dark: goldLightUI)
    public static let keyboardPolishOnFgUI = adaptive(light: goldLightUI, dark: emeraldDeepUI)
    public static let keyboardPolishOffBgUI = adaptive(light: uiHex(0xF6F3EA), dark: uiHex(0x0A1C16))
    public static let keyboardPolishOffFgUI = adaptive(light: uiHex(0x66756F), dark: onDarkMutedUI)
    public static let keyboardPolishOffBorderUI = adaptive(light: uiHex(0xCCC3AE), dark: uiHex(0xE4C78D, alpha: 0.28))
    public static let keyboardKeyBgUI = adaptive(light: uiHex(0xFFFFFF), dark: emeraldUI)
    public static let keyboardKeyBorderUI = adaptive(light: uiHex(0xDFD8C8), dark: uiHex(0xE4C78D, alpha: 0.22))
    public static let keyboardSpecialKeyBgUI = adaptive(light: uiHex(0xEEE9DD), dark: uiHex(0x0A1C16))

    // MARK: - SwiftUI Color Wrappers
    public static let emeraldDeep = Color(uiColor: emeraldDeepUI)
    public static let emerald = Color(uiColor: emeraldUI)
    public static let emeraldMid = Color(uiColor: emeraldMidUI)
    public static let goldLight = Color(uiColor: goldLightUI)
    public static let goldInk = Color(uiColor: goldInkUI)
    public static let goldLineDark = Color(uiColor: goldLineDarkUI)
    public static let goldHairlineDark = Color(uiColor: goldHairlineDarkUI)

    public static let onDarkPrimary = Color(uiColor: onDarkPrimaryUI)
    public static let onDarkBody = Color(uiColor: onDarkBodyUI)
    public static let onDarkMuted = Color(uiColor: onDarkMutedUI)
    public static let recordingOnDark = Color(uiColor: recordingOnDarkUI)

    public static let canvas = Color(uiColor: canvasUI)
    public static let canvasAlt = Color(uiColor: canvasAltUI)
    public static let surface = Color(uiColor: surfaceUI)
    public static let elevated = Color(uiColor: elevatedUI)
    public static let hairline = Color(uiColor: hairlineUI)
    public static let borderStrong = Color(uiColor: borderStrongUI)

    public static let emeraldSoft = Color(uiColor: emeraldSoftUI)
    public static let emeraldLine = Color(uiColor: emeraldLineUI)
    public static let goldSoft = Color(uiColor: goldSoftUI)
    public static let goldBorder = Color(uiColor: goldBorderUI)

    public static let textPrimary = Color(uiColor: textPrimaryUI)
    public static let textBody = Color(uiColor: textBodyUI)
    public static let textMuted = Color(uiColor: textMutedUI)
    public static let accent = Color(uiColor: accentUI)

    public static let recording = Color(uiColor: recordingUI)
    public static let success = Color(uiColor: successUI)
    public static let successSoft = Color(uiColor: successSoftUI)
    public static let warning = Color(uiColor: warningUI)
    public static let warningSoft = Color(uiColor: warningSoftUI)
    public static let destructive = Color(uiColor: destructiveUI)
    public static let destructiveSoft = Color(uiColor: destructiveSoftUI)
    public static let destructiveBorder = Color(uiColor: destructiveBorderUI)

    /// Official 118° champagne-gold CTA gradient for dark emerald surfaces.
    public static let goldGradDark = LinearGradient(
        stops: [
            .init(color: Color(uiColor: uiHex(0xF6E5BE)), location: 0.0),
            .init(color: Color(uiColor: uiHex(0xD3AC68)), location: 0.48),
            .init(color: Color(uiColor: uiHex(0xF4E4BF)), location: 0.80),
            .init(color: Color(uiColor: uiHex(0xC2974E)), location: 1.0),
        ],
        startPoint: UnitPoint(x: 0.06, y: 0.0),
        endPoint: UnitPoint(x: 0.94, y: 1.0)
    )

    /// Soft emerald-tinted shadow (never pure black).
    public static let softShadow = Color(uiColor: uiHex(0x0E2720, alpha: 0.12))
}

/// Official YiJie three-orbit astrolabe vector mark (SeedMark) for dark emerald surfaces.
public struct YiJieSeedMark: View {
    public let size: CGFloat

    public init(size: CGFloat = 34) {
        self.size = size
    }

    public var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 64.0
            context.scaleBy(x: s, y: s)

            let primaryGrad = GraphicsContext.Shading.linearGradient(
                Gradient(stops: [
                    .init(color: Color(red: 0.980, green: 0.941, blue: 0.824), location: 0.0),
                    .init(color: Color(red: 0.875, green: 0.725, blue: 0.459), location: 0.44),
                    .init(color: Color(red: 0.953, green: 0.875, blue: 0.686), location: 0.78),
                    .init(color: Color(red: 0.722, green: 0.557, blue: 0.275), location: 1.0),
                ]),
                startPoint: CGPoint(x: 5, y: 4),
                endPoint: CGPoint(x: 59, y: 60)
            )
            let secondaryGrad = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [
                    Color(red: 0.957, green: 0.886, blue: 0.714).opacity(0.84),
                    Color(red: 0.769, green: 0.604, blue: 0.322).opacity(0.48),
                ]),
                startPoint: CGPoint(x: 4, y: 60),
                endPoint: CGPoint(x: 60, y: 4)
            )

            func drawOrbit(angleDeg: CGFloat, lineWidth: CGFloat, shading: GraphicsContext.Shading) {
                var ellipse = Path(ellipseIn: CGRect(x: 32 - 24.4, y: 32 - 9.32, width: 48.8, height: 18.64))
                let transform = CGAffineTransform(translationX: 32, y: 32)
                    .rotated(by: angleDeg * .pi / 180.0)
                    .translatedBy(x: -32, y: -32)
                ellipse = ellipse.applying(transform)
                context.stroke(ellipse, with: shading, lineWidth: lineWidth)
            }

            drawOrbit(angleDeg: 38, lineWidth: 1.55, shading: secondaryGrad)
            drawOrbit(angleDeg: 98, lineWidth: 1.55, shading: secondaryGrad)
            drawOrbit(angleDeg: -22, lineWidth: 1.9, shading: primaryGrad)

            let nodes: [CGPoint] = [
                CGPoint(x: 54.71, y: 25.6),
                CGPoint(x: 15.10, y: 15.54),
                CGPoint(x: 26.19, y: 54.87),
            ]
            for pt in nodes {
                let halo = Path(ellipseIn: CGRect(x: pt.x - 4.9, y: pt.y - 4.9, width: 9.8, height: 9.8))
                context.stroke(halo, with: .color(YiJieTheme.goldLight.opacity(0.45)), lineWidth: 0.9)

                let orb = Path(ellipseIn: CGRect(x: pt.x - 2.9, y: pt.y - 2.9, width: 5.8, height: 5.8))
                let orbGrad = GraphicsContext.Shading.radialGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 1.0, green: 0.992, blue: 0.961), location: 0.0),
                        .init(color: Color(red: 0.906, green: 0.769, blue: 0.506), location: 0.55),
                        .init(color: Color(red: 0.714, green: 0.545, blue: 0.259), location: 1.0),
                    ]),
                    center: CGPoint(x: pt.x - 0.85, y: pt.y - 0.85),
                    startRadius: 0,
                    endRadius: 3.4
                )
                context.fill(orb, with: orbGrad)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
