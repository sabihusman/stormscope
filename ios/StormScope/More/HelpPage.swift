import StormScopeKit
import SwiftUI

/// More › What am I looking at? (port of HelpContent in src/components/Help.tsx): what the river-gauge colours, the
/// wind streaks and the air-quality discs mean.
struct HelpPage: View {
    @Environment(AppModel.self) private var app

    /// The wind speed at which a streak is darkest (alpha = 0.25 + speed / 12, capped at 0.9).
    private static let darkestStreakMs = (0.9 - 0.25) * 12

    private static let gaugeRows: [(RiverGauge.Risk, String, String)] = [
        (.flooding, "Red · flooding", "NOAA puts the river in flood (minor, moderate or major flood stage)."),
        (.high, "Orange · high", "NOAA's action stage is reached, or a USGS site's flow is 3× or more its median of the last 10 days."),
        (.elevated, "Yellow · elevated", "The stage is at 75 % of the minor flood stage or more, or a USGS site's flow is 1.75–3× its 10-day median."),
        (.normal, "Green · normal", "None of the above: below those marks, or NOAA reports no flooding."),
        (.unknown, "Grey · unknown", "No reading in the last 12 hours, or nothing to compare the reading with. A stale reading never shows as green."),
    ]

    var body: some View {
        List {
            Section {
                Text("My day follows your plans, typed or from your calendar, and shows the weather where each one is. Drag the picture or the bar below it to move through the day.")
                Text("The bar's upper row is the weather: yellow is sun, grey is cloud, blue-grey is dark, teal is rain, red is snow, ice, storms or a bad drive, and light grey means there is no forecast. The lower row is your plans, red where the weather gets in the way; the thin lines are travel.")
            } header: {
                Text("My day")
            } footer: {
                Text("The picture follows the forecast for that hour and place. It is a drawing, not a camera. The app never calls a road or a plan safe, and says when something could not be checked.")
            }
            Section {
                Text("Each dot is a NOAA river gauge. Its colour says how high the river is against that gauge's own flood marks.")
                ForEach(Self.gaugeRows, id: \.1) { risk, name, text in
                    HStack(alignment: .top, spacing: 10) {
                        Circle().fill(risk.color).frame(width: 12, height: 12).padding(.top, 4).accessibilityHidden(true)
                        Text("**\(name)** — \(text)")
                    }
                }
            } header: {
                Text("River gauge dots")
            } footer: {
                Text("Iowa Flood Center sensors report the water surface above sea level (hundreds of feet), labelled \"elevation\". Compare one of those with its own history, not with another gauge's stage. Tap a dot for its reading and flood stages.")
            }
            Section {
                Text("The moving lines drift with the forecast wind 10 m above the ground (Open-Meteo) at the time on the playback clock. The faster and darker a streak, the stronger the wind; streaks are darkest from about \(app.units.speed(Self.darkestStreakMs)) up.")
            } header: {
                Text("Wind streaks")
            } footer: {
                Text("The streaks look the same at every zoom. They show direction and relative speed, not gusts: the wind for your place is in the line above the playback control, and on the forecast page (My day, then 7 days).")
            }
            Section {
                Text("Each shaded disc is a 25 km circle around an EPA AirNow monitor with a reading less than 2 hours old, in the colour of that reading's US AQI category. Where discs overlap, the worse reading shows. No shading means no recent monitor there: the app never estimates between monitors.")
                ForEach(AQICategory.all, id: \.name) { c in
                    HStack(spacing: 10) {
                        Circle().fill(Color(red: c.r / 255, green: c.g / 255, blue: c.b / 255)).frame(width: 12, height: 12).accessibilityHidden(true)
                        Text("**\(c.name)** · \(c.max == Int.max ? "\(c.min)+" : "\(c.min)–\(c.max)")")
                    }
                }
            } header: {
                Text("Air-quality discs")
            } footer: {
                Text("The discs show smoke (PM2.5) or ozone, one at a time (switch under Air quality in Map layers). Each monitor is also a dot, coloured by its worst reading; a grey ring is stale or offline. AirNow data are preliminary.")
            }
            Section {
                Text("The colours for whatever is on are in the key on the map (bottom left) and, in full, under each choice in Map layers.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
