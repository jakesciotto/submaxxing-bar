import Foundation

public enum CursorBreakdown {
    static let eventsURL = URL(string: "https://cursor.com/api/dashboard/get-filtered-usage-events")!
    static let pageSize = 1000
    static let maxPages = 20
    static let recentWindow: TimeInterval = 7 * 86_400

    struct Page {
        let records: [ModelBreakdown.Record]
        let events: Int
        let total: Int
    }

    public static func load(now: Date = Date()) async -> Breakdown {
        do {
            return try await compute(now: now)
        } catch {
            return Breakdown(rows: [], computedAt: now, failure: FetchError.wrap(error).message)
        }
    }

    static func compute(now: Date) async throws -> Breakdown {
        let session = try await CursorProvider.session()
        let summary = try JSONValue.object(try await CursorProvider.summary(cookie: session.cookie))
        guard let cycleStart = JSONValue.date(summary["billingCycleStart"]) else {
            throw FetchError.badResponse("Cursor sent no billing cycle.")
        }
        let recentSince = now.addingTimeInterval(-recentWindow)
        let headers = ["Cookie": session.cookie, "Origin": "https://cursor.com", "Content-Type": "application/json"]
        var records: [ModelBreakdown.Record] = []
        var events = 0
        for page in 1...maxPages {
            let body = try JSONSerialization.data(withJSONObject: [
                "startDate": milliseconds(min(cycleStart, recentSince)),
                "endDate": milliseconds(now),
                "page": page,
                "pageSize": pageSize,
            ] as [String: Any])
            let data = try await HTTP.post(eventsURL, body: body, headers: headers, rejected: CursorProvider.rejected)
            let result = try parse(data)
            records += result.records
            events += result.events
            if result.events == 0 || events >= result.total {
                let rows = ModelBreakdown.aggregate(records, now: now, recentSince: recentSince, overallSince: cycleStart, name: displayName)
                return Breakdown(rows: rows, computedAt: now)
            }
        }
        throw FetchError.badResponse("Too many Cursor requests this cycle to split.")
    }

    static func parse(_ data: Data) throws -> Page {
        let root = try JSONValue.object(data)
        if root.isEmpty { return Page(records: [], events: 0, total: 0) }
        let events: [[String: Any]]
        if let list = root["usageEventsDisplay"] as? [[String: Any]] {
            events = list
        } else if root["totalUsageEventsCount"] != nil {
            events = []
        } else {
            throw FetchError.badResponse("Unknown Cursor usage format.")
        }
        let records = events.compactMap { event -> ModelBreakdown.Record? in
            guard let model = event["model"] as? String, !model.isEmpty,
                  let time = JSONValue.date(event["timestamp"]),
                  let cents = JSONValue.number((event["tokenUsage"] as? [String: Any])?["totalCents"]), cents > 0
            else { return nil }
            return ModelBreakdown.Record(time: time, model: model, weight: cents, key: event["usageEventId"] as? String)
        }
        let total = JSONValue.number(root["totalUsageEventsCount"]).map(Int.init) ?? events.count
        return Page(records: records, events: events.count, total: total)
    }

    static func displayName(_ model: String) -> String {
        model == "default" ? "Auto" : model
    }

    static func milliseconds(_ date: Date) -> String {
        String(Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }
}
