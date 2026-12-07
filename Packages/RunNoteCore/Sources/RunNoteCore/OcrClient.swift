import CryptoKit
import Foundation
import Security

/// Stateless `OHP-v1` OCR client with RAM-only sealed default endpoint, clock-skew recovery,
/// 10-minute session ticket cache, and body-bound HMAC-SHA256 request signing.
public enum OcrClient {
    public static let defaultPort: Int = 18620
    public static let maxUploadBytes: Int = 15 * 1024 * 1024
    public static let maxResponseBytes: Int = 64 * 1024 * 1024
    public static let deployCommand: String =
        "# 1. 启动文字识别服务（放行 TCP 18620）\n" +
        "docker run -d --name ocr-hub --restart unless-stopped -p 18620:18620 -v ocr-models:/opt/ocr-hub/models bbplin/ocr-hub:latest\n\n" +
        "# 2. 验证服务状态\n" +
        "curl http://127.0.0.1:18620/health"

    internal static let ohpVersion = "OHP-v1"
    internal static let ohpProtocolKey = Data("ocr-hub-protocol-v1:9f4c2e7a1b8d3065e4a9c7d2f1803b56".utf8)
    public static let clientId = "runnote/1.2"
    private static let userAgent = "RunNote/3.0"
    private static let ticketRefreshMarginSec: TimeInterval = 60.0
    internal static let minValidServerTimeSec: TimeInterval = 1_700_000_000.0
    internal static let maxValidServerTimeSec: TimeInterval = 4_102_444_800.0
    internal static let maxClockOffsetSec: TimeInterval = 86_400.0

    internal static func clampClockOffset(_ rawOffset: TimeInterval) -> TimeInterval {
        guard rawOffset.isFinite else { return 0.0 }
        return min(max(rawOffset, -maxClockOffsetSec), maxClockOffsetSec)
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

    private static let builtinAppId = Data("com.yellowdking.runnote".utf8)
    private static let builtinDomain = Data("runnote:builtin-ocr:v1".utf8)
    private static let builtinSealedHex = "3ad98c232d070dc6f1166478614fb609d2ddd4"
    private static let cnRelayPassSha256 = "3653351a69ff17d6cc59561cc83999e5e727b8d65a900def8baf079d3a64328a"

    public static func verifyCnRelayPasscode(_ raw: String) -> Bool {
        let cand = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cand.isEmpty else { return false }
        let digest = SHA256.hash(data: Data("runnote:cn-relay:\(cand)".utf8))
        let hex = hexEncode(Data(digest))
        guard hex.count == cnRelayPassSha256.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(hex.utf8, cnRelayPassSha256.utf8) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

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

    public struct RecognizeResult: Sendable, Equatable {
        public let ok: Bool
        public let text: String
        public let elapsedMs: Int
        public let error: String
        public let code: String

        public init(ok: Bool, text: String = "", elapsedMs: Int = 0, error: String = "", code: String = "") {
            self.ok = ok
            self.text = text
            self.elapsedMs = elapsedMs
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

    internal struct CachedSession: Sendable, Equatable {
        let ticket: String
        let sessionKey: String
        let expiresAtUptime: TimeInterval
        let expiresAtWall: TimeInterval
        let refreshMarginSec: TimeInterval
        let clockOffsetSec: TimeInterval
    }

    internal static func computeRefreshMargin(expiresIn: TimeInterval) -> TimeInterval {
        let clamped = max(10.0, expiresIn)
        return min(ticketRefreshMarginSec, max(5.0, clamped * 0.2))
    }

    internal static func isSessionFresh(
        _ session: CachedSession?,
        failedTicket: String? = nil,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        nowWall: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        guard let s = session else { return false }
        if let ft = failedTicket, !ft.isEmpty, s.ticket == ft {
            return false
        }
        let serverNowWall = nowWall + s.clockOffsetSec
        return (s.expiresAtUptime - nowUptime) > s.refreshMarginSec
            && (s.expiresAtWall - serverNowWall) > s.refreshMarginSec
    }

    internal final class SessionStore: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: CachedSession] = [:]
        private var clockOffsets: [String: TimeInterval] = [:]

        func getFresh(
            baseUrl: String,
            failedTicket: String? = nil,
            nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
            nowWall: TimeInterval = Date().timeIntervalSince1970
        ) -> CachedSession? {
            lock.lock()
            defer { lock.unlock() }
            let s = map[baseUrl]
            return OcrClient.isSessionFresh(s, failedTicket: failedTicket, nowUptime: nowUptime, nowWall: nowWall) ? s : nil
        }

        func peek(baseUrl: String) -> CachedSession? {
            lock.lock()
            defer { lock.unlock() }
            return map[baseUrl]
        }

        func put(baseUrl: String, session: CachedSession) {
            let safeOffset = OcrClient.clampClockOffset(session.clockOffsetSec)
            let normalized = CachedSession(
                ticket: session.ticket,
                sessionKey: session.sessionKey,
                expiresAtUptime: session.expiresAtUptime,
                expiresAtWall: session.expiresAtWall,
                refreshMarginSec: session.refreshMarginSec,
                clockOffsetSec: safeOffset
            )
            lock.lock()
            map[baseUrl] = normalized
            clockOffsets[baseUrl] = safeOffset
            lock.unlock()
        }

        func getClockOffset(baseUrl: String) -> TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return clockOffsets[baseUrl] ?? map[baseUrl]?.clockOffsetSec ?? 0.0
        }

        func setClockOffset(baseUrl: String, offsetSec: TimeInterval) {
            let safeOffset = OcrClient.clampClockOffset(offsetSec)
            lock.lock()
            clockOffsets[baseUrl] = safeOffset
            if let cur = map[baseUrl] {
                map[baseUrl] = CachedSession(
                    ticket: cur.ticket,
                    sessionKey: cur.sessionKey,
                    expiresAtUptime: cur.expiresAtUptime,
                    expiresAtWall: cur.expiresAtWall,
                    refreshMarginSec: cur.refreshMarginSec,
                    clockOffsetSec: safeOffset
                )
            }
            lock.unlock()
        }

        func clear() {
            lock.lock()
            map.removeAll()
            clockOffsets.removeAll()
            lock.unlock()
        }
    }

    internal typealias HandshakeCoordinator = OcrHandshakeCoordinator
    internal typealias AutoIndexSerialQueue = OcrAutoIndexSerialQueue

    internal final class CapabilitiesStore: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: (caps: Set<String>, expiresAtUptime: TimeInterval)] = [:]

