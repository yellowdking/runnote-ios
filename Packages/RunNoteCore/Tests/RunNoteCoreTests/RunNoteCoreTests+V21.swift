import Foundation
import PDFKit
import XCTest
import SyncToolSDK
@testable import RunNoteCore
#if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif


extension RunNoteCoreTests {
    func testV210TrashPurgeDeviceRenameInactivePruneAndHistoryPreview() async throws {
        let vaultDir = try makeTempDir("v210-suite")
        let restoreDir = try makeTempDir("v210-restore")
        defer {
            try? FileManager.default.removeItem(at: vaultDir)
            try? FileManager.default.removeItem(at: restoreDir)
        }

        let vault = VaultManager(dataDir: vaultDir)
        _ = try vault.initVault(mode: "local")

        // 8a. Trash `trashedAt` lifecycle, content-hash invariance, `.rnbak` round-trip & 30-day purge + orphan asset GC
        let orphanAsset = try vault.saveAsset(rawBytes: Data("exclusive-trash-asset".utf8), mime: "image/png", transcodeIfNeeded: false)
        let sharedAsset = try vault.saveAsset(rawBytes: Data("shared-keep-asset".utf8), mime: "image/png", transcodeIfNeeded: false)

        let activeKeep = try vault.createNote(
            type: "text",
            title: "保留笔记",
            content: [
                "markdown": .string("![图](asset://\(sharedAsset.assetId))"),
                "html": .string(tb64("PHA+PGltZyBkYXRhLWFzc2V0LWlkPSI=") + sharedAsset.assetId + tb64("IiAvPjwvcD4=")),
                "embeds": .array([.object(["assetId": .string(sharedAsset.assetId), "mime": .string("image/png"), "name": .string("keep")])]),
            ]
        )

        let doomed = try vault.createNote(
            type: "text",
            title: "待清理笔记",
            tags: ["临时"],
            content: [
                "markdown": .string("![图](asset://\(orphanAsset.assetId))\n![共](asset://\(sharedAsset.assetId))"),
                "html": .string(tb64("PHA+PGltZyBkYXRhLWFzc2V0LWlkPSI=") + orphanAsset.assetId + tb64("IiAvPjxpbWcgZGF0YS1hc3NldC1pZD0i") + sharedAsset.assetId + tb64("IiAvPjwvcD4=")),
                "embeds": .array([]),
            ]
        )
        let hashBeforeTrash = NoteCodec.computeNoteContentHash(doomed)

        try vault.deleteNote(noteId: doomed.id, permanent: false)
        let trashedNote = try vault.getNote(noteId: doomed.id)
        XCTAssertTrue(trashedNote.trashed)
        XCTAssertNotNil(trashedNote.trashedAt)
        XCTAssertEqual(NoteCodec.computeNoteContentHash(trashedNote), hashBeforeTrash)

        let backupBlob = try vault.exportBackupData()
        let restoredVault = VaultManager(dataDir: restoreDir)
        _ = try restoredVault.restoreBackupData(backupBlob)
        let roundTrippedTrash = try restoredVault.getNote(noteId: doomed.id)
        XCTAssertEqual(roundTrippedTrash.trashedAt, trashedNote.trashedAt)

        // Restore clears `trashedAt`, then re-trash to test legacy missing-trashedAt backfill + 30d window
        let untrashedSummary = try vault.restoreNote(noteId: doomed.id)
        XCTAssertFalse(untrashedSummary.trashed)
        XCTAssertNil(untrashedSummary.trashedAt)
        XCTAssertNil(try vault.getNote(noteId: doomed.id).trashedAt)

        // Simulate a legacy v2.0 soft-deleted note with `trashed = true` and `trashedAt = nil` via JSON round-trip
        let legacyJson = try JSONValue.parseJSONString(
            tb64("eyJzY2hlbWFWZXJzaW9uIjoyLCJpZCI6ImxlZ2FjeS10cmFzaC0xIiwidHlwZSI6InRleHQiLCJ0aXRsZSI6IuaXp+eJiOWbnuaUtuermSIsInRhZ3MiOltdLCJwaW5uZWQiOmZhbHNlLCJmYXZvcml0ZSI6ZmFsc2UsInRyYXNoZWQiOnRydWUsImNyZWF0ZWRBdCI6IjIwMjYtMDEtMDFUMDA6MDA6MDBaIiwidXBkYXRlZEF0IjoiMjAyNi0wMS0wMlQwMDowMDowMFoiLCJzb3J0T3JkZXIiOjAsImNvbnRlbnQiOnsiaHRtbCI6IjxwPm9sZDwvcD4iLCJtYXJrZG93biI6Im9sZCIsImVtYmVkcyI6W119fQ==")
        )
        let legacyDecoded = try Note.fromJSONValue(legacyJson)
        XCTAssertTrue(legacyDecoded.trashed)
        XCTAssertNil(legacyDecoded.trashedAt)

        try vault.deleteNote(noteId: doomed.id, permanent: false)
        let t0Epoch = try XCTUnwrap(NoteCodec.parseIsoEpoch(try vault.getNote(noteId: doomed.id).trashedAt))
        let t0 = Date(timeIntervalSince1970: TimeInterval(t0Epoch))

        // Clock rollback and under-30d window must never delete
        XCTAssertEqual(try vault.purgeExpiredTrash(retentionDays: 30, now: t0.addingTimeInterval(-86_400)), 0)
        XCTAssertEqual(try vault.purgeExpiredTrash(retentionDays: 30, now: t0.addingTimeInterval(29 * 86_400)), 0)

        // At `30d + 5s`, `doomed` is purged and its exclusive `orphanAsset` is GC'd while `sharedAsset` remains
        XCTAssertEqual(try vault.purgeExpiredTrash(retentionDays: 30, now: t0.addingTimeInterval(30 * 86_400 + 5)), 1)
        XCTAssertThrowsError(try vault.getNote(noteId: doomed.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.assetsDir.appendingPathComponent("\(orphanAsset.assetId).rna").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.assetsDir.appendingPathComponent("\(sharedAsset.assetId).rna").path))

        // 8b. Legacy `PersistedVaultSyncState` decode, `runnote.profile.v1` rename sync & 7-day inactive auto-prune
        let legacySyncJson = Data(tb64("eyJ2ZXJzaW9uIjoxLCJyZWxheU1vZGUiOiJidWlsdGluIiwiY3VzdG9tUmVsYXlVcmkiOiIiLCJtYXN0ZXJTZWVkQjY0dSI6IkFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUEiLCJsb2NhbExhYmVsIjoiaVBob25lIiwicmVwbGF5V2F0ZXJtYXJrVHMiOjAsInBlbmRpbmdUb2tlbkRlbGV0ZXMiOltdLCJyZWxheXMiOnt9LCJkZXZpY2VzIjp7fSwic2Vlbk1zZ3MiOnt9LCJzZWFsZWRNYW5pZmVzdENhY2hlIjp7fSwic2VhbGVkQ2hlY2twb2ludHMiOnt9fQ==").utf8)
        let legacySyncState = try JSONDecoder().decode(PersistedVaultSyncState.self, from: legacySyncJson)
        XCTAssertEqual(legacySyncState.localLabel, "iPhone")
        XCTAssertFalse(legacySyncState.transferActivityMigrated)
        XCTAssertTrue(legacySyncState.deviceLastTransferAt.isEmpty)

        let renameParcel = NoteParcelCodec.encodeDeviceRenameParcel(
            deviceId: "00112233445566778899aabbccddeeff",
            label: "办公室 Mac",
            platform: "macos",
            updatedAt: 1_765_000_100
        )
        XCTAssertEqual(renameParcel.schema, "runnote.profile.v1")
        XCTAssertTrue(renameParcel.blobs.isEmpty)
        XCTAssertTrue(NoteParcelCodec.isProfileControlSchema("runnote.profile.v1"))
        XCTAssertFalse(NoteParcelCodec.isProfileControlSchema("runnote.note.v2"))

        let ks = VaultSyncKeyStore(vault: vault)
        let stalePeerId = "11111111111111111111111111111111"
        let freshPeerId = "22222222222222222222222222222222"
        let baseTs: Int64 = 1_765_000_000

        try await ks.putDevice(DeviceCard(
            deviceId: stalePeerId,
            label: "旧电脑名",
            platform: "windows",
            signPk: "s1",
            kemPk: "k1",
            issuedAt: baseTs,
            cardSig: "sig1",
            pairedAt: baseTs - 20 * 86_400
        ))
        try await ks.putDevice(DeviceCard(
            deviceId: freshPeerId,
            label: "新手机",
            platform: "android",
            signPk: "s2",
            kemPk: "k2",
            issuedAt: baseTs,
            cardSig: "sig2",
            pairedAt: baseTs
        ))

        _ = try vault.recordNoteSynced(
            noteId: activeKeep.id,
            peerId: stalePeerId,
            peerLabel: "旧电脑名",
            peerPlatform: "windows",
            autoPush: true
        )

        // Upgrade migration protects existing paired devices starting at `baseTs`
        try await ks.ensureTransferActivityMigrated(fallbackSyncEpochs: [:], nowSec: baseTs)
        let immCandidates = try await ks.getInactiveDeviceCandidates(nowSec: baseTs + 86_400, maxIdleSec: SyncBridge.inactiveDeviceRetentionSec)
        XCTAssertTrue(immCandidates.isEmpty)

        // Ordered peer rename updates both `VaultSyncKeyStore` and `Note.syncMeta.peers`, rejecting stale timestamps
        let changed1 = try await ks.updatePeerLabelIfNewer(deviceId: stalePeerId, newLabel: "书房台式机", platform: "windows", msgTs: baseTs + 50)
        XCTAssertTrue(changed1)
        _ = try vault.updatePeerDeviceLabel(peerId: stalePeerId, label: "书房台式机", platform: "windows")
        XCTAssertEqual(try vault.getNote(noteId: activeKeep.id).syncMeta.peers[stalePeerId]?.label, "书房台式机")

        let staleRejected = try await ks.updatePeerLabelIfNewer(deviceId: stalePeerId, newLabel: "过期旧包名", platform: "windows", msgTs: baseTs + 10)
        XCTAssertFalse(staleRejected)
        let currentStaleDev = try await ks.getDevice(stalePeerId)
        XCTAssertEqual(currentStaleDev?.label, "书房台式机")

        // Record transfer only on freshPeerId at day 4; at day 8 stalePeerId is at least 7d idle
        try await ks.recordDeviceTransfer(deviceId: freshPeerId, at: baseTs + 4 * 86_400)
        // Clock rollback guard
        let rollbackCands = try await ks.getInactiveDeviceCandidates(nowSec: baseTs - 100, maxIdleSec: SyncBridge.inactiveDeviceRetentionSec)
        XCTAssertTrue(rollbackCands.isEmpty)

        let bridge = SyncBridge(vault: vault)

        // Spoofed `deviceId != sender.deviceId` or unknown `op` on `runnote.profile.v1` must not overwrite label,
        // and `NoteParcelCodec.importReceivedParcel` must return `nil` on control parcels!
        let spoofedManifest = Manifest(
            msgId: "0123456789abcdef0123456789abcdef",
            appId: "com.yellowdking.runnote",
            schema: "runnote.profile.v1",
            createdAt: baseTs + 200,
            sender: SenderInfo(deviceId: stalePeerId, label: "伪造名称", platform: "windows"),
            inlinePayload: [
                "op": .string("device_rename"),
                "deviceId": .string(freshPeerId),
                "label": .string("伪造名称"),
                "platform": .string("windows"),
                "updatedAt": .int(baseTs + 200),
            ],
            blobs: []
        )
        let wasCtrl = await bridge.applyAuthenticatedManifestMeta(manifest: spoofedManifest, client: nil, silentBurnItemId: nil)
        XCTAssertTrue(wasCtrl)
        let afterSpoofCheck = await bridge.listDevices(pruneBeforeListing: false)
        XCTAssertEqual(afterSpoofCheck.first(where: { $0.deviceId == stalePeerId })?.label, "书房台式机")
        XCTAssertNil(try NoteParcelCodec.importReceivedParcel(ReceivedParcel(manifest: spoofedManifest), into: vault))

        let validCtrlManifest = Manifest(
            msgId: "fedcba9876543210fedcba9876543210",
            appId: "com.yellowdking.runnote",
            schema: "runnote.profile.v1",
            createdAt: baseTs + 300,
            sender: SenderInfo(deviceId: stalePeerId, label: "书房主力机", platform: "windows"),
            inlinePayload: [
                "op": .string("device_rename"),
                "deviceId": .string(stalePeerId),
                "label": .string("书房主力机"),
                "platform": .string("windows"),
                "updatedAt": .int(baseTs + 300),
            ],
            blobs: []
        )
        let wasCtrlValid = await bridge.applyAuthenticatedManifestMeta(manifest: validCtrlManifest, client: nil, silentBurnItemId: nil)
        XCTAssertTrue(wasCtrlValid)
        let remainingCheck = await bridge.listDevices(pruneBeforeListing: false)
        XCTAssertEqual(remainingCheck.first(where: { $0.deviceId == stalePeerId })?.label, "书房主力机")
        XCTAssertEqual(try vault.getNote(noteId: activeKeep.id).syncMeta.peers[stalePeerId]?.label, "书房主力机")

        let prunedPeers = await bridge.pruneInactiveDevices(
            force: true,
            now: Date(timeIntervalSince1970: TimeInterval(baseTs + 8 * 86_400))
        )
        XCTAssertEqual(prunedPeers, 1)
        let remainingDevices = await bridge.listDevices(pruneBeforeListing: false)
        XCTAssertEqual(remainingDevices.map(\.deviceId), [freshPeerId])
        XCTAssertEqual(try vault.getNote(noteId: activeKeep.id).syncMeta.peers[stalePeerId]?.autoPush, false)

        // 8c. Version history full read-only snapshot retrieval + pre-restore `"恢复前"` snapshot + rev increment
        let snap1 = try vault.createNoteSnapshot(noteId: activeKeep.id, label: "初稿")
        var editedKeep = try vault.getNote(noteId: activeKeep.id)
        editedKeep.title = "修改后标题"
        editedKeep.content["markdown"] = .string("修改后正文")
        editedKeep.content["html"] = .string(tb64("PHA+5L+u5pS55ZCO5q2j5paHPC9wPg=="))
        _ = try vault.saveNote(editedKeep)
        let revBeforeRestore = try vault.getNote(noteId: activeKeep.id).syncMeta.rev

        let previewRec = try vault.getNoteVersion(noteId: activeKeep.id, versionId: snap1.versionId)
        XCTAssertEqual(previewRec.note.title, "保留笔记")
        XCTAssertTrue(previewRec.note.content["markdown"]?.stringValue?.contains(sharedAsset.assetId) == true)

        let restoredNote = try vault.restoreNoteVersion(noteId: activeKeep.id, versionId: snap1.versionId)
        XCTAssertEqual(restoredNote.title, "保留笔记")
        XCTAssertGreaterThan(restoredNote.syncMeta.rev, revBeforeRestore)
        let historyAfter = try vault.listNoteHistory(noteId: activeKeep.id)
        XCTAssertTrue(historyAfter.contains(where: { $0.label == "恢复前" }))

        // 8d. `ReceiveOptions.onManifestReady` compile & callback signature check
        let recvOpts = ReceiveOptions(
            onSASDisplay: { _ in },
            onSASConfirm: { _ in true },
            onManifestReady: { _ in },
            appId: "com.yellowdking.runnote",
            autoAck: true
        )
        XCTAssertEqual(recvOpts.appId, "com.yellowdking.runnote")
        XCTAssertNotNil(recvOpts.onManifestReady)
    }

