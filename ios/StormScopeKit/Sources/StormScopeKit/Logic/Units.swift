import Foundation

// Port of src/lib/units.ts. Data is stored in source units (mm, m/s, hPa, °C, m); these format for display.

public enum Units: String, Codable, Sendable, CaseIterable {
    case metric, imperial

    /// First run: the device's region decides — US → imperial, everywhere else → metric.
    public static func deviceDefault(locale: Locale = .current) -> Units {
        locale.region?.identifier == "US" ? .imperial : .metric
    }

    /// Fixed digits; a value that rounds to zero has no minus sign ("0°", never "-0°").
    private func f(_ v: Double, _ digits: Int) -> String {
        let s = String(format: "%.\(digits)f", v)
        return s.hasPrefix("-") && (Double(s) ?? 1) == 0 ? String(s.dropFirst()) : s
    }

    public func temp(_ c: Double?, digits: Int = 0) -> String {
        guard let c else { return "—" }
        return self == .imperial ? "\(f(c * 9 / 5 + 32, digits)) °F" : "\(f(c, digits)) °C"
    }

    /// The number alone with a degree sign, for compact strips ("72°").
    public func tempShort(_ c: Double?) -> String {
        guard let c else { return "—" }
        return "\(f(self == .imperial ? c * 9 / 5 + 32 : c, 0))°"
    }

    /// The temperature as a number in these units, for charts.
    public func tempValue(_ c: Double) -> Double { self == .imperial ? c * 9 / 5 + 32 : c }

    public func speed(_ ms: Double?) -> String {
        guard let ms else { return "—" }
        return self == .imperial ? "\(f(ms * 2.23694, 0)) mph" : "\(f(ms * 3.6, 0)) km/h"
    }

    public func pressure(_ hpa: Double?) -> String {
        guard let hpa else { return "—" }
        return self == .imperial ? "\(f(hpa * 0.02953, 2)) inHg" : "\(f(hpa, 1)) hPa"
    }

    public func precip(_ mm: Double?, digits: Int? = nil) -> String {
        guard let mm else { return "—" }
        return self == .imperial ? "\(f(mm / 25.4, digits ?? 2)) in" : "\(f(mm, digits ?? 1)) mm"
    }

    /// Snowfall depth: Open-Meteo gives centimetres of snow.
    public func snow(_ cm: Double?) -> String {
        guard let cm else { return "—" }
        return self == .imperial ? "\(f(cm / 2.54, 1)) in" : "\(f(cm, 1)) cm"
    }

    public func distance(_ m: Double?) -> String {
        guard let m, m.isFinite else { return "—" }
        if self == .imperial {
            let ft = m * 3.28084
            if ft < 1000 { return "\(Int(ft.rounded())) ft" }
            let mi = m / 1609.344
            return "\(f(mi, mi < 10 ? 1 : 0)) mi"
        }
        if m < 1000 { return "\(Int(m.rounded())) m" }
        return "\(f(m / 1000, m < 10_000 ? 1 : 0)) km"
    }

    public func height(_ m: Double?, digits: Int = 0) -> String {
        guard let m else { return "—" }
        return self == .imperial ? "\(f(m * 3.28084, digits)) ft" : "\(f(m, digits)) m"
    }
}
