import StormScopeKit
import SwiftUI

/// More › Saved places (port of SavedPlacesPanel): keep the current place, share a link to it, switch to a kept one
/// or remove it. Up to eight, on this device only.
struct SavedPlacesPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            if let current = app.place {
                Section {
                    let kept = app.isSaved(current)
                    Button {
                        app.toggleSaved(current)
                    } label: {
                        Label(kept ? "Saved: \(Self.short(current.name))" : "Save \(Self.short(current.name))", systemImage: kept ? "star.fill" : "star")
                    }
                    .disabled(!kept && app.savedPlaces.count >= AppModel.maxSaved)
                    ShareLink(item: Self.link(current), subject: Text("StormScope · \(Self.short(current.name))")) {
                        Label("Share a link to \(Self.short(current.name))", systemImage: "square.and.arrow.up")
                    }
                } header: {
                    Text("Showing now")
                } footer: {
                    if !kept(current) && app.savedPlaces.count >= AppModel.maxSaved {
                        Text("Eight places are saved; remove one to save another.")
                    }
                }
            }
            Section {
                if app.savedPlaces.isEmpty {
                    Text("No saved places yet. Save the place you are looking at and switch back to it in one tap from here or the place picker.")
                        .foregroundStyle(.secondary)
                }
                ForEach(app.savedPlaces, id: \.name) { p in
                    Button {
                        app.setPlace(p)
                        app.tab = .now
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).foregroundStyle(.primary)
                            Text(p.name == app.place?.name ? "Showing now" : "Switch to this place").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tint(.primary)
                    .swipeActions {
                        Button("Remove", role: .destructive) { app.toggleSaved(p) }
                        ShareLink(item: Self.link(p)) { Label("Share", systemImage: "square.and.arrow.up") }.tint(.blue)
                    }
                    .contextMenu {
                        ShareLink(item: Self.link(p)) { Label("Share a link", systemImage: "square.and.arrow.up") }
                        Button("Remove from saved places", systemImage: "trash", role: .destructive) { app.toggleSaved(p) }
                    }
                }
            } header: {
                Text("Saved")
            } footer: {
                Text("Saved places stay on this device. A shared link opens StormScope on the web at that place: it carries the place's name and its position to about 100 m, nothing else.")
            }
        }
    }

    private func kept(_ p: Place) -> Bool { app.isSaved(p) }

    static func short(_ name: String) -> String { name.components(separatedBy: ",")[0].trimmingCharacters(in: .whitespaces) }

    /// The web app's place link (port of placeLink in src/lib/placeLink.ts): position rounded to about 100 m.
    static func link(_ p: Place) -> URL {
        var c = URLComponents(string: "https://stormscope-two.vercel.app/")!
        c.queryItems = [
            URLQueryItem(name: "place", value: String(format: "%.3f,%.3f", p.lngLat.lat, p.lngLat.lng)),
            URLQueryItem(name: "name", value: short(p.name)),
        ]
        return c.url!
    }
}
