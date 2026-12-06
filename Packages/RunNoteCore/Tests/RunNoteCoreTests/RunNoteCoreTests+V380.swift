import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {
    private func buildSampleTwoPagePdf(page1Text: String, page2Text: String) throws -> Data {
        let out = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: out as CFMutableData))
        var box = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let pdfCtx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ink = try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [0.1, 0.12, 0.11, 1.0]))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 24.0, nil)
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
            pdfCtx.textPosition = CGPoint(x: 56.0, y: 740.0)
            CTLineDraw(line, pdfCtx)
            pdfCtx.endPDFPage()
        }

        pdfCtx.closePDF()
        return out as Data
    }

    private func buildSampleBannerPng(width: Int = 640, height: Int = 420) throws -> Data {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.setFillColor(red: 0.294, green: 0.545, blue: 0.471, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1.0)
        ctx.fill(CGRect(x: 36, y: 36, width: width - 72, height: height - 72))

        let cgImg = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(
            CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(dest, cgImg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testV380PdfInspectRenderAnnotatedAndVaultIndexRoundTrip() throws {
        let samplePdf = try buildSampleTwoPagePdf(
            page1Text: "RunNote Architecture Page One",
            page2Text: "RunNote Vector Ink KeywordV380Alpha"
        )

        // 1. Inspect metadata & OfficeCodec PDF classification
        let meta = PdfAndImageExporter.inspectPdfMetadata(samplePdf)
        XCTAssertEqual(meta.pageCount, 2)
        XCTAssertTrue(meta.extractedText.contains("Page One"))
        XCTAssertTrue(meta.extractedText.contains("KeywordV380Alpha"))

        let parsedDoc = try OfficeCodec.parseBytes(samplePdf, fileName: "架构讲义.pdf", mime: "application/pdf")
        XCTAssertEqual(parsedDoc.docKind, "pdf")
        XCTAssertEqual(parsedDoc.pageCount, 2)
        XCTAssertTrue(parsedDoc.extractedText.contains("KeywordV380Alpha"))

        // 2. Apply pen + highlighter strokes across 2 pages & verify resulting 2-page vector PDF
        let strokesByPage: [Int: [PdfInkStroke]] = [
            0: [
                PdfInkStroke(
                    tool: "pen",
                    colorHex: "#D94B4B",
                    lineWidth: 3.0,
                    points: [[0.12, 0.18], [0.35, 0.22], [0.58, 0.20]]
                ),
                PdfInkStroke(
                    tool: "highlighter",
                    colorHex: "#F2C94C",
                    lineWidth: 16.0,
                    points: [[0.08, 0.12], [0.62, 0.12]]
                ),
            ],
            1: [
                PdfInkStroke(
                    tool: "pen",
                    colorHex: "#4B8B78",
                    lineWidth: 2.8,
                    points: [[0.20, 0.30], [0.45, 0.42], [0.70, 0.35]]
                ),
            ],
        ]

        let annotatedPdf = try PdfAndImageExporter.renderAnnotatedPdf(
            originalPdfData: samplePdf,
            annotationsByPage: strokesByPage
        )
        XCTAssertTrue(annotatedPdf.starts(with: [0x25, 0x50, 0x44, 0x46, 0x2D]))
        let outDoc = try XCTUnwrap(PDFDocument(data: annotatedPdf))
        XCTAssertEqual(outDoc.pageCount, 2)

        let postMeta = PdfAndImageExporter.inspectPdfMetadata(annotatedPdf)
        XCTAssertEqual(postMeta.pageCount, 2)
        XCTAssertTrue(postMeta.extractedText.contains("KeywordV380Alpha"))

        // 3. DocAttachmentData JSON & Vault PDF search indexing round-trip
        let tmpDir = try makeTempDir("v380-pdf-index")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "3.8.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")

        let savedPdfAsset = try vault.saveAsset(rawBytes: samplePdf, mime: "application/pdf", transcodeIfNeeded: false)
        let docAtt = DocAttachmentData(
            id: "doc-pdf01",
            assetId: savedPdfAsset.assetId,
            fileName: "架构讲义.pdf",
            mime: "application/pdf",
            docKind: "pdf",
            sizeBytes: Int64(samplePdf.count),
            updatedAt: NoteCodec.utcNowIso(),
            pageCount: meta.pageCount,
            annotationsByPage: strokesByPage
        )

        let contentMap: [String: JSONValue] = [
            "markdown": .string("阅读资料\n![文档](doc://doc-pdf01)"),
            "html": .string(NoteCodec.markdownToHtml("阅读资料\n![文档](doc://doc-pdf01)")),
            "embeds": .array([]),
            "docAttachments": .array([.object(encodeDocAttachmentJson(docAtt))]),
        ]
        let decodedDocs = parseTextDocAttachments(contentMap)
        XCTAssertEqual(decodedDocs.count, 1)
        XCTAssertEqual(decodedDocs[0].pageCount, 2)
        XCTAssertEqual(decodedDocs[0].annotationsByPage, strokesByPage)

        let codableBytes = try JSONEncoder().encode(docAtt)
        let codableDecoded = try JSONDecoder().decode(DocAttachmentData.self, from: codableBytes)
        XCTAssertEqual(codableDecoded, docAtt)

        let createdNote = try vault.createNote(
            type: "text",
            title: "PDF 批注测试笔记",
            tags: ["文档"],
            content: contentMap
        )
        _ = try vault.indexPdfAttachment(
            noteId: createdNote.id,
            assetId: savedPdfAsset.assetId,
            pdfData: samplePdf
        )
        let hits = try vault.searchNotes(query: "keywordv380alpha")
        XCTAssertTrue(hits.contains(where: { $0.id == createdNote.id }))
    }

    func testV380ExportNoteAsLongPngAndMultiPageA4Pdf() throws {
        let tmpDir = try makeTempDir("v380-note-export")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "3.8.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")

        let bannerPng = try buildSampleBannerPng(width: 640, height: 420)
        let savedImg = try vault.saveAsset(rawBytes: bannerPng, mime: "image/png", transcodeIfNeeded: false)

        var bodyLines: [String] = [
            "## 核心设计纪要",
            "- [x] 完成跨平台 PDF 批注与导出渲染",
            "- [ ] 补充归档与多页切片验证",
            "",
            "> 采用纯 CoreText 与 CoreGraphics 双遍排版，在分页边界附近自动扫描空白像素行，避免文字被拦腰截断。",
            "",
            "| 模块 | 状态 | 备注 |",
            "| --- | :---: | --- |",
            "| PDF 批注 | 已完成 | 画笔与荧光笔 |",
            "| 笔记导出 | 已完成 | 长图与多页 A4 |",
            "",
            "![图片](asset://\(savedImg.assetId))",
            "",
            "![语音](voice://vc-exp01)",
            "",
        ]
        for idx in 1...18 {
            bodyLines.append(
                "第 \(idx) 节详细说明：在移动端离线阅读与整理长篇图文资料时，保持温润纸张底色、清晰段落行距以及图表完整留白，能够显著提升导出文档与高清长图的阅读体验（段落编号 \(idx)）。"
            )
            bodyLines.append("")
        }
        let fullMarkdown = bodyLines.joined(separator: "\n")

        let sampleClip = VoiceClipData(
            id: "vc-exp01",
            title: "评审录音",
            durationMs: 125_000,
            transcript: "确认导出长图默认宽度为 1240 像素，PDF 采用标准 A4 尺寸自动分页。",
            annotations: [VoiceAnnotation(id: "a1", timestampMs: 42_000, text: "分页留白策略")],
            summaryNote: "评审一致通过"
        )

        let noteContent: [String: JSONValue] = [
            "markdown": .string(fullMarkdown),
            "html": .string(NoteCodec.markdownToHtml(fullMarkdown)),
            "embeds": .array([]),
            "voiceClips": .array([.object(encodeVoiceNoteContent(sampleClip, includeClipMeta: true))]),
        ]
        let longNote = try vault.createNote(
            type: "text",
            title: "年度架构复盘与长图导出测试",
            tags: ["复盘", "导出"],
            content: noteContent
        )

        // 1. Export high-res long PNG & verify PNG magic bytes + dimensions
        let pngData = try PdfAndImageExporter.exportNoteAsLongPng(note: longNote, vault: vault, widthPx: 1240)
        XCTAssertGreaterThan(pngData.count, 1024)
        XCTAssertEqual(Array(pngData.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let imgSrc = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(imgSrc), 1)
        let cgOut = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imgSrc, 0, nil))
        XCTAssertEqual(cgOut.width, 1240)
        XCTAssertGreaterThan(cgOut.height, 2000)

        // 2. Export multi-page A4 PDF & verify pageCount >= 2 and A4 bounds
        let pdfData = try PdfAndImageExporter.exportNoteAsPdf(note: longNote, vault: vault)
        XCTAssertGreaterThan(pdfData.count, 1024)
        XCTAssertTrue(pdfData.starts(with: [0x25, 0x50, 0x44, 0x46, 0x2D]))

        let exportedPdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))
        XCTAssertGreaterThanOrEqual(exportedPdfDoc.pageCount, 2)
        let firstPageBounds = try XCTUnwrap(exportedPdfDoc.page(at: 0)).bounds(for: .mediaBox)
        XCTAssertEqual(firstPageBounds.width, PdfAndImageExporter.a4WidthPt, accuracy: 1.0)
        XCTAssertEqual(firstPageBounds.height, PdfAndImageExporter.a4HeightPt, accuracy: 1.0)
    }
}
