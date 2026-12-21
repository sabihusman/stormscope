import Foundation
import Testing
@testable import StormScopeKit

/// The day card's one-line story comes only from the day's hours.
struct DaySummaryTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// 24 hours; `wet` maps an hour index to (chance, code).
    func day(_ wet: [Int: (Double, Int)] = [:], tempC: Double = 10, count: Int = 24, dryChance: Double = 0) -> [HourPoint] {
        (0..<count).map { i in
            let w = wet[i]
            return HourPoint(time: start.addingTimeInterval(Double(i) * 3600), tempC: tempC, apparentC: nil, code: w?.1 ?? 3,
                             precipMm: w == nil ? 0 : 0.5, precipProb: w?.0 ?? dryChance, windMs: nil, gustMs: nil,
                             windDirDeg: nil, cloudPct: nil, isDay: true)
        }
    }

    func say(_ hours: [HourPoint], today: Bool = false) -> String? {
        DaySummary.sentence(hours: hours, isToday: today) { d in "h\(Int(d.timeIntervalSince(start) / 3600))" }
    }

    @Test func dryDays() {
        #expect(say(day()) == "Dry all day.")
        #expect(say(day(), today: true) == "Dry for the rest of the day.")
        var h = day(dryChance: 10)
        h[20].precipProb = 40
        #expect(say(h) == "Mostly dry all day; the best chance is 40 % around h20.")
    }

    @Test func wetLateTurningToSnow() {
        // Like Des Moines on Dec 22: dry until 10 PM, rain, then snow.
        #expect(say(day([22: (93, 61), 23: (94, 75)])) == "Dry until about h22, then rain turning to snow.")
    }

    @Test func wetEarlyThenDry() {
        #expect(say(day([0: (80, 63), 1: (80, 63), 2: (60, 61)])) == "Rain until about h3, then dry.")
    }

    @Test func wetInTheMiddle() {
        #expect(say(day([14: (70, 95), 15: (80, 95)])) == "Thunderstorms from about h14 until about h16.")
    }

    @Test func wetAllDay() {
        let all = Dictionary(uniqueKeysWithValues: (0..<24).map { ($0, (90.0, 73)) })
        #expect(say(day(all)) == "Snow most of the day.")
        var some = all
        for i in 3...12 { some[i] = nil }
        #expect(say(day(some)) == "Snow on and off all day.")
    }

    @Test func noWetCodeFallsBackOnTemperature() {
        #expect(say(day([23: (60, 3)], tempC: -3)) == "Dry until about h23, then snow.")
    }

    @Test func phrases() {
        #expect(DaySummary.phrase(["rain", "rain"]) == "rain")
        #expect(DaySummary.phrase(["rain", "snow", "rain"]) == "rain and snow")
    }
}
