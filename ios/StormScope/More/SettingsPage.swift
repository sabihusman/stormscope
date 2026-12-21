import StormScopeKit
import SwiftUI

/// More › Settings (port of SettingsPanel): units, appearance, motion, and location & privacy. The data sources have
/// their own page.
struct SettingsPage: View {
    @Environment(AppModel.self) private var app
    @Environment(Eclipse.self) private var eclipse
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The light/dark choice the eclipse switch stores: one source of truth, so the switch and this row always agree.
    @AppStorage(EclipseChoice.key) private var storedTheme = ""
    var openSources: () -> Void

    var body: some View {
        @Bindable var app = app
        List {
            Section("Units") {
                Picker("Units", selection: $app.units) {
                    Text("Imperial · °F mi in").tag(Units.imperial)
                    Text("Metric · °C km mm").tag(Units.metric)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section {
                Picker("Appearance", selection: Binding(get: { storedTheme }, set: setTheme)) {
                    Text("Match the phone").tag("")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
            } header: {
                Text("Appearance")
            } footer: {
                Text("The same choice as the sun-and-moon switch at the top right. \(reduceMotion ? "Motion: reduced (from your phone's setting) — animations are simplified." : "Motion: full — turn on Reduce Motion in the phone's Accessibility settings to simplify animations.")")
            }
            Section {
                if let p = app.place {
                    LabeledContent("Current place", value: p.name)
                }
                Toggle("Remember this place on this device", isOn: $app.rememberPlace)
            } header: {
                Text("Location & privacy")
            } footer: {
                Text(app.rememberPlace
                     ? "The place is kept on this phone so the app opens on it. Location access itself is never stored, and nothing is sent to a StormScope server."
                     : "Off: the place is forgotten when the app is closed. Location access itself is never stored.")
            }
            if !app.recentPlaces.isEmpty {
                Section("Recent places") {
                    ForEach(app.recentPlaces, id: \.name) { r in
                        Text(r.name)
                            .swipeActions { Button("Remove", role: .destructive) { app.removeRecent(r.name) } }
                            .accessibilityAction(named: "Remove from recent places") { app.removeRecent(r.name) }
                    }
                    Button("Clear all recent places", role: .destructive) { app.clearRecents() }
                }
            }
            Section {
                Button(action: openSources) {
                    Label("Data sources & freshness", systemImage: "info.circle")
                }
            }
        }
    }

    private func setTheme(_ v: String) {
        switch v {
        case "light", "dark":
            eclipse.choose(dark: v == "dark", reduceMotion: reduceMotion)
        default:
            storedTheme = ""
            eclipse.follow(dark: RootView.systemScheme == .dark)
        }
    }
}
