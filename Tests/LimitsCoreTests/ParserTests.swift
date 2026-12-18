import Foundation
import Testing
@testable import LimitsCore

@Test func claudeReadsWindowsScopedLimitsAndSpendWithoutLettingSpendDriveThePeak() throws {
    let json = """
    {"five_hour":{"utilization":13.0,"resets_at":"2026-11-10T18:00:00.123456+00:00"},
     "seven_day":{"utilization":7.0,"resets_at":"2026-11-16T22:00:00.075606+00:00"},
     "seven_day_opus":null,"seven_day_sonnet":null,"seven_day_oauth_apps":null,
     "extra_usage":{"is_enabled":true,"monthly_limit":50000,"used_credits":31240.0,"utilization":62.48,
                    "currency":"USD","decimal_places":2},
     "limits":[{"kind":"session","percent":13},
               {"kind":"weekly_scoped","percent":7,"resets_at":"2026-11-16T22:00:00.075813+00:00",
                "scope":{"model":{"id":null,"display_name":"Fable"},"surface":null}}]}
    """
    let snapshot = try ClaudeParser.parse(Data(json.utf8), plan: "Max 5x", now: Date())
    #expect(snapshot.meters.map(\.label) == ["Session", "Weekly", "Fable weekly", "Extra usage"])
    #expect(snapshot.meters[3].kind == .spend)
    #expect(snapshot.meters[3].detail == "$312 / $500")
    #expect(snapshot.meters.map(\.window) == [Windows.session, Windows.week, Windows.week, nil])
    #expect(snapshot.peakPercent == 13)
    #expect(ClaudeParser.planLabel(type: "team", tier: "default_claude_max_5x") == "Team")
    #expect(ClaudeParser.planLabel(type: "max", tier: "default_claude_max_20x") == "Max 20x")
    let expected = Date(timeIntervalSince1970: 1_794_333_600.123)
    #expect(abs(snapshot.meters[0].resetsAt!.timeIntervalSince(expected)) < 0.001)
}

@Test func codexLabelsWindowsByLengthAndResolvesBothResetForms() throws {
    let json = """
    {"plan_type":"team","rate_limit":{"allowed":false,"limit_reached":true,
      "primary_window":{"used_percent":100,"limit_window_seconds":18000,"reset_at":1794000000},
      "secondary_window":{"used_percent":16,"limit_window_seconds":604800,"reset_after_seconds":3600}},
     "spend_control":{"reached":false,"individual_limit":{"unit":"credit","limit":"20000",
      "used":"1240.3","reset_at":1796083200}}}
    """
    let now = Date(timeIntervalSince1970: 1_793_990_000)
    let snapshot = try CodexParser.parse(Data(json.utf8), planFallback: nil, now: now)
    #expect(snapshot.plan == "Team")
    #expect(snapshot.meters.map(\.label) == ["Session", "Weekly", "Credits"])
    #expect(snapshot.meters[0].resetsAt == Date(timeIntervalSince1970: 1_794_000_000))
    #expect(snapshot.meters[1].resetsAt == now.addingTimeInterval(3600))
    #expect(snapshot.meters[2].kind == .spend)
    #expect(snapshot.meters[2].detail == "1,240 / 20,000")
    #expect(snapshot.meters.map(\.window) == [18_000, 604_800, nil])
}

@Test func cursorComputesPercentFromCentsAndSkipsDisabledOnDemand() throws {
    let json = """
    {"billingCycleStart":"2026-10-22T00:00:00.000Z","billingCycleEnd":"2026-11-22T00:00:00.000Z","membershipType":"pro",
     "individualUsage":{"plan":{"enabled":true,"used":1480,"limit":2000},
                        "onDemand":{"enabled":false,"used":0,"limit":null}}}
    """
    let snapshot = try CursorParser.parse(Data(json.utf8), membership: nil, now: Date())
    #expect(snapshot.plan == "Pro")
    #expect(snapshot.meters.count == 1)
    #expect(snapshot.meters[0].usedPercent == 74)
    #expect(snapshot.meters[0].detail == "$15 / $20")
    #expect(abs(try #require(snapshot.meters[0].window) - 31 * 86_400) < 1)
}

