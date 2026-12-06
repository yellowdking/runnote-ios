import CryptoKit
import Foundation
import Security

public let defaultVoicePort: Int = 18630

public let supportedTranslateLangs: [(key: String, label: String)] = [
    ("zh", "中文"),
    ("en", "英语"),
    ("ja", "日语"),
    ("ko", "韩语"),
]

public struct VoiceConfig: Codable, Sendable, Equatable {
    public var mode: String
    public var host: String
    public var port: Int

    public var configured: Bool {
        let m = RelayGate.normalizeMode(mode)
        if m == RelayGate.modeOffline {
            return true
        }
        if m == RelayGate.modeCustom {
            return !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if m == RelayGate.modeBuiltinCn {
            return VoiceClient.hasBuiltinVoice
        }
        return false
    }

    public var statusText: String {
        RelayGate.statusLabel(mode: mode, customEndpoint: host)
    }

    public init(mode: String = "builtin", host: String = "", port: Int = defaultVoicePort) {
        let cleanMode = RelayGate.normalizeMode(mode)
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.mode = cleanMode
        self.host = VoiceClient.isBuiltinVoiceHost(cleanHost) ? "" : cleanHost
        self.port = (1...65535).contains(port) ? port : defaultVoicePort
    }

    enum CodingKeys: String, CodingKey {
        case mode, host, port
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawHost = (try? c.decodeIfPresent(String.self, forKey: .host))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let safeHost = VoiceClient.isBuiltinVoiceHost(rawHost) ? "" : rawHost
        let rawMode = (try? c.decodeIfPresent(String.self, forKey: .mode))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let resolvedMode: String
        if RelayGate.supportedModes.contains(rawMode) {
            resolvedMode = (rawMode == RelayGate.modeCustom && VoiceClient.isBuiltinVoiceHost(rawHost)) ? RelayGate.modeBuiltin : rawMode
        } else {
            resolvedMode = safeHost.isEmpty ? RelayGate.modeBuiltin : RelayGate.modeCustom
        }
        let rawPort = (try? c.decodeIfPresent(Int.self, forKey: .port)) ?? defaultVoicePort
        self.mode = resolvedMode
        self.host = safeHost
        self.port = (1...65535).contains(rawPort) ? rawPort : defaultVoicePort
    }
}

public struct VoiceSegment: Codable, Sendable, Equatable, Identifiable {
    public var id: String { assetId }
    public var assetId: String
    public var mime: String
    public var durationMs: Int64
    public var createdAt: String

    public init(assetId: String, mime: String = "audio/mp4", durationMs: Int64 = 0, createdAt: String = "") {
        self.assetId = assetId.lowercased()
        self.mime = mime
        self.durationMs = max(0, durationMs)
        self.createdAt = createdAt
    }
}

public struct TranscriptSegment: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(startMs)-\(endMs)-\(text.prefix(12))" }
    public var startMs: Int64
    public var endMs: Int64
    public var text: String

    public init(startMs: Int64 = 0, endMs: Int64 = 0, text: String = "") {
        self.startMs = max(0, startMs)
        self.endMs = max(self.startMs, endMs)
        self.text = text
    }
}

public struct VoiceTranslation: Codable, Sendable, Equatable {
    public var targetLang: String
    public var text: String

    public init(targetLang: String = "en", text: String = "") {
        self.targetLang = targetLang
        self.text = text
    }
}

public struct VoiceAnnotation: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var timestampMs: Int64
    public var text: String
    public var createdAt: String

    public init(id: String, timestampMs: Int64 = 0, text: String = "", createdAt: String = "") {
        self.id = id
        self.timestampMs = max(0, timestampMs)
        self.text = text
        self.createdAt = createdAt
    }
}

public struct VoiceClipData: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var segments: [VoiceSegment]
    public var durationMs: Int64
    public var transcript: String
    public var transcriptSegments: [TranscriptSegment]
    public var translation: VoiceTranslation?
    public var annotations: [VoiceAnnotation]
    public var summaryNote: String

    public init(
        id: String = "voice",
        title: String = "语音片段",
        segments: [VoiceSegment] = [],
        durationMs: Int64 = 0,
        transcript: String = "",
        transcriptSegments: [TranscriptSegment] = [],
        translation: VoiceTranslation? = nil,
        annotations: [VoiceAnnotation] = [],
        summaryNote: String = ""
    ) {
        self.id = id
        self.title = title
        self.segments = segments
        self.durationMs = max(0, durationMs)
        self.transcript = transcript
        self.transcriptSegments = transcriptSegments
        self.translation = translation
        self.annotations = annotations
        self.summaryNote = summaryNote
    }
}

public func formatAudioDurationMs(_ ms: Int64) -> String {
    let totalSec = max(0, ms) / 1000
    let h = totalSec / 3600
    let m = (totalSec % 3600) / 60
    let s = totalSec % 60
    if h > 0 {
        return String(format: "%lld:%02lld:%02lld", h, m, s)
    }
    return String(format: "%02lld:%02lld", m, s)
}

