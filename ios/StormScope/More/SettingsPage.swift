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
            MyDaySection()
            Section("Units") {
                Picker("Units", selection: $app.units) {
                    Text("Imperial · mi in").tag(Units.imperial)
                    Text("Metric · km mm").tag(Units.metric)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section {
                Picker("Main temperature", selection: $app.temps.main) {
                    Text("°F").tag(TempScale.fahrenheit)
                    Text("°C").tag(TempScale.celsius)
                }
                Toggle("Show both °F and °C", isOn: $app.temps.both)
            } header: {
                Text("Temperature")
            } footer: {
                Text(app.temps.both
                     ? "\(app.temps.main.symbol) comes first and \(app.temps.main.other.symbol) is shown smaller beside it, for example \(app.temps.text(20))."
                     : "Temperatures are shown in \(app.temps.main.symbol) only.")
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
            AlertNotificationsSection()
            Section {
                if let p = app.place {
                    LabeledContent("Current place", value: p.name)
                }
                Toggle("Remember this place on this device", isOn: $app.rememberPlace)
            } header: {
                Text("Location & privacy")
            } footer: {
                Text(app.rememberPlace
                     ? "The place is kept on this phone so the app opens on it. Your position goes only to the weather services, to fetch the data for that spot; with an air-quality layer on, StormScope's own service is asked for the monitors around it. No name or account goes with any of these requests."
                     : "Off: the place is forgotten when the app is closed. Your position goes only to the weather services, to fetch the data for that spot.")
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

/// Settings › My day: the calendar, and notifications about plans.
struct MyDaySection: View {
    @Environment(AppModel.self) private var app
    @State private var calendar = false

    var body: some View {
        Section {
            Button { calendar = true } label: {
                LabeledContent {
                    Text(app.day.calendar.access == .on ? "On" : "Off")
                } label: {
                    Text("Use my calendar").foregroundStyle(.primary)
                }
            }
            Toggle("Notify me when the weather gets in the way of a plan", isOn: Binding(get: { app.notifyPlans }, set: { on in Task { await app.setNotifyPlans(on) } }))
                .disabled(app.notificationStatus == .denied)
        } header: {
            Text("My day")
        } footer: {
            Text("""
            Plans in the next 18 hours, checked on this phone between 7 AM and 9 PM when iOS lets StormScope run in the background, so a notification can come late or not at all. \
            Plans and event titles stay on this phone. The weather and routing services get positions, and an event's address is looked up with Apple.
            """)
        }
        .sheet(isPresented: $calendar) { CalendarSheet().followsEclipse() }
    }
}

/// Settings › Alert notifications: warnings for the place, checked on this phone (there is no push server), with
/// what that means for timing said plainly.
struct AlertNotificationsSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var app = app
        Section {
            Toggle(isOn: Binding(get: { app.notifyAlerts }, set: { on in Task { await app.setNotifyAlerts(on) } })) {
                Text("Notify me of warnings\(app.place.map { " for \($0.name.components(separatedBy: ",")[0])" } ?? "")")
            }
            .disabled(app.place == nil || app.notificationStatus == .denied)
            if app.notifyAlerts {
                Toggle("Also watches and flood and winter storm warnings", isOn: $app.notifyMore)
            }
            if app.notificationStatus == .denied {
                Button("Allow notifications in Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
        } header: {
            Text("Alert notifications")
        } footer: {
            Text("""
            Always: \(AlertNotifier.warnings.joined(separator: ", ")). \
            StormScope checks the National Weather Service on this phone when iOS lets it run in the background (often every 15 minutes to a few hours, never while Background App Refresh is off) and whenever its widget refreshes, so a notification can come late or not at all. It does not replace your phone's Emergency Alerts or a weather radio. Nothing is sent to a server.
            """)
        }
        .task { await app.refreshNotificationStatus() }
    }
}
