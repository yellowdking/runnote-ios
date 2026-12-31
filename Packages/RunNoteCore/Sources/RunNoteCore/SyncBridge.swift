import CryptoKit
import Foundation
import SyncToolSDK

// MARK: - High-Level Multi-Device E2EE Sync Bridge

public final class SyncBridge: @unchecked Sendable {
    public enum RelayMode: String, Codable, Sendable {
        case offline
        case builtin
        case builtinCn = "builtin_cn"
        case custom
    }

    public struct RelayPingResult: Sendable, Equatable {
        public let ok: Bool
        public let latencyMs: Int64
        public let statusText: String
        public let error: String

        public init(ok: Bool, latencyMs: Int64 = 0, statusText: String = "", error: String = "") {
            self.ok = ok
            self.latencyMs = latencyMs
            self.statusText = statusText
            self.error = error
        }
    }

    public struct RelayStatus: Sendable, Equatable {
        public let mode: RelayMode
        public let hasBuiltin: Bool
        public let customUriSet: Bool
        public let deviceLabel: String
        public let deviceId: String
        public let deviceCount: Int
        public let configured: Bool
        public let statusText: String

        public init(
            mode: RelayMode,
            hasBuiltin: Bool,
            customUriSet: Bool,
            deviceLabel: String,
            deviceId: String,
            deviceCount: Int,
            configured: Bool,
            statusText: String
        ) {
            self.mode = mode
            self.hasBuiltin = hasBuiltin
            self.customUriSet = customUriSet
            self.deviceLabel = deviceLabel
            self.deviceId = deviceId
            self.deviceCount = deviceCount
            self.configured = configured
            self.statusText = statusText
        }
    }

    public struct PairedDevice: Codable, Sendable, Equatable, Identifiable {
        public var id: String { deviceId }
        public let deviceId: String
        public let label: String
        public let platform: String
        public let pairedAt: Int64

        public init(deviceId: String, label: String, platform: String, pairedAt: Int64) {
            self.deviceId = deviceId
            self.label = label
            self.platform = platform
            self.pairedAt = pairedAt
        }
    }

    public struct InboxItem: Sendable, Equatable, Identifiable {
        public var id: String { itemId }
        public let itemId: String
        public let noteId: String
        public let title: String
        public let noteType: String
        public let senderDeviceId: String
        public let senderLabel: String
        public let senderPlatform: String
        public let totalBytes: Int64
        public let createdAt: Int64
        public let expiresAt: Int64
        public let updatedAt: String

        public init(
            itemId: String,
            noteId: String,
            title: String,
            noteType: String,
            senderDeviceId: String,
            senderLabel: String,
            senderPlatform: String,
            totalBytes: Int64,
            createdAt: Int64,
            expiresAt: Int64,
            updatedAt: String
        ) {
            self.itemId = itemId
            self.noteId = noteId
            self.title = title
            self.noteType = noteType
            self.senderDeviceId = senderDeviceId
            self.senderLabel = senderLabel
            self.senderPlatform = senderPlatform
            self.totalBytes = totalBytes
            self.createdAt = createdAt
            self.expiresAt = expiresAt
            self.updatedAt = updatedAt
        }
    }

    public struct SendNoteResult: Sendable, Equatable {
        public let msgId: String
        public let itemId: String
        public let mode: String
        public let totalBytes: Int64
        public let peerLabel: String
        public let summary: NoteSummary?

        public init(msgId: String, itemId: String, mode: String, totalBytes: Int64, peerLabel: String, summary: NoteSummary?) {
            self.msgId = msgId
            self.itemId = itemId
            self.mode = mode
            self.totalBytes = totalBytes
            self.peerLabel = peerLabel
            self.summary = summary
        }
    }

    public struct PairOfferInfo: Sendable, Equatable {
        public let roomId: String
        public let displayCode: String
        public let pairUri: String
        public let qrSvg: String
        public let qrMatrix: [[Bool]]
        public let mode: Int
        public let expiresAt: Int64

        public init(roomId: String, displayCode: String, pairUri: String, qrSvg: String, qrMatrix: [[Bool]], mode: Int, expiresAt: Int64) {
            self.roomId = roomId
            self.displayCode = displayCode
            self.pairUri = pairUri
            self.qrSvg = qrSvg
            self.qrMatrix = qrMatrix
            self.mode = mode
            self.expiresAt = expiresAt
        }
    }

    public enum SmartAcceptResult: Sendable {
        case paired(device: PairedDevice, pulledNotes: [IncomingMergeResult])
        case received(merged: IncomingMergeResult)
    }

    public static let defaultDeviceLabel: String = "润记 iOS"
    public static let inactiveDeviceRetentionSec: Int64 = 7 * 86_400
    public static let relayDeployCommand: String =
        "# 1. 初始化并输出中继链接（将 1.2.3.4 替换为服务器公网 IP）\n" +
        "docker run --rm -e SYNCTOOL_PUBLIC_HOST=1.2.3.4 -v synctool_data:/data bbplin/synctool:latest init\n\n" +
        "# 2. 后台启动中继服务（放行 TCP 54843）\n" +
        "docker run -d --name synctool-relay --restart unless-stopped -p 54843:54843 -e SYNCTOOL_PUBLIC_HOST=1.2.3.4 -e SYNCTOOL_SPOOL_EPHEMERAL_WRAP=true -v synctool_data:/data bbplin/synctool:latest"

    private static let builtinAppId = Data("com.yellowdking.runnote".utf8)
    private static let builtinRelayDomain = Data("runnote:builtin-relay:v1".utf8)
    private static let builtinCnRelayDomain = Data("runnote:builtin-relay-cn:v1".utf8)
    private static let builtinRelaySealedHex = ""
    private static let builtinCnRelaySealedHex =
        "a0b3d70855f8a936e8f3f5045d81f100c56d3110c9bb284749f5e7d70e6d67a8" +
        "17689f017a429b8d3ffe94b04beb9d8aade48ab1208b831186d0c32ead4a5f36" +
        "befa298100922ba79ede42f3caa6521eb74486b12d0cc91a659efabedd2bd317" +
        "44e1ce81275be6d38de4a68cde30fee5701f71e6001004e34777dc83f02f3277" +
        "664f48f6ea7a87d003fb55c60e6f54da86314e1040153e6a91e26d9a95ae7b8c" +
        "c1224b3ce412aa472f3afe89"
    private static let cnRelayPassSha256 = "3653351a69ff17d6cc59561cc83999e5e727b8d65a900def8baf079d3a64328a"