@Test func cursorRejectsAnUnknownFormatInsteadOfShowingZero() {
    #expect(throws: FetchError.self) {
        try CursorParser.parse(Data(#"{"startOfMonth":"2026-11-01"}"#.utf8), membership: nil, now: Date())
    }
}

let cursorEncryptedToken = "cursor-safe-storage:v1:djEwghcbhtGUZrQfNzxvURNwsGxX0pqjpITUisZjNOgqkZ3mpDt+WBHlIJ5WlO4mkSAYzewP3u3YHY4RNaXLfSjtLbzYTAZ7j7GDlDUA+GVLjxc="

@Test func cursorDecryptsASafeStorageTokenMadeByOpenSSL() throws {
    let key = CursorSafeStorage.deriveKey(password: Data("test-safe-storage-password".utf8))
    #expect(key.map { String(format: "%02x", $0) }.joined() == "8d980c26091f4ec99749af7dd4090b2e")
    let token = try CursorSafeStorage.decrypt(cursorEncryptedToken, key: key)
    #expect(token == "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJnb29nbGUtb2F1dGgyfHVzZXJfMDFURVNUIn0.c2ln")
    #expect(JWT.claims(token)["sub"] as? String == "google-oauth2|user_01TEST")
}

@Test func cursorRejectsATokenDecryptedWithTheWrongKey() {
    let key = CursorSafeStorage.deriveKey(password: Data("wrong-password".utf8))
    #expect(throws: FetchError.badResponse("Cannot decrypt Cursor token.")) {
        try CursorSafeStorage.decrypt(cursorEncryptedToken, key: key)
    }
}

@Test func cursorRejectsASafeStorageValueWithoutTheV10Marker() {
    let key = CursorSafeStorage.deriveKey(password: Data("test-safe-storage-password".utf8))
    let unmarked = "cursor-safe-storage:v1:" + Data("v11".utf8 + Data(repeating: 0, count: 16)).base64EncodedString()
    #expect(throws: FetchError.badResponse("Cannot decrypt Cursor token.")) {
        try CursorSafeStorage.decrypt(unmarked, key: key)
    }
}

@Test func cursorEventsWeighByCostAndSkipEventsWithoutCostOrTime() throws {
    let json = """
    {"totalUsageEventsCount":4,"usageEventsDisplay":[
      {"timestamp":"1797000000000","model":"gpt-6.3-astra-max-fast","usageEventId":"a",
       "tokenUsage":{"inputTokens":90000,"outputTokens":4000,"cacheReadTokens":0,"cacheWriteTokens":0,"totalCents":500.5}},
      {"timestamp":"1796999900000","model":"gpt-6.3-astra","usageEventId":"b","isTokenBasedCall":false},
      {"timestamp":"1796999800000","model":"default","usageEventId":"c","tokenUsage":{"totalCents":20.25}},
      {"model":"gpt-6.3-astra-xhigh","usageEventId":"d","tokenUsage":{"totalCents":100}}]}
    """
    let page = try CursorBreakdown.parse(Data(json.utf8))
    #expect(page.events == 4)
    #expect(page.total == 4)
    #expect(page.records.map(\.model) == ["gpt-6.3-astra-max-fast", "default"])
    #expect(page.records.map(\.weight) == [500.5, 20.25])
    #expect(page.records[0].time == Date(timeIntervalSince1970: 1_797_000_000))
}

