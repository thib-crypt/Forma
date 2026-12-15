import Foundation

/// Any JSON value, Codable, so free-form data (a tool's options) can travel inside a typed request and still be written
/// as plain JSON (`"toolOptions": {"pageRange": "1-3"}`, not base64).
enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// From what `JSONSerialization` returns (NSNumber booleans stay booleans).
    init(any value: Any) {
        switch value {
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) }
            else if CFNumberIsFloatType(n) { self = .double(n.doubleValue) }
            else { self = .int(n.intValue) }
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map(JSONValue.init(any:)))
        case let o as [String: Any]: self = .object(o.mapValues(JSONValue.init(any:)))
        default: self = .null
        }
    }

    /// What `JSONSerialization` takes.
    var any: Any {
        switch self {
        case .null: NSNull()
        case .bool(let b): b
        case .int(let i): i
        case .double(let d): d
        case .string(let s): s
        case .array(let a): a.map(\.any)
        case .object(let o): o.mapValues(\.any)
        }
    }

    /// A value typed on a command line or in a link: `true`/`false`, a number, `null`, otherwise text.
    /// JSON arrays and objects (`[…]`, `{…}`) are read as such.
    init(parsing text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        switch t.lowercased() {
        case "true", "yes", "oui": self = .bool(true); return
        case "false", "no", "non": self = .bool(false); return
        case "null": self = .null; return
        default: break
        }
        if let i = Int(t) { self = .int(i); return }
        if let d = Double(t), t.contains("."), d.isFinite { self = .double(d); return }
        if t.first == "[" || t.first == "{", let data = t.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            self = JSONValue(any: obj)
            return
        }
        self = .string(text)
    }

    var stringValue: String? { if case .string(let s) = self { s } else { nil } }
}

extension Dictionary where Key == String, Value == JSONValue {
    /// The object as JSON data (keys sorted, for stable files and tests).
    var jsonData: Data? {
        // An infinite number would raise an Objective-C exception, which nothing can catch.
        let object = mapValues(\.any)
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// A JSON object from data; nil when the data is not an object.
    init?(jsonData data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self = obj.mapValues(JSONValue.init(any:))
    }
}
