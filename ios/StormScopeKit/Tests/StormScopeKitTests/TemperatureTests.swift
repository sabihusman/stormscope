import Foundation
@testable import StormScopeKit
import Testing

/// The main temperature, and the other scale beside it when both are wanted.
struct TemperatureTests {
    let one = TempStyle(.fahrenheit)
    let two = TempStyle(.fahrenheit, both: true)
    let metric = TempStyle(.celsius, both: true)

    @Test func oneScaleReadsAsBefore() {
        #expect(one.big(20) == "68 °F" && one.text(20) == "68 °F" && one.short(20) == "68°" && one.shortText(20) == "68°")
        #expect(one.second(20) == nil && one.secondPair(20, 10) == nil && one.range(10, 20) == "50° to 68°")
        #expect(one.name == "°F")
    }

    @Test func bothPutTheMainOneFirst() {
        #expect(two.text(20) == "68 °F (20 °C)" && metric.text(20) == "20 °C (68 °F)")
        #expect(two.big(20) == "68 °F" && two.second(20) == "20 °C" && two.shortText(20) == "68° (20 °C)")
        #expect(metric.big(20) == "20 °C" && metric.second(20) == "68 °F")
        #expect(two.secondPair(20, 10) == "20° / 10 °C")
        #expect(two.range(10, 20) == "50° to 68° (10° to 20 °C)")
        #expect(two.name == "°F and °C" && metric.name == "°C and °F")
    }

    /// The scales round on their own: two Fahrenheit figures can be one Celsius figure.
    @Test func rangesRoundEachScaleAlone() {
        #expect(two.range(20, 20.4) == "68° to 69° (20 °C)")
        #expect(two.range(20, 20) == "68° (20 °C)")
        #expect(two.shortRange(10, 20) == "50° to 68°" && two.shortRange(20, 20) == "68°")
    }

    /// No value is one dash, never a dash with a second reading beside it.
    @Test func missingValues() {
        #expect(two.text(nil) == "—" && two.short(nil) == "—" && two.second(nil) == nil && two.secondPair(20, nil) == nil)
    }

    @Test func theScaleFollowsTheUnitsUntilChosen() throws {
        let name = "temps-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let s = SharedStore(group: name)
        s.units = .metric
        #expect(s.temps == TempStyle(.celsius))
        s.units = .imperial
        #expect(s.temps == TempStyle(.fahrenheit))
        s.temps = TempStyle(.celsius, both: true)
        #expect(s.temps == TempStyle(.celsius, both: true) && s.units == .imperial)
    }
}
