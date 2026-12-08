import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    // MARK: - Synthetic Image & PDF Fixtures (`v4.5.0`)

    private func encodeCGImageToPngV450(_ cgImage: CGImage) throws -> Data {
        let out = NSMutableData()
        let dest = try XCTUnwrap(
            CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func drawCenteredBoldTextV450(
        in ctx: CGContext,
        text: String,
        fontSize: CGFloat,
        color: CGColor,
        rect: CGRect
    ) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
        ]
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
            return
        }
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let ox = rect.minX + max(16.0, (rect.width - bounds.width) * 0.5)
        let oy = rect.minY + max(12.0, (rect.height - bounds.height) * 0.5)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: ox, y: oy)
        CTLineDraw(line, ctx)
    }

    private func sampleImageLumaStatsV450(_ cgImage: CGImage) throws -> (minLuma: Double, maxLuma: Double, medianLuma: Double) {
        let w = cgImage.width
        let h = cgImage.height
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        let ok = rgba.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: sRGB,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        XCTAssertTrue(ok)

        var lumas: [Double] = []
        lumas.reserveCapacity((w * h) / 4 + 16)
        let step = (w >= 32 && h >= 32) ? 2 : 1
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                let off = (y * w + x) * 4
                let l = 0.299 * Double(rgba[off]) + 0.587 * Double(rgba[off + 1]) + 0.114 * Double(rgba[off + 2])
                lumas.append(l)
                x += step
            }
            y += step
        }
        lumas.sort()
        let minL = lumas.first ?? 0.0
        let maxL = lumas.last ?? 255.0
        let medL = lumas.isEmpty ? 255.0 : lumas[lumas.count / 2]
        return (minL, maxL, medL)
    }

    // MARK: - 1. Dark-Mode UI Screenshot & Transparent Light-Ink Sketch Auto-Inversion

    func testV450DarkModeAndTransparentLightInkAutoInversion() throws {
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let w = 960
        let h = 260

        // 1a. Opaque Dark-Mode UI Screenshot (`#121417` dark surface + bright `#F4F6F8` text)
        let darkCtx = try XCTUnwrap(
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
        darkCtx.setFillColor(red: 0.07, green: 0.08, blue: 0.09, alpha: 1.0)
        darkCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let lightInk = try XCTUnwrap(CGColor(colorSpace: sRGB, components: [0.96, 0.97, 0.98, 1.0]))
        drawCenteredBoldTextV450(
            in: darkCtx,
            text: "DARK MODE 450",
            fontSize: 74.0,
            color: lightInk,
            rect: CGRect(x: 0, y: 0, width: w, height: h)
        )
        let darkPng = try encodeCGImageToPngV450(try XCTUnwrap(darkCtx.makeImage()))

        let preDark = try OcrPreprocessEngine.decodeAndNormalizeImage(darkPng)
        XCTAssertTrue(preDark.didInvertDarkMode)
        XCTAssertFalse(preDark.didInvertTransparentLightInk)
        XCTAssertFalse(preDark.didEnhanceLowContrast)
        let darkOutStats = try sampleImageLumaStatsV450(preDark.cgImage)
        XCTAssertGreaterThan(darkOutStats.medianLuma, 225.0)
        XCTAssertLessThan(darkOutStats.minLuma, 35.0)

        let darkOcr = try OfflineAiEngine.shared.recognizeImageData(darkPng, format: "text")
        XCTAssertTrue(darkOcr.ok)
        XCTAssertTrue(
            darkOcr.text.uppercased().contains("DARK") && darkOcr.text.contains("450"),
            "Unexpected dark-mode OCR text: '\(darkOcr.text)'"
        )

        // 1b. Transparent Dark-Canvas Sketch with Pure White Ink Strokes (`alpha == 0` background + white text)
        var transBuf = [UInt8](repeating: 0, count: w * h * 4)
        let transCG: CGImage = try transBuf.withUnsafeMutableBytes { rawBuf in
            let base = try XCTUnwrap(rawBuf.baseAddress)
            let ctx = try XCTUnwrap(
                CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: sRGB,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            let pureWhite = try XCTUnwrap(CGColor(colorSpace: sRGB, components: [1.0, 1.0, 1.0, 1.0]))
            drawCenteredBoldTextV450(
                in: ctx,
                text: "WHITE INK 450",
                fontSize: 74.0,
                color: pureWhite,
                rect: CGRect(x: 0, y: 0, width: w, height: h)
            )
            return try XCTUnwrap(ctx.makeImage())
        }
        let transPng = try encodeCGImageToPngV450(transCG)

        let preTrans = try OcrPreprocessEngine.decodeAndNormalizeImage(transPng)
        XCTAssertTrue(preTrans.didInvertTransparentLightInk)
        XCTAssertFalse(preTrans.didInvertDarkMode)
        let transOutStats = try sampleImageLumaStatsV450(preTrans.cgImage)
        XCTAssertGreaterThan(transOutStats.medianLuma, 240.0)
        XCTAssertLessThan(transOutStats.minLuma, 30.0)

        let transOcr = try OfflineAiEngine.shared.recognizeImageData(transPng, format: "text")
        XCTAssertTrue(transOcr.ok)
        XCTAssertTrue(
            transOcr.text.uppercased().contains("WHITE") && transOcr.text.contains("450"),
            "Unexpected transparent light-ink OCR text: '\(transOcr.text)'"
        )
    }

    // MARK: - 2. Low-Contrast Shadowed Gray Document Enhancement vs Crisp Digital UI Preservation

    func testV450LowContrastShadowedDocumentEnhancementAndCrispUiPreservation() throws {
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let w = 960
        let h = 260

        // 2a. Shadowed low-contrast gray camera document photo (background luma gradient 116 -> 188, faded gray text luma ~78)
        let shadowCtx = try XCTUnwrap(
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
        for col in stride(from: 0, to: w, by: 8) {
            let t = CGFloat(col) / CGFloat(max(1, w - 1))
            let bgGray = (116.0 + 72.0 * t) / 255.0
            shadowCtx.setFillColor(red: bgGray, green: bgGray, blue: bgGray, alpha: 1.0)
            shadowCtx.fill(CGRect(x: col, y: 0, width: 8, height: h))
        }
        let fadedGrayInk = try XCTUnwrap(CGColor(colorSpace: sRGB, components: [0.30, 0.30, 0.30, 1.0]))
        drawCenteredBoldTextV450(
            in: shadowCtx,
            text: "SHADOW DOC 450",
            fontSize: 72.0,
            color: fadedGrayInk,
            rect: CGRect(x: 0, y: 0, width: w, height: h)
        )
        let shadowRawCG = try XCTUnwrap(shadowCtx.makeImage())
        let rawShadowStats = try sampleImageLumaStatsV450(shadowRawCG)
        let shadowPng = try encodeCGImageToPngV450(shadowRawCG)

        let preShadow = try OcrPreprocessEngine.decodeAndNormalizeImage(shadowPng)
        XCTAssertTrue(preShadow.didEnhanceLowContrast)
        XCTAssertFalse(preShadow.didInvertDarkMode)
        let enhancedStats = try sampleImageLumaStatsV450(preShadow.cgImage)
        XCTAssertGreaterThan(enhancedStats.medianLuma, rawShadowStats.medianLuma + 45.0)
        XCTAssertGreaterThan(enhancedStats.maxLuma - enhancedStats.minLuma, 200.0)

        let shadowOcr = try OfflineAiEngine.shared.recognizeImageData(shadowPng, format: "text")
        XCTAssertTrue(shadowOcr.ok)
        XCTAssertTrue(
            shadowOcr.text.uppercased().contains("SHADOW") && shadowOcr.text.contains("450"),
            "Unexpected shadowed document OCR text: '\(shadowOcr.text)'"
        )

        // 2b. Crisp high-contrast black-on-white digital UI image must remain completely untouched (`didEnhanceLowContrast == false`)
        let crispCtx = try XCTUnwrap(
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
        crispCtx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        crispCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let crispBlackInk = try XCTUnwrap(CGColor(colorSpace: sRGB, components: [0.04, 0.04, 0.04, 1.0]))
        drawCenteredBoldTextV450(
            in: crispCtx,
            text: "CRISP UI 450",
            fontSize: 72.0,
            color: crispBlackInk,
            rect: CGRect(x: 0, y: 0, width: w, height: h)
        )
        let crispPng = try encodeCGImageToPngV450(try XCTUnwrap(crispCtx.makeImage()))
        let preCrisp = try OcrPreprocessEngine.decodeAndNormalizeImage(crispPng)
        XCTAssertFalse(preCrisp.didInvertTransparentLightInk)
        XCTAssertFalse(preCrisp.didInvertDarkMode)
        XCTAssertFalse(preCrisp.didEnhanceLowContrast)
    }

    // MARK: - 3. Small `< 64px` Upscaling, `16px` White Border Padding & Exact Inverse `[0..1]` Box Mapping

    func testV450SmallCropUpscalingWhitePaddingAndExactInverseBoxMapping() throws {
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let smallW = 200
        let smallH = 40 // `< 64px` -> upscales by `64 / 40 = 1.6x` (`<= 2.5x`)
        let smallCtx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: smallW,
                height: smallH,
                bitsPerComponent: 8,
                bytesPerRow: smallW * 4,
                space: sRGB,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        )
        // Fill interior with dark gray so we can verify the outer 16px border is pure white `(255, 255, 255)`
        smallCtx.setFillColor(red: 0.25, green: 0.25, blue: 0.25, alpha: 1.0)
        smallCtx.fill(CGRect(x: 0, y: 0, width: smallW, height: smallH))
        let smallCG = try XCTUnwrap(smallCtx.makeImage())

        let prepared = try OcrPreprocessEngine.preparePaddedSlice(smallCG)
        XCTAssertEqual(prepared.padLeft, 16)
        XCTAssertEqual(prepared.padTop, 16)
        XCTAssertEqual(prepared.scaleX, 1.6, accuracy: 1e-6)
        XCTAssertEqual(prepared.scaleY, 1.6, accuracy: 1e-6)
        XCTAssertEqual(prepared.paddedWidth, 320 + 32)
        XCTAssertEqual(prepared.paddedHeight, 64 + 32)

        // Verify outer 16px border pixels are pure white `(255, 255, 255)`
        let pw = prepared.paddedWidth
        let ph = prepared.paddedHeight
        var padPixels = [UInt8](repeating: 0, count: pw * ph * 4)
        _ = padPixels.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress,
               let c = CGContext(
                   data: base,
                   width: pw,
                   height: ph,
                   bitsPerComponent: 8,
                   bytesPerRow: pw * 4,
                   space: sRGB,
                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
               ) {
                c.draw(prepared.cgImage, in: CGRect(x: 0, y: 0, width: pw, height: ph))
            }
        }
        for corner in [(4, 4), (pw - 5, 4), (4, ph - 5), (pw - 5, ph - 5)] {
            let off = (corner.1 * pw + corner.0) * 4
            XCTAssertEqual(padPixels[off], 255)
            XCTAssertEqual(padPixels[off + 1], 255)
            XCTAssertEqual(padPixels[off + 2], 255)
        }

        // Verify exact inverse coordinate mapping from Vision bottom-left padded space back to original `[0..1]` top-left space!
        // Target box in original 200x40 image: x in [20, 120] (0.10 .. 0.60), y_top in [10, 30] (0.25 .. 0.75)
        // In padded 352x96 top-left pixels: x in [16 + 32, 16 + 192] = [48, 208], y_top in [16 + 16, 16 + 48] = [32, 64]
        let visionBB = CGRect(
            x: 48.0 / Double(pw),
            y: 1.0 - (64.0 / Double(ph)),
            width: 160.0 / Double(pw),
            height: 32.0 / Double(ph)
        )
        let mapped = prepared.mapVisionBoxToOriginalNormalized(text: "TINY CROP", visionBoundingBox: visionBB)
        XCTAssertEqual(mapped.x, 0.10, accuracy: 1e-6)
        XCTAssertEqual(mapped.y, 0.25, accuracy: 1e-6)
        XCTAssertEqual(mapped.width, 0.50, accuracy: 1e-6)
        XCTAssertEqual(mapped.height, 0.50, accuracy: 1e-6)

        // Verify coarse orientation inverse point mapper (`0 / 90 / 180 / 270` CW)
        let p90 = OcrPreprocessEngine.mapUprightPointToOriginal(
            CGPoint(x: 30, y: 50),
            angleAppliedClockwise: 90,
            origWidth: 200,
            origHeight: 100
        )
        XCTAssertEqual(p90.x, 50.0, accuracy: 1e-6)
        XCTAssertEqual(p90.y, 70.0, accuracy: 1e-6)
    }

    // MARK: - 4. `2048px / 256px` Seam Deduplication & Ultra-Long Screenshot Slicing Across Text + Markdown

    func testV450OverlappedSeamDeduplicationAndUltraLongSlicedOcr() throws {
        let (intervals, cuts) = OcrPreprocessEngine.computeSliceIntervals(axisLength: 3840)
        XCTAssertEqual(intervals.count, 2)
        XCTAssertEqual(intervals[0].start, 0)
        XCTAssertEqual(intervals[0].end, 2048)
        XCTAssertEqual(intervals[1].start, 1792)
        XCTAssertEqual(intervals[1].end, 3840)
        XCTAssertEqual(cuts.count, 1)
        XCTAssertEqual(cuts[0], 1920.0, accuracy: 1e-6)

        // Seam candidates:
        // 1. Distinct line above seam in slice 0 (`y: 1700..1736`)
        // 2. Duplicate line right at `y = 2000..2038` seen in both slice 0 (close to bottom edge `2048`, `edgeDist = 29`)
        //    and slice 1 (farther from top edge `1792`, `edgeDist = 227`) -> slice 1 candidate must win!
        // 3. Clipped/partial duplicate at `y = 1910..1946` (`containment > 0.65`, edit similarity >= 0.60) -> deduplicated!
        // 4. Distinct adjacent line right below `y = 2048` (`y: 2054..2090`) in slice 1 -> preserved!
        let cands: [OcrSliceCandidate] = [
            OcrSliceCandidate(x1: 80, y1: 1700, x2: 620, y2: 1736, text: "接缝上方独立行", score: 0.96, edgeDist: 330.0, sliceIndex: 0),
            OcrSliceCandidate(x1: 80, y1: 1910, x2: 640, y2: 1946, text: "跨切片完整标题行", score: 0.97, edgeDist: 120.0, sliceIndex: 0),
            OcrSliceCandidate(x1: 82, y1: 1912, x2: 490, y2: 1944, text: "跨切片完整标题", score: 0.84, edgeDist: 136.0, sliceIndex: 1),
            OcrSliceCandidate(x1: 80, y1: 2000, x2: 640, y2: 2038, text: "靠近2048边界行残缺", score: 0.82, edgeDist: 29.0, sliceIndex: 0),
            OcrSliceCandidate(x1: 80, y1: 2001, x2: 642, y2: 2039, text: "靠近2048边界行完整识别", score: 0.98, edgeDist: 228.0, sliceIndex: 1),
            OcrSliceCandidate(x1: 80, y1: 2054, x2: 640, y2: 2090, text: "接缝下方相邻独立行", score: 0.95, edgeDist: 280.0, sliceIndex: 1),
        ]

        let deduped = OcrPreprocessEngine.deduplicateSeamCandidates(cands, cuts: cuts, vertical: true)
        XCTAssertEqual(deduped.count, 4)
        let keptTexts = Set(deduped.map(\.text))
        XCTAssertTrue(keptTexts.contains("接缝上方独立行"))
        XCTAssertTrue(keptTexts.contains("靠近2048边界行完整识别"))
        XCTAssertFalse(keptTexts.contains("靠近2048边界行残缺"))
        XCTAssertTrue(keptTexts.contains("接缝下方相邻独立行"))

        // End-to-end ultra-long screenshot (`960 x 3840`, aspect = 4.0) through BOTH `recognizeImageData(format: "text")` AND `OcrLayoutEngine`!
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let longW = 960
        let longH = 3840
        let longCtx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: longW,
                height: longH,
                bitsPerComponent: 8,
                bytesPerRow: longW * 4,
                space: sRGB,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        )
        longCtx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        longCtx.fill(CGRect(x: 0, y: 0, width: longW, height: longH))
        let darkInk = try XCTUnwrap(CGColor(colorSpace: sRGB, components: [0.05, 0.05, 0.05, 1.0]))

        // Note CGContext Y=0 is bottom, Y=longH is top:
        // Top band (`y_top ~ 300` -> `cgY ~ 3460`)
        drawCenteredBoldTextV450(
            in: longCtx,
            text: "HEADER BAND 101",
            fontSize: 64.0,
            color: darkInk,
            rect: CGRect(x: 40, y: 3440, width: 880, height: 120)
        )
        // Seam overlap band (`y_top ~ 1920` -> `cgY ~ 1860`, inside BOTH [0..2048] and [1792..3840])
        drawCenteredBoldTextV450(
            in: longCtx,
            text: "SEAM OVERLAP 202",
            fontSize: 64.0,
            color: darkInk,
            rect: CGRect(x: 40, y: 1860, width: 880, height: 120)
        )
        // Bottom band (`y_top ~ 3500` -> `cgY ~ 240`)
        drawCenteredBoldTextV450(
            in: longCtx,
            text: "FOOTER BAND 303",
            fontSize: 64.0,
            color: darkInk,
            rect: CGRect(x: 40, y: 240, width: 880, height: 120)
        )

        let longPng = try encodeCGImageToPngV450(try XCTUnwrap(longCtx.makeImage()))
        let plainLong = try OfflineAiEngine.shared.recognizeImageData(longPng, format: "text")
        XCTAssertTrue(plainLong.ok)
        let upperPlain = plainLong.text.uppercased()
        XCTAssertTrue(upperPlain.contains("101") && upperPlain.contains("202") && upperPlain.contains("303"), "Long text OCR: '\(plainLong.text)'")
        let seamOccurrencesPlain = upperPlain.components(separatedBy: "202").count - 1
        XCTAssertEqual(seamOccurrencesPlain, 1, "Seam line must not be duplicated in plain text: '\(plainLong.text)'")

        let layoutLong = try OcrLayoutEngine.recognizeLayout(imageData: longPng)
        let upperMd = layoutLong.markdown.uppercased()
        XCTAssertTrue(upperMd.contains("101") && upperMd.contains("202") && upperMd.contains("303"), "Long layout MD: '\(layoutLong.markdown)'")
        let seamOccurrencesMd = upperMd.components(separatedBy: "202").count - 1
        XCTAssertEqual(seamOccurrencesMd, 1, "Seam line must not be duplicated in layout markdown: '\(layoutLong.markdown)'")
    }

    // MARK: - 5. Recursive XY-Cut 2-Column Reading Order + Intact Multi-Column Table Preservation

    func testV450RecursiveXYCutMultiColumnReadingOrderAndTablePreservation() throws {
        let boxes: [OcrLayoutBox] = [
            // Full-width spanning title
            OcrLayoutBox(text: "双栏学术排版与底部数据表联合测试", x: 0.16, y: 0.04, width: 0.68, height: 0.042),

            // 2-Column prose section (left column x: 0.06..0.44, right column x: 0.56..0.94, identical horizontal Y baselines!)
            OcrLayoutBox(text: "左栏第一行离线高精视觉预处理引擎", x: 0.06, y: 0.14, width: 0.38, height: 0.036),
            OcrLayoutBox(text: "右栏第一行递归纵横切分阅读顺序算法", x: 0.56, y: 0.14, width: 0.38, height: 0.036),

            OcrLayoutBox(text: "左栏第二行暗色截图与透明白墨自动反相", x: 0.06, y: 0.21, width: 0.38, height: 0.036),
            OcrLayoutBox(text: "右栏第二行矢量文档无损直通快速提取", x: 0.56, y: 0.21, width: 0.38, height: 0.036),

            OcrLayoutBox(text: "左栏第三行超长滚动截图接缝智能去重", x: 0.06, y: 0.28, width: 0.38, height: 0.036),
            OcrLayoutBox(text: "右栏第三行端到端零明文多端同步架构", x: 0.56, y: 0.28, width: 0.38, height: 0.036),

            // Bottom 3-column table separated by section whitespace (`y >= 0.48`)
            OcrLayoutBox(text: "模块", x: 0.10, y: 0.50, width: 0.12, height: 0.036),
            OcrLayoutBox(text: "准确率", x: 0.44, y: 0.50, width: 0.14, height: 0.036),
            OcrLayoutBox(text: "耗时", x: 0.76, y: 0.50, width: 0.12, height: 0.036),

            OcrLayoutBox(text: "阴影增强", x: 0.10, y: 0.58, width: 0.16, height: 0.036),
            OcrLayoutBox(text: "99.4%", x: 0.44, y: 0.58, width: 0.12, height: 0.036),
            OcrLayoutBox(text: "4ms", x: 0.76, y: 0.58, width: 0.10, height: 0.036),

            OcrLayoutBox(text: "双栏切分", x: 0.10, y: 0.66, width: 0.16, height: 0.036),
            OcrLayoutBox(text: "99.8%", x: 0.44, y: 0.66, width: 0.12, height: 0.036),
            OcrLayoutBox(text: "1ms", x: 0.76, y: 0.66, width: 0.10, height: 0.036),
        ]

        let sorted = OcrPreprocessEngine.sortLayoutBoxesReadingOrder(boxes)
        let text = sorted.text

        let rTitle = try XCTUnwrap(text.range(of: "双栏学术排版")?.lowerBound)
        let rL1 = try XCTUnwrap(text.range(of: "左栏第一行")?.lowerBound)
        let rL2 = try XCTUnwrap(text.range(of: "左栏第二行")?.lowerBound)
        let rL3 = try XCTUnwrap(text.range(of: "左栏第三行")?.lowerBound)
        let rR1 = try XCTUnwrap(text.range(of: "右栏第一行")?.lowerBound)
        let rR2 = try XCTUnwrap(text.range(of: "右栏第二行")?.lowerBound)
        let rR3 = try XCTUnwrap(text.range(of: "右栏第三行")?.lowerBound)

        XCTAssertLessThan(rTitle, rL1)
        XCTAssertLessThan(rL1, rL2)
        XCTAssertLessThan(rL2, rL3)
        XCTAssertLessThan(rL3, rR1, "All Left Column lines must precede Right Column lines: '\(text)'")
        XCTAssertLessThan(rR1, rR2)
        XCTAssertLessThan(rR2, rR3)

        // Verify `OcrLayoutEngine.reconstructLayout` ALSO keeps the 2-column prose as ordered paragraphs while reconstructing the bottom GFM table!
        let layout = OcrLayoutEngine.reconstructLayout(from: boxes)
        XCTAssertTrue(layout.hasTable)
        XCTAssertTrue(layout.tableMarkdown.contains("| 模块 | 准确率 | 耗时 |"))
        XCTAssertTrue(layout.tableMarkdown.contains("| 阴影增强 | 99.4% | 4ms |"))
        let mdL3 = try XCTUnwrap(layout.markdown.range(of: "左栏第三行")?.lowerBound)
        let mdR1 = try XCTUnwrap(layout.markdown.range(of: "右栏第一行")?.lowerBound)
        let mdTbl = try XCTUnwrap(layout.markdown.range(of: "| 模块 | 准确率 | 耗时 |")?.lowerBound)
        XCTAssertLessThan(mdL3, mdR1)
        XCTAssertLessThan(mdR1, mdTbl)
    }

    // MARK: - 6. Digital Vector PDF Fast-Path, Scanned Raster PDF `2600px` Fallback, 90° Auto-Orient & `v4.5.0` Invariants

    func testV450VectorAndScannedPdfFastPathAutoOrientAndVersionInvariants() throws {
        // 6a. Verify `VERSION == 4.8.0`, `project.yml` == `4.8.0` / `40800`, and `defaultOcrRenderMaxEdge == 2600`
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "4.9.0")
        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"4.9.0\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"40900\""))
        XCTAssertEqual(PdfZoneProcessor.defaultOcrRenderMaxEdge, 2600)

        // 6b. PUA / replacement-char garbled font validation check
        XCTAssertTrue(OcrPreprocessEngine.isCleanEmbeddedPdfText("RunNote 4.5.0 Digital Vector Fast-Path Lossless Text Layer!"))
        XCTAssertFalse(OcrPreprocessEngine.isCleanEmbeddedPdfText("Short text"))
        XCTAssertFalse(OcrPreprocessEngine.isCleanEmbeddedPdfText("Garbled font \u{E012}\u{E013} with private use glyphs 12345678901234567890"))
        XCTAssertFalse(OcrPreprocessEngine.isCleanEmbeddedPdfText("Replacement char \u{FFFD} broken ToUnicode CMap 12345678901234567890"))

        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let darkInk = try XCTUnwrap(CGColor(colorSpace: sRGB, components: [0.05, 0.05, 0.05, 1.0]))

        // 6c. Digital Vector PDF (`>= 24` clean embedded characters, zero raster images) -> 100% lossless vector extraction
        let vectorPdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        do {
            let consumer = try XCTUnwrap(CGDataConsumer(data: vectorPdfData as CFMutableData))
            let pdfCtx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
            pdfCtx.beginPDFPage(nil)
            drawCenteredBoldTextV450(
                in: pdfCtx,
                text: "VECTOR FAST PATH 450 DIGITAL DOCUMENT LAYER",
                fontSize: 22.0,
                color: darkInk,
                rect: CGRect(x: 40, y: 420, width: 532, height: 80)
            )
            pdfCtx.endPDFPage()
            pdfCtx.closePDF()
        }

        let vectorDoc = try XCTUnwrap(PDFDocument(data: vectorPdfData as Data))
        let vectorPage = try XCTUnwrap(vectorDoc.page(at: 0))
        let extractedNative = OcrPreprocessEngine.extractCleanNativePdfPageText(vectorPage)
        XCTAssertNotNil(extractedNative)
        XCTAssertTrue(extractedNative?.contains("VECTOR FAST PATH 450") == true)

        let vectorOcrRes = try OfflineAiEngine.shared.recognizeImageData(vectorPdfData as Data, format: "text")
        XCTAssertTrue(vectorOcrRes.ok)
        XCTAssertTrue(vectorOcrRes.text.contains("VECTOR FAST PATH 450"))

        // 6d. Pure Scanned Raster PDF (image-only page with zero digital text layer -> `extractCleanNativePdfPageText == nil` -> `2600px` Vision OCR!)
        let bitmapCtx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 1000,
                height: 320,
                bitsPerComponent: 8,
                bytesPerRow: 1000 * 4,
                space: sRGB,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        )
        bitmapCtx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        bitmapCtx.fill(CGRect(x: 0, y: 0, width: 1000, height: 320))
        drawCenteredBoldTextV450(
            in: bitmapCtx,
            text: "SCANNED RASTER 450",
            fontSize: 72.0,
            color: darkInk,
            rect: CGRect(x: 0, y: 0, width: 1000, height: 320)
        )
        let rasterStampCG = try XCTUnwrap(bitmapCtx.makeImage())

        let scannedPdfData = NSMutableData()
        do {
            let consumer = try XCTUnwrap(CGDataConsumer(data: scannedPdfData as CFMutableData))
            let pdfCtx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
            pdfCtx.beginPDFPage(nil)
            pdfCtx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            pdfCtx.fill(mediaBox)
            pdfCtx.draw(rasterStampCG, in: CGRect(x: 56, y: 360, width: 500, height: 160))
            pdfCtx.endPDFPage()
            pdfCtx.closePDF()
        }

        let scannedDoc = try XCTUnwrap(PDFDocument(data: scannedPdfData as Data))
        let scannedPage = try XCTUnwrap(scannedDoc.page(at: 0))
        XCTAssertNil(OcrPreprocessEngine.extractCleanNativePdfPageText(scannedPage))

        let scannedOcrRes = try OfflineAiEngine.shared.recognizeImageData(scannedPdfData as Data, format: "text")
        XCTAssertTrue(scannedOcrRes.ok)
        XCTAssertTrue(
            scannedOcrRes.text.uppercased().contains("SCANNED") && scannedOcrRes.text.contains("450"),
            "Unexpected scanned PDF OCR text: '\(scannedOcrRes.text)'"
        )

        // 6e. Coarse 90° rotated image auto-orientation recovery (`orientation == 1` baked sideways into pixels)
        if let rotated90CG = OcrPreprocessEngine.rotateCGImageClockwise(rasterStampCG, degrees: 90) {
            let rotatedPng = try encodeCGImageToPngV450(rotated90CG)
            let rotRes = try OfflineAiEngine.shared.recognizeImageData(rotatedPng, format: "text")
            XCTAssertTrue(rotRes.ok)
            XCTAssertTrue(
                rotRes.text.uppercased().contains("SCANNED") && rotRes.text.contains("450"),
                "Unexpected 90-degree auto-oriented OCR text: '\(rotRes.text)'"
            )
        }
    }
}
