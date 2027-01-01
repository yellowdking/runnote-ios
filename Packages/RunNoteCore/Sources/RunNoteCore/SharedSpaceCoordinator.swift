import Foundation
import SyncToolSDK

public extension Notification.Name {
    static let runNoteSharedSpacesDidChange = Notification.Name("com.yellowdking.runnote.sharedSpacesDidChange")
}

/// Owner-published isolated Shared Spaces coordinator (`runnote.space.v1`),
/// wire-compatible with Desktop (`runnote`) and Android (`runnote-android`).
public final class SharedSpaceCoordinator: @unchecked Sendable {
    public static let spaceIdPrefix: String = "space_"
    private static let spaceIdRegex = try! NSRegularExpression(pattern: #"^space_[a-f0-9]{12,32}$"#)
    private static let maxManifestEntries: Int = 500
    private static let tombstoneTtlSec: Int64 = 30 * 86_400
    private static let maxTombstones: Int = 500

    private static let colorKeyToHex: [String: String] = [
        "jade": "#4B8B78",
        "slate": "#5B7C99",
        "amber": "#B87A56",
        "rose": "#9B6B7A",
        "plum": "#7C6FA0",
    ]

    private let vault: VaultManager
    private let keyStore: VaultSyncKeyStore
    private weak var bridge: SyncBridge?
    private let lock = NSLock()
    private var processingItemIds = Set<String>()

    internal init(vault: VaultManager, keyStore: VaultSyncKeyStore, bridge: SyncBridge) {
        self.vault = vault
        self.keyStore = keyStore
        self.bridge = bridge
    }

    public static func isValidSpaceId(_ raw: String?) -> Bool {
        let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return false }
        let r = NSRange(s.startIndex..<s.endIndex, in: s)
        return spaceIdRegex.firstMatch(in: s, options: [], range: r) != nil
    }

