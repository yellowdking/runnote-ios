import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - PDF Ink Annotation Model

public struct PdfInkStroke: Codable, Sendable, Equatable {
    public var tool: String // "pen" | "highlighter"
    public var colorHex: String
    public var lineWidth: Double
    public var points: [[Double]] // Normalized 0...1 in upright top-left page coordinates

    public init(
        tool: String = "pen",
        colorHex: String = "#D94B4B",
        lineWidth: Double = 2.8,
        points: [[Double]] = []
    ) {
        let normalizedTool = tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.tool = (normalizedTool == "highlighter") ? "highlighter" : "pen"
        let trimmedHex = colorHex.trimmingCharacters(in: .whitespacesAndNewlines)
        self.colorHex = trimmedHex.isEmpty ? "#D94B4B" : trimmedHex
        self.lineWidth = lineWidth.isFinite ? max(0.5, min(60.0, lineWidth)) : 2.8
        self.points = points
    }
}

// MARK: - Cross-Platform PDF Ink & Note Long-Image / Multi-Page PDF Exporter

public enum PdfAndImageExporter {
    public static let a4WidthPt: CGFloat = 595.28
    public static let a4HeightPt: CGFloat = 841.89
    private static let logicalCanvasWidthPt: CGFloat = 620.0
    private static let horizontalPaddingPt: CGFloat = 44.0
    private static let maxLongPngHeightPx: Int = 24_000
    private static let renderBandMaxHeightPx: Int = 8_192

    // Warm-paper celadon palette (sRGB)
    private static let paperRGB: (UInt8, UInt8, UInt8) = (250, 248, 243) // #FAF8F3
    private static let insetRGB: (CGFloat, CGFloat, CGFloat) = (0.945, 0.937, 0.914) // #F1EFE9
    private static let surfaceRGB: (CGFloat, CGFloat, CGFloat) = (0.992, 0.988, 0.976) // #FDFCF9
    private static let inkPrimaryRGB: (CGFloat, CGFloat, CGFloat) = (0.137, 0.169, 0.153) // #232B27
    private static let inkSecondaryRGB: (CGFloat, CGFloat, CGFloat) = (0.357, 0.408, 0.384) // #5B6862
    private static let inkMutedRGB: (CGFloat, CGFloat, CGFloat) = (0.545, 0.592, 0.569) // #8B9791
    private static let accentRGB: (CGFloat, CGFloat, CGFloat) = (0.294, 0.545, 0.471) // #4B8B78
    private static let accentSoftRGB: (CGFloat, CGFloat, CGFloat) = (0.898, 0.945, 0.925) // #E5F1EC
    private static let borderRGB: (CGFloat, CGFloat, CGFloat) = (0.878, 0.867, 0.827) // #E0DDD3
    private static let pdfCoralRGB: (CGFloat, CGFloat, CGFloat) = (0.855, 0.318, 0.294) // #DA514B

    // MARK: - 1. PDF Metadata Inspection & Vector + Ink Rendering

    public static func inspectPdfMetadata(_ pdfData: Data) -> (pageCount: Int, extractedText: String) {
        guard !pdfData.isEmpty, let doc = PDFDocument(data: pdfData), !doc.isLocked else {
            return (0, "")
        }
        let count = doc.pageCount
        guard count > 0 else { return (0, "") }

        var snippets: [String] = []
        var totalChars = 0
        let maxPagesToScan = min(count, 200)
        let maxExtractedChars = 12_000

        for idx in 0..<maxPagesToScan {
            if totalChars >= maxExtractedChars { break }
            guard let raw = doc.page(at: idx)?.string else { continue }
            let collapsed = raw
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !collapsed.isEmpty else { continue }
            let remaining = maxExtractedChars - totalChars
            let piece = String(collapsed.prefix(remaining))
            snippets.append(piece)
            totalChars += piece.count
        }
        return (count, snippets.joined(separator: "\n"))
    }

    /// Renders original `PDFPage` vector content + overlaid pen/highlighter `CGContext` strokes into PDF `Data`.
    /// `annotationsByPage` uses 0-based page indices (`0..<pageCount`), with fallback lookup for 1-based keys if `0` is absent.
    public static func renderAnnotatedPdf(
        originalPdfData: Data,
        annotationsByPage: [Int: [PdfInkStroke]]
    ) throws -> Data {
        guard !originalPdfData.isEmpty, let srcDoc = PDFDocument(data: originalPdfData) else {
            throw VaultError.invalidArgument("无效的 PDF 文件")
        }
        guard !srcDoc.isLocked else {
            throw VaultError.invalidArgument("文件已加密")
        }
        let totalPages = srcDoc.pageCount
        guard totalPages > 0 else {
            throw VaultError.invalidArgument("文件无有效页面")
        }

        let useOneBasedFallback = !annotationsByPage.isEmpty
            && annotationsByPage[0] == nil
            && (annotationsByPage.keys.min() ?? 0) >= 1
            && (annotationsByPage.keys.max() ?? 0) <= totalPages
            && annotationsByPage[totalPages] != nil

        let outData = NSMutableData()
        guard let consumer = CGDataConsumer(data: outData as CFMutableData) else {
            throw VaultError.ioError("导出失败")
        }

        let firstPts = srcDoc.page(at: 0).map { PdfZoneProcessor.uprightPageSize(for: $0) }
            ?? CGSize(width: a4WidthPt, height: a4HeightPt)
        var initialMediaBox = CGRect(origin: .zero, size: firstPts)
        guard let pdfCtx = CGContext(consumer: consumer, mediaBox: &initialMediaBox, nil) else {
            throw VaultError.ioError("导出失败")
        }

        for pageIdx in 0..<totalPages {
            autoreleasepool {
                guard let page = srcDoc.page(at: pageIdx) else { return }
                let pts = PdfZoneProcessor.uprightPageSize(for: page)
                var pageBox = CGRect(origin: .zero, size: pts)
                let boxData = Swift.withUnsafeBytes(of: &pageBox) { Data($0) } as CFData
                let pageInfo: [CFString: Any] = [kCGPDFContextMediaBox: boxData]
                pdfCtx.beginPDFPage(pageInfo as CFDictionary)

                if let cgPage = page.pageRef {
                    pdfCtx.saveGState()
                    pdfCtx.concatenate(page.transform(for: .cropBox))
                    pdfCtx.drawPDFPage(cgPage)
                    pdfCtx.restoreGState()
                }

                let strokes = annotationsByPage[pageIdx]
                    ?? (useOneBasedFallback ? (annotationsByPage[pageIdx + 1] ?? []) : [])
                if !strokes.isEmpty {
                    drawInkStrokes(strokes, in: pdfCtx, pageSize: pts)
                }

                pdfCtx.endPDFPage()
            }
        }

        pdfCtx.closePDF()
        return outData as Data
    }

    // MARK: - 2. Note Export to High-Res Long PNG & Multi-Page A4 PDF

