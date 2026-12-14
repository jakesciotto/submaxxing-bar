import Foundation
import Testing
@testable import LimitsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func meter(_ used: Double, resetsIn: TimeInterval, window: TimeInterval? = Windows.session, kind: Meter.Kind = .quota) -> Meter {
    Meter(label: "Session", usedPercent: used, resetsAt: now.addingTimeInterval(resetsIn), kind: kind, window: window)
}

@Test func paceShowsWhenTheAverageRateHitsTheLimitBeforeTheReset() throws {
    let out = try #require(meter(74, resetsIn: 134 * 60).runsOut(now: now))
    #expect(abs(out.timeIntervalSince(now) - 26.0 / 74 * 166 * 60) < 1)
    #expect(meter(41, resetsIn: 134 * 60).runsOut(now: now) == nil)
}

@Test func paceStaysSilentEarlyInTheWindowAndForSpendFullOrWindowlessMeters() {
    #expect(meter(20, resetsIn: Windows.session - 20 * 60).runsOut(now: now) == nil)
    #expect(meter(74, resetsIn: 134 * 60, kind: .spend).runsOut(now: now) == nil)
    #expect(meter(100, resetsIn: 134 * 60).runsOut(now: now) == nil)
    #expect(meter(74, resetsIn: 134 * 60, window: nil).runsOut(now: now) == nil)
}
