import Foundation

public enum JSONValueError: LocalizedError, Sendable, Equatable {
    case invalidUTF8
    case syntaxError(String)
    case unsupportedType(String)

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8: return "JSON 编码无效"
        case .syntaxError(let detail): return "JSON 解析失败: \(detail)"
        case .unsupportedType(let detail): return "不支持的数据类型: \(detail)"
        }
    }
}

/// Lossless dynamic JSON representation preserving exact `Bool` vs `Int64` vs `Double` distinctions
/// (critical for cross-platform `computeNoteContentHash` parity with Python & Kotlin).
public enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public subscript(key: String) -> JSONValue? {
        get {
            guard case .object(let dict) = self else { return nil }
            return dict[key]
        }
        set {
            guard case .object(var dict) = self else { return }
            if let v = newValue {
                dict[key] = v
            } else {
                dict.removeValue(forKey: key)
            }
            self = .object(dict)
        }
    }

    public subscript(index: Int) -> JSONValue? {
        guard case .array(let arr) = self, index >= 0 && index < arr.count else { return nil }
        return arr[index]
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return Int(exactly: i) ?? Int(clamping: i)
        case .double(let d) where d.isFinite: return Int(d)
        default: return nil
        }
    }

    public var int64Value: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d) where d.isFinite: return Int64(d)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    // MARK: - Lossless UTF-8 Parser & Serializer

    public static func parseData(_ data: Data) throws -> JSONValue {
        var parser = UTF8JSONParser(bytes: [UInt8](data))
        return try parser.parseRoot()
    }

    public static func parseJSONString(_ raw: String) throws -> JSONValue {
        try parseData(Data(raw.utf8))
    }

    public func toJSONData(pretty: Bool = false) throws -> Data {
        Data(try toJSONString(pretty: pretty).utf8)
    }

    public func toJSONString(pretty: Bool = false) throws -> String {
        if !pretty {
            return CanonicalJSON.encode(self, sortKeys: false)
        }
        return CanonicalJSON.encodePretty(self, indent: 0)
    }

    public func toCanonicalJSONString() -> String {
        CanonicalJSON.encode(self, sortKeys: true)
    }

    // MARK: - Foundation Bridge (for WKWebView & SyncToolSDK)

    public func toFoundationObject() -> Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let b):
            return NSNumber(value: b)
        case .int(let i):
            return NSNumber(value: i)
        case .double(let d):
            return NSNumber(value: d)
        case .string(let s):
            return s
        case .array(let arr):
            return arr.map { $0.toFoundationObject() }
        case .object(let dict):
            var out: [String: Any] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = v.toFoundationObject()
            }
            return out
        }
    }

    public static func fromFoundationObject(_ any: Any) throws -> JSONValue {
        if any is NSNull {
            return .null
        }
        if let s = any as? String {
            return .string(s)
        }
        if let num = any as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            if CFNumberIsFloatType(num) {
                return .double(num.doubleValue)
            }
            return .int(num.int64Value)
        }
        if let arr = any as? [Any] {
            return .array(try arr.map { try fromFoundationObject($0) })
        }
        if let dict = any as? [String: Any] {
            var out: [String: JSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = try fromFoundationObject(v)
            }
            return .object(out)
        }
        throw JSONValueError.unsupportedType(String(describing: type(of: any)))
    }
}

// MARK: - Codable & Literal Conformances

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else if let d = try? container.decode(Double.self) {
            // Note: For exact int-vs-float preservation on disk, VaultCrypto uses `JSONValue.parseData`.
            // In generic Codable fallback, preserve integral values without fractional components when exact.
            if d.isFinite, d.rounded(.towardZero) == d, d >= Double(Int64.min), d < Double(Int64.max) {
                self = .int(Int64(d))
            } else {
                self = .double(d)
            }
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid JSONValue")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }
}

extension JSONValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}
extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}
extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int64) { self = .int(value) }
}
extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .double(value) }
}
extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}
extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}
extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        var dict: [String: JSONValue] = [:]
        for (k, v) in elements { dict[k] = v }
        self = .object(dict)
    }
}

// MARK: - Canonical JSON Encoder (Matches Python `json.dumps(..., ensure_ascii=False, sort_keys=True, separators=(",", ":"))`)

