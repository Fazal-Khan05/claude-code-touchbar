import Foundation

/// A parsed JSON document. Hook payloads are passed around in this form so that
/// fields this app does not know about (tool inputs, question lists) survive untouched.
public indirect enum JSONValue: Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    // MARK: Parsing

    public static func parse(_ text: String) -> JSONValue? {
        guard let data = text.data(using: .utf8) else { return nil }
        return parse(data)
    }

    public static func parse(_ data: Data) -> JSONValue? {
        guard !data.isEmpty,
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return nil }
        return JSONValue(any: any)
    }

    init?(any: Any) {
        switch any {
        case is NSNull:
            self = .null
        case let number as NSNumber:
            // JSONSerialization hands back booleans as NSNumber too; tell them apart by CF type.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                self = .number(number.doubleValue)
            }
        case let string as String:
            self = .string(string)
        case let list as [Any]:
            var out: [JSONValue] = []
            out.reserveCapacity(list.count)
            for item in list {
                guard let value = JSONValue(any: item) else { return nil }
                out.append(value)
            }
            self = .array(out)
        case let dict as [String: Any]:
            var out: [String: JSONValue] = [:]
            for (key, item) in dict {
                guard let value = JSONValue(any: item) else { return nil }
                out[key] = value
            }
            self = .object(out)
        default:
            return nil
        }
    }

    // MARK: Serialising

    /// JSON with sorted keys (stable output). Compact form is a single line, safe for
    /// line-delimited protocols; `pretty` is for files people read.
    public func serialized(pretty: Bool = false) -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        guard let data = try? JSONSerialization.data(withJSONObject: foundationValue, options: options),
              let text = String(data: data, encoding: .utf8)
        else { return "null" }
        return text
    }

    var foundationValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return NSNumber(value: b)
        case .number(let d):
            guard d.isFinite else { return NSNull() }
            if d.rounded() == d, abs(d) < 9_007_199_254_740_992 { return NSNumber(value: Int64(d)) }
            return NSNumber(value: d)
        case .string(let s): return s
        case .array(let a): return a.map(\.foundationValue)
        case .object(let o): return o.mapValues(\.foundationValue)
        }
    }

    // MARK: Reading

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, a.indices.contains(index) { return a[index] }
        return nil
    }

    public var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var double: Double? {
        if case .number(let d) = self { return d }
        return nil
    }

    public var int: Int? {
        if case .number(let d) = self, d.isFinite, abs(d) < 9_007_199_254_740_992 { return Int(d) }
        return nil
    }

    public var bool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var array: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var object: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }
}
