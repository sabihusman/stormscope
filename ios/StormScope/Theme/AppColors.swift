import SwiftUI
import UIKit

/// The app's own colours, as fixed light and dark values. StormScope draws with the iOS system colours (grouped
/// background, card background, label) and its AccentColor asset; the eclipse switch needs each in both themes, so
/// they are read here in their light and dark forms rather than invented.
struct AppColors {
    /// The screen behind the cards (systemGroupedBackground).
    let background: Color
    /// Cards and the header (secondarySystemGroupedBackground).
    let surface: Color
    /// Primary text (label).
    let text: Color
    /// The app's accent (the AccentColor asset).
    let accent: Color
    /// RGB 0–255 of the text colour, for the sun and moon drawn on the switch.
    let textRGB: [Int]

    static let light = AppColors(style: .light)
    static let dark = AppColors(style: .dark)

    private init(style: UIUserInterfaceStyle) {
        let traits = UITraitCollection(userInterfaceStyle: style)
        let resolve = { (c: UIColor) in Color(uiColor: c.resolvedColor(with: traits)) }
        background = resolve(.systemGroupedBackground)
        surface = resolve(.secondarySystemGroupedBackground)
        text = resolve(.label)
        accent = resolve(UIColor(named: "AccentColor") ?? .systemBlue)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        UIColor.label.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        textRGB = [r, g, b].map { Int(($0 * 255).rounded()) }
    }
}

extension EclipseStyle {
    /// The switch in StormScope's colours (ECLIPSE_SWITCH.md, "Matching your app's colours"): the system greys and
    /// the blue accent at different opacities, no new hues. The eclipse itself (corona, glow, disc, amber) keeps its own.
    static func fromApp(light: AppColors, dark: AppColors) -> EclipseStyle {
        var s = EclipseStyle.standard
        // Glass: tracks run darker at the top to lighter at the bottom; knobs lighter at the top to darker at the bottom.
        s.lightTrack = [light.accent.opacity(0.55), light.accent.opacity(0.35), light.surface, light.background]
        s.lightRim = light.accent.opacity(0.36)
        s.darkTrack = [dark.background, dark.surface, dark.surface.opacity(0.85), dark.accent.opacity(0.25)]
        s.darkRim = dark.accent.opacity(0.3)
        s.lightThumb = [light.surface, light.background, light.accent.opacity(0.25)]
        s.darkThumb = [dark.accent.opacity(0.45), dark.surface, dark.background]
        s.ghostMoon = light.text
        s.ghostSun = dark.text
        // The sun in the light theme's ink on the light knob; the moon in the dark theme's text colour on the dark knob.
        s.sun = light.textRGB
        s.moon = dark.textRGB
        // `amber` and `veil` stay as the switch defines them (the app has no warm accent, and no darker background than black).
        return s
    }

    static let stormScope = EclipseStyle.fromApp(light: .light, dark: .dark)
}

/// An open sheet keeps the colour scheme it was presented with; this makes it follow the switch too (at totality,
/// with the rest of the app). It reads only `showsDark`, which changes once per switch, not every frame.
struct FollowsEclipse: ViewModifier {
    @Environment(Eclipse.self) private var eclipse: Eclipse?

    func body(content: Content) -> some View {
        content.preferredColorScheme(eclipse.map { $0.showsDark ? .dark : .light })
    }
}

extension View {
    /// For sheet content: follow the eclipse switch's light / dark theme.
    func followsEclipse() -> some View { modifier(FollowsEclipse()) }
}
