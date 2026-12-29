import StormScopeKit
import SwiftUI

/// More › About / Credits (port of AboutPanel and Credits): what StormScope is and every source it draws on, with the
/// credit each asks for.
struct AboutPage: View {
    static let credits: [(what: String, who: String, url: String, note: String?)] = [
        ("Map tiles", "OpenFreeMap", "https://openfreemap.org/", "© OpenMapTiles © OpenStreetMap contributors"),
        ("Terrain", "Terrain Tiles (AWS Open Data)", "https://registry.opendata.aws/terrain-tiles/", nil),
        ("Radar", "RainViewer", "https://www.rainviewer.com/", nil),
        ("Satellite", "NASA GIBS / NOAA GOES", "https://earthdata.nasa.gov/gibs", nil),
        ("Forecasts and conditions", "Open-Meteo", "https://open-meteo.com/", "CC BY 4.0"),
        ("Alerts and station observations", "NOAA National Weather Service", "https://www.weather.gov/", nil),
        ("River gauges and forecasts", "USGS Water Data · NOAA National Water Prediction Service", "https://water.noaa.gov/", nil),
        ("Drainage", "USGS National Hydrography Dataset", "https://www.usgs.gov/national-hydrography", nil),
        ("Air quality", "EPA AirNow and the reporting air quality agencies", "https://www.airnow.gov/", "preliminary data, not fully verified"),
        ("Road weather", "State DOT RWIS via the Iowa Environmental Mesonet", "https://mesonet.agron.iastate.edu/", nil),
        ("Severe weather outlooks and watches", "NOAA Storm Prediction Center · Iowa Environmental Mesonet", "https://www.spc.noaa.gov/", nil),
        ("Routing", "Valhalla (FOSSGIS) · OSRM", "https://www.openstreetmap.org/copyright", "routing data © OpenStreetMap contributors"),
        ("Place search", "Photon (komoot)", "https://photon.komoot.io/", "© OpenStreetMap contributors"),
        ("Postcodes and place names", "Nominatim", "https://nominatim.org/", "© OpenStreetMap contributors"),
        ("Addresses and places for My day", "Apple Maps", "https://www.apple.com/maps/", nil),
        ("Map rendering", "MapLibre Native", "https://maplibre.org/", nil),
    ]

    var body: some View {
        List {
            Section {
                Text("StormScope shows measured and forecast weather, water and air data from the public services below. Every value is real, from a public, keyless service, with the time it was fetched; nothing is mock or demo data. Map data © OpenStreetMap contributors.")
            }
            Section("Credits") {
                ForEach(Self.credits, id: \.what) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.what).font(.caption).foregroundStyle(.secondary)
                        Link(c.who, destination: URL(string: c.url)!)
                        if let n = c.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Section {
                Link("StormScope on the web", destination: URL(string: "https://stormscope-two.vercel.app")!)
                Link("Source code", destination: URL(string: "https://github.com/sabihusman/stormscope")!)
                LabeledContent("Version", value: Self.version)
            }
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "—"
        let b = info?["CFBundleVersion"] as? String
        return b.map { "\(v) (\($0))" } ?? v
    }
}
