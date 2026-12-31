import Foundation
import SyncToolSDK

// MARK: - Minimalist Localized Sync Error Wrapper

public struct SyncUserError: LocalizedError, Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }
}

public struct SharedSpaceMember: Codable, Sendable, Equatable, Identifiable {
    public var id: String { deviceId }
    public var deviceId: String
    public var label: String
    public var platform: String
    public var status: String // "pending" | "active"
    public var updatedAt: Int64

    public init(
        deviceId: String = "",
        label: String = "已配对设备",
        platform: String = "",
        status: String = "pending",
        updatedAt: Int64 = 0
    ) {
        self.deviceId = deviceId
        self.label = label
        self.platform = platform
        self.status = status
        self.updatedAt = updatedAt
    }
}

public struct SharedSpaceRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var color: String
    public var ownerDeviceId: String
    public var createdAt: Int64
    public var members: [String: SharedSpaceMember]
    public var tombstones: [String: Int64]

    public init(
        id: String = "",
        name: String = "共享空间",
        color: String = "#4B8B78",
        ownerDeviceId: String = "",
        createdAt: Int64 = 0,
        members: [String: SharedSpaceMember] = [:],
        tombstones: [String: Int64] = [:]
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.ownerDeviceId = ownerDeviceId
        self.createdAt = createdAt
        self.members = members
        self.tombstones = tombstones
    }

    enum CodingKeys: String, CodingKey {
        case id, name, color, ownerDeviceId, createdAt, members, tombstones
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        self.name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "共享空间"
        self.color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? "#4B8B78"
        self.ownerDeviceId = (try? c.decodeIfPresent(String.self, forKey: .ownerDeviceId)) ?? ""
        self.createdAt = (try? c.decodeIfPresent(Int64.self, forKey: .createdAt)) ?? 0
        self.members = (try? c.decodeIfPresent([String: SharedSpaceMember].self, forKey: .members)) ?? [:]
        self.tombstones = (try? c.decodeIfPresent([String: Int64].self, forKey: .tombstones)) ?? [:]
    }
}

public struct IncomingSpaceInvite: Codable, Sendable, Equatable, Identifiable {
    public var id: String { spaceId }
    public var spaceId: String
    public var name: String
    public var color: String
    public var fromDeviceId: String
    public var fromLabel: String
    public var fromPlatform: String
    public var receivedAt: Int64

    public init(
        spaceId: String = "",
        name: String = "共享空间",
        color: String = "#4B8B78",
        fromDeviceId: String = "",
        fromLabel: String = "已配对设备",
        fromPlatform: String = "",
        receivedAt: Int64 = 0
    ) {
        self.spaceId = spaceId
        self.name = name
        self.color = color
        self.fromDeviceId = fromDeviceId
        self.fromLabel = fromLabel
        self.fromPlatform = fromPlatform
        self.receivedAt = receivedAt
    }
}

public struct SpacesSnapshot: Sendable, Equatable {
    public let spaces: [SharedSpaceRecord]
    public let invites: [IncomingSpaceInvite]
    public let localDeviceId: String

    public init(
        spaces: [SharedSpaceRecord] = [],
        invites: [IncomingSpaceInvite] = [],
        localDeviceId: String = ""
    ) {
        self.spaces = spaces
        self.invites = invites
        self.localDeviceId = localDeviceId
    }
}

public struct ShareToSpaceResult: Sendable, Equatable {
    public let spaceId: String
    public let noteId: String
    public let updated: Bool
    public let pushedCount: Int

    public init(spaceId: String, noteId: String, updated: Bool, pushedCount: Int) {
        self.spaceId = spaceId
        self.noteId = noteId
        self.updated = updated
        self.pushedCount = pushedCount
    }
}

public struct WebShareRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var noteId: String
    public var title: String
    public var url: String
    public var deleteToken: String
    public var createdAt: Int64
    public var expiresAt: Int64
    public var burnAfterRead: Bool

    public init(
        id: String = "",
        noteId: String = "",
        title: String = "无标题",
        url: String = "",
        deleteToken: String = "",
        createdAt: Int64 = 0,
        expiresAt: Int64 = 0,
        burnAfterRead: Bool = false
    ) {
        self.id = id
        self.noteId = noteId
        self.title = title
        self.url = url
        self.deleteToken = deleteToken
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.burnAfterRead = burnAfterRead
    }
}

// MARK: - Vault-Backed Encrypted `SyncKeyStore`

internal struct PersistedVaultSyncState: Codable, Sendable {
    var version: Int = 1
    var relayMode: String = "builtin"
    var customRelayUri: String = ""
    var masterSeedB64u: String?
    var localLabel: String?
    var replayWatermarkTs: Int64 = 0
    var pendingTokenDeletes: [String] = []
    var relays: [String: RelayProfile] = [:]
    var devices: [String: DeviceCard] = [:]
    var seenMsgs: [String: SeenMsgEntry] = [:]
    var sealedManifestCache: [String: String] = [:]
    var sealedCheckpoints: [String: String] = [:]
    var deviceLastTransferAt: [String: Int64] = [:]
    var deviceLabelUpdatedAt: [String: Int64] = [:]
    var transferActivityMigrated: Bool = false
    var peerKnownAssets: [String: [String]] = [:]
    var sharedSpaces: [String: SharedSpaceRecord] = [:]
    var incomingSpaceInvites: [String: IncomingSpaceInvite] = [:]
    var webShares: [WebShareRecord] = []

    init() {}

