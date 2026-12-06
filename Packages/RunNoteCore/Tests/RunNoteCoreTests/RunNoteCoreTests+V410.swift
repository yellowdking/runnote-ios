import CoreGraphics
import CoreText
import Foundation
import PDFKit
import SyncToolSDK
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {
    // MARK: - Helpers for v4.1.0 Tests

    private func buildV410SamplePdf(page1Text: String, page2Text: String) throws -> Data {
        let out = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: out as CFMutableData))
        var box = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let pdfCtx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ink = try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [0.1, 0.12, 0.11, 1.0]))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 22.0, nil)
        let boxData = Swift.withUnsafeBytes(of: &box) { Data($0) } as CFData
        let pageInfo: [CFString: Any] = [kCGPDFContextMediaBox: boxData]

        for text in [page1Text, page2Text] {
            pdfCtx.beginPDFPage(pageInfo as CFDictionary)
            pdfCtx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            pdfCtx.fill(box)

            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: ink,
            ]
            let attrStr = try XCTUnwrap(
                CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)
            )
            let line = CTLineCreateWithAttributedString(attrStr)
            pdfCtx.textMatrix = .identity
            pdfCtx.textPosition = CGPoint(x: 48.0, y: 740.0)
            CTLineDraw(line, pdfCtx)
            pdfCtx.endPDFPage()
        }

        pdfCtx.closePDF()
        return out as Data
    }

    private func materializeReceivedParcel(
        from input: ParcelInput,
        senderId: String,
        senderLabel: String = "桌面端 Mac",
        senderPlatform: String = "macos",
        stageRoot: URL
    ) throws -> ReceivedParcel {
        let subDir = stageRoot.appendingPathComponent("recv-\(UUID().uuidString.lowercased())", isDirectory: true)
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
            createdAt: 1_765_500_000,
            sender: SenderInfo(deviceId: senderId, label: senderLabel, platform: senderPlatform),
            inlinePayload: input.inlinePayload,
            blobs: descriptors
        )
        _ = try ManifestCodec.validate(manifest)
        return ReceivedParcel(itemId: "item-\(msgId)", manifest: manifest, blobs: receivedBlobs)
    }

    // MARK: - 1. In-Memory SQLite FTS5 Search, Deep Attachment Indexing & Scopes

    func testV410SqliteMemoryFts5CjkPhraseTagOcrVoiceAttachmentsAndScopes() throws {
        let tmpDir = try makeTempDir("v410-fts5-search")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vaultDir = tmpDir.appendingPathComponent("vault", isDirectory: true)
        let vault = VaultManager(
            dataDir: vaultDir,
            appVersion: "4.1.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")
        for seed in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seed.id, permanent: true)
        }

        XCTAssertTrue(vault.ftsEngine.isFts5Active, "SQLite :memory: FTS5 virtual table must be active")

        // Verify tokenizer emits ASCII words + CJK unigrams + adjacent CJK bigrams
        let tokSample = FtsSearchEngine.tokenizeForFts("网关Gateway存储")
        let tokParts = Set(tokSample.split(separator: " ").map(String.init))
        XCTAssertTrue(tokParts.contains("网"))
        XCTAssertTrue(tokParts.contains("关"))
        XCTAssertTrue(tokParts.contains("网关"))
        XCTAssertTrue(tokParts.contains("gateway"))
        XCTAssertTrue(tokParts.contains("存"))
        XCTAssertTrue(tokParts.contains("储"))
        XCTAssertTrue(tokParts.contains("存储"))

        // Note 1: Text note with CJK + English + #tag
        let textNote = try vault.createNote(
            type: "text",
            title: "核心灾备演练纪要",
            tags: ["网络架构", "coreops"],
            content: [
                "markdown": .string("部署零信任分布式网关与 Kubernetes 集群巡检策略，澜沧节点已上线。"),
                "html": .string("<p>部署零信任分布式网关与 Kubernetes 集群巡检策略，澜沧节点已上线。</p>"),
                "embeds": .array([]),
            ]
        )

        // Decoy note with scattered CJK characters (must NOT match phrase "零信任分布式网关")
        _ = try vault.createNote(
            type: "text",
            title: "日常杂记",
            tags: ["杂项"],
            content: [
                "markdown": .string("零散记录：信任团队，分布办公，网关维护，网络架构讨论（未打标签）。"),
                "html": .string("<p>零散记录：信任团队，分布办公，网关维护，网络架构讨论（未打标签）。</p>"),
                "embeds": .array([]),
            ]
        )

        // Note 2: Image OCR note
        let ocrNote = try vault.createNote(
            type: "text",
            title: "机柜铭牌照片",
            content: [
                "markdown": .string("现场拍照留档"),
                "html": .string("<p>现场拍照留档</p>"),
                "embeds": .array([]),
            ]
        )
        _ = try vault.updateNoteOcrText(
            noteId: ocrNote.id,
            ocrText: "白板序列号 SN994810 光模块波长 1310nm 机柜拓扑识别",
            append: false
        )

        // Note 3: Standalone Voice note with transcript, summaryNote, and timestamped markers
        let voiceClip = VoiceClipData(
            id: "voice",
            title: "产品周会录音",
            segments: [],
            durationMs: 95_000,
            transcript: "本季度重点推进离线语音检索引擎与低延迟增量同步",
            transcriptSegments: [
                TranscriptSegment(startMs: 0, endMs: 5000, text: "本季度重点推进离线语音检索引擎与低延迟增量同步")
            ],
            annotations: [
                VoiceAnnotation(id: "mk-1", timestampMs: 18_500, text: "里程碑节点定在周五封版")
            ],
            summaryNote: "会后跟进跨端回归压测"
        )
        let voiceNote = try vault.createNote(
            type: "voice",
            title: "周五研发同步录音",
            tags: ["会议"],
            content: encodeVoiceNoteContent(voiceClip)
        )

        // Note 4: Embedded .docx + .xlsx + .pdf attachments (deep extraction via doc_text_cache.enc)
        let docxBytes = try OfficeCodec.buildDocxBytes("# 采购协议\n\n甲方与乙方确认量子加密专线维保条款及异地双活验收标准。")
        let savedDocx = try vault.saveAsset(rawBytes: docxBytes, mime: OfficeCodec.docxMime, transcodeIfNeeded: false)

        let xlsxBytes = try OfficeCodec.buildXlsxBytes([
            OfficeSheetData(name: "预算明细", rows: [["科目", "编码"], ["边缘算力节点", "BUDGET7721X"]])
        ])
        let savedXlsx = try vault.saveAsset(rawBytes: xlsxBytes, mime: OfficeCodec.xlsxMime, transcodeIfNeeded: false)

        let pdfBytes = try buildV410SamplePdf(
            page1Text: "Confidential Annex Page One",
            page2Text: "DeepPdfTokenV410Omega ZeroPlaintextCheck"
        )
        let savedPdf = try vault.saveAsset(rawBytes: pdfBytes, mime: "application/pdf", transcodeIfNeeded: false)

        let docAtt1 = DocAttachmentData(
            id: "doc-word-1",
            assetId: savedDocx.assetId,
            fileName: "维保协议.docx",
            mime: OfficeCodec.docxMime,
            docKind: "doc",
            sizeBytes: Int64(docxBytes.count)
        )
        let docAtt2 = DocAttachmentData(
            id: "doc-sheet-1",
            assetId: savedXlsx.assetId,
            fileName: "算力预算.xlsx",
            mime: OfficeCodec.xlsxMime,
            docKind: "sheet",
            sizeBytes: Int64(xlsxBytes.count)
        )
        let docAtt3 = DocAttachmentData(
            id: "doc-pdf-1",
            assetId: savedPdf.assetId,
            fileName: "技术附件.pdf",
            mime: "application/pdf",
            docKind: "pdf",
            sizeBytes: Int64(pdfBytes.count),
            pageCount: 2
        )

        let attachMd = "请查阅以下归档附件：\n\n![文档](doc://doc-word-1)\n\n![文档](doc://doc-sheet-1)\n\n![文档](doc://doc-pdf-1)"
        let attachNote = try vault.createNote(
            type: "text",
            title: "年度归档附件汇总",
            content: [
                "markdown": .string(attachMd),
                "html": .string(NoteCodec.markdownToHtml(attachMd)),
                "embeds": .array([]),
                "docAttachments": .array([
                    .object(encodeDocAttachmentJson(docAtt1)),
                    .object(encodeDocAttachmentJson(docAtt2)),
                    .object(encodeDocAttachmentJson(docAtt3)),
                ]),
            ]
        )

        // Trashed note must never be returned by FTS5
        let trashedNote = try vault.createNote(
            type: "text",
            title: "已废弃草稿",
            content: [
                "markdown": .string("包含澜沧与量子加密专线关键字但已在回收站"),
                "html": .string("<p>包含澜沧与量子加密专线关键字但已在回收站</p>"),
                "embeds": .array([]),
            ]
        )
        try vault.deleteNote(noteId: trashedNote.id, permanent: false)

        // 1a. Single-character CJK search ("澜")
        let singleCharHits = try vault.searchNotes(query: "澜")
        XCTAssertEqual(singleCharHits.map(\.summary.id), [textNote.id])

        // 1b. Multi-character CJK phrase search ("零信任分布式网关") — decoy note must NOT match
        let phraseHits = try vault.searchNotes(query: "零信任分布式网关")
        XCTAssertEqual(phraseHits.map(\.summary.id), [textNote.id])
        XCTAssertEqual(phraseHits.first?.matchSource, "content")

        // 1c. English full & prefix search ("kubernetes" & "kube")
        XCTAssertEqual(try vault.searchNotes(query: "kubernetes").map(\.summary.id), [textNote.id])
        XCTAssertEqual(try vault.searchNotes(query: "kube").map(\.summary.id), [textNote.id])

        // 1d. `#tag` search — matches ONLY notes tagged with "网络架构" / "coreops", excluding untagged decoy!
        let cjkTagHits = try vault.searchNotes(query: "#网络架构")
        XCTAssertEqual(cjkTagHits.map(\.summary.id), [textNote.id])
        XCTAssertEqual(cjkTagHits.first?.matchSource, "tag")

        let enTagHits = try vault.searchNotes(query: "#coreops")
        XCTAssertEqual(enTagHits.map(\.summary.id), [textNote.id])
        XCTAssertEqual(enTagHits.first?.matchSource, "tag")

        // 1e. OCR text search & scope isolation
        let ocrHits = try vault.searchNotes(query: "SN994810")
        XCTAssertEqual(ocrHits.map(\.summary.id), [ocrNote.id])
        XCTAssertEqual(ocrHits.first?.matchSource, "ocr")
        XCTAssertTrue(ocrHits.first?.snippet.contains("SN994810") == true)
        XCTAssertEqual(try vault.searchNotes(query: "SN994810", scope: "ocr").map(\.summary.id), [ocrNote.id])
        XCTAssertTrue(try vault.searchNotes(query: "SN994810", scope: "text").isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: "SN994810", scope: "attachment").isEmpty)

        // 1f. Voice transcript, summaryNote & timestamped marker search + scope isolation
        let voiceTxHits = try vault.searchNotes(query: "离线语音检索引擎")
        XCTAssertEqual(voiceTxHits.map(\.summary.id), [voiceNote.id])
        XCTAssertEqual(voiceTxHits.first?.matchSource, "voice")

        let voiceMarkerHits = try vault.searchNotes(query: "周五封版", scope: "voice")
        XCTAssertEqual(voiceMarkerHits.map(\.summary.id), [voiceNote.id])
        XCTAssertEqual(voiceMarkerHits.first?.matchSource, "voice")
        XCTAssertTrue(voiceMarkerHits.first?.snippet.contains("周五封版") == true)
        XCTAssertTrue(try vault.searchNotes(query: "周五封版", scope: "text").isEmpty)

        // 1g. Embedded .docx, .xlsx, and .pdf deep attachment search + scope isolation + doc_text_cache.enc check
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.docTextCacheFile.path))

        let docxHits = try vault.searchNotes(query: "量子加密专线")
        XCTAssertEqual(docxHits.map(\.summary.id), [attachNote.id])
        XCTAssertEqual(docxHits.first?.matchSource, "attachment")
        XCTAssertTrue(docxHits.first?.snippet.contains("量子加密专线") == true)
        XCTAssertEqual(try vault.searchNotes(query: "量子加密专线", scope: "attachment").map(\.summary.id), [attachNote.id])
        XCTAssertTrue(try vault.searchNotes(query: "量子加密专线", scope: "text").isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: "量子加密专线", scope: "ocr").isEmpty)

        let xlsxHits = try vault.searchNotes(query: "BUDGET7721X", scope: "attachment")
        XCTAssertEqual(xlsxHits.map(\.summary.id), [attachNote.id])
        XCTAssertEqual(xlsxHits.first?.matchSource, "attachment")

        let pdfHits = try vault.searchNotes(query: "DeepPdfTokenV410Omega", scope: "attachment")
        XCTAssertEqual(pdfHits.map(\.summary.id), [attachNote.id])
        XCTAssertEqual(pdfHits.first?.matchSource, "attachment")
        XCTAssertTrue(pdfHits.first?.snippet.localizedCaseInsensitiveContains("DeepPdfTokenV410Omega") == true)
    }

    // MARK: - 2. Zero-Plaintext Security Invariant in `"password"` Mode

    func testV410ZeroPlaintextSecurityInvariantInPasswordMode() throws {
        let tmpDir = try makeTempDir("v410-zero-plaintext")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vaultDir = tmpDir.appendingPathComponent("vault_sec", isDirectory: true)
        let vault = VaultManager(
            dataDir: vaultDir,
            appVersion: "4.1.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        let masterPassword = "VaultPassword-V410#Secure!"
        _ = try vault.initVault(mode: "password", password: masterPassword)

        let bodySecretAscii = "TOPSECRET_BODY_ALPHA_99887766"
        let bodySecretCjk = "绝密正文暗语玄武七号"
        let docxSecretAscii = "DOCX_ULTRA_SECRET_TOKEN_554433"
        let docxSecretCjk = "附件机密条款朱雀九号"
        let ocrSecret = "OCR_HIDDEN_STAMP_112233"
        let voiceSecret = "VOICE_MARKER_SECRET_776655"

        let docxRaw = try OfficeCodec.buildDocxBytes("机密合同：\(docxSecretAscii) — \(docxSecretCjk)")
        let savedDocx = try vault.saveAsset(rawBytes: docxRaw, mime: OfficeCodec.docxMime, transcodeIfNeeded: false)
        let docAtt = DocAttachmentData(
            id: "sec-doc-1",
            assetId: savedDocx.assetId,
            fileName: "机密附件.docx",
            mime: OfficeCodec.docxMime,
            docKind: "doc",
            sizeBytes: Int64(docxRaw.count)
        )

        let secNote = try vault.createNote(
            type: "text",
            title: "安全审计专案 \(bodySecretCjk)",
            tags: ["绝密归档标签"],
            content: [
                "markdown": .string("核心机密：\(bodySecretAscii) 与 \(bodySecretCjk)\n\n![文档](doc://sec-doc-1)"),
                "html": .string("<p>核心机密：\(bodySecretAscii) 与 \(bodySecretCjk)</p>"),
                "embeds": .array([]),
                "docAttachments": .array([.object(encodeDocAttachmentJson(docAtt))]),
                "voiceClips": .array([
                    .object(
                        encodeVoiceNoteContent(
                            VoiceClipData(
                                id: "vc-sec",
                                title: "录音",
                                transcript: voiceSecret,
                                annotations: [VoiceAnnotation(id: "a1", timestampMs: 1000, text: voiceSecret)]
                            ),
                            includeClipMeta: true
                        )
                    )
                ]),
            ]
        )
        _ = try vault.updateNoteOcrText(noteId: secNote.id, ocrText: ocrSecret, append: false)
        _ = try vault.createLocalSnapshot()

        // Confirm all secrets are indexed and searchable before lock()
        XCTAssertEqual(try vault.searchNotes(query: bodySecretAscii).count, 1)
        XCTAssertEqual(try vault.searchNotes(query: bodySecretCjk).count, 1)
        XCTAssertEqual(try vault.searchNotes(query: docxSecretAscii, scope: "attachment").count, 1)
        XCTAssertEqual(try vault.searchNotes(query: docxSecretCjk, scope: "attachment").count, 1)
        XCTAssertEqual(try vault.searchNotes(query: ocrSecret, scope: "ocr").count, 1)
        XCTAssertEqual(try vault.searchNotes(query: voiceSecret, scope: "voice").count, 1)

        // Lock vault -> must close :memory: SQLite DB & wipe in-memory caches
        let lockedStatus = try vault.lock()
        XCTAssertFalse(lockedStatus.unlocked)
        XCTAssertEqual(vault.ftsEngine.indexedCount, 0)
        XCTAssertThrowsError(try vault.searchNotes(query: bodySecretAscii))

        // Recursively scan ALL files inside `dataDir` for forbidden extensions and secret byte sequences
        let forbiddenExts: Set<String> = ["db", "sqlite", "sqlite3", "wal", "shm", "journal"]
        let secretNeedles: [Data] = [
            bodySecretAscii,
            bodySecretCjk,
            docxSecretAscii,
            docxSecretCjk,
            ocrSecret,
            voiceSecret,
            "绝密归档标签",
        ].flatMap { str -> [Data] in
            var needles = [Data(str.utf8)]
            if let u16 = str.data(using: .utf16LittleEndian) {
                needles.append(u16)
            }
            return needles
        }

        let enumerator = try XCTUnwrap(
            FileManager.default.enumerator(at: vaultDir, includingPropertiesForKeys: [.isRegularFileKey])
        )
        var scannedFileCount = 0
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            let lowerName = fileURL.lastPathComponent.lowercased()
            XCTAssertFalse(
                forbiddenExts.contains(ext) || lowerName.contains(".sqlite") || lowerName.contains(".db-"),
                "Forbidden SQLite file found on disk: \(fileURL.path)"
            )
            let vals = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard vals.isRegularFile == true else { continue }
            let raw = try Data(contentsOf: fileURL)
            scannedFileCount += 1
            for needle in secretNeedles {
                XCTAssertNil(
                    raw.range(of: needle),
                    "Plaintext secret leaked inside file: \(fileURL.path)"
                )
            }
        }
        XCTAssertGreaterThanOrEqual(scannedFileCount, 5)

        // Re-unlock with password and verify cached encrypted attachment index works seamlessly
        _ = try vault.unlock(password: masterPassword)
        XCTAssertEqual(try vault.searchNotes(query: docxSecretCjk, scope: "attachment").map(\.summary.id), [secNote.id])
    }

    // MARK: - 3. Attachment-Level Incremental Parcel Encoding & KeyStore Cap

    func testV410AttachmentIncrementalParcelEncodingAndKeyStoreCap() async throws {
        let tmpDir = try makeTempDir("v410-inc-parcel")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "4.1.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")

        let originDevId = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let peerA = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

        let asset1 = try vault.saveAsset(rawBytes: Data("image-payload-alpha-v410".utf8), mime: "image/png", transcodeIfNeeded: false)
        let asset2Bytes = try OfficeCodec.buildDocxBytes("附件一正文内容")
        let asset2 = try vault.saveAsset(rawBytes: asset2Bytes, mime: OfficeCodec.docxMime, transcodeIfNeeded: false)

        let initialMd = "初稿内容\n\n![图](asset://\(asset1.assetId))\n\n![文档](doc://doc-1)"
        let doc1 = DocAttachmentData(
            id: "doc-1",
            assetId: asset2.assetId,
            fileName: "方案.docx",
            mime: OfficeCodec.docxMime,
            docKind: "doc",
            sizeBytes: Int64(asset2Bytes.count)
        )
        var note = try vault.createNote(
            type: "text",
            title: "增量同步设计稿",
            content: [
                "markdown": .string(initialMd),
                "html": .string(NoteCodec.markdownToHtml(initialMd)),
                "embeds": .array([]),
                "docAttachments": .array([.object(encodeDocAttachmentJson(doc1))]),
            ]
        )

        // 1st send to `peerA`: 2 asset blobs bundled, `reusedAssetIds` empty, `incremental == false`
        let (parcel1, meta1) = try NoteParcelCodec.encodeParcel(
            note: note,
            ocrText: "",
            originDeviceId: originDevId,
            vault: vault,
            targetPeerId: peerA
        )
        XCTAssertEqual(parcel1.blobs.filter { $0.role == "asset" }.count, 2)
        XCTAssertEqual(meta1.assetCount, 2)
        XCTAssertEqual(Set(meta1.allAssetIds), Set([asset1.assetId, asset2.assetId]))
        XCTAssertTrue(meta1.reusedAssetIds.isEmpty)
        XCTAssertFalse(meta1.incremental)

        // Record sync completion with `peerA`
        _ = try vault.recordNoteSynced(
            noteId: note.id,
            peerId: peerA,
            peerLabel: "Android 主力机",
            peerPlatform: "android",
            syncedHash: meta1.localContentHash,
            peerLastHash: meta1.contentHash,
            syncedRev: meta1.rev,
            localDeviceId: originDevId,
            syncedAssetIds: meta1.allAssetIds
        )

        // Edit text only (both assets unchanged)
        note = try vault.getNote(noteId: note.id)
        let editedMd = "二稿修订正文（仅改文字，不改大附件）\n\n![图](asset://\(asset1.assetId))\n\n![文档](doc://doc-1)"
        note.content["markdown"] = .string(editedMd)
        note.content["html"] = .string(NoteCodec.markdownToHtml(editedMd))
        _ = try vault.saveNote(note)
        note = try vault.getNote(noteId: note.id)

        // 2nd send to `peerA`: 0 asset blobs! `reusedAssetIds.count == 2`, `incremental == true`
        let (parcel2, meta2) = try NoteParcelCodec.encodeParcel(
            note: note,
            ocrText: "",
            originDeviceId: originDevId,
            vault: vault,
            targetPeerId: peerA
        )
        XCTAssertEqual(parcel2.blobs.count, 1)
        XCTAssertEqual(parcel2.blobs.filter { $0.role == "asset" }.count, 0)
        XCTAssertEqual(meta2.assetCount, 0)
        XCTAssertEqual(meta2.reusedAssetIds.count, 2)
        XCTAssertEqual(Set(meta2.reusedAssetIds), Set([asset1.assetId, asset2.assetId]))
        XCTAssertEqual(Set(meta2.allAssetIds), Set([asset1.assetId, asset2.assetId]))
        XCTAssertTrue(meta2.incremental)

        // Add 3rd asset `asset3` -> send to `peerA` must bundle ONLY 1 asset blob (`asset3`), while oneshot bundles all 3!
        let asset3 = try vault.saveAsset(rawBytes: Data("third-new-attachment-v410".utf8), mime: "image/png", transcodeIfNeeded: false)
        let thirdMd = editedMd + "\n\n![新图](asset://\(asset3.assetId))"
        note.content["markdown"] = .string(thirdMd)
        note.content["html"] = .string(NoteCodec.markdownToHtml(thirdMd))
        _ = try vault.saveNote(note)
        note = try vault.getNote(noteId: note.id)

        let (parcel3, meta3) = try NoteParcelCodec.encodeParcel(
            note: note,
            ocrText: "",
            originDeviceId: originDevId,
            vault: vault,
            targetPeerId: peerA
        )
        XCTAssertEqual(parcel3.blobs.filter { $0.role == "asset" }.count, 1)
        XCTAssertEqual(meta3.assetCount, 1)
        XCTAssertEqual(meta3.assets.map(\.assetId), [asset3.assetId])
        XCTAssertEqual(Set(meta3.reusedAssetIds), Set([asset1.assetId, asset2.assetId]))
        XCTAssertEqual(Set(meta3.allAssetIds), Set([asset1.assetId, asset2.assetId, asset3.assetId]))
        XCTAssertTrue(meta3.incremental)

        // Oneshot (`targetPeerId == ""`, `knownAssetIds == []`) ALWAYS bundles all 3 assets!
        let (oneshotParcel, oneshotMeta) = try NoteParcelCodec.encodeParcel(
            note: note,
            ocrText: "",
            originDeviceId: originDevId,
            vault: vault
        )
        XCTAssertEqual(oneshotParcel.blobs.filter { $0.role == "asset" }.count, 3)
        XCTAssertEqual(oneshotMeta.assetCount, 3)
        XCTAssertTrue(oneshotMeta.reusedAssetIds.isEmpty)
        XCTAssertFalse(oneshotMeta.incremental)

        // Verify `VaultSyncKeyStore` `peerKnownAssets` 2000-cap and cleanup on device revoke
        let ks = VaultSyncKeyStore(vault: vault)
        var syntheticDigests: [String] = []
        for idx in 0..<2050 {
            syntheticDigests.append(String(format: "%064x", idx + 1))
        }
        try await ks.recordPeerKnownAssets(deviceId: peerA, assetIds: syntheticDigests)
        let knownSet = try await ks.getPeerKnownAssets(deviceId: peerA)
        XCTAssertEqual(knownSet.count, 2000)
        XCTAssertFalse(knownSet.contains(String(format: "%064x", 1)))
        XCTAssertTrue(knownSet.contains(String(format: "%064x", 2050)))

        try await ks.clearDeviceActivityMeta(peerA)
        let clearedSet = try await ks.getPeerKnownAssets(deviceId: peerA)
        XCTAssertTrue(clearedSet.isEmpty)
    }

    // MARK: - 4. Receiver Parcel Import Records `syncedAssetIds` for Reverse Sync

    func testV410ReceiverParcelImportRecordsSyncedAssetsForReverseIncrementalSync() throws {
        let tmpDir = try makeTempDir("v410-reverse-inc")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let senderVault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("sender", isDirectory: true),
            appVersion: "4.1.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        let receiverVault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("receiver", isDirectory: true),
            appVersion: "4.1.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try senderVault.initVault(mode: "local")
        _ = try receiverVault.initVault(mode: "local")

        let senderDeviceId = "11111111222222223333333344444444"
        let receiverDeviceId = "55555555666666667777777788888888"

        let imgAsset = try senderVault.saveAsset(rawBytes: Data("shared-photo-bytes-v410".utf8), mime: "image/png", transcodeIfNeeded: false)
        let docxBytes = try OfficeCodec.buildDocxBytes("跨端共享附件全文检索词：青龙七宿")
        let docAsset = try senderVault.saveAsset(rawBytes: docxBytes, mime: OfficeCodec.docxMime, transcodeIfNeeded: false)
        let docAtt = DocAttachmentData(
            id: "shared-doc",
            assetId: docAsset.assetId,
            fileName: "共享纪要.docx",
            mime: OfficeCodec.docxMime,
            docKind: "doc",
            sizeBytes: Int64(docxBytes.count)
        )
        let md = "发送端初稿\n\n![图](asset://\(imgAsset.assetId))\n\n![文档](doc://shared-doc)"
        let senderNote = try senderVault.createNote(
            type: "text",
            title: "跨端协同设计",
            content: [
                "markdown": .string(md),
                "html": .string(NoteCodec.markdownToHtml(md)),
                "embeds": .array([]),
                "docAttachments": .array([.object(encodeDocAttachmentJson(docAtt))]),
            ]
        )

        // Step A: Sender encodes full parcel to Receiver
        let (fwdInput, fwdMeta) = try NoteParcelCodec.encodeParcel(
            note: senderNote,
            ocrText: "",
            originDeviceId: senderDeviceId,
            vault: senderVault,
            targetPeerId: receiverDeviceId
        )
        XCTAssertEqual(fwdInput.blobs.filter { $0.role == "asset" }.count, 2)
        _ = try senderVault.recordNoteSynced(
            noteId: senderNote.id,
            peerId: receiverDeviceId,
            peerLabel: "iPad Pro",
            peerPlatform: "ios",
            syncedHash: fwdMeta.localContentHash,
            peerLastHash: fwdMeta.contentHash,
            syncedRev: fwdMeta.rev,
            localDeviceId: senderDeviceId,
            syncedAssetIds: fwdMeta.allAssetIds
        )

        let stageDir = tmpDir.appendingPathComponent("stage", isDirectory: true)
        let fwdReceived = try materializeReceivedParcel(
            from: fwdInput,
            senderId: senderDeviceId,
            senderLabel: "Windows 工作站",
            senderPlatform: "windows",
            stageRoot: stageDir
        )
        let importRes = try XCTUnwrap(NoteParcelCodec.importReceivedParcel(fwdReceived, into: receiverVault))
        XCTAssertEqual(importRes.action, "created")
        XCTAssertTrue(receiverVault.hasAsset(imgAsset.assetId))
        XCTAssertTrue(receiverVault.hasAsset(docAsset.assetId))

        // Verify receiver recorded `syncedAssetIds` for `senderDeviceId` AND indexed incoming .docx in FTS5!
        let receiverPeerRecord = try XCTUnwrap(importRes.note.syncMeta.peers[senderDeviceId])
        XCTAssertEqual(Set(receiverPeerRecord.syncedAssetIds), Set([imgAsset.assetId, docAsset.assetId]))
        XCTAssertEqual(try receiverVault.searchNotes(query: "青龙七宿", scope: "attachment").map(\.summary.id), [senderNote.id])

        // Step B: Receiver edits text and encodes reverse parcel back to `senderDeviceId` -> MUST send 0 asset blobs!
        var editedOnReceiver = try receiverVault.getNote(noteId: senderNote.id)
        let revMd = "接收端补充批注（不重复上传两个共享大附件）\n\n![图](asset://\(imgAsset.assetId))\n\n![文档](doc://shared-doc)"
        editedOnReceiver.content["markdown"] = .string(revMd)
        editedOnReceiver.content["html"] = .string(NoteCodec.markdownToHtml(revMd))
        _ = try receiverVault.saveNote(editedOnReceiver)
        editedOnReceiver = try receiverVault.getNote(noteId: senderNote.id)

        let (revInput, revMeta) = try NoteParcelCodec.encodeParcel(
            note: editedOnReceiver,
            ocrText: "",
            originDeviceId: receiverDeviceId,
            vault: receiverVault,
            targetPeerId: senderDeviceId
        )
        XCTAssertEqual(revInput.blobs.count, 1)
        XCTAssertEqual(revInput.blobs.filter { $0.role == "asset" }.count, 0)
        XCTAssertEqual(revMeta.assetCount, 0)
        XCTAssertEqual(Set(revMeta.reusedAssetIds), Set([imgAsset.assetId, docAsset.assetId]))
        XCTAssertTrue(revMeta.incremental)

        // Step C: Sender imports the 0-asset incremental parcel and cleanly fast-forwards while retaining both assets!
        let revReceived = try materializeReceivedParcel(
            from: revInput,
            senderId: receiverDeviceId,
            senderLabel: "iPad Pro",
            senderPlatform: "ios",
            stageRoot: stageDir
        )
        let senderMerged = try XCTUnwrap(NoteParcelCodec.importReceivedParcel(revReceived, into: senderVault))
        XCTAssertEqual(senderMerged.action, "updated")
        XCTAssertTrue(senderMerged.note.content["markdown"]?.stringValue?.contains("接收端补充批注") == true)
        XCTAssertTrue(senderVault.hasAsset(imgAsset.assetId))
        XCTAssertTrue(senderVault.hasAsset(docAsset.assetId))
    }

    // MARK: - 5. Rolling Local Snapshots (x7 Prune to 5, Restore, Delete, Path Traversal & 24h Auto-Snapshot)

    func testV410RollingLocalSnapshotsPruneRestoreDeleteAndPathTraversalGuard() throws {
        let tmpDir = try makeTempDir("v410-snapshots")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "4.1.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")
        for seed in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seed.id, permanent: true)
        }

        let baseNote = try vault.createNote(
            type: "text",
            title: "快照基准笔记",
            content: [
                "markdown": .string("版本 0"),
                "html": .string("<p>版本 0</p>"),
                "embeds": .array([]),
            ]
        )

        // Create 7 local snapshots -> rolling retention must keep latest 5 in newest-first order
        var createdSnaps: [LocalSnapshotInfo] = []
        let baseDate = Date().addingTimeInterval(-120.0)
        for step in 1...7 {
            var cur = try vault.getNote(noteId: baseNote.id)
            cur.title = "快照标题 v\(step)"
            cur.content["markdown"] = .string("快照正文第 \(step) 版")
            cur.content["html"] = .string("<p>快照正文第 \(step) 版</p>")
            _ = try vault.saveNote(cur, skipAutoHistory: true)
            let snap = try vault.createLocalSnapshot(now: baseDate.addingTimeInterval(Double(step) * 10.0))
            XCTAssertTrue(snap.id.hasPrefix("snap_"))
            XCTAssertTrue(snap.id.hasSuffix(".rnbak"))
            XCTAssertGreaterThan(snap.sizeBytes, 0)
            createdSnaps.append(snap)
        }

        let listed = vault.listLocalSnapshots()
        XCTAssertEqual(listed.count, 5, "Must prune older snap_*.rnbak files keeping latest 5")
        let expectedIdsNewestFirst = Array(createdSnaps.suffix(5).reversed().map(\.id))
        XCTAssertEqual(listed.map(\.id), expectedIdsNewestFirst)

        // Mutate live vault destructively (delete baseNote & add unwanted note)
        try vault.deleteNote(noteId: baseNote.id, permanent: true)
        let extraNote = try vault.createNote(type: "text", title: "误操作新增笔记")
        XCTAssertEqual(try vault.listNotes(trashed: false).map(\.id), [extraNote.id])

        // Restore snapshot #5 (`createdSnaps[4]`, which had title "快照标题 v5")
        let snap5 = createdSnaps[4]
        let restoreRes = try vault.restoreLocalSnapshot(id: snap5.id)
        XCTAssertFalse(restoreRes.needsUnlock)
        XCTAssertTrue(restoreRes.status.unlocked)

        let restoredNote = try vault.getNote(noteId: baseNote.id)
        XCTAssertEqual(restoredNote.title, "快照标题 v5")
        XCTAssertEqual(restoredNote.content["markdown"]?.stringValue, "快照正文第 5 版")
        XCTAssertThrowsError(try vault.getNote(noteId: extraNote.id))

        // Delete snapshot #7 and verify count becomes 4
        try vault.deleteLocalSnapshot(id: createdSnaps[6].id)
        let afterDelete = vault.listLocalSnapshots()
        XCTAssertEqual(afterDelete.count, 4)
        XCTAssertFalse(afterDelete.contains(where: { $0.id == createdSnaps[6].id }))

        // Path traversal & invalid snapshot ID guards
        let maliciousIds = [
            "../vault.json",
            "..\\vault.json",
            "../../etc/passwd",
            "snap_20261206_120000_abcd/../../vault.json",
            "/tmp/snap_20261206_120000_abcd.rnbak",
            "notes/\(baseNote.id).rn",
            "custom_backup.rnbak",
            "",
        ]
        for badId in maliciousIds {
            XCTAssertThrowsError(try vault.restoreLocalSnapshot(id: badId), "Must reject malicious snapshot id: \(badId)")
            XCTAssertThrowsError(try vault.deleteLocalSnapshot(id: badId), "Must reject malicious delete id: \(badId)")
        }

        // Verify >= 24h auto-snapshot on unlock:
        // 1) Recent snapshot (< 24h) -> unlock must NOT create another snapshot
        _ = try vault.unlock(password: "")
        XCTAssertEqual(vault.listLocalSnapshots().count, 4)

        // 2) Only snapshot is > 24h old -> unlock MUST auto-create a fresh snapshot
        for s in vault.listLocalSnapshots() {
            try vault.deleteLocalSnapshot(id: s.id)
        }
        XCTAssertTrue(vault.listLocalSnapshots().isEmpty)
        _ = try vault.createLocalSnapshot(now: Date().addingTimeInterval(-25.0 * 3600.0))
        XCTAssertEqual(vault.listLocalSnapshots().count, 1)
        _ = try vault.unlock(password: "")
        XCTAssertEqual(vault.listLocalSnapshots().count, 2)
    }
}