    // MARK: - 9. v2.1.1 SyncToolSDK v0.5.0 KeyStore (`listAllDevices`, `O(1)` `markSeenMsgId`) & OcrClient v0.7.0 Hardening

    func testV211SyncToolV050AndOcrClientV070Hardening() async throws {
        let vaultDir = try makeTempDir("v211-vault")
        defer { try? FileManager.default.removeItem(at: vaultDir) }

        let vault = VaultManager(dataDir: vaultDir)
        _ = try vault.initVault(mode: "local")
        let ks = VaultSyncKeyStore(vault: vault)

        // 9a. `listAllDevices()` returns all devices (including `revoked == true`) sorted by `deviceId`,
        // while `listDevices()` returns only `!revoked`.
        let devC = "cccccccccccccccccccccccccccccccc"
        let devA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let devB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        try await ks.putDevice(DeviceCard(deviceId: devC, label: "C", platform: "windows", signPk: "sc", kemPk: "kc", issuedAt: 100, cardSig: "sigc", pairedAt: 30, revoked: false))
        try await ks.putDevice(DeviceCard(deviceId: devA, label: "A", platform: "macos", signPk: "sa", kemPk: "ka", issuedAt: 100, cardSig: "siga", pairedAt: 10, revoked: false))
        try await ks.putDevice(DeviceCard(deviceId: devB, label: "B", platform: "android", signPk: "sb", kemPk: "kb", issuedAt: 100, cardSig: "sigb", pairedAt: 20, revoked: true))

        let allDevs = try await ks.listAllDevices()
        let activeDevs = try await ks.listDevices()
        XCTAssertEqual(allDevs.map(\.deviceId), [devA, devB, devC])
        XCTAssertEqual(activeDevs.map(\.deviceId), [devA, devC])

        // 9b. `markSeenMsgId` / `markSeenMsgIdInternal` amortized `O(1)` `minSeenAtCache` & `defaultSeenMsgMaxEntries`
        XCTAssertEqual(defaultSeenMsgMaxEntries, 65_536)
        let nowBase: Int64 = 1_765_500_000

        // Seed 8 fresh entries (`minEntries: 4, maxEntries: 8`)
        for idx in 1...8 {
            let mid = String(format: tb64("JTAzMng="), idx)
            try await ks.markSeenMsgIdInternal(
                mid,
                createdAt: nowBase + Int64(idx * 10),
                seenAt: nowBase + Int64(idx * 100),
                nowSec: nowBase + 1_000,
                minEntries: 4,
                maxEntries: 8,
                persistToDisk: false
            )
        }
        let st8 = try await ks.debugSeenMsgState()
        XCTAssertEqual(st8.count, 8)
        XCTAssertEqual(st8.minSeenAtCache, nowBase + 100)

        // Updating the current minimum entry to a newer `seenAt` invalidates and recomputes `minSeenAtCache`
        try await ks.markSeenMsgIdInternal(
            String(format: tb64("JTAzMng="), 1),
            createdAt: nowBase + 10,
            seenAt: nowBase + 950,
            nowSec: nowBase + 1_000,
            minEntries: 4,
            maxEntries: 8,
            persistToDisk: false
        )
        let stRecomputed = try await ks.debugSeenMsgState()
        XCTAssertEqual(stRecomputed.count, 8)
        XCTAssertEqual(stRecomputed.minSeenAtCache, nowBase + 200)

        // Inserting a 9th fresh entry (`overMax == 1`) triggers O(1) single-victim eviction of idx=2 (`seenAt = nowBase + 200`, `createdAt = nowBase + 20`)
        try await ks.markSeenMsgIdInternal(
            String(format: tb64("JTAzMng="), 9),
            createdAt: nowBase + 90,
            seenAt: nowBase + 900,
            nowSec: nowBase + 1_000,
            minEntries: 4,
            maxEntries: 8,
            persistToDisk: true
        )
        let stAfterSingleEvict = try await ks.debugSeenMsgState()
        XCTAssertEqual(stAfterSingleEvict.count, 8)
        XCTAssertEqual(stAfterSingleEvict.minSeenAtCache, nowBase + 300)
        XCTAssertEqual(stAfterSingleEvict.watermark, nowBase + 20)
        let seen2 = try await ks.hasSeenMsgId(String(format: tb64("JTAzMng="), 2))
        let seen9 = try await ks.hasSeenMsgId(String(format: tb64("JTAzMng="), 9))
        XCTAssertFalse(seen2)
        XCTAssertTrue(seen9)

        // Advancing clock past 30d retention evicts expired entries down to `minEntries` (4)
        let farFuture = nowBase + 31 * 86_400
        try await ks.markSeenMsgIdInternal(
            String(format: tb64("JTAzMng="), 10),
            createdAt: farFuture,
            seenAt: farFuture,
            nowSec: farFuture,
            minEntries: 4,
            maxEntries: 8,
            persistToDisk: true
        )
        let stAfterTtl = try await ks.debugSeenMsgState()
        XCTAssertEqual(stAfterTtl.count, 4)
        XCTAssertGreaterThanOrEqual(stAfterTtl.watermark, nowBase + 50)

        // 9c. `OcrClient` pure on-device local upload guard & instant offline readiness (`v4.4.0`)
        XCTAssertEqual(OcrClient.maxUploadBytes, 15 * 1024 * 1024)
        let localPing = await OcrClient.ping()
        XCTAssertTrue(localPing.ok)
        let emptyImgRes = await OcrClient.recognize(imageBytes: Data(), mime: "image/png", config: OcrConfig())
        XCTAssertFalse(emptyImgRes.ok)
        XCTAssertEqual(emptyImgRes.code, "INVALID_IMAGE")
    }

    // MARK: - 10. v3.0.0 LTS Deep Cross-Audit Hardening Suite

}
