import SwiftUI
import StormScopeKit

/// One place picker behind every "Change" and the first run: use my location · search (with recents).
/// After a denial, Search becomes the primary action. Every path ends with a place.
struct PlacePicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [GeoResult] = []
    @State private var searching = false
    @State private var searchError: String?
    @State private var locError: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                if !model.location.isDenied {
                    Section {
                        Button {
                            Task { await locate() }
                        } label: {
                            HStack {
                                Label("Use my location", systemImage: "location.fill")
                                Spacer()
                                if model.location.locating { ProgressView() }
                            }
                        }
                        .disabled(model.location.locating)
                    } footer: {
                        if let locError { Text(locError).foregroundStyle(.red) }
                    }
                } else {
                    Section {
                        Text("Location access is off, so search for a place. You can turn it on in Settings › StormScope › Location.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button { model.startMapPick() } label: {
                        Label("Pick a point on the map", systemImage: "map")
                    }
                }

                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    if !model.savedPlaces.isEmpty {
                        Section("Saved") {
                            ForEach(model.savedPlaces, id: \.name) { p in
                                Button { model.setPlace(p) } label: { row(p.name, nil) }
                                    .swipeActions { Button("Remove", role: .destructive) { model.toggleSaved(p) } }
                            }
                        }
                    }
                    if !model.recentPlaces.isEmpty {
                        Section("Recent") {
                            ForEach(model.recentPlaces, id: \.name) { p in
                                Button { model.setPlace(p) } label: { row(p.name, nil) }
                            }
                        }
                    }
                } else {
                    Section {
                        if searching && results.isEmpty {
                            HStack { ProgressView(); Text("Searching…").foregroundStyle(.secondary) }
                        } else if let searchError {
                            Text("Search unavailable — \(searchError)").foregroundStyle(.secondary)
                        } else if results.isEmpty {
                            Text("No towns or cities match “\(query)”").foregroundStyle(.secondary)
                        }
                        ForEach(results) { r in
                            Button {
                                model.setPlace(Place(name: "\(r.name), \(r.detail.components(separatedBy: ", ").first ?? "")", lngLat: r.lngLat, source: .search))
                            } label: { row(r.name, r.detail) }
                        }
                    } footer: {
                        Text("Search by Photon (komoot) and Nominatim, © OpenStreetMap contributors")
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search a town, city or ZIP")
            .searchFocused($searchFocused)
            .task(id: query) { await search() }
            .navigationTitle("Choose a place")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.place != nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
            .onAppear { if model.location.isDenied { searchFocused = true } }
        }
    }

    private func row(_ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(.primary)
            if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func locate() async {
        locError = nil
        do {
            try await model.useMyLocation()
        } catch {
            locError = error.localizedDescription
            if model.location.isDenied { searchFocused = true }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            results = []
            return
        }
        // Counts as searching from the first keystroke, so the debounce never reads as "no match".
        searching = true
        searchError = nil
        // Debounce typing.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        defer { searching = false }
        do {
            let r = try await Geocode.search(q)
            if !Task.isCancelled { results = r }
        } catch {
            if !Task.isCancelled { searchError = describeError(error) }
        }
    }
}
