import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    // MARK: - 1. Drag Auto-Wrap Thresholds, Linear Pinch Resize & `v4.7.0` Minimalist Touch Contracts

    func testV470ImageDragWrapModePinchResizeAndMinimalistTouchContracts() throws {
        // 1a. Horizontal drag auto-wrap mode zones (`< 0.34` -> `"left"`, `> 0.66` -> `"right"`, `[0.34 ... 0.66]` -> `"none"`)
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: -0.15), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.0), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.18), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.339), "left")

        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.34), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.50), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.66), "none")

        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.661), "right")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.85), "right")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 1.25), "right")

        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: .nan), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: .infinity), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: -.infinity), "none")

        // 1b. Continuous Double 2-finger pinch resize across wrap modes
        XCTAssertEqual(
            NoteCodec.computePinchLinearImageResizeDouble(startPct: 45.0, magnification: 1.20, wrapMode: "left"),
            54.0,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            NoteCodec.computePinchLinearImageResizeDouble(startPct: 45.0, magnification: 1.60, wrapMode: "right"),
            65.0,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            NoteCodec.computePinchLinearImageResizeDouble(startPct: 50.0, magnification: 1.75, wrapMode: "none"),
            87.5,
            accuracy: 1e-9
        )

        // 1c. Markdown/HTML wrap serialization round-trip
        let aid = "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"
        let blocks: [NoteBodyBlock] = [
            .text("首段导语"),
            .image(assetId: aid, alt: "图片", widthPercent: 45, wrapMode: "left"),
            .text("环绕在右侧的正文内容。"),
        ]
        let serializedMd = NoteCodec.serializeBodyBlocks(blocks)
        XCTAssertTrue(serializedMd.contains("![图片|w=45,wrap=left](asset://\(aid))"))
        let parsedBlocks = NoteCodec.parseBodyBlocks(markdown: serializedMd)
        XCTAssertEqual(parsedBlocks, blocks)

        // 1d. Repo `4.8.0` / `40800` & minimalist UI source contracts
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "4.9.1")

        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"4.9.1\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"40901\""))

        let componentsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteComponents.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(componentsSrc.contains("\"不环绕\""), "Cluttered bottom wrap pill bar must be removed")
        XCTAssertFalse(componentsSrc.contains("Text(\"上移\")"), "Cluttered bottom move-up pill must be removed")
        XCTAssertFalse(componentsSrc.contains("Text(\"下移\")"), "Cluttered bottom move-down pill must be removed")
        XCTAssertTrue(componentsSrc.contains("resolveImageDragWrapMode"))
        XCTAssertTrue(componentsSrc.contains("左环绕"))
        XCTAssertTrue(componentsSrc.contains("右环绕"))
        XCTAssertTrue(componentsSrc.contains("上下包裹"))
        XCTAssertTrue(componentsSrc.contains("识别中"))
        XCTAssertTrue(componentsSrc.contains("onLivePinchPctChange"))
        XCTAssertTrue(componentsSrc.contains("onLongPressOcr"))

        let editorSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteEditorView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(editorSrc.contains("onWrapAsset:"))
        XCTAssertTrue(editorSrc.contains("onLongPressOcrAsset:"))
        XCTAssertTrue(editorSrc.contains("onLivePinchPctChange:"))
        XCTAssertTrue(editorSrc.contains("updateImageWrapByAssetId"))
    }

    // MARK: - 2. Multi-Frame Animated GIF Sharpest-Frame Selection & End-to-End Vision OCR

    func testV470MultiFrameAnimatedGifSharpestFrameOcrSelection() throws {
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let w = 720
        let h = 220

        func makeFrameCGImage(backgroundGray: CGFloat, textGray: CGFloat?, label: String) throws -> CGImage {
            let ctx = try XCTUnwrap(
                CGContext(
                    data: nil,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: sRGB,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                )
            )
            ctx.setFillColor(red: backgroundGray, green: backgroundGray, blue: backgroundGray, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if let tg = textGray,
               let inkColor = CGColor(colorSpace: sRGB, components: [tg, tg, tg, 1.0]) {
                let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 56.0, nil)
                let attrs: [CFString: Any] = [
                    kCTFontAttributeName: font,
                    kCTForegroundColorAttributeName: inkColor,
                ]
                if let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, label as CFString, attrs as CFDictionary) {
                    let line = CTLineCreateWithAttributedString(attrStr)
                    let bounds = CTLineGetBoundsWithOptions(line, [])
                    ctx.setAllowsAntialiasing(true)
                    ctx.setShouldAntialias(true)
                    ctx.textMatrix = .identity
                    ctx.textPosition = CGPoint(
                        x: max(20.0, (CGFloat(w) - bounds.width) * 0.5),
                        y: max(20.0, (CGFloat(h) - bounds.height) * 0.5)
                    )
                    CTLineDraw(line, ctx)
                }
            }
            return try XCTUnwrap(ctx.makeImage())
        }

        // Frame 0: blank white, Frame 1: faint fade-in, Frame 2: crisp bold text, Frame 3: blank white
        let frame0Blank = try makeFrameCGImage(backgroundGray: 1.0, textGray: nil, label: "")
        let frame1Faint = try makeFrameCGImage(backgroundGray: 1.0, textGray: 0.94, label: "GIF SHARP 470")
        let frame2Sharp = try makeFrameCGImage(backgroundGray: 1.0, textGray: 0.05, label: "GIF SHARP 470")
        let frame3Blank = try makeFrameCGImage(backgroundGray: 1.0, textGray: nil, label: "")

        let e0 = OcrPreprocessEngine.computeCGImageTextEdgeEnergy(frame0Blank)
        let e1 = OcrPreprocessEngine.computeCGImageTextEdgeEnergy(frame1Faint)
        let e2 = OcrPreprocessEngine.computeCGImageTextEdgeEnergy(frame2Sharp)
        XCTAssertEqual(e0, 0.0, accuracy: 1e-6)
        XCTAssertGreaterThan(e2, e1 * 4.0)
        XCTAssertGreaterThan(e2, 1.5)

        let gifMutable = NSMutableData()
        let gifDest = try XCTUnwrap(
            CGImageDestinationCreateWithData(
                gifMutable as CFMutableData,
                UTType.gif.identifier as CFString,
                4,
                nil
            )
        )
        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: 0.08,
            ],
        ]
        for frame in [frame0Blank, frame1Faint, frame2Sharp, frame3Blank] {
            CGImageDestinationAddImage(gifDest, frame, frameProps as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(gifDest))
        let gifData = gifMutable as Data
        XCTAssertTrue(ImageTranscoder.isGifBytes(gifData))

        // `decodeAndNormalizeImage` must pick sharp Frame 2 instead of blank Frame 0
        let preprocessed = try OcrPreprocessEngine.decodeAndNormalizeImage(gifData)
        let selectedEnergy = OcrPreprocessEngine.computeCGImageTextEdgeEnergy(preprocessed.cgImage)
        XCTAssertGreaterThan(selectedEnergy, 1.5, "Expected sharpest GIF frame to be selected, got energy=\(selectedEnergy)")

        let ocrRes = try OfflineAiEngine.shared.recognizeImageData(gifData, format: "text")
        XCTAssertTrue(ocrRes.ok)
        XCTAssertTrue(
            ocrRes.text.uppercased().contains("SHARP") && ocrRes.text.contains("470"),
            "Unexpected multi-frame GIF OCR output: '\(ocrRes.text)'"
        )
    }

    // MARK: - 3. Nested Quote Lookahead Disambiguation, Alphanumeric-CJK Comma & Sentence-Final Middle-Dot Recovery

    func testV470OcrSmartFormatterNestedQuotesCommaAndTrailingMiddleDot() {
        // 3a. Nested double quotes inside speech/clause quotes -> outer `“...”` + inner `‘...’`
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("他说：“先测试“嵌套”效果。”"),
            "他说：“先测试‘嵌套’效果。”"
        )
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("他说:\"先测试\"嵌套\"效果.\""),
            "他说：“先测试‘嵌套’效果。”"
        )
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("报告指出：“所谓“零信任”并非“不信任”，而是持续验证。”"),
            "报告指出：“所谓‘零信任’并非‘不信任’，而是持续验证。”"
        )

        // 3b. Enumeration lists & sequential dialogues remain separate outer `“...”` pairs
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("“第一点”、“第二点”与“第三点”。"),
            "“第一点”、“第二点”与“第三点”。"
        )
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("支持两种方向：“左环绕”与“右环绕”。"),
            "支持两种方向：“左环绕”与“右环绕”。"
        )
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("甲说：“我同意。”乙说：“我也同意。”"),
            "甲说：“我同意。”乙说：“我也同意。”"
        )

        // 3c. `(离线版), 100%,立即完成·` -> `（离线版），100%，立即完成。`, preserving `1,000` and mid-name `卡尔·马克思`
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("(离线版), 100%,立即完成·"),
            "（离线版），100%，立即完成。"
        )
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("同步 1,000 条记录后 v4.7.0,立即生效•"),
            "同步 1,000 条记录后 v4.7.0，立即生效。"
        )
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("他说：“任务已完成·”"),
            "他说：“任务已完成。”"
        )
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("卡尔·马克思与弗里德里希·恩格斯的著作。"),
            "卡尔·马克思与弗里德里希·恩格斯的著作。"
        )
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("作者：卡尔·马克思"),
            "作者：卡尔·马克思"
        )
    }
}
