import Foundation

public enum Redaction {
    static let keptKeys: Set<String> = [
        "window", "bucketid", "displayname", "display_name", "kind", "type", "currency",
        "plan_type", "membershiptype", "subscriptiontype", "ratelimittier", "limit_reset", "reset_interval", "scope",
    ]

    public static func redact(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return "<\(data.count) bytes, not JSON, redacted>"
        }
        let clean = scrub(object, key: nil)
        guard let output = try? JSONSerialization.data(withJSONObject: clean, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) else {
            return "<redaction failed>"
        }
        return String(decoding: output, as: UTF8.self)
    }

    static func scrub(_ value: Any, key: String?) -> Any {
        switch value {
        case let object as [String: Any]:
            return object.reduce(into: [String: Any]()) { $0[$1.key] = scrub($1.value, key: $1.key) }
        case let array as [Any]:
            return array.map { scrub($0, key: key) }
        case let text as String:
            return keep(text, key: key) ? text : "<redacted \(text.count) chars>"
        default:
            return value
        }
    }

    static func keep(_ text: String, key: String?) -> Bool {
        if text.contains("@") || text.count > 64 { return false }
        if JSONValue.iso8601(text) != nil { return true }
        return key.map { keptKeys.contains($0.lowercased()) } ?? false
    }
}