@Test func cursorSplitKeepsEffortVariantsNamesAutoAndCountsTheCycleFromItsStart() {
    let now = Date(timeIntervalSince1970: 1_797_000_000)
    func record(_ key: String, _ model: String, daysAgo: Double, cents: Double) -> ModelBreakdown.Record {
        ModelBreakdown.Record(time: now.addingTimeInterval(-daysAgo * 86_400), model: model, weight: cents, key: key)
    }
    let records = [
        record("a", "claude-opus-5-5-high-fast", daysAgo: 1, cents: 60),
        record("a", "claude-opus-5-5-high-fast", daysAgo: 1, cents: 60),
        record("b", "claude-opus-5-5", daysAgo: 2, cents: 20),
        record("c", "default", daysAgo: 5, cents: 20),
    ]
    let rows = ModelBreakdown.aggregate(
        records, now: now, recentSince: now.addingTimeInterval(-7 * 86_400), overallSince: now.addingTimeInterval(-3 * 86_400),
        name: CursorBreakdown.displayName
    )
    #expect(rows.map(\.model) == ["claude-opus-5-5-high-fast", "claude-opus-5-5", "Auto"])
    #expect(rows.map(\.recent) == [0.6, 0.2, 0.2])
    #expect(rows.map(\.overall) == [0.75, 0.25, 0])
}