    public static func exportNoteAsLongPng(
        note: Note,
        vault: VaultManager,
        widthPx: Int = 1240
    ) throws -> Data {
        let clampedWidthPx = max(480, min(2480, widthPx))
        let docLayout = buildNoteLayout(note: note, vault: vault)
        var scale = CGFloat(clampedWidthPx) / logicalCanvasWidthPt
        var totalHeightPx = max(240, Int(ceil(docLayout.totalHeightPt * scale)))

        if totalHeightPx > maxLongPngHeightPx {
            scale = CGFloat(maxLongPngHeightPx) / max(1.0, docLayout.totalHeightPt)
            totalHeightPx = maxLongPngHeightPx
        }
        let effectiveWidthPx = max(320, Int(round(logicalCanvasWidthPt * scale)))

        guard let rendered = renderBandBitmap(
            layout: docLayout,
            bandTopPt: 0.0,
            bandHeightPt: docLayout.totalHeightPt,
            widthPx: effectiveWidthPx,
            heightPx: totalHeightPx,
            scale: scale
        ) else {
            throw VaultError.ioError("导出失败")
        }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw VaultError.ioError("导出失败")
        }
        CGImageDestinationAddImage(dest, rendered.cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw VaultError.ioError("导出失败")
        }
        return out as Data
    }

    public static func exportNoteAsPdf(
        note: Note,
        vault: VaultManager
    ) throws -> Data {
        let renderWidthPx = 1240
        let scale = CGFloat(renderWidthPx) / logicalCanvasWidthPt
        let docLayout = buildNoteLayout(note: note, vault: vault)
        let totalHeightPx = max(240, Int(ceil(docLayout.totalHeightPt * scale)))

        let topMarginPt: CGFloat = 34.0
        let bottomMarginPt: CGFloat = 36.0
        let printableHeightPt = a4HeightPt - topMarginPt - bottomMarginPt
        let pxPerA4Pt = CGFloat(renderWidthPx) / a4WidthPt
        let targetSliceHeightPx = max(400, Int(floor(printableHeightPt * pxPerA4Pt)))

        var pageSlices: [CGImage] = []
        var cursorPx = 0

        while cursorPx < totalHeightPx {
            let remainingPx = totalHeightPx - cursorPx
            let bandHeightPx = min(remainingPx, max(targetSliceHeightPx + 240, renderBandMaxHeightPx))
            let bandTopPt = CGFloat(cursorPx) / scale
            let bandHeightPt = CGFloat(bandHeightPx) / scale

            var advancedInBand = 0
            try autoreleasepool {
                guard let band = renderBandBitmap(
                    layout: docLayout,
                    bandTopPt: bandTopPt,
                    bandHeightPt: bandHeightPt,
                    widthPx: renderWidthPx,
                    heightPx: bandHeightPx,
                    scale: scale
                ) else {
                    throw VaultError.ioError("导出失败")
                }

                var localRow = 0
                while localRow < bandHeightPx {
                    let leftInBand = bandHeightPx - localRow
                    let isLastBand = (cursorPx + bandHeightPx >= totalHeightPx)

                    if leftInBand <= targetSliceHeightPx {
                        if isLastBand {
                            let h = max(1, leftInBand)
                            if let cropped = band.cgImage.cropping(
                                to: CGRect(x: 0, y: localRow, width: renderWidthPx, height: h)
                            ) {
                                pageSlices.append(cropped)
                            }
                            localRow = bandHeightPx
                        }
                        break
                    }

                    let idealCut = localRow + targetSliceHeightPx
                    let minCut = localRow + max(220, Int(Double(targetSliceHeightPx) * 0.56))
                    let chosenCut = findCleanPageBreakRow(
                        pixels: band.pixels,
                        widthPx: renderWidthPx,
                        heightPx: bandHeightPx,
                        bytesPerRow: band.bytesPerRow,
                        minRow: minCut,
                        idealRow: min(bandHeightPx - 1, idealCut)
                    )
                    let sliceH = max(200, chosenCut - localRow)
                    if let cropped = band.cgImage.cropping(
                        to: CGRect(x: 0, y: localRow, width: renderWidthPx, height: sliceH)
                    ) {
                        pageSlices.append(cropped)
                    }
                    localRow += sliceH
                }
                advancedInBand = max(1, localRow)
            }
            cursorPx += advancedInBand
        }

        guard !pageSlices.isEmpty else {
            throw VaultError.ioError("导出失败")
        }

        let outData = NSMutableData()
        guard let consumer = CGDataConsumer(data: outData as CFMutableData) else {
            throw VaultError.ioError("导出失败")
        }
        var mediaBox = CGRect(x: 0, y: 0, width: a4WidthPt, height: a4HeightPt)
        guard let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw VaultError.ioError("导出失败")
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let boxData = Swift.withUnsafeBytes(of: &mediaBox) { Data($0) } as CFData
        let pageInfo: [CFString: Any] = [kCGPDFContextMediaBox: boxData]
        let totalPageCount = pageSlices.count

        for (idx, sliceImg) in pageSlices.enumerated() {
            pdfCtx.beginPDFPage(pageInfo as CFDictionary)

            // Warm-paper page background
            pdfCtx.setFillColor(
                CGColor(
                    colorSpace: colorSpace,
                    components: [
                        CGFloat(paperRGB.0) / 255.0,
                        CGFloat(paperRGB.1) / 255.0,
                        CGFloat(paperRGB.2) / 255.0,
                        1.0,
                    ]
                )!
            )
            pdfCtx.fill(mediaBox)

            let sliceHeightPt = min(printableHeightPt, CGFloat(sliceImg.height) / pxPerA4Pt)
            let destRect = CGRect(
                x: 0,
                y: a4HeightPt - topMarginPt - sliceHeightPt,
                width: a4WidthPt,
                height: sliceHeightPt
            )
            pdfCtx.interpolationQuality = .high
            pdfCtx.draw(sliceImg, in: destRect)

            if totalPageCount > 1 {
                drawPageFooterNumber(
                    ctx: pdfCtx,
                    colorSpace: colorSpace,
                    pageNumber: idx + 1,
                    totalPages: totalPageCount
                )
            }

            pdfCtx.endPDFPage()
        }

        pdfCtx.closePDF()
        return outData as Data
    }

    // MARK: - Private Ink Drawing Helpers

    private static func drawInkStrokes(_ strokes: [PdfInkStroke], in ctx: CGContext, pageSize: CGSize) {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        for stroke in strokes {
            let validPts: [CGPoint] = stroke.points.compactMap { pair in
                guard pair.count >= 2, pair[0].isFinite, pair[1].isFinite else { return nil }
                let nx = min(1.0, max(0.0, pair[0]))
                let ny = min(1.0, max(0.0, pair[1]))
                return CGPoint(
                    x: CGFloat(nx) * pageSize.width,
                    y: (1.0 - CGFloat(ny)) * pageSize.height
                )
            }
            guard !validPts.isEmpty else { continue }
            let isHighlighter = stroke.tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "highlighter"
            let alpha: CGFloat = isHighlighter ? 0.36 : 0.96
            let comps = parseHexComponents(stroke.colorHex, alpha: alpha)
            guard let cgColor = CGColor(colorSpace: colorSpace, components: comps) else { continue }
            let defaultW = isHighlighter ? 16.0 : 2.8
            let width = CGFloat(max(0.8, min(60.0, stroke.lineWidth.isFinite ? stroke.lineWidth : defaultW)))

            ctx.saveGState()
            ctx.setBlendMode(isHighlighter ? .multiply : .normal)
            ctx.setStrokeColor(cgColor)
            ctx.setFillColor(cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            if validPts.count == 1 {
                let p = validPts[0]
                let r = width * 0.5
                ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2.0, height: r * 2.0))
            } else {
                let path = CGMutablePath()
                path.move(to: validPts[0])
                if validPts.count == 2 {
                    path.addLine(to: validPts[1])
                } else {
                    for i in 1..<(validPts.count - 1) {
                        let mid = CGPoint(
                            x: (validPts[i].x + validPts[i + 1].x) * 0.5,
                            y: (validPts[i].y + validPts[i + 1].y) * 0.5
                        )
                        path.addQuadCurve(to: mid, control: validPts[i])
                    }
                    if let last = validPts.last {
                        path.addLine(to: last)
                    }
                }
                ctx.addPath(path)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    public static func parseHexComponents(_ hex: String, alpha: CGFloat = 1.0) -> [CGFloat] {
        var clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("#") { clean.removeFirst() }
        if clean.count == 6, let val = UInt32(clean, radix: 16) {
            let r = CGFloat((val >> 16) & 0xFF) / 255.0
            let g = CGFloat((val >> 8) & 0xFF) / 255.0
            let b = CGFloat(val & 0xFF) / 255.0
            return [r, g, b, alpha]
        }
        return [0.851, 0.294, 0.294, alpha]
    }

    private static func drawPageFooterNumber(
        ctx: CGContext,
        colorSpace: CGColorSpace,
        pageNumber: Int,
        totalPages: Int
    ) {
        let label = "\(pageNumber) / \(totalPages)"
        let font = makeFont(size: 9.5, bold: false)
        let mutedColor = CGColor(
            colorSpace: colorSpace,
            components: [inkMutedRGB.0, inkMutedRGB.1, inkMutedRGB.2, 1.0]
        )!
        let attr = makeAttributedString(label, font: font, color: mutedColor, lineSpacing: 0)
        let line = CTLineCreateWithAttributedString(attr)
        var asc: CGFloat = 0
        var desc: CGFloat = 0
        var lead: CGFloat = 0
        let w = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: (a4WidthPt - w) * 0.5, y: 15.0)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    // MARK: - Private Whitespace-Row Page Slicer

    private static func findCleanPageBreakRow(
        pixels: Data,
        widthPx: Int,
        heightPx: Int,
        bytesPerRow: Int,
        minRow: Int,
        idealRow: Int
    ) -> Int {
        let safeMin = max(1, min(minRow, heightPx - 1))
        let safeIdeal = max(safeMin, min(idealRow, heightPx - 1))

        return pixels.withUnsafeBytes { rawBuf -> Int in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return safeIdeal
            }

            func isPurePaperRow(_ row: Int) -> Bool {
                let rowPtr = base.advanced(by: row * bytesPerRow)
                let expR = Int(paperRGB.0)
                let expG = Int(paperRGB.1)
                let expB = Int(paperRGB.2)
                var x = 8
                while x < widthPx - 8 {
                    let px = rowPtr.advanced(by: x * 4)
                    if abs(Int(px[0]) - expR) > 5
                        || abs(Int(px[1]) - expG) > 5
                        || abs(Int(px[2]) - expB) > 5 {
                        return false
                    }
                    x += 2
                }
                return true
            }

            // Tier 1: Scan upward from `safeIdeal` for a contiguous pure warm-paper whitespace band
            var r = safeIdeal
            while r >= safeMin {
                if isPurePaperRow(r) {
                    let runEnd = r
                    var runStart = r
                    while runStart > safeMin && isPurePaperRow(runStart - 1) {
                        runStart -= 1
                    }
                    if (runEnd - runStart + 1) >= 4 {
                        return (runStart + runEnd) / 2
                    }
                    r = runStart - 1
                } else {
                    r -= 1
                }
            }

            // Tier 2: Scan upward for an interior glyph-free row inside inset cards / code blocks / blockquotes
            let marginCheckStart = min(widthPx / 2, max(16, Int(CGFloat(widthPx) * 0.14)))
            let marginCheckEnd = max(marginCheckStart + 16, widthPx - marginCheckStart)
            func isUniformInteriorRow(_ row: Int) -> Bool {
                let rowPtr = base.advanced(by: row * bytesPerRow)
                let refPx = rowPtr.advanced(by: marginCheckStart * 4)
                let r0 = Int(refPx[0])
                let g0 = Int(refPx[1])
                let b0 = Int(refPx[2])
                var x = marginCheckStart + 2
                while x < marginCheckEnd {
                    let px = rowPtr.advanced(by: x * 4)
                    if abs(Int(px[0]) - r0) > 6
                        || abs(Int(px[1]) - g0) > 6
                        || abs(Int(px[2]) - b0) > 6 {
                        return false
                    }
                    x += 2
                }
                return true
            }

            r = safeIdeal
            while r >= safeMin {
                if isUniformInteriorRow(r) {
                    let runEnd = r
                    var runStart = r
                    while runStart > safeMin && isUniformInteriorRow(runStart - 1) {
                        runStart -= 1
                    }
                    if (runEnd - runStart + 1) >= 4 {
                        return (runStart + runEnd) / 2
                    }
                    r = runStart - 1
                } else {
                    r -= 1
                }
            }

            return safeIdeal
        }
    }

    // MARK: - Private Two-Pass CoreText + CoreGraphics Document Layout & Band Renderer

    private enum PlacedElement {
        case textFrame(rect: CGRect, attrString: CFAttributedString)
        case filledRoundedRect(
            rect: CGRect,
            radius: CGFloat,
            fillRGB: (CGFloat, CGFloat, CGFloat),
            strokeRGB: (CGFloat, CGFloat, CGFloat)?,
            lineWidth: CGFloat
        )
        case horizontalRule(x: CGFloat, yTop: CGFloat, width: CGFloat, rgb: (CGFloat, CGFloat, CGFloat))
        case accentBar(rect: CGRect, rgb: (CGFloat, CGFloat, CGFloat))
        case checkbox(rect: CGRect, checked: Bool)
        case image(rect: CGRect, cgImage: CGImage, cornerRadius: CGFloat)
        case tagPill(rect: CGRect, text: String)
        case tableGrid(
            rect: CGRect,
            colWidths: [CGFloat],
            rowHeights: [CGFloat],
            cells: [[CFAttributedString]]
        )
    }

    private struct DocumentLayout {
        let elements: [PlacedElement]
        let totalHeightPt: CGFloat
    }

    private struct RenderedBand {
        let cgImage: CGImage
        let pixels: Data
        let bytesPerRow: Int
    }

    private static func elementBounds(_ el: PlacedElement) -> (minY: CGFloat, maxY: CGFloat) {
        switch el {
        case .textFrame(let r, _),
             .filledRoundedRect(let r, _, _, _, _),
             .accentBar(let r, _),
             .checkbox(let r, _),
             .image(let r, _, _),
             .tagPill(let r, _),
             .tableGrid(let r, _, _, _):
            return (r.minY, r.maxY)
        case .horizontalRule(_, let yTop, _, _):
            return (yTop - 1.0, yTop + 2.0)
        }
    }

    private static func buildNoteLayout(note: Note, vault: VaultManager) -> DocumentLayout {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let primaryColor = CGColor(colorSpace: colorSpace, components: [inkPrimaryRGB.0, inkPrimaryRGB.1, inkPrimaryRGB.2, 1.0])!
        let secondaryColor = CGColor(colorSpace: colorSpace, components: [inkSecondaryRGB.0, inkSecondaryRGB.1, inkSecondaryRGB.2, 1.0])!
        let mutedColor = CGColor(colorSpace: colorSpace, components: [inkMutedRGB.0, inkMutedRGB.1, inkMutedRGB.2, 1.0])!
        let accentColor = CGColor(colorSpace: colorSpace, components: [accentRGB.0, accentRGB.1, accentRGB.2, 1.0])!

        let contentWidth = logicalCanvasWidthPt - horizontalPaddingPt * 2.0
        var elements: [PlacedElement] = []
        var cursorY: CGFloat = 42.0

        func appendText(
            _ text: String,
            x: CGFloat = horizontalPaddingPt,
            width: CGFloat? = nil,
            fontSize: CGFloat = 15.5,
            bold: Bool = false,
            monospace: Bool = false,
            color: CGColor? = nil,
            lineSpacing: CGFloat = 6.0,
            spacingAfter: CGFloat = 10.0
        ) {
            let trimmed = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            guard !trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let w = width ?? contentWidth
            let font = monospace ? makeMonospaceFont(size: fontSize) : makeFont(size: fontSize, bold: bold)
            let attr = makeRichInlineAttributedString(
                trimmed,
                baseFontSize: fontSize,
                baseBold: bold,
                monospace: monospace,
                baseFont: font,
                color: color ?? primaryColor,
                colorSpace: colorSpace,
                lineSpacing: lineSpacing
            )
            let h = measureAttributedHeight(attr, width: w)
            let rect = CGRect(x: x, y: cursorY, width: w, height: h)
            elements.append(.textFrame(rect: rect, attrString: attr))
            cursorY += h + spacingAfter
        }

        // 1. Warm-paper Header (Title + Date/Type + Tags + Divider)
        let cleanTitle = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = cleanTitle.isEmpty ? NoteCodec.defaultTitle(forType: note.type) : cleanTitle
        let titleFont = makeFont(size: 24.0, bold: true)
        let titleAttr = makeAttributedString(displayTitle, font: titleFont, color: primaryColor, lineSpacing: 5.0)
        let titleH = measureAttributedHeight(titleAttr, width: contentWidth)
        elements.append(.textFrame(rect: CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: titleH), attrString: titleAttr))
        cursorY += titleH + 8.0

        let dateLabel = formatNoteDateLabel(note.updatedAt.isEmpty ? note.createdAt : note.updatedAt)
        let typeLabel = noteKindDisplayName(note.type)
        let metaLine = dateLabel.isEmpty ? typeLabel : "\(dateLabel) · \(typeLabel)"
        let metaAttr = makeAttributedString(metaLine, font: makeFont(size: 12.0, bold: false), color: mutedColor, lineSpacing: 2.0)
        let metaH = measureAttributedHeight(metaAttr, width: contentWidth)
        elements.append(.textFrame(rect: CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: metaH), attrString: metaAttr))
        cursorY += metaH + (note.tags.isEmpty ? 14.0 : 10.0)

        if !note.tags.isEmpty {
            let tagFont = makeFont(size: 11.5, bold: true)
            var tagX = horizontalPaddingPt
            let pillH: CGFloat = 22.0
            for rawTag in note.tags.prefix(12) {
                let cleanTag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanTag.isEmpty else { continue }
                let label = "#\(cleanTag)"
                let line = CTLineCreateWithAttributedString(
                    makeAttributedString(label, font: tagFont, color: accentColor, lineSpacing: 0)
                )
                var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
                let tw = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
                let pillW = min(contentWidth, tw + 18.0)
                if tagX + pillW > horizontalPaddingPt + contentWidth && tagX > horizontalPaddingPt {
                    tagX = horizontalPaddingPt
                    cursorY += pillH + 6.0
                }
                elements.append(.tagPill(rect: CGRect(x: tagX, y: cursorY, width: pillW, height: pillH), text: label))
                tagX += pillW + 6.0
            }
            cursorY += pillH + 14.0
        }

        elements.append(.horizontalRule(x: horizontalPaddingPt, yTop: cursorY, width: contentWidth, rgb: borderRGB))
        cursorY += 20.0

        // 2. Body Content Dispatch
        func appendImageCard(assetId: String, widthPercent: Int = 100) {
            guard let cgImg = decodeVaultCGImage(vault: vault, assetId: assetId, maxPixelSize: 2048),
                  cgImg.width > 0, cgImg.height > 0 else {
                return
            }
            let pct = CGFloat(min(100, max(25, widthPercent))) / 100.0
            let targetW = contentWidth * pct
            let aspect = CGFloat(cgImg.height) / CGFloat(cgImg.width)
            let targetH = min(targetW * aspect, 760.0)
            let actualW = (targetW * aspect > 760.0) ? (760.0 / max(0.01, aspect)) : targetW
            let rect = CGRect(x: horizontalPaddingPt, y: cursorY, width: actualW, height: targetH)
            elements.append(.image(rect: rect, cgImage: cgImg, cornerRadius: 10.0))
            cursorY += targetH + 14.0
        }

        func appendVoiceCard(_ vc: VoiceClipData) {
            let innerX = horizontalPaddingPt + 14.0
            let innerW = contentWidth - 28.0
            let startY = cursorY
            let cardIdx = elements.count
            elements.append(.filledRoundedRect(rect: .zero, radius: 12.0, fillRGB: insetRGB, strokeRGB: borderRGB, lineWidth: 1.0))
            cursorY += 12.0

            let rawTitle = vc.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let header = "\(rawTitle.isEmpty ? "语音" : rawTitle) · \(formatAudioDurationMs(vc.durationMs))"
            appendText(header, x: innerX, width: innerW, fontSize: 14.0, bold: true, color: accentColor, lineSpacing: 3.0, spacingAfter: 6.0)

            let memo = vc.summaryNote.trimmingCharacters(in: .whitespacesAndNewlines)
            if !memo.isEmpty {
                appendText(memo, x: innerX, width: innerW, fontSize: 14.0, color: primaryColor, lineSpacing: 4.5, spacingAfter: 6.0)
            }
            for ann in vc.annotations {
                let txt = ann.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !txt.isEmpty {
                    appendText("[\(formatAudioDurationMs(ann.timestampMs))] \(txt)", x: innerX, width: innerW, fontSize: 13.5, color: secondaryColor, lineSpacing: 4.0, spacingAfter: 4.0)
                }
            }
            let tx: String = {
                let hasSpeakers = vc.transcriptSegments.contains { !$0.speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if hasSpeakers {
                    let formatted = OfflineVoicePlusEngine.formatTranscriptWithSpeakers(vc.transcriptSegments)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !formatted.isEmpty { return formatted }
                }
                return vc.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            }()
            if !tx.isEmpty {
                appendText(tx, x: innerX, width: innerW, fontSize: 14.5, color: primaryColor, lineSpacing: 5.0, spacingAfter: 6.0)
            }
            if let tr = vc.translation {
                let trTxt = tr.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trTxt.isEmpty {
                    appendText(trTxt, x: innerX, width: innerW, fontSize: 14.0, color: secondaryColor, lineSpacing: 4.5, spacingAfter: 6.0)
                }
            }

            cursorY += 6.0
            let cardRect = CGRect(x: horizontalPaddingPt, y: startY, width: contentWidth, height: max(42.0, cursorY - startY))
            elements[cardIdx] = .filledRoundedRect(rect: cardRect, radius: 12.0, fillRGB: insetRGB, strokeRGB: borderRGB, lineWidth: 1.0)
            cursorY += 12.0
        }

        func appendDocCard(_ doc: DocAttachmentData) {
            let startY = cursorY
            let cardH: CGFloat = 48.0
            let cardRect = CGRect(x: horizontalPaddingPt, y: startY, width: contentWidth, height: cardH)
            elements.append(.filledRoundedRect(rect: cardRect, radius: 10.0, fillRGB: insetRGB, strokeRGB: borderRGB, lineWidth: 1.0))

            let isPdf = doc.docKind == "pdf"
            let badgeLabel: String
            switch doc.docKind {
            case "pdf": badgeLabel = "PDF"
            case "sheet": badgeLabel = "表格"
            case "ppt": badgeLabel = "演示"
            default: badgeLabel = "文档"
            }
            let badgeColor = isPdf ? pdfCoralRGB : accentRGB
            let badgeBg: (CGFloat, CGFloat, CGFloat) = isPdf ? (0.976, 0.902, 0.898) : accentSoftRGB
            let badgeRect = CGRect(x: horizontalPaddingPt + 12.0, y: startY + 11.0, width: 46.0, height: 26.0)
            elements.append(.filledRoundedRect(rect: badgeRect, radius: 6.0, fillRGB: badgeBg, strokeRGB: nil, lineWidth: 0))

            let bColor = CGColor(colorSpace: colorSpace, components: [badgeColor.0, badgeColor.1, badgeColor.2, 1.0])!
            let bAttr = makeAttributedString(badgeLabel, font: makeFont(size: 11.5, bold: true), color: bColor, lineSpacing: 0, alignment: .center)
            elements.append(.textFrame(rect: CGRect(x: badgeRect.minX, y: startY + 16.0, width: badgeRect.width, height: 18.0), attrString: bAttr))

            var metaParts: [String] = []
            if isPdf && doc.pageCount > 0 {
                metaParts.append("\(doc.pageCount) 页")
            }
            let sizeStr = OfficeCodec.formatDocSize(doc.sizeBytes)
            if !sizeStr.isEmpty {
                metaParts.append(sizeStr)
            }
            let rightMeta = metaParts.joined(separator: " · ")
            let nameText = rightMeta.isEmpty ? doc.fileName : "\(doc.fileName)  (\(rightMeta))"
            let nameAttr = makeAttributedString(nameText, font: makeFont(size: 14.0, bold: true), color: primaryColor, lineSpacing: 0)
            elements.append(.textFrame(
                rect: CGRect(x: horizontalPaddingPt + 68.0, y: startY + 15.0, width: contentWidth - 80.0, height: 22.0),
                attrString: nameAttr
            ))
            cursorY += cardH + 12.0
        }

        func appendVideoCard(_ vid: VideoAttachmentItem) {
            let innerX = horizontalPaddingPt + 14.0
            let innerW = contentWidth - 28.0
            let startY = cursorY
            let cardIdx = elements.count
            elements.append(.filledRoundedRect(rect: .zero, radius: 12.0, fillRGB: insetRGB, strokeRGB: borderRGB, lineWidth: 1.0))
            cursorY += 12.0

            let rawName = vid.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
            let durStr = formatAudioDurationMs(vid.durationMs)
            let sizeStr = OfficeCodec.formatDocSize(vid.sizeBytes)
            let metaParts = [durStr, sizeStr].filter { !$0.isEmpty }.joined(separator: " · ")
            let header = "视频 · \(rawName.isEmpty ? "视频" : rawName)\(metaParts.isEmpty ? "" : " · \(metaParts)")"
            appendText(header, x: innerX, width: innerW, fontSize: 14.0, bold: true, color: accentColor, lineSpacing: 3.0, spacingAfter: 8.0)

            if !vid.posterAssetId.isEmpty,
               let posterImg = decodeVaultCGImage(vault: vault, assetId: vid.posterAssetId, maxPixelSize: 1280),
               posterImg.width > 0, posterImg.height > 0 {
                let aspect = CGFloat(posterImg.height) / CGFloat(posterImg.width)
                let targetW = min(innerW, 360.0)
                let targetH = min(targetW * aspect, 220.0)
                let actualW = (targetW * aspect > 220.0) ? (220.0 / max(0.01, aspect)) : targetW
                let posterRect = CGRect(x: innerX, y: cursorY, width: actualW, height: targetH)
                elements.append(.image(rect: posterRect, cgImage: posterImg, cornerRadius: 8.0))
                cursorY += targetH + 8.0
            }

            for marker in vid.markers {
                let txt = marker.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !txt.isEmpty {
                    appendText(
                        "[\(formatAudioDurationMs(marker.timeMs))] \(txt)",
                        x: innerX,
                        width: innerW,
                        fontSize: 13.5,
                        color: secondaryColor,
                        lineSpacing: 4.0,
                        spacingAfter: 4.0
                    )
                }
            }

            let tx: String = {
                let hasSpeakers = vid.segments.contains { !$0.speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if hasSpeakers {
                    let formatted = OfflineVoicePlusEngine.formatTranscriptWithSpeakers(vid.segments)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !formatted.isEmpty { return formatted }
                }
                return vid.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            }()
            if !tx.isEmpty {
                appendText(tx, x: innerX, width: innerW, fontSize: 14.0, color: primaryColor, lineSpacing: 4.8, spacingAfter: 6.0)
            }

            cursorY += 6.0
            let cardRect = CGRect(x: horizontalPaddingPt, y: startY, width: contentWidth, height: max(46.0, cursorY - startY))
            elements[cardIdx] = .filledRoundedRect(rect: cardRect, radius: 12.0, fillRGB: insetRGB, strokeRGB: borderRGB, lineWidth: 1.0)
            cursorY += 12.0
        }

        switch note.type {
        case "text":
            let sanitized = NoteCodec.sanitizeTextNoteContent(note.content)
            let mdRaw = sanitized["markdown"]?.stringValue ?? ""
            let htmlRaw = sanitized["html"]?.stringValue ?? ""
            let baseMd = NoteCodec.stripLegacyDiagramFooterMarkdown(!mdRaw.isEmpty ? mdRaw : NoteCodec.htmlToMarkdown(htmlRaw))
            let embeds = NoteCodec.extractTextEmbeds(content: sanitized, markdown: baseMd)
            let voiceClips = parseTextVoiceClips(sanitized)
            let docAttachments = parseTextDocAttachments(sanitized)
            let videoAttachments = parseTextVideoAttachments(sanitized)
            let diagrams = NoteCodec.extractLinkedDiagrams(content: sanitized)

            var voiceMap: [String: VoiceClipData] = [:]
            for vc in voiceClips { voiceMap[vc.id] = vc }
            var docMap: [String: DocAttachmentData] = [:]
            for doc in docAttachments { docMap[doc.id] = doc }
            var videoMap: [String: VideoAttachmentItem] = [:]
            for vid in videoAttachments { videoMap[vid.id] = vid }

            let bodyBlocks = NoteCodec.parseBodyBlocks(
                markdown: baseMd,
                knownAssetIds: embeds.map(\.assetId),
                knownVoiceIds: voiceClips.map(\.id),
                knownDocIds: docAttachments.map(\.id),
                knownVideoIds: videoAttachments.map(\.id)
            )

            for blk in bodyBlocks {
                switch blk {
                case .text(let chunk):
                    renderMarkdownChunk(
                        chunk,
                        contentWidth: contentWidth,
                        colorSpace: colorSpace,
                        primaryColor: primaryColor,
                        secondaryColor: secondaryColor,
                        elements: &elements,
                        cursorY: &cursorY
                    )
                case .image(let aid, _, let wPct, _, _, _):
                    appendImageCard(assetId: aid, widthPercent: wPct)
                case .voice(let vid):
                    if let vc = voiceMap[vid] {
                        appendVoiceCard(vc)
                    }
                case .doc(let did):
                    if let doc = docMap[did] {
                        appendDocCard(doc)
                    }
                case .video(let videoId):
                    if let vid = videoMap[videoId] {
                        appendVideoCard(vid)
                    }
                }
            }

            if !diagrams.isEmpty {
                cursorY += 6.0
                elements.append(.horizontalRule(x: horizontalPaddingPt, yTop: cursorY, width: contentWidth, rgb: borderRGB))
                cursorY += 16.0
                appendText("关联图示", fontSize: 17.0, bold: true, spacingAfter: 10.0)
                for diag in diagrams {
                    if !diag.assetId.isEmpty {
                        appendImageCard(assetId: diag.assetId, widthPercent: 100)
                    }
                    let kindName = noteKindDisplayName(diag.type)
                    appendText("• \(diag.title)（\(kindName)）", fontSize: 14.5, color: secondaryColor, spacingAfter: 8.0)
                }
            }

        case "voice":
            let vData = parseVoiceNoteContent(note.content)
            appendVoiceCard(vData)

        default:
            // Mindmap / Topology / Sketch structured export
            let mdExported = NoteCodec.exportNoteAsMarkdown(note)
            let linesWithoutTitle = mdExported
                .components(separatedBy: "\n")
                .drop { $0.hasPrefix("# ") || $0.hasPrefix("标签：") || $0.trimmingCharacters(in: .whitespaces).isEmpty }
                .joined(separator: "\n")
            if !linesWithoutTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                renderMarkdownChunk(
                    linesWithoutTitle,
                    contentWidth: contentWidth,
                    colorSpace: colorSpace,
                    primaryColor: primaryColor,
                    secondaryColor: secondaryColor,
                    elements: &elements,
                    cursorY: &cursorY
                )
            }
        }

        let finalHeight = max(240.0, cursorY + 38.0)
        return DocumentLayout(elements: elements, totalHeightPt: finalHeight)
    }

    private static func renderMarkdownChunk(
        _ chunk: String,
        contentWidth: CGFloat,
        colorSpace: CGColorSpace,
        primaryColor: CGColor,
        secondaryColor: CGColor,
        elements: inout [PlacedElement],
        cursorY: inout CGFloat
    ) {
        let normalized = chunk.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var i = 0

        while i < lines.count {
            let rawLine = lines[i]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                cursorY += 6.0
                i += 1
                continue
            }

            // Thematic break
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                cursorY += 4.0
                elements.append(.horizontalRule(x: horizontalPaddingPt, yTop: cursorY, width: contentWidth, rgb: borderRGB))
                cursorY += 14.0
                i += 1
                continue
            }

            // Display Math Block (`$$ ... $$`)
            if trimmed.hasPrefix("$$") {
                var mathBody = ""
                if trimmed.count > 4 && trimmed.hasSuffix("$$") {
                    mathBody = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    i += 1
                } else {
                    var mathLines: [String] = []
                    let firstRem = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if !firstRem.isEmpty { mathLines.append(firstRem) }
                    i += 1
                    while i < lines.count {
                        let ln = lines[i].trimmingCharacters(in: .whitespaces)
                        if ln.hasSuffix("$$") {
                            let tail = String(ln.dropLast(2)).trimmingCharacters(in: .whitespaces)
                            if !tail.isEmpty { mathLines.append(tail) }
                            i += 1
                            break
                        }
                        mathLines.append(lines[i])
                        i += 1
                    }
                    mathBody = mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let prettyMath = formatDisplayMathFormula(mathBody)
                let innerW = contentWidth - 28.0
                let mathFont = makeFont(size: 15.5, bold: false)
                let accentFg = CGColor(colorSpace: colorSpace, components: [accentRGB.0, accentRGB.1, accentRGB.2, 1.0])!
                let mathAttr = makeAttributedString(
                    prettyMath.isEmpty ? " " : prettyMath,
                    font: mathFont,
                    color: accentFg,
                    lineSpacing: 5.0,
                    alignment: .center
                )
                let textH = measureAttributedHeight(mathAttr, width: innerW)
                let boxH = textH + 18.0
                let boxRect = CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: boxH)
                elements.append(.filledRoundedRect(rect: boxRect, radius: 8.0, fillRGB: accentSoftRGB, strokeRGB: borderRGB, lineWidth: 0.8))
                elements.append(.textFrame(
                    rect: CGRect(x: horizontalPaddingPt + 14.0, y: cursorY + 9.0, width: innerW, height: textH),
                    attrString: mathAttr
                ))
                cursorY += boxH + 10.0
                continue
            }

            // Fenced code block
            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                let codeText = codeLines.joined(separator: "\n")
                let innerW = contentWidth - 24.0
                let codeFont = makeMonospaceFont(size: 13.0)
                let codeAttr = makeAttributedString(
                    codeText.isEmpty ? " " : codeText,
                    font: codeFont,
                    color: primaryColor,
                    lineSpacing: 4.5
                )
                let textH = measureAttributedHeight(codeAttr, width: innerW)
                let boxH = textH + 20.0
                let boxRect = CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: boxH)
                elements.append(.filledRoundedRect(rect: boxRect, radius: 8.0, fillRGB: insetRGB, strokeRGB: borderRGB, lineWidth: 1.0))
                elements.append(.textFrame(
                    rect: CGRect(x: horizontalPaddingPt + 12.0, y: cursorY + 10.0, width: innerW, height: textH),
                    attrString: codeAttr
                ))
                cursorY += boxH + 12.0
                continue
            }

            // GFM Pipe Table
            if trimmed.contains("|"),
               i + 1 < lines.count,
               let aligns = NoteCodec.parseGfmTableAlignments(lines[i + 1]) {
                let headers = NoteCodec.splitGfmTableRow(trimmed)
                if !headers.isEmpty && headers.count == aligns.count {
                    let colCount = headers.count
                    var allRows: [[String]] = [headers]
                    i += 2
                    while i < lines.count {
                        let rStr = lines[i].trimmingCharacters(in: .whitespaces)
                        if rStr.isEmpty || rStr.hasPrefix("```") || !rStr.contains("|") {
                            break
                        }
                        let rowCells = NoteCodec.splitGfmTableRow(rStr)
                        var padded: [String] = []
                        for c in 0..<colCount {
                            padded.append(c < rowCells.count ? rowCells[c] : "")
                        }
                        allRows.append(padded)
                        i += 1
                    }

                    let colW = contentWidth / CGFloat(max(1, colCount))
                    let colWidths = Array(repeating: colW, count: colCount)
                    let cellPadX: CGFloat = 8.0
                    let cellPadY: CGFloat = 7.0
                    var attrGrid: [[CFAttributedString]] = []
                    var rowHeights: [CGFloat] = []

                    for (rIdx, row) in allRows.enumerated() {
                        let isHeader = (rIdx == 0)
                        var rowAttrs: [CFAttributedString] = []
                        var maxCellH: CGFloat = 20.0
                        for cIdx in 0..<colCount {
                            let cellText = row[cIdx]
                            let ctAlign: CTTextAlignment
                            switch aligns[cIdx] {
                            case "center": ctAlign = .center
                            case "right": ctAlign = .right
                            default: ctAlign = .left
                            }
                            let f = makeFont(size: 13.5, bold: isHeader)
                            let attr = makeRichInlineAttributedString(
                                cellText.isEmpty ? " " : cellText,
                                baseFontSize: 13.5,
                                baseBold: isHeader,
                                monospace: false,
                                baseFont: f,
                                color: primaryColor,
                                colorSpace: colorSpace,
                                lineSpacing: 3.5,
                                alignment: ctAlign
                            )
                            let h = measureAttributedHeight(attr, width: max(28.0, colW - cellPadX * 2.0))
                            maxCellH = max(maxCellH, h + cellPadY * 2.0)
                            rowAttrs.append(attr)
                        }
                        attrGrid.append(rowAttrs)
                        rowHeights.append(maxCellH)
                    }

                    let tableH = rowHeights.reduce(0.0, +)
                    let tableRect = CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: tableH)
                    elements.append(.tableGrid(rect: tableRect, colWidths: colWidths, rowHeights: rowHeights, cells: attrGrid))
                    cursorY += tableH + 14.0
                    continue
                }
            }

            // Headings
            if trimmed.hasPrefix("### ") {
                let txt = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                cursorY += 4.0
                let f = makeFont(size: 17.5, bold: true)
                let attr = makeRichInlineAttributedString(txt, baseFontSize: 17.5, baseBold: true, monospace: false, baseFont: f, color: primaryColor, colorSpace: colorSpace, lineSpacing: 4.5)
                let h = measureAttributedHeight(attr, width: contentWidth)
                elements.append(.textFrame(rect: CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: h), attrString: attr))
                cursorY += h + 8.0
                i += 1
                continue
            }
            if trimmed.hasPrefix("## ") {
                let txt = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                cursorY += 6.0
                let f = makeFont(size: 19.5, bold: true)
                let attr = makeRichInlineAttributedString(txt, baseFontSize: 19.5, baseBold: true, monospace: false, baseFont: f, color: primaryColor, colorSpace: colorSpace, lineSpacing: 5.0)
                let h = measureAttributedHeight(attr, width: contentWidth)
                elements.append(.textFrame(rect: CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: h), attrString: attr))
                cursorY += h + 9.0
                i += 1
                continue
            }
            if trimmed.hasPrefix("# ") {
                let txt = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                cursorY += 8.0
                let f = makeFont(size: 22.0, bold: true)
                let attr = makeRichInlineAttributedString(txt, baseFontSize: 22.0, baseBold: true, monospace: false, baseFont: f, color: primaryColor, colorSpace: colorSpace, lineSpacing: 5.5)
                let h = measureAttributedHeight(attr, width: contentWidth)
                elements.append(.textFrame(rect: CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: h), attrString: attr))
                cursorY += h + 10.0
                i += 1
                continue
            }

            // Checklist item
            if trimmed.hasPrefix("- [ ] ") || trimmed.lowercased().hasPrefix("- [x] ") {
                let checked = trimmed.lowercased().hasPrefix("- [x] ")
                let label = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                let textX = horizontalPaddingPt + 24.0
                let textW = contentWidth - 24.0
                let f = makeFont(size: 15.5, bold: false)
                let attr = makeRichInlineAttributedString(
                    label.isEmpty ? " " : label,
                    baseFontSize: 15.5,
                    baseBold: false,
                    monospace: false,
                    baseFont: f,
                    color: checked ? secondaryColor : primaryColor,
                    colorSpace: colorSpace,
                    lineSpacing: 5.5
                )
                let h = measureAttributedHeight(attr, width: textW)
                elements.append(.checkbox(rect: CGRect(x: horizontalPaddingPt + 2.0, y: cursorY + 3.0, width: 15.0, height: 15.0), checked: checked))
                elements.append(.textFrame(rect: CGRect(x: textX, y: cursorY, width: textW, height: h), attrString: attr))
                cursorY += h + 7.0
                i += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let ql = lines[i].trimmingCharacters(in: .whitespaces)
                    guard ql.hasPrefix(">") else { break }
                    let body = String(ql.drop(while: { $0 == ">" })).trimmingCharacters(in: .whitespaces)
                    quoteLines.append(body)
                    i += 1
                }
                let joined = quoteLines.joined(separator: "\n")
                let innerW = contentWidth - 26.0
                let f = makeFont(size: 15.0, bold: false)
                let attr = makeRichInlineAttributedString(
                    joined.isEmpty ? " " : joined,
                    baseFontSize: 15.0,
                    baseBold: false,
                    monospace: false,
                    baseFont: f,
                    color: secondaryColor,
                    colorSpace: colorSpace,
                    lineSpacing: 5.5
                )
                let textH = measureAttributedHeight(attr, width: innerW)
                let boxH = textH + 16.0
                let boxRect = CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: boxH)
                elements.append(.filledRoundedRect(rect: boxRect, radius: 8.0, fillRGB: insetRGB, strokeRGB: nil, lineWidth: 0))
                elements.append(.accentBar(rect: CGRect(x: horizontalPaddingPt + 6.0, y: cursorY + 7.0, width: 3.5, height: max(12.0, boxH - 14.0)), rgb: accentRGB))
                elements.append(.textFrame(rect: CGRect(x: horizontalPaddingPt + 16.0, y: cursorY + 8.0, width: innerW, height: textH), attrString: attr))
                cursorY += boxH + 10.0
                continue
            }

            // Bullet / ordered list
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let indentSpaces = rawLine.prefix(while: { $0 == " " }).count
                let indentPt = CGFloat(min(4, indentSpaces / 2)) * 16.0
                let body = "• " + String(trimmed.dropFirst(2))
                let x = horizontalPaddingPt + indentPt
                let w = max(120.0, contentWidth - indentPt)
                let f = makeFont(size: 15.5, bold: false)
                let attr = makeRichInlineAttributedString(body, baseFontSize: 15.5, baseBold: false, monospace: false, baseFont: f, color: primaryColor, colorSpace: colorSpace, lineSpacing: 5.5)
                let h = measureAttributedHeight(attr, width: w)
                elements.append(.textFrame(rect: CGRect(x: x, y: cursorY, width: w, height: h), attrString: attr))
                cursorY += h + 6.0
                i += 1
                continue
            }

            // Standard paragraph
            let f = makeFont(size: 15.5, bold: false)
            let attr = makeRichInlineAttributedString(
                trimmed,
                baseFontSize: 15.5,
                baseBold: false,
                monospace: false,
                baseFont: f,
                color: primaryColor,
                colorSpace: colorSpace,
                lineSpacing: 6.5
            )
            let h = measureAttributedHeight(attr, width: contentWidth)
            elements.append(.textFrame(rect: CGRect(x: horizontalPaddingPt, y: cursorY, width: contentWidth, height: h), attrString: attr))
            cursorY += h + 9.0
            i += 1
        }
    }

    private static func renderBandBitmap(
        layout: DocumentLayout,
        bandTopPt: CGFloat,
        bandHeightPt: CGFloat,
        widthPx: Int,
        heightPx: Int,
        scale: CGFloat
    ) -> RenderedBand? {
        guard widthPx > 0, heightPx > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let bytesPerRow = widthPx * 4
        var pixelData = Data(count: bytesPerRow * heightPx)

        let cgImg: CGImage? = pixelData.withUnsafeMutableBytes { rawBuf -> CGImage? in
            guard let baseAddr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: baseAddr,
                      width: widthPx,
                      height: heightPx,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return nil
            }

            // Fill warm-paper background
            ctx.setFillColor(
                red: CGFloat(paperRGB.0) / 255.0,
                green: CGFloat(paperRGB.1) / 255.0,
                blue: CGFloat(paperRGB.2) / 255.0,
                alpha: 1.0
            )
            ctx.fill(CGRect(x: 0, y: 0, width: widthPx, height: heightPx))

            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: scale, y: scale)

            let bandBottomPt = bandTopPt + bandHeightPt
            func toCG(_ topDownRect: CGRect) -> CGRect {
                let localTop = topDownRect.minY - bandTopPt
                return CGRect(
                    x: topDownRect.minX,
                    y: bandHeightPt - localTop - topDownRect.height,
                    width: topDownRect.width,
                    height: topDownRect.height
                )
            }

            let accentColor = CGColor(colorSpace: colorSpace, components: [accentRGB.0, accentRGB.1, accentRGB.2, 1.0])!

            for el in layout.elements {
                let b = elementBounds(el)
                if b.maxY < bandTopPt - 4.0 || b.minY > bandBottomPt + 4.0 {
                    continue
                }

                switch el {
                case .filledRoundedRect(let rect, let radius, let fillRGB, let strokeRGB, let lineWidth):
                    let cgR = toCG(rect)
                    let path = CGPath(
                        roundedRect: cgR,
                        cornerWidth: min(radius, cgR.width * 0.5),
                        cornerHeight: min(radius, cgR.height * 0.5),
                        transform: nil
                    )
                    ctx.saveGState()
                    ctx.setFillColor(red: fillRGB.0, green: fillRGB.1, blue: fillRGB.2, alpha: 1.0)
                    ctx.addPath(path)
                    ctx.fillPath()
                    if let sRGB = strokeRGB, lineWidth > 0 {
                        ctx.setStrokeColor(red: sRGB.0, green: sRGB.1, blue: sRGB.2, alpha: 1.0)
                        ctx.setLineWidth(lineWidth)
                        ctx.addPath(path)
                        ctx.strokePath()
                    }
                    ctx.restoreGState()

                case .horizontalRule(let x, let yTop, let width, let rgb):
                    let cgY = bandHeightPt - (yTop - bandTopPt)
                    ctx.saveGState()
                    ctx.setStrokeColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
                    ctx.setLineWidth(1.0)
                    ctx.move(to: CGPoint(x: x, y: cgY))
                    ctx.addLine(to: CGPoint(x: x + width, y: cgY))
                    ctx.strokePath()
                    ctx.restoreGState()

                case .accentBar(let rect, let rgb):
                    let cgR = toCG(rect)
                    let r = min(1.75, cgR.width * 0.5)
                    let path = CGPath(roundedRect: cgR, cornerWidth: r, cornerHeight: r, transform: nil)
                    ctx.saveGState()
                    ctx.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
                    ctx.addPath(path)
                    ctx.fillPath()
                    ctx.restoreGState()

                case .checkbox(let rect, let checked):
                    let cgR = toCG(rect)
                    let path = CGPath(roundedRect: cgR, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
                    ctx.saveGState()
                    if checked {
                        ctx.setFillColor(accentColor)
                        ctx.addPath(path)
                        ctx.fillPath()
                        ctx.setStrokeColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
                        ctx.setLineWidth(1.8)
                        ctx.setLineCap(.round)
                        ctx.setLineJoin(.round)
                        ctx.move(to: CGPoint(x: cgR.minX + cgR.width * 0.24, y: cgR.minY + cgR.height * 0.48))
                        ctx.addLine(to: CGPoint(x: cgR.minX + cgR.width * 0.44, y: cgR.minY + cgR.height * 0.26))
                        ctx.addLine(to: CGPoint(x: cgR.minX + cgR.width * 0.78, y: cgR.minY + cgR.height * 0.72))
                        ctx.strokePath()
                    } else {
                        ctx.setStrokeColor(red: inkMutedRGB.0, green: inkMutedRGB.1, blue: inkMutedRGB.2, alpha: 1.0)
                        ctx.setLineWidth(1.4)
                        ctx.addPath(path)
                        ctx.strokePath()
                    }
                    ctx.restoreGState()

                case .image(let rect, let img, let cornerRadius):
                    let cgR = toCG(rect)
                    let clipPath = CGPath(roundedRect: cgR, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
                    ctx.saveGState()
                    ctx.addPath(clipPath)
                    ctx.clip()
                    ctx.draw(img, in: cgR)
                    ctx.restoreGState()

                    ctx.saveGState()
                    ctx.setStrokeColor(red: borderRGB.0, green: borderRGB.1, blue: borderRGB.2, alpha: 1.0)
                    ctx.setLineWidth(0.8)
                    ctx.addPath(clipPath)
                    ctx.strokePath()
                    ctx.restoreGState()

                case .tagPill(let rect, let text):
                    let cgR = toCG(rect)
                    let rad = cgR.height * 0.5
                    let path = CGPath(roundedRect: cgR, cornerWidth: rad, cornerHeight: rad, transform: nil)
                    ctx.saveGState()
                    ctx.setFillColor(red: accentSoftRGB.0, green: accentSoftRGB.1, blue: accentSoftRGB.2, alpha: 1.0)
                    ctx.addPath(path)
                    ctx.fillPath()

                    let f = makeFont(size: 11.5, bold: true)
                    let attr = makeAttributedString(text, font: f, color: accentColor, lineSpacing: 0)
                    let line = CTLineCreateWithAttributedString(attr)
                    var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
                    let tw = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
                    ctx.textMatrix = .identity
                    ctx.textPosition = CGPoint(
                        x: cgR.minX + (cgR.width - tw) * 0.5,
                        y: cgR.minY + (cgR.height - (asc + desc)) * 0.5 + desc
                    )
                    CTLineDraw(line, ctx)
                    ctx.restoreGState()

                case .textFrame(let rect, let attrString):
                    drawCTFrameTopAligned(attrString: attrString, topDownRect: rect, bandTopPt: bandTopPt, bandHeightPt: bandHeightPt, in: ctx)

                case .tableGrid(let rect, let colWidths, let rowHeights, let cells):
                    let cgTable = toCG(rect)
                    let clipPath = CGPath(roundedRect: cgTable, cornerWidth: 8.0, cornerHeight: 8.0, transform: nil)
                    ctx.saveGState()
                    ctx.addPath(clipPath)
                    ctx.clip()

                    ctx.setFillColor(red: surfaceRGB.0, green: surfaceRGB.1, blue: surfaceRGB.2, alpha: 1.0)
                    ctx.fill(cgTable)

                    var rowTopDoc = rect.minY
                    for rIdx in 0..<rowHeights.count {
                        let rH = rowHeights[rIdx]
                        let rowRectDoc = CGRect(x: rect.minX, y: rowTopDoc, width: rect.width, height: rH)
                        let cgRow = toCG(rowRectDoc)
                        if rIdx == 0 {
                            ctx.setFillColor(red: insetRGB.0, green: insetRGB.1, blue: insetRGB.2, alpha: 1.0)
                            ctx.fill(cgRow)
                        }

                        var colX = rect.minX
                        for cIdx in 0..<colWidths.count {
                            let cW = colWidths[cIdx]
                            if rIdx < cells.count && cIdx < cells[rIdx].count {
                                let cellTextRect = CGRect(
                                    x: colX + 8.0,
                                    y: rowTopDoc + 7.0,
                                    width: max(20.0, cW - 16.0),
                                    height: max(14.0, rH - 14.0)
                                )
                                drawCTFrameTopAligned(
                                    attrString: cells[rIdx][cIdx],
                                    topDownRect: cellTextRect,
                                    bandTopPt: bandTopPt,
                                    bandHeightPt: bandHeightPt,
                                    in: ctx
                                )
                            }
                            if cIdx > 0 {
                                ctx.setStrokeColor(red: borderRGB.0, green: borderRGB.1, blue: borderRGB.2, alpha: 1.0)
                                ctx.setLineWidth(0.75)
                                ctx.move(to: CGPoint(x: colX, y: cgRow.minY))
                                ctx.addLine(to: CGPoint(x: colX, y: cgRow.maxY))
                                ctx.strokePath()
                            }
                            colX += cW
                        }

                        if rIdx > 0 {
                            ctx.setStrokeColor(red: borderRGB.0, green: borderRGB.1, blue: borderRGB.2, alpha: 1.0)
                            ctx.setLineWidth(0.75)
                            ctx.move(to: CGPoint(x: cgTable.minX, y: cgRow.maxY))
                            ctx.addLine(to: CGPoint(x: cgTable.maxX, y: cgRow.maxY))
                            ctx.strokePath()
                        }
                        rowTopDoc += rH
                    }
                    ctx.restoreGState()

                    ctx.saveGState()
                    ctx.setStrokeColor(red: borderRGB.0, green: borderRGB.1, blue: borderRGB.2, alpha: 1.0)
                    ctx.setLineWidth(1.0)
                    ctx.addPath(clipPath)
                    ctx.strokePath()
                    ctx.restoreGState()
                }
            }

            return ctx.makeImage()
        }

        guard let cgImg else { return nil }
        return RenderedBand(cgImage: cgImg, pixels: pixelData, bytesPerRow: bytesPerRow)
    }

    private static func drawCTFrameTopAligned(
        attrString: CFAttributedString,
        topDownRect: CGRect,
        bandTopPt: CGFloat,
        bandHeightPt: CGFloat,
        in ctx: CGContext
    ) {
        let localTop = topDownRect.minY - bandTopPt
        let maxY = bandHeightPt - localTop
        let generousHeight = topDownRect.height + 28.0
        let frameRect = CGRect(
            x: topDownRect.minX,
            y: maxY - generousHeight,
            width: topDownRect.width,
            height: generousHeight
        )
        let framesetter = CTFramesetterCreateWithAttributedString(attrString)
        let path = CGPath(rect: frameRect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        ctx.saveGState()
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    // MARK: - Private CoreText Typography & Asset Helpers

    private static func makeFont(size: CGFloat, bold: Bool) -> CTFont {
        if let uiFont = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, "zh-Hans" as CFString) {
            return uiFont
        }
        let fallbackName = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
        return CTFontCreateWithName(fallbackName as CFString, size, nil)
    }

    private static func makeMonospaceFont(size: CGFloat) -> CTFont {
        CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
    }

    private static func makeParagraphStyle(
        lineSpacing: CGFloat,
        alignment: CTTextAlignment = .left,
        lineBreakMode: CTLineBreakMode = .byWordWrapping
    ) -> CTParagraphStyle {
        var spacing = lineSpacing
        var align = alignment
        var breakMode = lineBreakMode
        return withUnsafePointer(to: &spacing) { spacingPtr in
            withUnsafePointer(to: &align) { alignPtr in
                withUnsafePointer(to: &breakMode) { breakPtr in
                    let settings: [CTParagraphStyleSetting] = [
                        CTParagraphStyleSetting(
                            spec: .lineSpacingAdjustment,
                            valueSize: MemoryLayout<CGFloat>.size,
                            value: spacingPtr
                        ),
                        CTParagraphStyleSetting(
                            spec: .alignment,
                            valueSize: MemoryLayout<CTTextAlignment>.size,
                            value: alignPtr
                        ),
                        CTParagraphStyleSetting(
                            spec: .lineBreakMode,
                            valueSize: MemoryLayout<CTLineBreakMode>.size,
                            value: breakPtr
                        ),
                    ]
                    return CTParagraphStyleCreate(settings, settings.count)
                }
            }
        }
    }

    private static func makeAttributedString(
        _ text: String,
        font: CTFont,
        color: CGColor,
        lineSpacing: CGFloat,
        alignment: CTTextAlignment = .left
    ) -> CFAttributedString {
        let mas = CFAttributedStringCreateMutable(kCFAllocatorDefault, 0)!
        CFAttributedStringReplaceString(mas, CFRange(location: 0, length: 0), text as CFString)
        let fullRange = CFRange(location: 0, length: CFAttributedStringGetLength(mas))
        let paraStyle = makeParagraphStyle(lineSpacing: lineSpacing, alignment: alignment)
        CFAttributedStringSetAttribute(mas, fullRange, kCTFontAttributeName, font)
        CFAttributedStringSetAttribute(mas, fullRange, kCTForegroundColorAttributeName, color)
        CFAttributedStringSetAttribute(mas, fullRange, kCTParagraphStyleAttributeName, paraStyle)
        return mas
    }

    private static func makeRichInlineAttributedString(
        _ rawMarkdownLine: String,
        baseFontSize: CGFloat,
        baseBold: Bool,
        monospace: Bool,
        baseFont: CTFont,
        color: CGColor,
        colorSpace: CGColorSpace,
        lineSpacing: CGFloat,
        alignment: CTTextAlignment = .left
    ) -> CFAttributedString {
        if monospace {
            return makeAttributedString(rawMarkdownLine, font: baseFont, color: color, lineSpacing: lineSpacing, alignment: alignment)
        }

        struct SpanAttr {
            let range: CFRange
            let bold: Bool
            let code: Bool
        }

        var plain = ""
        var spans: [SpanAttr] = []
        let chars = Array(rawMarkdownLine)
        var idx = 0

        func utf16Len(_ s: String) -> Int { s.utf16.count }

        while idx < chars.count {
            if idx + 1 < chars.count && chars[idx] == "*" && chars[idx + 1] == "*" {
                if let closeIdx = findClosingPair(chars, from: idx + 2, ch: "*") {
                    let inner = String(chars[(idx + 2)..<closeIdx])
                    let start = utf16Len(plain)
                    plain += inner
                    spans.append(SpanAttr(range: CFRange(location: start, length: utf16Len(inner)), bold: true, code: false))
                    idx = closeIdx + 2
                    continue
                }
            }
            if idx + 1 < chars.count && chars[idx] == "=" && chars[idx + 1] == "=" {
                if let closeIdx = findClosingPair(chars, from: idx + 2, ch: "=") {
                    let inner = String(chars[(idx + 2)..<closeIdx])
                    let start = utf16Len(plain)
                    plain += inner
                    spans.append(SpanAttr(range: CFRange(location: start, length: utf16Len(inner)), bold: true, code: false))
                    idx = closeIdx + 2
                    continue
                }
            }
            if chars[idx] == "`" {
                var closeIdx: Int?
                var scan = idx + 1
                while scan < chars.count {
                    if chars[scan] == "`" { closeIdx = scan; break }
                    scan += 1
                }
                if let cIdx = closeIdx, cIdx > idx + 1 {
                    let inner = String(chars[(idx + 1)..<cIdx])
                    let start = utf16Len(plain)
                    plain += inner
                    spans.append(SpanAttr(range: CFRange(location: start, length: utf16Len(inner)), bold: baseBold, code: true))
                    idx = cIdx + 1
                    continue
                }
            }
            if chars[idx] == "$" && (idx == 0 || chars[idx - 1] != "\\") {
                var closeIdx: Int?
                var scan = idx + 1
                while scan < chars.count {
                    if chars[scan] == "$" && chars[scan - 1] != "\\" {
                        closeIdx = scan
                        break
                    }
                    scan += 1
                }
                if let cIdx = closeIdx, cIdx > idx + 1 {
                    let rawFormula = String(chars[(idx + 1)..<cIdx]).trimmingCharacters(in: .whitespaces)
                    if !rawFormula.isEmpty {
                        let pretty = formatDisplayMathFormula(rawFormula)
                        let start = utf16Len(plain)
                        plain += pretty
                        spans.append(SpanAttr(range: CFRange(location: start, length: utf16Len(pretty)), bold: true, code: true))
                        idx = cIdx + 1
                        continue
                    }
                }
            }
            plain.append(chars[idx])
            idx += 1
        }

        let safePlain = plain.isEmpty ? " " : plain
        let mas = CFAttributedStringCreateMutable(kCFAllocatorDefault, 0)!
        CFAttributedStringReplaceString(mas, CFRange(location: 0, length: 0), safePlain as CFString)
        let fullLen = CFAttributedStringGetLength(mas)
        let fullRange = CFRange(location: 0, length: fullLen)
        let paraStyle = makeParagraphStyle(lineSpacing: lineSpacing, alignment: alignment)
        CFAttributedStringSetAttribute(mas, fullRange, kCTFontAttributeName, baseFont)
        CFAttributedStringSetAttribute(mas, fullRange, kCTForegroundColorAttributeName, color)
        CFAttributedStringSetAttribute(mas, fullRange, kCTParagraphStyleAttributeName, paraStyle)

        let boldFont = makeFont(size: baseFontSize, bold: true)
        let codeFont = makeMonospaceFont(size: max(11.0, baseFontSize - 1.5))
        let accentFg = CGColor(colorSpace: colorSpace, components: [accentRGB.0, accentRGB.1, accentRGB.2, 1.0])!

        for sp in spans where sp.range.length > 0 && sp.range.location + sp.range.length <= fullLen {
            if sp.code {
                CFAttributedStringSetAttribute(mas, sp.range, kCTFontAttributeName, codeFont)
                CFAttributedStringSetAttribute(mas, sp.range, kCTForegroundColorAttributeName, accentFg)
            } else if sp.bold {
                CFAttributedStringSetAttribute(mas, sp.range, kCTFontAttributeName, boldFont)
            }
        }
        return mas
    }

    private static func findClosingPair(_ chars: [Character], from start: Int, ch: Character) -> Int? {
        var j = start
        while j + 1 < chars.count {
            if chars[j] == ch && chars[j + 1] == ch {
                return j > start ? j : nil
            }
            j += 1
        }
        return nil
    }

    private static func formatDisplayMathFormula(_ raw: String) -> String {
        var s = raw
        let replacements: [(String, String)] = [
            ("\\leq", "≤"), ("\\le", "≤"),
            ("\\geq", "≥"), ("\\ge", "≥"),
            ("\\neq", "≠"), ("\\ne", "≠"),
            ("\\approx", "≈"), ("\\equiv", "≡"),
            ("\\pm", "±"), ("\\times", "×"), ("\\div", "÷"), ("\\cdot", "·"),
            ("\\infty", "∞"), ("\\partial", "∂"), ("\\nabla", "∇"),
            ("\\sum", "∑"), ("\\prod", "∏"), ("\\int", "∫"),
            ("\\rightarrow", "→"), ("\\to", "→"), ("\\Rightarrow", "⇒"),
            ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"),
            ("\\theta", "θ"), ("\\lambda", "λ"), ("\\mu", "μ"), ("\\pi", "π"),
            ("\\sigma", "σ"), ("\\omega", "ω"), ("\\Delta", "Δ"), ("\\Omega", "Ω"),
        ]
        for (k, v) in replacements {
            s = s.replacingOccurrences(of: k, with: v)
        }
        s = s.replacingOccurrences(
            of: #"\\frac\{([^{}]+)\}\{([^{}]+)\}"#,
            with: "($1)/($2)",
            options: .regularExpression
        )
        s = s.replacingOccurrences(
            of: #"\\sqrt\{([^{}]+)\}"#,
            with: "√($1)",
            options: .regularExpression
        )
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func measureAttributedHeight(_ attr: CFAttributedString, width: CGFloat) -> CGFloat {
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: max(40.0, width), height: .greatestFiniteMagnitude),
            nil
        )
        return max(18.0, ceil(suggested.height) + 4.0)
    }

    private static func decodeVaultCGImage(vault: VaultManager, assetId: String, maxPixelSize: Int) -> CGImage? {
        guard let (data, _) = try? vault.getAssetBytes(assetId: assetId), !data.isEmpty else {
            return nil
        }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary),
              CGImageSourceGetCount(src) > 0 else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private static func noteKindDisplayName(_ type: String) -> String {
        switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sketch": return "涂鸦"
        case "mindmap": return "导图"
        case "topology": return "拓扑"
        case "voice": return "语音"
        default: return "图文"
        }
    }

    private static func formatNoteDateLabel(_ iso: String) -> String {
        let trimmed = iso.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        if let d = f1.date(from: trimmed) ?? f2.date(from: trimmed) {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd HH:mm"
            return df.string(from: d)
        }
        return String(trimmed.prefix(16))
    }
}