    enum CodingKeys: String, CodingKey {
        case version, relayMode, customRelayUri, masterSeedB64u, localLabel
        case replayWatermarkTs, pendingTokenDeletes, relays, devices, seenMsgs
        case sealedManifestCache, sealedCheckpoints
        case deviceLastTransferAt, deviceLabelUpdatedAt, transferActivityMigrated
        case peerKnownAssets, sharedSpaces, incomingSpaceInvites, webShares
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        self.relayMode = (try? c.decodeIfPresent(String.self, forKey: .relayMode)) ?? "builtin"
        self.customRelayUri = (try? c.decodeIfPresent(String.self, forKey: .customRelayUri)) ?? ""
        self.masterSeedB64u = try? c.decodeIfPresent(String.self, forKey: .masterSeedB64u)
        self.localLabel = try? c.decodeIfPresent(String.self, forKey: .localLabel)
        self.replayWatermarkTs = (try? c.decodeIfPresent(Int64.self, forKey: .replayWatermarkTs)) ?? 0
        self.pendingTokenDeletes = (try? c.decodeIfPresent([String].self, forKey: .pendingTokenDeletes)) ?? []
        self.relays = (try? c.decodeIfPresent([String: RelayProfile].self, forKey: .relays)) ?? [:]
        self.devices = (try? c.decodeIfPresent([String: DeviceCard].self, forKey: .devices)) ?? [:]
        self.seenMsgs = (try? c.decodeIfPresent([String: SeenMsgEntry].self, forKey: .seenMsgs)) ?? [:]
        self.sealedManifestCache = (try? c.decodeIfPresent([String: String].self, forKey: .sealedManifestCache)) ?? [:]
        self.sealedCheckpoints = (try? c.decodeIfPresent([String: String].self, forKey: .sealedCheckpoints)) ?? [:]
        self.deviceLastTransferAt = (try? c.decodeIfPresent([String: Int64].self, forKey: .deviceLastTransferAt)) ?? [:]
        self.deviceLabelUpdatedAt = (try? c.decodeIfPresent([String: Int64].self, forKey: .deviceLabelUpdatedAt)) ?? [:]
        self.transferActivityMigrated = (try? c.decodeIfPresent(Bool.self, forKey: .transferActivityMigrated)) ?? false
        self.peerKnownAssets = (try? c.decodeIfPresent([String: [String]].self, forKey: .peerKnownAssets)) ?? [:]
        self.sharedSpaces = (try? c.decodeIfPresent([String: SharedSpaceRecord].self, forKey: .sharedSpaces)) ?? [:]
        self.incomingSpaceInvites = (try? c.decodeIfPresent([String: IncomingSpaceInvite].self, forKey: .incomingSpaceInvites)) ?? [:]
        self.webShares = (try? c.decodeIfPresent([WebShareRecord].self, forKey: .webShares)) ?? []
    }
}

