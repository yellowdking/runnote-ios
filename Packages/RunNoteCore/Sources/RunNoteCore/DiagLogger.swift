import Foundation

/// Thread-safe, zero-PII ring buffer logger for local diagnostics export (`v3.5.0`).
public final class DiagLogger: @unchecked Sendable {
    public static let defaultCapacity: Int = 200
    public static let shared = DiagLogger()

    public struct Entry: Codable, Sendable, Equatable {
        public let timestamp: String
        public let domain: String
        public let code: String
        public let stage: String
        public let ok: Bool
        public let durationMs: Int
        public let detail: String

        public init(
            timestamp: String,
            domain: String,
            code: String,
            stage: String,
            ok: Bool = true,
            durationMs: Int = 0,
            detail: String = ""
        ) {
            self.timestamp = timestamp
            self.domain = domain
            self.code = code
            self.stage = stage
            self.ok = ok
            self.durationMs = max(0, durationMs)
            self.detail = detail
        }
    }

    public struct ExportPayload: Codable, Sendable, Equatable {
        public let appVersion: String
        public let count: Int
        public let entries: [Entry]
        public let exportedAt: String
        public let platform: String

        public init(
            appVersion: String,
            exportedAt: String,
            platform: String = "ios",
            count: Int,
            entries: [Entry]
        ) {
            self.appVersion = appVersion
            self.exportedAt = exportedAt
            self.platform = platform
            self.count = count
            self.entries = entries
        }
    }

    private static let synctoolUriRegex = try! NSRegularExpression(
        pattern: #"synctool://[^\s"'`<>|]+"#,
        options: [.caseInsensitive]
    )
    private static let bearerRegex = try! NSRegularExpression(
        pattern: #"bearer\s+[^\s"'`<>|,;)]+"#,
        options: [.caseInsensitive]
    )
    private static let fileUrlRegex = try! NSRegularExpression(
        pattern: #"file://[^\s"'`<>|,;)]+"#,
        options: [.caseInsensitive]
    )
    private static let windowsPathRegex = try! NSRegularExpression(
        pattern: #"\b[A-Za-z]:[\\/][^\s"'`<>|,;)]+"#
    )
    private static let unixPathRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_:])/(?:private/var|var|Users|Volumes|Library|System|Applications|tmp|etc|opt|home|root|mnt|proc|dev)(?:/[^\s"'`<>|,;)]*)*"#
    )
    private static let ipv4Regex = try! NSRegularExpression(
        pattern: #"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?\b"#
    )
    private static let ipv6BracketRegex = try! NSRegularExpression(
        pattern: #"\[[0-9a-fA-F:]{2,}\](?::\d{1,5})?"#
    )
    private static let hexTokenRegex = try! NSRegularExpression(
        pattern: #"\b[0-9a-fA-F]{24,}\b"#
    )
    private static let opaqueTokenRegex = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9_-]{32,}"#
    )

    public let capacity: Int
    private let lock = NSLock()
    private var ring: [Entry?]
    private var head: Int = 0
    private var storedCount: Int = 0

    public init(capacity: Int = DiagLogger.defaultCapacity) {
        let cap = max(1, capacity)
        self.capacity = cap
        self.ring = Array(repeating: nil, count: cap)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedCount
    }

    public func clear() {
        lock.lock()
        for i in 0..<ring.count {
            ring[i] = nil
        }
        head = 0
        storedCount = 0
        lock.unlock()
    }

    public func record(
        domain: String,
        code: String,
        stage: String,
        ok: Bool = true,
        durationMs: Int = 0,
        detail: String = ""
    ) {
        let entry = Entry(
            timestamp: NoteCodec.utcNowIso(),
            domain: Self.sanitizeTag(domain, fallback: "app"),
            code: Self.sanitizeTag(code, fallback: ok ? "OK" : "ERR"),
            stage: Self.sanitizeTag(stage, fallback: "op"),
            ok: ok,
            durationMs: max(0, durationMs),
            detail: String(Self.redact(detail).prefix(512))
        )

        lock.lock()
        if storedCount < capacity {
            let writeIdx = (head + storedCount) % capacity
            ring[writeIdx] = entry
            storedCount += 1
        } else {
            ring[head] = entry
            head = (head + 1) % capacity
        }
        lock.unlock()
    }

    public func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        guard storedCount > 0 else { return [] }
        var out: [Entry] = []
        out.reserveCapacity(storedCount)
        for offset in 0..<storedCount {
            let idx = (head + offset) % capacity
            if let item = ring[idx] {
                out.append(item)
            }
        }
        return out
    }

    public func exportJSON(appVersion: String = "3.5.0") -> String {
        let items = snapshot()
        let cleanVer = appVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = ExportPayload(
            appVersion: cleanVer.isEmpty ? "3.5.0" : Self.sanitizeVersion(cleanVer),
            exportedAt: NoteCodec.utcNowIso(),
            platform: "ios",
            count: items.count,
            entries: items
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8) else {
            return "{\"appVersion\":\"3.5.0\",\"count\":0,\"entries\":[]}"
        }
        return json
    }

    public static func redact(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var out = OcrClient.redactBuiltinOcr(trimmed)
        out = VoiceClient.redactBuiltinVoice(out)

        out = replaceRegex(synctoolUriRegex, in: out, with: "[REDACTED]")
        out = replaceRegex(bearerRegex, in: out, with: "Bearer [REDACTED]")
        out = replaceRegex(fileUrlRegex, in: out, with: "[PATH]")
        out = replaceRegex(windowsPathRegex, in: out, with: "[PATH]")
        out = replaceRegex(unixPathRegex, in: out, with: "[PATH]")
        out = replaceRegex(ipv6BracketRegex, in: out, with: "[IP]")
        out = replaceRegex(ipv4Regex, in: out, with: "[IP]")
        out = SyncBridge.redactSecrets(out)
        out = replaceRegex(hexTokenRegex, in: out, with: "[REDACTED]")
        out = replaceRegex(opaqueTokenRegex, in: out, with: "[REDACTED]")
        return out
    }

    private static func sanitizeTag(_ raw: String, fallback: String) -> String {
        let clean = redact(raw)
        return clean.isEmpty ? fallback : String(clean.prefix(64))
    }

    private static func sanitizeVersion(_ raw: String) -> String {
        var allowed = ""
        allowed.reserveCapacity(raw.count)
        for ch in raw.prefix(32) {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "-" || ch == "+") {
                allowed.append(ch)
            }
        }
        return allowed.isEmpty ? "3.5.0" : allowed
    }

    private static func replaceRegex(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