public enum CanonicalJSON {
    public static func encode(_ value: JSONValue, sortKeys: Bool = true) -> String {
        var out = String()
        out.reserveCapacity(256)
        append(value, to: &out, sortKeys: sortKeys)
        return out
    }

    public static func encodeObject(_ dict: [String: JSONValue], sortKeys: Bool = true) -> String {
        encode(.object(dict), sortKeys: sortKeys)
    }

    private static func append(_ value: JSONValue, to out: inout String, sortKeys: Bool) {
        switch value {
        case .null:
            out.append("null")
        case .bool(let b):
            out.append(b ? "true" : "false")
        case .int(let i):
            out.append(String(i))
        case .double(let d):
            out.append(formatDouble(d))
        case .string(let s):
            appendEscapedString(s, to: &out)
        case .array(let arr):
            out.append("[")
            for (idx, item) in arr.enumerated() {
                if idx > 0 { out.append(",") }
                append(item, to: &out, sortKeys: sortKeys)
            }
            out.append("]")
        case .object(let dict):
            out.append("{")
            if sortKeys {
                let sortedKeys = dict.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
                for (idx, k) in sortedKeys.enumerated() {
                    if idx > 0 { out.append(",") }
                    appendEscapedString(k, to: &out)
                    out.append(":")
                    append(dict[k]!, to: &out, sortKeys: true)
                }
            } else {
                var first = true
                for (k, v) in dict {
                    if !first { out.append(",") }
                    first = false
                    appendEscapedString(k, to: &out)
                    out.append(":")
                    append(v, to: &out, sortKeys: false)
                }
            }
            out.append("}")
        }
    }

    internal static func encodePretty(_ value: JSONValue, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        let innerPad = String(repeating: "  ", count: indent + 1)
        switch value {
        case .null, .bool, .int, .double, .string:
            return encode(value, sortKeys: true)
        case .array(let arr):
            if arr.isEmpty { return "[]" }
            let items = arr.map { "\(innerPad)\(encodePretty($0, indent: indent + 1))" }.joined(separator: ",\n")
            return "[\n\(items)\n\(pad)]"
        case .object(let dict):
            if dict.isEmpty { return "{}" }
            let keys = dict.keys.sorted()
            let lines = keys.map { k -> String in
                var keyEsc = ""
                appendEscapedString(k, to: &keyEsc)
                return "\(innerPad)\(keyEsc): \(encodePretty(dict[k]!, indent: indent + 1))"
            }.joined(separator: ",\n")
            return "{\n\(lines)\n\(pad)}"
        }
    }

    private static func formatDouble(_ d: Double) -> String {
        guard d.isFinite else { return "null" }
        // Normalize -0.0 -> 0.0 when appropriate, preserving ".0" for floats just like Python/Kotlin
        let clean = (d == 0.0) ? 0.0 : d
        let s = String(clean)
        if !s.contains(".") && !s.contains("e") && !s.contains("E") {
            return s + ".0"
        }
        return s
    }

    /// RFC 8259 minimal UTF-8 string escaping. NEVER escapes forward slash `/`!
    public static func appendEscapedString(_ s: String, to out: inout String) {
        out.append("\"")
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00...0x1F:
                let hex = String(scalar.value, radix: 16, uppercase: false)
                let padded = String(repeating: "0", count: max(0, 4 - hex.count)) + hex
                out.append("\\u\(padded)")
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
    }
}

// MARK: - Strict Lossless UTF-8 JSON Parser

private struct UTF8JSONParser {
    let bytes: [UInt8]
    var pos: Int = 0