public func parseVoiceNoteContent(_ content: [String: JSONValue]) -> VoiceClipData {
    var segs: [VoiceSegment] = []
    if let rawSegs = content["segments"]?.arrayValue {
        for item in rawSegs {
            guard let obj = item.objectValue else { continue }
            let aid = (obj["assetId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard NoteCodec.isValidAssetId(aid) else { continue }
            let mime = (obj["mime"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let dur = Int64(obj["durationMs"]?.doubleValue ?? Double(obj["durationMs"]?.intValue ?? 0))
            let created = (obj["createdAt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            segs.append(VoiceSegment(assetId: aid, mime: mime.isEmpty ? "audio/mp4" : mime, durationMs: max(0, dur), createdAt: created))
        }
    }
    let rawDur = Int64(content["durationMs"]?.doubleValue ?? Double(content["durationMs"]?.intValue ?? 0))
    let sumDur = segs.reduce(Int64(0)) { $0 + $1.durationMs }
    let totalDur = rawDur > 0 ? rawDur : sumDur

    let transcript = content["transcript"]?.stringValue ?? ""
    var tSegs: [TranscriptSegment] = []
    if let rawTSegs = content["transcriptSegments"]?.arrayValue {
        for item in rawTSegs {
            guard let obj = item.objectValue else { continue }
            let txt = (obj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { continue }
            let st = Int64(obj["startMs"]?.doubleValue ?? Double(obj["startMs"]?.intValue ?? 0))
            let ed = Int64(obj["endMs"]?.doubleValue ?? Double(obj["endMs"]?.intValue ?? Int(st)))
            tSegs.append(TranscriptSegment(startMs: max(0, st), endMs: max(st, ed), text: txt))
        }
    }

    var translation: VoiceTranslation?
    if let trObj = content["translation"]?.objectValue {
        let tText = (trObj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tLang = (trObj["targetLang"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !tText.isEmpty {
            translation = VoiceTranslation(targetLang: tLang.isEmpty ? "en" : tLang, text: tText)
        }
    }

    var anns: [VoiceAnnotation] = []
    if let rawAnns = content["annotations"]?.arrayValue {
        for item in rawAnns {
            guard let obj = item.objectValue else { continue }
            let txt = (obj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { continue }
            let rawId = (obj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let id = rawId.isEmpty ? "ann-\(UUID().uuidString.prefix(8).lowercased())" : rawId
            let ts = Int64(obj["timestampMs"]?.doubleValue ?? Double(obj["timestampMs"]?.intValue ?? 0))
            let created = (obj["createdAt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            anns.append(VoiceAnnotation(id: id, timestampMs: max(0, ts), text: txt, createdAt: created))
        }
    }
    anns.sort { $0.timestampMs < $1.timestampMs }

    let summaryNote = content["summaryNote"]?.stringValue ?? ""
    let clipId = (content["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let clipTitle = (content["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return VoiceClipData(
        id: clipId.isEmpty ? "voice" : clipId,
        title: clipTitle.isEmpty ? "语音片段" : clipTitle,
        segments: segs,
        durationMs: max(0, totalDur),
        transcript: transcript,
        transcriptSegments: tSegs,
        translation: translation,
        annotations: anns,
        summaryNote: summaryNote
    )
}

public func encodeVoiceNoteContent(_ data: VoiceClipData, includeClipMeta: Bool = false) -> [String: JSONValue] {
    var out: [String: JSONValue] = [:]
    if includeClipMeta {
        out["id"] = .string(data.id)
        if !data.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out["title"] = .string(data.title)
        }
    }
    out["segments"] = .array(data.segments.map { seg in
        var obj: [String: JSONValue] = [
            "assetId": .string(seg.assetId.lowercased()),
            "mime": .string(seg.mime),
            "durationMs": .int(seg.durationMs),
        ]
        if !seg.createdAt.isEmpty { obj["createdAt"] = .string(seg.createdAt) }
        return .object(obj)
    })
    let sumDur = data.segments.reduce(Int64(0)) { $0 + $1.durationMs }
    out["durationMs"] = .int(data.durationMs > 0 ? data.durationMs : sumDur)
    out["transcript"] = .string(data.transcript)
    out["transcriptSegments"] = .array(data.transcriptSegments.map { ts in
        .object([
            "startMs": .int(ts.startMs),
            "endMs": .int(ts.endMs),
            "text": .string(ts.text),
        ])
    })
    if let tr = data.translation, !tr.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        out["translation"] = .object([
            "targetLang": .string(tr.targetLang),
            "text": .string(tr.text),
        ])
    } else {
        out["translation"] = .null
    }
    let sortedAnns = data.annotations.sorted { $0.timestampMs < $1.timestampMs }
    out["annotations"] = .array(sortedAnns.map { ann in
        var obj: [String: JSONValue] = [
            "id": .string(ann.id),
            "timestampMs": .int(ann.timestampMs),
            "text": .string(ann.text),
        ]
        if !ann.createdAt.isEmpty { obj["createdAt"] = .string(ann.createdAt) }
        return .object(obj)
    })
    out["summaryNote"] = .string(data.summaryNote)
    return out
}

public func parseTextVoiceClips(_ content: [String: JSONValue]) -> [VoiceClipData] {
    guard let arr = content["voiceClips"]?.arrayValue else { return [] }
    var out: [VoiceClipData] = []
    for item in arr {
        guard let obj = item.objectValue else { continue }
        let id = (obj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, NoteCodec.isValidSafeId(id) else { continue }
        var parsed = parseVoiceNoteContent(obj)
        parsed.id = id
        out.append(parsed)
    }
    return out
}

/// Stateless `VHP-v1` speech transcription & 4-language translation client.
public enum VoiceClient {
    public static let defaultPort: Int = defaultVoicePort
    public static let maxAudioUploadBytes: Int = 50 * 1024 * 1024
    public static let maxResponseBytes: Int = 16 * 1024 * 1024
    public static let deployCommand: String =
        "# 1. 启动语音与翻译服务（放行 TCP 18630）\n" +
        "docker run -d --name voice-hub --restart unless-stopped -p 18630:18630 -v voice-models:/opt/voice-hub/models ghcr.io/yellowdking/voice-hub:latest\n\n" +
        "# 2. 验证服务状态\n" +
        "curl http://127.0.0.1:18630/health"

    internal static let vhpVersion = "VHP-v1"
    internal static let vhpProtocolKey = Data("voice-hub-protocol-v1:7d3e9a2c5f1b8046c2e8a4d9f3106b72".utf8)
    public static let clientId = "runnote/3.2"
    private static let userAgent = "RunNote-iOS/3.2"
    private static let builtinAppId = Data("com.yellowdking.runnote".utf8)
    private static let builtinDomain = Data("runnote:builtin-voice:v1".utf8)
    private static let builtinSealedHex = "0b72e6ea33ea15bb691cb4e1f9a071108fac6b"

    public struct PingResult: Sendable, Equatable {
        public let ok: Bool
        public let latencyMs: Int
        public let statusText: String
        public let error: String
        public let code: String

        public init(ok: Bool, latencyMs: Int = 0, statusText: String = "", error: String = "", code: String = "") {
            self.ok = ok
            self.latencyMs = latencyMs
            self.statusText = statusText
            self.error = error
            self.code = code
        }
    }

    public struct TranscribeResult: Sendable, Equatable {
        public let ok: Bool
        public let text: String
        public let segments: [TranscriptSegment]
        public let durationSec: Double
        public let error: String
        public let code: String

        public init(
            ok: Bool,
            text: String = "",
            segments: [TranscriptSegment] = [],
            durationSec: Double = 0.0,
            error: String = "",
            code: String = ""
        ) {
            self.ok = ok
            self.text = text
            self.segments = segments
            self.durationSec = durationSec
            self.error = error
            self.code = code
        }
    }

    public struct TranslateResult: Sendable, Equatable {
        public let ok: Bool
        public let text: String
        public let sourceLang: String
        public let targetLang: String
        public let error: String
        public let code: String

        public init(
            ok: Bool,
            text: String = "",
            sourceLang: String = "auto",
            targetLang: String = "en",
            error: String = "",
            code: String = ""
        ) {
            self.ok = ok
            self.text = text
            self.sourceLang = sourceLang
            self.targetLang = targetLang
            self.error = error
            self.code = code
        }
    }

    public struct ParsedEndpoint: Sendable, Equatable {
        public let host: String
        public let port: Int
        public let scheme: String
        public let baseUrl: String
    }

    private struct CachedSession: Sendable {
        let ticket: String
        let sessionKey: String
        let expiresAtUptime: TimeInterval
        let expiresAtWall: Date
        let clockOffsetSec: TimeInterval
    }

    internal static func clampClockOffset(_ rawOffset: TimeInterval) -> TimeInterval {
        guard rawOffset.isFinite else { return 0.0 }
        return min(max(rawOffset, -86_400.0), 86_400.0)
    }

    internal static func safeTimestampInt64(
        nowWall: TimeInterval = Date().timeIntervalSince1970,
        offsetSec: TimeInterval
    ) -> Int64 {
        let base = nowWall.isFinite ? nowWall : Date().timeIntervalSince1970
        let sum = base + clampClockOffset(offsetSec)
        guard sum.isFinite else { return Int64(Date().timeIntervalSince1970) }
        let clamped = min(max(sum, 0.0), Double(Int64.max - 1024))
        return Int64(clamped)
    }

    private final class SessionStore: @unchecked Sendable {
        private let lock = NSLock()
        private var sessions: [String: CachedSession] = [:]
        private var offsets: [String: TimeInterval] = [:]

        func get(baseUrl: String) -> CachedSession? {
            let nowUptime = ProcessInfo.processInfo.systemUptime
            let nowWall = Date()
            lock.lock()
            defer { lock.unlock() }
            guard let s = sessions[baseUrl],
                  (s.expiresAtUptime - nowUptime) > 45.0,
                  s.expiresAtWall.timeIntervalSince(nowWall) > 45.0 else {
                return nil
            }
            return s
        }

        func put(baseUrl: String, session: CachedSession) {
            let clamped = VoiceClient.clampClockOffset(session.clockOffsetSec)
            let normalized = CachedSession(
                ticket: session.ticket,
                sessionKey: session.sessionKey,
                expiresAtUptime: session.expiresAtUptime,
                expiresAtWall: session.expiresAtWall,
                clockOffsetSec: clamped
            )
            lock.lock()
            sessions[baseUrl] = normalized
            offsets[baseUrl] = clamped
            lock.unlock()
        }

        func remove(baseUrl: String) {
            lock.lock()
            sessions.removeValue(forKey: baseUrl)
            lock.unlock()
        }

        func offset(baseUrl: String) -> TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return offsets[baseUrl] ?? 0.0
        }

        func setOffset(baseUrl: String, offset: TimeInterval) {
            let clamped = VoiceClient.clampClockOffset(offset)
            lock.lock()
            offsets[baseUrl] = clamped
            lock.unlock()
        }

        func clear() {
            lock.lock()
            sessions.removeAll()
            offsets.removeAll()
            lock.unlock()
        }
    }

    private static let store = SessionStore()
    private static let safeHostRegex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9._-]+$"#)

    private static let urlSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 180
        cfg.timeoutIntervalForResource = 240
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        return URLSession(configuration: cfg, delegate: NoRedirectSessionDelegate.shared, delegateQueue: nil)
    }()

    private static func fetchBoundedData(for req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await urlSession.data(for: req, delegate: NoRedirectSessionDelegate.shared)
        guard let http = resp as? HTTPURLResponse else {
            throw VaultError.ioError("连接失败")
        }
        if (300..<400).contains(http.statusCode) {
            throw VaultError.ioError("服务重定向已拦截")
        }
        if http.expectedContentLength > Int64(maxResponseBytes) || data.count > maxResponseBytes {
            throw VaultError.ioError("响应数据过大")
        }
        return (data, http)
    }

    public static func clearSessionCache() {
        store.clear()
    }

    private static func hexDecode(_ hex: String) -> [UInt8]? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        func val(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: return b - 48
            case 65...70: return b - 55
            case 97...102: return b - 87
            default: return nil
            }
        }
        var idx = 0
        while idx < chars.count {
            guard let hi = val(chars[idx]), let lo = val(chars[idx + 1]) else { return nil }
            out.append((hi << 4) | lo)
            idx += 2
        }
        return out
    }

    private static func hexEncode(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8](repeating: 0, count: data.count * 2)
        for (i, b) in data.enumerated() {
            out[i * 2] = digits[Int(b >> 4)]
            out[i * 2 + 1] = digits[Int(b & 0x0F)]
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func randomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return hexEncode(Data(bytes))
    }

    public static func unsealBuiltinEndpoint() -> (host: String, port: Int) {
        guard let raw = hexDecode(builtinSealedHex.trimmingCharacters(in: .whitespacesAndNewlines)), !raw.isEmpty else {
            return ("", defaultPort)
        }
        var stream = Data()
        var ctr: UInt32 = 0
        let symKey = SymmetricKey(data: builtinAppId)
        while stream.count < raw.count {
            var ctrBE = ctr.bigEndian
            var msg = Data(builtinDomain)
            Swift.withUnsafeBytes(of: &ctrBE) { msg.append(contentsOf: $0) }
            let mac = HMAC<SHA256>.authenticationCode(for: msg, using: symKey)
            stream.append(contentsOf: mac)
            ctr &+= 1
        }
        var unsealed = [UInt8](repeating: 0, count: raw.count)
        for i in 0..<raw.count {
            unsealed[i] = raw[i] ^ stream[i]
        }
        guard let text = String(bytes: unsealed, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let colon = text.lastIndex(of: ":") else {
            return ("", defaultPort)
        }
        let h = String(text[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
        let pStr = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, let p = Int(pStr), (1...65535).contains(p) else {
            return ("", defaultPort)
        }
        return (h, p)
    }

    public static var hasBuiltinVoice: Bool {
        !unsealBuiltinEndpoint().host.isEmpty
    }

    public static func isBuiltinVoiceHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let cand = (try? parseEndpoint(trimmed, port: defaultPort).host.lowercased()) ?? trimmed.lowercased()
        let b = unsealBuiltinEndpoint().host.lowercased()
        return !b.isEmpty && cand == b
    }

    public static func redactBuiltinVoice(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let (bHost, bPort) = unsealBuiltinEndpoint()
        guard !bHost.isEmpty else { return text }
        var out = text
        for tok in [
            "https://\(bHost):\(bPort)",
            "http://\(bHost):\(bPort)",
            "https://\(bHost)",
            "http://\(bHost)",
            "\(bHost):\(bPort)",
            bHost
        ] {
            out = out.replacingOccurrences(of: tok, with: "[已隐藏]")
        }
        return out
    }

    public static func parseEndpoint(_ hostOrUrl: String, port: Int = defaultPort) throws -> ParsedEndpoint {
        let fallbackPort = port == 0 ? defaultPort : port
        guard (1...65535).contains(fallbackPort) else {
            throw VaultError.invalidArgument("服务地址无效")
        }
        var raw = hostOrUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            return ParsedEndpoint(host: "", port: fallbackPort, scheme: "http", baseUrl: "")
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("voicehub://") {
            raw = "http://" + String(raw.dropFirst("voicehub://".count))
        } else if lower.hasPrefix("voicehubs://") {
            raw = "https://" + String(raw.dropFirst("voicehubs://".count))
        } else if !raw.contains("://") {
            if raw.contains(":") && !raw.hasPrefix("[") && raw.filter({ $0 == ":" }).count >= 2 {
                raw = "http://[\(raw)]"
            } else {
                raw = "http://\(raw)"
            }
        }
        guard let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let rawHost = comps.host, !rawHost.isEmpty else {
            throw VaultError.invalidArgument("服务地址无效")
        }
        var cleanHost = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        var in4 = in_addr()
        var in6 = in6_addr()
        let isIp = cleanHost.withCString({ inet_pton(AF_INET, $0, &in4) }) == 1
            || cleanHost.withCString({ inet_pton(AF_INET6, $0, &in6) }) == 1
        if !isIp {
            let range = NSRange(cleanHost.startIndex..<cleanHost.endIndex, in: cleanHost)
            guard cleanHost.count <= 253,
                  safeHostRegex.firstMatch(in: cleanHost, range: range) != nil,
                  !cleanHost.hasPrefix("."),
                  !cleanHost.contains("..") else {
                throw VaultError.invalidArgument("服务地址无效")
            }
            cleanHost = cleanHost.lowercased()
        }
        let effPort = comps.port ?? fallbackPort
        guard (1...65535).contains(effPort) else {
            throw VaultError.invalidArgument("服务地址无效")
        }
        let netlocHost = cleanHost.contains(":") ? "[\(cleanHost)]" : cleanHost
        let baseUrl = "\(scheme)://\(netlocHost):\(effPort)"
        return ParsedEndpoint(host: cleanHost, port: effPort, scheme: scheme, baseUrl: baseUrl)
    }

    public static func computeHandshakeProof(timestamp: Int64, clientNonce: String, clientName: String = clientId) -> String {
        let msg = "\(vhpVersion)|handshake|\(timestamp)|\(clientNonce)|\(clientName)"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: vhpProtocolKey))
        return hexEncode(Data(mac))
    }

    public static func deriveSessionKey(clientNonce: String, serverNonce: String) -> String {
        let msg = "\(vhpVersion)|session|\(clientNonce)|\(serverNonce)"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: vhpProtocolKey))
        return hexEncode(Data(mac))
    }

    public static func signRequest(
        sessionKey: String,
        ts: Int64,
        nonce: String,
        method: String,
        pathWithQuery: String,
        body: Data
    ) -> String {
        let bodySha = hexEncode(Data(SHA256.hash(data: body)))
        let canonical = "\(ts)\n\(nonce)\n\(method.uppercased())\n\(pathWithQuery)\n\(bodySha)"
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data(canonical.utf8),
            using: SymmetricKey(data: Data(sessionKey.utf8))
        )
        return hexEncode(Data(mac))
    }

    private static func performHandshake(baseUrl: String, allowClockRetry: Bool = true) async throws -> CachedSession {
        let curOffset = clampClockOffset(store.offset(baseUrl: baseUrl))
        let ts = safeTimestampInt64(offsetSec: curOffset)
        let clientNonce = randomHex(byteCount: 16)
        let proof = computeHandshakeProof(timestamp: ts, clientNonce: clientNonce, clientName: clientId)
        let payload = CanonicalJSON.encode(.object([
            "ts": .int(ts),
            "client_nonce": .string(clientNonce),
            "client": .string(clientId),
        ]), sortKeys: false)

        guard let url = URL(string: "\(baseUrl)/v1/handshake") else {
            throw VaultError.invalidArgument("服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.httpBody = Data(payload.utf8)
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(vhpVersion, forHTTPHeaderField: "X-VHP-Version")
        req.setValue(proof, forHTTPHeaderField: "X-VHP-Proof")

        let (data, http) = try await fetchBoundedData(for: req)
        let bodyStr = String(decoding: data, as: UTF8.self)
        if http.statusCode == 409 && allowClockRetry {
            let hdrTime = http.value(forHTTPHeaderField: "X-VHP-Server-Time").flatMap(Double.init)
            let jsonTime = (try? JSONValue.parseJSONString(bodyStr))?.objectValue?["server_time"]?.doubleValue
            if let srvTime = hdrTime ?? jsonTime, srvTime.isFinite, srvTime > 0 {
                let delta = clampClockOffset(srvTime - Date().timeIntervalSince1970)
                store.setOffset(baseUrl: baseUrl, offset: delta)
                return try await performHandshake(baseUrl: baseUrl, allowClockRetry: false)
            }
        }
        guard (200...299).contains(http.statusCode),
              let jv = try? JSONValue.parseJSONString(bodyStr),
              let obj = jv.objectValue,
              let ticket = obj["ticket"]?.stringValue, !ticket.isEmpty,
              let serverNonce = obj["server_nonce"]?.stringValue, !serverNonce.isEmpty else {
            throw VaultError.ioError("服务握手失败")
        }
        let rawExp = obj["expires_in"]?.doubleValue ?? 600.0
        let expiresIn = rawExp.isFinite ? min(max(30.0, rawExp), 86_400.0) : 600.0
        var newOffset = curOffset
        if let srvTime = obj["server_time"]?.doubleValue, srvTime.isFinite, srvTime > 0 {
            newOffset = clampClockOffset(srvTime - Date().timeIntervalSince1970)
        }
        let session = CachedSession(
            ticket: ticket,
            sessionKey: deriveSessionKey(clientNonce: clientNonce, serverNonce: serverNonce),
            expiresAtUptime: ProcessInfo.processInfo.systemUptime + expiresIn,
            expiresAtWall: Date().addingTimeInterval(expiresIn),
            clockOffsetSec: newOffset
        )
        store.put(baseUrl: baseUrl, session: session)
        return session
    }

    private static func executeSigned(
        baseUrl: String,
        method: String,
        pathWithQuery: String,
        body: Data,
        contentType: String,
        timeout: TimeInterval
    ) async throws -> (Int, String) {
        for attempt in 0...1 {
            let session: CachedSession
            if attempt == 0, let cached = store.get(baseUrl: baseUrl) {
                session = cached
            } else {
                session = try await performHandshake(baseUrl: baseUrl)
            }
            let ts = safeTimestampInt64(offsetSec: store.offset(baseUrl: baseUrl))
            let nonce = randomHex(byteCount: 12)
            let sig = signRequest(
                sessionKey: session.sessionKey,
                ts: ts,
                nonce: nonce,
                method: method,
                pathWithQuery: pathWithQuery,
                body: body
            )
            guard let url = URL(string: "\(baseUrl)\(pathWithQuery)") else {
                throw VaultError.invalidArgument("服务地址无效")
            }
            var req = URLRequest(url: url, timeoutInterval: timeout)
            req.httpMethod = method.uppercased()
            if req.httpMethod != "GET" {
                req.httpBody = body
                req.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(vhpVersion, forHTTPHeaderField: "X-VHP-Version")
            req.setValue(session.ticket, forHTTPHeaderField: "X-VHP-Ticket")
            req.setValue("\(ts)", forHTTPHeaderField: "X-VHP-Timestamp")
            req.setValue(nonce, forHTTPHeaderField: "X-VHP-Nonce")
            req.setValue(sig, forHTTPHeaderField: "X-VHP-Signature")

            let (data, http) = try await fetchBoundedData(for: req)
            let text = String(decoding: data, as: UTF8.self)
            if (http.statusCode == 401 || http.statusCode == 409) && attempt == 0 {
                if let srvTime = http.value(forHTTPHeaderField: "X-VHP-Server-Time").flatMap(Double.init),
                   srvTime.isFinite, srvTime > 0 {
                    let delta = clampClockOffset(srvTime - Date().timeIntervalSince1970)
                    store.setOffset(baseUrl: baseUrl, offset: delta)
                }
                store.remove(baseUrl: baseUrl)
                continue
            }
            return (http.statusCode, text)
        }
        return (401, "")
    }

    private static func extractError(_ bodyStr: String) -> String {
        guard !bodyStr.isEmpty,
              let jv = try? JSONValue.parseJSONString(bodyStr),
              let obj = jv.objectValue else {
            return ""
        }
        if let errObj = obj["error"]?.objectValue, let msg = errObj["message"]?.stringValue {
            return msg
        }
        return obj["error"]?.stringValue ?? obj["detail"]?.stringValue ?? ""
    }

    public static func ping(config: VoiceConfig) async -> PingResult {
        let cleanMode = RelayGate.normalizeMode(config.mode)
        if cleanMode == RelayGate.modeOffline {
            return OfflineAiEngine.shared.offlinePingVoice()
        }
        guard RelayGate.isRelayActive(cleanMode) else {
            DiagLogger.shared.record(domain: "voice", code: "RELAY_DISABLED", stage: "ping", ok: false)
            return PingResult(ok: false, error: "连接失败", code: "RELAY_DISABLED")
        }
        return await ping(host: cleanMode == RelayGate.modeCustom ? config.host : "", port: config.port, mode: cleanMode)
    }

    public static func ping(host: String = "", port: Int = defaultVoicePort, mode: String = "builtin") async -> PingResult {
        let cleanMode = RelayGate.normalizeMode(mode)
        if cleanMode == RelayGate.modeOffline {
            return OfflineAiEngine.shared.offlinePingVoice()
        }
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let (effHost, effPort): (String, Int)
        if cleanMode == RelayGate.modeBuiltinCn {
            (effHost, effPort) = unsealBuiltinEndpoint()
        } else if cleanMode == RelayGate.modeCustom {
            (effHost, effPort) = (cleanHost, port)
        } else {
            if cleanHost.isEmpty {
                DiagLogger.shared.record(domain: "voice", code: "RELAY_DISABLED", stage: "ping", ok: false)
                return PingResult(ok: false, error: "连接失败", code: "RELAY_DISABLED")
            }
            (effHost, effPort) = (cleanHost, port)
        }
        guard !effHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            DiagLogger.shared.record(domain: "voice", code: "NOT_CONFIGURED", stage: "ping", ok: false)
            return PingResult(ok: false, error: "未配置语音服务", code: "NOT_CONFIGURED")
        }
        let ep: ParsedEndpoint
        do {
            ep = try parseEndpoint(effHost, port: effPort)
        } catch {
            DiagLogger.shared.record(domain: "voice", code: "INVALID_ENDPOINT", stage: "ping", ok: false, detail: effHost)
            return PingResult(ok: false, error: "服务地址无效", code: "INVALID_ENDPOINT")
        }
        let t0 = DispatchTime.now().uptimeNanoseconds
        do {
            let (code, bodyStr) = try await executeSigned(
                baseUrl: ep.baseUrl,
                method: "GET",
                pathWithQuery: "/v1/capabilities",
                body: Data(),
                contentType: "application/json",
                timeout: 10
            )
            let ms = max(1, Int((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000))
            if (200...299).contains(code) {
                DiagLogger.shared.record(domain: "voice", code: "OK", stage: "ping", ok: true, durationMs: ms)
                return PingResult(ok: true, latencyMs: ms, statusText: "已连通 \(ms)ms")
            }
            let err = extractError(bodyStr)
            let cleanErr = redactBuiltinVoice(err.isEmpty ? "连接失败 (\(code))" : err)
            DiagLogger.shared.record(domain: "voice", code: "HTTP_\(code)", stage: "ping", ok: false, durationMs: ms, detail: cleanErr)
            return PingResult(ok: false, error: cleanErr, code: "HTTP_\(code)")
        } catch {
            let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000))
            DiagLogger.shared.record(domain: "voice", code: "UNREACHABLE", stage: "ping", ok: false, durationMs: ms)
            return PingResult(ok: false, error: redactBuiltinVoice(error.localizedDescription.isEmpty ? "无法连接服务" : "无法连接服务"), code: "UNREACHABLE")
        }
    }

    public static func transcribeBytes(
        audioBytes: Data,
        mime: String = "audio/mp4",
        config: VoiceConfig = VoiceConfig(),
        lang: String = "zh"
    ) async -> TranscribeResult {
        let cleanMode = RelayGate.normalizeMode(config.mode)
        if cleanMode == RelayGate.modeOffline {
            guard !audioBytes.isEmpty else {
                return TranscribeResult(ok: false, error: "录音数据为空", code: "EMPTY")
            }
            guard audioBytes.count <= maxAudioUploadBytes else {
                return TranscribeResult(ok: false, error: "单段音频过大", code: "TOO_LARGE")
            }
            let lowerMime = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let ext: String = {
                if lowerMime.contains("mpeg") || lowerMime.contains("mp3") { return "mp3" }
                if lowerMime.contains("wav") { return "wav" }
                if lowerMime.contains("aac") { return "aac" }
                if lowerMime.contains("ogg") { return "ogg" }
                return "m4a"
            }()
            let cleanLang = lang.trimmingCharacters(in: .whitespacesAndNewlines)
            let effLang = cleanLang.isEmpty ? "zh-CN" : cleanLang
            let startNs = DispatchTime.now().uptimeNanoseconds
            do {
                let res = try await OfflineAiEngine.shared.transcribeAudioData(
                    audioBytes,
                    fileExtension: ext,
                    language: effLang
                )
                let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
                DiagLogger.shared.record(domain: "voice", code: res.ok ? "OK_OFFLINE" : res.code, stage: "transcribe", ok: res.ok, durationMs: ms)
                return res
            } catch is CancellationError {
                return TranscribeResult(ok: false, error: "已取消", code: "CANCELLED")
            } catch {
                let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
                DiagLogger.shared.record(domain: "voice", code: "OFFLINE_ERR", stage: "transcribe", ok: false, durationMs: ms)
                return TranscribeResult(ok: false, error: "转写失败", code: "OFFLINE_ERR")
            }
        }
        let (effHost, effPort): (String, Int)
        if cleanMode == RelayGate.modeBuiltinCn {
            (effHost, effPort) = unsealBuiltinEndpoint()
        } else if cleanMode == RelayGate.modeCustom {
            (effHost, effPort) = (config.host, config.port)
        } else {
            return TranscribeResult(ok: false, error: "连接失败", code: "RELAY_DISABLED")
        }
        guard !audioBytes.isEmpty else {
            return TranscribeResult(ok: false, error: "录音数据为空", code: "EMPTY")
        }
        guard audioBytes.count <= maxAudioUploadBytes else {
            return TranscribeResult(ok: false, error: "单段音频过大", code: "TOO_LARGE")
        }
        guard !effHost.isEmpty, let ep = try? parseEndpoint(effHost, port: effPort) else {
            return TranscribeResult(ok: false, error: "请先配置语音服务", code: "NOT_CONFIGURED")
        }
        let cleanLang = lang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effLang = cleanLang.isEmpty ? "zh" : cleanLang
        do {
            let (code, bodyStr) = try await executeSigned(
                baseUrl: ep.baseUrl,
                method: "POST",
                pathWithQuery: "/v1/transcribe?lang=\(effLang)",
                body: audioBytes,
                contentType: mime.isEmpty ? "audio/mp4" : mime,
                timeout: 180
            )
            guard (200...299).contains(code),
                  let jv = try? JSONValue.parseJSONString(bodyStr),
                  let obj = jv.objectValue else {
                let err = extractError(bodyStr)
                return TranscribeResult(ok: false, error: redactBuiltinVoice(err.isEmpty ? "转写失败 (\(code))" : err), code: "HTTP_\(code)")
            }
            let text = (obj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let durSec = obj["duration_sec"]?.doubleValue ?? 0.0
            var segs: [TranscriptSegment] = []
            if let rawSegs = obj["segments"]?.arrayValue {
                for el in rawSegs {
                    guard let sObj = el.objectValue else { continue }
                    let sTxt = (sObj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !sTxt.isEmpty else { continue }
                    let stSec = sObj["start"]?.doubleValue ?? ((sObj["startMs"]?.doubleValue ?? 0.0) / 1000.0)
                    let edSec = sObj["end"]?.doubleValue ?? ((sObj["endMs"]?.doubleValue ?? (stSec * 1000.0)) / 1000.0)
                    let stMs = max(0, Int64(stSec * 1000.0))
                    let edMs = max(stMs, Int64(edSec * 1000.0))
                    segs.append(TranscriptSegment(startMs: stMs, endMs: edMs, text: sTxt))
                }
            }
            return TranscribeResult(ok: true, text: text, segments: segs, durationSec: durSec)
        } catch {
            return TranscribeResult(ok: false, error: "转写连接失败", code: "NETWORK")
        }
    }

    public static func translateText(
        text: String,
        targetLang: String,
        sourceLang: String = "auto",
        config: VoiceConfig = VoiceConfig()
    ) async -> TranslateResult {
        let cleanMode = RelayGate.normalizeMode(config.mode)
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            return TranslateResult(ok: false, error: "待翻译内容为空", code: "EMPTY")
        }
        let cleanTarget = targetLang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["zh", "en", "ja", "ko"].contains(cleanTarget) else {
            return TranslateResult(ok: false, error: "不支持的目标语言", code: "INVALID_LANG")
        }
        if cleanMode == RelayGate.modeOffline {
            let detectedSrc = OfflineAiEngine.shared.detectSourceLanguage(cleanText, targetLang: cleanTarget)
            if OfflineAiEngine.shared.resolveTranslationLanguages(for: cleanText, targetLang: cleanTarget) == nil {
                return TranslateResult(ok: true, text: cleanText, sourceLang: detectedSrc, targetLang: cleanTarget)
            }
            return TranslateResult(
                ok: false,
                sourceLang: detectedSrc,
                targetLang: cleanTarget,
                error: "当前系统版本暂不支持离线翻译",
                code: "OFFLINE_UI_REQUIRED"
            )
        }
        let (effHost, effPort): (String, Int)
        if cleanMode == RelayGate.modeBuiltinCn {
            (effHost, effPort) = unsealBuiltinEndpoint()
        } else if cleanMode == RelayGate.modeCustom {
            (effHost, effPort) = (config.host, config.port)
        } else {
            return TranslateResult(ok: false, error: "连接失败", code: "RELAY_DISABLED")
        }
        guard !effHost.isEmpty, let ep = try? parseEndpoint(effHost, port: effPort) else {
            return TranslateResult(ok: false, error: "请先配置翻译服务", code: "NOT_CONFIGURED")
        }
        let payload = CanonicalJSON.encode(.object([
            "text": .string(cleanText),
            "target_lang": .string(cleanTarget),
            "source_lang": .string(sourceLang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().isEmpty ? "auto" : sourceLang),
        ]), sortKeys: false)

        do {
            let (code, bodyStr) = try await executeSigned(
                baseUrl: ep.baseUrl,
                method: "POST",
                pathWithQuery: "/v1/translate",
                body: Data(payload.utf8),
                contentType: "application/json; charset=utf-8",
                timeout: 90
            )
            guard (200...299).contains(code),
                  let jv = try? JSONValue.parseJSONString(bodyStr),
                  let obj = jv.objectValue else {
                let err = extractError(bodyStr)
                return TranslateResult(ok: false, error: redactBuiltinVoice(err.isEmpty ? "翻译失败 (\(code))" : err), code: "HTTP_\(code)")
            }
            let outText = (obj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let srcL = (obj["source_lang"]?.stringValue ?? sourceLang)
            let tgtL = (obj["target_lang"]?.stringValue ?? cleanTarget)
            return TranslateResult(ok: true, text: outText, sourceLang: srcL, targetLang: tgtL)
        } catch {
            return TranslateResult(ok: false, error: "翻译连接失败", code: "NETWORK")
        }
    }
}
