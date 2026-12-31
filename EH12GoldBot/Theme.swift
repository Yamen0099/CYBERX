import SwiftUI

// MARK: - Chef Hamid identity (exact palette)

enum EH {
    static let ink       = Color(hex: 0x070605) // #070605
    static let bone      = Color(hex: 0xECE7DF) // #ece7df
    static let mist      = Color(hex: 0x9A9186) // #9a9186
    static let graphite  = Color(hex: 0x2B2620) // #2b2620
    static let gold      = Color(hex: 0xE0A83E) // #e0a83e
    static let goldDeep  = Color(hex: 0xB97E1E) // #b97e1e
    static let ember     = Color(hex: 0xFF8A3C) // #ff8a3c

    /// Silk easing — CSS cubic-bezier(.2,.7,.1,1)
    static func silk(_ duration: Double = 0.7) -> Animation {
        .timingCurve(0.2, 0.7, 0.1, 1.0, duration: duration)
    }
    static func silkDelayed(_ delay: Double, duration: Double = 0.7) -> Animation {
        silk(duration).delay(delay)
    }

    static let goldGradient = LinearGradient(
        colors: [gold, goldDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let cardGradient = LinearGradient(
        colors: [graphite.opacity(0.85), graphite.opacity(0.35)],
        startPoint: .top, endPoint: .bottom)
    static let emberGradient = LinearGradient(
        colors: [ember, goldDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red:   Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue:  Double(hex & 0xFF) / 255.0)
    }
}

// MARK: - Typography
// Display: Didot (Bodoni-class Didone serif shipped with iOS), italic accents.
// Arabic display: Geeza Pro — the elegant Arabic serif shipped with iOS.
// Body: clean system sans. Font.custom falls back gracefully if a face is absent.

enum EHFont {
    static func display(_ size: CGFloat) -> Font { .custom("Didot", size: size) }
    static func displayItalic(_ size: CGFloat) -> Font { .custom("Didot-Italic", size: size) }
    static func displayBold(_ size: CGFloat) -> Font { .custom("Didot-Bold", size: size) }
    static func arabicDisplay(_ size: CGFloat) -> Font { .custom("GeezaPro", size: size) }
    static func arabicDisplayBold(_ size: CGFloat) -> Font { .custom("GeezaPro-Bold", size: size) }
    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
    static func numeral(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }
    /// Wide-tracked uppercase eyebrow label (Latin).
    static func eyebrow(_ size: CGFloat = 11) -> Font {
        .system(size: size, weight: .semibold)
    }
}

// MARK: - Background: ink + vignette + grain + faint gold aura

struct EHBackground: View {
    var body: some View {
        ZStack {
            EH.ink
            // Warm aura, top — like light falling on a dark room
            RadialGradient(colors: [EH.gold.opacity(0.14), .clear],
                           center: UnitPoint(x: 0.5, y: -0.1),
                           startRadius: 0, endRadius: 520)
            RadialGradient(colors: [EH.ember.opacity(0.05), .clear],
                           center: UnitPoint(x: 0.9, y: 1.05),
                           startRadius: 0, endRadius: 460)
            // Vignette
            RadialGradient(colors: [.clear, Color.black.opacity(0.55)],
                           center: .center, startRadius: 240, endRadius: 720)
            GrainOverlay()
        }
        .ignoresSafeArea()
    }
}

/// Deterministic film grain (seeded, so it never flickers between renders).
struct GrainOverlay: View {
    var body: some View {
        Canvas { context, size in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func next() -> Double {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Double((seed >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
            }
            let count = 1100
            for _ in 0..<count {
                let x = next() * size.width
                let y = next() * size.height
                let a = 0.02 + next() * 0.05
                let r = next() < 0.85 ? 0.7 : 1.3
                context.fill(
                    Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                    with: .color(EH.bone.opacity(a)))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Premium card + gold hairline

struct PremiumCard: ViewModifier {
    var cornerRadius: CGFloat = 22
    var highlighted: Bool = false
    func body(content: Content) -> some View {
        content
            .background(EH.cardGradient, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [EH.gold.opacity(highlighted ? 0.65 : 0.32),
                                     EH.gold.opacity(0.06),
                                     EH.goldDeep.opacity(highlighted ? 0.45 : 0.18)],
                            startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1))
            .shadow(color: Color.black.opacity(0.55), radius: 18, x: 0, y: 10)
    }
}

extension View {
    func premiumCard(cornerRadius: CGFloat = 22, highlighted: Bool = false) -> some View {
        modifier(PremiumCard(cornerRadius: cornerRadius, highlighted: highlighted))
    }
}

/// Gold hairline divider, fading at both ends.
struct GoldHairline: View {
    var body: some View {
        LinearGradient(colors: [.clear, EH.gold.opacity(0.55), .clear],
                       startPoint: .leading, endPoint: .trailing)
            .frame(height: 1)
    }
}

/// Section eyebrow: small gold rule + tracked label (+ optional italic Latin accent).
struct SectionEyebrow: View {
    let arabic: String
    var latin: String? = nil
    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(EH.goldGradient).frame(width: 26, height: 1)
            Text(arabic)
                .font(EHFont.arabicDisplayBold(15))
                .foregroundStyle(EH.bone)
            if let latin {
                Text(latin)
                    .font(EHFont.displayItalic(14))
                    .foregroundStyle(EH.gold.opacity(0.85))
            }
            Spacer()
        }
    }
}

// MARK: - Staggered reveal

struct Reveal: ViewModifier {
    var delay: Double = 0
    var yOffset: CGFloat = 22
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : yOffset)
            .onAppear {
                withAnimation(EH.silkDelayed(delay, duration: 0.85)) { shown = true }
            }
    }
}

extension View {
    func reveal(delay: Double = 0, yOffset: CGFloat = 22) -> some View {
        modifier(Reveal(delay: delay, yOffset: yOffset))
    }
}

// MARK: - Buttons

struct GoldButtonStyle: ButtonStyle {
    var enabled: Bool = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EHFont.body(16, weight: .semibold))
            .foregroundStyle(enabled ? EH.ink : EH.mist)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(
                enabled ? AnyShapeStyle(EH.goldGradient)
                        : AnyShapeStyle(EH.graphite.opacity(0.7)),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(EH.gold.opacity(enabled ? 0.7 : 0.15), lineWidth: 1))
            .shadow(color: enabled ? EH.goldDeep.opacity(0.35) : .clear, radius: 14, y: 6)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(EH.silk(0.35), value: configuration.isPressed)
    }
}

struct GhostButtonStyle: ButtonStyle {
    var tint: Color = EH.gold
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EHFont.body(14, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(EH.graphite.opacity(0.45),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tint.opacity(0.4), lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(EH.silk(0.35), value: configuration.isPressed)
    }
}

/// Pressable pill (timeframes, filters, quick prompts).
struct Pill: View {
    let title: String
    var selected: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(EHFont.body(13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? EH.ink : EH.mist)
                .padding(.horizontal, 15).padding(.vertical, 8)
                .background(
                    selected ? AnyShapeStyle(EH.goldGradient)
                             : AnyShapeStyle(EH.graphite.opacity(0.5)),
                    in: Capsule())
                .overlay(Capsule().strokeBorder(
                    EH.gold.opacity(selected ? 0.8 : 0.22), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .animation(EH.silk(0.45), value: selected)
    }
}
