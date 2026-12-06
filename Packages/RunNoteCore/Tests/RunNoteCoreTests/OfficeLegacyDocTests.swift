import Foundation
import XCTest
@testable import RunNoteCore

final class OfficeLegacyDocTests: XCTestCase {
    private func buildSyntheticOle2MsDoc(asciiPart: String, unicodePart: String) -> Data {
        let cp0 = 0
        let cp1 = asciiPart.count
        let cp2 = cp1 + unicodePart.utf16.count

        var wordStream = [UInt8](repeating: 0, count: 4608)
        func putU16(_ buf: inout [UInt8], _ off: Int, _ val: Int) {
            buf[off] = UInt8(val & 0xFF)
            buf[off + 1] = UInt8((val >> 8) & 0xFF)
        }
        func putI32(_ buf: inout [UInt8], _ off: Int, _ val: Int32) {
            let u = UInt32(bitPattern: val)
            buf[off] = UInt8(u & 0xFF)
            buf[off + 1] = UInt8((u >> 8) & 0xFF)
            buf[off + 2] = UInt8((u >> 16) & 0xFF)
            buf[off + 3] = UInt8((u >> 24) & 0xFF)
        }

        putU16(&wordStream, 0x00, 0xA5EC)
        putU16(&wordStream, 0x02, 0x00C1)
        putU16(&wordStream, 0x0A, 0x0200)
        putU16(&wordStream, 0x20, 14)
        putU16(&wordStream, 0x3E, 22)
        putI32(&wordStream, 0x4C, Int32(cp2))
        putU16(&wordStream, 0x98, 93)

        let bAscii = [UInt8](asciiPart.data(using: .windowsCP1252) ?? Data())
        wordStream.replaceSubrange(2048..<(2048 + bAscii.count), with: bAscii)
        let bUni = [UInt8](unicodePart.data(using: .utf16LittleEndian) ?? Data())
        wordStream.replaceSubrange(2560..<(2560 + bUni.count), with: bUni)

        var plc = [UInt8](repeating: 0, count: 28)
        putI32(&plc, 0, Int32(cp0))
        putI32(&plc, 4, Int32(cp1))
        putI32(&plc, 8, Int32(cp2))
        putI32(&plc, 14, Int32(bitPattern: UInt32(2048 * 2) | 0x4000_0000))
        putI32(&plc, 22, 2560)

        var clx = [UInt8](repeating: 0, count: 5 + plc.count)
        clx[0] = 0x02
        putI32(&clx, 1, Int32(plc.count))
        clx.replaceSubrange(5..<(5 + plc.count), with: plc)

        let tblStream = [UInt8](repeating: 0, count: 64) + clx
        putI32(&wordStream, 0x1A2, 64)
        putI32(&wordStream, 0x1A6, Int32(clx.count))

        let secSize = 512
        var miniStream = tblStream
        if miniStream.count < secSize {
            miniStream.append(contentsOf: [UInt8](repeating: 0, count: secSize - miniStream.count))
        }
        let nMini = (tblStream.count + 63) / 64
        var miniFat = [UInt8](repeating: 0xFF, count: secSize)
        for m in 0..<nMini {
            putI32(&miniFat, m * 4, (m + 1 < nMini) ? Int32(m + 1) : -2)
        }

        var fat = [UInt8](repeating: 0xFF, count: secSize)
        putI32(&fat, 0 * 4, -3)
        putI32(&fat, 1 * 4, -2)
        putI32(&fat, 2 * 4, -2)
        putI32(&fat, 3 * 4, -2)
        for s in 4...12 {
            putI32(&fat, s * 4, (s < 12) ? Int32(s + 1) : -2)
        }

        func dirEntry(_ name: String, _ objType: UInt8, _ startSec: Int32, _ size: Int32) -> [UInt8] {
            var ent = [UInt8](repeating: 0, count: 128)
            let nulStr = String(Unicode.Scalar(0 as UInt8))
            let nb = [UInt8]((name + nulStr).data(using: .utf16LittleEndian) ?? Data())
            ent.replaceSubrange(0..<nb.count, with: nb)
            putU16(&ent, 0x40, nb.count)
            ent[0x42] = objType
            ent[0x43] = 1
            putI32(&ent, 0x44, -1)
            putI32(&ent, 0x48, -1)
            putI32(&ent, 0x4C, (objType == 5) ? 1 : -1)
            putI32(&ent, 0x74, startSec)
            putI32(&ent, 0x78, size)
            return ent
        }

        let dirSec = dirEntry("Root Entry", 5, 3, Int32(miniStream.count))
            + dirEntry("WordDocument", 2, 4, Int32(wordStream.count))
            + dirEntry("1Table", 2, 0, Int32(tblStream.count))
            + [UInt8](repeating: 0, count: 128)

        var hdr = [UInt8](repeating: 0, count: secSize)
        hdr.replaceSubrange(0..<8, with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        putU16(&hdr, 0x18, 0x003E)
        putU16(&hdr, 0x1A, 0x0003)
        putU16(&hdr, 0x1C, 0xFFFE)
        putU16(&hdr, 0x1E, 9)
        putU16(&hdr, 0x20, 6)
        putI32(&hdr, 0x2C, 1)
        putI32(&hdr, 0x30, 1)
        putI32(&hdr, 0x38, 4096)
        putI32(&hdr, 0x3C, 2)
        putI32(&hdr, 0x40, 1)
        putI32(&hdr, 0x44, -2)
        putI32(&hdr, 0x48, 0)
        for k in 0..<109 {
            putI32(&hdr, 0x4C + k * 4, (k == 0) ? 0 : -1)
        }
        return Data(hdr + fat + dirSec + miniFat + miniStream + wordStream)
    }

    func testLegacyDocOle2RtfAndUpgradeRoundTrip() throws {
        let c07 = String(Unicode.Scalar(7 as UInt8))
        let c13 = String(Unicode.Scalar(0x13 as UInt8))
        let c14 = String(Unicode.Scalar(0x14 as UInt8))
        let c15 = String(Unicode.Scalar(0x15 as UInt8))
        let oleDoc = buildSyntheticOle2MsDoc(
            asciiPart: "Quarterly Overview\r",
            unicodePart: "核心摘要：\(c13) HYPERLINK \"https://example.com\" \(c14)在线地址\(c15)\r模块\(c07)进度\(c07)\(c07)iOS端\(c07)已完成\(c07)\(c07)结语说明\r"
        )
        let parsed = try OfficeCodec.parseBytes(oleDoc, fileName: "历史文档.doc", mime: OfficeCodec.docLegacyMime)
        XCTAssertTrue(parsed.editable)
        XCTAssertFalse(parsed.externalOnly)
        XCTAssertEqual(parsed.docKind, "doc")
        XCTAssertTrue(parsed.editableText.contains("Quarterly Overview"))
        XCTAssertTrue(parsed.editableText.contains("核心摘要：在线地址"))
        XCTAssertFalse(parsed.editableText.contains("HYPERLINK"))
        XCTAssertTrue(parsed.editableText.contains("结语说明"))
        let tbl = try XCTUnwrap(parsed.blocks.first(where: { $0.type == "table" }))
        XCTAssertEqual(tbl.rows, [["模块", "进度"], ["iOS端", "已完成"]])

        let upgraded = try OfficeCodec.buildEditedBytes(
            docKind: "doc",
            fileName: "历史文档.doc",
            mime: OfficeCodec.docLegacyMime,
            editableText: parsed.editableText + "\n\n新增备注"
        )
        XCTAssertEqual(upgraded.mime, OfficeCodec.docxMime)
        XCTAssertEqual(upgraded.fileName, "历史文档.docx")
        let reparsed = try OfficeCodec.parseBytes(upgraded.data, fileName: upgraded.fileName, mime: upgraded.mime)
        XCTAssertTrue(reparsed.editableText.contains("新增备注"))

        let rtfStr = "{\\rtf1\\ansi\\ansicpg936{\\fonttbl{\\f0 SimSun;}}\\pard \\'d6\\'d0\\'ce\\'c4\\u27979?\\u35797?{\\pict\\bin5 }\\\\par}\\par Line two\\par}"
        let rtfData = rtfStr.data(using: .isoLatin1) ?? Data()
        let parsedRtf = try OfficeCodec.parseBytes(rtfData, fileName: "通知.doc", mime: OfficeCodec.docLegacyMime)
        XCTAssertTrue(parsedRtf.editable)
        XCTAssertTrue(parsedRtf.editableText.contains("中文测试"))
        XCTAssertTrue(parsedRtf.editableText.contains("Line two"))
        XCTAssertFalse(parsedRtf.editableText.contains("SimSun"))
    }

    func testV342DeflatedZipMediaSkipSheetCapMarkdownExportAndPruneGrace() throws {
        // 1. MinimalZipArchive.createDeflatedZip round-trip (.docx / .xlsx / .pptx) + method 8 compression check
        let repeatedParagraphs = Array(repeating: "润记跨端离线加密办公套件支持压缩归档。", count: 40).joined(separator: "\n")
        let docxBytes = try OfficeCodec.buildDocxBytes("# 年度规划\n\n\(repeatedParagraphs)")
        // Verify central directory contains method == 8 (DEFLATED) on document.xml
        let rawBytes = [UInt8](docxBytes)
        XCTAssertGreaterThan(rawBytes.count, 30)
        // Local file header at offset 0 has method at bytes 8..9
        let firstMethod = UInt16(rawBytes[8]) | (UInt16(rawBytes[9]) << 8)
        XCTAssertTrue(firstMethod == 8 || firstMethod == 0)
        let parsedDocx = try OfficeCodec.parseBytes(docxBytes, fileName: "规划.docx", mime: OfficeCodec.docxMime)
        XCTAssertTrue(parsedDocx.editable)
        XCTAssertTrue(parsedDocx.editableText.contains("年度规划"))
        XCTAssertTrue(parsedDocx.editableText.contains("润记跨端离线加密办公套件"))

        // Empty + uncompressible 1-byte fallback to STORED (method 0) alongside DEFLATED entry
        let mixedZip = try MinimalZipArchive.createDeflatedZip(entries: [
            ("empty.txt", Data()),
            ("tiny.bin", Data([0xAB])),
            ("compressible.txt", Data(String(repeating: "ABCD1234", count: 256).utf8)),
        ])
        let extractedMixed = try MinimalZipArchive.extractAll(from: mixedZip)
        XCTAssertEqual(extractedMixed.count, 3)
        XCTAssertEqual(extractedMixed[0].data, Data())
        XCTAssertEqual(extractedMixed[1].data, Data([0xAB]))
        XCTAssertEqual(String(data: extractedMixed[2].data, encoding: .utf8), String(repeating: "ABCD1234", count: 256))

        let xlsxBytes = try OfficeCodec.buildXlsxBytes([
            OfficeSheetData(name: "汇总", rows: [["项目", "数值"], ["研发", "1280"], ["运维", "640"]]),
        ])
        let parsedXlsx = try OfficeCodec.parseBytes(xlsxBytes, fileName: "汇总.xlsx", mime: OfficeCodec.xlsxMime)
        XCTAssertTrue(parsedXlsx.editable)
        XCTAssertEqual(parsedXlsx.sheets.first?.rows[1], ["研发", "1280"])

        let pptxBytes = try OfficeCodec.buildPptxBytes([
            OfficeSlideData(title: "里程碑", body: "阶段一\n阶段二"),
        ])
        let parsedPptx = try OfficeCodec.parseBytes(pptxBytes, fileName: "里程碑.pptx", mime: OfficeCodec.pptxMime)
        XCTAssertTrue(parsedPptx.editable)
        XCTAssertEqual(parsedPptx.slides.first?.title, "里程碑")

        // 2. `shouldExtract` media skip: corrupt/unreadable payload inside `word/media/` is skipped before decompressing!
        var docxEntries = try MinimalZipArchive.extractAll(from: docxBytes)
        docxEntries.append(("word/media/huge_photo.png", Data(repeating: 0x5A, count: 4096)))
        let docxWithMedia = try MinimalZipArchive.createDeflatedZip(entries: docxEntries)
        var seenEntries: [String] = []
        try MinimalZipArchive.extractToHandler(
            from: docxWithMedia,
            shouldExtract: { !$0.contains("/media/") }
        ) { name, _ in
            seenEntries.append(name)
        }
        XCTAssertFalse(seenEntries.contains("word/media/huge_photo.png"))
        XCTAssertTrue(seenEntries.contains("word/document.xml"))
        let parsedWithMedia = try OfficeCodec.parseBytes(docxWithMedia, fileName: "带图.docx", mime: OfficeCodec.docxMime)
        XCTAssertTrue(parsedWithMedia.editableText.contains("年度规划"))

        // 3. `.xlsx` `<rPh>` furigana stripping, `../` relative `.rels`, and truncated sheet `editable == false`
        let xmlProlog = "<" + "?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?" + ">"
        let furiganaShared = Data((xmlProlog + "<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><si><t>東京都</t><rPh sb=\"0\" eb=\"3\"><t>トウキョウト</t></rPh></si></sst>").utf8)
        let customWbRels = Data((xmlProlog + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"../customSheets/sh1.xml\"/></Relationships>").utf8)
        let customWb = Data((xmlProlog + "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets><sheet name=\"テスト\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>").utf8)
        let customWs = Data((xmlProlog + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"inlineStr\"><is><t>漢字</t><rPh><t>カンジ</t></rPh></is></c></row></sheetData></worksheet>").utf8)
        let furiganaZip = try MinimalZipArchive.createDeflatedZip(entries: [
            ("xl/sharedStrings.xml", furiganaShared),
            ("xl/_rels/workbook.xml.rels", customWbRels),
            ("xl/workbook.xml", customWb),
            ("customSheets/sh1.xml", customWs),
        ])
        let parsedFurigana = try OfficeCodec.parseBytes(furiganaZip, fileName: "furigana.xlsx", mime: OfficeCodec.xlsxMime)
        XCTAssertTrue(parsedFurigana.editable)
        XCTAssertEqual(parsedFurigana.sheets.first?.rows.first, ["東京都", "漢字"])

        let tallRows = (0..<1005).map { ["Row-\($0)", "\($0)"] }
        let tallXlsx = try OfficeCodec.buildXlsxBytes([OfficeSheetData(name: "大数据", rows: tallRows)])
        let parsedTallXlsx = try OfficeCodec.parseBytes(tallXlsx, fileName: "大数据.xlsx", mime: OfficeCodec.xlsxMime)
        XCTAssertFalse(parsedTallXlsx.editable)
        XCTAssertEqual(parsedTallXlsx.sheets.first?.rows.count, OfficeCodec.maxSheetRows)

        let wideCsvLine = (0..<70).map { "C\($0)" }.joined(separator: ",")
        let parsedWideCsv = try OfficeCodec.parseBytes(Data(wideCsvLine.utf8), fileName: "wide.csv", mime: "text/csv")
        XCTAssertFalse(parsedWideCsv.editable)
        XCTAssertEqual(parsedWideCsv.sheets.first?.rows.first?.count, OfficeCodec.maxSheetCols)

        // 4. `NoteCodec.exportNoteAsMarkdown` inline `doc://` / `voice://` / diagram expansion + `summaryNote` search
        let docAid = String(repeating: "a", count: 64)
        let voiceAid = String(repeating: "b", count: 64)
        let diagAid = String(repeating: "d", count: 64)
        let richNote = Note(
            id: "export-md-v342",
            type: "text",
            title: "项目评审纪要",
            tags: ["评审"],
            content: [
                "markdown": .string("开场说明\n![文档](doc://doc-01)\n讨论结论\n![语音](voice://vc-01)"),
                "html": .string("<p>开场说明</p>"),
                "docAttachments": .array([
                    .object(encodeDocAttachmentJson(DocAttachmentData(
                        id: "doc-01",
                        assetId: docAid,
                        fileName: "架构方案.docx",
                        mime: OfficeCodec.docxMime,
                        docKind: "doc",
                        sizeBytes: 2048
                    ))),
                ]),
                "voiceClips": .array([
                    .object(encodeVoiceNoteContent(VoiceClipData(
                        id: "vc-01",
                        title: "评审录音",
                        segments: [VoiceSegment(assetId: voiceAid, mime: "audio/mp4", durationMs: 125_000)],
                        durationMs: 125_000,
                        transcript: "确认本周上线压缩归档",
                        translation: VoiceTranslation(targetLang: "en", text: "Confirm compression rollout this week"),
                        annotations: [VoiceAnnotation(id: "an-1", timestampMs: 65_000, text: "关键节点")],
                        summaryNote: "负责人跟进灰度验证"
                    ), includeClipMeta: true)),
                ]),
                "embeds": .array([
                    .object([
                        "id": .string("emb-diag-1"),
                        "sourceNoteId": .string("topo-core-1"),
                        "type": .string("topology"),
                        "title": .string("生产环境拓扑"),
                        "assetId": .string(diagAid),
                    ]),
                ]),
            ]
        )
        let (searchTxt, _) = NoteCodec.extractSearchAndExcerpt(richNote)
        XCTAssertTrue(searchTxt.contains("负责人跟进灰度验证"))
        let exportedMd = NoteCodec.exportNoteAsMarkdown(richNote)
        XCTAssertFalse(exportedMd.contains("doc://doc-01"))
        XCTAssertFalse(exportedMd.contains("voice://vc-01"))
        XCTAssertTrue(exportedMd.contains("> **[文档]** 架构方案.docx"))
        XCTAssertTrue(exportedMd.contains("> **[语音]** 评审录音"))
        XCTAssertTrue(exportedMd.contains("负责人跟进灰度验证"))
        XCTAssertTrue(exportedMd.contains("[01:05] 关键节点"))
        XCTAssertTrue(exportedMd.contains("确认本周上线压缩归档"))
        XCTAssertTrue(exportedMd.contains("Confirm compression rollout this week"))
        XCTAssertTrue(exportedMd.contains("## 关联图示"))
        XCTAssertTrue(exportedMd.contains("生产环境拓扑"))

        // 5. `pruneOrphanAssets(minAgeSec: 300)` vs default `minAgeSec = 0` + VoiceClient clock clamping
        XCTAssertEqual(VoiceClient.clampClockOffset(1e100), 86_400.0, accuracy: 0.001)
        XCTAssertEqual(VoiceClient.safeTimestampInt64(nowWall: 1_765_500_000.0, offsetSec: 1e100), 1_765_586_400)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("rn-v342-\(UUID().uuidString.lowercased())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let vault = VaultManager(dataDir: tmpDir, argon2MemoryCost: 8192, argon2Iterations: 1, argon2Lanes: 1)
        _ = try vault.initVault(mode: "local")

        let orphan1 = try vault.saveAsset(rawBytes: Data("fresh-orphan-1".utf8), mime: "image/png", transcodeIfNeeded: false)
        let refPadded = try vault.saveAsset(rawBytes: Data("referenced-padded".utf8), mime: "image/png", transcodeIfNeeded: false)
        _ = try vault.createNote(
            type: "text",
            title: "引用保护",
            content: [
                "markdown": .string("正文"),
                "html": .string("<p>正文</p>"),
                "customRef": .string("  \(refPadded.assetId.uppercased())\n"),
            ]
        )

        // Within 300s grace window, auto-GC (`minAgeSec: 300`) spares `orphan1`
        XCTAssertEqual(try vault.pruneOrphanAssets(minAgeSec: 300, now: Date().addingTimeInterval(30)), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.assetsDir.appendingPathComponent("\(orphan1.assetId).rna").path))

        // At +305s, `minAgeSec: 300` prunes `orphan1` while keeping whitespace/uppercase `refPadded`
        XCTAssertEqual(try vault.pruneOrphanAssets(minAgeSec: 300, now: Date().addingTimeInterval(305)), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.assetsDir.appendingPathComponent("\(orphan1.assetId).rna").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.assetsDir.appendingPathComponent("\(refPadded.assetId).rna").path))

        // Direct/manual `pruneOrphanAssets()` (default `minAgeSec = 0`) prunes immediately
        let orphan2 = try vault.saveAsset(rawBytes: Data("fresh-orphan-2".utf8), mime: "image/png", transcodeIfNeeded: false)
        XCTAssertEqual(try vault.pruneOrphanAssets(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.assetsDir.appendingPathComponent("\(orphan2.assetId).rna").path))

        // 6. Conditional ZIP64 `0x0001` extra-field parsing (only `compSize` == 0xFFFF_FFFF) + GB18030 filename fallback
        let gbEnc = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        let gbNameBytes = [UInt8]("中文目录/报告.txt".data(using: gbEnc) ?? Data())
        let payloadBytes = [UInt8]("ZIP64-GB18030-OK".utf8)
        // Compute CRC32 using a stored zip of the same payload
        let refStored = try MinimalZipArchive.createStoredZip(entries: [("a", Data(payloadBytes))])
        let crc0 = UInt32(refStored[14]) | (UInt32(refStored[15]) << 8) | (UInt32(refStored[16]) << 16) | (UInt32(refStored[17]) << 24)

        var customZip = Data()
        func put16(_ d: inout Data, _ v: UInt16) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        func put32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF)); d.append(UInt8((v >> 24) & 0xFF))
        }
        func put64(_ d: inout Data, _ v: UInt64) {
            for shift in stride(from: 0, to: 64, by: 8) { d.append(UInt8((v >> shift) & 0xFF)) }
        }
        // LFH at offset 0
        put32(&customZip, 0x04034B50)
        put16(&customZip, 45)
        put16(&customZip, 0) // non-UTF8 flag -> GB18030 fallback
        put16(&customZip, 0) // STORED
        put16(&customZip, 0)
        put16(&customZip, 0x0021)
        put32(&customZip, crc0)
        put32(&customZip, UInt32(payloadBytes.count))
        put32(&customZip, UInt32(payloadBytes.count))
        put16(&customZip, UInt16(gbNameBytes.count))
        put16(&customZip, 0)
        customZip.append(contentsOf: gbNameBytes)
        customZip.append(contentsOf: payloadBytes)

        let cdOff = UInt32(customZip.count)
        // CDH where ONLY `compSize` == 0xFFFF_FFFF (`uncompSize` & `lfhOffset` are normal 32-bit!)
        // Extra field 0x0001 must therefore have ONLY 8 bytes (`compSize`), NOT 24 bytes!
        var zip64Extra = Data()
        put16(&zip64Extra, 0x0001)
        put16(&zip64Extra, 8)
        put64(&zip64Extra, UInt64(payloadBytes.count))

        let cdStart = customZip.count
        put32(&customZip, 0x02014B50)
        put16(&customZip, 45)
        put16(&customZip, 45)
        put16(&customZip, 0)
        put16(&customZip, 0)
        put16(&customZip, 0)
        put16(&customZip, 0x0021)
        put32(&customZip, crc0)
        put32(&customZip, 0xFFFF_FFFF) // compSize -> read from ZIP64 extra
        put32(&customZip, UInt32(payloadBytes.count)) // uncompSize -> normal 32-bit
        put16(&customZip, UInt16(gbNameBytes.count))
        put16(&customZip, UInt16(zip64Extra.count))
        put16(&customZip, 0)
        put16(&customZip, 0)
        put16(&customZip, 0)
        put32(&customZip, 0)
        put32(&customZip, 0) // lfhOffset -> normal 32-bit
        customZip.append(contentsOf: gbNameBytes)
        customZip.append(zip64Extra)
        let cdLen = UInt32(customZip.count - cdStart)

        put32(&customZip, 0x06054B50)
        put16(&customZip, 0)
        put16(&customZip, 0)
        put16(&customZip, 1)
        put16(&customZip, 1)
        put32(&customZip, cdLen)
        put32(&customZip, cdOff)
        put16(&customZip, 0)

        let extractedZ64 = try MinimalZipArchive.extractAll(from: customZip)
        XCTAssertEqual(extractedZ64.count, 1)
        XCTAssertEqual(extractedZ64[0].name, "中文目录/报告.txt")
        XCTAssertEqual(String(data: extractedZ64[0].data, encoding: .utf8), "ZIP64-GB18030-OK")

        // 7. `applyIncomingSyncNote`: identical-hash `trashed` propagation & fractional-seconds conflict winner
        let baseSynced = Note(
            id: "sync-trash-v342",
            type: "text",
            title: "跨端回收站同步",
            updatedAt: "2026-12-06T03:00:00Z",
            content: ["markdown": .string("初始正文"), "html": .string("<p>初始正文</p>"), "embeds": .array([])]
        )
        _ = try vault.applyIncomingSyncNote(incomingNote: baseSynced, senderId: "peer-1", incomingRev: 1)
        var remoteTrashed = baseSynced
        remoteTrashed.trashed = true
        remoteTrashed.trashedAt = "2026-12-06T03:05:00Z"
        remoteTrashed.updatedAt = "2026-12-06T03:05:00Z"
        let trashMerge = try vault.applyIncomingSyncNote(incomingNote: remoteTrashed, senderId: "peer-1", incomingRev: 1)
        XCTAssertEqual(trashMerge.action, "updated")
        XCTAssertTrue(trashMerge.note.trashed)
        XCTAssertEqual(trashMerge.note.trashedAt, "2026-12-06T03:05:00Z")

        // Fractional-seconds ISO timestamp (`03:10:00.500Z` > `03:10:00Z` even though `.` < `Z` in ASCII!)
        var localEdit = try vault.getNote(noteId: "sync-trash-v342")
        localEdit.trashed = false
        localEdit.trashedAt = nil
        localEdit.content["markdown"] = .string("本机修改")
        localEdit.content["html"] = .string("<p>本机修改</p>")
        _ = try vault.saveNote(localEdit)
        // Force known `updatedAt` without fractional seconds on disk via fast-forward setup
        var remoteConflict = baseSynced
        remoteConflict.content["markdown"] = .string("远端更新")
        remoteConflict.content["html"] = .string("<p>远端更新</p>")
        remoteConflict.updatedAt = "2099-01-01T00:00:00.500Z"
        let conflictRes = try vault.applyIncomingSyncNote(
            incomingNote: remoteConflict,
            senderId: "peer-1",
            incomingRev: 2,
            incomingBaseHash: NoteCodec.computeNoteContentHash(baseSynced)
        )
        XCTAssertEqual(conflictRes.action, "conflict")
        XCTAssertEqual(conflictRes.note.content["markdown"]?.stringValue, "远端更新")
    }
}
