import StormScopeKit
import SwiftUI

/// An SF Symbol for a WMO code, tinted by kind. Multicolor draws clouds and the moon white, which vanish on light cards.
struct WeatherIcon: View {
    let code: WeatherCode
    var body: some View {
        Image(systemName: code.symbol)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
            .accessibilityLabel(code.label)
    }

    private var tint: Color {
        let s = code.symbol
        if s.contains("bolt") { return .purple }
        if s.contains("snow") || s.contains("sleet") { return .cyan }
        if s.contains("rain") || s.contains("drizzle") { return .blue }
        if s.contains("moon") { return .indigo }
        if s.hasPrefix("sun") { return .orange }
        if s.contains("sun") { return .orange }
        return .gray
    }
}