        func getValid(baseUrl: String) -> Set<String>? {
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            defer { lock.unlock() }
            guard let entry = map[baseUrl], entry.expiresAtUptime > now else { return nil }
            return entry.caps
        }

        func put(baseUrl: String, caps: Set<String>, ttl: TimeInterval = 300.0) {
            lock.lock()
            map[baseUrl] = (caps, ProcessInfo.processInfo.systemUptime + ttl)
            lock.unlock()
        }

        func clear() {
            lock.lock()
            map.removeAll()
            lock.unlock()
        }
    }

    internal static let sessionStore = SessionStore()
    private static let handshakeCoordinator = HandshakeCoordinator()
    internal static let capabilitiesStore = CapabilitiesStore()
    private static let autoIndexQueue = AutoIndexSerialQueue()

    // MARK: - Sealed Built-in Endpoint Helpers

    internal static func unsealBuiltinEndpoint() -> (host: String, port: Int) {
        let hex = builtinSealedHex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = hexDecode(hex), !raw.isEmpty else {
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
        var unsealedBytes = [UInt8](repeating: 0, count: raw.count)
        for i in 0..<raw.count {
            unsealedBytes[i] = raw[i] ^ stream[i]
        }
        guard let text = String(bytes: unsealedBytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let colon = text.lastIndex(of: ":") else {
            return ("", defaultPort)
        }
        let host = String(text[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
        let portStr = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, let p = Int(portStr), (1...65535).contains(p) else {
            return ("", defaultPort)
        }
        return (host, p)
    }

    public static var hasBuiltinOcr: Bool {
        !unsealBuiltinEndpoint().host.isEmpty
    }

    public static func isBuiltinOcrHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let candidate = (try? parseEndpoint(hostOrUrl: trimmed, port: defaultPort).host.lowercased()) ?? trimmed.lowercased()
        let builtin = unsealBuiltinEndpoint().host.lowercased()
        return !builtin.isEmpty && candidate == builtin
    }

    public static func redactBuiltinOcr(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let (bHost, bPort) = unsealBuiltinEndpoint()
        guard !bHost.isEmpty else { return text }
        var out = text
        for token in [
            "https://\(bHost):\(bPort)",
            "http://\(bHost):\(bPort)",
            "https://\(bHost)",
            "http://\(bHost)",
            "\(bHost):\(bPort)",
            bHost
        ] {
            out = out.replacingOccurrences(of: token, with: "[已隐藏]")
        }
        return out
    }

    public static func clearSessionCache() {
        sessionStore.clear()
        capabilitiesStore.clear()
    }

    // MARK: - Endpoint Normalization

    private static let knownEndpointSuffixes: [String] = [
        "/v1/ocr/batch",
        "/v1/ocr",
        "/v1/chat/completions",
        "/v1/handshake",
        "/v1/models",
        "/v1/health",
        "/healthz",
        "/health",
        "/v1"
    ]

    private static let safeHostRegex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9._-]+$"#)

    public static func parseEndpoint(_ hostOrUrl: String, port: Int = defaultPort) throws -> ParsedEndpoint {
        try parseEndpoint(hostOrUrl: hostOrUrl, port: port)
    }

    public static func parseEndpoint(hostOrUrl: String, port: Int = defaultPort) throws -> ParsedEndpoint {
        let fallbackPort: Int
        if port == 0 {
            fallbackPort = defaultPort
        } else if (1...65535).contains(port) {
            fallbackPort = port
        } else {
            throw VaultError.invalidArgument("服务地址无效")
        }

        var raw = hostOrUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            return ParsedEndpoint(host: "", port: fallbackPort, scheme: "http", baseUrl: "")
        }

        var hasExplicitScheme = raw.contains("://")
        let lower = raw.lowercased()
        if lower.hasPrefix("ocrhub://") {
            raw = "http://" + String(raw.dropFirst("ocrhub://".count))
            hasExplicitScheme = true
        } else if lower.hasPrefix("ocrhubs://") {
            raw = "https://" + String(raw.dropFirst("ocrhubs://".count))
            hasExplicitScheme = true
        } else if !hasExplicitScheme {
            if raw.contains(":") && !raw.hasPrefix("[") && raw.filter({ $0 == ":" }).count >= 2 {
                raw = "http://[\(raw)]"
            } else {
                raw = "http://\(raw)"
            }
        }

        guard let comps = URLComponents(string: raw),
              let rawScheme = comps.scheme?.lowercased(),
              (rawScheme == "http" || rawScheme == "https"),
              let rawHost = comps.host, !rawHost.isEmpty else {
            throw VaultError.invalidArgument("服务地址无效")
        }

        let cleanHost = try validateHostname(rawHost)
        let effPort: Int
        if let uPort = comps.port {
            guard (1...65535).contains(uPort) else { throw VaultError.invalidArgument("服务地址无效") }
            effPort = uPort
        } else if hasExplicitScheme && rawScheme == "https" && port == 0 {
            effPort = 443
        } else {
            effPort = fallbackPort
        }

        var path = comps.path.replacingOccurrences(of: "/+", with: "/", options: .regularExpression)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if path == "/" { path = "" }
        let pathLower = path.lowercased()
        for suffix in knownEndpointSuffixes {
            if pathLower.hasSuffix(suffix) {
                path = String(path.dropLast(suffix.count))
                while path.hasSuffix("/") { path.removeLast() }
                break
            }
        }

        let netlocHost = cleanHost.contains(":") ? "[\(cleanHost)]" : cleanHost
        let omitPort = (rawScheme == "http" && effPort == 80 && hasExplicitScheme && comps.port == nil)
            || (rawScheme == "https" && effPort == 443 && comps.port == nil)
        let netloc = omitPort ? netlocHost : "\(netlocHost):\(effPort)"
        let baseUrl = "\(rawScheme)://\(netloc)\(path)"
        return ParsedEndpoint(host: cleanHost, port: effPort, scheme: rawScheme, baseUrl: baseUrl)
    }

    private static func validateHostname(_ host: String) throws -> String {
        var clean = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("[") && clean.hasSuffix("]") {
            clean = String(clean.dropFirst().dropLast())
        }
        guard !clean.isEmpty, !clean.contains(where: { $0.isWhitespace }) else {
            throw VaultError.invalidArgument("服务地址无效")
        }
        var in4 = in_addr()
        if clean.withCString({ inet_pton(AF_INET, $0, &in4) }) == 1 {
            return clean
        }
        var in6 = in6_addr()
        if clean.withCString({ inet_pton(AF_INET6, $0, &in6) }) == 1 {
            return clean.lowercased()
        }
        let range = NSRange(clean.startIndex..<clean.endIndex, in: clean)
        guard clean.count <= 253,
              safeHostRegex.firstMatch(in: clean, options: [], range: range) != nil,
              !clean.hasPrefix("."),
              !clean.contains("..") else {
            throw VaultError.invalidArgument("服务地址无效")
        }
        return clean.lowercased()
    }

    // MARK: - OHP-v1 Cryptographic Primitives

    public static func computeHandshakeProof(timestamp: Int64, clientNonce: String, clientName: String = clientId) -> String {
        let msg = "\(ohpVersion)|handshake|\(timestamp)|\(clientNonce)|\(clientName)"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: ohpProtocolKey))
        return hexEncode(Data(mac))
    }

    public static func deriveSessionKey(clientNonce: String, serverNonce: String) -> String {
        let msg = "\(ohpVersion)|session|\(clientNonce)|\(serverNonce)"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: ohpProtocolKey))
        return hexEncode(Data(mac))
    }

    public static func buildHmacHeaders(
        sessionKey: String,
        method: String,
        pathWithQuery: String,
        body: Data,
        ticket: String = "",
        timestamp: String? = nil,
        nonce: String? = nil
    ) -> [String: String] {
        let cleanKey = sessionKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return [:] }

        let ts = timestamp?.trimmingCharacters(in: .whitespacesAndNewlines) ?? String(Int64(Date().timeIntervalSince1970))
        let nc = nonce?.trimmingCharacters(in: .whitespacesAndNewlines) ?? randomHex(byteCount: 12)
        let normPath = pathWithQuery.hasPrefix("/") ? pathWithQuery : "/\(pathWithQuery)"
        let bodySha = hexEncode(Data(SHA256.hash(data: body)))
        let canonical = "\(ts)\n\(nc)\n\(method.uppercased())\n\(normPath)\n\(bodySha)"
        let sigMac = HMAC<SHA256>.authenticationCode(
            for: Data(canonical.utf8),
            using: SymmetricKey(data: Data(cleanKey.utf8))
        )
        var headers: [String: String] = [
            "X-OCR-Timestamp": ts,
            "X-OCR-Nonce": nc,
            "X-OCR-Signature": hexEncode(Data(sigMac))
        ]
        if !ticket.isEmpty {
            headers["X-OCR-Ticket"] = ticket
        }
        return headers
    }

    // MARK: - Public Ping & Recognize Entrypoints

    public static func ping(config: OcrConfig) async -> PingResult {
        let cleanMode = RelayGate.normalizeMode(config.mode)
        if cleanMode == RelayGate.modeOffline {
            return OfflineAiEngine.shared.offlinePingOcr()
        }
        guard RelayGate.isRelayActive(cleanMode) else {
            DiagLogger.shared.record(domain: "ocr", code: "RELAY_DISABLED", stage: "ping", ok: false)
            return PingResult(ok: false, error: "连接失败", code: "RELAY_DISABLED")
        }
        return await ping(host: cleanMode == RelayGate.modeCustom ? config.host : "", port: config.port, mode: cleanMode)
    }

    public static func ping(host: String = "", port: Int = 18620, mode: String = "builtin") async -> PingResult {
        let cleanMode = RelayGate.normalizeMode(mode)
        if cleanMode == RelayGate.modeOffline {
            return OfflineAiEngine.shared.offlinePingOcr()
        }
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let (effHost, effPort): (String, Int)
        if cleanMode == RelayGate.modeBuiltinCn {
            (effHost, effPort) = unsealBuiltinEndpoint()
        } else if cleanMode == RelayGate.modeCustom {
            (effHost, effPort) = (cleanHost, port)
        } else {
            if cleanHost.isEmpty {
                DiagLogger.shared.record(domain: "ocr", code: "RELAY_DISABLED", stage: "ping", ok: false)
                return PingResult(ok: false, error: "连接失败", code: "RELAY_DISABLED")
            }
            (effHost, effPort) = (cleanHost, port)
        }

        let ep: ParsedEndpoint
        do {
            ep = try parseEndpoint(hostOrUrl: effHost, port: effPort)
        } catch {
            DiagLogger.shared.record(domain: "ocr", code: "INVALID_ENDPOINT", stage: "ping", ok: false, detail: effHost)
            return PingResult(ok: false, error: "服务地址无效", code: "INVALID_ENDPOINT")
        }
        guard !ep.baseUrl.isEmpty else {
            DiagLogger.shared.record(domain: "ocr", code: "NOT_CONFIGURED", stage: "ping", ok: false)
            return PingResult(ok: false, error: "未配置识别服务", code: "NOT_CONFIGURED")
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        do {
            let (respBytes, _) = try await executeOhpRequest(
                endpoint: ep,
                pathWithQuery: "/v1/models",
                method: "GET",
                body: Data(),
                extraHeaders: ["Accept": "application/json"],
                timeout: 8.0,
                forceHandshake: true
            )
            let caps = extractCapabilitiesFromModelsJSON(String(decoding: respBytes, as: UTF8.self))
            capabilitiesStore.put(baseUrl: ep.baseUrl, caps: caps)
            let ms = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(domain: "ocr", code: "OK", stage: "ping", ok: true, durationMs: ms)
            return PingResult(ok: true, latencyMs: ms, statusText: "已连通 \(ms)ms")
        } catch let httpErr as OhpHttpError {
            if httpErr.statusCode == 404 {
                if await probeLegacyHealth(endpoint: ep, timeout: 6.0) {
                    capabilitiesStore.put(baseUrl: ep.baseUrl, caps: [])
                    let ms = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
                    DiagLogger.shared.record(domain: "ocr", code: "OK_LEGACY", stage: "ping", ok: true, durationMs: ms)
                    return PingResult(ok: true, latencyMs: ms, statusText: "已连通 \(ms)ms")
                }
            }
            let mapped = mapHttpError(httpErr.statusCode, body: httpErr.body)
            let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(domain: "ocr", code: mapped.code, stage: "ping", ok: false, durationMs: ms, detail: mapped.error)
            return PingResult(ok: false, error: mapped.error, code: mapped.code)
        } catch {
            let mapped = mapNetworkError(error)
            let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(domain: "ocr", code: mapped.code, stage: "ping", ok: false, durationMs: ms, detail: mapped.error)
            return PingResult(ok: false, error: mapped.error, code: mapped.code)
        }
    }

    public static func isLongScreenshot(_ imageBytes: Data) -> Bool {
        guard let dims = ImageTranscoder.orientedDimensions(of: imageBytes) else { return false }
        return ImageTranscoder.isUltraLongDimensions(width: dims.width, height: dims.height)
    }

    public static func enqueueAutoIndex(
        imageBytes: Data,
        mime: String,
        config: OcrConfig
    ) async -> RecognizeResult {
        let cleanMode = RelayGate.normalizeMode(config.mode)
        guard cleanMode == RelayGate.modeOffline || RelayGate.isRelayActive(cleanMode) else {
            return RecognizeResult(ok: false, error: "连接失败", code: "RELAY_DISABLED")
        }
        return await autoIndexQueue.enqueue {
            await recognize(
                imageBytes: imageBytes,
                mime: mime,
                config: config,
                format: "text",
                timeout: 90.0
            )
        }
    }

    public static func recognize(
        imageBytes: Data,
        mime: String = "image/jpeg",
        config: OcrConfig,
        format: String = "text",
        timeout: TimeInterval = 90.0
    ) async -> RecognizeResult {
        let cleanMode = RelayGate.normalizeMode(config.mode)
        if cleanMode == RelayGate.modeOffline {
            guard !imageBytes.isEmpty else {
                return RecognizeResult(ok: false, error: "图片数据无效", code: "INVALID_IMAGE")
            }
            guard imageBytes.count <= maxUploadBytes else {
                return RecognizeResult(ok: false, error: "文件体积过大", code: "PAYLOAD_TOO_LARGE")
            }
            let startNs = DispatchTime.now().uptimeNanoseconds
            let reqFormat = format
            do {
                let res = try await Task.detached(priority: .userInitiated) {
                    try OfflineAiEngine.shared.recognizeImageData(imageBytes, format: reqFormat)
                }.value
                let ms = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
                DiagLogger.shared.record(domain: "ocr", code: "OK_OFFLINE", stage: "recognize", ok: res.ok, durationMs: ms)
                return res
            } catch let vErr as VaultError {
                let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
                DiagLogger.shared.record(domain: "ocr", code: "OFFLINE_ERR", stage: "recognize", ok: false, durationMs: ms)
                return RecognizeResult(ok: false, error: vErr.localizedDescription, code: "OFFLINE_ERR")
            } catch {
                let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
                DiagLogger.shared.record(domain: "ocr", code: "OFFLINE_ERR", stage: "recognize", ok: false, durationMs: ms)
                return RecognizeResult(ok: false, error: "识别失败", code: "OFFLINE_ERR")
            }
        }
        let (effHost, effPort): (String, Int)
        if cleanMode == RelayGate.modeBuiltinCn {
            (effHost, effPort) = unsealBuiltinEndpoint()
        } else if cleanMode == RelayGate.modeCustom {
            (effHost, effPort) = (config.host, config.port)
        } else {
            return RecognizeResult(ok: false, error: "连接失败", code: "RELAY_DISABLED")
        }

        let ep: ParsedEndpoint
        do {
            ep = try parseEndpoint(hostOrUrl: effHost, port: effPort)
        } catch {
            return RecognizeResult(ok: false, error: "服务地址无效", code: "INVALID_ENDPOINT")
        }
        guard !ep.baseUrl.isEmpty else {
            return RecognizeResult(ok: false, error: "未配置识别服务", code: "NOT_CONFIGURED")
        }
        guard !imageBytes.isEmpty else {
            return RecognizeResult(ok: false, error: "图片数据无效", code: "INVALID_IMAGE")
        }

        // Normalize HEIC / Display P3 / long screenshots before OCR upload (preserve PDFs untouched), enforcing <= 15 MiB.
        let cleanMimeInput = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let (uploadBytes, uploadMime): (Data, String)
        if ImageTranscoder.isPdfBytes(imageBytes, mimeHint: cleanMimeInput) {
            guard imageBytes.count <= maxUploadBytes else {
                return RecognizeResult(ok: false, error: "文件体积过大", code: "PAYLOAD_TOO_LARGE")
            }
            (uploadBytes, uploadMime) = (imageBytes, "application/pdf")
        } else if let normalized = try? ImageTranscoder.normalizeForOcr(imageBytes, preferredMime: cleanMimeInput.isEmpty ? "image/jpeg" : cleanMimeInput) {
            (uploadBytes, uploadMime) = normalized
        } else {
            (uploadBytes, uploadMime) = (imageBytes, cleanMimeInput.isEmpty ? "application/octet-stream" : cleanMimeInput)
        }

        guard uploadBytes.count <= maxUploadBytes else {
            return RecognizeResult(ok: false, error: "文件体积过大", code: "PAYLOAD_TOO_LARGE")
        }

        let fmtClean: String = {
            let f = format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return ["text", "json", "markdown"].contains(f) ? f : "text"
        }()
        let pathWithQuery = "/v1/ocr?format=\(fmtClean)"
        let acceptHeader = (fmtClean == "json") ? "application/json" : "text/plain"
        let effTimeout = max(1.0, timeout)

        let startNs = DispatchTime.now().uptimeNanoseconds
        let respBytes: Data
        let respContentType: String
        do {
            (respBytes, respContentType) = try await executeOhpRequest(
                endpoint: ep,
                pathWithQuery: pathWithQuery,
                method: "POST",
                body: uploadBytes,
                extraHeaders: ["Content-Type": uploadMime, "Accept": acceptHeader],
                timeout: effTimeout,
                forceHandshake: false
            )
        } catch let httpErr as OhpHttpError {
            let mapped = mapHttpError(httpErr.statusCode, body: httpErr.body)
            return RecognizeResult(ok: false, error: mapped.error, code: mapped.code)
        } catch {
            let mapped = mapNetworkError(error)
            return RecognizeResult(ok: false, error: mapped.error, code: mapped.code)
        }

        let elapsedMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
        let decodedText = String(decoding: respBytes, as: UTF8.self)

        if respContentType.contains("application/json") || fmtClean == "json" {
            if let jv = try? JSONValue.parseJSONString(decodedText),
               let obj = jv.objectValue,
               let textVal = obj["text"]?.stringValue {
                let normalizedText = textVal.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return RecognizeResult(ok: true, text: normalizedText, elapsedMs: elapsedMs)
            }
        }
        let plainText = decodedText.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return RecognizeResult(ok: true, text: plainText, elapsedMs: elapsedMs)
    }

    // MARK: - Internal Transport & Handshake

    internal struct OhpHttpError: Error {
        let statusCode: Int
        let body: Data
    }

    internal struct OhpRedirectBlockedError: Error {
        let statusCode: Int
    }

    internal struct OhpResponseTooLargeError: Error {}

    internal typealias NoRedirectSessionDelegate = RunNoteCore.NoRedirectSessionDelegate

    internal static func normalizeRequestPath(_ rawPathWithQuery: String) -> String {
        let withoutFrag = (rawPathWithQuery.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var clean = withoutFrag.isEmpty ? "/" : withoutFrag
        if !clean.hasPrefix("/") {
            clean = "/\(clean)"
        }
        if let qIdx = clean.firstIndex(of: "?") {
            let pathPart = String(clean[..<qIdx])
            let queryPart = String(clean[clean.index(after: qIdx)...])
            clean = queryPart.isEmpty ? (pathPart.isEmpty ? "/" : pathPart) : "\(pathPart)?\(queryPart)"
        }
        return clean.replacingOccurrences(of: " ", with: "%20")
    }

    internal static func extractServerTime(body: Data, headerValue: String?) -> TimeInterval? {
        if !body.isEmpty,
           let text = String(data: body, encoding: .utf8),
           let jv = try? JSONValue.parseJSONString(text),
           let srvVal = jv["server_time"]?.doubleValue,
           srvVal.isFinite,
           srvVal >= minValidServerTimeSec,
           srvVal <= maxValidServerTimeSec {
            return srvVal
        }
        if let hdr = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !hdr.isEmpty,
           let parsed = Double(hdr),
           parsed.isFinite,
           parsed >= minValidServerTimeSec,
           parsed <= maxValidServerTimeSec {
            return parsed
        }
        return nil
    }

    internal static func extractServerTime(body: Data, response: HTTPURLResponse) -> TimeInterval? {
        extractServerTime(body: body, headerValue: response.value(forHTTPHeaderField: "X-OCR-Server-Time"))
    }

    internal static func parseErrorDetail(_ raw: Data) -> String {
        guard !raw.isEmpty,
              let text = String(data: raw, encoding: .utf8),
              let jv = try? JSONValue.parseJSONString(text),
              let obj = jv.objectValue,
              let detail = obj["detail"],
              detail != .null else {
            return ""
        }
        switch detail {
        case .string(let s):
            return redactBuiltinOcr(s.trimmingCharacters(in: .whitespacesAndNewlines))
        case .array(let items):
            var parts: [String] = []
            for item in items {
                if let dict = item.objectValue {
                    let msg = (dict["msg"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let locParts: [String] = (dict["loc"]?.arrayValue ?? []).compactMap { elem in
                        if let s = elem.stringValue { return s }
                        if let i = elem.int64Value { return String(i) }
                        return nil
                    }
                    let loc = locParts.joined(separator: ".")
                    if !loc.isEmpty && !msg.isEmpty {
                        parts.append("\(loc): \(msg)")
                    } else if !msg.isEmpty {
                        parts.append(msg)
                    } else {
                        parts.append(item.toCanonicalJSONString())
                    }
                } else if let s = item.stringValue {
                    let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { parts.append(clean) }
                } else if item != .null {
                    parts.append(item.toCanonicalJSONString())
                }
            }
            return redactBuiltinOcr(parts.filter { !$0.isEmpty }.joined(separator: "; "))
        case .int(let v):
            return "\(v)"
        case .double(let v):
            return "\(v)"
        case .bool(let v):
            return "\(v)"
        case .object:
            return redactBuiltinOcr(detail.toCanonicalJSONString())
        case .null:
            return ""
        }
    }

    private static func makeSession(for host: String, timeout: TimeInterval) -> URLSession {
        let effTimeout = max(1.0, timeout)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = effTimeout
        cfg.timeoutIntervalForResource = effTimeout + 15.0
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        if isLocalOrPrivateHost(host) {
            cfg.connectionProxyDictionary = [:]
        }
        return URLSession(configuration: cfg, delegate: NoRedirectSessionDelegate.shared, delegateQueue: nil)
    }

    private static func runBoundedRequest(_ req: URLRequest, on session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let (respData, urlResp) = try await session.data(for: req, delegate: NoRedirectSessionDelegate.shared)
        guard let http = urlResp as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if (300..<400).contains(http.statusCode) {
            throw OhpRedirectBlockedError(statusCode: http.statusCode)
        }
        if http.expectedContentLength > Int64(maxResponseBytes) || respData.count > maxResponseBytes {
            throw OhpResponseTooLargeError()
        }
        return (respData, http)
    }

    private static func isLocalOrPrivateHost(_ host: String) -> Bool {
        let low = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if low == "localhost" || low == "localhost.localdomain" || low == "::1" { return true }
        var addr = in_addr()
        guard low.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return false }
        let ip = UInt32(bigEndian: addr.s_addr)
        return (ip >> 24) == 127
            || (ip >> 24) == 10
            || (ip >> 20) == ((172 << 4) | 1)
            || (ip >> 16) == ((192 << 8) | 168)
            || (ip >> 16) == ((169 << 8) | 254)
    }

    internal static func performHandshake(
        endpoint: ParsedEndpoint,
        timeout: TimeInterval,
        clockOffset: TimeInterval? = nil,
        allowClockRetry: Bool = true
    ) async throws -> CachedSession {
        guard let url = URL(string: "\(endpoint.baseUrl)/v1/handshake") else {
            throw OhpHttpError(statusCode: 400, body: Data())
        }
        let effInitialOffset = clampClockOffset(clockOffset ?? sessionStore.getClockOffset(baseUrl: endpoint.baseUrl))
        let clientNonce = randomHex(byteCount: 16)
        let ts = safeTimestampInt64(offsetSec: effInitialOffset)
        let proof = computeHandshakeProof(timestamp: ts, clientNonce: clientNonce, clientName: clientId)
        let reqObj: JSONValue = .object([
            "client": .string(clientId),
            "client_nonce": .string(clientNonce),
            "ts": .int(ts)
        ])
        let bodyBytes = Data(reqObj.toCanonicalJSONString().utf8)

        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.httpBody = bodyBytes
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(proof, forHTTPHeaderField: "X-OCR-Proof")

        let urlSession = makeSession(for: endpoint.host, timeout: timeout)
        defer { urlSession.finishTasksAndInvalidate() }

        let (respData, http) = try await runBoundedRequest(req, on: urlSession)

        if http.statusCode == 409 && allowClockRetry {
            if let srvTime = extractServerTime(body: respData, response: http) {
                let adjusted = clampClockOffset(srvTime - Date().timeIntervalSince1970)
                sessionStore.setClockOffset(baseUrl: endpoint.baseUrl, offsetSec: adjusted)
                return try await performHandshake(
                    endpoint: endpoint,
                    timeout: timeout,
                    clockOffset: adjusted,
                    allowClockRetry: false
                )
            }
        }
        guard (200..<300).contains(http.statusCode) else {
            throw OhpHttpError(statusCode: http.statusCode, body: respData)
        }
        guard let respText = String(data: respData, encoding: .utf8),
              let jv = try? JSONValue.parseJSONString(respText),
              let obj = jv.objectValue else {
            throw OhpHttpError(statusCode: 502, body: Data())
        }
        let ticket = (obj["ticket"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let serverNonce = (obj["server_nonce"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawExp = obj["expires_in"]?.doubleValue ?? 600.0
        let expiresIn = rawExp.isFinite ? min(max(10.0, rawExp), 86_400.0) : 600.0
        guard !ticket.isEmpty && !serverNonce.isEmpty else {
            throw OhpHttpError(statusCode: 401, body: Data())
        }
        let nowWall = Date().timeIntervalSince1970
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let srvTimeOpt: TimeInterval? = {
            guard let v = obj["server_time"]?.doubleValue,
                  v.isFinite,
                  v >= minValidServerTimeSec,
                  v <= maxValidServerTimeSec else { return nil }
            return v
        }()
        let effOffset = clampClockOffset(srvTimeOpt.map { $0 - nowWall } ?? effInitialOffset)
        let srvWall = nowWall + effOffset
        let margin = computeRefreshMargin(expiresIn: expiresIn)
        let sessionKey = deriveSessionKey(clientNonce: clientNonce, serverNonce: serverNonce)
        let cached = CachedSession(
            ticket: ticket,
            sessionKey: sessionKey,
            expiresAtUptime: nowUptime + expiresIn,
            expiresAtWall: srvWall + expiresIn,
            refreshMarginSec: margin,
            clockOffsetSec: effOffset
        )
        sessionStore.put(baseUrl: endpoint.baseUrl, session: cached)
        return cached
    }

    internal static func executeOhpRequest(
        endpoint: ParsedEndpoint,
        pathWithQuery: String,
        method: String,
        body: Data,
        extraHeaders: [String: String],
        timeout: TimeInterval,
        forceHandshake: Bool
    ) async throws -> (Data, String) {
        let cleanPath = normalizeRequestPath(pathWithQuery)
        guard let url = URL(string: "\(endpoint.baseUrl)\(cleanPath)") else {
            throw OhpHttpError(statusCode: 400, body: Data())
        }

        let effMethod = method.uppercased()
        let effBody = (effMethod == "GET" || effMethod == "HEAD") ? Data() : body
        var didRefresh401 = false
        var didRetry409 = false
        var didRetry429 = false
        var failedTicket: String?
        var forceFirst = forceHandshake

        while true {
            let session = try await handshakeCoordinator.ensureSession(
                endpoint: endpoint,
                failedTicket: failedTicket,
                force: forceFirst,
                timeout: min(timeout, 8.0)
            )
            forceFirst = false
            let usedTicket = session.ticket

            let ts = String(safeTimestampInt64(offsetSec: session.clockOffsetSec))
            let hmacHeaders = buildHmacHeaders(
                sessionKey: session.sessionKey,
                method: effMethod,
                pathWithQuery: cleanPath,
                body: effBody,
                ticket: usedTicket,
                timestamp: ts
            )

            var req = URLRequest(url: url, timeoutInterval: timeout)
            req.httpMethod = effMethod
            if effMethod != "GET" && effMethod != "HEAD" {
                req.httpBody = effBody
            }
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
            for (k, v) in hmacHeaders { req.setValue(v, forHTTPHeaderField: k) }

            let urlSession = makeSession(for: endpoint.host, timeout: timeout)
            defer { urlSession.finishTasksAndInvalidate() }

            let (respData, http) = try await runBoundedRequest(req, on: urlSession)
            if http.statusCode == 401 && !didRefresh401 {
                didRefresh401 = true
                if let srvTime = extractServerTime(body: respData, response: http) {
                    sessionStore.setClockOffset(baseUrl: endpoint.baseUrl, offsetSec: srvTime - Date().timeIntervalSince1970)
                }
                failedTicket = usedTicket
                continue
            }
            if http.statusCode == 409 && !didRetry409,
               let srvTime = extractServerTime(body: respData, response: http) {
                didRetry409 = true
                sessionStore.setClockOffset(baseUrl: endpoint.baseUrl, offsetSec: srvTime - Date().timeIntervalSince1970)
                failedTicket = nil
                continue
            }
            if http.statusCode == 429 && !didRetry429 {
                didRetry429 = true
                var backoffSec = 1.5
                if let ra = http.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let parsed = Double(ra), parsed > 0 {
                    backoffSec = min(parsed, 5.0)
                }
                try await Task.sleep(nanoseconds: UInt64(backoffSec * 1_000_000_000))
                failedTicket = nil
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw OhpHttpError(statusCode: http.statusCode, body: respData)
            }
            let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            return (respData, ct)
        }
    }

    private static func probeLegacyHealth(endpoint: ParsedEndpoint, timeout: TimeInterval) async -> Bool {
        guard let url = URL(string: "\(endpoint.baseUrl)/health") else { return false }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let urlSession = makeSession(for: endpoint.host, timeout: timeout)
        defer { urlSession.finishTasksAndInvalidate() }
        guard let (_, http) = try? await runBoundedRequest(req, on: urlSession) else { return false }
        return (200..<300).contains(http.statusCode)
    }

    internal static func mapHttpError(_ code: Int, body: Data = Data()) -> (error: String, code: String) {
        if code == 422 {
            let detail = parseErrorDetail(body)
            if !detail.isEmpty {
                return (detail, "BAD_REQUEST")
            }
        }
        switch code {
        case 401: return ("服务校验失败", "AUTH_FAILED")
        case 403: return ("访问被拒绝", "FORBIDDEN")
        case 404: return ("识别接口不存在", "NOT_FOUND")
        case 413: return ("文件体积过大", "PAYLOAD_TOO_LARGE")
        case 429: return ("请求过于频繁", "RATE_LIMITED")
        case 400, 415, 422: return ("图片格式不支持", "BAD_REQUEST")
        case 500...599: return ("识别服务异常", "SERVER_ERROR")
        default: return ("识别请求失败", "HTTP_ERROR")
        }
    }

    internal static func mapNetworkError(_ error: Error) -> (error: String, code: String) {
        if error is OhpResponseTooLargeError {
            return ("响应体积超出上限", "RESPONSE_TOO_LARGE")
        }
        if error is OhpRedirectBlockedError {
            return ("服务重定向已拦截", "REDIRECT_BLOCKED")
        }
        if let urlErr = error as? URLError, urlErr.code == .timedOut {
            return ("连接超时", "TIMEOUT")
        }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorTimedOut {
            return ("连接超时", "TIMEOUT")
        }
        return ("无法连接识别服务", "CONNECTION_ERROR")
    }

    // MARK: - Byte & Hex Helpers

    private static func randomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return hexEncode(Data(bytes))
    }

    private static func hexEncode(_ data: Data) -> String {
        let chars = Array("0123456789abcdef".utf8)
        var out = [UInt8](repeating: 0, count: data.count * 2)
        for (i, b) in data.enumerated() {
            out[i * 2] = chars[Int(b >> 4)]
            out[i * 2 + 1] = chars[Int(b & 0x0F)]
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func hexDecode(_ hex: String) -> Data? {
        let utf8 = Array(hex.utf8)
        guard utf8.count % 2 == 0 else { return nil }
        var out = Data(capacity: utf8.count / 2)
        var i = 0
        while i < utf8.count {
            guard let hi = hexNibble(utf8[i]), let lo = hexNibble(utf8[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
            i += 2
        }
        return out
    }

    private static func hexNibble(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: return b - 0x30
        case 0x41...0x46: return b - 0x41 + 10
        case 0x61...0x66: return b - 0x61 + 10
        default: return nil
        }
    }
}

internal final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = NoRedirectSessionDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

internal actor OcrHandshakeCoordinator {
    private var inFlight: [String: (id: UUID, task: Task<OcrClient.CachedSession, Error>)] = [:]

    func ensureSession(
        endpoint: OcrClient.ParsedEndpoint,
        failedTicket: String? = nil,
        force: Bool = false,
        timeout: TimeInterval,
        store: OcrClient.SessionStore = OcrClient.sessionStore,
        handshakeFn: @escaping @Sendable (OcrClient.ParsedEndpoint, TimeInterval) async throws -> OcrClient.CachedSession = { ep, to in
            try await OcrClient.performHandshake(endpoint: ep, timeout: to)
        }
    ) async throws -> OcrClient.CachedSession {
        if !force, let fresh = store.getFresh(baseUrl: endpoint.baseUrl, failedTicket: failedTicket) {
            return fresh
        }
        if let existing = inFlight[endpoint.baseUrl] {
            let joined = try await existing.task.value
            if !force && OcrClient.isSessionFresh(joined, failedTicket: failedTicket) {
                return joined
            }
        }
        if !force, let fresh = store.getFresh(baseUrl: endpoint.baseUrl, failedTicket: failedTicket) {
            return fresh
        }
        let id = UUID()
        let task = Task<OcrClient.CachedSession, Error> {
            try await handshakeFn(endpoint, timeout)
        }
        inFlight[endpoint.baseUrl] = (id, task)
        defer {
            if inFlight[endpoint.baseUrl]?.id == id {
                inFlight.removeValue(forKey: endpoint.baseUrl)
            }
        }
        return try await task.value
    }
}

internal actor OcrAutoIndexSerialQueue {
    private var tail: Task<Void, Never>?

    func enqueue(_ operation: @escaping @Sendable () async -> OcrClient.RecognizeResult) async -> OcrClient.RecognizeResult {
        if Task.isCancelled {
            return OcrClient.RecognizeResult(ok: false, error: "已取消", code: "CANCELLED")
        }
        let previous = tail
        let current = Task<OcrClient.RecognizeResult, Never> {
            if let previous {
                await previous.value
            }
            if Task.isCancelled {
                return OcrClient.RecognizeResult(ok: false, error: "已取消", code: "CANCELLED")
            }
            return await operation()
        }
        tail = Task<Void, Never> {
            _ = await current.value
        }
        return await withTaskCancellationHandler {
            await current.value
        } onCancel: {
            current.cancel()
        }
    }
}