    private static let relayExtractRegex = try! NSRegularExpression(pattern: #"synctool://relay[^\s"'`<>|;]+"#, options: [.caseInsensitive])
    private static let pairExtractRegex = try! NSRegularExpression(pattern: #"synctool://(?:pair|oneshot)[^\s"'`<>|;]+"#, options: [.caseInsensitive])
    private static let trimUriPunctuation = CharacterSet(charactersIn: " \t\r\n'\"`<>.,;)]}")

    private static let errorCodeMap: [String: String] = [
        "ERR_BAD_REQUEST": "请求参数无效",
        "ERR_URI_INVALID": "链接格式不正确",
        "ERR_RELAY_UNREACHABLE": "无法连接中继服务",
        "ERR_TLS_PIN_MISMATCH": "中继证书校验未通过",
        "ERR_TLS_CERT_INVALID": "中继证书无效",
        "ERR_AUTH_FAILED": "中继认证失败",
        "ERR_UNAUTHORIZED_TOKEN": "设备授权已失效，请重新配对",
        "ERR_DEVICE_UNTRUSTED": "设备未配对或已被移除",
        "ERR_HANDSHAKE_TIMEOUT": "等待对方响应超时",
        "ERR_PIPE_PEER_TIMEOUT": "等待接收方超时",
        "ERR_SAS_MISMATCH": "核验码不匹配，已取消",
        "ERR_ROOM_BURNED": "配对会话已失效，请重试",
        "ERR_ROOM_BUSY": "房间已被占用，请重试",
        "ERR_NOT_FOUND": "未找到对应记录或已过期",
        "ERR_SPOOL_DISABLED": "中继未开启离线暂存",
        "ERR_OFFLINE_QUOTA_EXCEEDED": "暂存空间不足",
        "ERR_RATE_LIMITED": "操作过于频繁，请稍后再试",
        "ERR_CLOCK_SKEW": "本机系统时间偏差过大",
        "ERR_KEYSTORE_ERROR": "同步配置异常，请重新配置中继",
        "ERR_CANCELLED": "已取消",
        "ERR_CRYPTO_DECRYPT_FAILED": "数据校验失败",
        "ERR_CRYPTO_SIGNATURE_INVALID": "签名校验失败",
        "ERR_CRYPTO_HANDSHAKE_FAILED": "连接建立失败，请重试",
        "ERR_HASH_MISMATCH": "文件完整性校验失败",
        "ERR_MSG_REPLAY_DETECTED": "重复消息已忽略",
        "ERR_REPLAY_DETECTED": "重复消息已忽略",
        "ERR_DOWNLOAD_LIMIT_EXCEEDED": "接收次数已达上限",
        "ERR_INVALID_STATE": "当前状态不可执行此操作",
        "ERR_CONFLICT": "状态冲突，请重试",
        "ERR_CHUNK_TOO_LARGE": "单次数据过大",
        "ERR_STREAM_TRUNCATED": "数据接收不完整，请重试",
        "ERR_UNSUPPORTED_VERSION": "组件版本不兼容，请升级",
        "ERR_INTERRUPTED_RESUMABLE": "传输中断，可重试继续",
        "ERR_MANIFEST_INVALID": "同步数据格式异常",
        "ERR_STORAGE_IO": "本地读写失败"
    ]

    private let vault: VaultManager
    internal let keyStore: VaultSyncKeyStore
    public private(set) var sharedSpaces: SharedSpaceCoordinator!
    public let webShare: WebShareService
    private let tempDir: URL?
    private let lockObj = NSLock()
    private var cachedClient: SyncClient?
    private var cachedRelayUri: String = ""
    private var cachedDeviceLabel: String = ""
    private var cachedEpoch: UInt64 = 0
    private var inFlightResolve: (id: UUID, uri: String, label: String, epoch: UInt64, task: Task<SyncClient, Error>)?
    private var activeRoomEntry: (token: UUID, cancel: @Sendable () -> Void)?
    private var lastInactivePruneEpoch: Int64 = 0

    public init(vault: VaultManager, tempDir: URL? = nil) {
        self.vault = vault
        let ks = VaultSyncKeyStore(vault: vault)
        self.keyStore = ks
        self.webShare = WebShareService(vault: vault, keyStore: ks)
        self.tempDir = tempDir
        self.sharedSpaces = SharedSpaceCoordinator(vault: vault, keyStore: ks, bridge: self)
        if tempDir == nil {
            Self.sweepStaleSyncTempDirs()
        }
    }

    internal static func sweepStaleSyncTempDirs(
        in baseTmp: URL = FileManager.default.temporaryDirectory,
        maxAgeSec: TimeInterval = 3600
    ) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-max(0, maxAgeSec))
        guard let entries = try? fm.contentsOfDirectory(
            at: baseTmp,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for url in entries where url.lastPathComponent.hasPrefix("synctool-tmp-") {
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard vals?.isDirectory == true else { continue }
            if maxAgeSec <= 0 || (vals?.contentModificationDate ?? .distantPast) <= cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    // MARK: - Sealed Built-in Relay Unsealing

    private static func unsealRelayWithDomain(hex: String, domain: Data) -> String {
        guard let raw = hexDecode(hex), !raw.isEmpty else { return "" }
        var stream = Data()
        var ctr: UInt32 = 0
        let symKey = SymmetricKey(data: builtinAppId)
        while stream.count < raw.count {
            var ctrBE = ctr.bigEndian
            var msg = Data(domain)
            Swift.withUnsafeBytes(of: &ctrBE) { msg.append(contentsOf: $0) }
            let mac = HMAC<SHA256>.authenticationCode(for: msg, using: symKey)
            stream.append(contentsOf: mac)
            ctr &+= 1
        }
        var out = [UInt8](repeating: 0, count: raw.count)
        for i in 0..<raw.count { out[i] = raw[i] ^ stream[i] }
        let s = (String(bytes: out, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return s.lowercased().hasPrefix("synctool://relay") ? s : ""
    }

    internal static func unsealBuiltinRelayUri() -> String {
        unsealRelayWithDomain(hex: builtinRelaySealedHex, domain: builtinRelayDomain)
    }

    internal static func unsealCnBuiltinRelayUri() -> String {
        unsealRelayWithDomain(hex: builtinCnRelaySealedHex, domain: builtinCnRelayDomain)
    }

    public static func verifyCnRelayPasscode(_ raw: String) -> Bool {
        RelayGate.verifyPasscode(raw)
    }

    public static var hasBuiltinRelay: Bool {
        !unsealCnBuiltinRelayUri().isEmpty
    }

    public static func redactSecrets(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var out = Redact.message(text)
        let cnUri = unsealCnBuiltinRelayUri()
        if !cnUri.isEmpty {
            out = out.replacingOccurrences(of: cnUri, with: "[已隐藏]")
            if let profile = try? SyncUri.parseRelayUri(cnUri) {
                let ep = profile.endpoint
                if !ep.isEmpty {
                    out = out.replacingOccurrences(of: ep, with: "[已隐藏]")
                    if let encodedEp = ep.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
                        out = out.replacingOccurrences(of: encodedEp, with: "[已隐藏]")
                    }
                }
                if let u = URL(string: ep), let h = u.host, !h.isEmpty {
                    if let p = u.port {
                        out = out.replacingOccurrences(of: "https://\(h):\(p)", with: "[已隐藏]")
                        out = out.replacingOccurrences(of: "http://\(h):\(p)", with: "[已隐藏]")
                        out = out.replacingOccurrences(of: "\(h):\(p)", with: "[已隐藏]")
                    }
                    out = out.replacingOccurrences(of: "https://\(h)", with: "[已隐藏]")
                    out = out.replacingOccurrences(of: "http://\(h)", with: "[已隐藏]")
                    out = out.replacingOccurrences(of: h, with: "[已隐藏]")
                }
            }
        }
        return out
    }

    internal static func extractRelayUri(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let m = relayExtractRegex.firstMatch(in: trimmed, options: [], range: range),
              let r = Range(m.range, in: trimmed) else { return "" }
        let cand = String(trimmed[r]).trimmingCharacters(in: trimUriPunctuation)
        return cand.lowercased().hasPrefix("synctool://relay") ? cand : ""
    }

    internal static func extractPairInput(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if let m = pairExtractRegex.firstMatch(in: trimmed, options: [], range: range),
           let r = Range(m.range, in: trimmed) {
            return String(trimmed[r]).trimmingCharacters(in: trimUriPunctuation)
        }
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n'\"`<>"))
    }

    private static func mapError(_ error: Error, fallback: String = "同步操作失败") -> SyncUserError {
        if let ue = error as? SyncUserError {
            return SyncUserError(code: ue.code, message: redactSecrets(ue.message))
        }
        if let se = error as? SyncError {
            let msg = errorCodeMap[se.wireCode] ?? errorCodeMap[se.code.rawValue] ?? fallback
            return SyncUserError(code: se.wireCode, message: redactSecrets(msg))
        }
        if error is CancellationError {
            return SyncUserError(code: "ERR_CANCELLED", message: "已取消")
        }
        if let ve = error as? VaultError {
            return SyncUserError(code: "ERR_VAULT", message: redactSecrets(ve.errorDescription ?? fallback))
        }
        return SyncUserError(code: "ERR_SYNC", message: redactSecrets(fallback))
    }

    private static func unixTsToIso(_ ts: Int64) -> String {
        guard ts > 0 else { return "" }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        return fmt.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    // MARK: - Client Management

    internal func resolveClientInternal() async throws -> SyncClient {
        try await resolveClient()
    }

    private func resolveClient(overrideRelay: RelayProfile? = nil, labelOverride: String = "") async throws -> SyncClient {
        guard vault.isUnlocked else { throw VaultError.locked }
        let cfg = try await keyStore.getRelayConfig()
        let cleanOverrideLabel = labelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let effLabel = cleanOverrideLabel.isEmpty ? cfg.label : String(cleanOverrideLabel.prefix(64))
        if !cleanOverrideLabel.isEmpty && cleanOverrideLabel != cfg.label {
            try await keyStore.setLocalLabel(effLabel)
        }

        if cfg.mode == .builtin || cfg.mode == .offline {
            throw SyncUserError(code: "ERR_RELAY_DISABLED", message: "连接失败")
        }

        if let customProfile = overrideRelay {
            return try SyncClient(
                relay: customProfile,
                keyStore: keyStore,
                appId: NoteParcelCodec.appId,
                deviceLabel: effLabel,
                platform: "ios",
                tempDir: tempDir
            )
        }

        let targetUri: String
        switch cfg.mode {
        case .custom:
            guard !cfg.customUri.isEmpty else {
                throw SyncUserError(code: "ERR_NOT_CONFIGURED", message: "未配置自定义中继")
            }
            targetUri = cfg.customUri
        case .builtinCn:
            targetUri = Self.unsealCnBuiltinRelayUri()
            guard !targetUri.isEmpty else {
                throw SyncUserError(code: "ERR_NOT_CONFIGURED", message: "未配置同步中继")
            }
        case .builtin, .offline:
            throw SyncUserError(code: "ERR_RELAY_DISABLED", message: "连接失败")
        }

        let curEpoch = vault.stateEpoch
        lockObj.lock()
        if let existing = cachedClient,
           cachedRelayUri == targetUri,
           cachedDeviceLabel == effLabel,
           cachedEpoch == curEpoch {
            lockObj.unlock()
            return existing
        }
        if let inflight = inFlightResolve,
           inflight.uri == targetUri,
           inflight.label == effLabel,
           inflight.epoch == curEpoch {
            let joinedTask = inflight.task
            lockObj.unlock()
            return try await joinedTask.value
        }

        let stale = cachedClient
        cachedClient = nil
        cachedRelayUri = ""
        cachedDeviceLabel = ""
        cachedEpoch = 0
        let prevInflight = inFlightResolve
        let resolveId = UUID()
        let ks = self.keyStore
        let tmp = self.tempDir
        let buildTask = Task<SyncClient, Error> {
            if let s = stale { await s.close() }
            let profile = try SyncUri.parseRelayUri(targetUri)
            try await ks.saveRelayProfile(profile)
            return try SyncClient(
                relay: profile,
                keyStore: ks,
                appId: NoteParcelCodec.appId,
                deviceLabel: effLabel,
                platform: "ios",
                tempDir: tmp
            )
        }
        inFlightResolve = (resolveId, targetUri, effLabel, curEpoch, buildTask)
        lockObj.unlock()
        prevInflight?.task.cancel()

        do {
            let fresh = try await buildTask.value
            var evicted: SyncClient?
            var accepted = false
            lockObj.lock()
            if inFlightResolve?.id == resolveId {
                inFlightResolve = nil
                if vault.isUnlocked && vault.stateEpoch == curEpoch {
                    if let prev = cachedClient, prev !== fresh {
                        evicted = prev
                    }
                    cachedClient = fresh
                    cachedRelayUri = targetUri
                    cachedDeviceLabel = effLabel
                    cachedEpoch = curEpoch
                    accepted = true
                }
            }
            lockObj.unlock()

            if let ev = evicted {
                await ev.close()
            }
            if !accepted {
                await fresh.close()
                throw vault.isUnlocked ? CancellationError() : VaultError.locked
            }
            return fresh
        } catch {
            lockObj.lock()
            if inFlightResolve?.id == resolveId {
                inFlightResolve = nil
            }
            lockObj.unlock()
            throw error
        }
    }

    private func invalidateCachedClient() async {
        let (stale, inflight): (SyncClient?, Task<SyncClient, Error>?) = {
            lockObj.lock()
            defer { lockObj.unlock() }
            let c = cachedClient
            let inf = inFlightResolve?.task
            cachedClient = nil
            cachedRelayUri = ""
            cachedDeviceLabel = ""
            cachedEpoch = 0
            inFlightResolve = nil
            return (c, inf)
        }()
        inflight?.cancel()
        if let s = stale { await s.close() }
    }

    // MARK: - Relay Configuration & Status

    public func getRelayStatus() async -> RelayStatus {
        let hasBuiltin = Self.hasBuiltinRelay
        guard vault.isUnlocked, let cfg = try? await keyStore.getRelayConfig() else {
            return RelayStatus(
                mode: .builtin,
                hasBuiltin: hasBuiltin,
                customUriSet: false,
                deviceLabel: Self.defaultDeviceLabel,
                deviceId: "",
                deviceCount: 0,
                configured: false,
                statusText: "未配置中继"
            )
        }
        let customSet = !cfg.customUri.isEmpty
        let hasCn = !Self.unsealCnBuiltinRelayUri().isEmpty
        let configured: Bool
        let statusText: String
        switch cfg.mode {
        case .offline:
            configured = false
            statusText = RelayGate.statusLabel(mode: RelayGate.modeOffline)
        case .builtinCn:
            configured = hasCn
            statusText = hasCn ? RelayGate.statusLabel(mode: RelayGate.modeBuiltinCn) : "未配置中继"
        case .builtin:
            configured = false
            statusText = RelayGate.statusLabel(mode: RelayGate.modeBuiltin)
        case .custom:
            configured = customSet
            statusText = RelayGate.statusLabel(mode: RelayGate.modeCustom, customEndpoint: customSet ? "custom" : "")
        }
        return RelayStatus(
            mode: cfg.mode,
            hasBuiltin: hasBuiltin,
            customUriSet: customSet,
            deviceLabel: cfg.label,
            deviceId: cfg.deviceId,
            deviceCount: cfg.deviceCount,
            configured: configured,
            statusText: statusText
        )
    }

    public func useDefaultRelay(deviceLabel: String = "") async -> RelayPingResult {
        do {
            try await keyStore.setRelayMode(mode: .builtin, customUri: "", deviceLabel: deviceLabel)
            await invalidateCachedClient()
            return RelayPingResult(ok: true, latencyMs: 0, statusText: "未配置中继")
        } catch {
            let mapped = Self.mapError(error, fallback: "切换默认中继失败")
            return RelayPingResult(ok: false, error: mapped.message)
        }
    }

    public func useCnBuiltinRelay(passcode: String, deviceLabel: String = "") async -> RelayPingResult {
        guard Self.verifyCnRelayPasscode(passcode) else {
            return RelayPingResult(ok: false, error: "口令错误")
        }
        guard !Self.unsealCnBuiltinRelayUri().isEmpty else {
            return RelayPingResult(ok: false, error: "未内置中继")
        }
        do {
            let prevLabel = ((try? await keyStore.getLocalLabel()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            try await keyStore.setRelayMode(mode: .builtinCn, customUri: "", deviceLabel: deviceLabel)
            let nextLabel = ((try? await keyStore.getLocalLabel()) ?? Self.defaultDeviceLabel).trimmingCharacters(in: .whitespacesAndNewlines)
            await invalidateCachedClient()
            let res = await ping()
            if res.ok && !nextLabel.isEmpty && nextLabel != prevLabel {
                Task { await self.broadcastDeviceRenameBestEffort(newLabel: nextLabel) }
            }
            return res
        } catch {
            let mapped = Self.mapError(error, fallback: "切换中继失败")
            return RelayPingResult(ok: false, error: mapped.message)
        }
    }

    public func configureCustomRelay(rawUri: String, deviceLabel: String = "") async -> RelayPingResult {
        let extracted = Self.extractRelayUri(rawUri)
        guard !extracted.isEmpty else {
            return RelayPingResult(ok: false, error: "链接格式不正确")
        }
        do {
            let prevLabel = ((try? await keyStore.getLocalLabel()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = try SyncUri.parseRelayUri(extracted)
            let normalizedUri = try SyncUri.formatRelayUri(profile)
            try await keyStore.setRelayMode(mode: .custom, customUri: normalizedUri, deviceLabel: deviceLabel)
            let nextLabel = ((try? await keyStore.getLocalLabel()) ?? Self.defaultDeviceLabel).trimmingCharacters(in: .whitespacesAndNewlines)
            await invalidateCachedClient()
            let res = await ping()
            if res.ok {
                if let client = try? await resolveClient() {
                    _ = try? await client.registerMailbox()
                }
                if !nextLabel.isEmpty && nextLabel != prevLabel {
                    Task { await self.broadcastDeviceRenameBestEffort(newLabel: nextLabel) }
                }
            }
            return res
        } catch {
            let mapped = Self.mapError(error, fallback: "配置中继失败")
            return RelayPingResult(ok: false, error: mapped.message)
        }
    }

    @discardableResult
    public func setDeviceLabel(_ label: String, waitForBroadcast: Bool = false) async -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let effLabel = trimmed.isEmpty ? Self.defaultDeviceLabel : String(trimmed.prefix(64))
        let prevLabel = ((try? await keyStore.getLocalLabel()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        try? await keyStore.setLocalLabel(effLabel)
        await invalidateCachedClient()
        if effLabel != prevLabel {
            if waitForBroadcast {
                await broadcastDeviceRenameBestEffort(newLabel: effLabel)
            } else {
                Task { await self.broadcastDeviceRenameBestEffort(newLabel: effLabel) }
            }
        }
        return effLabel
    }

    internal func broadcastDeviceRenameBestEffort(newLabel: String) async {
        guard vault.isUnlocked else { return }
        guard let client = try? await resolveClient(labelOverride: newLabel),
              let identity = try? await client.getIdentity(),
              let peers = try? await keyStore.listDevices(),
              !peers.isEmpty else { return }
        let nowSec = Int64(Date().timeIntervalSince1970)
        let parcel = NoteParcelCodec.encodeDeviceRenameParcel(
            deviceId: identity.deviceId,
            label: newLabel,
            platform: "ios",
            updatedAt: nowSec
        )
        for peer in peers where !peer.revoked && !peer.outboundDepositToken.isEmpty {
            _ = try? await client.sendToPeer(
                targetDeviceId: peer.deviceId,
                parcel: parcel,
                options: SendOptions(deliveryMode: DeliveryMode.spool)
            )
        }
    }

    public func ping() async -> RelayPingResult {
        let startNs = DispatchTime.now().uptimeNanoseconds
        do {
            let client = try await resolveClient()
            let pong = try await client.ping()
            let ms = max(1, pong.rttMs)
            DiagLogger.shared.record(domain: "sync", code: "OK", stage: "ping", ok: true, durationMs: Int(ms))
            return RelayPingResult(ok: true, latencyMs: ms, statusText: "已连通 \(ms)ms")
        } catch {
            let mapped = Self.mapError(error, fallback: "无法连接中继服务")
            let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(domain: "sync", code: mapped.code, stage: "ping", ok: false, durationMs: ms, detail: mapped.message)
            return RelayPingResult(ok: false, error: mapped.message)
        }
    }

    public func pingRelayDraft(rawUri: String) async -> RelayPingResult {
        let extracted = Self.extractRelayUri(rawUri)
        guard !extracted.isEmpty else {
            return RelayPingResult(ok: false, error: "链接格式不正确")
        }
        do {
            let profile = try SyncUri.parseRelayUri(extracted)
            let tempClient = try SyncClient(
                relay: profile,
                keyStore: MemoryKeyStore(),
                appId: NoteParcelCodec.appId,
                deviceLabel: Self.defaultDeviceLabel,
                platform: "ios",
                tempDir: tempDir
            )
            defer {
                Task { await tempClient.close() }
            }
            let pong = try await tempClient.ping()
            let ms = max(1, pong.rttMs)
            return RelayPingResult(ok: true, latencyMs: ms, statusText: "已连通 \(ms)ms")
        } catch {
            let mapped = Self.mapError(error, fallback: "无法连接中继服务")
            return RelayPingResult(ok: false, error: mapped.message)
        }
    }

    // MARK: - Device Management & 7-Day Inactive Auto-Prune

    public var hasActiveRoomSession: Bool {
        lockObj.lock()
        defer { lockObj.unlock() }
        return activeRoomEntry != nil
    }

    public func listDevices(pruneBeforeListing: Bool = true) async -> [PairedDevice] {
        guard vault.isUnlocked else { return [] }
        if pruneBeforeListing {
            _ = await pruneInactiveDevices(force: false)
        }
        guard let cards = try? await keyStore.listDevices() else { return [] }
        return cards.map {
            PairedDevice(deviceId: $0.deviceId, label: $0.label, platform: $0.platform, pairedAt: $0.pairedAt)
        }
    }

    public func removeDevice(deviceId: String, notifyPeer: Bool = true) async throws {
        let cleanId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if notifyPeer {
            _ = await sharedSpaces.sendDeviceUnpairBestEffort(targetDeviceId: cleanId)
        }
        do {
            let client = try await resolveClient()
            try await client.revokeDevice(deviceId: cleanId)
        } catch {
            if var card = try? await keyStore.getDevice(cleanId) {
                if !card.inboundTokenId.isEmpty {
                    card.revoked = true
                    card.pendingTokenDelete = true
                    try? await keyStore.putDevice(card)
                    try? await keyStore.addPendingTokenDelete(card.inboundTokenId)
                } else {
                    try? await keyStore.deleteDevice(cleanId)
                }
            }
        }
        await sharedSpaces.removePeerFromAllSpaces(cleanId)
        try? await keyStore.clearDeviceActivityMeta(cleanId)
        try? vault.clearAutoPushForPeer(peerId: cleanId)
    }

    @discardableResult
    public func pruneInactiveDevices(
        force: Bool = false,
        now: Date = Date(),
        maxIdleSec: Int64 = SyncBridge.inactiveDeviceRetentionSec
    ) async -> Int {
        guard vault.isUnlocked, !hasActiveRoomSession else { return 0 }
        let nowSec = Int64(now.timeIntervalSince1970)
        guard nowSec >= 1_700_000_000 else { return 0 }

        lockObj.lock()
        let prevPrune = lastInactivePruneEpoch
        if !force && prevPrune > 0 && nowSec >= prevPrune && (nowSec - prevPrune) < 3600 {
            lockObj.unlock()
            return 0
        }
        lastInactivePruneEpoch = nowSec
        lockObj.unlock()

        let fallbackEpochs = vault.maxPeerLastSyncedEpochByDevice()
        try? await keyStore.ensureTransferActivityMigrated(fallbackSyncEpochs: fallbackEpochs, nowSec: nowSec)
        guard let candidates = try? await keyStore.getInactiveDeviceCandidates(nowSec: nowSec, maxIdleSec: maxIdleSec),
              !candidates.isEmpty else {
            return 0
        }

        // Skip revoking peers that still have unpulled incoming notes waiting in inbox
        var peersWithPendingInbox = Set<String>()
        if let pendingItems = try? await listInbox() {
            for item in pendingItems {
                peersWithPendingInbox.insert(item.senderDeviceId.lowercased())
            }
        }

        var pruned = 0
        for devId in candidates where !peersWithPendingInbox.contains(devId.lowercased()) {
            try? await removeDevice(deviceId: devId)
            pruned += 1
        }
        return pruned
    }

    internal func applyAuthenticatedManifestMeta(
        manifest: Manifest,
        client: SyncClient?,
        silentBurnItemId: String?
    ) async -> Bool {
        let isCtrl = NoteParcelCodec.isProfileControlSchema(manifest.schema)
        let senderId = manifest.sender.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let canUpdateLabel: Bool
        let cleanLabel: String
        let effPlat: String
        let msgTs: Int64

        if isCtrl {
            let op = (manifest.inlinePayload?["op"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let claimedId = (manifest.inlinePayload?["deviceId"]?.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            canUpdateLabel = (op == "device_rename") && (claimedId.isEmpty || claimedId == senderId)
            let inlineLabel = manifest.inlinePayload?["label"]?.stringValue ?? ""
            let rawLabel = inlineLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? manifest.sender.label
                : inlineLabel
            cleanLabel = String(rawLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
            let inlinePlat = manifest.inlinePayload?["platform"]?.stringValue ?? ""
            effPlat = inlinePlat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (manifest.sender.platform ?? "")
                : inlinePlat
            msgTs = max(manifest.createdAt, manifest.inlinePayload?["updatedAt"]?.intValue ?? 0)
        } else {
            canUpdateLabel = true
            cleanLabel = String(manifest.sender.label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
            effPlat = manifest.sender.platform ?? ""
            msgTs = manifest.createdAt
        }

        if canUpdateLabel && !senderId.isEmpty && !cleanLabel.isEmpty {
            let changed = (try? await keyStore.updatePeerLabelIfNewer(
                deviceId: senderId,
                newLabel: cleanLabel,
                platform: effPlat,
                msgTs: msgTs
            )) ?? false
            if changed {
                _ = try? vault.updatePeerDeviceLabel(peerId: senderId, label: cleanLabel, platform: effPlat)
            }
        }

        if isCtrl, let itemId = silentBurnItemId, !itemId.isEmpty, let cli = client {
            do {
                let ctrlParcel = try await cli.fetchParcel(itemId: itemId, appId: NoteParcelCodec.appId, autoAck: false)
                ctrlParcel.cleanupTempFiles()
                try? await cli.ackItem(itemId: itemId)
            } catch {
                try? await cli.ackItem(itemId: itemId)
            }
        }
        return isCtrl
    }

    // MARK: - Pairing, One-Shot Send & Smart Accept

    internal func runCancellableRoomForTesting<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await runCancellableRoom(operation)
    }

    private func runCancellableRoom<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let roomToken = UUID()
        let task = Task<T, Error> {
            try await operation()
        }
        lockObj.lock()
        let prevCancel = activeRoomEntry?.cancel
        activeRoomEntry = (roomToken, { task.cancel() })
        lockObj.unlock()
        prevCancel?()

        defer {
            lockObj.lock()
            if activeRoomEntry?.token == roomToken {
                activeRoomEntry = nil
            }
            lockObj.unlock()
        }
        do {
            return try await task.value
        } catch is CancellationError {
            throw CancellationError()
        } catch let se as SyncError where se.code == .errCancelled {
            throw CancellationError()
        } catch {
            throw Self.mapError(error)
        }
    }

    public func pairOffer(
        mode: Int = 1,
        deviceLabel: String = "",
        includeRelay: Bool = true,
        onOfferReady: @escaping @Sendable (PairOfferInfo) async -> Void,
        onSasInputRequired: (@Sendable () async throws -> String)? = nil,
        onSasDisplay: (@Sendable (String) async -> Void)? = nil,
        onSasConfirmRequired: (@Sendable (String) async throws -> Bool)? = nil
    ) async throws -> PairedDevice {
        try await runCancellableRoom {
            let client = try await self.resolveClient(labelOverride: deviceLabel)
            let effConfirm: @Sendable (String) async throws -> Bool = onSasConfirmRequired ?? { _ in true }
            let opts = PairOptions(
                mode: mode,
                label: deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                includeRelay: includeRelay,
                ttlSec: 300,
                onOfferReady: { rawOffer in
                    let matrix = (try? QrCodeGenerator.encodeMatrix(rawOffer.pairUri)) ?? []
                    let svg = (try? QrCodeGenerator.encodeSVG(rawOffer.pairUri)) ?? ""
                    await onOfferReady(
                        PairOfferInfo(
                            roomId: rawOffer.roomId,
                            displayCode: rawOffer.displayCode,
                            pairUri: rawOffer.pairUri,
                            qrSvg: svg,
                            qrMatrix: matrix,
                            mode: rawOffer.mode,
                            expiresAt: rawOffer.expiresAt
                        )
                    )
                },
                onSASInput: onSasInputRequired,
                onSASDisplay: { sas in
                    if let cb = onSasDisplay {
                        Task { await cb(sas) }
                    }
                },
                onSASConfirm: effConfirm
            )
            let card = try await client.initiateDeviceBind(options: opts)
            try? await self.keyStore.recordDeviceTransfer(deviceId: card.deviceId, at: max(card.pairedAt, Int64(Date().timeIntervalSince1970)))
            _ = try? await client.registerMailbox()
            return PairedDevice(deviceId: card.deviceId, label: card.label, platform: card.platform, pairedAt: card.pairedAt)
        }
    }

    public func sendOneShotOffer(
        noteId: String,
        mode: Int = 1,
        includeRelay: Bool = true,
        onOfferReady: @escaping @Sendable (PairOfferInfo) async -> Void,
        onSasInputRequired: (@Sendable () async throws -> String)? = nil
    ) async throws -> SendNoteResult {
        try await runCancellableRoom {
            let client = try await self.resolveClient()
            let identity = try await client.getIdentity()
            let note = try self.vault.getNote(noteId: noteId)
            let ocrText = (try? self.vault.getNoteOcrText(noteId: noteId)) ?? note.syncMeta.ocrText
            let (parcelInput, _) = try NoteParcelCodec.encodeParcel(note: note, ocrText: ocrText, originDeviceId: identity.deviceId, vault: self.vault)

            let opts = PairOptions(
                mode: mode,
                includeRelay: includeRelay,
                ttlSec: 300,
                onOfferReady: { rawOffer in
                    let matrix = (try? QrCodeGenerator.encodeMatrix(rawOffer.pairUri)) ?? []
                    let svg = (try? QrCodeGenerator.encodeSVG(rawOffer.pairUri)) ?? ""
                    await onOfferReady(
                        PairOfferInfo(
                            roomId: rawOffer.roomId,
                            displayCode: rawOffer.displayCode,
                            pairUri: rawOffer.pairUri,
                            qrSvg: svg,
                            qrMatrix: matrix,
                            mode: rawOffer.mode,
                            expiresAt: rawOffer.expiresAt
                        )
                    )
                },
                onSASInput: onSasInputRequired
            )
            let res = try await client.startOneShotSend(parcel: parcelInput, options: opts)
            return SendNoteResult(
                msgId: res.msgId,
                itemId: res.itemId,
                mode: res.mode,
                totalBytes: res.totalBytes,
                peerLabel: "接收方",
                summary: nil
            )
        }
    }

    public func acceptSmartInput(
        rawInput: String,
        deviceLabel: String = "",
        onSasDisplay: (@Sendable (String) async -> Void)? = nil,
        onSasConfirmRequired: (@Sendable (String) async throws -> Bool)? = nil,
        onManifestReady: (@Sendable (String, String) async -> Void)? = nil,
        onStatusHint: (@Sendable (String) async -> Void)? = nil
    ) async throws -> SmartAcceptResult {
        try await runCancellableRoom {
            let cleanInput = Self.extractPairInput(rawInput)
            guard !cleanInput.isEmpty else {
                throw SyncUserError(code: "ERR_URI_INVALID", message: "请输入配对码或扫描二维码")
            }

            let embeddedRelay = try? SyncUri.extractRelayFromPairUri(cleanInput)
            let tempClient = try await self.resolveClient(overrideRelay: embeddedRelay, labelOverride: deviceLabel)
            defer {
                if embeddedRelay != nil {
                    Task { await tempClient.close() }
                }
            }

            await onStatusHint?("正在连接…")
            let effConfirm: @Sendable (String) async throws -> Bool = onSasConfirmRequired ?? { _ in true }
            let sasDisplayHook: @Sendable (String) -> Void = { sas in
                if let cb = onSasDisplay {
                    Task { await cb(sas) }
                }
            }
            let pairOpts = PairOptions(
                label: deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                onSASDisplay: sasDisplayHook,
                onSASConfirm: effConfirm
            )
            let recvOpts = ReceiveOptions(
                onSASDisplay: sasDisplayHook,
                onSASConfirm: effConfirm,
                onManifestReady: { manifest in
                    let inline = manifest.inlinePayload
                    let rawTitle = inline?["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let title = rawTitle.isEmpty ? "同步笔记" : rawTitle
                    let ntype = inline?["noteType"]?.stringValue ?? "text"
                    await onManifestReady?(title, ntype)
                    await onStatusHint?("正在接收：\(title)")
                },
                appId: NoteParcelCodec.appId,
                autoAck: true
            )

            let outcome = try await tempClient.acceptAnyRoom(
                pairInput: cleanInput,
                pairOptions: pairOpts,
                receiveOptions: recvOpts
            )

            switch outcome {
            case .paired(let card):
                if let embedded = embeddedRelay {
                    func canonicalKey(_ profile: RelayProfile) -> (endpoint: String, pins: [String])? {
                        guard let ep = try? SyncCrypto.canonicalRelayOrigin(profile.endpoint), !ep.isEmpty else {
                            return nil
                        }
                        return (ep, profile.resolvedPins)
                    }
                    let embKey = canonicalKey(embedded)
                    let cnKey = (try? SyncUri.parseRelayUri(Self.unsealCnBuiltinRelayUri())).flatMap(canonicalKey)

                    try await self.keyStore.saveRelayProfile(embedded)
                    if let embKey, let cnKey, embKey.endpoint == cnKey.endpoint && embKey.pins == cnKey.pins {
                        try await self.keyStore.setRelayConfig(mode: .builtinCn, customUri: "")
                    } else {
                        let normUri = try SyncUri.formatRelayUri(embedded)
                        try await self.keyStore.setRelayConfig(mode: .custom, customUri: normUri)
                    }
                    await self.invalidateCachedClient()
                }
                try? await self.keyStore.recordDeviceTransfer(deviceId: card.deviceId, at: max(card.pairedAt, Int64(Date().timeIntervalSince1970)))
                _ = try? await tempClient.registerMailbox()
                let pairedDevice = PairedDevice(
                    deviceId: card.deviceId,
                    label: card.label,
                    platform: card.platform,
                    pairedAt: card.pairedAt
                )
                await onStatusHint?("已配对，正在同步笔记…")
                var pulled: [IncomingMergeResult] = []
                for attempt in 0..<4 {
                    if Task.isCancelled { break }
                    if let batch = try? await self.pullInboxFromClient(tempClient), !batch.isEmpty {
                        pulled.append(contentsOf: batch)
                        break
                    }
                    if attempt < 3 {
                        try? await Task.sleep(nanoseconds: 1_300_000_000)
                    }
                }
                return .paired(device: pairedDevice, pulledNotes: pulled)

            case .received(let parcel):
                defer { parcel.cleanupTempFiles() }
                _ = await self.applyAuthenticatedManifestMeta(manifest: parcel.manifest, client: nil, silentBurnItemId: nil)
                let senderId = parcel.manifest.sender.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isTrustedPeer: Bool
                if !senderId.isEmpty, let existing = try? await self.keyStore.getDevice(senderId), !existing.revoked {
                    try? await self.keyStore.recordDeviceTransfer(deviceId: senderId, at: Int64(Date().timeIntervalSince1970))
                    isTrustedPeer = true
                } else {
                    isTrustedPeer = false
                }
                guard let merged = try NoteParcelCodec.importReceivedParcel(parcel, into: self.vault) else {
                    throw SyncUserError(code: "ERR_MANIFEST_INVALID", message: "同步数据格式异常")
                }
                if isTrustedPeer {
                    await self.recordKnownAssetsAfterImport(merged: merged, senderId: senderId)
                }
                return .received(merged: merged)
            }
        }
    }

    // MARK: - Spool Send & Inbox Pull

    public func sendNote(noteId: String, toDeviceId: String) async throws -> SendNoteResult {
        do {
            let client = try await resolveClient()
            let identity = try await client.getIdentity()
            let cleanPeerId = toDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let peerCard = try await keyStore.getDevice(cleanPeerId)
            let peerLabel = peerCard?.label ?? "已配对设备"
            let peerPlatform = peerCard?.platform ?? ""

            let note = try vault.getNote(noteId: noteId)
            let ocrText = (try? vault.getNoteOcrText(noteId: noteId)) ?? note.syncMeta.ocrText
            let ksKnownAssets = (try? await keyStore.getPeerKnownAssets(deviceId: cleanPeerId)) ?? []
            let (parcelInput, inlineMeta) = try NoteParcelCodec.encodeParcel(
                note: note,
                ocrText: ocrText,
                originDeviceId: identity.deviceId,
                vault: vault,
                targetPeerId: cleanPeerId,
                knownAssetIds: ksKnownAssets
            )

            let res = try await client.sendToPeer(
                targetDeviceId: cleanPeerId,
                parcel: parcelInput,
                options: SendOptions(deliveryMode: DeliveryMode.spool)
            )
            try? await keyStore.recordDeviceTransfer(deviceId: cleanPeerId, at: Int64(Date().timeIntervalSince1970))
            if !inlineMeta.allAssetIds.isEmpty {
                try? await keyStore.recordPeerKnownAssets(deviceId: cleanPeerId, assetIds: inlineMeta.allAssetIds)
            }
            let updatedSummary = try? vault.recordNoteSynced(
                noteId: noteId,
                peerId: cleanPeerId,
                peerLabel: peerLabel,
                peerPlatform: peerPlatform,
                syncedHash: inlineMeta.localContentHash,
                peerLastHash: inlineMeta.contentHash,
                syncedRev: inlineMeta.rev,
                localDeviceId: identity.deviceId,
                syncedAssetIds: inlineMeta.allAssetIds
            )
            return SendNoteResult(
                msgId: res.msgId,
                itemId: res.itemId,
                mode: res.mode,
                totalBytes: res.totalBytes,
                peerLabel: peerLabel,
                summary: updatedSummary
            )
        } catch {
            throw Self.mapError(error, fallback: "发送笔记失败")
        }
    }

    public func pushNoteToAutoPeers(noteId: String) async -> [Result<SendNoteResult, Error>] {
        guard vault.isUnlocked,
              let note = try? vault.getNote(noteId: noteId) else {
            return []
        }
        let activeDevices = await listDevices()
        let activeIds = Set(activeDevices.map { $0.deviceId.lowercased() })
        let targetPeerIds = note.syncMeta.peers.compactMap { (peerId, info) -> String? in
            let low = peerId.lowercased()
            return (info.autoPush && activeIds.contains(low)) ? low : nil
        }
        guard !targetPeerIds.isEmpty else { return [] }

        var results: [Result<SendNoteResult, Error>] = []
        for pid in targetPeerIds {
            do {
                let sent = try await sendNote(noteId: noteId, toDeviceId: pid)
                results.append(.success(sent))
            } catch {
                results.append(.failure(error))
            }
        }
        return results
    }

    public func listInbox() async throws -> [InboxItem] {
        do {
            let client = try await resolveClient()
            let rawPreviews = try await client.listInbox(filterAppId: NoteParcelCodec.appId)
            let previews = await sharedSpaces.processInboxPreviews(client: client, previews: rawPreviews)
            var out: [InboxItem] = []
            for p in previews {
                let inline = p.manifest.inlinePayload
                let noteId = inline?["noteId"]?.stringValue ?? ""
                let title = inline?["title"]?.stringValue ?? "同步笔记"
                let noteType = inline?["noteType"]?.stringValue ?? "text"
                let updatedAt = inline?["updatedAt"]?.stringValue ?? Self.unixTsToIso(p.createdAt)
                let senderId = p.manifest.sender.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let latestCard = senderId.isEmpty ? nil : (try? await keyStore.getDevice(senderId))
                let effSenderLabel = (latestCard?.label.isEmpty == false)
                    ? latestCard!.label
                    : (p.manifest.sender.label.isEmpty ? "已配对设备" : p.manifest.sender.label)
                out.append(
                    InboxItem(
                        itemId: p.itemId,
                        noteId: noteId,
                        title: title.isEmpty ? "同步笔记" : title,
                        noteType: noteType.isEmpty ? "text" : noteType,
                        senderDeviceId: p.manifest.sender.deviceId,
                        senderLabel: effSenderLabel,
                        senderPlatform: p.manifest.sender.platform ?? "",
                        totalBytes: p.totalBytes,
                        createdAt: p.createdAt,
                        expiresAt: p.expiresAt,
                        updatedAt: updatedAt
                    )
                )
            }
            return out
        } catch {
            throw Self.mapError(error, fallback: "获取收件箱失败")
        }
    }

    private func pullInboxFromClient(_ client: SyncClient) async throws -> [IncomingMergeResult] {
        let rawPreviews = try await client.listInbox(filterAppId: NoteParcelCodec.appId)
        guard !rawPreviews.isEmpty else { return [] }
        let previews = await sharedSpaces.processInboxPreviews(client: client, previews: rawPreviews)
        guard !previews.isEmpty else { return [] }
        var mergedResults: [IncomingMergeResult] = []
        let nowSec = Int64(Date().timeIntervalSince1970)
        for preview in previews {
            do {
                let parcel = try await client.fetchParcel(
                    itemId: preview.itemId,
                    appId: NoteParcelCodec.appId,
                    autoAck: false
                )
                defer { parcel.cleanupTempFiles() }
                let isControl = await applyAuthenticatedManifestMeta(
                    manifest: parcel.manifest,
                    client: nil,
                    silentBurnItemId: nil
                )
                if !isControl {
                    let senderId = parcel.manifest.sender.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !senderId.isEmpty {
                        try? await keyStore.recordDeviceTransfer(deviceId: senderId, at: nowSec)
                    }
                    if let merged = try NoteParcelCodec.importReceivedParcel(parcel, into: vault) {
                        if !senderId.isEmpty {
                            await recordKnownAssetsAfterImport(merged: merged, senderId: senderId)
                        }
                        mergedResults.append(merged)
                    }
                }
                try? await client.ackItem(itemId: preview.itemId)
            } catch let se as SyncError where se.code == .errMsgReplayDetected || se.code == .errReplayDetected {
                try? await client.ackItem(itemId: preview.itemId)
            } catch {
                continue
            }
        }
        return mergedResults
    }

    public func pullAllInbox() async throws -> [IncomingMergeResult] {
        do {
            let client = try await resolveClient()
            return try await pullInboxFromClient(client)
        } catch {
            throw Self.mapError(error, fallback: "接收笔记失败")
        }
    }

    public func pullInboxItem(itemId: String) async throws -> IncomingMergeResult? {
        do {
            let client = try await resolveClient()
            let parcel = try await client.fetchParcel(
                itemId: itemId,
                appId: NoteParcelCodec.appId,
                autoAck: false
            )
            defer { parcel.cleanupTempFiles() }
            let isControl = await applyAuthenticatedManifestMeta(
                manifest: parcel.manifest,
                client: nil,
                silentBurnItemId: nil
            )
            if isControl {
                try? await client.ackItem(itemId: itemId)
                return nil
            }
            let senderId = parcel.manifest.sender.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !senderId.isEmpty {
                try? await keyStore.recordDeviceTransfer(deviceId: senderId, at: Int64(Date().timeIntervalSince1970))
            }
            let merged = try NoteParcelCodec.importReceivedParcel(parcel, into: vault)
            if let merged, !senderId.isEmpty {
                await recordKnownAssetsAfterImport(merged: merged, senderId: senderId)
            }
            try? await client.ackItem(itemId: itemId)
            return merged
        } catch let se as SyncError where se.code == .errMsgReplayDetected || se.code == .errReplayDetected {
            if let client = try? await resolveClient() {
                try? await client.ackItem(itemId: itemId)
            }
            return nil
        } catch {
            throw Self.mapError(error, fallback: "接收笔记失败")
        }
    }

    private func recordKnownAssetsAfterImport(merged: IncomingMergeResult, senderId: String) async {
        let cleanPeer = senderId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanPeer.isEmpty else { return }
        let fromPeerMeta = merged.note.syncMeta.peers.first {
            $0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == cleanPeer
        }?.value.syncedAssetIds ?? []
        let fromContent = NoteParcelCodec.collectNoteAssetIds(merged.note).filter { vault.hasAsset($0) }
        let combined = SyncPeerInfo.sanitizeAssetIds(fromPeerMeta + fromContent)
        if !combined.isEmpty {
            try? await keyStore.recordPeerKnownAssets(deviceId: cleanPeer, assetIds: combined)
        }
    }

    // MARK: - Scene Lifecycle, Cancellation & Memory Zeroization

    public func cancelActiveRoom() {
        lockObj.lock()
        let entry = activeRoomEntry
        activeRoomEntry = nil
        lockObj.unlock()
        entry?.cancel()
    }

    public func handleSceneDidEnterBackground() {
        cancelActiveRoom()
    }

    public func handleSceneDidBecomeActive() async -> [IncomingMergeResult] {
        guard vault.isUnlocked else { return [] }
        _ = await pruneInactiveDevices(force: false)
        let devices = await listDevices(pruneBeforeListing: false)
        guard !devices.isEmpty else { return [] }
        let pulled = (try? await pullAllInbox()) ?? []
        _ = await sharedSpaces.reconcileSpaces()
        return pulled
    }

    public func lock() {
        cancelActiveRoom()
        let lockEpoch = vault.stateEpoch
        let ks = keyStore
        let (stale, inflight): (SyncClient?, Task<SyncClient, Error>?) = {
            lockObj.lock()
            defer { lockObj.unlock() }
            let c = cachedClient
            let inf = inFlightResolve?.task
            cachedClient = nil
            cachedRelayUri = ""
            cachedDeviceLabel = ""
            cachedEpoch = 0
            inFlightResolve = nil
            return (c, inf)
        }()
        inflight?.cancel()
        Task {
            await ks.wipeMemory(upToEpoch: lockEpoch)
            if let s = stale { await s.close() }
        }
    }

    public func close() {
        lock()
    }

    private static func hexDecode(_ hex: String) -> Data? {
        let utf8 = Array(hex.utf8)
        guard utf8.count % 2 == 0 else { return nil }
        var out = Data(capacity: utf8.count / 2)
        var i = 0
        while i < utf8.count {
            guard let hn = nibble(utf8[i]), let ln = nibble(utf8[i + 1]) else { return nil }
            out.append((hn << 4) | ln)
            i += 2
        }
        return out
    }

    private static func nibble(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: return b - 0x30
        case 0x41...0x46: return b - 0x41 + 10
        case 0x61...0x66: return b - 0x61 + 10
        default: return nil
        }
    }
}