    public static func normalizeColorHex(_ raw: String?) -> String {
        let v = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return "#4B8B78" }
        if let mapped = colorKeyToHex[v.lowercased()] { return mapped }
        if v.hasPrefix("#") && (v.count == 7 || v.count == 4) { return v }
        return "#4B8B78"
    }

    public static func pruneTombstones(_ raw: [String: Int64], nowSec: Int64 = Int64(Date().timeIntervalSince1970)) -> [String: Int64] {
        let cutoff = nowSec - tombstoneTtlSec
        let sorted = raw
            .filter { !$0.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.value >= cutoff }
            .sorted { $0.value > $1.value }
            .prefix(maxTombstones)
        var out: [String: Int64] = [:]
        out.reserveCapacity(sorted.count)
        for (k, v) in sorted {
            out[k.trimmingCharacters(in: .whitespacesAndNewlines)] = v
        }
        return out
    }

    private static func newSpaceId() -> String {
        let hex = VaultCrypto.randomBytes(8).map { String(format: "%02x", $0) }.joined()
        return spaceIdPrefix + hex
    }

    private func postChange(kind: String, spaceId: String = "") {
        NotificationCenter.default.post(
            name: .runNoteSharedSpacesDidChange,
            object: nil,
            userInfo: ["kind": kind, "spaceId": spaceId]
        )
    }

    private func isTransientError(_ error: Error) -> Bool {
        if let se = error as? SyncError {
            return se.code == .errRelayUnreachable
                || se.code == .errPipePeerTimeout
                || se.code == .errStreamTruncated
        }
        return (error as NSError).domain == NSURLErrorDomain
    }

    private func sendToPeerWithRetry(
        targetDeviceId: String,
        parcel: ParcelInput
    ) async throws {
        guard let bridge else { throw VaultError.locked }
        var lastErr: Error?
        for attempt in 0...1 {
            do {
                let client = try await bridge.resolveClientInternal()
                _ = try await client.sendToPeer(
                    targetDeviceId: targetDeviceId,
                    parcel: parcel,
                    options: SendOptions(deliveryMode: DeliveryMode.spool)
                )
                return
            } catch {
                lastErr = error
                if let se = error as? SyncError, se.code == .errUnauthorizedToken {
                    try? await bridge.removeDevice(deviceId: targetDeviceId, notifyPeer: false)
                    throw error
                }
                if attempt == 0 && isTransientError(error) {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    continue
                }
                throw error
            }
        }
        if let lastErr { throw lastErr }
    }

    private func sendSpaceFrame(
        targetDeviceId: String,
        payload: [String: SyncToolSDK.JSONValue]
    ) async -> Bool {
        let parcel = ParcelInput(
            appId: NoteParcelCodec.appId,
            schema: NoteParcelCodec.spaceSchema,
            inlinePayload: payload,
            blobs: []
        )
        do {
            try await sendToPeerWithRetry(targetDeviceId: targetDeviceId, parcel: parcel)
            return true
        } catch {
            return false
        }
    }

    internal func isActivePairedDevice(_ deviceId: String) async -> Bool {
        let clean = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty,
              let card = try? await keyStore.getDevice(clean) else { return false }
        return !card.revoked
    }

    internal func sendDeviceUnpairBestEffort(targetDeviceId: String) async -> Bool {
        let clean = targetDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, await isActivePairedDevice(clean), let bridge else { return false }
        do {
            let client = try await bridge.resolveClientInternal()
            let identity = try await client.getIdentity()
            let parcel = NoteParcelCodec.encodeDeviceUnpairParcel(deviceId: identity.deviceId)
            _ = try await client.sendToPeer(
                targetDeviceId: clean,
                parcel: parcel,
                options: SendOptions(deliveryMode: DeliveryMode.spool)
            )
            return true
        } catch {
            return false
        }
    }

    internal func removePeerFromAllSpaces(_ peerId: String) async {
        let clean = peerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return }
        let myId = await localDeviceId()
        let snap = try? await keyStore.getSpacesSnapshot()
        var evictedSids: [String] = []
        var prunedMemberSids: [String] = []
        if let snap {
            for (sid, sp) in snap.spaces {
                let owner = sp.ownerDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !owner.isEmpty && owner == clean && (myId.isEmpty || owner != myId) {
                    try? await keyStore.deleteSharedSpace(sid)
                    evictedSids.append(sid)
                } else if sp.members.keys.contains(where: { $0.lowercased() == clean }) {
                    prunedMemberSids.append(sid)
                }
            }
        }
        try? await keyStore.removePeerFromSpaces(clean)
        for sid in evictedSids {
            await cleanupSpaceNotesOnLeave(spaceId: sid)
        }
        for sid in prunedMemberSids {
            await cleanupSpaceNotesOnLeave(spaceId: sid, onlyOwnerId: clean)
        }
        if let firstSid = evictedSids.first ?? prunedMemberSids.first {
            postChange(kind: "member_left", spaceId: firstSid)
        }
    }

    private func sweepOrphanSpaces(myId: String, activeById: [String: DeviceCard]) async {
        guard let snap = try? await keyStore.getSpacesSnapshot() else { return }
        for (sid, var sp) in snap.spaces {
            let owner = sp.ownerDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !owner.isEmpty && !myId.isEmpty && owner != myId && activeById[owner] == nil {
                try? await keyStore.deleteSharedSpace(sid)
                await cleanupSpaceNotesOnLeave(spaceId: sid)
                continue
            }
            let staleMembers = sp.members.keys.filter { activeById[$0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] == nil }
            if !staleMembers.isEmpty {
                for pid in staleMembers {
                    sp.members.removeValue(forKey: pid)
                }
                try? await keyStore.putSharedSpace(sp)
                for pid in staleMembers {
                    await cleanupSpaceNotesOnLeave(spaceId: sid, onlyOwnerId: pid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                }
            }
        }
        for (sid, inv) in snap.invites {
            let fromId = inv.fromDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !fromId.isEmpty && activeById[fromId] == nil {
                _ = try? await keyStore.removeIncomingSpaceInvite(sid)
            }
        }
    }

    public func localDeviceId() async -> String {
        guard vault.isUnlocked else { return "" }
        if let cfg = try? await keyStore.getRelayConfig(), !cfg.deviceId.isEmpty {
            return cfg.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        if let seed = try? await keyStore.loadOrCreateMasterSeed(),
           let dk = try? DeviceKeys.fromMasterSeed(seed) {
            return dk.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return ""
    }

    // MARK: - Public Space Management API

    public func listSpaces() async -> SpacesSnapshot {
        guard vault.isUnlocked else {
            return SpacesSnapshot()
        }
        let myId = await localDeviceId()
        let devices = (try? await keyStore.listDevices()) ?? []
        let activeById = Dictionary(uniqueKeysWithValues: devices.map { ($0.deviceId.lowercased(), $0) })
        await sweepOrphanSpaces(myId: myId, activeById: activeById)
        guard let snap = try? await keyStore.getSpacesSnapshot() else {
            return SpacesSnapshot(localDeviceId: myId)
        }

        var enrichedSpaces: [SharedSpaceRecord] = []
        for var sp in snap.spaces.values {
            let hex = Self.normalizeColorHex(sp.color)
            _ = try? vault.ensureSpaceNotebook(spaceId: sp.id, name: sp.name, color: hex)
            var cleanMembers: [String: SharedSpaceMember] = [:]
            for (pid, var m) in sp.members {
                let cleanPid = pid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let card = activeById[cleanPid] else { continue }
                m.deviceId = cleanPid
                if !card.label.isEmpty { m.label = card.label }
                if !card.platform.isEmpty { m.platform = card.platform }
                cleanMembers[cleanPid] = m
            }
            sp.color = hex
            sp.members = cleanMembers
            enrichedSpaces.append(sp)
        }
        enrichedSpaces.sort { $0.createdAt > $1.createdAt }

        var enrichedInvites: [IncomingSpaceInvite] = []
        for var inv in snap.invites.values {
            let fromId = inv.fromDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let card = activeById[fromId] else { continue }
            inv.color = Self.normalizeColorHex(inv.color)
            inv.fromDeviceId = fromId
            if !card.label.isEmpty { inv.fromLabel = card.label }
            if !card.platform.isEmpty { inv.fromPlatform = card.platform }
            enrichedInvites.append(inv)
        }
        enrichedInvites.sort { $0.receivedAt > $1.receivedAt }

        return SpacesSnapshot(spaces: enrichedSpaces, invites: enrichedInvites, localDeviceId: myId)
    }

    @discardableResult
    public func createSpace(
        name: String,
        color: String = "#4B8B78",
        deviceIds: [String] = []
    ) async throws -> SharedSpaceRecord {
        guard vault.isUnlocked else { throw VaultError.locked }
        let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        guard !cleanName.isEmpty else {
            throw SyncUserError(code: "ERR_BAD_REQUEST", message: "请输入空间名称")
        }
        let sid = Self.newSpaceId()
        let hexColor = Self.normalizeColorHex(color)
        let now = Int64(Date().timeIntervalSince1970)
        let ownerId = await localDeviceId()
        let rec = SharedSpaceRecord(
            id: sid,
            name: cleanName,
            color: hexColor,
            ownerDeviceId: ownerId,
            createdAt: now,
            members: [:],
            tombstones: [:]
        )
        _ = try vault.ensureSpaceNotebook(spaceId: sid, name: cleanName, color: hexColor)
        try await keyStore.putSharedSpace(rec)
        if !deviceIds.isEmpty {
            _ = try? await inviteToSpace(spaceId: sid, deviceIds: deviceIds)
        }
        let latest = (try? await keyStore.getSharedSpace(sid)) ?? rec
        postChange(kind: "space_updated", spaceId: sid)
        return latest
    }

    @discardableResult
    public func inviteToSpace(spaceId: String, deviceIds: [String]) async throws -> Int {
        guard vault.isUnlocked else { throw VaultError.locked }
        let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard var rec = try await keyStore.getSharedSpace(sid) else {
            throw SyncUserError(code: "ERR_NOT_FOUND", message: "找不到该共享空间")
        }
        let myId = await localDeviceId()
        let owner = rec.ownerDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !owner.isEmpty && !myId.isEmpty && owner != myId {
            throw SyncUserError(code: "ERR_FORBIDDEN", message: "仅空间创建方可邀请设备")
        }
        let now = Int64(Date().timeIntervalSince1970)
        var invited = 0
        var seen = Set<String>()
        for rawDid in deviceIds {
            let did = rawDid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !did.isEmpty, seen.insert(did).inserted else { continue }
            guard await isActivePairedDevice(did) else { continue }
            if rec.members[did]?.status == "active" { continue }
            let ok = await sendSpaceFrame(
                targetDeviceId: did,
                payload: [
                    "op": .string("space_invite"),
                    "spaceId": .string(sid),
                    "ownerDeviceId": .string(myId.isEmpty ? owner : myId),
                    "name": .string(rec.name),
                    "color": .string(Self.normalizeColorHex(rec.color)),
                    "sentAt": .int(now),
                ]
            )
            if ok {
                let card = try? await keyStore.getDevice(did)
                rec.members[did] = SharedSpaceMember(
                    deviceId: did,
                    label: (card?.label.isEmpty == false) ? card!.label : "已配对设备",
                    platform: card?.platform ?? "",
                    status: "pending",
                    updatedAt: now
                )
                invited += 1
            }
        }
        try await keyStore.putSharedSpace(rec)
        postChange(kind: "space_updated", spaceId: sid)
        return invited
    }

    @discardableResult
    public func respondSpaceInvite(spaceId: String, accept: Bool) async throws -> Bool {
        guard vault.isUnlocked else { throw VaultError.locked }
        let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let inv = try await keyStore.removeIncomingSpaceInvite(sid) else {
            throw SyncUserError(code: "ERR_NOT_FOUND", message: "邀请已失效")
        }
        let fromId = inv.fromDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard await isActivePairedDevice(fromId) else {
            throw SyncUserError(code: "ERR_DEVICE_UNTRUSTED", message: "对方设备未配对或已移除")
        }
        let now = Int64(Date().timeIntervalSince1970)
        if !accept {
            _ = await sendSpaceFrame(
                targetDeviceId: fromId,
                payload: [
                    "op": .string("space_decline"),
                    "spaceId": .string(sid),
                    "sentAt": .int(now),
                ]
            )
            postChange(kind: "space_updated", spaceId: sid)
            return false
        }

        let ok = await sendSpaceFrame(
            targetDeviceId: fromId,
            payload: [
                "op": .string("space_accept"),
                "spaceId": .string(sid),
                "sentAt": .int(now),
            ]
        )
        if !ok {
            try? await keyStore.putIncomingSpaceInvite(inv)
            throw SyncUserError(code: "ERR_SYNC", message: "同意加入失败，请稍后重试")
        }

        let hexColor = Self.normalizeColorHex(inv.color)
        let card = try? await keyStore.getDevice(fromId)
        var rec = (try? await keyStore.getSharedSpace(sid)) ?? SharedSpaceRecord(
            id: sid,
            name: inv.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "共享空间" : String(inv.name.prefix(48)),
            color: hexColor,
            ownerDeviceId: fromId,
            createdAt: now
        )
        rec.members[fromId] = SharedSpaceMember(
            deviceId: fromId,
            label: (card?.label.isEmpty == false) ? card!.label : inv.fromLabel,
            platform: (card?.platform.isEmpty == false) ? card!.platform : inv.fromPlatform,
            status: "active",
            updatedAt: now
        )
        _ = try vault.ensureSpaceNotebook(spaceId: sid, name: rec.name, color: hexColor)
        try await keyStore.putSharedSpace(rec)
        postChange(kind: "space_joined", spaceId: sid)
        _ = await reconcileSpaces(spaceId: sid)
        return true
    }

    public func leaveSpace(spaceId: String, targetDeviceId: String = "") async throws {
        guard vault.isUnlocked else { throw VaultError.locked }
        let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard var rec = try await keyStore.getSharedSpace(sid) else { return }
        let now = Int64(Date().timeIntervalSince1970)
        let target = targetDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let myId = await localDeviceId()
        let owner = rec.ownerDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isOwner = owner.isEmpty || myId.isEmpty || owner == myId

        if !target.isEmpty {
            guard isOwner else {
                throw SyncUserError(code: "ERR_FORBIDDEN", message: "仅空间创建方可移除成员")
            }
            rec.members.removeValue(forKey: target)
            try await keyStore.putSharedSpace(rec)
            await cleanupSpaceNotesOnLeave(spaceId: sid, onlyOwnerId: target)
            if await isActivePairedDevice(target) {
                _ = await sendSpaceFrame(
                    targetDeviceId: target,
                    payload: [
                        "op": .string("space_leave"),
                        "spaceId": .string(sid),
                        "removed": .bool(true),
                        "sentAt": .int(now),
                    ]
                )
            }
            postChange(kind: "space_updated", spaceId: sid)
            return
        }

        let notifyTargets: [String] = isOwner
            ? Array(rec.members.keys)
            : (owner.isEmpty ? Array(rec.members.keys) : [owner])
        var sentSet = Set<String>()
        for pid in notifyTargets {
            let cleanPid = pid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleanPid.isEmpty, sentSet.insert(cleanPid).inserted else { continue }
            if await isActivePairedDevice(cleanPid) {
                _ = await sendSpaceFrame(
                    targetDeviceId: cleanPid,
                    payload: [
                        "op": .string("space_leave"),
                        "spaceId": .string(sid),
                        "removed": .bool(isOwner),
                        "dissolved": .bool(isOwner),
                        "sentAt": .int(now),
                    ]
                )
            }
        }
        try await keyStore.deleteSharedSpace(sid)
        await cleanupSpaceNotesOnLeave(spaceId: sid)
        postChange(kind: "space_left", spaceId: sid)
    }

    private func cleanupSpaceNotesOnLeave(spaceId: String, onlyOwnerId: String = "") async {
        guard vault.isUnlocked else { return }
        let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let myId = await localDeviceId()
        let targetOwner = onlyOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let entries = vault.listSpaceManifestEntries(spaceId: sid, limit: Self.maxManifestEntries)

        for entry in entries {
            let owner = entry.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !targetOwner.isEmpty {
                if owner == targetOwner {
                    try? vault.deleteNote(noteId: entry.id, permanent: true)
                }
                continue
            }
            let isMine = owner.isEmpty || (!myId.isEmpty && owner == myId)
            let srcId = entry.spaceSourceNoteId.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasLiveLocalSource = !srcId.isEmpty && ((try? vault.getNote(noteId: srcId))?.trashed == false)
            if isMine && !hasLiveLocalSource {
                if var n = try? vault.getNote(noteId: entry.id) {
                    n.notebookId = nil
                    n.spaceOwnerId = ""
                    n.spaceSourceNoteId = ""
                    _ = try? vault.saveNote(n, skipAutoHistory: true)
                }
            } else {
                try? vault.deleteNote(noteId: entry.id, permanent: true)
            }
        }
        if targetOwner.isEmpty {
            try? vault.removeSpaceNotebook(spaceId: sid)
        }
    }

    // MARK: - Owner-Published Copy, Unshare & Copy-to-Local

    public func shareNoteToSpace(noteId: String, spaceId: String) async throws -> ShareToSpaceResult {
        guard vault.isUnlocked else { throw VaultError.locked }
        let nid = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !nid.isEmpty, Self.isValidSpaceId(sid) else {
            throw SyncUserError(code: "ERR_BAD_REQUEST", message: "无效的共享空间")
        }
        guard var rec = try await keyStore.getSharedSpace(sid) else {
            throw SyncUserError(code: "ERR_NOT_FOUND", message: "找不到该共享空间")
        }
        let src = try vault.getNote(noteId: nid)
        if src.trashed {
            throw SyncUserError(code: "ERR_INVALID_STATE", message: "废纸篓笔记不可共享")
        }
        if src.noteLock?.enabled == true || vault.isNoteLockedEffective(nid) {
            throw SyncUserError(code: "ERR_LOCKED", message: "隐私锁笔记不可移入共享空间")
        }
        if Self.isValidSpaceId(src.notebookId) {
            throw SyncUserError(code: "ERR_INVALID_STATE", message: "该笔记已在共享空间中")
        }

        let myId = await localDeviceId()
        _ = try vault.ensureSpaceNotebook(spaceId: sid, name: rec.name, color: Self.normalizeColorHex(rec.color))
        let existingEntries = vault.listSpaceManifestEntries(spaceId: sid, limit: Self.maxManifestEntries)
        let existingCopy = existingEntries.first {
            $0.spaceSourceNoteId == nid
                && ($0.spaceOwnerId.isEmpty || myId.isEmpty || $0.spaceOwnerId.lowercased() == myId)
        }
        let srcOcr = (try? vault.getNoteOcrText(noteId: nid)) ?? src.syncMeta.ocrText
        let spaceNoteId: String
        let updatedExisting: Bool

        if let copyEntry = existingCopy {
            var prev = try vault.getNote(noteId: copyEntry.id)
            prev.title = src.title
            prev.tags = src.tags
            prev.content = src.content
            prev.notebookId = sid
            prev.trashed = false
            prev.trashedAt = nil
            prev.pinned = false
            prev.favorite = false
            prev.spaceOwnerId = myId
            prev.spaceSourceNoteId = nid
            _ = try vault.saveNote(prev, skipAutoHistory: true)
            if !srcOcr.isEmpty {
                _ = try? vault.updateNoteOcrText(noteId: copyEntry.id, ocrText: srcOcr, append: false)
            }
            spaceNoteId = copyEntry.id
            updatedExisting = true
        } else {
            let created = try vault.createPreparedNote(
                Note(
                    id: UUID().uuidString.lowercased(),
                    type: src.type,
                    title: src.title,
                    notebookId: sid,
                    tags: src.tags,
                    content: src.content,
                    spaceOwnerId: myId,
                    spaceSourceNoteId: nid
                ),
                prevOcrText: srcOcr
            )
            spaceNoteId = created.id
            updatedExisting = false
        }

        let pruned = Self.pruneTombstones(rec.tombstones)
        if pruned[spaceNoteId] != nil {
            rec.tombstones = pruned
            rec.tombstones.removeValue(forKey: spaceNoteId)
            try await keyStore.putSharedSpace(rec)
        }
        let pushed = await pushSpaceNote(noteId: spaceNoteId)
        postChange(kind: "space_updated", spaceId: sid)
        return ShareToSpaceResult(spaceId: sid, noteId: spaceNoteId, updated: updatedExisting, pushedCount: pushed)
    }

    @discardableResult
    public func syncLinkedSpaceCopies(savedNoteId: String) async -> Int {
        guard vault.isUnlocked else { return 0 }
        let nid = savedNoteId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nid.isEmpty, let saved = try? vault.getNote(noteId: nid) else { return 0 }
        if saved.trashed || saved.noteLock?.enabled == true {
            return 0
        }
        let myId = await localDeviceId()
        let savedHash = saved.syncMeta.contentHash
        let savedOcr = (try? vault.getNoteOcrText(noteId: nid)) ?? ""
        let savedSid = (saved.notebookId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if Self.isValidSpaceId(savedSid) {
            let owner = saved.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let srcId = saved.spaceSourceNoteId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !srcId.isEmpty else { return 0 }
            if !owner.isEmpty && !myId.isEmpty && owner != myId { return 0 }
            if var srcNote = try? vault.getNote(noteId: srcId),
               !srcNote.trashed,
               srcNote.noteLock?.enabled != true,
               srcNote.syncMeta.contentHash != savedHash {
                srcNote.title = saved.title
                srcNote.tags = saved.tags
                srcNote.content = saved.content
                _ = try? vault.saveNote(srcNote, skipAutoHistory: true)
                if !savedOcr.isEmpty {
                    _ = try? vault.updateNoteOcrText(noteId: srcId, ocrText: savedOcr, append: false)
                }
            }
            return 0
        }

        guard let snap = try? await keyStore.getSpacesSnapshot() else { return 0 }
        var pushedTotal = 0
        for sp in snap.spaces.values {
            let entries = vault.listSpaceManifestEntries(spaceId: sp.id, limit: Self.maxManifestEntries)
            for entry in entries where entry.spaceSourceNoteId == nid {
                let owner = entry.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !owner.isEmpty && !myId.isEmpty && owner != myId { continue }
                guard var copyNote = try? vault.getNote(noteId: entry.id),
                      !copyNote.trashed,
                      copyNote.syncMeta.contentHash != savedHash else { continue }
                copyNote.title = saved.title
                copyNote.tags = saved.tags
                copyNote.content = saved.content
                _ = try? vault.saveNote(copyNote, skipAutoHistory: true)
                if !savedOcr.isEmpty {
                    _ = try? vault.updateNoteOcrText(noteId: entry.id, ocrText: savedOcr, append: false)
                }
                pushedTotal += await pushSpaceNote(noteId: entry.id)
            }
        }
        return pushedTotal
    }

    @discardableResult
    public func unshareSpaceNote(noteId: String) async throws -> Int {
        guard vault.isUnlocked else { throw VaultError.locked }
        let nid = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let note = try? vault.getNote(noteId: nid) else { return 0 }
        let sid = (note.notebookId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidSpaceId(sid) else {
            throw SyncUserError(code: "ERR_INVALID_STATE", message: "该笔记不在共享空间中")
        }
        let myId = await localDeviceId()
        let owner = note.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !owner.isEmpty && !myId.isEmpty && owner != myId {
            throw SyncUserError(code: "ERR_FORBIDDEN", message: "仅共享发布方可取消共享")
        }

        let now = Int64(Date().timeIntervalSince1970)
        var rec = try? await keyStore.getSharedSpace(sid)
        if var r = rec {
            var tombs = Self.pruneTombstones(r.tombstones, nowSec: now)
            tombs[nid] = now
            r.tombstones = tombs
            try await keyStore.putSharedSpace(r)
            rec = r
        }
        try vault.deleteNote(noteId: nid, permanent: true)

        var notified = 0
        if let r = rec {
            let payload: [String: SyncToolSDK.JSONValue] = [
                "op": .string("space_unshare"),
                "spaceId": .string(sid),
                "noteId": .string(nid),
                "ownerDeviceId": .string(myId.isEmpty ? owner : myId),
                "unsharedAt": .int(now),
            ]
            for (pid, m) in r.members where m.status == "active" {
                let cleanPid = pid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if await isActivePairedDevice(cleanPid) {
                    if await sendSpaceFrame(targetDeviceId: cleanPid, payload: payload) {
                        notified += 1
                    }
                }
            }
        }
        postChange(kind: "note_unshared", spaceId: sid)
        return notified
    }

    public func copySpaceNoteToLocal(noteId: String, targetNotebookId: String? = nil) async throws -> Note {
        guard vault.isUnlocked else { throw VaultError.locked }
        let nid = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        let src = try vault.getNote(noteId: nid)
        let rawTarget = targetNotebookId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTarget = (rawTarget != nil && !rawTarget!.isEmpty && !VaultManager.isSpaceId(rawTarget)) ? rawTarget : nil
        let srcOcr = (try? vault.getNoteOcrText(noteId: nid)) ?? src.syncMeta.ocrText
        return try vault.createPreparedNote(
            Note(
                id: UUID().uuidString.lowercased(),
                type: src.type,
                title: src.title,
                notebookId: cleanTarget,
                tags: src.tags,
                content: src.content
            ),
            prevOcrText: srcOcr
        )
    }

    // MARK: - Push & Reconcile

    @discardableResult
    public func pushSpaceNote(noteId: String, targetPeerIds: Set<String>? = nil) async -> Int {
        guard vault.isUnlocked,
              let note = try? vault.getNote(noteId: noteId) else { return 0 }
        let sid = (note.notebookId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidSpaceId(sid), !note.trashed, note.noteLock?.enabled != true else { return 0 }

        let myId = await localDeviceId()
        let noteOwner = note.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !noteOwner.isEmpty && !myId.isEmpty && noteOwner != myId { return 0 }

        guard let rec = try? await keyStore.getSharedSpace(sid) else { return 0 }
        var activePeers: [String] = []
        for m in rec.members.values where m.status == "active" {
            let pid = m.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if await isActivePairedDevice(pid), (targetPeerIds == nil || targetPeerIds!.contains(pid)) {
                activePeers.append(pid)
            }
        }
        guard !activePeers.isEmpty else { return 0 }

        let ocrText = (try? vault.getNoteOcrText(noteId: noteId)) ?? note.syncMeta.ocrText
        var pushed = 0
        for pid in activePeers {
            let knownAssets = (try? await keyStore.getPeerKnownAssets(deviceId: pid)) ?? []
            guard let (baseParcel, inlineMeta) = try? NoteParcelCodec.encodeParcel(
                note: note,
                ocrText: ocrText,
                originDeviceId: myId,
                vault: vault,
                targetPeerId: pid,
                knownAssetIds: knownAssets
            ) else { continue }

            var spaceInline = baseParcel.inlinePayload ?? [:]
            spaceInline["op"] = .string("space_note")
            spaceInline["spaceId"] = .string(sid)
            spaceInline["ownerDeviceId"] = .string(myId.isEmpty ? noteOwner : myId)
            let spaceParcel = ParcelInput(
                appId: baseParcel.appId,
                schema: NoteParcelCodec.spaceSchema,
                inlinePayload: spaceInline,
                blobs: baseParcel.blobs
            )
            do {
                try await sendToPeerWithRetry(targetDeviceId: pid, parcel: spaceParcel)
                pushed += 1
                try? await keyStore.recordDeviceTransfer(deviceId: pid, at: Int64(Date().timeIntervalSince1970))
                if !inlineMeta.allAssetIds.isEmpty {
                    try? await keyStore.recordPeerKnownAssets(deviceId: pid, assetIds: inlineMeta.allAssetIds)
                }
                let card = try? await keyStore.getDevice(pid)
                _ = try? vault.recordNoteSynced(
                    noteId: noteId,
                    peerId: pid,
                    peerLabel: (card?.label.isEmpty == false) ? card!.label : "已配对设备",
                    peerPlatform: card?.platform ?? "",
                    syncedHash: inlineMeta.localContentHash.isEmpty ? inlineMeta.contentHash : inlineMeta.localContentHash,
                    peerLastHash: inlineMeta.contentHash,
                    syncedRev: inlineMeta.rev,
                    localDeviceId: myId,
                    syncedAssetIds: inlineMeta.allAssetIds
                )
            } catch {
                DiagLogger.shared.record(domain: "sync", code: "ERR_SPACE_PUSH", stage: "space_push", ok: false, detail: "space=\(sid.prefix(12))")
            }
        }
        return pushed
    }

    @discardableResult
    public func reconcileSpaces(
        spaceId: String? = nil,
        targetPeerIds: Set<String>? = nil,
        reply: Bool = false
    ) async -> Int {
        guard vault.isUnlocked,
              let snap = try? await keyStore.getSpacesSnapshot() else { return 0 }
        let sids: [String]
        if let rawSid = spaceId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawSid.isEmpty {
            sids = [rawSid]
        } else {
            sids = Array(snap.spaces.keys)
        }
        guard !sids.isEmpty else { return 0 }

        var sent = 0
        let now = Int64(Date().timeIntervalSince1970)
        let myId = await localDeviceId()

        for sid in sids {
            guard let rec = snap.spaces[sid] else { continue }
            var peers: [String] = []
            for m in rec.members.values where m.status == "active" {
                let pid = m.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if await isActivePairedDevice(pid), (targetPeerIds == nil || targetPeerIds!.contains(pid)) {
                    peers.append(pid)
                }
            }
            guard !peers.isEmpty else { continue }

            let entries = vault.listSpaceManifestEntries(spaceId: sid, limit: Self.maxManifestEntries)
            let tombs = Self.pruneTombstones(rec.tombstones, nowSec: now)
            var tombsJson: [String: SyncToolSDK.JSONValue] = [:]
            for (tid, tts) in tombs { tombsJson[tid] = .int(tts) }
            let entriesJson: [SyncToolSDK.JSONValue] = entries.map { e in
                .object([
                    "id": .string(e.id),
                    "contentHash": .string(e.contentHash),
                    "updatedAt": .string(e.updatedAt),
                    "ownerDeviceId": .string(e.spaceOwnerId.isEmpty ? myId : e.spaceOwnerId),
                ])
            }
            let payload: [String: SyncToolSDK.JSONValue] = [
                "op": .string("space_manifest"),
                "spaceId": .string(sid),
                "reply": .bool(reply),
                "sentAt": .int(now),
                "tombstones": .object(tombsJson),
                "entries": .array(entriesJson),
            ]
            for pid in peers {
                if await sendSpaceFrame(targetDeviceId: pid, payload: payload) {
                    sent += 1
                }
            }
        }
        return sent
    }

    // MARK: - Inbox Control & Space Frame Processing

    private func beginProcessing(_ itemId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return processingItemIds.insert(itemId).inserted
    }

    private func endProcessing(_ itemId: String) {
        lock.lock()
        defer { lock.unlock() }
        processingItemIds.remove(itemId)
    }

    internal func processInboxPreviews(
        client: SyncClient,
        previews: [InboxPreview]
    ) async -> [InboxPreview] {
        var userPreviews: [InboxPreview] = []
        for preview in previews {
            let manifest = preview.manifest
            let schema = manifest.schema.trimmingCharacters(in: .whitespacesAndNewlines)
            let senderId = manifest.sender.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let inline = manifest.inlinePayload

            // 1. Profile control frames (`device_unpair`, `device_rename`)
            if NoteParcelCodec.isProfileControlSchema(schema) {
                let op = (inline?["op"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if op == "device_unpair" {
                    let claimedId = (inline?["deviceId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    await burnPreviewBestEffort(client: client, preview: preview)
                    if !senderId.isEmpty && (claimedId.isEmpty || claimedId == senderId) {
                        try? await bridge?.removeDevice(deviceId: senderId, notifyPeer: false)
                    }
                    continue
                }
                _ = await bridge?.applyAuthenticatedManifestMeta(
                    manifest: manifest,
                    client: client,
                    silentBurnItemId: preview.itemId
                )
                continue
            }

            // 2. Shared Space frames (`runnote.space.v1`)
            if NoteParcelCodec.isSpaceControlSchema(schema) {
                guard vault.isUnlocked else { continue }
                guard beginProcessing(preview.itemId) else { continue }
                defer { endProcessing(preview.itemId) }
                let op = (inline?["op"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if manifest.blobs.isEmpty {
                    if !senderId.isEmpty, await isActivePairedDevice(senderId) {
                        await handleZeroBlobSpaceOp(
                            op: op,
                            senderId: senderId,
                            senderLabel: manifest.sender.label,
                            senderPlatform: manifest.sender.platform ?? "",
                            inline: inline
                        )
                    }
                    await burnPreviewBestEffort(client: client, preview: preview)
                } else {
                    if let rec = try? await client.fetchParcel(
                        itemId: preview.itemId,
                        appId: NoteParcelCodec.appId,
                        autoAck: true
                    ) {
                        defer { rec.cleanupTempFiles() }
                        if !senderId.isEmpty, op == "space_note", await isActivePairedDevice(senderId) {
                            await handleIncomingSpaceNote(senderId: senderId, parcel: rec, inline: inline)
                        }
                    }
                }
                continue
            }

            // 3. Silently burn legacy peer-pull frames so they never pollute inbox
            if NoteParcelCodec.isLegacyPullSchema(schema)
                || !(inline?["pullReqId"]?.stringValue ?? "").isEmpty {
                await burnPreviewBestEffort(client: client, preview: preview)
                continue
            }

            // 4. Regular user inbox note
            _ = await bridge?.applyAuthenticatedManifestMeta(
                manifest: manifest,
                client: nil,
                silentBurnItemId: nil
            )
            userPreviews.append(preview)
        }
        return userPreviews
    }

    internal func handleZeroBlobSpaceOp(
        op: String,
        senderId: String,
        senderLabel: String,
        senderPlatform: String,
        inline: [String: SyncToolSDK.JSONValue]?
    ) async {
        let sid = (inline?["spaceId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidSpaceId(sid) else { return }
        let now = Int64(Date().timeIntervalSince1970)
        let effLabel = senderLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "已配对设备" : senderLabel

        switch op {
        case "space_invite":
            let myId = await localDeviceId()
            let rawClaimed = (inline?["ownerDeviceId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let claimedOwner = rawClaimed.isEmpty ? senderId : rawClaimed
            guard claimedOwner == senderId, (myId.isEmpty || claimedOwner != myId) else { return }
            let rawName = (inline?["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = rawName.isEmpty ? "共享空间" : String(rawName.prefix(48))
            let color = Self.normalizeColorHex(inline?["color"]?.stringValue)
            if var existing = try? await keyStore.getSharedSpace(sid) {
                guard existing.ownerDeviceId.lowercased() == senderId else { return }
                existing.members[senderId] = SharedSpaceMember(
                    deviceId: senderId,
                    label: effLabel,
                    platform: senderPlatform,
                    status: "active",
                    updatedAt: now
                )
                try? await keyStore.putSharedSpace(existing)
                _ = await sendSpaceFrame(
                    targetDeviceId: senderId,
                    payload: ["op": .string("space_accept"), "spaceId": .string(sid), "sentAt": .int(now)]
                )
                postChange(kind: "member_joined", spaceId: sid)
            } else {
                try? await keyStore.putIncomingSpaceInvite(
                    IncomingSpaceInvite(
                        spaceId: sid,
                        name: name,
                        color: color,
                        fromDeviceId: senderId,
                        fromLabel: effLabel,
                        fromPlatform: senderPlatform,
                        receivedAt: now
                    )
                )
                postChange(kind: "invite", spaceId: sid)
            }

        case "space_accept":
            guard var existing = try? await keyStore.getSharedSpace(sid) else { return }
            existing.members[senderId] = SharedSpaceMember(
                deviceId: senderId,
                label: effLabel,
                platform: senderPlatform,
                status: "active",
                updatedAt: now
            )
            try? await keyStore.putSharedSpace(existing)
            postChange(kind: "member_joined", spaceId: sid)
            if vault.isUnlocked {
                let myId = await localDeviceId()
                for e in vault.listSpaceManifestEntries(spaceId: sid, limit: Self.maxManifestEntries) {
                    let own = e.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if own.isEmpty || myId.isEmpty || own == myId {
                        _ = await pushSpaceNote(noteId: e.id, targetPeerIds: [senderId])
                    }
                }
                _ = await reconcileSpaces(spaceId: sid, targetPeerIds: [senderId], reply: true)
            }

        case "space_decline":
            guard var existing = try? await keyStore.getSharedSpace(sid),
                  existing.members[senderId] != nil else { return }
            existing.members.removeValue(forKey: senderId)
            try? await keyStore.putSharedSpace(existing)
            postChange(kind: "space_updated", spaceId: sid)

        case "space_leave":
            try? await keyStore.removeIncomingSpaceInviteIfFrom(spaceId: sid, fromDeviceId: senderId)
            guard var existing = try? await keyStore.getSharedSpace(sid) else { return }
            let isRemovedOrDissolved = (inline?["removed"]?.boolValue == true) || (inline?["dissolved"]?.boolValue == true)
            let removedByOwner = isRemovedOrDissolved
                && existing.ownerDeviceId.lowercased() == senderId
            if removedByOwner {
                try? await keyStore.deleteSharedSpace(sid)
                await cleanupSpaceNotesOnLeave(spaceId: sid)
            } else if existing.members[senderId] != nil {
                existing.members.removeValue(forKey: senderId)
                try? await keyStore.putSharedSpace(existing)
                await cleanupSpaceNotesOnLeave(spaceId: sid, onlyOwnerId: senderId)
            }
            postChange(kind: "member_left", spaceId: sid)

        case "space_unshare":
            guard vault.isUnlocked,
                  var existing = try? await keyStore.getSharedSpace(sid),
                  existing.members[senderId]?.status == "active" else { return }
            let nid = (inline?["noteId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !nid.isEmpty else { return }
            let rawClaimed = (inline?["ownerDeviceId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let claimedOwner = rawClaimed.isEmpty ? senderId : rawClaimed
            guard claimedOwner == senderId else { return }
            let unsharedAt = inline?["unsharedAt"]?.intValue ?? now
            var tombs = Self.pruneTombstones(existing.tombstones, nowSec: now)
            tombs[nid] = max(tombs[nid] ?? 0, unsharedAt)
            existing.tombstones = tombs
            try? await keyStore.putSharedSpace(existing)

            let entries = vault.listSpaceManifestEntries(spaceId: sid, limit: Self.maxManifestEntries)
            if let entry = entries.first(where: { $0.id == nid }) {
                let noteOwner = entry.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if noteOwner.isEmpty || noteOwner == senderId {
                    try? vault.deleteNote(noteId: nid, permanent: true)
                    postChange(kind: "note_unshared", spaceId: sid)
                }
            }

        case "space_manifest":
            guard vault.isUnlocked else { return }
            let maybeSpace = try? await keyStore.getSharedSpace(sid)
            guard var existing = maybeSpace, existing.members[senderId]?.status == "active" else {
                let myId = await localDeviceId()
                let isOwner = maybeSpace.map { $0.ownerDeviceId.isEmpty || $0.ownerDeviceId.lowercased() == myId } ?? false
                _ = await sendSpaceFrame(
                    targetDeviceId: senderId,
                    payload: [
                        "op": .string("space_leave"),
                        "spaceId": .string(sid),
                        "removed": .bool(isOwner),
                        "dissolved": .bool(maybeSpace == nil),
                        "sentAt": .int(now),
                    ]
                )
                return
            }
            var tombs = Self.pruneTombstones(existing.tombstones, nowSec: now)
            var tombDirty = false
            var deletedAny = false

            if let rawTombs = inline?["tombstones"]?.objectValue {
                let currentById = Dictionary(
                    uniqueKeysWithValues: vault.listSpaceManifestEntries(spaceId: sid, limit: Self.maxManifestEntries).map { ($0.id, $0) }
                )
                for (tid, val) in rawTombs {
                    guard let tts = val.intValue else { continue }
                    if tts > (tombs[tid] ?? 0) {
                        tombs[tid] = tts
                        tombDirty = true
                    }
                    if let locEntry = currentById[tid] {
                        let noteOwner = locEntry.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if noteOwner.isEmpty || noteOwner == senderId {
                            try? vault.deleteNote(noteId: tid, permanent: true)
                            deletedAny = true
                        }
                    }
                }
            }
            if tombDirty {
                existing.tombstones = Self.pruneTombstones(tombs, nowSec: now)
                try? await keyStore.putSharedSpace(existing)
            }
            if deletedAny {
                postChange(kind: "note_unshared", spaceId: sid)
            }

            let myId = await localDeviceId()
            guard let rawEntries = inline?["entries"]?.arrayValue else { return }
            var remoteById: [String: (hash: String, updatedAt: String, owner: String)] = [:]
            for el in rawEntries {
                guard let obj = el.objectValue else { continue }
                let id = (obj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty else { continue }
                let h = obj["contentHash"]?.stringValue ?? ""
                let u = obj["updatedAt"]?.stringValue ?? ""
                let rawOwn = (obj["ownerDeviceId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                remoteById[id] = (h, u, rawOwn.isEmpty ? senderId : rawOwn)
            }

            let localEntries = vault.listSpaceManifestEntries(spaceId: sid, limit: Self.maxManifestEntries)
            let localById = Dictionary(uniqueKeysWithValues: localEntries.map { ($0.id, $0) })

            for loc in localEntries {
                if tombs[loc.id] != nil { continue }
                let locOwner = loc.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !locOwner.isEmpty && !myId.isEmpty && locOwner != myId { continue }
                guard let rem = remoteById[loc.id] else {
                    _ = await pushSpaceNote(noteId: loc.id, targetPeerIds: [senderId])
                    continue
                }
                let sameHash = !loc.contentHash.isEmpty && loc.contentHash == rem.hash
                if !sameHash && loc.updatedAt > rem.updatedAt {
                    _ = await pushSpaceNote(noteId: loc.id, targetPeerIds: [senderId])
                }
            }

            var needReply = false
            for (remId, rem) in remoteById {
                if tombs[remId] != nil || rem.owner != senderId { continue }
                guard let loc = localById[remId] else {
                    needReply = true
                    break
                }
                let sameHash = !loc.contentHash.isEmpty && loc.contentHash == rem.hash
                if !sameHash && rem.updatedAt > loc.updatedAt {
                    needReply = true
                    break
                }
            }
            let isReply = inline?["reply"]?.boolValue == true
            if needReply && !isReply {
                _ = await reconcileSpaces(spaceId: sid, targetPeerIds: [senderId], reply: true)
            }

        default:
            break
        }
    }

    internal func handleIncomingSpaceNote(
        senderId: String,
        parcel: ReceivedParcel,
        inline: [String: SyncToolSDK.JSONValue]?
    ) async {
        let sid = (inline?["spaceId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidSpaceId(sid), vault.isUnlocked else { return }
        let maybeSpace = try? await keyStore.getSharedSpace(sid)
        guard let space = maybeSpace,
              space.members[senderId]?.status == "active" else {
            let myId = await localDeviceId()
            let isOwner = maybeSpace.map { $0.ownerDeviceId.isEmpty || $0.ownerDeviceId.lowercased() == myId } ?? false
            _ = await sendSpaceFrame(
                targetDeviceId: senderId,
                payload: [
                    "op": .string("space_leave"),
                    "spaceId": .string(sid),
                    "removed": .bool(isOwner),
                    "dissolved": .bool(maybeSpace == nil),
                    "sentAt": .int(Int64(Date().timeIntervalSince1970)),
                ]
            )
            return
        }
        let rawOwner = (inline?["ownerDeviceId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ownerId = rawOwner.isEmpty ? senderId : rawOwner
        guard ownerId == senderId else { return }

        let incomingNoteId = (inline?["noteId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tombs = Self.pruneTombstones(space.tombstones)
        if !incomingNoteId.isEmpty, let tombTs = tombs[incomingNoteId] {
            let updIso = inline?["updatedAt"]?.stringValue ?? ""
            let updSec = Int64(NoteCodec.parseIsoTimeInterval(updIso) ?? 0)
            if updSec <= tombTs { return }
        }

        _ = try? vault.ensureSpaceNotebook(spaceId: sid, name: space.name, color: Self.normalizeColorHex(space.color))
        _ = await bridge?.applyAuthenticatedManifestMeta(manifest: parcel.manifest, client: nil, silentBurnItemId: nil)
        if let merged = try? NoteParcelCodec.importReceivedParcel(
            parcel,
            into: vault,
            forceNotebookId: sid,
            forceTrashed: false,
            forceSpaceOwnerId: ownerId
        ) {
            try? await keyStore.recordDeviceTransfer(deviceId: senderId, at: Int64(Date().timeIntervalSince1970))
            let syncedAssets = merged.note.syncMeta.peers.first {
                $0.key.lowercased() == senderId
            }?.value.syncedAssetIds ?? []
            if !syncedAssets.isEmpty {
                try? await keyStore.recordPeerKnownAssets(deviceId: senderId, assetIds: syncedAssets)
            }
            postChange(kind: "note_synced", spaceId: sid)
        }
    }

    private func burnPreviewBestEffort(client: SyncClient, preview: InboxPreview) async {
        if preview.manifest.blobs.isEmpty {
            if (try? await client.ackItem(itemId: preview.itemId)) != nil {
                try? await keyStore.markSeenMsgId(
                    preview.manifest.msgId,
                    createdAt: preview.manifest.createdAt,
                    seenAt: Int64(Date().timeIntervalSince1970)
                )
            }
        } else {
            if let rec = try? await client.fetchParcel(
                itemId: preview.itemId,
                appId: NoteParcelCodec.appId,
                autoAck: true
            ) {
                rec.cleanupTempFiles()
            } else {
                try? await client.ackItem(itemId: preview.itemId)
            }
        }
    }
}
