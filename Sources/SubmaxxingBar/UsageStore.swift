import AppKit
import Foundation
import LimitsCore
import Observation

@MainActor
@Observable
final class UsageStore {
    struct Entry {
        var snapshot: UsageSnapshot?
        var error: FetchError?
    }

    private(set) var entries: [ProviderID: Entry] = [:]
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    private(set) var diagnosticsMessage: String?
    private(set) var breakdowns: [ProviderID: Breakdown] = [:]
    private(set) var loadingBreakdowns: Set<ProviderID> = []
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored private let providers: [any UsageProvider]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let indexes: [ProviderID: BreakdownIndex] = [
        .claude: BreakdownIndex(provider: .claude),
        .codex: BreakdownIndex(provider: .codex),
        .antigravity: BreakdownIndex(provider: .antigravity),
    ]
    @ObservationIgnored private var backoff: [ProviderID: (until: Date, attempts: Int)] = [:]
    @ObservationIgnored private var lastAttempt: [ProviderID: Date] = [:]
    @ObservationIgnored private var resetRefresh: Task<Void, Never>?
    @ObservationIgnored private var offlineRetry = OfflineRetry()

    init(providers: [any UsageProvider], settings: AppSettings) {
        self.providers = providers
        self.settings = settings
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.refresh(force: true)
                try? await Task.sleep(for: .seconds(self.settings.refreshMinutes * 60))
            }
        }
    }

    func refresh(force: Bool = false, manual: Bool = false, only: Set<ProviderID>? = nil) async {
        guard !isRefreshing else { return }
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < 120 { return }
        isRefreshing = true
        let now = Date()
        let active = providers.filter { provider in
            settings.enabled.contains(provider.id)
                && only?.contains(provider.id) != false
                && (backoff[provider.id]?.until ?? .distantPast) <= now
                && (manual || only != nil || now.timeIntervalSince(lastAttempt[provider.id] ?? .distantPast) >= provider.minimumInterval)
        }
        for provider in active { lastAttempt[provider.id] = now }
        if manual {
            for provider in active { await provider.resetDeniedAccess() }
        }
        let results = await withTaskGroup(of: (ProviderID, Result<UsageSnapshot, FetchError>).self) { group in
            for provider in active {
                group.addTask {
                    do {
                        return (provider.id, .success(try await provider.fetch().snapshot))
                    } catch {
                        return (provider.id, .failure(FetchError.wrap(error)))
                    }
                }
            }
            var collected: [(ProviderID, Result<UsageSnapshot, FetchError>)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        for (id, result) in results {
            var entry = entries[id] ?? Entry()
            switch result {
            case .success(let snapshot):
                entry.snapshot = snapshot
                entry.error = nil
                backoff[id] = nil
            case .failure(.rateLimited(let until)):
                let attempts = (backoff[id]?.attempts ?? 0) + 1
                let wait = min(3600, 300 * pow(2, Double(attempts - 1)))
                let next = max(until ?? .distantPast, Date().addingTimeInterval(wait))
                backoff[id] = (next, attempts)
                entry.error = .rateLimited(until: next)
            case .failure(.notConfigured):
                entry.snapshot = nil
                entry.error = .notConfigured
            case .failure(let error):
                entry.error = error
            }
            entries[id] = entry
        }
        if only == nil { lastRefresh = Date() }
        isRefreshing = false
        scheduleFollowUps(after: results)
    }

    private func scheduleFollowUps(after results: [(ProviderID, Result<UsageSnapshot, FetchError>)]) {
        let offline = Set(results.compactMap { id, result in
            if case .failure(.network) = result { return id }
            return nil
        })
        let retry = offlineRetry.record(refreshed: Set(results.map(\.0)), offline: offline)
        if !retry.isEmpty {
            Task { await refreshLater(at: Date().addingTimeInterval(FollowUp.offlineRetry), only: retry) }
        }

        resetRefresh?.cancel()
        resetRefresh = nil
        let current = Dictionary(uniqueKeysWithValues: settings.enabled.compactMap { id in
            entries[id].flatMap { $0.error == nil ? $0.snapshot : nil }.map { (id, $0) }
        })
        guard let next = FollowUp.afterNextReset(current, now: Date()) else { return }
        resetRefresh = Task { [weak self] in
            await self?.refreshLater(at: next.at, only: next.ids, clearing: true)
        }
    }

    private func refreshLater(at date: Date, only ids: Set<ProviderID>, clearing: Bool = false) async {
        try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
        while isRefreshing, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
        guard !Task.isCancelled else { return }
        if clearing { resetRefresh = nil }
        await refresh(force: true, only: ids)
    }

    func loadBreakdown(_ id: ProviderID) async {
        guard id.hasBreakdown, settings.enabled.contains(id), !loadingBreakdowns.contains(id) else { return }
        if let existing = breakdowns[id], existing.failure == nil, Date().timeIntervalSince(existing.computedAt) < 300 { return }
        loadingBreakdowns.insert(id)
        if let index = indexes[id] {
            breakdowns[id] = await index.compute()
        } else if id == .cursor {
            breakdowns[id] = await CursorBreakdown.load()
        }
        loadingBreakdowns.remove(id)
    }

    func refreshExpandedBreakdowns() {
        for id in settings.expandedBreakdowns {
            Task { await loadBreakdown(id) }
        }
    }

    func copyDiagnostics() async {
        diagnosticsMessage = "Collecting…"
        let report = await Diagnostics.report(providers: providers)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        diagnosticsMessage = "Copied."
    }

    var visible: [ProviderID] {
        ProviderID.allCases.filter { id in
            guard settings.enabled.contains(id), let entry = entries[id] else { return false }
            return entry.snapshot != nil || entry.error != .notConfigured
        }
    }

    var menuBarSegments: [MenuBarImage.Segment] {
        let items: [(id: ProviderID, percent: Double)] = visible.compactMap { id in
            let choice = settings.menuBarChoice(for: id)
            guard choice != AppSettings.off, let snapshot = entries[id]?.snapshot else { return nil }
            if choice != AppSettings.highest, let percent = snapshot.percent(for: choice) {
                return (id, percent)
            }
            return snapshot.peakPercent.map { (id, $0) }
        }
        switch settings.menuBarStyle {
        case .compact:
            guard let peak = items.map(\.percent).max() else { return [] }
            return [MenuBarImage.Segment(label: nil, percent: peak)]
        case .perSub:
            return items.map {
                switch settings.menuBarLabels {
                case .icons: MenuBarImage.Segment(label: nil, percent: $0.percent, icon: $0.id)
                case .short: MenuBarImage.Segment(label: $0.id.shortName, percent: $0.percent)
                case .full: MenuBarImage.Segment(label: $0.id.displayName, percent: $0.percent)
                }
            }
        }
    }

    static func preview(now: Date, settings: AppSettings, codexExpired: Bool = false) -> UsageStore {
        let store = UsageStore(providers: [], settings: settings)
        for snapshot in Demo.snapshots(now: now) {
            store.entries[snapshot.provider] = Entry(snapshot: snapshot)
        }
        store.breakdowns[.claude] = Breakdown(rows: [
            ModelShare(model: "Opus 5.5", recent: 0.72, overall: 0.58),
            ModelShare(model: "Fable 5.2", recent: 0.21, overall: 0.34),
            ModelShare(model: "Haiku 5.5", recent: 0.07, overall: 0.08),
        ], computedAt: now)
        store.breakdowns[.codex] = Breakdown(rows: [ModelShare(model: "gpt-5.6-sol", recent: 1, overall: 1)], computedAt: now)
        store.breakdowns[.cursor] = Breakdown(rows: [
            ModelShare(model: "gpt-6.3-astra-max-fast", recent: 0.52, overall: 0.47),
            ModelShare(model: "gpt-6.3-astra-xhigh", recent: 0.31, overall: 0.36),
            ModelShare(model: "gemini-4-hydrogen-xhigh", recent: 0.14, overall: 0.15),
            ModelShare(model: "Auto", recent: 0.03, overall: 0.02),
        ], computedAt: now)
        store.breakdowns[.antigravity] = Breakdown(rows: [
            ModelShare(model: "Gemini 4 Hydrogen", recent: 0.91, overall: 0.76),
            ModelShare(model: "Gemini 4 Argon", recent: 0.09, overall: 0.24),
        ], computedAt: now)
        settings.expandedBreakdowns = [.claude]
        if codexExpired {
            store.entries[.codex] = Entry(error: .needsSignIn("Sign-in expired. Open Codex in ChatGPT."))
        }
        store.lastRefresh = now.addingTimeInterval(-120)
        return store
    }
}
