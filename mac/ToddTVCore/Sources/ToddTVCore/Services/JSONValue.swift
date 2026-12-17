import Foundation

/// A parsed JSON value that keeps the shape System.Text.Json's `JsonElement` gives the
/// Windows code. Xtream servers send IDs and flags as strings, numbers or booleans
/// interchangeably, so callers read scalars with `scalarString` (port of `TryScalar`).
public enum JSONValue: Sendable, Equatable {
    case string(String)
    /// The number's text, normalised by Foundation (`NSNumber.stringValue`). That is not
    /// `JsonElement.GetRawText()`, which returns the characters exactly as the document has them:
    /// `12345.0` becomes "12345", `1.50` becomes "1.5", `1e3` becomes "1000" and `-0` becomes "0"
    /// (Windows keeps "12345.0", "1.50", "1e3" and "-0"). Very small values come out in exponent
    /// form (`0.000001` is "1e-06"), and a number too large for a `Double` (`1E400`) makes `parse`
    /// throw, where `JsonDocument` accepts it. Whole numbers, such as the IDs Xtream sends, keep
    /// every digit.
    case number(String)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    /// Parses UTF-8/16/32 JSON. Throws on malformed input, like `JsonDocument.Parse`.
    public static func parse(_ data: Data) throws -> JSONValue {
        let root = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return JSONValue(foundation: root)
    }

    public static func parse(_ text: String) throws -> JSONValue {
        try parse(Data(text.utf8))
    }

    private init(foundation value: Any) {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            self = .bool(number.boolValue)
        case let number as NSNumber:
            self = .number(number.stringValue)
        case let string as String:
            self = .string(string)
        case let array as [Any]:
            self = .array(array.map(JSONValue.init(foundation:)))
        case let object as [String: Any]:
            self = .object(object.mapValues(JSONValue.init(foundation:)))
        default:
            self = .null
        }
    }

    /// Object member lookup (case-sensitive, like `TryGetProperty`). `nil` when this is not an
    /// object or the member is missing.
    public subscript(key: String) -> JSONValue? {
        if case .object(let members) = self { return members[key] }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let members) = self { return members }
        return nil
    }

    public var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    /// Port of `TryScalar(JsonElement, out string)`: strings as-is, numbers as their text,
    /// booleans as "true"/"false". `nil` for anything else, or when the text is blank.
    public var scalarString: String? {
        let text: String
        switch self {
        case .string(let value): text = value
        case .number(let raw): text = raw
        case .bool(let flag): text = flag ? "true" : "false"
        default: return nil
        }
        return text.isBlank ? nil : text
    }

    /// Port of `TryScalar(JsonElement obj, string propertyName, out string)`.
    public func scalar(_ key: String) -> String? {
        self[key]?.scalarString
    }
}