    mutating func parseRoot() throws -> JSONValue {
        // Skip optional UTF-8 BOM
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            pos = 3
        }
        skipWhitespace()
        let val = try parseValue(depth: 0)
        skipWhitespace()
        guard pos == bytes.count else {
            throw JSONValueError.syntaxError("unexpected trailing bytes at \(pos)")
        }
        return val
    }

    private mutating func skipWhitespace() {
        while pos < bytes.count {
            let b = bytes[pos]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                pos += 1
            } else {
                break
            }
        }
    }

    private mutating func parseValue(depth: Int) throws -> JSONValue {
        guard depth < 128 else { throw JSONValueError.syntaxError("maximum nesting depth exceeded") }
        skipWhitespace()
        guard pos < bytes.count else { throw JSONValueError.syntaxError("unexpected end of input") }
        switch bytes[pos] {
        case 0x7B: return try parseObject(depth: depth + 1) // '{'
        case 0x5B: return try parseArray(depth: depth + 1)  // '['
        case 0x22: return .string(try parseString())        // '"'
        case 0x74:                                          // 'true'
            try expectLiteral([0x74, 0x72, 0x75, 0x65])
            return .bool(true)
        case 0x66:                                          // 'false'
            try expectLiteral([0x66, 0x61, 0x6C, 0x73, 0x65])
            return .bool(false)
        case 0x6E:                                          // 'null'
            try expectLiteral([0x6E, 0x75, 0x6C, 0x6C])
            return .null
        case 0x2D, 0x30...0x39:                             // '-' or '0'..'9'
            return try parseNumber()
        default:
            throw JSONValueError.syntaxError("unexpected byte 0x\(String(bytes[pos], radix: 16)) at \(pos)")
        }
    }

    private mutating func expectLiteral(_ expected: [UInt8]) throws {
        guard pos + expected.count <= bytes.count else {
            throw JSONValueError.syntaxError("truncated literal at \(pos)")
        }
        for i in 0..<expected.count {
            if bytes[pos + i] != expected[i] {
                throw JSONValueError.syntaxError("invalid literal at \(pos)")
            }
        }
        pos += expected.count
    }

    private mutating func parseObject(depth: Int) throws -> JSONValue {
        pos += 1 // consume '{'
        skipWhitespace()
        var dict: [String: JSONValue] = [:]
        if pos < bytes.count && bytes[pos] == 0x7D {
            pos += 1
            return .object(dict)
        }
        while true {
            skipWhitespace()
            guard pos < bytes.count && bytes[pos] == 0x22 else {
                throw JSONValueError.syntaxError("expected object key at \(pos)")
            }
            let key = try parseString()
            skipWhitespace()
            guard pos < bytes.count && bytes[pos] == 0x3A else {
                throw JSONValueError.syntaxError("expected ':' at \(pos)")
            }
            pos += 1
            let val = try parseValue(depth: depth)
            dict[key] = val
            skipWhitespace()
            guard pos < bytes.count else { throw JSONValueError.syntaxError("unterminated object") }
            if bytes[pos] == 0x7D {
                pos += 1
                return .object(dict)
            }
            guard bytes[pos] == 0x2C else {
                throw JSONValueError.syntaxError("expected ',' or '}' at \(pos)")
            }
            pos += 1
        }
    }

    private mutating func parseArray(depth: Int) throws -> JSONValue {
        pos += 1 // consume '['
        skipWhitespace()
        var arr: [JSONValue] = []
        if pos < bytes.count && bytes[pos] == 0x5D {
            pos += 1
            return .array(arr)
        }
        while true {
            let val = try parseValue(depth: depth)
            arr.append(val)
            skipWhitespace()
            guard pos < bytes.count else { throw JSONValueError.syntaxError("unterminated array") }
            if bytes[pos] == 0x5D {
                pos += 1
                return .array(arr)
            }
            guard bytes[pos] == 0x2C else {
                throw JSONValueError.syntaxError("expected ',' or ']' at \(pos)")
            }
            pos += 1
        }
    }

    private mutating func parseString() throws -> String {
        pos += 1 // consume '"'
        var utf8Out: [UInt8] = []
        utf8Out.reserveCapacity(32)
        while pos < bytes.count {
            let b = bytes[pos]
            if b == 0x22 { // '"'
                pos += 1
                guard let str = String(bytes: utf8Out, encoding: .utf8) else {
                    throw JSONValueError.invalidUTF8
                }
                return str
            }
            if b == 0x5C { // '\'
                pos += 1
                guard pos < bytes.count else { throw JSONValueError.syntaxError("truncated escape") }
                let esc = bytes[pos]
                pos += 1
                switch esc {
                case 0x22: utf8Out.append(0x22)
                case 0x5C: utf8Out.append(0x5C)
                case 0x2F: utf8Out.append(0x2F)
                case 0x62: utf8Out.append(0x08)
                case 0x66: utf8Out.append(0x0C)
                case 0x6E: utf8Out.append(0x0A)
                case 0x72: utf8Out.append(0x0D)
                case 0x74: utf8Out.append(0x09)
                case 0x75:
                    let codeUnit = try readHex4()
                    if (0xD800...0xDBFF).contains(codeUnit) {
                        guard pos + 2 <= bytes.count, bytes[pos] == 0x5C, bytes[pos + 1] == 0x75 else {
                            throw JSONValueError.syntaxError("unpaired UTF-16 high surrogate")
                        }
                        pos += 2
                        let low = try readHex4()
                        guard (0xDC00...0xDFFF).contains(low) else {
                            throw JSONValueError.syntaxError("invalid UTF-16 low surrogate")
                        }
                        let combined = 0x10000 + ((UInt32(codeUnit - 0xD800) << 10) | UInt32(low - 0xDC00))
                        guard let scalar = UnicodeScalar(combined) else {
                            throw JSONValueError.syntaxError("invalid Unicode scalar")
                        }
                        for u in String(scalar).utf8 { utf8Out.append(u) }
                    } else if (0xDC00...0xDFFF).contains(codeUnit) {
                        throw JSONValueError.syntaxError("unexpected UTF-16 low surrogate")
                    } else if let scalar = UnicodeScalar(UInt32(codeUnit)) {
                        for u in String(scalar).utf8 { utf8Out.append(u) }
                    }
                default:
                    throw JSONValueError.syntaxError("invalid escape sequence")
                }
            } else if b < 0x20 {
                throw JSONValueError.syntaxError("unescaped control character in string")
            } else {
                utf8Out.append(b)
                pos += 1
            }
        }
        throw JSONValueError.syntaxError("unterminated string")
    }

    private mutating func readHex4() throws -> UInt16 {
        guard pos + 4 <= bytes.count else { throw JSONValueError.syntaxError("truncated \\u escape") }
        var val: UInt16 = 0
        for i in 0..<4 {
            let c = bytes[pos + i]
            let digit: UInt16
            switch c {
            case 0x30...0x39: digit = UInt16(c - 0x30)
            case 0x41...0x46: digit = UInt16(c - 0x41 + 10)
            case 0x61...0x66: digit = UInt16(c - 0x61 + 10)
            default: throw JSONValueError.syntaxError("invalid hex digit in \\u escape")
            }
            val = (val << 4) | digit
        }
        pos += 4
        return val
    }

    private mutating func parseNumber() throws -> JSONValue {
        let start = pos
        var isFloat = false
        if bytes[pos] == 0x2D { pos += 1 }
        guard pos < bytes.count && (0x30...0x39).contains(bytes[pos]) else {
            throw JSONValueError.syntaxError("invalid number at \(start)")
        }
        if bytes[pos] == 0x30 {
            pos += 1
        } else {
            while pos < bytes.count && (0x30...0x39).contains(bytes[pos]) { pos += 1 }
        }
        if pos < bytes.count && bytes[pos] == 0x2E {
            isFloat = true
            pos += 1
            guard pos < bytes.count && (0x30...0x39).contains(bytes[pos]) else {
                throw JSONValueError.syntaxError("invalid fraction in number at \(start)")
            }
            while pos < bytes.count && (0x30...0x39).contains(bytes[pos]) { pos += 1 }
        }
        if pos < bytes.count && (bytes[pos] == 0x65 || bytes[pos] == 0x45) {
            isFloat = true
            pos += 1
            if pos < bytes.count && (bytes[pos] == 0x2B || bytes[pos] == 0x2D) { pos += 1 }
            guard pos < bytes.count && (0x30...0x39).contains(bytes[pos]) else {
                throw JSONValueError.syntaxError("invalid exponent in number at \(start)")
            }
            while pos < bytes.count && (0x30...0x39).contains(bytes[pos]) { pos += 1 }
        }
        let token = String(decoding: bytes[start..<pos], as: UTF8.self)
        if !isFloat, let i64 = Int64(token) {
            return .int(i64)
        }
        guard let dbl = Double(token), dbl.isFinite else {
            throw JSONValueError.syntaxError("number out of range: \(token)")
        }
        return .double(dbl)
    }
}
