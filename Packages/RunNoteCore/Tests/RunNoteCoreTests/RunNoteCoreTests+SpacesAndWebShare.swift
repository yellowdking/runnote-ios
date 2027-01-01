import Foundation
import SyncToolSDK
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    func testCanonicalHashIntegerParityAndIncomingTopSortAndConflictDedup() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("rn-ios-space-parity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let vault = VaultManager(dataDir: tmp, appVersion: "5.0.6")
        _ = try vault.initVault(mode: "local", password: "")

        // 1. Canonical hash parity (`1.0 == 1`, `0.0 == 0`) prevents false Sketch conflicts across platforms
        let sketchInt = Note(
            id: "sk-1",
            type: "sketch",
            title: "涂鸦",
            content: [
                "bg": .string("#ffffff"),
                "strokes": .array([
                    .object([
                        "width": .int(3),
                        "opacity": .int(1),
                        "points": .array([.array([.int(10), .int(20), .double(0.5)])]),
                    ]),
                ]),
            ]
        )
        let sketchFloat = Note(
            id: "sk-1",
            type: "sketch",
            title: "涂鸦",
            content: [
                "bg": .string("#ffffff"),
                "strokes": .array([
                    .object([
                        "width": .double(3.0),
                        "opacity": .double(1.0),
                        "points": .array([.array([.double(10.0), .double(20.0), .double(0.5)])]),
                    ]),
                ]),
            ]
        )
        XCTAssertEqual(NoteCodec.computeNoteContentHash(sketchInt), NoteCodec.computeNoteContentHash(sketchFloat))

        // 2. Newly received one-shot note lands at TOP of list (`minSortOrder - sortStep`)
        let existing = try vault.createNote(type: "text", title: "本地旧笔记")
        let incomingNew = Note(
            id: "incoming-top-1",
            type: "text",
            title: "刚收到的笔记",
            sortOrder: 99999.0,
            content: ["html": .string("<p>hi</p>"), "markdown": .string("hi"), "embeds": .array([])]
        )
        let mergeNew = try vault.applyIncomingSyncNote(incomingNote: incomingNew, senderId: "peer-a")
        XCTAssertEqual(mergeNew.action, "created")
        let listed = try vault.listNotes()
        XCTAssertEqual(listed.first(where: { !$0.pinned })?.id, "incoming-top-1")
        XCTAssertLessThan(mergeNew.summary.sortOrder, existing.sortOrder)

        // 3. Conflict Case 4 (`incomingWinsMain == false`) records `localHash` baseline and deduplicates conflict copy
        var baseNote = try vault.getNote(noteId: "incoming-top-1")
        let baseHash = NoteCodec.computeNoteContentHash(baseNote)
        baseNote.title = "本地更新"
        baseNote.updatedAt = "2099-01-01T12:00:00Z"
        _ = try vault.saveNote(baseNote, skipAutoHistory: true)
        var localAfterSave = try vault.getNote(noteId: "incoming-top-1")
        localAfterSave.updatedAt = "2099-01-01T12:00:00Z"
        let localHash = NoteCodec.computeNoteContentHash(localAfterSave)

        let olderRemote = Note(
            id: "incoming-top-1",
            type: "text",
            title: "远端冲突版",
            updatedAt: "2020-01-01T00:00:00Z",
            content: ["html": .string("<p>remote</p>"), "markdown": .string("remote"), "embeds": .array([])]
        )
        let c1 = try vault.applyIncomingSyncNote(
            incomingNote: olderRemote,
            senderId: "peer-a",
            incomingRev: 2,
            incomingBaseHash: baseHash
        )
        XCTAssertEqual(c1.action, "conflict")
        XCTAssertNotNil(c1.conflictCopy)
        XCTAssertEqual(c1.note.syncMeta.peers["peer-a"]?.lastSyncedHash, localHash)

        // Re-receiving identical remote conflict hits Case 2 idempotent unchanged (zero duplicate conflict copies!)
        let countBeforeRepeat = try vault.listNotes().count
        let c2 = try vault.applyIncomingSyncNote(
            incomingNote: olderRemote,
            senderId: "peer-a",
            incomingRev: 2,
            incomingBaseHash: baseHash
        )
        XCTAssertEqual(c2.action, "unchanged")
        XCTAssertNil(c2.conflictCopy)
        XCTAssertEqual(try vault.listNotes().count, countBeforeRepeat)
    }

    func testSharedSpacesIsolationOwnerPublishUnshareAndCopyToLocal() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("rn-ios-space-flow-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let vault = VaultManager(dataDir: tmp, appVersion: "5.0.6")
        _ = try vault.initVault(mode: "local", password: "")
        let bridge = SyncBridge(vault: vault, tempDir: tmp.appendingPathComponent("tmp", isDirectory: true))
        let myId = await bridge.sharedSpaces.localDeviceId()
        XCTAssertFalse(myId.isEmpty)

        // Register a mock paired peer
        let peerId = "peer_device_001"
        try await bridge.keyStore.putDevice(DeviceCard(
            deviceId: peerId,
            label: "桌面电脑",
            platform: "windows",
            signPk: "pk",
            kemPk: "kem",
            issuedAt: 1_750_000_000,
            cardSig: "sig",
            mailboxId: "mb1",
            outboundDepositToken: "tok1",
            inboundTokenId: "in1",
            inboundTokenHash: "h1",
            pairedAt: 1_750_000_000,
            revoked: false
        ))

        let space = try await bridge.sharedSpaces.createSpace(name: "团队空间", color: "jade")
        XCTAssertTrue(SharedSpaceCoordinator.isValidSpaceId(space.id))

        // Normal note with a todo item & unique keyword
        let localNote = try vault.createNote(
            type: "text",
            title: "项目周报",
            content: [
                "html": .string("<p>ISOLATION_TOKEN_XYZ</p><ul><li data-checked=\"false\">- [ ] 核对发布清单</li></ul>"),
                "markdown": .string("ISOLATION_TOKEN_XYZ\n\n- [ ] 核对发布清单"),
                "embeds": .array([]),
            ]
        )

        // Privacy-locked note cannot be shared to a space
        let lockedNote = try vault.createNote(type: "text", title: "私密笔记")
        _ = try vault.setNoteLock(noteId: lockedNote.id, passcode: "123456")
        do {
            _ = try await bridge.sharedSpaces.shareNoteToSpace(noteId: lockedNote.id, spaceId: space.id)
            XCTFail("Locked note must not be shareable to a space")
        } catch {
            // Expected
        }

        // Copy-publish normal note to space
        let shared = try await bridge.sharedSpaces.shareNoteToSpace(noteId: localNote.id, spaceId: space.id)
        XCTAssertFalse(shared.updated)
        XCTAssertNotEqual(shared.noteId, localNote.id)

        // Re-sharing the same source note updates the existing space copy instead of duplicating
        let sharedAgain = try await bridge.sharedSpaces.shareNoteToSpace(noteId: localNote.id, spaceId: space.id)
        XCTAssertTrue(sharedAgain.updated)
        XCTAssertEqual(sharedAgain.noteId, shared.noteId)

        // Strict isolation: main list, favorites, trash, FTS search, and global todos MUST exclude space notes!
        let mainListIds = Set(try vault.listNotes().map(\.id))
        XCTAssertTrue(mainListIds.contains(localNote.id))
        XCTAssertFalse(mainListIds.contains(shared.noteId))

        let spaceList = try vault.listNotes(notebookId: space.id)
        XCTAssertEqual(spaceList.map(\.id), [shared.noteId])
        XCTAssertEqual(spaceList.first?.spaceOwnerId.lowercased(), myId)

        let searchHits = try vault.searchNotes(query: "ISOLATION_TOKEN_XYZ")
        XCTAssertEqual(searchHits.map(\.summary.id), [localNote.id])

        // Copy space note back to local notebook
        let copied = try await bridge.sharedSpaces.copySpaceNoteToLocal(noteId: shared.noteId)
        XCTAssertFalse(VaultManager.isSpaceId(copied.notebookId))
        XCTAssertEqual(copied.spaceOwnerId, "")

        // Simulate peer-owned note in space -> local device MUST NOT be allowed to unshare peer's note
        let peerNote = try vault.createPreparedNote(
            Note(
                id: "peer-owned-note-1",
                type: "text",
                title: "来自桌面",
                notebookId: space.id,
                spaceOwnerId: peerId
            )
        )
        do {
            _ = try await bridge.sharedSpaces.unshareSpaceNote(noteId: peerNote.id)
            XCTFail("Non-owner must not be able to unshare peer's space note")
        } catch {
            // Expected
        }

        // Simulate incoming `space_accept` then `space_unshare` from peer
        await bridge.sharedSpaces.handleZeroBlobSpaceOp(
            op: "space_accept",
            senderId: peerId,
            senderLabel: "桌面电脑",
            senderPlatform: "windows",
            inline: ["spaceId": .string(space.id)]
        )
        await bridge.sharedSpaces.handleZeroBlobSpaceOp(
            op: "space_unshare",
            senderId: peerId,
            senderLabel: "桌面电脑",
            senderPlatform: "windows",
            inline: [
                "spaceId": .string(space.id),
                "noteId": .string(peerNote.id),
                "ownerDeviceId": .string(peerId),
                "unsharedAt": .int(Int64(Date().timeIntervalSince1970)),
            ]
        )
        let afterPeerUnshare = try vault.listNotes(notebookId: space.id).map(\.id)
        XCTAssertFalse(afterPeerUnshare.contains(peerNote.id))

        // Owner unshares own space note -> deleted + tombstone recorded
        _ = try await bridge.sharedSpaces.unshareSpaceNote(noteId: shared.noteId)
        let afterMyUnshare = try vault.listNotes(notebookId: space.id)
        XCTAssertTrue(afterMyUnshare.isEmpty)
        let updatedSpace = try await bridge.keyStore.getSharedSpace(space.id)
        XCTAssertNotNil(updatedSpace?.tombstones[shared.noteId])

        // Single-owner governance: member cannot invite/kick in peer-owned space & unpairing owner auto-evicts space
        let foreignSpaceId = "space_abcdef1234567890"
        let foreignRec = SharedSpaceRecord(
            id: foreignSpaceId,
            name: "电脑共享",
            color: "#4B8B78",
            ownerDeviceId: peerId,
            createdAt: 1_750_000_000,
            members: [peerId: SharedSpaceMember(deviceId: peerId, label: "桌面电脑", platform: "windows", status: "active", updatedAt: 1_750_000_000)]
        )
        _ = try vault.ensureSpaceNotebook(spaceId: foreignSpaceId, name: "电脑共享")
        try await bridge.keyStore.putSharedSpace(foreignRec)
        let peerPublished = try vault.createPreparedNote(
            Note(id: "peer-pub-1", type: "text", title: "电脑笔记", notebookId: foreignSpaceId, spaceOwnerId: peerId)
        )
        let mySpaceOriginal = try vault.createPreparedNote(
            Note(id: "my-space-orig-1", type: "text", title: "我在空间里新建的", notebookId: foreignSpaceId, spaceOwnerId: myId)
        )
        do {
            _ = try await bridge.sharedSpaces.inviteToSpace(spaceId: foreignSpaceId, deviceIds: [peerId])
            XCTFail("Non-owner must not be able to invite peers into someone else's space")
        } catch {
            // Expected
        }
        // Unpair owner -> member auto-evicts foreign space (zero zombie!), deletes peer's note, rescues own original!
        await bridge.sharedSpaces.removePeerFromAllSpaces(peerId)
        let remainingForeign = try await bridge.keyStore.getSharedSpace(foreignSpaceId)
        XCTAssertNil(remainingForeign)
        XCTAssertThrowsError(try vault.getNote(noteId: peerPublished.id))
        let rescued = try vault.getNote(noteId: mySpaceOriginal.id)
        XCTAssertFalse(VaultManager.isSpaceId(rescued.notebookId))
        XCTAssertEqual(rescued.spaceOwnerId, "")
    }

    func testZeroTrustWebSharePackEncryptDecryptLockGuardAndStore() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("rn-ios-webshare-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let vault = VaultManager(dataDir: tmp, appVersion: "5.0.6")
        _ = try vault.initVault(mode: "local", password: "")
        let bridge = SyncBridge(vault: vault, tempDir: tmp.appendingPathComponent("tmp", isDirectory: true))

        // 1. Sealed share endpoint matches Desktop & Android
        let (baseUrl, token) = WebShareService.unsealShareService()
        XCTAssertTrue(baseUrl.hasPrefix("https://runnote.146315.xyz"))
        XCTAssertFalse(token.isEmpty)

        // 2. Pack note with embedded PNG image + PDF doc attachment + v2 AES-256-GCM roundtrip
        let tinyPng = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        ])
        let tinyPdf = Data("%PDF-1.4\nRunNoteDoc\n".utf8)
        let (aid, _) = try vault.saveAsset(rawBytes: tinyPng, mime: "image/png", transcodeIfNeeded: false)
        let (pdfAid, _) = try vault.saveAsset(rawBytes: tinyPdf, mime: "application/pdf", transcodeIfNeeded: false)
        let note = try vault.createNote(
            type: "text",
            title: "临时分享测试",
            tags: ["分享"],
            content: [
                "html": .string("<p>正文</p><img data-asset-id=\"\(aid)\"><div class=\"rn-doc-block\" data-doc-id=\"doc1\"></div>"),
                "markdown": .string("正文\n\n![](asset://\(aid))\n\n![文档](doc://doc1)"),
                "docAttachments": .array([
                    .object([
                        "id": .string("doc1"),
                        "assetId": .string(pdfAid),
                        "fileName": .string("报告.pdf"),
                        "mime": .string("application/pdf"),
                    ]),
                ]),
                "embeds": .array([]),
            ]
        )

        let packed = try WebShareService.packNoteForWebShare(vault: vault, noteId: note.id)
        XCTAssertEqual(packed.manifest["v"]?.intValue, 2)
        XCTAssertEqual(packed.manifest["title"]?.stringValue, "临时分享测试")
        XCTAssertEqual(packed.blobs.count, 2)

        let (wire, keyData, keyB64u) = try WebShareService.encryptManifest(packed.manifest)
        XCTAssertEqual(wire.first, 2)
        XCTAssertFalse(keyB64u.contains("="))
        let decrypted = try WebShareService.decryptPayload(wire: wire, keyB64u: keyB64u)
        XCTAssertEqual(decrypted, packed.manifest)
        let pdfBlob = try XCTUnwrap(packed.blobs.first { $0.mime == "application/pdf" })
        let pdfWire = try WebShareService.encryptBlob(pdfBlob.raw, key: keyData, blobId: pdfBlob.id)
        XCTAssertEqual(try WebShareService.decryptBlob(wire: pdfWire, keyB64u: keyB64u, blobId: pdfBlob.id), tinyPdf)

        // 3. Privacy-locked note strictly blocked
        let locked = try vault.createNote(type: "text", title: "锁住")
        _ = try vault.setNoteLock(noteId: locked.id, passcode: "654321")
        XCTAssertThrowsError(try WebShareService.packNoteForWebShare(vault: vault, noteId: locked.id))

        // 4. Encrypted WebShareRecord store & retain prune
        let now = Int64(Date().timeIntervalSince1970)
        try await bridge.keyStore.saveWebShare(WebShareRecord(
            id: "s1",
            noteId: note.id,
            title: "临时分享测试",
            url: "\(baseUrl)/s/s1#\(keyB64u)",
            deleteToken: "dt1",
            createdAt: now,
            expiresAt: now + 3600,
            burnAfterRead: true
        ))
        try await bridge.keyStore.saveWebShare(WebShareRecord(
            id: "s2",
            noteId: note.id,
            title: "已过期",
            url: "\(baseUrl)/s/s2#key",
            deleteToken: "dt2",
            createdAt: now - 7200,
            expiresAt: now - 10,
            burnAfterRead: false
        ))
        let activeList = await bridge.webShare.listWebShares(noteId: note.id, syncRemote: false)
        XCTAssertEqual(activeList.map(\.id), ["s1"])
        try await bridge.keyStore.retainWebShares([])
        let prunedList = await bridge.webShare.listWebShares(noteId: note.id, syncRemote: false)
        XCTAssertTrue(prunedList.isEmpty)
    }
}
