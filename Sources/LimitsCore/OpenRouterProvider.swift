import Foundation

public struct OpenRouterProvider: UsageProvider {
    public let id = ProviderID.openrouter
    public init() {}

    public func fetch() async throws -> FetchResult {
        guard let key = OpenRouterKey.load() else { throw FetchError.notConfigured }
        let headers = ["Authorization": "Bearer \(key)"]
        let keyData = try await HTTP.get(
            URL(string: "https://openrouter.ai/api/v1/key")!,
            headers: headers,
            rejected: { .needsSignIn("Key rejected (\($0)). Check it in Settings.") }
        )
        // Account credits need a management key on some accounts; a plain key just skips the meter.
        let creditsData = try? await HTTP.get(
            URL(string: "https://openrouter.ai/api/v1/credits")!,
            headers: headers,
            rejected: { .http($0) }
        )
        var combined: [String: Any] = ["key": (try? JSONSerialization.jsonObject(with: keyData)) ?? NSNull()]
        combined["credits"] = creditsData.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull()
        let raw = (try? JSONSerialization.data(withJSONObject: combined)) ?? keyData
        return try FetchResult.parse(raw) { try OpenRouterParser.parse($0, now: Date()) }
    }
}

/// The API key lives in a file only the user can read, like ~/.codex/auth.json.
/// OPENROUTER_API_KEY overrides it, which helps `--dump` from a shell.
public enum OpenRouterKey {
    public static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Submaxxing Bar/openrouter-key")
    }

    public static func load() -> String? {
        if let env = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"], !env.isEmpty { return env }
        guard let data = try? Data(contentsOf: file) else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    public static var isSaved: Bool { FileManager.default.fileExists(atPath: file.path) }

    public static func save(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return remove() }
        let manager = FileManager.default
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: file.path) {
            manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try Data(trimmed.utf8).write(to: file)
    }

    public static func remove() {
        try? FileManager.default.removeItem(at: file)
    }

    /// "sk-or-v1-…a1b2", enough to tell keys apart without showing one.
    public static func hint(_ key: String) -> String {
        key.count > 12 ? "\(key.prefix(9))…\(key.suffix(4))" : "…"
    }
}

public enum OpenRouterParser {
    public static func parse(_ data: Data, now: Date) throws -> UsageSnapshot {
        let root = try JSONValue.object(data)
        guard let key = (root["key"] as? [String: Any])?["data"] as? [String: Any] else {
            throw FetchError.badResponse("Unexpected response.")
        }
        var meters: [Meter] = []
        if let meter = keyLimit(key, now: now) { meters.append(meter) }
        if let meter = credits((root["credits"] as? [String: Any])?["data"]) { meters.append(meter) }
        let plan = key["is_free_tier"] as? Bool == true ? "Free" : nil
        return UsageSnapshot(provider: .openrouter, plan: plan, meters: meters, fetchedAt: now)
    }

    static func keyLimit(_ key: [String: Any], now: Date) -> Meter? {
        guard let limit = JSONValue.number(key["limit"]), limit > 0 else { return nil }
        let reset = key["limit_reset"] as? String
        let used: Double
        if let remaining = JSONValue.number(key["limit_remaining"]) {
            used = limit - remaining
        } else {
            let field = switch reset ?? "" {
            case "daily": "usage_daily"
            case "weekly": "usage_weekly"
            case "monthly": "usage_monthly"
            default: "usage"
            }
            used = JSONValue.number(key[field]) ?? JSONValue.number(key["usage"]) ?? 0
        }
        let label = switch reset ?? "" {
        case "daily": "Daily limit"
        case "weekly": "Weekly limit"
        case "monthly": "Monthly limit"
        default: "Key limit"
        }
        return Meter(
            label: label,
            usedPercent: max(0, used / limit * 100),
            resetsAt: nextReset(reset, after: now),
            detail: "\(money(max(0, used))) / \(money(limit))"
        )
    }

    static func credits(_ value: Any?) -> Meter? {
        guard let credits = value as? [String: Any],
              let total = JSONValue.number(credits["total_credits"]), total > 0
        else { return nil }
        let used = JSONValue.number(credits["total_usage"]) ?? 0
        return Meter(
            label: "Credits",
            usedPercent: max(0, used / total * 100),
            detail: "\(money(max(0, total - used))) left"
        )
    }

    /// OpenRouter resets key limits at midnight UTC: every day, every Monday, or on the 1st.
    static func nextReset(_ reset: String?, after now: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let components: DateComponents
        switch reset ?? "" {
        case "daily": components = DateComponents(hour: 0, minute: 0, second: 0)
        case "weekly": components = DateComponents(hour: 0, minute: 0, second: 0, weekday: 2)
        case "monthly": components = DateComponents(day: 1, hour: 0, minute: 0, second: 0)
        default: return nil
        }
        return calendar.nextDate(after: now, matching: components, matchingPolicy: .nextTime)
    }

    static func money(_ amount: Double) -> String {
        JSONValue.money(amount, fractionDigits: amount < 1000 ? 2 : 0)
    }
}
