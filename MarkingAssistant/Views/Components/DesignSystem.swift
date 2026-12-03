import CoreText
import SwiftUI
import UIKit

// MARK: - Color tokens
//
// Design language (2026-11 guidelines): warm paper + navy, light-only.
// A Material-style ramp mapped from the approved mockups:
//   - Navy primary   = the app's actions and structure.
//   - Deep-red ink   = the teacher's decision (pen, confirmed marks).
//   - Light-blue     = AI assist containers and selection states.
// The app is locked to light appearance (`.preferredColorScheme(.light)` at
// the root) — tokens are fixed values, no dark variants.

/// Full color ramp from the design guidelines (single light appearance).
enum MAColor {
    // Primary — deep navy
    static let primary = Color(hex: "13295D")
    static let onPrimary = Color(hex: "FFFFFF")
    static let primaryContainer = Color(hex: "2C4075")
    static let onPrimaryContainer = Color(hex: "9AADEA")
    static let primaryFixed = Color(hex: "DBE1FF")
    static let onPrimaryFixed = Color(hex: "001849")

    // Secondary — slate blue-grey (muted text, soft chips)
    static let secondary = Color(hex: "555F6F")
    static let secondaryContainer = Color(hex: "D9E3F7")
    static let onSecondaryContainer = Color(hex: "5B6576")
    static let secondaryFixed = Color(hex: "D9E3F7")
    static let onSecondaryFixed = Color(hex: "121C2A")
    static let secondaryFixedDim = Color(hex: "BDC7DA")

    // Tertiary — deep red, the teacher's ink family
    static let tertiary = Color(hex: "5D080A")
    static let tertiaryContainer = Color(hex: "7D201D")
    static let onTertiaryContainer = Color(hex: "FF8F85")
    static let tertiaryFixed = Color(hex: "FFDAD6")
    static let onTertiaryFixedVariant = Color(hex: "832521")
    static let tertiaryFixedDim = Color(hex: "FFB4AC")

    // Surfaces — warm paper
    static let surface = Color(hex: "FAF9F7")
    static let surfaceLowest = Color(hex: "FFFFFF")
    static let surfaceLow = Color(hex: "F4F3F1")
    static let surfaceContainer = Color(hex: "EFEEEC")
    static let surfaceHigh = Color(hex: "E9E8E6")
    static let surfaceHighest = Color(hex: "E3E2E0")
    static let surfaceTint = Color(hex: "495C93")

    // Content colors
    static let onSurface = Color(hex: "1A1C1B")
    static let onSurfaceVariant = Color(hex: "44464F")
    static let outline = Color(hex: "757680")
    static let outlineVariant = Color(hex: "C5C6D1")
    /// Hairline stroke between chrome surfaces (outline-variant at half strength).
    static let hairline = Color(hex: "C5C6D1").opacity(0.5)

    /// DESIGN.md ghost-tool active pill: ink-tinted wash `rgba(44,64,117,0.08)`.
    static let inkWash = Color(hex: "2C4075").opacity(0.08)
    /// DESIGN.md L1 card seam (`#E6E4DF`).
    static let paperSeam = Color(hex: "E6E4DF")
    /// DESIGN.md L2 floating border (`#D8D5CE`).
    static let paperEdge = Color(hex: "D8D5CE")

    // Error
    static let error = Color(hex: "BA1A1A")
    static let errorContainer = Color(hex: "FFDAD6")
    static let onErrorContainer = Color(hex: "93000A")

    // Attention — a third signal, kept clear of both the navy chrome and the
    // teacher's deep-red ink. Used when a score disagrees with an AI mark the
    // teacher had already approved.
    static let warning = Color(hex: "A15C00")
    static let warningContainer = Color(hex: "FFF0D4")

    // Inverse (badges over imagery)
    static let inverseSurface = Color(hex: "2F3130")
    static let inverseOnSurface = Color(hex: "F1F1EF")
}

/// Soft navy-tinted elevation per DESIGN.md "Elevation & Depth" — three
/// levels of ambient diffusion plus physical micro-borders, never harsh.
enum MAShadow {
    static let tint = Color(hex: "2C4075")

    /// L1 — tiled cards & content panels: `0 1 3 rgba(44,64,117,0.04)`.
    static func card() -> (color: Color, radius: CGFloat, y: CGFloat) {
        (tint.opacity(0.04), 3, 1)
    }
    /// L2 — floating palettes & docks: dual-layer ambient occlusion.
    static func floating() -> [(color: Color, radius: CGFloat, y: CGFloat)] {
        [(tint.opacity(0.06), 12, 4), (tint.opacity(0.04), 2, 1)]
    }
    /// L3 — modal sheets & navigation overlays.
    static func modal() -> [(color: Color, radius: CGFloat, y: CGFloat)] {
        [(tint.opacity(0.12), 32, 12)]
    }
    /// The paper folio itself — the one heavier shadow, like a sheet on a desk.
    static func paper() -> (color: Color, radius: CGFloat, y: CGFloat) {
        (tint.opacity(0.08), 28, 8)
    }
}

