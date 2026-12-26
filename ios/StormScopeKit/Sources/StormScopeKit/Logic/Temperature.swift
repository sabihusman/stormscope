import Foundation

// How temperatures are written: one main scale, and the other one smaller beside it when the person wants both.
// Data is stored in °C.

public enum TempScale: String, Codable, Sendable, CaseIterable {
    case fahrenheit, celsius

    public init(_ units: Units) { self = units == .imperial ? .fahrenheit : .celsius }

    public var other: TempScale { self == .fahrenheit ? .celsius : .fahrenheit }
    public var symbol: String { self == .fahrenheit ? "°F" : "°C" }

    /// The temperature as a number on this scale.
    public func value(_ c: Double) -> Double { self == .fahrenheit ? c * 9 / 5 + 32 : c }

    /// Whole degrees; a value that rounds to zero has no minus sign ("0", never "-0").
    func digits(_ c: Double) -> String {
        let s = String(format: "%.0f", value(c))
        return s == "-0" ? "0" : s
    }
}

public struct TempStyle: Equatable, Sendable {
    public var main: TempScale
    /// Show the other scale too.
    public var both: Bool

    public init(_ main: TempScale, both: Bool = false) {
        self.main = main
        self.both = both
    }

    /// "72 °F": the main scale alone, for the large figures (put `second` beside them).
    public func big(_ c: Double?) -> String { c.map { "\(main.digits($0)) \(main.symbol)" } ?? "—" }

    /// "72°": the main scale alone, for compact strips (put `second` under it).
    public func short(_ c: Double?) -> String { c.map { "\(main.digits($0))°" } ?? "—" }

    /// "22 °C": the other scale, or nil when only one is wanted or there is no value. It always carries its letter.
    public func second(_ c: Double?) -> String? {
        guard both, let c else { return nil }
        return "\(main.other.digits(c)) \(main.other.symbol)"
    }

    /// "72 °F", or "72 °F (22 °C)" with both: for sentences and rows.
    public func text(_ c: Double?) -> String { big(c) + bracket(second(c)) }

    /// "72°", or "72° (22 °C)" with both.
    public func shortText(_ c: Double?) -> String { short(c) + bracket(second(c)) }

    /// Two temperatures on the other scale, "22° / 12 °C", or nil when only one scale is wanted or a value is missing.
    public func secondPair(_ a: Double?, _ b: Double?, by separator: String = " / ") -> String? {
        guard both, let a, let b else { return nil }
        let (x, y) = (main.other.digits(a), main.other.digits(b))
        return x == y ? "\(x) \(main.other.symbol)" : "\(x)°\(separator)\(y) \(main.other.symbol)"
    }

    /// "54° to 60°", or "54° to 60° (12° to 16 °C)" with both; one figure when the two ends read the same.
    public func range(_ low: Double, _ high: Double) -> String {
        shortRange(low, high) + bracket(secondPair(low, high, by: " to "))
    }

    /// "54° to 60°": the main scale alone (put `secondPair` under it).
    public func shortRange(_ low: Double, _ high: Double) -> String {
        let (a, b) = (short(low), short(high))
        return a == b ? a : "\(a) to \(b)"
    }

    /// "°F", or "°F and °C".
    public var name: String { both ? "\(main.symbol) and \(main.other.symbol)" : main.symbol }

    private func bracket(_ s: String?) -> String { s.map { " (\($0))" } ?? "" }
}
