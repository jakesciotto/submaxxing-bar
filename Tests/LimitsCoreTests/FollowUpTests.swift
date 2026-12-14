import Foundation
import Testing
@testable import LimitsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func snapshot(_ provider: ProviderID, fetched: TimeInterval = -60, resets: [TimeInterval]) -> UsageSnapshot {
    UsageSnapshot(
        provider: provider,
        plan: nil,
        meters: resets.enumerated().map { Meter(label: "m\($0.offset)", usedPercent: 50, resetsAt: now.addingTimeInterval($0.element)) },
        fetchedAt: now.addingTimeInterval(fetched)
    )
}

@Test func followUpRefreshesTheSubsThatResetTogetherShortlyAfterTheFirstReset() throws {
    let next = try #require(FollowUp.afterNextReset([
        .claude: snapshot(.claude, resets: [7 * 86_400, 120]),
        .codex: snapshot(.codex, resets: [170]),
        .cursor: snapshot(.cursor, resets: [86_400]),
    ], now: now))
    #expect(next.at == now.addingTimeInterval(135))
    #expect(next.ids == [.claude, .codex])
}

@Test func followUpWaitsHalfAMinuteAfterEachFetchCatchesAMissedResetAndIgnoresOneBeforeTheFetch() throws {
    let soon = try #require(FollowUp.afterNextReset([.claude: snapshot(.claude, fetched: 0, resets: [5])], now: now))
    #expect(soon.at == now.addingTimeInterval(FollowUp.shortestWait))
    let missed = try #require(FollowUp.afterNextReset([.claude: snapshot(.claude, fetched: -600, resets: [-300])], now: now))
    #expect(missed.at == now)
    #expect(FollowUp.afterNextReset([.claude: snapshot(.claude, fetched: -60, resets: [-300])], now: now) == nil)
}

@Test func offlineRetryTriesEachSubOnceUntilARefreshSucceeds() {
    var retry = OfflineRetry()
    #expect(retry.record(refreshed: [.claude, .codex], offline: [.claude, .codex]) == [.claude, .codex])
    #expect(retry.record(refreshed: [.claude, .codex], offline: [.claude]) == [])
    #expect(retry.record(refreshed: [.claude, .codex], offline: [.claude, .codex]) == [.codex])
    #expect(retry.record(refreshed: [.codex], offline: []) == [])
    #expect(retry.record(refreshed: [.claude], offline: [.claude]) == [])
}
