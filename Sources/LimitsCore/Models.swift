import Foundation

public enum ProviderID: String, CaseIterable, Sendable, Codable, Identifiable {
    case claude, codex, cursor, antigravity, openrouter

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .antigravity: "Antigravity"
        case .openrouter: "OpenRouter"
        }
    }
}

public struct Meter: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        case quota, spend
    }

    public var id: String { label }
    public let label: String
    public let usedPercent: Double
    public let resetsAt: Date?
    public let detail: String?
    public let kind: Kind
    public let group: String?
    /// The length of the window that ends at `resetsAt`, in seconds.
    public let window: TimeInterval?

    public init(label: String, usedPercent: Double, resetsAt: Date? = nil, detail: String? = nil, kind: Kind = .quota, group: String? = nil, window: TimeInterval? = nil) {
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.detail = detail
        self.kind = kind
        self.group = group
        self.window = window
    }

    public static let paceStartsAt = 0.1

    /// When a quota meter hits 100% if use keeps the average rate it has had since the window opened.
    /// Nil if that time falls after the reset, or if less than a tenth of the window has passed.
    public func runsOut(now: Date) -> Date? {
        guard kind == .quota, let window, window > 0, let resetsAt, usedPercent > 0, usedPercent < 100 else { return nil }
        let left = resetsAt.timeIntervalSince(now)
        let elapsed = window - left
        guard left > 0, elapsed >= window * Self.paceStartsAt else { return nil }
        let out = now.addingTimeInterval((100 - usedPercent) * elapsed / usedPercent)
        return out < resetsAt ? out : nil
    }
}

public enum Windows {
    public static let session: TimeInterval = 5 * 3600
    public static let day: TimeInterval = 86_400
    public static let week: TimeInterval = 7 * 86_400
}

public struct UsageSnapshot: Sendable, Equatable, Codable {
    public let provider: ProviderID
    public let plan: String?
    public let meters: [Meter]
    public let fetchedAt: Date

    public init(provider: ProviderID, plan: String?, meters: [Meter], fetchedAt: Date) {
        self.provider = provider
        self.plan = plan
        self.meters = meters
        self.fetchedAt = fetchedAt
    }

    public var peakPercent: Double? { meters.filter { $0.kind == .quota }.map(\.usedPercent).max() }

    /// The first reset after this snapshot's fetch. From that time on, the meters are out of date.
    public var nextReset: Date? { meters.compactMap(\.resetsAt).filter { $0 > fetchedAt }.min() }

    public var groups: [String] {
        meters.filter { $0.kind == .quota }.compactMap(\.group).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    public func percent(for choice: String) -> Double? {
        meters.filter { $0.kind == .quota && ($0.label == choice || $0.group == choice) }.map(\.usedPercent).max()
    }
}

public struct FetchResult: Sendable {
    public let raw: Data
    public let snapshot: UsageSnapshot
    public let context: [String: String]

    public init(raw: Data, snapshot: UsageSnapshot, context: [String: String] = [:]) {
        self.raw = raw
        self.snapshot = snapshot
        self.context = context
    }

    static func parse(_ data: Data, context: [String: String] = [:], _ parser: (Data) throws -> UsageSnapshot) throws -> FetchResult {
        do {
            return FetchResult(raw: data, snapshot: try parser(data), context: context)
        } catch {
            throw ParseFailure(error: FetchError.wrap(error), raw: data)
        }
    }
}

public struct ParseFailure: Error, Sendable {
    public let error: FetchError
    public let raw: Data
}

public enum FetchError: Error, Equatable, Sendable {
    case notConfigured
    case needsSignIn(String)
    case unsupported(String)
    case http(Int)
    case rateLimited(until: Date?)
    case badResponse(String)
    case network(String)

    public var message: String {
        switch self {
        case .notConfigured: "Not found"
        case .needsSignIn(let hint): hint
        case .unsupported(let text): text
        case .http(let code): "HTTP \(code)"
        case .rateLimited(let until):
            until.map { "Rate limited. Next try \($0.formatted(date: .omitted, time: .shortened))." } ?? "Rate limited."
        case .badResponse(let text): text
        case .network(let text): text
        }
    }

    public static func wrap(_ error: Error) -> FetchError {
        if let error = error as? FetchError { return error }
        if let failure = error as? ParseFailure { return failure.error }
        if let error = error as? URLError { return .network(error.localizedDescription) }
        return .badResponse(error.localizedDescription)
    }
}

public protocol UsageProvider: Sendable {
    var id: ProviderID { get }
    var minimumInterval: TimeInterval { get }
    func fetch() async throws -> FetchResult
    func resetDeniedAccess() async
}

extension UsageProvider {
    public var minimumInterval: TimeInterval { 0 }
    public func resetDeniedAccess() async {}
}

public enum Providers {
    public static let all: [any UsageProvider] = [ClaudeProvider(), CodexProvider(), CursorProvider(), AntigravityProvider(), OpenRouterProvider()]
}