/// Ink for review bookmarks — navy selection frames on light-blue fills
/// (the guidelines' bookmark/selection treatment).
enum MABookmark {
    static let ink = MAColor.primary
    static let fill = MAColor.secondaryContainer.opacity(0.2)
}

/// The inks that land on the paper.
enum MAInk {
    /// The teacher's red pen — deep red from the guidelines' tertiary family
    /// (asset-managed so the app tint follows the same source).
    static let pen = Color("AccentColor")
    /// AI-suggested marks awaiting the teacher's decision — navy like every
    /// other AI accent in the guidelines (violet retired 2026-11).
    static let ai = MAColor.primary
    /// A mark at full marks reads green — the only place the palette spends
    /// green on a mark.
    static let full = Color(hex: "2E7D32")

    /// A mark's colour at a glance: full marks green, some marks red, none
    /// grey. The score speaks for itself — no tick or cross glyph.
    static func score(_ value: Double, of maxMark: Double) -> Color {
        if value <= 0.001 { return MAColor.outline }
        if value >= maxMark - 0.001 { return full }
        return pen
    }
}

/// Palette offered when creating a class folder. Fixed, user-chosen identity colors.
enum MAClassPalette {
    static let hexes = [
        "C62828", "E64A19", "F9A825", "2E7D32", "00897B", "0288D1",
        "3949AB", "8E24AA", "D81B60", "6D4C41", "455A64",
    ]
}