internal actor VaultSyncKeyStore: SyncKeyStore {
    private let vault: VaultManager
    private var loaded = false
    private var loadedEpoch: UInt64 = 0
    private var state = PersistedVaultSyncState()
    private var masterSeed: Data?
    private var localMetaKey: Data?
    private var minSeenAtCache: Int64?

    init(vault: VaultManager) {
        self.vault = vault
    }

    func wipeMemory(upToEpoch: UInt64? = nil) {
        if let maxEpoch = upToEpoch, loaded, loadedEpoch > maxEpoch {
            return
        }
        loaded = false
        loadedEpoch = 0
        state = PersistedVaultSyncState()
        masterSeed = nil
        localMetaKey = nil
        minSeenAtCache = nil
    }

    private func ensureLoaded() throws {
        let curEpoch = vault.stateEpoch
        if loaded && loadedEpoch == curEpoch && vault.isUnlocked {
            return
        }
        guard vault.isUnlocked else {
            wipeMemory()
            throw VaultError.locked
        }
        state = PersistedVaultSyncState()
        masterSeed = nil
        localMetaKey = nil
        minSeenAtCache = nil
        if let raw = try? vault.loadSyncState(),
           let decoded = try? JSONDecoder().decode(PersistedVaultSyncState.self, from: raw) {
            state = decoded
            if let b64 = decoded.masterSeedB64u,
               let seed = try? SyncCrypto.b64uDecode(b64),
               seed.count == SyncCrypto.masterSeedSize {
                masterSeed = seed
                localMetaKey = (try? DeviceKeys.fromMasterSeed(seed))?.localMetaKey
            }
        }
        loaded = true
        loadedEpoch = curEpoch
    }

    private func persist() throws {
        guard vault.isUnlocked else { throw VaultError.locked }
        let encoded = try JSONEncoder().encode(state)
        try vault.saveSyncState(encoded)
    }

    private func ensureSeed() throws -> Data {
        try ensureLoaded()
        if let existing = masterSeed { return existing }
        let generated = try SyncCrypto.generateMasterSeed()
        masterSeed = generated
        localMetaKey = try DeviceKeys.fromMasterSeed(generated).localMetaKey
        state.masterSeedB64u = SyncCrypto.b64uEncode(generated)
        try persist()
        return generated
    }

    private func ensureMetaKey() throws -> Data {
        if let k = localMetaKey { return k }
        let s = try ensureSeed()
        let k = try DeviceKeys.fromMasterSeed(s).localMetaKey
        localMetaKey = k
        return k
    }

    func getRelayConfig() throws -> (mode: SyncBridge.RelayMode, customUri: String, label: String, deviceCount: Int, deviceId: String) {
        try ensureLoaded()
        let mode: SyncBridge.RelayMode
        switch RelayGate.normalizeMode(state.relayMode) {
        case RelayGate.modeOffline: mode = .offline
        case RelayGate.modeCustom: mode = .custom
        case RelayGate.modeBuiltinCn: mode = .builtinCn
        default: mode = .builtin
        }
        let label = (state.localLabel?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? SyncBridge.defaultDeviceLabel
        let activeCount = state.devices.values.filter { !$0.revoked }.count
        let devId: String
        if let seed = masterSeed, let dk = try? DeviceKeys.fromMasterSeed(seed) {
            devId = dk.deviceId
        } else {
            devId = ""
        }
        return (mode, state.customRelayUri, label, activeCount, devId)
    }

    func setRelayMode(mode: SyncBridge.RelayMode, customUri: String, deviceLabel: String?) throws {
        try ensureLoaded()
        state.relayMode = mode.rawValue
        if mode == .custom {
            state.customRelayUri = customUri
        }
        if let lbl = deviceLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !lbl.isEmpty {
            state.localLabel = String(lbl.prefix(64))
        } else if (state.localLabel ?? "").isEmpty {
            state.localLabel = SyncBridge.defaultDeviceLabel
        }
        _ = try ensureSeed()
        try persist()
    }

    func setRelayConfig(mode: SyncBridge.RelayMode, customUri: String = "") throws {
        try setRelayMode(mode: mode, customUri: customUri, deviceLabel: nil)
    }

    func loadOrCreateMasterSeed() async throws -> Data { try ensureSeed() }
    func getLocalLabel() async throws -> String? { try ensureLoaded(); return state.localLabel ?? SyncBridge.defaultDeviceLabel }

    func setLocalLabel(_ label: String) async throws {
        try ensureLoaded()
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        state.localLabel = clean.isEmpty ? SyncBridge.defaultDeviceLabel : String(clean.prefix(64))
        try persist()
    }

    func getRelayProfile(_ relayIdOrAlias: String) async throws -> RelayProfile? {
        try ensureLoaded()
        return state.relays[relayIdOrAlias] ?? state.relays.values.first {
            !$0.alias.isEmpty && $0.alias.caseInsensitiveCompare(relayIdOrAlias) == .orderedSame
        }
    }

    func getDefaultRelayProfile() async throws -> RelayProfile? {
        try ensureLoaded()
        return state.relays.values.first { $0.isDefault } ?? state.relays.values.min { $0.relayId < $1.relayId }
    }

    func listRelayProfiles() async throws -> [RelayProfile] {
        try ensureLoaded()
        return state.relays.values.sorted { $0.relayId < $1.relayId }
    }

    func saveRelayProfile(_ profile: RelayProfile) async throws {
        try ensureLoaded()
        var updated = profile
        if updated.isDefault || state.relays.isEmpty {
            updated.isDefault = true
            for k in state.relays.keys where k != updated.relayId { state.relays[k]?.isDefault = false }
        }
        state.relays[updated.relayId] = updated
        try persist()
    }

    func listDevices() async throws -> [DeviceCard] {
        try ensureLoaded()
        return state.devices.values.filter { !$0.revoked }.sorted { $0.pairedAt < $1.pairedAt }
    }

    func listAllDevices() async throws -> [DeviceCard] {
        try ensureLoaded()
        return state.devices.values.sorted { $0.deviceId < $1.deviceId }
    }

    func getDevice(_ deviceId: String) async throws -> DeviceCard? {
        try ensureLoaded()
        return state.devices[deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }

    func putDevice(_ card: DeviceCard) async throws {
        try ensureLoaded()
        var c = card
        c.deviceId = c.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        state.devices[c.deviceId] = c
        try persist()
    }

    func deleteDevice(_ deviceId: String) async throws {
        try ensureLoaded()
        let key = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        state.devices.removeValue(forKey: key)
        state.peerKnownAssets.removeValue(forKey: key)
        try persist()
    }

    func addPendingTokenDelete(_ tokenId: String) async throws {
        try ensureLoaded()
        let t = tokenId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty && !state.pendingTokenDeletes.contains(t) else { return }
        state.pendingTokenDeletes.append(t)
        try persist()
    }

    func listPendingTokenDeletes() async throws -> [String] { try ensureLoaded(); return state.pendingTokenDeletes }

    func removePendingTokenDelete(_ tokenId: String) async throws {
        try ensureLoaded()
        let before = state.pendingTokenDeletes.count
        state.pendingTokenDeletes.removeAll { $0 == tokenId }
        if state.pendingTokenDeletes.count != before { try persist() }
    }

    func hasSeenMsgId(_ msgId: String) async throws -> Bool {
        try ensureLoaded()
        return state.seenMsgs[msgId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] != nil
    }

    func markSeenMsgId(_ msgId: String, createdAt: Int64, seenAt: Int64) async throws {
        try markSeenMsgIdInternal(msgId, createdAt: createdAt, seenAt: seenAt)
    }

    internal func markSeenMsgIdInternal(
        _ msgId: String,
        createdAt: Int64,
        seenAt: Int64,
        nowSec: Int64? = nil,
        minEntries: Int = defaultSeenMsgMinEntries,
        maxEntries: Int = defaultSeenMsgMaxEntries,
        persistToDisk: Bool = true
    ) throws {
        try ensureLoaded()
        let id = msgId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prev = state.seenMsgs[id]
        state.seenMsgs[id] = SeenMsgEntry(msgId: id, createdAt: createdAt, seenAt: seenAt)
        if let p = prev, let curMin = minSeenAtCache, p.seenAt == curMin, seenAt > curMin {
            minSeenAtCache = nil
        } else if state.seenMsgs.count == 1 {
            minSeenAtCache = seenAt
        } else if let curMin = minSeenAtCache, seenAt < curMin {
            minSeenAtCache = seenAt
        }

        if state.seenMsgs.count > minEntries {
            let effNow = nowSec ?? Int64(Date().timeIntervalSince1970)
            let cutoff = effNow - defaultSeenMsgRetentionDays * 86_400
            let overMax = state.seenMsgs.count - maxEntries
            var handledFastPath = false

            if overMax <= 0 {
                if minSeenAtCache == nil {
                    var m: Int64?
                    for e in state.seenMsgs.values {
                        if m == nil || e.seenAt < m! { m = e.seenAt }
                    }
                    minSeenAtCache = m
                }
                if let m = minSeenAtCache, m >= cutoff {
                    handledFastPath = true
                }
            } else if overMax == 1, let m = minSeenAtCache, m >= cutoff {
                var victim: SeenMsgEntry?
                var secondSeenAt: Int64?
                for e in state.seenMsgs.values {
                    if let v = victim {
                        let isSmaller = (e.seenAt != v.seenAt)
                            ? (e.seenAt < v.seenAt)
                            : ((e.createdAt != v.createdAt) ? (e.createdAt < v.createdAt) : (e.msgId < v.msgId))
                        if isSmaller {
                            if secondSeenAt == nil || v.seenAt < secondSeenAt! { secondSeenAt = v.seenAt }
                            victim = e
                        } else if secondSeenAt == nil || e.seenAt < secondSeenAt! {
                            secondSeenAt = e.seenAt
                        }
                    } else {
                        victim = e
                    }
                }
                if let v = victim {
                    state.seenMsgs.removeValue(forKey: v.msgId)
                    if v.createdAt > state.replayWatermarkTs {
                        state.replayWatermarkTs = v.createdAt
                    }
                }
                minSeenAtCache = secondSeenAt
                handledFastPath = true
            }

            if !handledFastPath {
                let sorted = state.seenMsgs.values.sorted {
                    if $0.seenAt != $1.seenAt { return $0.seenAt < $1.seenAt }
                    if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                    return $0.msgId < $1.msgId
                }
                var nextMin: Int64?
                for entry in sorted {
                    let needCapEvict = state.seenMsgs.count > maxEntries
                    if !needCapEvict && state.seenMsgs.count <= minEntries {
                        nextMin = entry.seenAt
                        break
                    }
                    if needCapEvict || entry.seenAt < cutoff {
                        state.seenMsgs.removeValue(forKey: entry.msgId)
                        if entry.createdAt > state.replayWatermarkTs {
                            state.replayWatermarkTs = entry.createdAt
                        }
                    } else {
                        nextMin = entry.seenAt
                        break
                    }
                }
                minSeenAtCache = nextMin
            }
        }

        if persistToDisk {
            try persist()
        }
    }

    internal func debugSeenMsgState() throws -> (count: Int, minSeenAtCache: Int64?, watermark: Int64) {
        try ensureLoaded()
        return (state.seenMsgs.count, minSeenAtCache, state.replayWatermarkTs)
    }

    func getReplayWatermark() async throws -> Int64 { try ensureLoaded(); return state.replayWatermarkTs }

    func getCachedManifest(_ itemId: String) async throws -> CachedManifestEntry? {
        try ensureLoaded()
        let mk = try ensureMetaKey()
        guard let sealed = state.sealedManifestCache[itemId] else { return nil }
        if let opened = LocalMetaCacheCodec.openCachedManifest(localMetaKey32: mk, itemId: itemId, sealedB64u: sealed) {
            return opened
        }
        state.sealedManifestCache.removeValue(forKey: itemId)
        try? persist()
        return nil
    }

    func putCachedManifest(_ entry: CachedManifestEntry) async throws {
        try ensureLoaded()
        let mk = try ensureMetaKey()
        state.sealedManifestCache[entry.itemId] = try LocalMetaCacheCodec.sealCachedManifest(localMetaKey32: mk, entry: entry)
        try persist()
    }

    func deleteCachedManifest(_ itemId: String) async throws {
        try ensureLoaded()
        if state.sealedManifestCache.removeValue(forKey: itemId) != nil { try persist() }
    }

    func pruneCachedManifests(_ activeItemIds: Set<String>) async throws {
        try ensureLoaded()
        var changed = false
        for k in Array(state.sealedManifestCache.keys) where !activeItemIds.contains(k) {
            state.sealedManifestCache.removeValue(forKey: k)
            changed = true
        }
        if changed { try persist() }
    }

    func getCheckpoint(direction: String, msgId: String, partId: Int) async throws -> TransferCheckpoint? {
        try ensureLoaded()
        let mk = try ensureMetaKey()
        let k = TransferCheckpoint.buildKey(direction: direction, msgId: msgId, partId: partId)
        guard let sealed = state.sealedCheckpoints[k] else { return nil }
        let nowSec = Int64(Date().timeIntervalSince1970)
        if let cp = LocalMetaCacheCodec.openCheckpoint(localMetaKey32: mk, key: k, sealedB64u: sealed),
           cp.expiresAt <= 0 || cp.expiresAt >= nowSec {
            return cp
        }
        state.sealedCheckpoints.removeValue(forKey: k)
        try? persist()
        return nil
    }

    func putCheckpoint(_ cp: TransferCheckpoint) async throws {
        try ensureLoaded()
        let mk = try ensureMetaKey()
        if state.sealedCheckpoints.count > 256 {
            let nowSec = Int64(Date().timeIntervalSince1970)
            for k in Array(state.sealedCheckpoints.keys) {
                guard let sealed = state.sealedCheckpoints[k],
                      let existing = LocalMetaCacheCodec.openCheckpoint(localMetaKey32: mk, key: k, sealedB64u: sealed),
                      existing.expiresAt <= 0 || existing.expiresAt >= nowSec else {
                    state.sealedCheckpoints.removeValue(forKey: k)
                    continue
                }
            }
        }
        let k = cp.key.isEmpty ? TransferCheckpoint.buildKey(direction: cp.direction, msgId: msgIdForCheckpoint(cp), partId: cp.partId) : cp.key
        state.sealedCheckpoints[k] = try LocalMetaCacheCodec.sealCheckpoint(localMetaKey32: mk, cp: cp)
        try persist()
    }

    private func msgIdForCheckpoint(_ cp: TransferCheckpoint) -> String { cp.msgId }

    func deleteCheckpoint(direction: String, msgId: String, partId: Int) async throws {
        try ensureLoaded()
        let k = TransferCheckpoint.buildKey(direction: direction, msgId: msgId, partId: partId)
        if state.sealedCheckpoints.removeValue(forKey: k) != nil { try persist() }
    }

    func recordDeviceTransfer(deviceId: String, at unixSec: Int64) throws {
        try ensureLoaded()
        let key = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, unixSec > 0 else { return }
        let prev = state.deviceLastTransferAt[key] ?? 0
        if unixSec > prev {
            state.deviceLastTransferAt[key] = unixSec
            try persist()
        }
    }

    func updatePeerLabelIfNewer(deviceId: String, newLabel: String, platform: String?, msgTs: Int64) throws -> Bool {
        try ensureLoaded()
        let key = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanLabel = String(newLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        let cleanPlat = (platform ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !cleanLabel.isEmpty, var card = state.devices[key], !card.revoked else {
            return false
        }
        let prevTs = state.deviceLabelUpdatedAt[key] ?? 0
        if msgTs > 0 && prevTs > 0 && msgTs < prevTs {
            return false
        }
        let nextTs = max(prevTs, max(msgTs, 1))
        let labelChanged = card.label != cleanLabel
        let platChanged = !cleanPlat.isEmpty && card.platform != cleanPlat
        if labelChanged || platChanged || nextTs != prevTs {
            card.label = cleanLabel
            if !cleanPlat.isEmpty { card.platform = cleanPlat }
            state.devices[key] = card
            state.deviceLabelUpdatedAt[key] = nextTs
            try persist()
        }
        return labelChanged || platChanged
    }

    func ensureTransferActivityMigrated(fallbackSyncEpochs: [String: Int64], nowSec: Int64) throws {
        try ensureLoaded()
        guard !state.transferActivityMigrated else { return }
        let safeNow = max(nowSec, 1)
        for (id, card) in state.devices where !card.revoked {
            let key = id.lowercased()
            if (state.deviceLastTransferAt[key] ?? 0) <= 0 {
                let fallback = fallbackSyncEpochs[key] ?? 0
                state.deviceLastTransferAt[key] = max(card.pairedAt, max(fallback, safeNow))
            }
        }
        state.transferActivityMigrated = true
        try persist()
    }

    func getInactiveDeviceCandidates(nowSec: Int64, maxIdleSec: Int64) throws -> [String] {
        try ensureLoaded()
        guard nowSec >= 1_700_000_000, maxIdleSec > 0 else { return [] }
        var dirty = false
        var expired: [String] = []
        for (id, card) in state.devices where !card.revoked {
            let key = id.lowercased()
            let anchorTs = max(state.deviceLastTransferAt[key] ?? 0, card.pairedAt)
            if anchorTs <= 0 {
                state.deviceLastTransferAt[key] = nowSec
                dirty = true
                continue
            }
            guard nowSec > anchorTs else { continue }
            if (nowSec - anchorTs) >= maxIdleSec {
                expired.append(key)
            }
        }
        if dirty {
            try persist()
        }
        return expired.sorted()
    }

    static let maxKnownAssetsPerPeer: Int = 2000

    func getPeerKnownAssets(deviceId: String) throws -> Set<String> {
        try ensureLoaded()
        let key = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return [] }
        return Set(SyncPeerInfo.sanitizeAssetIds(state.peerKnownAssets[key] ?? []))
    }

    func recordPeerKnownAssets(deviceId: String, assetIds: [String]) throws {
        try ensureLoaded()
        let key = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let incoming = SyncPeerInfo.sanitizeAssetIds(assetIds)
        guard !key.isEmpty, !incoming.isEmpty else { return }

        let incomingSet = Set(incoming)
        let prev = SyncPeerInfo.sanitizeAssetIds(state.peerKnownAssets[key] ?? [])
        let retainedPrev = prev.filter { !incomingSet.contains($0) }
        var combined = retainedPrev + incoming
        if combined.count > Self.maxKnownAssetsPerPeer {
            combined = Array(combined.suffix(Self.maxKnownAssetsPerPeer))
        }
        if combined != state.peerKnownAssets[key] {
            state.peerKnownAssets[key] = combined
            try persist()
        }
    }

    func clearDeviceActivityMeta(_ deviceId: String) throws {
        try ensureLoaded()
        let key = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let r1 = state.deviceLastTransferAt.removeValue(forKey: key) != nil
        let r2 = state.deviceLabelUpdatedAt.removeValue(forKey: key) != nil
        let r3 = state.peerKnownAssets.removeValue(forKey: key) != nil
        if r1 || r2 || r3 {
            try persist()
        }
    }

    // MARK: - Shared Spaces & Web Shares Encrypted Store

    func getSpacesSnapshot() throws -> (spaces: [String: SharedSpaceRecord], invites: [String: IncomingSpaceInvite]) {
        try ensureLoaded()
        return (state.sharedSpaces, state.incomingSpaceInvites)
    }

    func getSharedSpace(_ spaceId: String) throws -> SharedSpaceRecord? {
        try ensureLoaded()
        return state.sharedSpaces[spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }

    func putSharedSpace(_ rec: SharedSpaceRecord) throws {
        try ensureLoaded()
        let sid = rec.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !sid.isEmpty else { return }
        var clean = rec
        clean.id = sid
        state.sharedSpaces[sid] = clean
        try persist()
    }

    func deleteSharedSpace(_ spaceId: String) throws {
        try ensureLoaded()
        let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let r1 = state.sharedSpaces.removeValue(forKey: sid) != nil
        let r2 = state.incomingSpaceInvites.removeValue(forKey: sid) != nil
        if r1 || r2 {
            try persist()
        }
    }

    func putIncomingSpaceInvite(_ invite: IncomingSpaceInvite) throws {
        try ensureLoaded()
        let sid = invite.spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !sid.isEmpty else { return }
        var clean = invite
        clean.spaceId = sid
        state.incomingSpaceInvites[sid] = clean
        try persist()
    }

    func removeIncomingSpaceInvite(_ spaceId: String) throws -> IncomingSpaceInvite? {
        try ensureLoaded()
        let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let removed = state.incomingSpaceInvites.removeValue(forKey: sid) else { return nil }
        try persist()
        return removed
    }

    func removeIncomingSpaceInviteIfFrom(spaceId: String, fromDeviceId: String) throws {
        try ensureLoaded()
        let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let from = fromDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let inv = state.incomingSpaceInvites[sid],
           inv.fromDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == from {
            state.incomingSpaceInvites.removeValue(forKey: sid)
            try persist()
        }
    }

    func removePeerFromSpaces(_ peerId: String) throws {
        try ensureLoaded()
        let cleanPeer = peerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanPeer.isEmpty else { return }
        var dirty = false
        for (sid, var sp) in state.sharedSpaces {
            if sp.members.removeValue(forKey: cleanPeer) != nil {
                state.sharedSpaces[sid] = sp
                dirty = true
            }
        }
        for (sid, inv) in state.incomingSpaceInvites {
            if inv.fromDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == cleanPeer {
                state.incomingSpaceInvites.removeValue(forKey: sid)
                dirty = true
            }
        }
        if dirty {
            try persist()
        }
    }

    func listWebShares(noteId: String? = nil, nowSec: Int64 = Int64(Date().timeIntervalSince1970)) throws -> [WebShareRecord] {
        try ensureLoaded()
        let filtered = state.webShares.filter { $0.expiresAt <= 0 || $0.expiresAt > nowSec }
        if filtered.count != state.webShares.count {
            state.webShares = filtered
            try persist()
        }
        let targetNote = noteId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matching = targetNote.isEmpty ? filtered : filtered.filter { $0.noteId == targetNote }
        return matching.sorted { $0.createdAt > $1.createdAt }
    }

    func saveWebShare(_ rec: WebShareRecord) throws {
        try ensureLoaded()
        state.webShares.removeAll { $0.id == rec.id }
        state.webShares.insert(rec, at: 0)
        if state.webShares.count > 200 {
            state.webShares = Array(state.webShares.prefix(200))
        }
        try persist()
    }

    func deleteWebShare(_ shareId: String) throws {
        try ensureLoaded()
        let cleanId = shareId.trimmingCharacters(in: .whitespacesAndNewlines)
        let before = state.webShares.count
        state.webShares.removeAll { $0.id == cleanId }
        if state.webShares.count != before {
            try persist()
        }
    }

    func retainWebShares(_ activeIds: Set<String>) throws {
        try ensureLoaded()
        let before = state.webShares.count
        state.webShares.removeAll { !activeIds.contains($0.id) }
        if state.webShares.count != before {
            try persist()
        }
    }
}

// MARK: - `runnote.note.v2` & `runnote.profile.v1` Parcel Codec

public struct ParcelAssetMeta: Codable, Sendable, Equatable {
    public var assetId: String
    public var sha256: String
    public var mime: String
    public var fileName: String

    public init(
        assetId: String,
        sha256: String,
        mime: String = "application/octet-stream",
        fileName: String = ""
    ) {
        self.assetId = assetId
        self.sha256 = sha256
        self.mime = mime
        self.fileName = fileName
    }

    enum CodingKeys: String, CodingKey {
        case assetId, sha256, mime, fileName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.assetId = (try? c.decodeIfPresent(String.self, forKey: .assetId)) ?? ""
        self.sha256 = (try? c.decodeIfPresent(String.self, forKey: .sha256)) ?? self.assetId
        self.mime = (try? c.decodeIfPresent(String.self, forKey: .mime)) ?? "application/octet-stream"
        self.fileName = (try? c.decodeIfPresent(String.self, forKey: .fileName)) ?? ""
    }
}

public struct NoteParcelInlineMeta: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var format: Int
    public var noteId: String
    public var title: String
    public var noteType: String
    public var rev: Int
    public var contentHash: String
    public var localContentHash: String
    public var baseHash: String
    public var sortOrder: Double
    public var originDeviceId: String
    public var originPlatform: String
    public var updatedAt: String
    public var assetCount: Int
    public var assets: [ParcelAssetMeta]
    public var ocrText: String
    public var ocrAssetIds: [String]
    public var allAssetIds: [String]
    public var reusedAssetIds: [String]
    public var incremental: Bool

    public init(
        schemaVersion: Int = 2,
        format: Int = 2,
        noteId: String = "",
        title: String = "未命名笔记",
        noteType: String = "text",
        rev: Int = 1,
        contentHash: String = "",
        localContentHash: String = "",
        baseHash: String = "",
        sortOrder: Double = 0.0,
        originDeviceId: String = "",
        originPlatform: String = "ios",
        updatedAt: String = "",
        assetCount: Int = 0,
        assets: [ParcelAssetMeta] = [],
        ocrText: String = "",
        ocrAssetIds: [String] = [],
        allAssetIds: [String] = [],
        reusedAssetIds: [String] = [],
        incremental: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.format = format
        self.noteId = noteId
        self.title = title
        self.noteType = noteType
        self.rev = rev
        self.contentHash = contentHash
        self.localContentHash = localContentHash
        self.baseHash = baseHash
        self.sortOrder = sortOrder
        self.originDeviceId = originDeviceId
        self.originPlatform = originPlatform
        self.updatedAt = updatedAt
        self.assetCount = assetCount
        self.assets = assets
        self.ocrText = ocrText
        self.ocrAssetIds = ocrAssetIds
        self.allAssetIds = SyncPeerInfo.sanitizeAssetIds(allAssetIds)
        self.reusedAssetIds = SyncPeerInfo.sanitizeAssetIds(reusedAssetIds)
        self.incremental = incremental
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, format, noteId, title, noteType, rev
        case contentHash, localContentHash, baseHash, sortOrder
        case originDeviceId, originPlatform, updatedAt
        case assetCount, assets, ocrText, ocrAssetIds
        case allAssetIds, reusedAssetIds, incremental
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 2
        self.format = (try? c.decodeIfPresent(Int.self, forKey: .format)) ?? 2
        self.noteId = (try? c.decodeIfPresent(String.self, forKey: .noteId)) ?? ""
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "未命名笔记"
        self.noteType = (try? c.decodeIfPresent(String.self, forKey: .noteType)) ?? "text"
        self.rev = max(1, (try? c.decodeIfPresent(Int.self, forKey: .rev)) ?? 1)
        self.contentHash = (try? c.decodeIfPresent(String.self, forKey: .contentHash)) ?? ""
        self.localContentHash = (try? c.decodeIfPresent(String.self, forKey: .localContentHash)) ?? ""
        self.baseHash = (try? c.decodeIfPresent(String.self, forKey: .baseHash)) ?? ""
        self.sortOrder = (try? c.decodeIfPresent(Double.self, forKey: .sortOrder)) ?? 0.0
        self.originDeviceId = (try? c.decodeIfPresent(String.self, forKey: .originDeviceId)) ?? ""
        self.originPlatform = (try? c.decodeIfPresent(String.self, forKey: .originPlatform)) ?? "ios"
        self.updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
        let decodedAssets = (try? c.decodeIfPresent([ParcelAssetMeta].self, forKey: .assets)) ?? []
        self.assets = decodedAssets
        self.assetCount = (try? c.decodeIfPresent(Int.self, forKey: .assetCount)) ?? decodedAssets.count
        self.ocrText = (try? c.decodeIfPresent(String.self, forKey: .ocrText)) ?? ""
        self.ocrAssetIds = (try? c.decodeIfPresent([String].self, forKey: .ocrAssetIds)) ?? []
        self.allAssetIds = SyncPeerInfo.sanitizeAssetIds(
            (try? c.decodeIfPresent([String].self, forKey: .allAssetIds)) ?? []
        )
        self.reusedAssetIds = SyncPeerInfo.sanitizeAssetIds(
            (try? c.decodeIfPresent([String].self, forKey: .reusedAssetIds)) ?? []
        )
        self.incremental = (try? c.decodeIfPresent(Bool.self, forKey: .incremental)) ?? false
    }
}

internal enum NoteParcelCodec {
    typealias ParcelAssetMeta = RunNoteCore.ParcelAssetMeta
    typealias NoteParcelInlineMeta = RunNoteCore.NoteParcelInlineMeta
    static let appId = "com.yellowdking.runnote"
    static let schema = "runnote.note.v2"
    static let profileSchema = "runnote.profile.v1"
    static let spaceSchema = "runnote.space.v1"

    static func isProfileControlSchema(_ raw: String) -> Bool {
        let low = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return low == profileSchema || low == "runnote.device.v1" || low == "runnote.peer_meta.v1"
    }

    static func isSpaceControlSchema(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == spaceSchema
    }

    static func isLegacyPullSchema(_ raw: String) -> Bool {
        let low = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return low == "runnote.pull.v1" || low == "runnote.pull.v2"
    }

    static func encodeDeviceRenameParcel(deviceId: String, label: String, platform: String = "ios", updatedAt: Int64) -> ParcelInput {
        ParcelInput(
            appId: appId,
            schema: profileSchema,
            inlinePayload: [
                "op": .string("device_rename"),
                "deviceId": .string(deviceId),
                "label": .string(String(label.prefix(64))),
                "platform": .string(platform),
                "updatedAt": .int(updatedAt),
            ],
            blobs: []
        )
    }

    static func encodeDeviceUnpairParcel(deviceId: String, updatedAt: Int64 = Int64(Date().timeIntervalSince1970)) -> ParcelInput {
        ParcelInput(
            appId: appId,
            schema: profileSchema,
            inlinePayload: [
                "op": .string("device_unpair"),
                "deviceId": .string(deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()),
                "platform": .string("ios"),
                "updatedAt": .int(updatedAt),
            ],
            blobs: []
        )
    }

    private static let assetIdRegex = try! NSRegularExpression(pattern: #"^[a-f0-9]{64}$"#, options: [.caseInsensitive])
    private static let htmlAssetRegex = try! NSRegularExpression(pattern: #"data-asset-id=["']([a-f0-9]{64})["']"#, options: [.caseInsensitive])
    private static let mdAssetRegex = try! NSRegularExpression(pattern: #"asset://([a-f0-9]{64})"#, options: [.caseInsensitive])

    static func mimeToExt(_ mime: String) -> String {
        switch mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "image/png": return ".png"
        case "image/jpeg", "image/jpg": return ".jpg"
        case "image/webp": return ".webp"
        case "image/gif": return ".gif"
        case "image/svg+xml": return ".svg"
        case "application/pdf": return ".pdf"
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return ".m4a"
        case "audio/aac": return ".aac"
        case "audio/webm": return ".webm"
        case "audio/ogg": return ".ogg"
        case "audio/mpeg", "audio/mp3": return ".mp3"
        case "audio/wav", "audio/x-wav": return ".wav"
        case "video/mp4": return ".mp4"
        case "video/quicktime": return ".mov"
        case "video/x-m4v", "video/m4v": return ".m4v"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document": return ".docx"
        case "application/msword": return ".doc"
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": return ".xlsx"
        case "application/vnd.ms-excel": return ".xls"
        case "text/csv", "application/csv": return ".csv"
        case "text/tab-separated-values": return ".tsv"
        case "application/vnd.openxmlformats-officedocument.presentationml.presentation": return ".pptx"
        case "application/vnd.ms-powerpoint": return ".ppt"
        case "text/plain": return ".txt"
        case "text/markdown": return ".md"
        case "application/rtf", "text/rtf": return ".rtf"
        default: return ".bin"
        }
    }

    static func extToMime(_ fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "pdf": return "application/pdf"
        case "m4a": return "audio/mp4"
        case "aac": return "audio/aac"
        case "webm": return "audio/webm"
        case "ogg": return "audio/ogg"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "m4v": return "video/x-m4v"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "doc": return "application/msword"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "xls": return "application/vnd.ms-excel"
        case "csv": return "text/csv"
        case "tsv": return "text/tab-separated-values"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "ppt": return "application/vnd.ms-powerpoint"
        case "txt": return "text/plain"
        case "md": return "text/markdown"
        case "rtf": return "application/rtf"
        default: return "application/octet-stream"
        }
    }

    static func collectNoteAssetIds(_ note: Note) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []

        func appendId(_ raw: String) {
            let low = raw.lowercased()
            if seen.insert(low).inserted { ordered.append(low) }
        }

        func walk(_ val: JSONValue) {
            switch val {
            case .string(let s):
                let fullRange = NSRange(s.startIndex..<s.endIndex, in: s)
                if s.count == 64 && assetIdRegex.firstMatch(in: s, options: [], range: fullRange) != nil {
                    appendId(s)
                } else {
                    for m in htmlAssetRegex.matches(in: s, options: [], range: fullRange) {
                        if let r = Range(m.range(at: 1), in: s) { appendId(String(s[r])) }
                    }
                    for m in mdAssetRegex.matches(in: s, options: [], range: fullRange) {
                        if let r = Range(m.range(at: 1), in: s) { appendId(String(s[r])) }
                    }
                }
            case .array(let arr):
                arr.forEach(walk)
            case .object(let obj):
                for k in obj.keys.sorted() {
                    if let v = obj[k] { walk(v) }
                }
            default:
                break
            }
        }

        for regAid in NoteBlockRegistry.shared.extractAssetIds(for: note) {
            appendId(regAid)
        }
        walk(.object(note.content))
        return ordered
    }

    static func normalizeNoteForExport(_ note: Note) -> Note {
        var copy = note
        copy.schemaVersion = 2
        if copy.type == "text" {
            var content = NoteCodec.sanitizeTextNoteContent(copy.content)
            let htmlVal = content["html"]?.stringValue ?? ""
            let mdVal = content["markdown"]?.stringValue ?? ""
            if htmlVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !mdVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                content["html"] = .string(NoteCodec.markdownToHtml(mdVal))
            } else if htmlVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                content["html"] = .string("<p></p>")
            }
            if mdVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !htmlVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                content["markdown"] = .string(NoteCodec.htmlToMarkdown(htmlVal))
            }
            if content["embeds"] == nil {
                content["embeds"] = .array([])
            }
            copy.content = content
        }
        return copy
    }

    static func knownAssetIdsForPeer(
        note: Note,
        peerId: String,
        extraKnown: Set<String> = []
    ) -> Set<String> {
        var out = Set(SyncPeerInfo.sanitizeAssetIds(Array(extraKnown)))
        let cleanPeer = peerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanPeer.isEmpty else { return out }
        for (pid, rec) in note.syncMeta.peers where pid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == cleanPeer {
            for aid in SyncPeerInfo.sanitizeAssetIds(rec.syncedAssetIds) {
                out.insert(aid)
            }
        }
        return out
    }

    static func encodeParcel(
        note: Note,
        ocrText: String,
        originDeviceId: String,
        vault: VaultManager,
        targetPeerId: String = "",
        knownAssetIds: Set<String> = []
    ) throws -> (ParcelInput, NoteParcelInlineMeta) {
        let exportNote = normalizeNoteForExport(note)
        let noteJsonBytes = Data(try exportNote.toJSONValue().toJSONString().utf8)
        let effectiveKnown = knownAssetIdsForPeer(note: note, peerId: targetPeerId, extraKnown: knownAssetIds)

        var blobs: [BlobInput] = [
            BlobInput.fromData(noteJsonBytes, name: "note.json", role: "note", mime: "application/json")
        ]
        var assetMetas: [ParcelAssetMeta] = []
        var allAssetIds: [String] = []
        var reusedAssetIds: [String] = []
        let assetIds = collectNoteAssetIds(exportNote)
        for (idx, aid) in assetIds.enumerated() {
            if effectiveKnown.contains(aid) && vault.hasAsset(aid) {
                allAssetIds.append(aid)
                reusedAssetIds.append(aid)
                continue
            }
            guard let (rawBytes, mime) = try? vault.getAssetBytes(assetId: aid) else { continue }
            allAssetIds.append(aid)
            let cleanMime = mime.isEmpty ? "application/octet-stream" : mime
            let fname = "asset_\(idx)_\(aid.prefix(12))\(mimeToExt(cleanMime))"
            blobs.append(BlobInput.fromData(rawBytes, name: fname, role: "asset", mime: cleanMime))
            assetMetas.append(ParcelAssetMeta(assetId: aid, sha256: aid, mime: cleanMime, fileName: fname))
        }

        let localHash = NoteCodec.computeNoteContentHash(note)
        let exportHash = NoteCodec.computeNoteContentHash(exportNote)
        let rev = max(1, note.syncMeta.rev)
        let inlineMeta = NoteParcelInlineMeta(
            schemaVersion: 2,
            format: 2,
            noteId: note.id,
            title: String((note.title.isEmpty ? "未命名笔记" : note.title).prefix(120)),
            noteType: note.type.isEmpty ? "text" : note.type,
            rev: rev,
            contentHash: exportHash,
            localContentHash: localHash,
            baseHash: note.syncMeta.baseHash,
            sortOrder: note.sortOrder,
            originDeviceId: originDeviceId,
            originPlatform: "ios",
            updatedAt: note.updatedAt,
            assetCount: assetMetas.count,
            assets: assetMetas,
            ocrText: String(ocrText.prefix(4000)),
            ocrAssetIds: note.syncMeta.ocrAssetIds,
            allAssetIds: allAssetIds,
            reusedAssetIds: reusedAssetIds,
            incremental: !reusedAssetIds.isEmpty
        )

        let metaData = try JSONEncoder().encode(inlineMeta)
        let sdkInline = try JSONDecoder().decode([String: SyncToolSDK.JSONValue].self, from: metaData)
        let input = ParcelInput(appId: appId, schema: schema, inlinePayload: sdkInline, blobs: blobs)
        return (input, inlineMeta)
    }

    static func importReceivedParcel(
        _ received: ReceivedParcel,
        into vault: VaultManager,
        forceNotebookId: String? = nil,
        forceTrashed: Bool? = nil,
        forceSpaceOwnerId: String? = nil
    ) throws -> IncomingMergeResult? {
        defer { received.cleanupTempFiles() }
        if isProfileControlSchema(received.manifest.schema) {
            return nil
        }
        var inlineMeta = NoteParcelInlineMeta()
        if let inlineObj = received.manifest.inlinePayload,
           let rawInline = try? JSONEncoder().encode(inlineObj),
           let parsed = try? JSONDecoder().decode(NoteParcelInlineMeta.self, from: rawInline) {
            inlineMeta = parsed
        }

        var mimeByName: [String: String] = [:]
        for am in inlineMeta.assets where !am.fileName.isEmpty && !am.mime.isEmpty {
            mimeByName[am.fileName] = am.mime
        }
        for bm in received.manifest.blobs where !bm.name.isEmpty && !bm.mime.isEmpty {
            if mimeByName[bm.name] == nil { mimeByName[bm.name] = bm.mime }
        }

        var decodedNote: Note?
        var noteBlobIndex: Int?

        // Pass 1: Validate and decode the note JSON BEFORE writing any `.rna` assets into the vault
        for (idx, blob) in received.blobs.enumerated() {
            let fname = blob.safeName
            if fname == "note.json" || (fname.hasPrefix("note_") && fname.hasSuffix(".json")) {
                let raw = try blob.readBytesVerified()
                if let text = String(data: raw, encoding: .utf8),
                   let jv = try? JSONValue.parseJSONString(text),
                   let parsed = try? Note.fromJSONValue(jv) {
                    decodedNote = parsed
                    noteBlobIndex = idx
                    break
                }
            }
        }

        if decodedNote == nil, let inlineObj = received.manifest.inlinePayload {
            if let noteSdk = inlineObj["note"],
               let rawNote = try? JSONEncoder().encode(noteSdk),
               let text = String(data: rawNote, encoding: .utf8),
               let jv = try? JSONValue.parseJSONString(text),
               let parsed = try? Note.fromJSONValue(jv) {
                decodedNote = parsed
            } else if let textBody = inlineObj["text"]?.stringValue {
                let firstLine = textBody.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { !$0.isEmpty } ?? ""
                let title = (!inlineMeta.title.isEmpty && inlineMeta.title != "未命名笔记")
                    ? inlineMeta.title
                    : (firstLine.isEmpty ? "同步笔记" : String(firstLine.prefix(36)))
                decodedNote = Note(
                    id: inlineMeta.noteId.isEmpty ? UUID().uuidString.lowercased() : inlineMeta.noteId,
                    type: "text",
                    title: title,
                    content: [
                        "html": .string(NoteCodec.markdownToHtml(textBody)),
                        "markdown": .string(textBody),
                        "embeds": .array([])
                    ]
                )
            }
        }

        guard var finalNote = decodedNote else { return nil }

        // Pass 2: Persist verified attachment blobs only after `finalNote` is confirmed valid
        var savedAssets: [String: (mime: String, fileName: String)] = [:]
        for (idx, blob) in received.blobs.enumerated() where idx != noteBlobIndex {
            let fname = blob.safeName
            let raw = try blob.readBytesVerified()
            let mime = mimeByName[fname] ?? (blob.descriptor.mime.isEmpty ? extToMime(fname) : blob.descriptor.mime)
            let (aid, resolvedMime) = try vault.saveAsset(rawBytes: raw, mime: mime, transcodeIfNeeded: false)
            savedAssets[aid] = (resolvedMime, fname)
        }
        if finalNote.type == "text" {
            finalNote.content = NoteCodec.sanitizeTextNoteContent(finalNote.content)
        }

        let sender = received.manifest.sender
        let senderId = sender.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? inlineMeta.originDeviceId.trimmingCharacters(in: .whitespacesAndNewlines)
            : sender.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let senderLabel = sender.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "已配对设备"
            : sender.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let senderPlatform = (sender.platform ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? inlineMeta.originPlatform
            : (sender.platform ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let candidateAssets = SyncPeerInfo.sanitizeAssetIds(
            inlineMeta.allAssetIds
                + inlineMeta.reusedAssetIds
                + collectNoteAssetIds(finalNote)
                + Array(savedAssets.keys)
        )
        let locallyPresentAssets = candidateAssets.filter { vault.hasAsset($0) }

        return try vault.applyIncomingSyncNote(
            incomingNote: finalNote,
            senderId: senderId,
            senderLabel: senderLabel,
            senderPlatform: senderPlatform,
            incomingRev: inlineMeta.rev,
            incomingContentHash: inlineMeta.contentHash,
            incomingBaseHash: inlineMeta.baseHash,
            incomingOcrText: inlineMeta.ocrText,
            incomingOcrAssetIds: inlineMeta.ocrAssetIds,
            incomingSyncedAssetIds: locallyPresentAssets,
            forceNotebookId: forceNotebookId,
            forceTrashed: forceTrashed,
            forceSpaceOwnerId: forceSpaceOwnerId
        )
    }
}
