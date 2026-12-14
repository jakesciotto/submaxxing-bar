import Foundation

public struct OpenRouterProvider: UsageProvider {
    public let id = ProviderID.openrouter
    public init() {}

    public func fetch() async throws -> FetchResult {
        guard let key = await OpenRouterKey.load() else { throw FetchError.notConfigured }
        let headers = ["Authorization": "Bearer \(key)"]
        let keyData = try await HTTP.get(
            URL(string: "https://openrouter.ai/api/v1/key")!,
            headers: headers,
            rejected: { .needsSignIn("Key rejected (\($0)). Check it in Settings.") }
        )
        // GET /credits answers 403 unless the key is a management key, so only ask with one.
        let keyInfo = (try? JSONValue.object(keyData))?["data"] as? [String: Any]
        let isManagement = keyInfo.map { ($0["is_management_key"] ?? $0["is_provisioning_key"]) as? Bool ?? true } ?? false
        var creditsData: Data?
        if isManagement {
            creditsData = try? await HTTP.get(
                URL(string: "https://openrouter.ai/api/v1/credits")!,
                headers: headers,
                rejected: { .http($0) }
            )
        }
        var combined: [String: Any] = ["key": (try? JSONSerialization.jsonObject(with: keyData)) ?? NSNull()]
        combined["credits"] = creditsData.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull()
        let raw = (try? JSONSerialization.data(withJSONObject: combined)) ?? keyData
        return try FetchResult.parse(raw) { try OpenRouterParser.parse($0, now: Date()) }
    }
}

/// The API key lives in the login Keychain. The app saves and reads it through /usr/bin/security, so the item
/// trusts that Apple tool and not the app's ad hoc signature, which changes with each update and would prompt.
/// OPENROUTER_API_KEY overrides it, which helps `--dump` from a shell.
public enum OpenRouterKey {
    public enum Source: Sendable, Equatable { case keychain, environment }

    public struct Saved: Sendable, Equatable {
        public let hint: String
        public let source: Source

        public init(hint: String, source: Source) {
            self.hint = hint
            self.source = source
        }
    }

    public enum KeyError: LocalizedError {
        case invalid, keychain

        public var errorDescription: String? {
            switch self {
            case .invalid: "That is not an OpenRouter key. Copy it again from openrouter.ai."
            case .keychain: "The Keychain did not save the key. Unlock your login keychain and try again."
            }
        }
    }

    static let service = "Submaxxing Bar"
    static let account = "openrouter"
    static let security = "/usr/bin/security"

    /// Versions up to 0.1.9 kept the key in this file. `load` moves it to the Keychain and deletes the file.
    static var legacyFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Submaxxing Bar/openrouter-key")
    }

    public static func load() async -> String? {
        if let env = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"], !env.isEmpty { return env }
        await migrateLegacyFile()
        return await read()
    }

    public static func saved() async -> Saved? {
        if let env = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"], !env.isEmpty {
            return Saved(hint: hint(env), source: .environment)
        }
        await migrateLegacyFile()
        return await read().map { Saved(hint: hint($0), source: .keychain) }
    }

    public static func save(_ key: String) async throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValid(trimmed) else { throw KeyError.invalid }
        let command = "add-generic-password -U -s \"\(service)\" -a \"\(account)\" -l \"Submaxxing Bar OpenRouter key\" -w \"\(trimmed)\"\n"
        _ = try? await Shell.run(security, ["-i"], input: Data(command.utf8))
        guard await read() == trimmed else { throw KeyError.keychain }
    }

    public static func remove() async {
        _ = try? await Shell.run(security, ["delete-generic-password", "-s", service, "-a", account])
        try? FileManager.default.removeItem(at: legacyFile)
    }

    /// "••••a1b2", enough to tell keys apart without showing one.
    public static func hint(_ key: String) -> String {
        key.count > 12 ? "••••\(key.suffix(4))" : "••••"
    }

    /// Keys are "sk-or-v1-" and hex. The check also keeps quotes and spaces out of the `security -i` command line.
    static func isValid(_ key: String) -> Bool {
        key.count >= 16 && key.count <= 256 && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    private static func read() async -> String? {
        guard let result = try? await Shell.run(security, ["find-generic-password", "-s", service, "-a", account, "-w"]),
              result.status == 0
        else { return nil }
        let key = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    private static func migrateLegacyFile() async {
        guard let data = try? Data(contentsOf: legacyFile) else { return }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if isValid(key) { try await save(key) }
        } catch {
            return
        }
        try? FileManager.default.removeItem(at: legacyFile)
    }
}