extension Color {
    init(hex: String) {
        let value = UInt64(hex.replacingOccurrences(of: "#", with: ""), radix: 16) ?? 0
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

// MARK: - Typography
//
// Manrope for headlines and score numerals; Plus Jakarta Sans for body,
// labels and captions — bundled as static TTFs (see Resources/Fonts and
// UIAppFonts). Sizes follow the guidelines' scale.

extension UIFont {
    /// Loads a bundled custom face with OpenType common ligatures disabled.
    ///
    /// Manrope ships a `liga` rule that turns `(c)` into a copyright glyph
    /// (`parenleft_c_parenright.liga`), which makes question refs like `1(c)`
    /// render as `1©` even when the stored string is pure ASCII.
    static func maCustom(_ name: String, size: CGFloat, fallbackWeight: UIFont.Weight = .bold) -> UIFont {
        guard let base = UIFont(name: name, size: size) else {
            return UIFont.systemFont(ofSize: size, weight: fallbackWeight)
        }
        let features: [[UIFontDescriptor.FeatureKey: Int]] = [
            [
                .type: kLigaturesType,
                .selector: kCommonLigaturesOffSelector,
            ]
        ]
        let descriptor = base.fontDescriptor.addingAttributes([.featureSettings: features])
        return UIFont(descriptor: descriptor, size: size)
    }
}

extension Font {
    /// Manrope SemiBold 32 — large screen titles.
    static let maHeadlineLG = Font(UIFont.maCustom("Manrope-SemiBold", size: 32, fallbackWeight: .semibold))
    /// Manrope SemiBold 22 — section headers.
    static let maHeadlineMD = Font(UIFont.maCustom("Manrope-SemiBold", size: 22, fallbackWeight: .semibold))
    /// Manrope SemiBold 18 — nav titles, card titles.
    static let maHeadlineSM = Font(UIFont.maCustom("Manrope-SemiBold", size: 18, fallbackWeight: .semibold))
    /// Plus Jakarta Sans Regular 17 — lead body copy.
    static let maBodyLG = Font.custom("PlusJakartaSans-Regular", size: 17)
    /// Plus Jakarta Sans Regular 15 — default body copy.
    static let maBodyMD = Font.custom("PlusJakartaSans-Regular", size: 15)
    /// Plus Jakarta Sans Regular 13 — secondary body copy.
    static let maBodySM = Font.custom("PlusJakartaSans-Regular", size: 13)
    /// Plus Jakarta Sans SemiBold 14 — buttons, emphasized rows.
    static let maLabelMD = Font.custom("PlusJakartaSans-SemiBold", size: 14)
    /// Plus Jakarta Sans SemiBold 12 — chips, small controls.
    static let maLabelSM = Font.custom("PlusJakartaSans-SemiBold", size: 12)
    /// Plus Jakarta Sans Medium 11 — captions, metadata.
    static let maCaption = Font.custom("PlusJakartaSans-Medium", size: 11)
    /// Manrope Bold — score numerals (default 17; scale to context).
    static func maScore(_ size: CGFloat = 17) -> Font {
        Font(UIFont.maCustom("Manrope-Bold", size: size, fallbackWeight: .bold))
    }
}

// MARK: - Spacing & shape
//
// Step scale and radii from the guidelines' spacing/radius tokens.

enum MASpace {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 16
    static let lg: CGFloat = 24
    static let xl: CGFloat = 32
    static let xxl: CGFloat = 48
}

enum MARadius {
    static let sm: CGFloat = 4
    /// Basic controls (DESIGN.md "roundedness 2" — 8px controls).
    static let md: CGFloat = 8
    /// Cards & content containers (DESIGN.md `rounded-lg` 16px).
    static let lg: CGFloat = 16
    /// Floating tool capsules & sheets (DESIGN.md `rounded-xl` 24px).
    static let xl: CGFloat = 24
}

// MARK: - Motion tokens
//
// Values from Apple's fluid-interface practice: critically damped springs by
// default (no overshoot), slight bounce only when a gesture carried momentum.

enum MASpring {
    /// Layout changes, grid insertions, presentable state.
    case `default`
    /// Snappier in-place transitions (chips, toggles).
    case snap
    /// Press-down feedback. Follows the finger immediately.
    case press
    /// Momentum settle — only where the gesture carried velocity (drags, flicks).
    case settle

    var animation: Animation {
        switch self {
        case .default: .spring(response: 0.4, dampingFraction: 1.0)
        case .snap: .spring(response: 0.3, dampingFraction: 1.0)
        case .press: .spring(response: 0.2, dampingFraction: 1.0)
        case .settle: .spring(response: 0.4, dampingFraction: 0.85)
        }
    }

    /// Reduced motion never removes feedback — it swaps springs for brief cross-fades.
    static func resolved(_ style: MASpring, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : style.animation
    }
}

// MARK: - Press feedback
//
// Feedback lands on pointer-down (the moment contact happens), not on release.

struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(MASpring.resolved(.press, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
}

// MARK: - Elevation (DESIGN.md "Elevation & Depth")
//
// Level 0 is the flat canvas; levels 1–3 layer physical micro-borders with
// soft ambient navy diffusion instead of harsh synthetic shadows.

enum MAElevation {
    case card       // L1 — tiled cards & panels
    case floating   // L2 — docks, floating toolbars, drawers
    case modal      // L3 — sheets & overlays
}

struct ElevationModifier: ViewModifier {
    let level: MAElevation

    func body(content: Content) -> some View {
        switch level {
        case .card:
            content
                .shadow(color: MAShadow.tint.opacity(0.04), radius: 3, x: 0, y: 1)
        case .floating:
            content
                .shadow(color: MAShadow.tint.opacity(0.06), radius: 12, x: 0, y: 4)
                .shadow(color: MAShadow.tint.opacity(0.04), radius: 2, x: 0, y: 1)
        case .modal:
            content
                .shadow(color: MAShadow.tint.opacity(0.12), radius: 32, x: 0, y: 12)
        }
    }
}

extension View {
    func maElevation(_ level: MAElevation) -> some View {
        modifier(ElevationModifier(level: level))
    }

    /// DESIGN.md Level-1 card: pure-cotton white surface, 1px paper seam,
    /// 16px radius, minimal diffused shadow. The one card recipe to use.
    func cardStyle(radius: CGFloat = MARadius.lg) -> some View {
        self
            .background(MAColor.surfaceLowest, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(MAColor.paperSeam, lineWidth: 1)
            }
            .maElevation(.card)
    }
}

// MARK: - Dynamic motion (App Store-feature energy, HIG-legal)
//
// Entrance choreography and pointer physics that make surfaces feel alive
// without stealing control: springs, never easing; every beat skippable.

/// Staggered entrance — cards ripple in with a small rise + fade. Skipped
/// entirely under reduced motion.
struct StaggeredAppear: ViewModifier {
    let index: Int
    var perItemDelay: Double = 0.045
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .scaleEffect(shown ? 1 : 0.97)
            .onAppear {
                guard !reduceMotion else { shown = true; return }
                withAnimation(MASpring.default.animation.delay(Double(index) * perItemDelay)) {
                    shown = true
                }
            }
    }
}

extension View {
    func staggeredAppear(index: Int, delay: Double = 0.045) -> some View {
        modifier(StaggeredAppear(index: index, perItemDelay: delay))
    }

    /// Pointer hover lift for cards — the App-Store-shelf feel on trackpads.
    /// No-op on touch (onHover never fires), respected under reduced motion.
    func hoverLift() -> some View {
        modifier(HoverLiftModifier())
    }
}

private struct HoverLiftModifier: ViewModifier {
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering && !reduceMotion ? 1.02 : 1)
            .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: hovering)
            .onHover { hovering = $0 }
    }
}

// MARK: - Haptics
//
// Reserved for meaningful moments: commit, warn, error. Never on every tap.

enum MAHaptic {
    case light
    case success
    case warning
    case error

    static func fire(_ kind: MAHaptic) {
        switch kind {
        case .light:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}
