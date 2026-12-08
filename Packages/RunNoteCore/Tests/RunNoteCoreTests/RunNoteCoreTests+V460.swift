import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    // MARK: - 1. Natural Touch Pinch-to-Zoom Linear Resize Math, UI Contracts & `v4.6.0` Invariants

    func testV460NaturalPinchLinearImageResizeMathAndTouchUiContracts() throws {
        // 1a. Strict linearity (`widthPct = startPct * magnification`, zero jump at 99%..100%, zero rounding staircase in Double)
        let start: Double = 60.0
        let mags: [Double] = [0.40, 0.55, 0.75, 1.00, 1.25, 1.50, 1.65]
        for mag in mags {
            let exact = NoteCodec.computePinchLinearImageResizeDouble(startPct: start, magnification: mag, wrapMode: "none")
            XCTAssertEqual(exact, start * mag, accuracy: 1e-9)
        }

        // Smooth continuity right up to 99.4% -> 99.8% -> 100.0%
        XCTAssertEqual(
            NoteCodec.computePinchLinearImageResizeDouble(startPct: 80.0, magnification: 1.2425, wrapMode: "none"),
            99.4,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            NoteCodec.computePinchLinearImageResizeDouble(startPct: 80.0, magnification: 1.25, wrapMode: "none"),
            100.0,
            accuracy: 1e-9
        )

        // Clamping: `[20 ... 100]` for `"none"`, `[20 ... 65]` for `"left"` / `"right"`
        XCTAssertEqual(NoteCodec.computePinchLinearImageResizePercent(startPct: 80.0, magnification: 1.80, wrapMode: "none"), 100)
        XCTAssertEqual(NoteCodec.computePinchLinearImageResizePercent(startPct: 50.0, magnification: 0.20, wrapMode: "none"), 20)
        XCTAssertEqual(NoteCodec.computePinchLinearImageResizePercent(startPct: 45.0, magnification: 1.80, wrapMode: "left"), 65)
        XCTAssertEqual(NoteCodec.computePinchLinearImageResizePercent(startPct: 45.0, magnification: 1.80, wrapMode: "right"), 65)
        XCTAssertEqual(NoteCodec.computePinchLinearImageResizePercent(startPct: 45.0, magnification: 0.30, wrapMode: "right"), 20)

        // Non-finite / non-positive safety
        XCTAssertEqual(NoteCodec.computePinchLinearImageResizePercent(startPct: .nan, magnification: 0.5, wrapMode: "none"), 50)
        XCTAssertEqual(NoteCodec.computePinchLinearImageResizePercent(startPct: 70.0, magnification: -2.0, wrapMode: "none"), 70)
        XCTAssertEqual(NoteCodec.computePinchLinearImageResizePercent(startPct: 70.0, magnification: .infinity, wrapMode: "none"), 70)

        // 1b. Repo version & touch-pinch UI contract checks (no `↔` resize button, no `maxHeight: 680` deadzone, no `>= 99` snap)
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "4.9.2")

        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"4.9.2\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"40902\""))

        let componentsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteComponents.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(componentsSrc.contains("Text(\"↔\")"), "Corner ↔ resize handle button must be removed")
        XCTAssertFalse(componentsSrc.contains("maxHeight: 680"), "maxHeight: 680 deadzone cap must be removed")
        XCTAssertFalse(componentsSrc.contains("widthPercent >= 99"), "99%->100% width snap discontinuity must be removed")
        XCTAssertTrue(componentsSrc.contains("computePinchLinearImageResizeDouble"))
        XCTAssertTrue(componentsSrc.contains("onResizeAsset"))

        let editorSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteEditorView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(editorSrc.contains("onResizeAsset:"))
        XCTAssertTrue(editorSrc.contains("updateImageWidthByAssetId"))
    }

    // MARK: - 2. Punctuation Precision (`。`, `“...”`, `‘...’`), Katakana Lookalikes & Context-Aware Proofreading

    func testV460OcrSmartFormatterPunctuationQuotesKatakanaAndCollocations() {
        // 2a. Mis-oriented quotes + trailing `0` misread from `。`
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("”第一点”、”第二点”与”第三点”0"),
            "“第一点”、“第二点”与“第三点”。"
        )

        // 2b. Nested double & single quotes + Katakana `第ー章` + period inside quote + CJK colon
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("他说:\"请看'第ー章'的核心内容.\""),
            "他说：“请看‘第一章’的核心内容。”"
        )

        // 2c. Trailing `o` / `O` misread from hollow Chinese period `。` + spurious CJK OCR spaces
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("离线 识图 引擎 说：“识别 结果 非常 清晰o”"),
            "离线识图引擎说：“识别结果非常清晰。”"
        )
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("手触控双指缩放体验更加线性自然o"),
            "手触控双指缩放体验更加线性自然。"
        )

        // 2d. Technical tokens, versions, decimals, times, numbers, inch marks, English contractions, code & LaTeX preserved
        let mixedTech = "当前版本 v4.6.0 支持 3.14 倍缩放(离线版), 12:30 同步 1,000 条记录与 24\" 屏幕, 请 don't 担心 `key=\"val\"` 与 $E = mc^{2}$."
        let cleanedTech = OcrSmartFormatter.proofreadText(mixedTech)
        XCTAssertTrue(cleanedTech.contains("v4.6.0"), "Cleaned: \(cleanedTech)")
        XCTAssertTrue(cleanedTech.contains("3.14"), "Cleaned: \(cleanedTech)")
        XCTAssertTrue(cleanedTech.contains("（离线版），"), "Cleaned: \(cleanedTech)")
        XCTAssertTrue(cleanedTech.contains("12:30"), "Cleaned: \(cleanedTech)")
        XCTAssertTrue(cleanedTech.contains("1,000"), "Cleaned: \(cleanedTech)")
        XCTAssertTrue(cleanedTech.contains("24\""), "Cleaned: \(cleanedTech)")
        XCTAssertTrue(cleanedTech.contains("don't"), "Cleaned: \(cleanedTech)")
        XCTAssertTrue(cleanedTech.contains("`key=\"val\"`"), "Cleaned: \(cleanedTech)")
        XCTAssertTrue(cleanedTech.contains("$E = mc^{2}$"), "Cleaned: \(cleanedTech)")

        // 2e. Katakana lookalikes in Chinese vs genuine Japanese text with Hiragana
        XCTAssertEqual(
            OcrSmartFormatter.proofreadText("第ニ节：入ロ网关在ハ月完成统ーエ程能カ升级."),
            "第二节：入口网关在八月完成统一工程能力升级。"
        )
        let japaneseSentence = "これはカメラのテストです。"
        XCTAssertEqual(OcrSmartFormatter.proofreadText(japaneseSentence), japaneseSentence)

        // 2f. Numeric/unit lookalikes & high-certainty Chinese visual-confusion collocations
        let rawCollocations = "2O26年(二口二六年)周未在海拨3000米等侯自已的末来, 准确率达1O0%与l00%且误差O.35, 既使气侯多变也立既拔打问侯电话, 尚末本未倒置, 现己经准备就绪."
        let fixedCollocations = OcrSmartFormatter.proofreadText(rawCollocations)
        XCTAssertTrue(fixedCollocations.contains("2026年（二〇二六年）周末"), "Fixed: \(fixedCollocations)")
        XCTAssertTrue(fixedCollocations.contains("海拔3000米等候自己的未来，"), "Fixed: \(fixedCollocations)")
        XCTAssertTrue(fixedCollocations.contains("100%与100%"), "Fixed: \(fixedCollocations)")
        XCTAssertTrue(fixedCollocations.contains("0.35"), "Fixed: \(fixedCollocations)")
        XCTAssertTrue(fixedCollocations.contains("即使气候多变也立即拨打问候电话，"), "Fixed: \(fixedCollocations)")
        XCTAssertTrue(fixedCollocations.contains("尚未本末倒置，"), "Fixed: \(fixedCollocations)")
        XCTAssertTrue(fixedCollocations.contains("现已经准备就绪。"), "Fixed: \(fixedCollocations)")

        // 2g. Multi-candidate Vision scorer prefers intact `。` & balanced `“...”` within 0.08 confidence window
        let goodScore = OcrSmartFormatter.scoreVisionCandidate(text: "他说：“图片缩放要线性自然。”", confidence: 0.92)
        let droppedScore = OcrSmartFormatter.scoreVisionCandidate(text: "他说:\"图片缩放要线性自然", confidence: 0.96)
        XCTAssertGreaterThan(goodScore, droppedScore)

        let cleanCjkScore = OcrSmartFormatter.scoreVisionCandidate(text: "第一章统一架构。", confidence: 0.91)
        let lookalikeScore = OcrSmartFormatter.scoreVisionCandidate(text: "第ー章统ー架构o", confidence: 0.95)
        XCTAssertGreaterThan(cleanCjkScore, lookalikeScore)
    }

    // MARK: - 3. Smart Paragraph Reflow, Detached Small Punctuation Grouping & 2-Column Isolation

    func testV460SmartParagraphReflowDetachedPunctuationAndTwoColumnIsolation() throws {
        // 3a. Single-column document with title, metadata line, 2-line soft-wrapped paragraph (cross-line `自\n已` + cross-line quote + detached small `。`),
        //     indented 2nd paragraph, and numbered list items
        let singleColBoxes: [OcrLayoutBox] = [
            // Centered larger title (`height: 0.052 >= 1.28 * 0.034`)
            OcrLayoutBox(text: "润记智能排版说明", x: 0.28, y: 0.04, width: 0.44, height: 0.052),

            // Short key-value metadata line (`width = 0.34 < 0.78 * 0.84`)
            OcrLayoutBox(text: "版本：v4.6.0", x: 0.08, y: 0.13, width: 0.30, height: 0.034),

            // Paragraph 1, Line 1 (reaches right margin `maxX = 0.92`, ends with `"自"` + unclosed quote)
            OcrLayoutBox(text: "在手机端浏览图文笔记时，用户希望通过双指捏合让自", x: 0.08, y: 0.22, width: 0.84, height: 0.034),
            // Paragraph 1, Line 2 (continues at `x = 0.08` starting with `"已"` -> joins into `"自己"`, plus detached tiny `。` box of height `0.008`)
            OcrLayoutBox(text: "已的图片呈现”线性自然的触控体验”", x: 0.08, y: 0.272, width: 0.54, height: 0.034),
            OcrLayoutBox(text: "。", x: 0.625, y: 0.296, width: 0.012, height: 0.008),

            // Paragraph 2 (2-em first-line indent `x = 0.16`, `0.16 - 0.08 = 0.08 >= 1.35 * 0.034` -> preserved as distinct paragraph!)
            OcrLayoutBox(text: "第二段采用首行缩进排版，因此不会与上一段错误合并", x: 0.16, y: 0.33, width: 0.76, height: 0.034),
            OcrLayoutBox(text: "成同一行.", x: 0.08, y: 0.382, width: 0.18, height: 0.034),

            // Numbered list items -> preserved on separate lines!
            OcrLayoutBox(text: "1. 双指捏合直接线性缩放图片。", x: 0.08, y: 0.45, width: 0.52, height: 0.034),
            OcrLayoutBox(text: "2. 自动修复标点符号与断行排版。", x: 0.08, y: 0.502, width: 0.56, height: 0.034),
        ]

        let sortedSingle = OcrPreprocessEngine.sortLayoutBoxesReadingOrder(singleColBoxes)
        let lines = sortedSingle.text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 6, "Unexpected reflowed lines:\n\(sortedSingle.text)")
        XCTAssertEqual(lines[0], "润记智能排版说明")
        XCTAssertEqual(lines[1], "版本：v4.6.0")
        XCTAssertEqual(
            lines[2],
            "在手机端浏览图文笔记时，用户希望通过双指捏合让自己的图片呈现“线性自然的触控体验”。"
        )
        XCTAssertEqual(
            lines[3],
            "第二段采用首行缩进排版，因此不会与上一段错误合并成同一行。"
        )
        XCTAssertEqual(lines[4], "1. 双指捏合直接线性缩放图片。")
        XCTAssertEqual(lines[5], "2. 自动修复标点符号与断行排版。")

        // 3b. 2-Column XY-cut layout: soft-wrapped paragraphs reflow *within* Left Column and *within* Right Column independently
        let twoColBoxes: [OcrLayoutBox] = [
            OcrLayoutBox(text: "左栏首行介绍高精标点恢复与双指", x: 0.06, y: 0.12, width: 0.38, height: 0.035),
            OcrLayoutBox(text: "右栏首行介绍多栏递归纵横切分与", x: 0.56, y: 0.12, width: 0.38, height: 0.035),

            OcrLayoutBox(text: "线性缩放.", x: 0.06, y: 0.172, width: 0.16, height: 0.035),
            OcrLayoutBox(text: "智能分段.", x: 0.56, y: 0.172, width: 0.16, height: 0.035),
        ]
        let twoColSorted = OcrPreprocessEngine.sortLayoutBoxesReadingOrder(twoColBoxes)
        let twoColLines = twoColSorted.text.components(separatedBy: "\n")
        XCTAssertEqual(
            twoColLines,
            [
                "左栏首行介绍高精标点恢复与双指线性缩放。",
                "右栏首行介绍多栏递归纵横切分与智能分段。",
            ]
        )

        let twoColLayout = OcrLayoutEngine.reconstructLayout(from: twoColBoxes)
        XCTAssertTrue(twoColLayout.markdown.contains("左栏首行介绍高精标点恢复与双指线性缩放。"))
        XCTAssertTrue(twoColLayout.markdown.contains("右栏首行介绍多栏递归纵横切分与智能分段。"))

        // 3c. Sparse-page shadowed document enhancement black-point cap (`lowPt <= 110`) preserves anti-aliased light strokes/hollow periods
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let w = 640
        let h = 240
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
        // Shadowed paper gradient `128 -> 196` (`median ~ 162`, triggers low-contrast document enhancement)
        for col in stride(from: 0, to: w, by: 8) {
            let t = CGFloat(col) / CGFloat(max(1, w - 1))
            let g = (128.0 + 68.0 * t) / 255.0
            ctx.setFillColor(red: g, green: g, blue: g, alpha: 1.0)
            ctx.fill(CGRect(x: col, y: 0, width: 8, height: h))
        }
        // Tiny dark ink mark (`< 0.3%` pixels) + mid-gray anti-aliased patch at `(320, 120)` (`bg ~ 162`, patch `rawL ~ 115` -> `flatLuma ~ 174`)
        ctx.setFillColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1.0)
        ctx.fill(CGRect(x: 120, y: 112, width: 16, height: 16))
        ctx.setFillColor(red: 0.45, green: 0.45, blue: 0.45, alpha: 1.0)
        ctx.fill(CGRect(x: 312, y: 112, width: 16, height: 16))

        let rawCG = try XCTUnwrap(ctx.makeImage())
        let outPng = NSMutableData()
        let dest = try XCTUnwrap(
            CGImageDestinationCreateWithData(outPng as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(dest, rawCG, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let pre = try OcrPreprocessEngine.decodeAndNormalizeImage(outPng as Data)
        XCTAssertTrue(pre.didEnhanceLowContrast)

        var outBytes = [UInt8](repeating: 0, count: w * h * 4)
        _ = outBytes.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress,
               let c = CGContext(
                   data: base,
                   width: w,
                   height: h,
                   bitsPerComponent: 8,
                   bytesPerRow: w * 4,
                   space: sRGB,
                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
               ) {
                c.draw(pre.cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        // Center of mid-gray patch `(320, 120)` must NOT be crushed to black `< 30` (previously `lowPt = 175` crushed `flatLuma <= 175` to `~6`!)
        let patchCenterOff = (120 * w + 320) * 4
        XCTAssertGreaterThan(outBytes[patchCenterOff], 90)
    }
}