public enum OpenRouterParser {
    public static func parse(_ data: Data, now: Date) throws -> UsageSnapshot {
        let root = try JSONValue.object(data)
        guard let key = (root["key"] as? [String: Any])?["data"] as? [String: Any] else {
            throw FetchError.badResponse("Unexpected response.")
        }
        var meters = budgets(key, now: now)
        if !meters.contains(where: { $0.group == keyGroup }), let meter = keyLimit(key, now: now) {
            meters.append(meter)
        }
        if let meter = freeRequests(key["free_model_daily_requests"], now: now) { meters.append(meter) }
        if let meter = credits((root["credits"] as? [String: Any])?["data"]) { meters.append(meter) }
        let plan = key["is_free_tier"] as? Bool == true ? "Free" : nil
        return UsageSnapshot(provider: .openrouter, plan: plan, meters: unique(meters), fetchedAt: now)
    }

    static let keyGroup = "Key"

    /// Every budget enforced on the key: org guardrails, workspace caps, and the key's own limit.
    static func budgets(_ key: [String: Any], now: Date) -> [Meter] {
        (key["budgets"] as? [[String: Any]] ?? []).compactMap { budget in
            guard let limit = JSONValue.number(budget["limit_usd"]), limit > 0 else { return nil }
            let interval = budget["reset_interval"] as? String
            let spend = JSONValue.number(budget["spend_usd"])
                ?? JSONValue.number(budget["remaining_usd"]).map { limit - $0 } ?? 0
            let scope = budget["scope"] as? String ?? ""
            let reset = JSONValue.date(budget["resets_at"]) ?? nextReset(interval, after: now)
            return Meter(
                label: scope == "key_limit" ? keyLabel(interval) : "\(scopeName(scope)) \(intervalName(interval))",
                usedPercent: max(0, spend / limit * 100),
                resetsAt: reset,
                detail: "\(money(max(0, spend))) / \(money(limit))",
                group: scope == "key_limit" ? keyGroup : nil,
                window: windowLength(interval, endingAt: reset)
            )
        }
    }

    /// The key's own cap, for responses that predate `budgets`.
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
        let resetsAt = nextReset(reset, after: now)
        return Meter(
            label: keyLabel(reset),
            usedPercent: max(0, used / limit * 100),
            resetsAt: resetsAt,
            detail: "\(money(max(0, used))) / \(money(limit))",
            group: keyGroup,
            window: windowLength(reset, endingAt: resetsAt)
        )
    }

    /// The daily cap on `:free` models. Shown once some are used, since paid traffic never touches it.
    static func freeRequests(_ value: Any?, now: Date) -> Meter? {
        guard let counter = value as? [String: Any],
              let used = JSONValue.number(counter["used"]), used > 0,
              let limit = JSONValue.number(counter["limit"]), limit > 0
        else { return nil }
        return Meter(
            label: "Free requests",
            usedPercent: used / limit * 100,
            resetsAt: nextReset("daily", after: now),
            detail: "\(JSONValue.count(used)) / \(JSONValue.count(limit))",
            window: Windows.day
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

    static func keyLabel(_ interval: String?) -> String {
        switch interval ?? "" {
        case "daily": "Daily limit"
        case "weekly": "Weekly limit"
        case "monthly": "Monthly limit"
        default: "Key limit"
        }
    }

    static func scopeName(_ scope: String) -> String {
        switch scope {
        case "workspace_default_member": "Workspace member"
        case "workspace_default_key": "Workspace key"
        case "member": "Member"
        case "api_key": "Key guardrail"
        case "workspace": "Workspace"
        default: "Budget"
        }
    }

    static func intervalName(_ interval: String?) -> String {
        switch interval ?? "" {
        case "daily": "daily"
        case "weekly": "weekly"
        case "monthly": "monthly"
        default: "lifetime"
        }
    }

    /// Meter labels double as IDs, so a repeat gets a number.
    static func unique(_ meters: [Meter]) -> [Meter] {
        var seen: [String: Int] = [:]
        return meters.map { meter in
            let count = (seen[meter.label] ?? 0) + 1
            seen[meter.label] = count
            guard count > 1 else { return meter }
            return Meter(label: "\(meter.label) \(count)", usedPercent: meter.usedPercent, resetsAt: meter.resetsAt,
                         detail: meter.detail, kind: meter.kind, group: meter.group, window: meter.window)
        }
    }

    /// Windows are UTC: daily at 00:00, weekly on Monday 00:00, monthly on the 1st at 00:00.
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

    /// A day, a week, or the calendar month that ends at the reset.
    static func windowLength(_ reset: String?, endingAt end: Date?) -> TimeInterval? {
        guard let end else { return nil }
        switch reset ?? "" {
        case "daily": return Windows.day
        case "weekly": return Windows.week
        case "monthly":
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            return calendar.date(byAdding: .month, value: -1, to: end).map { end.timeIntervalSince($0) }
        default: return nil
        }
    }

    static func money(_ amount: Double) -> String {
        JSONValue.money(amount, fractionDigits: amount < 1000 ? 2 : 0)
    }
}
