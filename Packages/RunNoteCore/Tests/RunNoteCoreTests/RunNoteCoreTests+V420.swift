import Foundation
import SyncToolSDK
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {
    private func materializeV420ReceivedParcel(
        from input: ParcelInput,
        senderId: String,
        senderLabel: String = "桌面端 Mac",
        senderPlatform: String = "macos",
        stageRoot: URL
    ) throws -> ReceivedParcel {
        let subDir = stageRoot.appendingPathComponent("recv420-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        var descriptors: [BlobDescriptor] = []
        var receivedBlobs: [ReceivedBlob] = []
        let dummyKeyB64u = String(repeating: "A", count: 43)

        for (idx, bIn) in input.blobs.enumerated() {
            let reader = try bIn.openReader()
            defer { reader.close() }
            var data = Data()
            while true {
                let chunk = try reader.readChunk(maxBytes: 65_536)
                if chunk.isEmpty { break }
                data.append(chunk)
            }
            let sha = VaultCrypto.sha256Hex(data)
            let safeName = ManifestCodec.sanitizeFilename(bIn.name)
            let fileURL = subDir.appendingPathComponent(safeName, isDirectory: false)
            try data.write(to: fileURL)

            let desc = BlobDescriptor(
                partId: idx + 1,
                role: bIn.role,
                name: safeName,
                mime: bIn.mime,
                size: Int64(data.count),
                sha256: sha,
                key: dummyKeyB64u
            )
            descriptors.append(desc)
            receivedBlobs.append(ReceivedBlob(descriptor: desc, safeFileURL: fileURL, safeName: safeName))
        }

        let msgId = VaultCrypto.randomBytes(16).map { String(format: "%02x", $0) }.joined()
        let manifest = Manifest(
            msgId: msgId,
            appId: input.appId,
            schema: input.schema,
            createdAt: 1_765_600_000,
            sender: SenderInfo(deviceId: senderId, label: senderLabel, platform: senderPlatform),
            inlinePayload: input.inlinePayload,
            blobs: descriptors
        )
        _ = try ManifestCodec.validate(manifest)
        return ReceivedParcel(itemId: "item-\(msgId)", manifest: manifest, blobs: receivedBlobs)
    }

    // MARK: - 1. Cross-Platform Deterministic PBKDF2-HMAC-SHA256 + HMAC-SHA256 Verifier

    func testV420DeterministicNoteLockCryptoVectorsAndConstantTimeVerify() throws {
        // Vector A: ASCII passcode
        let asciiNoteId = "note-lock-vec-ascii-01"
        let asciiPasscode = "Pass#4200!"
        let asciiSalt = Data((1...16).map { UInt8($0) })
        let asciiDk = try NotePrivacyLockEngine.pbkdf2HmacSha256(
            password: Data(asciiPasscode.utf8),
            salt: asciiSalt,
            iterations: 10_000,
            keyLen: 32
        )
        XCTAssertEqual(
            hexEncode(asciiDk),
            "ec1a5517b8ea596e235f96bdec22d93433cf30b0fa9da4577371f8332f82e88f"
        )

        let asciiLock = try NotePrivacyLockEngine.createNoteLockInfo(
            noteId: asciiNoteId,
            passcode: asciiPasscode,
            biometricAllowed: true,
            iterations: 10_000,
            saltData: asciiSalt,
            nowIso: "2026-12-06T18:00:00Z"
        )
        XCTAssertTrue(asciiLock.enabled)
        XCTAssertEqual(asciiLock.salt, "AQIDBAUGBwgJCgsMDQ4PEA==")
        XCTAssertEqual(asciiLock.iterations, 10_000)
        XCTAssertEqual(asciiLock.verifier, "Fy1548mO6smK7PaXO0TeWTjtwDeBF/sX/oagvl5QKIs=")
        XCTAssertTrue(asciiLock.biometricAllowed)
        XCTAssertTrue(NotePrivacyLockEngine.verifyNotePasscode(noteId: asciiNoteId, passcode: asciiPasscode, lockInfo: asciiLock))
        XCTAssertFalse(NotePrivacyLockEngine.verifyNotePasscode(noteId: asciiNoteId, passcode: "Pass#4200?", lockInfo: asciiLock))
        XCTAssertFalse(NotePrivacyLockEngine.verifyNotePasscode(noteId: "different-note-id", passcode: asciiPasscode, lockInfo: asciiLock))

        // Vector B: CJK UTF-8 passcode
        let cjkNoteId = "note-lock-vec-cjk-02"
        let cjkPasscode = "芝麻开门2026"
        let cjkSalt = Data(repeating: 0xA5, count: 16)
        let cjkDk = try NotePrivacyLockEngine.pbkdf2HmacSha256(
            password: Data(cjkPasscode.utf8),
            salt: cjkSalt,
            iterations: 12_000,
            keyLen: 32
        )
        XCTAssertEqual(
            hexEncode(cjkDk),
            "6c707679ffe088e52adb590da1ad8c0d286dc9b9e32e92980fe932ff6cc6a38e"
        )

        let cjkLock = try NotePrivacyLockEngine.createNoteLockInfo(
            noteId: cjkNoteId,
            passcode: cjkPasscode,
            biometricAllowed: false,
            iterations: 12_000,
            saltData: cjkSalt,
            nowIso: "2026-12-06T18:05:00Z"
        )
        XCTAssertEqual(cjkLock.salt, "paWlpaWlpaWlpaWlpaWlpQ==")
        XCTAssertEqual(cjkLock.verifier, "WKQ/FSVU+DRQCE2C+Toy4dR8MPGoI54r0dF6R+SLzCw=")
        XCTAssertFalse(cjkLock.biometricAllowed)
        XCTAssertTrue(NotePrivacyLockEngine.verifyNotePasscode(noteId: cjkNoteId, passcode: cjkPasscode, lockInfo: cjkLock))
        XCTAssertFalse(NotePrivacyLockEngine.verifyNotePasscode(noteId: cjkNoteId, passcode: "芝麻开门2025", lockInfo: cjkLock))

        // Minimum passcode length check (< 4 rejected)
        XCTAssertThrowsError(try NotePrivacyLockEngine.createNoteLockInfo(noteId: asciiNoteId, passcode: "123"))

        // Constant-time 32-byte comparison checks
        let ref32 = Data((0..<32).map { UInt8($0) })
        var mutated32 = ref32
        mutated32[31] ^= 0x01
        XCTAssertTrue(NotePrivacyLockEngine.constantTimeEquals(ref32, Data(ref32)))
        XCTAssertFalse(NotePrivacyLockEngine.constantTimeEquals(ref32, mutated32))
        XCTAssertFalse(NotePrivacyLockEngine.constantTimeEquals(ref32, Data(repeating: 0, count: 16)))
    }

    // MARK: - 2, 3, 4. Vault Session Lock Lifecycle, Privacy Isolation & Biometrics / Removal

    func testV420NoteLockLifecyclePrivacyIsolationFtsTodosBacklinksAndVaultLock() throws {
        let tmpDir = try makeTempDir("v420-privacy-lock")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vaultDir = tmpDir.appendingPathComponent("vault", isDirectory: true)
        let vault = VaultManager(
            dataDir: vaultDir,
            appVersion: "4.2.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        let masterPassword = "VaultMaster#V420"
        _ = try vault.initVault(mode: "password", password: masterPassword)
        for seed in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seed.id, permanent: true)
        }

        // Public target note for testing backlink masking
        let targetNote = try vault.createNote(
            type: "text",
            title: "项目总览看板",
            tags: ["公开"],
            content: [
                "markdown": .string("- [ ] 公开任务项 @2026-12-20"),
                "html": .string("<p>- [ ] 公开任务项 @2026-12-20</p>"),
                "embeds": .array([]),
            ]
        )

        // Private note containing secret body, secret todo, secret OCR, secret voice, secret .docx attachment, and wikilink
        let secretBodyToken = "SECRET_PRIVATE_LEDGER_8848"
        let secretOcrToken = "SECRET_PASSPORT_OCR_9921"
        let secretAttachToken = "SECRET_DOCX_ANNEX_7733"
        let secretVoiceToken = "SECRET_VOICE_MEMO_6611"
        let secretTodoText = "秘密收购待办事项"

        let docxBytes = try OfficeCodec.buildDocxBytes("机密条款：\(secretAttachToken)")
        let savedDocx = try vault.saveAsset(rawBytes: docxBytes, mime: OfficeCodec.docxMime, transcodeIfNeeded: false)
        let docAtt = DocAttachmentData(
            id: "priv-doc-1",
            assetId: savedDocx.assetId,
            fileName: "并购草案.docx",
            mime: OfficeCodec.docxMime,
            docKind: "doc",
            sizeBytes: Int64(docxBytes.count)
        )

        let privateMd = """
        绝密财务记录 \(secretBodyToken)，关联 [[项目总览看板]] 核心指标。
        - [ ] \(secretTodoText) @2026-12-18
        ![文档](doc://priv-doc-1)
        """
        let privateNote = try vault.createNote(
            type: "text",
            title: "核心高管纪要",
            tags: ["私密", "finance"],
            content: [
                "markdown": .string(privateMd),
                "html": .string(NoteCodec.markdownToHtml(privateMd)),
                "embeds": .array([]),
                "docAttachments": .array([.object(encodeDocAttachmentJson(docAtt))]),
                "voiceClips": .array([
                    .object(
                        encodeVoiceNoteContent(
                            VoiceClipData(
                                id: "vc-priv",
                                title: "私密录音",
                                transcript: secretVoiceToken
                            ),
                            includeClipMeta: true
                        )
                    )
                ]),
            ]
        )
        _ = try vault.updateNoteOcrText(noteId: privateNote.id, ocrText: secretOcrToken, append: false)

        // Before locking: all fields match in FTS5, todos include private todo, backlink snippet contains secret context
        XCTAssertFalse(vault.isNoteLockedEffective(privateNote.id))
        XCTAssertEqual(try vault.searchNotes(query: secretBodyToken).map(\.summary.id), [privateNote.id])
        XCTAssertEqual(try vault.searchNotes(query: secretOcrToken, scope: "ocr").map(\.summary.id), [privateNote.id])
        XCTAssertEqual(try vault.searchNotes(query: secretAttachToken, scope: "attachment").map(\.summary.id), [privateNote.id])
        XCTAssertEqual(try vault.searchNotes(query: secretVoiceToken, scope: "voice").map(\.summary.id), [privateNote.id])
        XCTAssertTrue(try TodoAggregator.listTodos(in: vault).contains { $0.text.contains(secretTodoText) })
        let relBefore = try NoteLinkGraphEngine.relations(for: targetNote.id, in: vault)
        XCTAssertEqual(relBefore.backlinks.count, 1)
        XCTAssertTrue(relBefore.backlinks[0].snippet.contains(secretBodyToken))

        // Set per-note lock -> summary immediately masks excerpt = "已加锁" & sets noteLocked = true
        let hashBeforeLock = try vault.getNote(noteId: privateNote.id).syncMeta.contentHash
        let lockedSummary = try vault.setNoteLock(
            noteId: privateNote.id,
            passcode: "松风明月88",
            biometricAllowed: true
        )
        XCTAssertTrue(lockedSummary.noteLocked)
        XCTAssertTrue(lockedSummary.noteLockBiometric)
        XCTAssertEqual(lockedSummary.excerpt, "已加锁")
        XCTAssertEqual(lockedSummary.ocrText, "")
        let hashAfterLock = try vault.getNote(noteId: privateNote.id).syncMeta.contentHash
        XCTAssertNotEqual(hashBeforeLock, hashAfterLock)

        // Relock note -> isNoteLockedEffective == true & full privacy isolation kicks in
        let relockedSummary = try vault.relockNote(noteId: privateNote.id)
        XCTAssertTrue(vault.isNoteLockedEffective(privateNote.id))
        XCTAssertTrue(relockedSummary.noteLocked)
        XCTAssertEqual(relockedSummary.excerpt, "已加锁")

        // Duplicating while locked must throw VaultError.locked
        XCTAssertThrowsError(try vault.duplicateNote(noteId: privateNote.id)) { err in
            XCTAssertEqual(err as? VaultError, .locked)
        }

        // FTS5 privacy isolation while locked: body, OCR, attachment, and voice secrets MUST NOT match
        XCTAssertTrue(try vault.searchNotes(query: secretBodyToken).isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: secretBodyToken, scope: "text").isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: secretOcrToken).isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: secretOcrToken, scope: "ocr").isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: secretAttachToken).isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: secretAttachToken, scope: "attachment").isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: secretVoiceToken).isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: secretVoiceToken, scope: "voice").isEmpty)
        XCTAssertEqual(try vault.getNoteOcrText(noteId: privateNote.id), "")

        // Title and #tag searches still match while locked, but snippet MUST be "已加锁"
        let titleHits = try vault.searchNotes(query: "核心高管纪要")
        XCTAssertEqual(titleHits.map(\.summary.id), [privateNote.id])
        XCTAssertEqual(titleHits.first?.snippet, "已加锁")

        let tagHits = try vault.searchNotes(query: "#私密")
        XCTAssertEqual(tagHits.map(\.summary.id), [privateNote.id])
        XCTAssertEqual(tagHits.first?.snippet, "已加锁")

        // TodoAggregator excludes locked note & rejects mutations while locked
        let todosWhileLocked = try TodoAggregator.listTodos(in: vault)
        XCTAssertEqual(todosWhileLocked.count, 1)
        XCTAssertEqual(todosWhileLocked.first?.noteId, targetNote.id)
        XCTAssertFalse(todosWhileLocked.contains { $0.noteId == privateNote.id })
        XCTAssertThrowsError(
            try TodoAggregator.setTodoChecked(vault: vault, noteId: privateNote.id, itemIndex: 0, checked: true)
        )

        // NoteLinkGraphEngine masks backlink snippet to "已加锁" while source note is locked
        let relLocked = try NoteLinkGraphEngine.relations(for: targetNote.id, in: vault)
        XCTAssertEqual(relLocked.backlinks.count, 1)
        XCTAssertEqual(relLocked.backlinks[0].noteId, privateNote.id)
        XCTAssertEqual(relLocked.backlinks[0].snippet, "已加锁")
        XCTAssertTrue(relLocked.backlinks[0].noteLocked)
        XCTAssertFalse(relLocked.backlinks[0].snippet.contains(secretBodyToken))

        // Unlock with WRONG passcode -> throws VaultError.authFailed
        XCTAssertThrowsError(try vault.unlockNoteWithPasscode(noteId: privateNote.id, passcode: "错误口令00")) { err in
            if case VaultError.authFailed = err {} else {
                XCTFail("Expected VaultError.authFailed, got \(err)")
            }
        }
        XCTAssertTrue(vault.isNoteLockedEffective(privateNote.id))

        // Unlock with RIGHT passcode -> restores session access, FTS5 searchability, todos, and backlinks
        let unlockedNote = try vault.unlockNoteWithPasscode(noteId: privateNote.id, passcode: "松风明月88")
        XCTAssertEqual(unlockedNote.id, privateNote.id)
        XCTAssertFalse(vault.isNoteLockedEffective(privateNote.id))
        XCTAssertEqual(try vault.searchNotes(query: secretBodyToken).map(\.summary.id), [privateNote.id])
        XCTAssertEqual(try vault.searchNotes(query: secretOcrToken, scope: "ocr").map(\.summary.id), [privateNote.id])
        XCTAssertEqual(try vault.searchNotes(query: secretAttachToken, scope: "attachment").map(\.summary.id), [privateNote.id])
        XCTAssertEqual(try vault.searchNotes(query: secretVoiceToken, scope: "voice").map(\.summary.id), [privateNote.id])
        XCTAssertTrue(try TodoAggregator.listTodos(in: vault).contains { $0.noteId == privateNote.id })
        let relUnlocked = try NoteLinkGraphEngine.relations(for: targetNote.id, in: vault)
        XCTAssertTrue(relUnlocked.backlinks.first?.snippet.contains(secretBodyToken) == true)

        // Vault lock() clears unlockedNoteIds and wipes :memory: FTS; re-unlocking vault keeps note locked!
        _ = try vault.lock()
        _ = try vault.unlock(password: masterPassword)
        XCTAssertTrue(vault.isNoteLockedEffective(privateNote.id))
        XCTAssertTrue(try vault.searchNotes(query: secretBodyToken).isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: secretOcrToken, scope: "ocr").isEmpty)
        XCTAssertFalse(try TodoAggregator.listTodos(in: vault).contains { $0.noteId == privateNote.id })

        // Unlock via biometrics when biometricAllowed == true
        _ = try vault.unlockNoteWithBiometrics(noteId: privateNote.id)
        XCTAssertFalse(vault.isNoteLockedEffective(privateNote.id))
        XCTAssertEqual(try vault.searchNotes(query: secretBodyToken).map(\.summary.id), [privateNote.id])

        // Change passcode + disable biometrics; verify currentPasscode enforcement
        XCTAssertThrowsError(
            try vault.setNoteLock(
                noteId: privateNote.id,
                passcode: "NewPass#99",
                biometricAllowed: false,
                currentPasscode: "WrongOldPass"
            )
        )
        let rotatedSummary = try vault.setNoteLock(
            noteId: privateNote.id,
            passcode: "NewPass#99",
            biometricAllowed: false,
            currentPasscode: "松风明月88"
        )
        XCTAssertTrue(rotatedSummary.noteLocked)
        XCTAssertFalse(rotatedSummary.noteLockBiometric)
        _ = try vault.relockNote(noteId: privateNote.id)
        XCTAssertThrowsError(try vault.unlockNoteWithBiometrics(noteId: privateNote.id))
        XCTAssertThrowsError(try vault.unlockNoteWithPasscode(noteId: privateNote.id, passcode: "松风明月88"))
        _ = try vault.unlockNoteWithPasscode(noteId: privateNote.id, passcode: "NewPass#99")
        XCTAssertFalse(vault.isNoteLockedEffective(privateNote.id))

        // Remove note lock -> wrong passcode rejected, right passcode permanently removes lock & restores excerpt
        XCTAssertThrowsError(try vault.removeNoteLock(noteId: privateNote.id, passcode: "bad"))
        let unlockedForeverSummary = try vault.removeNoteLock(noteId: privateNote.id, passcode: "NewPass#99")
        XCTAssertFalse(unlockedForeverSummary.noteLocked)
        XCTAssertFalse(unlockedForeverSummary.noteLockBiometric)
        XCTAssertNotEqual(unlockedForeverSummary.excerpt, "已加锁")
        XCTAssertTrue(unlockedForeverSummary.excerpt.contains(secretBodyToken))
        XCTAssertNil(try vault.getNote(noteId: privateNote.id).noteLock)
        XCTAssertFalse(vault.isNoteLockedEffective(privateNote.id))
    }

    // MARK: - 5. Cross-Device Sync Roundtrip Preserves `noteLock` & Starts Locked on Receiver

    func testV420CrossDeviceSyncPreservesNoteLockAndStartsLockedOnReceiver() throws {
        let tmpDir = try makeTempDir("v420-sync-lock")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let senderVault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("sender", isDirectory: true),
            appVersion: "4.2.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        let receiverVault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("receiver", isDirectory: true),
            appVersion: "4.2.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try senderVault.initVault(mode: "local")
        _ = try receiverVault.initVault(mode: "local")

        let stageDir = tmpDir.appendingPathComponent("parcel-stage", isDirectory: true)
        let syncSecret = "CROSS_DEVICE_PRIVATE_PAYLOAD_4200"
        let syncPasscode = "跨端隐私锁#2026"

        let created = try senderVault.createNote(
            type: "text",
            title: "跨端加密私密笔记",
            tags: ["同步测试"],
            content: [
                "markdown": .string("机密同步正文：\(syncSecret)"),
                "html": .string("<p>机密同步正文：\(syncSecret)</p>"),
                "embeds": .array([]),
            ]
        )
        _ = try senderVault.setNoteLock(
            noteId: created.id,
            passcode: syncPasscode,
            biometricAllowed: true
        )

        let senderNote = try senderVault.getNote(noteId: created.id)
        XCTAssertNotNil(senderNote.noteLock)
        let senderId = String(repeating: "a", count: 32)
        let (parcelIn1, meta1) = try NoteParcelCodec.encodeParcel(
            note: senderNote,
            ocrText: "",
            originDeviceId: senderId,
            vault: senderVault
        )
        _ = try senderVault.recordNoteSynced(
            noteId: senderNote.id,
            peerId: String(repeating: "b", count: 32),
            syncedHash: meta1.contentHash,
            syncedRev: meta1.rev
        )

        let received1 = try materializeV420ReceivedParcel(
            from: parcelIn1,
            senderId: senderId,
            stageRoot: stageDir
        )
        let importRes1 = try XCTUnwrap(NoteParcelCodec.importReceivedParcel(received1, into: receiverVault))
        XCTAssertEqual(importRes1.action, "created")
        XCTAssertEqual(importRes1.note.noteLock, senderNote.noteLock)
        XCTAssertTrue(importRes1.summary.noteLocked)
        XCTAssertEqual(importRes1.summary.excerpt, "已加锁")

        // Receiver MUST start locked in session & isolate FTS5 search
        XCTAssertTrue(receiverVault.isNoteLockedEffective(created.id))
        XCTAssertTrue(try receiverVault.searchNotes(query: syncSecret).isEmpty)
        let recvTitleHits = try receiverVault.searchNotes(query: "跨端加密私密笔记")
        XCTAssertEqual(recvTitleHits.map(\.summary.id), [created.id])
        XCTAssertEqual(recvTitleHits.first?.snippet, "已加锁")

        // Receiver unlocks with the exact same passcode
        XCTAssertThrowsError(try receiverVault.unlockNoteWithPasscode(noteId: created.id, passcode: "wrong"))
        let receiverUnlocked = try receiverVault.unlockNoteWithPasscode(noteId: created.id, passcode: syncPasscode)
        XCTAssertFalse(receiverVault.isNoteLockedEffective(created.id))
        XCTAssertTrue((receiverUnlocked.content["markdown"]?.stringValue ?? "").contains(syncSecret))
        XCTAssertEqual(try receiverVault.searchNotes(query: syncSecret).map(\.summary.id), [created.id])

        // Sender rotates passcode -> fast-forward sync to receiver MUST update verifier and immediately relock receiver!
        let rotatedPasscode = "RotatedLock#8899"
        _ = try senderVault.setNoteLock(
            noteId: created.id,
            passcode: rotatedPasscode,
            biometricAllowed: false,
            currentPasscode: syncPasscode
        )
        let senderRotated = try senderVault.getNote(noteId: created.id)
        let (parcelIn2, _) = try NoteParcelCodec.encodeParcel(
            note: senderRotated,
            ocrText: "",
            originDeviceId: senderId,
            vault: senderVault
        )
        let received2 = try materializeV420ReceivedParcel(
            from: parcelIn2,
            senderId: senderId,
            stageRoot: stageDir
        )
        let importRes2 = try XCTUnwrap(NoteParcelCodec.importReceivedParcel(received2, into: receiverVault))
        XCTAssertEqual(importRes2.action, "updated")
        XCTAssertTrue(receiverVault.isNoteLockedEffective(created.id))
        XCTAssertTrue(try receiverVault.searchNotes(query: syncSecret).isEmpty)
        XCTAssertThrowsError(try receiverVault.unlockNoteWithPasscode(noteId: created.id, passcode: syncPasscode))
        _ = try receiverVault.unlockNoteWithPasscode(noteId: created.id, passcode: rotatedPasscode)
        XCTAssertFalse(receiverVault.isNoteLockedEffective(created.id))
    }
}
