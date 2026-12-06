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
    func testV300LtsHardeningSuite() async throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 10a. Version & XcodeGen project metadata alignment (`VERSION` == `MARKETING_VERSION`)
        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let verParts = verStr.split(separator: ".").compactMap { Int($0) }
        XCTAssertEqual(verParts.count, 3)
        let expectedBuildNum = verParts[0] * 10000 + verParts[1] * 100 + verParts[2]
        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"\(verStr)\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"\(expectedBuildNum)\""))

        // 10a-1b. Inline body blocks round-trip without exposing raw `asset://` tags in text segments
        let inlineAid1 = "e988dc8c253f70e6a966586737944376a431bfab19456751fd8ad08702b927fe"
        let inlineAid2 = "7bbe294136a0c06097d5a518d976c9db29170617f0ea7643f10a56d2286017bb"
        let roundTripCases = [
            "",
            "纯文本段落\n第二行",
            "![图片](asset://\(inlineAid1))",
            "第一段\n![图片](asset://\(inlineAid1))",
            "![图片](asset://\(inlineAid1))\n第二段",
            "第一段\n![图片](asset://\(inlineAid1))\n第二段",
            "第一段\n\n![图片](asset://\(inlineAid1))\n\n第二段",
            "![图片](asset://\(inlineAid1))\n![图片](asset://\(inlineAid2))",
        ]
        for mdCase in roundTripCases {
            let parsedBlocks = NoteCodec.parseBodyBlocks(markdown: mdCase)
            if case .text = parsedBlocks.first {} else { XCTFail("First block must be .text") }
            if case .text = parsedBlocks.last {} else { XCTFail("Last block must be .text") }
            for blk in parsedBlocks {
                if case .text(let s) = blk {
                    XCTAssertFalse(s.contains("asset://"), "Raw asset:// URI leaked into .text block: \(s)")
                }
            }
            XCTAssertEqual(NoteCodec.serializeBodyBlocks(parsedBlocks), mdCase)
        }
        let charCheckBlocks = NoteCodec.parseBodyBlocks(markdown: "课堂笔记\n![图片](asset://\(inlineAid1))\n重点整理")
        XCTAssertEqual(NoteCodec.countVisibleBodyChars(charCheckBlocks), 8)

        // 10a-2. Linked diagrams separation & legacy `runnote://note/undefined` auto-cleanup
        let sampleAid = "7bbe294136a0c06097d5a518d976c9db29170617f0ea7643f10a56d2286017bb"
        let pollutedContent: [String: JSONValue] = [
            "markdown": .string("![图片](asset://\(sampleAid))\n## 关联图示\n\n- [未命名图示](runnote://note/undefined) (undefined)\n"),
            "html": .string(tb64("PHA+PGltZyBkYXRhLWFzc2V0LWlkPSI=") + sampleAid + tb64("IiAvPjwvcD48aDI+5YWz6IGU5Zu+56S6PC9oMj48dWw+PGxpPlvmnKrlkb3lkI3lm77npLpdKHJ1bm5vdGU6Ly9ub3RlL3VuZGVmaW5lZCkgKHVuZGVmaW5lZCk8L2xpPjwvdWw+")),
            "embeds": .array([
                .object(["assetId": .string(sampleAid), "mime": .string("image/jpeg"), "name": .string("image")])
            ]),
        ]
        let sanitizedPolluted = NoteCodec.sanitizeTextNoteContent(pollutedContent)
        XCTAssertEqual(sanitizedPolluted["embeds"]?.arrayValue?.count, 0)
        XCTAssertFalse(sanitizedPolluted["markdown"]?.stringValue?.contains("runnote://note/undefined") ?? true)
        XCTAssertTrue(sanitizedPolluted["markdown"]?.stringValue?.contains("asset://\(sampleAid)") ?? false)

        let realDiagramContent: [String: JSONValue] = [
            "markdown": .string("正文"),
            "html": .string(tb64("PHA+5q2j5paHPC9wPg==")),
            "embeds": .array([
                .object([
                    "id": .string("emb-1"),
                    "sourceNoteId": .string("topo-01"),
                    "type": .string("topology"),
                    "title": .string("核心网络"),
                    "assetId": .string(sampleAid),
                ])
            ]),
        ]
        let parsedDiags = NoteCodec.extractLinkedDiagrams(content: realDiagramContent)
        XCTAssertEqual(parsedDiags.count, 1)
        XCTAssertEqual(parsedDiags[0].sourceNoteId, "topo-01")
        XCTAssertEqual(parsedDiags[0].title, "核心网络")
        XCTAssertTrue(NoteCodec.extractTextEmbeds(content: realDiagramContent, markdown: "正文").isEmpty)

        // 10b. P0 `LanScanner.parseHttpBanner` Unicode case-folding `String.Index` safety (`İ` 2B -> combining-dot 3B)
        let trickyHtml = tb64("SFRUUC8xLjEgMjAwIE9LDQpYLUJhbm5lcjogxLDEsMSwxLDEsMSwDQoNCjxodG1sPjxoZWFkPjxUSVRMRSBsYW5nPSJ0ciI+T3BlbldydCDnvZHlhbMgxLAxPC9USVRMRT48L2hlYWQ+PC9odG1sPg==")
        let parsedBanner = LanScanner.parseHttpBanner(trickyHtml)
        XCTAssertEqual(parsedBanner.title, "OpenWrt 网关 İ1")
        XCTAssertEqual(parsedBanner.vendor, "OpenWrt")

        // 10c. P0 `OcrClient` astronomical `server_time` / `Int64` overflow guard & `AutoIndexSerialQueue` cancellation
        XCTAssertNil(OcrClient.extractServerTime(body: Data(#"{"server_time":1e30}"#.utf8), headerValue: "9e50"))
        let validFallbackTs = OcrClient.extractServerTime(body: Data(#"{"server_time":-999}"#.utf8), headerValue: "1765500500")
        XCTAssertEqual(validFallbackTs ?? 0, 1_765_500_500.0, accuracy: 0.01)
        XCTAssertEqual(OcrClient.clampClockOffset(1e100), OcrClient.maxClockOffsetSec, accuracy: 0.001)
        XCTAssertEqual(OcrClient.clampClockOffset(.infinity), 0.0, accuracy: 0.001)
        let clampedSafeTs = OcrClient.safeTimestampInt64(nowWall: 1_765_500_000.0, offsetSec: 1e100)
        XCTAssertEqual(clampedSafeTs, 1_765_586_400)

        let serialQueue = OcrClient.AutoIndexSerialQueue()
        let tracker = TestQueueTracker()
        let gate = TestQueueGate()
        let job1 = Task {
            await serialQueue.enqueue {
                await tracker.record(1)
                await gate.markStarted()
                await gate.waitRelease()
                return OcrClient.RecognizeResult(ok: true, text: "one")
            }
        }
        await gate.waitStarted()
        let job2 = Task {
            await serialQueue.enqueue {
                await tracker.record(2)
                return OcrClient.RecognizeResult(ok: true, text: "two")
            }
        }
        try await Task.sleep(nanoseconds: 25_000_000)
        let job3 = Task {
            await serialQueue.enqueue {
                await tracker.record(3)
                return OcrClient.RecognizeResult(ok: true, text: "three")
            }
        }
        try await Task.sleep(nanoseconds: 25_000_000)
        job2.cancel()
        await gate.release()

        let r1 = await job1.value
        let r2 = await job2.value
        let r3 = await job3.value
        let ranOrder = await tracker.items()
        XCTAssertTrue(r1.ok)
        XCTAssertFalse(r2.ok)
        XCTAssertEqual(r2.code, "CANCELLED")
        XCTAssertTrue(r3.ok)
        XCTAssertEqual(ranOrder, [1, 3])

        // 10d. P1 `ReceivedParcel` cleartext temp cleanup + note-first validation (zero orphan `.rna` on bad parcel)
        let rootTmp = try makeTempDir("v300-suite")
        defer { try? FileManager.default.removeItem(at: rootTmp) }

        let vaultDir = rootTmp.appendingPathComponent("vaultA", isDirectory: true)
        let vault = VaultManager(dataDir: vaultDir, argon2MemoryCost: 8192, argon2Iterations: 1, argon2Lanes: 1)
        _ = try vault.initVault(mode: "local")

        let badMsgDir = rootTmp.appendingPathComponent("synctool-tmp-test/badmsg00112233445566778899aabbcc", isDirectory: true)
        try FileManager.default.createDirectory(at: badMsgDir, withIntermediateDirectories: true)
        let badJsonBytes = Data("{broken-json".utf8)
        let badJsonFile = badMsgDir.appendingPathComponent("part_1.verified")
        try badJsonBytes.write(to: badJsonFile)
        let attachmentBytes = Data("orphan-candidate-bytes".utf8)
        let attachmentFile = badMsgDir.appendingPathComponent("part_2.verified")
        try attachmentBytes.write(to: attachmentFile)

        let badDesc1 = BlobDescriptor(
            partId: 1,
            role: "note",
            name: "note.json",
            mime: "application/json",
            size: Int64(badJsonBytes.count),
            sha256: VaultCrypto.sha256Hex(badJsonBytes),
            key: String(repeating: "A", count: 43)
        )
        let badDesc2 = BlobDescriptor(
            partId: 2,
            role: "asset",
            name: "asset_0.png",
            mime: "image/png",
            size: Int64(attachmentBytes.count),
            sha256: VaultCrypto.sha256Hex(attachmentBytes),
            key: String(repeating: "B", count: 43)
        )
        let badManifest = Manifest(
            msgId: "badmsg00112233445566778899aabbcc",
            appId: "com.yellowdking.runnote",
            schema: "runnote.note.v2",
            createdAt: 1_765_500_000,
            sender: SenderInfo(deviceId: "11111111111111111111111111111111", label: "Peer", platform: "windows"),
            blobs: [badDesc1, badDesc2]
        )
        let badParcel = ReceivedParcel(
            itemId: "it-bad",
            manifest: badManifest,
            blobs: [
                ReceivedBlob(descriptor: badDesc1, safeFileURL: badJsonFile, safeName: "note.json"),
                ReceivedBlob(descriptor: badDesc2, safeFileURL: attachmentFile, safeName: "asset_0.png"),
            ]
        )
        let assetsBefore = (try? FileManager.default.contentsOfDirectory(atPath: vault.assetsDir.path)) ?? []
        let badImported = try NoteParcelCodec.importReceivedParcel(badParcel, into: vault)
        XCTAssertNil(badImported)
        let assetsAfterBad = (try? FileManager.default.contentsOfDirectory(atPath: vault.assetsDir.path)) ?? []
        XCTAssertEqual(assetsAfterBad.count, assetsBefore.count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: badJsonFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachmentFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: badMsgDir.path))

        // Valid parcel imports note + asset AND immediately deletes `part_*.verified` and msgId dir
        let goodMsgDir = rootTmp.appendingPathComponent("synctool-tmp-test/00112233445566778899aabbccddeeff", isDirectory: true)
        try FileManager.default.createDirectory(at: goodMsgDir, withIntermediateDirectories: true)
        let goodAssetId = VaultCrypto.sha256Hex(attachmentBytes)
        let incomingNote = Note(
            id: "synced-v300-note",
            type: "text",
            title: "跨端安全清理测试",
            content: [
                "markdown": .string("正文 ![图](asset://\(goodAssetId))"),
                "html": .string(tb64("PHA+5q2j5paHPC9wPg==")),
                "embeds": .array([]),
            ]
        )
        let goodJsonBytes = Data(try incomingNote.toJSONValue().toJSONString().utf8)
        let goodJsonFile = goodMsgDir.appendingPathComponent("part_1.verified")
        let goodAttFile = goodMsgDir.appendingPathComponent("part_2.verified")
        try goodJsonBytes.write(to: goodJsonFile)
        try attachmentBytes.write(to: goodAttFile)

        let goodDesc1 = BlobDescriptor(
            partId: 1,
            role: "note",
            name: "note.json",
            mime: "application/json",
            size: Int64(goodJsonBytes.count),
            sha256: VaultCrypto.sha256Hex(goodJsonBytes),
            key: String(repeating: "A", count: 43)
        )
        let goodDesc2 = BlobDescriptor(
            partId: 2,
            role: "asset",
            name: "asset_0.png",
            mime: "image/png",
            size: Int64(attachmentBytes.count),
            sha256: goodAssetId,
            key: String(repeating: "B", count: 43)
        )
        let goodManifest = Manifest(
            msgId: "00112233445566778899aabbccddeeff",
            appId: "com.yellowdking.runnote",
            schema: "runnote.note.v2",
            createdAt: 1_765_500_010,
            sender: SenderInfo(deviceId: "11111111111111111111111111111111", label: "Peer", platform: "windows"),
            blobs: [goodDesc1, goodDesc2]
        )
        let goodParcel = ReceivedParcel(
            itemId: "it-good",
            manifest: goodManifest,
            blobs: [
                ReceivedBlob(descriptor: goodDesc1, safeFileURL: goodJsonFile, safeName: "note.json"),
                ReceivedBlob(descriptor: goodDesc2, safeFileURL: goodAttFile, safeName: "asset_0.png"),
            ]
        )
        let goodImported = try NoteParcelCodec.importReceivedParcel(goodParcel, into: vault)
        XCTAssertNotNil(goodImported)
        XCTAssertFalse(FileManager.default.fileExists(atPath: goodJsonFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: goodAttFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: goodMsgDir.path))
        XCTAssertEqual(try vault.getAssetBytes(assetId: goodAssetId).data, attachmentBytes)

        // 10e. P1 `SyncBridge.runCancellableRoom` token guard + `pingRelayDraft` + `VaultSyncKeyStore` `stateEpoch`
        let bridge = SyncBridge(vault: vault, tempDir: rootTmp.appendingPathComponent("bridge-tmp", isDirectory: true))
        let invalidDraftPing = await bridge.pingRelayDraft(rawUri: "https://not-a-synctool-uri.example")
        XCTAssertFalse(invalidDraftPing.ok)
        XCTAssertEqual(invalidDraftPing.error, "链接格式不正确")

        let roomA = Task<String, Error> {
            try await bridge.runCancellableRoomForTesting {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return "A"
            }
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(bridge.hasActiveRoomSession)

        let roomB = Task<String, Error> {
            try await bridge.runCancellableRoomForTesting {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return "B"
            }
        }
        // Wait for Room A cancellation & `defer` exit — Room B's `hasActiveRoomSession` MUST remain `true`!
        var roomACancelled = false
        do {
            _ = try await roomA.value
        } catch is CancellationError {
            roomACancelled = true
        }
        XCTAssertTrue(roomACancelled)
        try await Task.sleep(nanoseconds: 25_000_000)
        XCTAssertTrue(bridge.hasActiveRoomSession)

        bridge.cancelActiveRoom()
        var roomBCancelled = false
        do {
            _ = try await roomB.value
        } catch is CancellationError {
            roomBCancelled = true
        }
        XCTAssertTrue(roomBCancelled)
        XCTAssertFalse(bridge.hasActiveRoomSession)

        // Verify `VaultSyncKeyStore` `stateEpoch` reload & `wipeMemory(upToEpoch:)` race protection
        let ks = VaultSyncKeyStore(vault: vault)
        let epochBefore = vault.stateEpoch
        try await ks.setLocalLabel("初始设备名")
        let lbl1 = try await ks.getLocalLabel()
        XCTAssertEqual(lbl1, "初始设备名")

        // Simulate stale `wipeMemory` from an earlier epoch arriving after a newer unlock epoch
        if epochBefore > 1 {
            await ks.wipeMemory(upToEpoch: epochBefore - 1)
            let lblStill = try await ks.getLocalLabel()
            XCTAssertEqual(lblStill, "初始设备名")
        }

        // Streaming `.rnbak` file export + atomic rollback-safe `restoreBackupData` + Unicode snippet + `.tmp` sweep
        let staleTmp = vault.notesDir.appendingPathComponent(".orphan.deadbeef.tmp")
        try Data("stale".utf8).write(to: staleTmp)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleTmp.path))
        VaultCrypto.sweepStaleTempFiles(in: [vault.dataDir], maxAgeSec: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleTmp.path))

        let snip = vault.extractSnippet(source: "前缀 İİİİİ 关键命中词RunNote 后缀文本", term: "runnote", fallback: "fallback")
        XCTAssertTrue(snip.contains("关键命中词RunNote"))

        let bakFile = rootTmp.appendingPathComponent("streamed.rnbak")
        let exportedCount = try vault.exportBackup(to: bakFile)
        XCTAssertGreaterThanOrEqual(exportedCount, 4)

        // Attempting to restore a corrupt `.rnbak` into `vault` MUST roll back cleanly and preserve all existing notes!
        let countBeforeCorrupt = try vault.listNotes().count
        XCTAssertThrowsError(try vault.restoreBackupData(Data("not-a-valid-zip-archive".utf8)))
        XCTAssertEqual(try vault.listNotes().count, countBeforeCorrupt)
        XCTAssertEqual(try vault.getNote(noteId: "synced-v300-note").title, "跨端安全清理测试")

        // Cumulative uncompressed cap (`extractAll`) blocks zip-bomb amplification
        let validArchiveBytes = try Data(contentsOf: bakFile)
        XCTAssertThrowsError(try MinimalZipArchive.extractAll(from: validArchiveBytes, maxTotalUncompressedBytes: 32))

        // Restore streamed `.rnbak` into a fresh vault and verify full fidelity + `stateEpoch` bump
        let restoredDir = rootTmp.appendingPathComponent("vaultRestored", isDirectory: true)
        let restoredVault = VaultManager(dataDir: restoredDir)
        let epoch0 = restoredVault.stateEpoch
        let restoreRes = try restoredVault.restoreBackup(from: bakFile)
        XCTAssertFalse(restoreRes.needsUnlock)
        XCTAssertGreaterThan(restoredVault.stateEpoch, epoch0)
        XCTAssertEqual(try restoredVault.getNote(noteId: "synced-v300-note").title, "跨端安全清理测试")

        // v3.1.0 / v3.4.3 CN official relay unsealing & passcode check + default `.builtin` disabled
        let cnHost = ["62", "234", "66", "51"].joined(separator: ".")
        let cnCode = String([Character("1"), "0", "0", "1", "x", "x", "b", "o", "x"])
        let cnUri = SyncBridge.unsealCnBuiltinRelayUri()
        let defUri = SyncBridge.unsealBuiltinRelayUri()
        XCTAssertEqual(defUri, "")
        XCTAssertTrue(SyncBridge.hasBuiltinRelay)
        XCTAssertTrue(cnUri.hasPrefix("synctool://relay?v=1&u=https%3A%2F%2F\(cnHost)%3A36125"))
        XCTAssertNotEqual(cnUri, defUri)
        XCTAssertFalse(SyncBridge.redactSecrets("connect \(cnHost):36125").contains(cnHost))
        XCTAssertTrue(SyncBridge.verifyCnRelayPasscode(cnCode))
        XCTAssertFalse(SyncBridge.verifyCnRelayPasscode("invalid"))

        let wrapAid = String(repeating: "c", count: 64)
        let wrapMd = "导语\n![图片|w=48,wrap=left](asset://\(wrapAid))\n正文环绕"
        let wrapBlocks = NoteCodec.parseBodyBlocks(markdown: wrapMd)
        XCTAssertEqual(NoteCodec.serializeBodyBlocks(wrapBlocks), wrapMd)
        let wrapHtml = NoteCodec.markdownToHtml("![图片|w=48,wrap=right](asset://\(wrapAid))")
        XCTAssertTrue(wrapHtml.contains("data-width=\"48\""))
        XCTAssertTrue(wrapHtml.contains("data-wrap=\"right\""))
        XCTAssertEqual(NoteCodec.htmlToMarkdown(wrapHtml), "![image|w=48,wrap=right](asset://\(wrapAid))")

        // v3.2.0 VoiceClient VHP-v1 primitives, voice notes, timestamped annotations & inline voice blocks
        let expectedVoiceIp = ["43", "155", "231", "14"].joined(separator: ".")
        let unsealedVoice = VoiceClient.unsealBuiltinEndpoint()
        XCTAssertEqual(unsealedVoice.host, expectedVoiceIp)
        XCTAssertEqual(unsealedVoice.port, 18630)
        XCTAssertFalse(VoiceClient.redactBuiltinVoice("http://\(expectedVoiceIp):18630/v1").contains(expectedVoiceIp))
        let proof = VoiceClient.computeHandshakeProof(timestamp: 1_765_500_000, clientNonce: "00112233445566778899aabbccddeeff")
        XCTAssertEqual(proof.count, 64)
        let skey = VoiceClient.deriveSessionKey(clientNonce: "0011", serverNonce: "2233")
        let sig = VoiceClient.signRequest(sessionKey: skey, ts: 1_765_500_005, nonce: "aabbcc", method: "POST", pathWithQuery: "/v1/translate", body: Data("{}".utf8))
        XCTAssertEqual(sig.count, 64)

        let voiceBlockMd = "纪要\n![语音](voice://vc-test01)\n后续行动"
        let parsedVoiceBlocks = NoteCodec.parseBodyBlocks(markdown: voiceBlockMd)
        XCTAssertEqual(parsedVoiceBlocks.count, 3)
        if case .voice(let vid) = parsedVoiceBlocks[1] {
            XCTAssertEqual(vid, "vc-test01")
        } else {
            XCTFail("Expected .voice block")
        }
        XCTAssertEqual(NoteCodec.serializeBodyBlocks(parsedVoiceBlocks), voiceBlockMd)
        let vHtml = NoteCodec.markdownToHtml(voiceBlockMd)
        XCTAssertTrue(vHtml.contains("data-voice-id=\"vc-test01\""))
        XCTAssertEqual(NoteCodec.htmlToMarkdown(vHtml), "纪要\n\n![语音](voice://vc-test01)\n\n后续行动")

        let rawM4a = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41, 0x20])
        let savedAudio = try restoredVault.saveAsset(rawBytes: rawM4a, mime: "audio/mp4", transcodeIfNeeded: true)
        XCTAssertEqual(savedAudio.mime, "audio/mp4")
        XCTAssertEqual(try restoredVault.getAssetBytes(assetId: savedAudio.assetId).data, rawM4a)

        let vNote = Note(
            id: "voice-v320-1",
            type: "voice",
            title: "全天峰会录音",
            content: encodeVoiceNoteContent(
                VoiceClipData(
                    id: "voice",
                    title: "全天峰会录音",
                    segments: [VoiceSegment(assetId: savedAudio.assetId, mime: "audio/mp4", durationMs: 600_000)],
                    durationMs: 600_000,
                    transcript: "确认跨语种翻译方案",
                    annotations: [VoiceAnnotation(id: "ann-1", timestampMs: 95_000, text: "重点讨论")]
                )
            )
        )
        XCTAssertEqual(NoteParcelCodec.collectNoteAssetIds(vNote), [savedAudio.assetId])
        let (vSearch, _) = NoteCodec.extractSearchAndExcerpt(vNote)
        XCTAssertTrue(vSearch.contains("重点讨论"))
        XCTAssertTrue(vSearch.contains("确认跨语种翻译方案"))
        XCTAssertTrue(NoteCodec.exportNoteAsMarkdown(vNote).contains("[01:35]"))

        // v3.3.0 Video (<60s) -> Animated GIF adaptive plan & Vault GIF passthrough
        let plan8s = try VideoGifConverter.computeAdaptivePlan(width: 1920, height: 1080, durationSec: 8.0)
        XCTAssertEqual(plan8s.outWidth, 480)
        XCTAssertEqual(plan8s.outHeight, 270)
        XCTAssertEqual(plan8s.frameCount, 80)

        let plan58s = try VideoGifConverter.computeAdaptivePlan(width: 1080, height: 1920, durationSec: 58.0)
        XCTAssertEqual(plan58s.outHeight, 360)
        XCTAssertTrue((2...240).contains(plan58s.frameCount))

        XCTAssertThrowsError(try VideoGifConverter.computeAdaptivePlan(width: 1280, height: 720, durationSec: 60.0)) { err in
            XCTAssertTrue(err.localizedDescription.contains("60"))
        }

        let sampleGif = Data("GIF89a".utf8) + Data([0x02, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x3B])
        XCTAssertTrue(ImageTranscoder.isGifBytes(sampleGif))
        let savedGif = try restoredVault.saveAsset(rawBytes: sampleGif, mime: "image/jpeg", transcodeIfNeeded: true)
        XCTAssertEqual(savedGif.mime, "image/gif")
        XCTAssertEqual(try restoredVault.getAssetBytes(assetId: savedGif.assetId).data, sampleGif)

        // v3.3.1 Linear image resize math (global coordinates + frozen container reference)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 100, totalDeltaGlobalWidth: -36.0, frozenFullWidth: 360.0), 90)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 100, totalDeltaGlobalWidth: -108.0, frozenFullWidth: 360.0), 70)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 100, totalDeltaGlobalWidth: -320.0, frozenFullWidth: 360.0), 20)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 45, totalDeltaGlobalWidth: -36.0, frozenFullWidth: 360.0, wrapMode: "right"), 55)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 45, totalDeltaGlobalWidth: 36.0, frozenFullWidth: 360.0, wrapMode: "right"), 35)

        // v3.4.0 OfficeCodec (.docx / .xlsx / .pptx) & inline doc:// block round-trip
        let docxRaw = try OfficeCodec.buildDocxBytes("# 方案标题\n\n第一段说明\n\n| 模块 | 进度 |\n| --- | --- |\n| 核心库 | 100% |")
        let parsedDocx = try OfficeCodec.parseBytes(docxRaw, fileName: "方案.docx", mime: OfficeCodec.docxMime)
        XCTAssertTrue(parsedDocx.editable)
        XCTAssertEqual(parsedDocx.docKind, "doc")
        XCTAssertTrue(parsedDocx.blocks.contains(where: { $0.type == "h1" && $0.text == "方案标题" }))
        XCTAssertTrue(parsedDocx.blocks.contains(where: { $0.type == "table" && $0.rows.count == 2 }))

        let xlsxRaw = try OfficeCodec.buildXlsxBytes([
            OfficeSheetData(name: "预算表", rows: [["科目", "金额"], ["服务器", "3600"]]),
            OfficeSheetData(name: "进度", rows: [["阶段", "状态"], ["v3.4", "完成"]]),
        ])
        let parsedXlsx = try OfficeCodec.parseBytes(xlsxRaw, fileName: "预算.xlsx", mime: OfficeCodec.xlsxMime)
        XCTAssertEqual(parsedXlsx.docKind, "sheet")
        XCTAssertEqual(parsedXlsx.sheets.count, 2)
        XCTAssertEqual(parsedXlsx.sheets[0].rows[1], ["服务器", "3600"])

        let pptxRaw = try OfficeCodec.buildPptxBytes([
            OfficeSlideData(title: "季度总结", body: "目标达成\n下阶段计划"),
            OfficeSlideData(title: "致谢", body: "Q&A"),
        ])
        let parsedPptx = try OfficeCodec.parseBytes(pptxRaw, fileName: "总结.pptx", mime: OfficeCodec.pptxMime)
        XCTAssertEqual(parsedPptx.docKind, "ppt")
        XCTAssertEqual(parsedPptx.slides.count, 2)
        XCTAssertEqual(parsedPptx.slides[0].title, "季度总结")

        let savedDocAsset = try restoredVault.saveAsset(rawBytes: xlsxRaw, mime: OfficeCodec.xlsxMime, transcodeIfNeeded: true)
        XCTAssertEqual(savedDocAsset.mime, OfficeCodec.xlsxMime)
        XCTAssertEqual(try restoredVault.getAssetBytes(assetId: savedDocAsset.assetId).data, xlsxRaw)

        let docBlockMd = "前文\n![文档](doc://doc-test01)\n后文"
        let docBlocks = NoteCodec.parseBodyBlocks(markdown: docBlockMd)
        XCTAssertEqual(docBlocks.count, 3)
        if case .doc(let did) = docBlocks[1] {
            XCTAssertEqual(did, "doc-test01")
        } else {
            XCTFail("Expected .doc block at index 1")
        }
        XCTAssertEqual(NoteCodec.serializeBodyBlocks(docBlocks), docBlockMd)
        let docHtml = NoteCodec.markdownToHtml(docBlockMd)
        XCTAssertTrue(docHtml.contains("data-doc-id=\"doc-test01\""))
        XCTAssertEqual(NoteCodec.htmlToMarkdown(docHtml), "前文\n\n![文档](doc://doc-test01)\n\n后文")

        // v3.4.3 Default `builtin` OCR & Sync relay disabled (`默认不通，测试也不通`) + `builtin_cn` mode persistence
        let defaultOcrCfg = OcrConfig()
        XCTAssertEqual(defaultOcrCfg.mode, "builtin")
        XCTAssertFalse(defaultOcrCfg.configured)
        XCTAssertEqual(defaultOcrCfg.statusText, "官方中继")

        let cnOcrCfg = OcrConfig(mode: "builtin_cn")
        XCTAssertEqual(cnOcrCfg.mode, "builtin_cn")
        XCTAssertEqual(cnOcrCfg.configured, OcrClient.hasBuiltinOcr)
        XCTAssertEqual(cnOcrCfg.statusText, "真·官方中继")

        let emptyCustomOcrCfg = OcrConfig(mode: "custom", host: "")
        XCTAssertFalse(emptyCustomOcrCfg.configured)
        XCTAssertEqual(emptyCustomOcrCfg.statusText, "未配置自定义中继")

        let validCustomOcrCfg = OcrConfig(mode: "custom", host: "127.0.0.1", port: 18620)
        XCTAssertTrue(validCustomOcrCfg.configured)
        XCTAssertEqual(validCustomOcrCfg.statusText, "自定义中继")

        let savedCnOcr = try restoredVault.saveOcrConfig(host: "", port: 18620, autoIndex: false, mode: "builtin_cn")
        XCTAssertEqual(savedCnOcr.mode, "builtin_cn")
        XCTAssertFalse(savedCnOcr.autoIndex)
        XCTAssertTrue(savedCnOcr.configured)
        XCTAssertEqual(try restoredVault.getConfig().ocr.mode, "builtin_cn")
        let resetDefOcr = try restoredVault.saveOcrConfig(host: "", port: 18620, autoIndex: true, mode: "builtin")
        XCTAssertEqual(resetDefOcr.mode, "builtin")
        XCTAssertFalse(resetDefOcr.configured)

        let ocrPingDefault = await OcrClient.ping(mode: "builtin")
        XCTAssertFalse(ocrPingDefault.ok)
        XCTAssertEqual(ocrPingDefault.error, "连接失败")
        let ocrPingDefaultCfg = await OcrClient.ping(config: OcrConfig(mode: "builtin", host: "127.0.0.1", port: 18620))
        XCTAssertFalse(ocrPingDefaultCfg.ok)
        XCTAssertEqual(ocrPingDefaultCfg.error, "连接失败")
        let ocrRecDefault = await OcrClient.recognize(imageBytes: Data([0x89, 0x50]), mime: "image/png", config: defaultOcrCfg)
        XCTAssertFalse(ocrRecDefault.ok)
        XCTAssertEqual(ocrRecDefault.error, "连接失败")
        let ocrAutoDefault = await OcrClient.enqueueAutoIndex(imageBytes: Data([0x89, 0x50]), mime: "image/png", config: defaultOcrCfg)
        XCTAssertFalse(ocrAutoDefault.ok)
        XCTAssertEqual(ocrAutoDefault.error, "连接失败")
        let ocrZonesDefault = await OcrClient.recognizeZonesBatch(
            payloadBytes: Data("%PDF-1.7\n".utf8),
            mime: "application/pdf",
            config: defaultOcrCfg,
            main: .defaultMain,
            header: nil,
            footer: nil
        )
        XCTAssertFalse(ocrZonesDefault.ok)
        XCTAssertEqual(ocrZonesDefault.error, "连接失败")
        let ocrCapsDefault = await OcrClient.fetchCapabilities(config: defaultOcrCfg)
        XCTAssertTrue(ocrCapsDefault.isEmpty)

        let defRelaySt = await bridge.getRelayStatus()
        XCTAssertEqual(defRelaySt.mode, .builtin)
        XCTAssertFalse(defRelaySt.configured)
        XCTAssertTrue(defRelaySt.hasBuiltin)
        XCTAssertEqual(defRelaySt.statusText, "官方中继")

        let syncPingDefault = await bridge.ping()
        XCTAssertFalse(syncPingDefault.ok)
        XCTAssertEqual(syncPingDefault.error, "连接失败")

        let useDefaultRes = await bridge.useDefaultRelay(deviceLabel: "测试设备")
        XCTAssertTrue(useDefaultRes.ok)
        XCTAssertEqual(useDefaultRes.latencyMs, 0)
        XCTAssertEqual(useDefaultRes.statusText, "官方中继")

        var pullBlockedErr = ""
        do {
            _ = try await bridge.pullAllInbox()
        } catch {
            pullBlockedErr = error.localizedDescription
        }
        XCTAssertEqual(pullBlockedErr, "连接失败")

        var smartBlockedErr = ""
        do {
            _ = try await bridge.acceptSmartInput(
                rawInput: "synctool://pair?r=ABCD2345&m=1&p=pair&v=1&u=https%3A%2F%2F127.0.0.1%3A54843&exp=1990000000#s=0123456789abcdef012345"
            )
        } catch {
            smartBlockedErr = error.localizedDescription
        }
        XCTAssertEqual(smartBlockedErr, "连接失败")

        // v3.4.4 Default `builtin` Voice & Translation relay disabled (`默认不通，测试也不通`) + `builtin_cn` mode persistence
        let defaultVoiceCfg = VoiceConfig()
        XCTAssertEqual(defaultVoiceCfg.mode, "builtin")
        XCTAssertFalse(defaultVoiceCfg.configured)
        XCTAssertEqual(defaultVoiceCfg.statusText, "官方中继")

        let cnVoiceCfg = VoiceConfig(mode: "builtin_cn")
        XCTAssertEqual(cnVoiceCfg.mode, "builtin_cn")
        XCTAssertEqual(cnVoiceCfg.configured, VoiceClient.hasBuiltinVoice)
        XCTAssertEqual(cnVoiceCfg.statusText, "真·官方中继")

        let emptyCustomVoiceCfg = VoiceConfig(mode: "custom", host: "")
        XCTAssertFalse(emptyCustomVoiceCfg.configured)
        XCTAssertEqual(emptyCustomVoiceCfg.statusText, "未配置自定义中继")

        let validCustomVoiceCfg = VoiceConfig(mode: "custom", host: "127.0.0.1", port: 18630)
        XCTAssertTrue(validCustomVoiceCfg.configured)
        XCTAssertEqual(validCustomVoiceCfg.statusText, "自定义中继")

        let savedCnVoice = try restoredVault.saveVoiceConfig(host: "", port: 18630, mode: "builtin_cn")
        XCTAssertEqual(savedCnVoice.mode, "builtin_cn")
        XCTAssertTrue(savedCnVoice.configured)
        XCTAssertEqual(try restoredVault.getConfig().voice.mode, "builtin_cn")
        let resetDefVoice = try restoredVault.saveVoiceConfig(host: "", port: 18630, mode: "builtin")
        XCTAssertEqual(resetDefVoice.mode, "builtin")
        XCTAssertFalse(resetDefVoice.configured)

        let voicePingDefault = await VoiceClient.ping(mode: "builtin")
        XCTAssertFalse(voicePingDefault.ok)
        XCTAssertEqual(voicePingDefault.error, "连接失败")
        let voicePingDefaultCfg = await VoiceClient.ping(config: VoiceConfig(mode: "builtin", host: "127.0.0.1", port: 18630))
        XCTAssertFalse(voicePingDefaultCfg.ok)
        XCTAssertEqual(voicePingDefaultCfg.error, "连接失败")
        let voiceAsrDefault = await VoiceClient.transcribeBytes(audioBytes: Data([0x00, 0x01]), mime: "audio/mp4", config: defaultVoiceCfg)
        XCTAssertFalse(voiceAsrDefault.ok)
        XCTAssertEqual(voiceAsrDefault.error, "连接失败")
        let voiceTransDefault = await VoiceClient.translateText(text: "测试文本", targetLang: "en", config: defaultVoiceCfg)
        XCTAssertFalse(voiceTransDefault.ok)
        XCTAssertEqual(voiceTransDefault.error, "连接失败")
    }
}
