import SwiftUI
import StormScopeKit

/// Settings, sources and freshness, and "Forget my location" (port of the More screen's settings slice).
struct MoreScreen: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            List {
                Section {
                    PlaceRow()
                }
                Section("Units") {
                    Picker("Units", selection: $model.units) {
                        Text("US (°F, mph, in)").tag(Units.imperial)
                        Text("Metric (°C, km/h, mm)").tag(Units.metric)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section {
                    source("Forecast", model.conditions, OpenMeteo.source, OpenMeteo.sourceURL)
                    source("Alerts", model.alerts, NWS.source, NWS.sourceURL)
                    source("Station observation", model.station, NWS.source, NWS.sourceURL, note: model.stationNote)
                } header: {
                    Text("Sources and freshness")
                } footer: {
                    Text("Every value in StormScope is real and comes from a public, keyless service. Nothing is mock or demo data.")
                }
                Section {
                    Button("Forget my location and recent places", role: .destructive) { confirmForget = true }
                } footer: {
                    Text("Your units stay. Your location is kept only on this device.")
                }
                Section("About") {
                    Link("StormScope on the web", destination: URL(string: "https://stormscope-two.vercel.app")!)
                    Link("Source code", destination: URL(string: "https://github.com/sabihusman/stormscope")!)
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                }
            }
            .navigationTitle("More")
            .confirmationDialog("Forget your location and recent places?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { model.forgetPlaces() }
            }
        }
    }

    private func freshnessText<T>(_ r: Resource<T>) -> String {
        if r.data != nil { return TimeText.ago(r.freshness?.fetchedAt, now: model.now) }
        return r.state == .loading ? "loading…" : "—"
    }

    private func source<T>(_ name: String, _ r: Resource<T>, _ provider: String, _ url: URL, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name)
                Spacer()
                Text(freshnessText(r)).foregroundStyle(.secondary)
            }
            Link(provider, destination: url).font(.caption)
            if let e = r.error { Text("Last refresh failed: \(e)").font(.caption).foregroundStyle(.red) }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
