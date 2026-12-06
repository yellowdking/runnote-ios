import Foundation

public let defaultOcrPort: Int = 18620
public let sortStep: Double = 1000.0
public let validNoteTypes: Set<String> = ["text", "sketch", "mindmap", "topology", "voice"]

public enum VaultError: LocalizedError, Sendable, Equatable {
    case locked
    case wrongPassword
    case authFailed(String)
    case corrupt(String)
    case notFound(String)
    case invalidArgument(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .locked:
            return "请先解锁"
        case .wrongPassword:
            return "密码不正确"
        case .authFailed(let msg):
            return msg.isEmpty ? "口令错误" : msg
        case .corrupt(let msg):
            return msg.isEmpty ? "文件已损坏" : msg
        case .notFound(let msg):
            return msg.isEmpty ? "找不到目标内容" : msg
        case .invalidArgument(let msg):
            return msg.isEmpty ? "参数无效" : msg
        case .ioError(let msg):
            return msg.isEmpty ? "存储读写失败" : msg
        }
    }
}

public struct NoteLockInfo: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var salt: String
    public var iterations: Int
    public var verifier: String
    public var biometricAllowed: Bool
    public var updatedAt: String

    public init(
        enabled: Bool = true,
        salt: String,
        iterations: Int = NotePrivacyLockEngine.defaultIterations,
        verifier: String,
        biometricAllowed: Bool = true,
        updatedAt: String = ""
    ) {
        self.enabled = enabled
        self.salt = salt.trimmingCharacters(in: .whitespacesAndNewlines)
        self.iterations = max(1, iterations)
        self.verifier = verifier.trimmingCharacters(in: .whitespacesAndNewlines)
        self.biometricAllowed = biometricAllowed
        self.updatedAt = updatedAt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum CodingKeys: String, CodingKey {
        case enabled, salt, iterations, verifier, biometricAllowed, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        self.salt = ((try? c.decodeIfPresent(String.self, forKey: .salt)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.iterations = max(
            1,
            (try? c.decodeIfPresent(Int.self, forKey: .iterations)) ?? NotePrivacyLockEngine.defaultIterations
        )
        self.verifier = ((try? c.decodeIfPresent(String.self, forKey: .verifier)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.biometricAllowed = (try? c.decodeIfPresent(Bool.self, forKey: .biometricAllowed)) ?? true
        self.updatedAt = ((try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func fromJSONValue(_ val: JSONValue) -> NoteLockInfo? {
        guard case .object(let obj) = val else { return nil }
        let enabled = obj["enabled"]?.boolValue ?? true
        let salt = (obj["salt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let iterations = max(1, obj["iterations"]?.intValue ?? NotePrivacyLockEngine.defaultIterations)
        let verifier = (obj["verifier"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let biometricAllowed = obj["biometricAllowed"]?.boolValue ?? true
        let updatedAt = (obj["updatedAt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if enabled && (salt.isEmpty || verifier.isEmpty) {
            return nil
        }
        return NoteLockInfo(
            enabled: enabled,
            salt: salt,
            iterations: iterations,
            verifier: verifier,
            biometricAllowed: biometricAllowed,
            updatedAt: updatedAt
        )
    }

    public func toJSONValue() -> JSONValue {
        .object([
            "enabled": .bool(enabled),
            "salt": .string(salt),
            "iterations": .int(Int64(iterations)),
            "verifier": .string(verifier),
            "biometricAllowed": .bool(biometricAllowed),
            "updatedAt": .string(updatedAt),
        ])
    }
}

public struct Notebook: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var color: String

    public init(id: String, name: String, color: String = "#4B8B78") {
        self.id = id
        self.name = name
        self.color = color
    }
}

public struct OcrConfig: Codable, Sendable, Equatable {
    public var mode: String
    public var host: String
    public var port: Int
    public var autoIndex: Bool

    public var configured: Bool {
        let m = RelayGate.normalizeMode(mode)
        if m == RelayGate.modeOffline {
            return true
        }
        if m == RelayGate.modeCustom {
            return !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if m == RelayGate.modeBuiltinCn {
            return OcrClient.hasBuiltinOcr
        }
        return false
    }

    public var statusText: String {
        RelayGate.statusLabel(mode: mode, customEndpoint: host)
    }

    public init(mode: String = "builtin", host: String = "", port: Int = defaultOcrPort, autoIndex: Bool = true) {
        let cleanMode = RelayGate.normalizeMode(mode)
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.mode = cleanMode
        self.host = OcrClient.isBuiltinOcrHost(cleanHost) ? "" : cleanHost
        self.port = (1...65535).contains(port) ? port : defaultOcrPort
        self.autoIndex = autoIndex
    }

    enum CodingKeys: String, CodingKey {
        case mode, host, port, autoIndex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawHost = (try? c.decodeIfPresent(String.self, forKey: .host))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let safeHost = OcrClient.isBuiltinOcrHost(rawHost) ? "" : rawHost
        let rawMode = (try? c.decodeIfPresent(String.self, forKey: .mode))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let resolvedMode: String
        if RelayGate.supportedModes.contains(rawMode) {
            resolvedMode = (rawMode == RelayGate.modeCustom && OcrClient.isBuiltinOcrHost(rawHost)) ? RelayGate.modeBuiltin : rawMode
        } else {
            resolvedMode = safeHost.isEmpty ? RelayGate.modeBuiltin : RelayGate.modeCustom
        }
        let rawPort = (try? c.decodeIfPresent(Int.self, forKey: .port)) ?? defaultOcrPort
        self.mode = resolvedMode
        self.host = safeHost
        self.port = (1...65535).contains(rawPort) ? rawPort : defaultOcrPort
        self.autoIndex = (try? c.decodeIfPresent(Bool.self, forKey: .autoIndex)) ?? true
    }
}

public struct AppConfig: Codable, Sendable, Equatable {
    public var theme: String
    public var idleLockMin: Int
    public var notebooks: [Notebook]
    public var lastNoteId: String?
    public var biometricEnabled: Bool
    public var ocr: OcrConfig
    public var voice: VoiceConfig

    public init(
        theme: String = "light",
        idleLockMin: Int = 0,
        notebooks: [Notebook] = NoteCodec.defaultNotebooks(),
        lastNoteId: String? = nil,
        biometricEnabled: Bool = false,
        ocr: OcrConfig = OcrConfig(),
        voice: VoiceConfig = VoiceConfig()
    ) {
        self.theme = theme
        self.idleLockMin = max(0, idleLockMin)
        self.notebooks = notebooks
        self.lastNoteId = lastNoteId
        self.biometricEnabled = biometricEnabled
        self.ocr = ocr
        self.voice = voice
    }

    enum CodingKeys: String, CodingKey {
        case theme, idleLockMin, notebooks, lastNoteId, biometricEnabled, ocr, voice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.theme = (try? c.decodeIfPresent(String.self, forKey: .theme)) ?? "light"
        self.idleLockMin = max(0, (try? c.decodeIfPresent(Int.self, forKey: .idleLockMin)) ?? 0)
        self.notebooks = (try? c.decodeIfPresent([Notebook].self, forKey: .notebooks)) ?? NoteCodec.defaultNotebooks()
        self.lastNoteId = try? c.decodeIfPresent(String.self, forKey: .lastNoteId)
        self.biometricEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .biometricEnabled)) ?? false
        self.ocr = (try? c.decodeIfPresent(OcrConfig.self, forKey: .ocr)) ?? OcrConfig()
        self.voice = (try? c.decodeIfPresent(VoiceConfig.self, forKey: .voice)) ?? VoiceConfig()
    }
}

public struct SyncPeerInfo: Codable, Sendable, Equatable {
    public var label: String
    public var platform: String
    public var lastSyncedRev: Int
    public var lastSyncedHash: String
    public var peerLastHash: String
    public var lastSyncedAt: String
    public var autoPush: Bool
    public var syncedAssetIds: [String]

    public init(
        label: String = "已配对设备",
        platform: String = "",
        lastSyncedRev: Int = 0,
        lastSyncedHash: String = "",
        peerLastHash: String = "",
        lastSyncedAt: String = "",
        autoPush: Bool = false,
        syncedAssetIds: [String] = []
    ) {
        self.label = label
        self.platform = platform
        self.lastSyncedRev = lastSyncedRev
        self.lastSyncedHash = lastSyncedHash
        self.peerLastHash = peerLastHash
        self.lastSyncedAt = lastSyncedAt
        self.autoPush = autoPush
        self.syncedAssetIds = Self.sanitizeAssetIds(syncedAssetIds)
    }

    internal static func sanitizeAssetIds(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in raw {
            let clean = item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if clean.count == 64, NoteCodec.isValidAssetId(clean), seen.insert(clean).inserted {
                out.append(clean)
            }
        }
        return out
    }

    enum CodingKeys: String, CodingKey {
        case label, platform, lastSyncedRev, lastSyncedHash, peerLastHash, lastSyncedAt, autoPush, syncedAssetIds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? "已配对设备"
        self.platform = (try? c.decodeIfPresent(String.self, forKey: .platform)) ?? ""
        self.lastSyncedRev = max(0, (try? c.decodeIfPresent(Int.self, forKey: .lastSyncedRev)) ?? 0)
        self.lastSyncedHash = (try? c.decodeIfPresent(String.self, forKey: .lastSyncedHash)) ?? ""
        self.peerLastHash = (try? c.decodeIfPresent(String.self, forKey: .peerLastHash)) ?? ""
        self.lastSyncedAt = (try? c.decodeIfPresent(String.self, forKey: .lastSyncedAt)) ?? ""
        self.autoPush = (try? c.decodeIfPresent(Bool.self, forKey: .autoPush)) ?? false
        self.syncedAssetIds = Self.sanitizeAssetIds((try? c.decodeIfPresent([String].self, forKey: .syncedAssetIds)) ?? [])
    }
}

public typealias PeerSyncRecord = SyncPeerInfo

public struct SyncMeta: Codable, Sendable, Equatable {
    public var rev: Int
    public var contentHash: String
    public var baseHash: String
    public var lastModifiedBy: String
    public var ocrAssetIds: [String]
    public var peers: [String: SyncPeerInfo]
    public var ocrText: String

    public init(
        rev: Int = 1,
        contentHash: String = "",
        baseHash: String = "",
        lastModifiedBy: String = "",
        ocrAssetIds: [String] = [],
        peers: [String: SyncPeerInfo] = [:],
        ocrText: String = ""
    ) {
        self.rev = max(1, rev)
        self.contentHash = contentHash
        self.baseHash = baseHash
        self.lastModifiedBy = lastModifiedBy
        self.ocrAssetIds = ocrAssetIds
        self.peers = peers
        self.ocrText = ocrText
    }

    enum CodingKeys: String, CodingKey {
        case rev, contentHash, baseHash, lastModifiedBy, ocrAssetIds, peers, ocrText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.rev = max(1, (try? c.decodeIfPresent(Int.self, forKey: .rev)) ?? 1)
        self.contentHash = (try? c.decodeIfPresent(String.self, forKey: .contentHash)) ?? ""
        self.baseHash = (try? c.decodeIfPresent(String.self, forKey: .baseHash)) ?? ""
        self.lastModifiedBy = (try? c.decodeIfPresent(String.self, forKey: .lastModifiedBy)) ?? ""
        self.ocrAssetIds = (try? c.decodeIfPresent([String].self, forKey: .ocrAssetIds)) ?? []
        self.peers = (try? c.decodeIfPresent([String: SyncPeerInfo].self, forKey: .peers)) ?? [:]
        self.ocrText = (try? c.decodeIfPresent(String.self, forKey: .ocrText)) ?? ""
    }
}

public struct SyncedPeerSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { deviceId }
    public var deviceId: String
    public var label: String
    public var platform: String
    public var lastSyncedRev: Int
    public var lastSyncedHash: String
    public var lastSyncedAt: String
    public var autoPush: Bool

    public init(
        deviceId: String,
        label: String,
        platform: String = "",
        lastSyncedRev: Int = 0,
        lastSyncedHash: String = "",
        lastSyncedAt: String = "",
        autoPush: Bool = false
    ) {
        self.deviceId = deviceId
        self.label = label
        self.platform = platform
        self.lastSyncedRev = lastSyncedRev
        self.lastSyncedHash = lastSyncedHash
        self.lastSyncedAt = lastSyncedAt
        self.autoPush = autoPush
    }
}

public struct Note: Codable, Sendable, Equatable, Identifiable {
    public var schemaVersion: Int
    public var id: String
    public var type: String
    public var title: String
    public var notebookId: String?
    public var tags: [String]
    public var pinned: Bool
    public var favorite: Bool
    public var trashed: Bool
    public var trashedAt: String?
    public var createdAt: String
    public var updatedAt: String
    public var sortOrder: Double
    public var content: [String: JSONValue]
    public var conflictOf: String?
    public var syncMeta: SyncMeta
    public var noteLock: NoteLockInfo?

    public init(
        schemaVersion: Int = 2,
        id: String,
        type: String = "text",
        title: String = "未命名笔记",
        notebookId: String? = nil,
        tags: [String] = [],
        pinned: Bool = false,
        favorite: Bool = false,
        trashed: Bool = false,
        trashedAt: String? = nil,
        createdAt: String = "",
        updatedAt: String = "",
        sortOrder: Double = 0.0,
        content: [String: JSONValue]? = nil,
        conflictOf: String? = nil,
        syncMeta: SyncMeta = SyncMeta(),
        noteLock: NoteLockInfo? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.type = type
        self.title = title
        self.notebookId = notebookId
        self.tags = tags
        self.pinned = pinned
        self.favorite = favorite
        self.trashed = trashed
        self.trashedAt = trashed ? trashedAt : nil
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sortOrder = sortOrder
        self.content = content ?? NoteCodec.defaultContent(forType: type)
        self.conflictOf = conflictOf
        self.syncMeta = syncMeta
        self.noteLock = (noteLock?.enabled == true) ? noteLock : nil
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, type, title, notebookId, tags
        case pinned, favorite, trashed, trashedAt, createdAt, updatedAt
        case sortOrder, content, conflictOf, syncMeta, noteLock
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ntype = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? "text"
        let isTrashed = (try? c.decodeIfPresent(Bool.self, forKey: .trashed)) ?? false
        let rawTrashedAt = (try? c.decodeIfPresent(String.self, forKey: .trashedAt))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedLock = try? c.decodeIfPresent(NoteLockInfo.self, forKey: .noteLock)

        self.schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 2
        self.id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        self.type = ntype
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "未命名笔记"
        self.notebookId = try? c.decodeIfPresent(String.self, forKey: .notebookId)
        self.tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        self.pinned = (try? c.decodeIfPresent(Bool.self, forKey: .pinned)) ?? false
        self.favorite = (try? c.decodeIfPresent(Bool.self, forKey: .favorite)) ?? false
        self.trashed = isTrashed
        self.trashedAt = (isTrashed && rawTrashedAt?.isEmpty == false) ? rawTrashedAt : nil
        self.createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? ""
        self.updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
        self.sortOrder = (try? c.decodeIfPresent(Double.self, forKey: .sortOrder)) ?? 0.0
        self.content = (try? c.decodeIfPresent([String: JSONValue].self, forKey: .content))
            ?? NoteCodec.defaultContent(forType: ntype)
        self.conflictOf = try? c.decodeIfPresent(String.self, forKey: .conflictOf)
        self.syncMeta = (try? c.decodeIfPresent(SyncMeta.self, forKey: .syncMeta)) ?? SyncMeta()
        if let lock = decodedLock, lock.enabled, !lock.salt.isEmpty, !lock.verifier.isEmpty {
            self.noteLock = lock
        } else {
            self.noteLock = nil
        }
    }

    public static func fromJSONValue(_ root: JSONValue) throws -> Note {
        guard case .object(let d) = root else {
            throw VaultError.corrupt("笔记 JSON 结构无效")
        }
        let id = d["id"]?.stringValue ?? ""
        let ntype = d["type"]?.stringValue ?? "text"
        let title = d["title"]?.stringValue ?? "未命名笔记"
        let notebookId = d["notebookId"]?.stringValue
        let tags = d["tags"]?.arrayValue?.compactMap { $0.stringValue } ?? []
        let pinned = d["pinned"]?.boolValue ?? false
        let favorite = d["favorite"]?.boolValue ?? false
        let trashed = d["trashed"]?.boolValue ?? false
        let rawTrashedAt = d["trashedAt"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trashedAt = (trashed && rawTrashedAt?.isEmpty == false) ? rawTrashedAt : nil
        let createdAt = d["createdAt"]?.stringValue ?? ""
        let updatedAt = d["updatedAt"]?.stringValue ?? ""
        let sortOrder = d["sortOrder"]?.doubleValue ?? 0.0
        let content = d["content"]?.objectValue ?? NoteCodec.defaultContent(forType: ntype)
        let conflictOf = d["conflictOf"]?.stringValue
        let schemaVer = d["schemaVersion"]?.intValue ?? 2

        var sm = SyncMeta()
        if let smObj = d["syncMeta"]?.objectValue {
            var peersMap: [String: SyncPeerInfo] = [:]
            if let rawPeers = smObj["peers"]?.objectValue {
                for (pid, pVal) in rawPeers {
                    if let pObj = pVal.objectValue {
                        peersMap[pid] = SyncPeerInfo(
                            label: pObj["label"]?.stringValue ?? "已配对设备",
                            platform: pObj["platform"]?.stringValue ?? "",
                            lastSyncedRev: pObj["lastSyncedRev"]?.intValue ?? 0,
                            lastSyncedHash: pObj["lastSyncedHash"]?.stringValue ?? "",
                            peerLastHash: pObj["peerLastHash"]?.stringValue ?? "",
                            lastSyncedAt: pObj["lastSyncedAt"]?.stringValue ?? "",
                            autoPush: pObj["autoPush"]?.boolValue ?? false,
                            syncedAssetIds: pObj["syncedAssetIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
                        )
                    }
                }
            }
            sm = SyncMeta(
                rev: smObj["rev"]?.intValue ?? 1,
                contentHash: smObj["contentHash"]?.stringValue ?? "",
                baseHash: smObj["baseHash"]?.stringValue ?? "",
                lastModifiedBy: smObj["lastModifiedBy"]?.stringValue ?? "",
                ocrAssetIds: smObj["ocrAssetIds"]?.arrayValue?.compactMap { $0.stringValue } ?? [],
                peers: peersMap,
                ocrText: smObj["ocrText"]?.stringValue ?? ""
            )
        }
        let parsedLock: NoteLockInfo?
        if let lockVal = d["noteLock"], let info = NoteLockInfo.fromJSONValue(lockVal), info.enabled {
            parsedLock = info
        } else {
            parsedLock = nil
        }
        return Note(
            schemaVersion: schemaVer,
            id: id,
            type: ntype,
            title: title,
            notebookId: notebookId,
            tags: tags,
            pinned: pinned,
            favorite: favorite,
            trashed: trashed,
            trashedAt: trashedAt,
            createdAt: createdAt,
            updatedAt: updatedAt,
            sortOrder: sortOrder,
            content: content,
            conflictOf: conflictOf,
            syncMeta: sm,
            noteLock: parsedLock
        )
    }

    public func toJSONValue() -> JSONValue {
        var peersObj: [String: JSONValue] = [:]
        for (pid, p) in syncMeta.peers {
            peersObj[pid] = .object([
                "label": .string(p.label),
                "platform": .string(p.platform),
                "lastSyncedRev": .int(Int64(p.lastSyncedRev)),
                "lastSyncedHash": .string(p.lastSyncedHash),
                "peerLastHash": .string(p.peerLastHash),
                "lastSyncedAt": .string(p.lastSyncedAt),
                "autoPush": .bool(p.autoPush),
                "syncedAssetIds": .array(p.syncedAssetIds.map { .string($0) }),
            ])
        }
        var root: [String: JSONValue] = [
            "schemaVersion": .int(Int64(schemaVersion)),
            "id": .string(id),
            "type": .string(type),
            "title": .string(title),
            "notebookId": notebookId.map { .string($0) } ?? .null,
            "tags": .array(tags.map { .string($0) }),
            "pinned": .bool(pinned),
            "favorite": .bool(favorite),
            "trashed": .bool(trashed),
            "createdAt": .string(createdAt),
            "updatedAt": .string(updatedAt),
            "sortOrder": .double(sortOrder),
            "content": .object(content),
            "syncMeta": .object([
                "rev": .int(Int64(syncMeta.rev)),
                "contentHash": .string(syncMeta.contentHash),
                "baseHash": .string(syncMeta.baseHash),
                "lastModifiedBy": .string(syncMeta.lastModifiedBy),
                "ocrAssetIds": .array(syncMeta.ocrAssetIds.map { .string($0) }),
                "peers": .object(peersObj),
                "ocrText": .string(syncMeta.ocrText),
            ]),
        ]
        if trashed, let trashedAt = trashedAt, !trashedAt.isEmpty {
            root["trashedAt"] = .string(trashedAt)
        }
        if let conflictOf = conflictOf, !conflictOf.isEmpty {
            root["conflictOf"] = .string(conflictOf)
        }
        if let nl = noteLock, nl.enabled {
            root["noteLock"] = nl.toJSONValue()
        }
        return .object(root)
    }
}

public typealias NoteDetail = Note

public struct NoteSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var type: String
    public var title: String
    public var notebookId: String?
    public var tags: [String]
    public var pinned: Bool
    public var favorite: Bool
    public var trashed: Bool
    public var trashedAt: String?
    public var createdAt: String
    public var updatedAt: String
    public var sortOrder: Double
    public var rev: Int
    public var syncBadge: String
    public var syncedPeers: [SyncedPeerSummary]
    public var autoPush: Bool
    public var excerpt: String
    public var searchText: String
    public var ocrText: String
    public var noteLocked: Bool
    public var noteLockBiometric: Bool

    public init(
        id: String,
        type: String,
        title: String,
        notebookId: String? = nil,
        tags: [String] = [],
        pinned: Bool = false,
        favorite: Bool = false,
        trashed: Bool = false,
        trashedAt: String? = nil,
        createdAt: String = "",
        updatedAt: String = "",
        sortOrder: Double = 0.0,
        rev: Int = 1,
        syncBadge: String = "none",
        syncedPeers: [SyncedPeerSummary] = [],
        autoPush: Bool = false,
        excerpt: String = "",
        searchText: String = "",
        ocrText: String = "",
        noteLocked: Bool = false,
        noteLockBiometric: Bool = false
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.notebookId = notebookId
        self.tags = tags
        self.pinned = pinned
        self.favorite = favorite
        self.trashed = trashed
        self.trashedAt = trashed ? trashedAt : nil
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sortOrder = sortOrder
        self.rev = rev
        self.syncBadge = syncBadge
        self.syncedPeers = syncedPeers
        self.autoPush = autoPush
        self.excerpt = excerpt
        self.searchText = searchText
        self.ocrText = ocrText
        self.noteLocked = noteLocked
        self.noteLockBiometric = noteLockBiometric
    }

    enum CodingKeys: String, CodingKey {
        case id, type, title, notebookId, tags, pinned, favorite, trashed, trashedAt
        case createdAt, updatedAt, sortOrder, rev, syncBadge, syncedPeers, autoPush, excerpt, searchText, ocrText
        case noteLocked, noteLockBiometric
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? "text"
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "未命名笔记"
        self.notebookId = try? c.decodeIfPresent(String.self, forKey: .notebookId)
        self.tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        self.pinned = (try? c.decodeIfPresent(Bool.self, forKey: .pinned)) ?? false
        self.favorite = (try? c.decodeIfPresent(Bool.self, forKey: .favorite)) ?? false
        let isTrashed = (try? c.decodeIfPresent(Bool.self, forKey: .trashed)) ?? false
        self.trashed = isTrashed
        let rawTa = (try? c.decodeIfPresent(String.self, forKey: .trashedAt))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.trashedAt = (isTrashed && rawTa?.isEmpty == false) ? rawTa : nil
        self.createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? ""
        self.updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
        self.sortOrder = (try? c.decodeIfPresent(Double.self, forKey: .sortOrder)) ?? 0.0
        self.rev = max(1, (try? c.decodeIfPresent(Int.self, forKey: .rev)) ?? 1)
        self.syncBadge = (try? c.decodeIfPresent(String.self, forKey: .syncBadge)) ?? "none"
        self.syncedPeers = (try? c.decodeIfPresent([SyncedPeerSummary].self, forKey: .syncedPeers)) ?? []
        self.autoPush = (try? c.decodeIfPresent(Bool.self, forKey: .autoPush)) ?? false
        self.excerpt = (try? c.decodeIfPresent(String.self, forKey: .excerpt)) ?? ""
        self.searchText = (try? c.decodeIfPresent(String.self, forKey: .searchText)) ?? ""
        self.ocrText = (try? c.decodeIfPresent(String.self, forKey: .ocrText)) ?? ""
        self.noteLocked = (try? c.decodeIfPresent(Bool.self, forKey: .noteLocked)) ?? false
        self.noteLockBiometric = (try? c.decodeIfPresent(Bool.self, forKey: .noteLockBiometric)) ?? false
    }
}

public struct SearchResult: Codable, Sendable, Equatable, Identifiable {
    public var id: String { summary.id }
    public var summary: NoteSummary
    public var snippet: String
    public var matchSource: String

    public init(summary: NoteSummary, snippet: String = "", matchSource: String = "content") {
        self.summary = summary
        self.snippet = snippet
        self.matchSource = matchSource
    }
}

public typealias SearchResultItem = SearchResult

public struct NoteVersionSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { versionId }
    public var versionId: String
    public var createdAt: String
    public var label: String
    public var auto: Bool
    public var title: String
    public var excerpt: String

    public init(versionId: String, createdAt: String, label: String = "", auto: Bool = true, title: String = "", excerpt: String = "") {
        self.versionId = versionId
        self.createdAt = createdAt
        self.label = label
        self.auto = auto
        self.title = title
        self.excerpt = excerpt
    }
}

public struct NoteVersion: Codable, Sendable, Equatable {
    public var versionId: String
    public var noteId: String
    public var createdAt: String
    public var label: String
    public var auto: Bool
    public var title: String
    public var excerpt: String
    public var fingerprint: String
    public var note: Note

    public init(
        versionId: String,
        noteId: String,
        createdAt: String,
        label: String = "",
        auto: Bool = true,
        title: String = "",
        excerpt: String = "",
        fingerprint: String = "",
        note: Note
    ) {
        self.versionId = versionId
        self.noteId = noteId
        self.createdAt = createdAt
        self.label = label
        self.auto = auto
        self.title = title
        self.excerpt = excerpt
        self.fingerprint = fingerprint
        self.note = note
    }

    public static func fromJSONValue(_ root: JSONValue) throws -> NoteVersion {
        guard case .object(let d) = root, let noteVal = d["note"] else {
            throw VaultError.corrupt("历史版本结构无效")
        }
        let parsedNote = try Note.fromJSONValue(noteVal)
        return NoteVersion(
            versionId: d["versionId"]?.stringValue ?? "",
            noteId: d["noteId"]?.stringValue ?? parsedNote.id,
            createdAt: d["createdAt"]?.stringValue ?? "",
            label: d["label"]?.stringValue ?? "",
            auto: d["auto"]?.boolValue ?? true,
            title: d["title"]?.stringValue ?? parsedNote.title,
            excerpt: d["excerpt"]?.stringValue ?? "",
            fingerprint: d["fingerprint"]?.stringValue ?? "",
            note: parsedNote
        )
    }

    public func toJSONValue() -> JSONValue {
        .object([
            "versionId": .string(versionId),
            "noteId": .string(noteId),
            "createdAt": .string(createdAt),
            "label": .string(label),
            "auto": .bool(auto),
            "title": .string(title),
            "excerpt": .string(excerpt),
            "fingerprint": .string(fingerprint),
            "note": note.toJSONValue(),
        ])
    }
}

public struct VaultStatus: Codable, Sendable, Equatable {
    public var exists: Bool
    public var unlocked: Bool
    public var authMode: String?
    public var dataDir: String
    public var appVersion: String
    public var corrupt: Bool

    public init(
        exists: Bool,
        unlocked: Bool,
        authMode: String? = nil,
        dataDir: String = "",
        appVersion: String = "1.0.0",
        corrupt: Bool = false
    ) {
        self.exists = exists
        self.unlocked = unlocked
        self.authMode = authMode
        self.dataDir = dataDir
        self.appVersion = appVersion
        self.corrupt = corrupt
    }
}

public struct IncomingMergeResult: Codable, Sendable, Equatable {
    public var action: String
    public var note: Note
    public var summary: NoteSummary
    public var conflictCopy: NoteSummary?

    public init(action: String, note: Note, summary: NoteSummary, conflictCopy: NoteSummary? = nil) {
        self.action = action
        self.note = note
        self.summary = summary
        self.conflictCopy = conflictCopy
    }
}

public struct RestoreResult: Codable, Sendable, Equatable {
    public var status: VaultStatus
    public var needsUnlock: Bool

    public init(status: VaultStatus, needsUnlock: Bool) {
        self.status = status
        self.needsUnlock = needsUnlock
    }
}

public typealias RestoreBackupResult = RestoreResult

public struct LocalSnapshotInfo: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var createdAt: String
    public var sizeBytes: Int64

    public init(id: String, createdAt: String, sizeBytes: Int64) {
        self.id = id
        self.createdAt = createdAt
        self.sizeBytes = max(0, sizeBytes)
    }
}

public struct TextEmbedItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { assetId }
    public var assetId: String
    public var mime: String
    public var name: String

    public init(assetId: String, mime: String, name: String) {
        self.assetId = assetId
        self.mime = mime
        self.name = name
    }
}

public struct LinkedDiagramEmbed: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var sourceNoteId: String
    public var type: String
    public var title: String
    public var assetId: String
    public var updatedAt: String

    public init(
        id: String = "",
        sourceNoteId: String,
        type: String = "sketch",
        title: String = "未命名图示",
        assetId: String = "",
        updatedAt: String = ""
    ) {
        self.id = id.isEmpty ? "emb-\(sourceNoteId)" : id
        self.sourceNoteId = sourceNoteId
        self.type = type
        self.title = title
        self.assetId = assetId
        self.updatedAt = updatedAt
    }
}

// MARK: - Internal Vault Manifest (Dual KDF: Argon2id + PBKDF2-SHA256)

internal struct KdfParams: Codable, Sendable, Equatable {
    var algorithm: String
    var memoryCost: Int?
    var iterations: Int
    var lanes: Int?
    var keyLen: Int
    var salt: String

    init(
        algorithm: String = "argon2id",
        memoryCost: Int? = 65536,
        iterations: Int = 3,
        lanes: Int? = 4,
        keyLen: Int = 32,
        salt: String
    ) {
        self.algorithm = algorithm
        self.memoryCost = memoryCost
        self.iterations = iterations
        self.lanes = lanes
        self.keyLen = keyLen
        self.salt = salt
    }

    enum CodingKeys: String, CodingKey {
        case algorithm
        case memoryCost = "memory_cost"
        case memoryCostCamel = "memoryCost"
        case iterations
        case lanes
        case parallelism
        case keyLen = "key_len"
        case keyLenCamel = "keyLen"
        case salt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let alg = (try? c.decodeIfPresent(String.self, forKey: .algorithm))?.lowercased() ?? "argon2id"
        self.algorithm = alg
        self.memoryCost = (try? c.decodeIfPresent(Int.self, forKey: .memoryCost))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .memoryCostCamel))
        self.iterations = (try? c.decodeIfPresent(Int.self, forKey: .iterations))
            ?? (alg == "pbkdf2_sha256" ? 210_000 : 3)
        self.lanes = (try? c.decodeIfPresent(Int.self, forKey: .lanes))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .parallelism))
        self.keyLen = (try? c.decodeIfPresent(Int.self, forKey: .keyLen))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .keyLenCamel))
            ?? 32
        self.salt = try c.decode(String.self, forKey: .salt)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(algorithm, forKey: .algorithm)
        if let mc = memoryCost {
            try c.encode(mc, forKey: .memoryCost)
        }
        try c.encode(iterations, forKey: .iterations)
        if let ln = lanes {
            try c.encode(ln, forKey: .lanes)
        }
        try c.encode(keyLen, forKey: .keyLen)
        try c.encode(salt, forKey: .salt)
    }
}

internal struct WrappedDek: Codable, Sendable, Equatable {
    var nonce: String
    var ciphertext: String
}

internal struct VaultManifest: Codable, Sendable, Equatable {
    var formatVersion: Int
    var vaultId: String
    var authMode: String
    var createdAt: String
    var updatedAt: String?
    var kdf: KdfParams?
    var localKey: String?
    var wrappedDek: WrappedDek

    init(
        formatVersion: Int = VaultCrypto.formatVersion,
        vaultId: String,
        authMode: String,
        createdAt: String,
        updatedAt: String? = nil,
        kdf: KdfParams? = nil,
        localKey: String? = nil,
        wrappedDek: WrappedDek
    ) {
        self.formatVersion = formatVersion
        self.vaultId = vaultId
        self.authMode = authMode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.kdf = kdf
        self.localKey = localKey
        self.wrappedDek = wrappedDek
    }
}
