import Foundation

public enum FollowUp {
    public static let afterReset: TimeInterval = 15
    public static let shortestWait: TimeInterval = 30
    public static let sameReset: TimeInterval = 60
    public static let offlineRetry: TimeInterval = 30

    /// When to refresh after the next reset, and the subs to refresh then. A sub waits at least `shortestWait` after its own fetch.
    /// Subs that are due within a minute of the first one share its refresh.
    public static func afterNextReset(_ snapshots: [ProviderID: UsageSnapshot], now: Date) -> (at: Date, ids: Set<ProviderID>)? {
        let due = snapshots.compactMap { id, snapshot in
            snapshot.nextReset.map { (id: id, at: max($0.addingTimeInterval(afterReset), snapshot.fetchedAt.addingTimeInterval(shortestWait))) }
        }
        guard let first = due.map(\.at).min() else { return nil }
        let ids = Set(due.filter { $0.at <= first.addingTimeInterval(sameReset) }.map(\.id))
        return (max(first, now), ids)
    }
}

/// A sub that fails with a network error gets one quick retry. It gets another only after a refresh that does not fail that way.
public struct OfflineRetry: Sendable {
    private var retried: Set<ProviderID> = []

    public init() {}

    public mutating func record(refreshed: Set<ProviderID>, offline: Set<ProviderID>) -> Set<ProviderID> {
        retried.subtract(refreshed.subtracting(offline))
        let due = offline.subtracting(retried)
        retried.formUnion(offline)
        return due
    }
}