@Test func cursorEventsReadAnEmptyPageButRejectAnUnknownFormat() throws {
    #expect(try CursorBreakdown.parse(Data("{}".utf8)).events == 0)
    #expect(try CursorBreakdown.parse(Data(#"{"totalUsageEventsCount":0}"#.utf8)).total == 0)
    #expect(throws: FetchError.badResponse("Unknown Cursor usage format.")) {
        try CursorBreakdown.parse(Data(#"{"events":[]}"#.utf8))
    }
}

@Test func breakdownDedupesRepeatsSkipsCacheReadsAndSplitsWindows() {
    let now = Date(timeIntervalSince1970: 1_794_000_000)
    func line(_ id: String, _ model: String, hoursAgo: Double, input: Int, cacheRead: Int, output: Int) -> String {
        let time = ISO8601DateFormatter().string(from: now.addingTimeInterval(-hoursAgo * 3600))
        return #"{"type":"assistant","requestId":"r\#(id)","timestamp":"\#(time)","message":{"id":"m\#(id)","model":"\#(model)","usage":{"input_tokens":\#(input),"cache_read_input_tokens":\#(cacheRead),"cache_creation_input_tokens":0,"output_tokens":\#(output)}}}"#
    }
    let data = Data([
        line("1", "claude-opus-5-5", hoursAgo: 1, input: 100, cacheRead: 90_000, output: 200),
        line("1", "claude-opus-5-5", hoursAgo: 1, input: 100, cacheRead: 90_000, output: 200),
        line("2", "claude-haiku-5-5", hoursAgo: 1, input: 50, cacheRead: 0, output: 50),
        line("3", "claude-fable-5-2", hoursAgo: 30, input: 300, cacheRead: 0, output: 300),
    ].joined(separator: "\n").utf8)
    let rows = ModelBreakdown.aggregate(ModelBreakdown.parseClaude(data), now: now)
    #expect(rows.map(\.model) == ["Fable 5.2", "Opus 5.5", "Haiku 5.5"])
    #expect(rows[1].recent == 0.75)
    #expect(rows[0].recent == 0)
    #expect(rows[0].overall == 0.6)
}

@Test func antigravityLabelsEachGroupWindowShortestFirstAndConvertsRemainingToUsed() throws {
    let json = """
    {"response":{"groups":[
      {"displayName":"Gemini Models","buckets":[
        {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.75,"resetTime":"2026-11-18T18:25:10Z"},
        {"bucketId":"gemini-5h","window":"5h","remainingFraction":0.5,"resetTime":"2026-11-11T23:25:10Z"}]},
      {"displayName":"Claude and GPT models","buckets":[
        {"bucketId":"3p-5h","window":"5h","remainingFraction":1,"resetTime":"2026-11-11T23:32:29Z"}]}]}}
    """
    let snapshot = try AntigravityParser.parse(Data(json.utf8), now: Date())
    #expect(snapshot.meters.map(\.label) == ["Gemini 5h", "Gemini weekly", "Claude/GPT 5h"])
    #expect(snapshot.meters.map(\.usedPercent) == [50, 25, 0])
    #expect(snapshot.meters.map(\.window) == [Windows.session, Windows.week, Windows.session])
    #expect(snapshot.meters[0].resetsAt == ISO8601DateFormatter().date(from: "2026-11-11T23:25:10Z"))
    #expect(snapshot.peakPercent == 50)
    #expect(snapshot.groups == ["Session"])
    #expect(snapshot.percent(for: "Session") == 50)
    #expect(snapshot.percent(for: "Gemini weekly") == 25)
}

@Test func antigravityTreatsAnOmittedRemainingFractionAsExhausted() throws {
    let json = #"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-5h","window":"5h"}]}]}}"#
    let snapshot = try AntigravityParser.parse(Data(json.utf8), now: Date())
    #expect(snapshot.meters[0].usedPercent == 100)
}

@Test func antigravityRejectsAResponseWithoutGroups() {
    #expect(throws: FetchError.self) {
        try AntigravityParser.parse(Data(#"{"response":{}}"#.utf8), now: Date())
    }
}

@Test func antigravityReadsTheHTTPPortAndNotTheGRPCPort() {
    let log = """
    I1111 11:16:41.630409      23 server.go:789] Language server will attempt to listen on host localhost
    I1111 11:16:41.631878      23 server.go:804] Language server listening on random port at 60839 for HTTPS (gRPC)
    I1111 11:16:41.632028      23 server.go:812] Language server listening on random port at 60840 for HTTP
    I1111 11:16:41.700000      23 server.go:900] ready
    """
    #expect(AntigravityProvider.port(inLog: log) == 60840)
    #expect(AntigravityProvider.port(inLog: "Starting ACP server") == nil)
}

@Test func antigravityRetriesTheQuotaRequestUntilAgyFinishesSignIn() async throws {
    var attempts = 0
    let result = try await AntigravityProvider.retry(until: Date().addingTimeInterval(5), every: .milliseconds(1), while: { true }) {
        attempts += 1
        if attempts < 3 { throw FetchError.http(500) }
        return "quota"
    }
    #expect(result == "quota")
    #expect(attempts == 3)

    await #expect(throws: FetchError.http(500)) {
        try await AntigravityProvider.retry(until: Date().addingTimeInterval(5), every: .milliseconds(1), while: { false }) {
            throw FetchError.http(500)
        }
    }
}

@Test func cursorKeychainWaitsForAManualRefreshBeforeTheFirstRead() async throws {
    let suite = "submaxxing-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let keychain = CursorKeychain(suite: suite)
    await #expect(throws: CursorKeychain.needsConsent) { try await keychain.key() }
    await keychain.resetDenial()
    #expect(defaults.bool(forKey: CursorKeychain.consentKey))
}

@Test func diagnosticsRedactAccountDetailsButKeepTheFormat() throws {
    let raw = #"{"email":"me@example.com","user_id":"user_01ABC","plan_type":"pro","rate_limit":{"primary_window":{"used_percent":41,"reset_at":"2026-12-08T22:00:00Z","window":"5h"}},"groups":[{"displayName":"Gemini Models","note":"x"}]}"#
    let text = Redaction.redact(Data(raw.utf8))
    let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    #expect(!text.contains("example.com"))
    #expect(!text.contains("user_01ABC"))
    #expect(object["plan_type"] as? String == "pro")
    let window = (object["rate_limit"] as? [String: Any])?["primary_window"] as? [String: Any]
    #expect(window?["used_percent"] as? Int == 41)
    #expect(window?["reset_at"] as? String == "2026-12-08T22:00:00Z")
    #expect(window?["window"] as? String == "5h")
    #expect((object["groups"] as? [[String: Any]])?.first?["displayName"] as? String == "Gemini Models")
    #expect(Redaction.redact(Data("<html>me@example.com</html>".utf8)) == "<27 bytes, not JSON, redacted>")
}

@Test func openRouterReadsTheKeyLimitWithItsResetAndAccountCredits() throws {
    let json = """
    {"key":{"data":{"label":"sk-or-v1-abc...xyz","limit":50,"limit_remaining":34.5,"limit_reset":"monthly",
                    "usage":120.25,"usage_monthly":15.5,"is_free_tier":false}},
     "credits":{"data":{"total_credits":100,"total_usage":57.9}}}
    """
    let now = JSONValue.iso8601("2026-12-09T15:30:00Z")!
    let snapshot = try OpenRouterParser.parse(Data(json.utf8), now: now)
    #expect(snapshot.plan == nil)
    #expect(snapshot.meters.map(\.label) == ["Monthly limit", "Credits"])
    #expect(abs(snapshot.meters[0].usedPercent - 31) < 0.001)
    #expect(snapshot.meters[0].detail == "$15.50 / $50.00")
    #expect(snapshot.meters[0].resetsAt == JSONValue.iso8601("2027-01-01T00:00:00Z"))
    #expect(snapshot.meters.map(\.window) == [31 * Windows.day, nil])
    #expect(abs(snapshot.meters[1].usedPercent - 57.9) < 0.001)
    #expect(snapshot.meters[1].detail == "$42.10 left")
    #expect(abs(snapshot.peakPercent! - 57.9) < 0.001)
}

@Test func openRouterSkipsAnUnlimitedKeyAndMissingCredits() throws {
    let json = """
    {"key":{"data":{"limit":null,"limit_remaining":null,"limit_reset":null,"usage":3.2,"is_free_tier":true}},
     "credits":null}
    """
    let snapshot = try OpenRouterParser.parse(Data(json.utf8), now: Date())
    #expect(snapshot.plan == "Free")
    #expect(snapshot.meters.isEmpty)
}

@Test func openRouterFallsBackToWindowUsageAndResetsWeeklyOnMonday() throws {
    let json = """
    {"key":{"data":{"limit":10,"limit_reset":"weekly","usage":40,"usage_weekly":2.5}},"credits":null}
    """
    let now = JSONValue.iso8601("2026-12-09T15:30:00Z")!
    let snapshot = try OpenRouterParser.parse(Data(json.utf8), now: now)
    #expect(snapshot.meters.map(\.label) == ["Weekly limit"])
    #expect(snapshot.meters[0].usedPercent == 25)
    #expect(snapshot.meters[0].resetsAt == JSONValue.iso8601("2026-12-14T00:00:00Z"))
}

@Test func openRouterRejectsAResponseWithoutKeyData() {
    #expect(throws: FetchError.self) {
        try OpenRouterParser.parse(Data(#"{"key":{"error":{"code":401}},"credits":null}"#.utf8), now: Date())
    }
}

@Test func openRouterShowsEveryBudgetWithItsOwnResetAndTheFreeModelCounter() throws {
    let json = """
    {"key":{"data":{"limit":500,"limit_remaining":406.5,"limit_reset":"weekly","is_free_tier":false,
      "budgets":[
        {"scope":"member","limit_usd":50,"spend_usd":40,"remaining_usd":10,"reset_interval":"weekly",
         "resets_at":"2026-12-14T00:00:00.000Z"},
        {"scope":"workspace","limit_usd":1000,"spend_usd":250,"remaining_usd":750,"reset_interval":null,"resets_at":null},
        {"scope":"key_limit","limit_usd":500,"spend_usd":93.5,"remaining_usd":406.5,"reset_interval":"weekly",
         "resets_at":"2026-12-14T00:00:00.000Z"}],
      "free_model_daily_requests":{"used":12,"limit":1000,"remaining":988}}},
     "credits":null}
    """
    let now = JSONValue.iso8601("2026-12-09T15:30:00Z")!
    let snapshot = try OpenRouterParser.parse(Data(json.utf8), now: now)
    #expect(snapshot.meters.map(\.label) == ["Member weekly", "Workspace lifetime", "Weekly limit", "Free requests"])
    #expect(snapshot.meters[0].usedPercent == 80)
    #expect(snapshot.meters[0].detail == "$40.00 / $50.00")
    #expect(snapshot.meters[1].resetsAt == nil)
    #expect(snapshot.meters[1].detail == "$250.00 / $1,000")
    #expect(snapshot.meters[2].resetsAt == JSONValue.iso8601("2026-12-14T00:00:00Z"))
    #expect(snapshot.meters[3].resetsAt == JSONValue.iso8601("2026-12-10T00:00:00Z"))
    #expect(snapshot.meters.map(\.window) == [Windows.week, nil, Windows.week, Windows.day])
    #expect(snapshot.peakPercent == 80)
}
