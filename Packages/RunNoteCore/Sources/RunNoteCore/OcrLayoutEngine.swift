import CoreGraphics
import Foundation
import ImageIO
import PDFKit
#if canImport(Vision)
import Vision
#endif

/// Normalized top-left `[0...1]` text bounding box for 2D layout & table/formula reconstruction.
public struct OcrLayoutBox: Sendable, Equatable {
    public var text: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.x = max(0.0, min(1.0, x.isFinite ? x : 0.0))
        self.y = max(0.0, min(1.0, y.isFinite ? y : 0.0))
        self.width = max(0.002, min(1.0, width.isFinite ? width : 0.01))
        self.height = max(0.002, min(1.0, height.isFinite ? height : 0.01))
    }

    public var maxX: Double { min(1.0, x + width) }
    public var maxY: Double { min(1.0, y + height) }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }

    /// Converts Apple `Vision` bottom-left normalized `boundingBox` (`y=0` bottom, `y=1` top) to top-left `[0...1]`.
    public static func fromVisionBoundingBox(text: String, boundingBox: CGRect) -> OcrLayoutBox {
        let topY = 1.0 - Double(boundingBox.maxY)
        return OcrLayoutBox(
            text: text,
            x: Double(boundingBox.minX),
            y: topY,
            width: Double(boundingBox.width),
            height: Double(boundingBox.height)
        )
    }
}

public struct OcrRuledGrid: Sendable, Equatable {
    public var horizontalLinesY: [Double]
    public var verticalLinesX: [Double]

    public var hasGrid: Bool {
        horizontalLinesY.count >= 2 && verticalLinesX.count >= 2
    }

    public init(horizontalLinesY: [Double] = [], verticalLinesX: [Double] = []) {
        self.horizontalLinesY = horizontalLinesY.sorted()
        self.verticalLinesX = verticalLinesX.sorted()
    }
}

public struct OcrLayoutResult: Sendable, Equatable {
    public var plainText: String
    public var markdown: String
    public var hasTable: Bool
    public var tableMarkdown: String
    public var tableHtml: String
    public var hasFormula: Bool
    public var formulas: [String]
    public var elapsedMs: Int

    public init(
        plainText: String = "",
        markdown: String = "",
        hasTable: Bool = false,
        tableMarkdown: String = "",
        tableHtml: String = "",
        hasFormula: Bool = false,
        formulas: [String] = [],
        elapsedMs: Int = 1
    ) {
        self.plainText = plainText
        self.markdown = markdown
        self.hasTable = hasTable
        self.tableMarkdown = tableMarkdown
        self.tableHtml = tableHtml
        self.hasFormula = hasFormula
        self.formulas = formulas
        self.elapsedMs = max(1, elapsedMs)
    }
}

/// On-device layout-aware OCR engine (`v4.3.0`):
/// 1. Detects ruled horizontal/vertical grid lines in `CGImage` bitmaps.
/// 2. Clusters 2D text bounding boxes into editable GFM Markdown pipe tables + `<table class="rn-table">` HTML.
/// 3. Recognizes mathematical formulas (superscripts, subscripts, roots, integrals, summations, fractions, Greek symbols)
///    and normalizes them into `$...$` / `$$...$$`.
public enum OcrLayoutEngine {

    // MARK: - 1. End-to-End Image / PDF Layout Recognition

    public static func recognizeLayout(imageData: Data) throws -> OcrLayoutResult {
        guard !imageData.isEmpty else {
            throw VaultError.invalidArgument("图片数据无效")
        }
        let startNs = DispatchTime.now().uptimeNanoseconds

        if ImageTranscoder.isPdfBytes(imageData) {
            guard let doc = PDFDocument(data: imageData), doc.pageCount > 0 else {
                throw VaultError.invalidArgument("读取文件失败")
            }
            if doc.isLocked {
                throw VaultError.invalidArgument("文件已加密")
            }
            var mdPages: [String] = []
            var plainPages: [String] = []
            var tableMds: [String] = []
            var tableHtmls: [String] = []
            var allFormulas: [String] = []

            let maxPages = min(doc.pageCount, 30)
            for idx in 0..<maxPages {
                autoreleasepool {
                    guard let page = doc.page(at: idx),
                          let cgImg = PdfZoneProcessor.renderUprightPageCGImage(page, maxEdge: 2200),
                          let pageRes = try? recognizeCGImageLayout(cgImg, orientation: .up) else {
                        return
                    }
                    if !pageRes.plainText.isEmpty { plainPages.append(pageRes.plainText) }
                    if !pageRes.markdown.isEmpty { mdPages.append(pageRes.markdown) }
                    if pageRes.hasTable {
                        if !pageRes.tableMarkdown.isEmpty { tableMds.append(pageRes.tableMarkdown) }
                        if !pageRes.tableHtml.isEmpty { tableHtmls.append(pageRes.tableHtml) }
                    }
                    allFormulas.append(contentsOf: pageRes.formulas)
                }
            }
            let elapsed = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            return OcrLayoutResult(
                plainText: plainPages.joined(separator: "\n\n"),
                markdown: mdPages.joined(separator: "\n\n"),
                hasTable: !tableMds.isEmpty,
                tableMarkdown: tableMds.joined(separator: "\n\n"),
                tableHtml: tableHtmls.joined(separator: "\n"),
                hasFormula: !allFormulas.isEmpty,
                formulas: allFormulas,
                elapsedMs: elapsed
            )
        }

        // Normalize upright first so CGImage grid detector and Vision share identical top-left orientation
        let normBytes = (try? ImageTranscoder.normalizeForOcr(imageData).0) ?? imageData
        guard let src = CGImageSourceCreateWithData(normBytes as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw VaultError.invalidArgument("图片数据无效")
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let rawOrient = (props?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orient = CGImagePropertyOrientation(rawValue: rawOrient) ?? .up

        var res = try recognizeCGImageLayout(cgImage, orientation: orient)
        res.elapsedMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
        return res
    }

    public static func recognizeCGImageLayout(
        _ cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up
    ) throws -> OcrLayoutResult {
        #if canImport(Vision)
        let startNs = DispatchTime.now().uptimeNanoseconds
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        var boxes: [OcrLayoutBox] = []
        boxes.reserveCapacity(observations.count)
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            boxes.append(OcrLayoutBox.fromVisionBoundingBox(text: trimmed, boundingBox: obs.boundingBox))
        }

        let grid = (orientation == .up) ? detectRuledGrid(in: cgImage) : OcrRuledGrid()
        var layout = reconstructLayout(from: boxes, ruledGrid: grid)
        layout.elapsedMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
        return layout
        #else
        throw VaultError.ioError("当前设备不支持")
        #endif
    }

    // MARK: - 2. Ruled Horizontal / Vertical Grid-Line Detector (`CGImage`)

    public static func detectRuledGrid(in cgImage: CGImage) -> OcrRuledGrid {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW >= 32, srcH >= 32 else { return OcrRuledGrid() }

        let maxDim = 640
        let scale = min(1.0, Double(maxDim) / Double(max(srcW, srcH)))
        let w = max(32, Int((Double(srcW) * scale).rounded()))
        let h = max(32, Int((Double(srcH) * scale).rounded()))

        var gray = [UInt8](repeating: 255, count: w * h)
        let graySpace = CGColorSpaceCreateDeviceGray()
        let renderedOk: Bool = gray.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard renderedOk else { return OcrRuledGrid() }

        // Estimate global background brightness (light paper vs dark screen)
        var hist = [Int](repeating: 0, count: 256)
        for px in gray { hist[Int(px)] += 1 }
        var cum = 0
        var medianLum = 220
        let halfTotal = (w * h) / 2
        for i in 0..<256 {
            cum += hist[i]
            if cum >= halfTotal {
                medianLum = i
                break
            }
        }
        let isDarkBackground = medianLum < 110

        func isStrokePixel(_ lum: UInt8) -> Bool {
            if isDarkBackground {
                return Int(lum) > medianLum + 36
            } else {
                return Int(lum) < medianLum - 36
            }
        }

        // Detect horizontal ruled lines (longest contiguous/bridged stroke run >= 34% width)
        var rawHorizY: [Double] = []
        let minHorizRun = max(16, Int(Double(w) * 0.34))
        for y in 2..<(h - 2) {
            let rowOff = y * w
            var bestRun = 0
            var curRun = 0
            var gap = 0
            for x in 0..<w {
                let hit = isStrokePixel(gray[rowOff + x])
                if hit {
                    curRun += 1 + gap
                    gap = 0
                    if curRun > bestRun { bestRun = curRun }
                } else {
                    gap += 1
                    if gap > 3 {
                        curRun = 0
                        gap = 0
                    }
                }
            }
            // Verify line is thin (not a solid filled banner > 14px thick)
            if bestRun >= minHorizRun {
                let aboveOff = max(0, y - 6) * w
                let belowOff = min(h - 1, y + 6) * w
                var contrastCount = 0
                var probeCount = 0
                var x = 4
                while x < w - 4 {
                    if isStrokePixel(gray[rowOff + x]) {
                        probeCount += 1
                        if !isStrokePixel(gray[aboveOff + x]) || !isStrokePixel(gray[belowOff + x]) {
                            contrastCount += 1
                        }
                    }
                    x += 4
                }
                if probeCount > 0 && contrastCount * 2 >= probeCount {
                    rawHorizY.append(Double(y) / Double(h))
                }
            }
        }

        // Detect vertical ruled lines (longest contiguous/bridged stroke run >= 18% height)
        var rawVertX: [Double] = []
        let minVertRun = max(14, Int(Double(h) * 0.18))
        for x in 2..<(w - 2) {
            var bestRun = 0
            var curRun = 0
            var gap = 0
            for y in 0..<h {
                let hit = isStrokePixel(gray[y * w + x])
                if hit {
                    curRun += 1 + gap
                    gap = 0
                    if curRun > bestRun { bestRun = curRun }
                } else {
                    gap += 1
                    if gap > 3 {
                        curRun = 0
                        gap = 0
                    }
                }
            }
            if bestRun >= minVertRun {
                let leftX = max(0, x - 6)
                let rightX = min(w - 1, x + 6)
                var contrastCount = 0
                var probeCount = 0
                var y = 4
                while y < h - 4 {
                    if isStrokePixel(gray[y * w + x]) {
                        probeCount += 1
                        if !isStrokePixel(gray[y * w + leftX]) || !isStrokePixel(gray[y * w + rightX]) {
                            contrastCount += 1
                        }
                    }
                    y += 4
                }
                if probeCount > 0 && contrastCount * 2 >= probeCount {
                    rawVertX.append(Double(x) / Double(w))
                }
            }
        }

        return OcrRuledGrid(
            horizontalLinesY: mergeClose1DCoordinates(rawHorizY, minGap: 0.018),
            verticalLinesX: mergeClose1DCoordinates(rawVertX, minGap: 0.022)
        )
    }

    private static func mergeClose1DCoordinates(_ sortedCoords: [Double], minGap: Double) -> [Double] {
        guard !sortedCoords.isEmpty else { return [] }
        let sorted = sortedCoords.sorted()
        var merged: [Double] = []
        var clusterSum = sorted[0]
        var clusterCount = 1
        var prev = sorted[0]

        for val in sorted.dropFirst() {
            if val - prev <= minGap {
                clusterSum += val
                clusterCount += 1
            } else {
                merged.append(clusterSum / Double(clusterCount))
                clusterSum = val
                clusterCount = 1
            }
            prev = val
        }
        merged.append(clusterSum / Double(clusterCount))
        return merged
    }

    // MARK: - 3. 2D Bounding-Box Table Clustering & Formula Layout Reconstruction

    public static func reconstructLayout(
        from rawBoxes: [OcrLayoutBox],
        ruledGrid: OcrRuledGrid? = nil
    ) -> OcrLayoutResult {
        let nonEmpty = rawBoxes.filter { !$0.text.isEmpty }
        guard !nonEmpty.isEmpty else {
            return OcrLayoutResult()
        }

        let grid = ruledGrid ?? OcrRuledGrid()
        let mergedSuperscriptBoxes = coalesceGeometricSuperscripts(nonEmpty)
        let visualRows = groupIntoVisualRows(mergedSuperscriptBoxes, horizontalLinesY: grid.horizontalLinesY)

        // Merge intra-cell adjacent word tokens while keeping distinct table cells separate
        let cellRows: [[OcrLayoutBox]] = visualRows.map { row in
            mergeAdjacentTokensInRow(row, verticalLinesX: grid.verticalLinesX)
        }

        // Plain text output
        let plainLines = cellRows.map { row in
            row.map(\.text).joined(separator: "   ").trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        let plainText = plainLines.joined(separator: "\n")

        // Identify contiguous multi-column table row spans
        var mdBlocks: [String] = []
        var extractedTableMds: [String] = []
        var extractedTableHtmls: [String] = []
        var extractedFormulas: [String] = []

        var rIdx = 0
        while rIdx < cellRows.count {
            if let tableSpan = tryExtractTableBlock(
                rows: cellRows,
                startRow: rIdx,
                grid: grid
            ) {
                extractedTableMds.append(tableSpan.markdown)
                extractedTableHtmls.append(tableSpan.html)
                extractedFormulas.append(contentsOf: tableSpan.formulas)
                mdBlocks.append(tableSpan.markdown)
                rIdx = tableSpan.nextRowIndex
                continue
            }

            let row = cellRows[rIdx]
            let joinedRow = joinTokensNaturally(row.map(\.text))
            let mathNormalized = normalizeLineWithMath(joinedRow)
            if !mathNormalized.formulas.isEmpty {
                extractedFormulas.append(contentsOf: mathNormalized.formulas)
            }
            if !mathNormalized.line.isEmpty {
                mdBlocks.append(mathNormalized.line)
            }
            rIdx += 1
        }

        let finalMd = mdBlocks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return OcrLayoutResult(
            plainText: plainText,
            markdown: finalMd,
            hasTable: !extractedTableMds.isEmpty,
            tableMarkdown: extractedTableMds.joined(separator: "\n\n"),
            tableHtml: extractedTableHtmls.joined(separator: "\n"),
            hasFormula: !extractedFormulas.isEmpty,
            formulas: extractedFormulas,
            elapsedMs: 1
        )
    }

    // MARK: - Geometric Superscript Coalescing & Row / Column Clustering

    private static func coalesceGeometricSuperscripts(_ boxes: [OcrLayoutBox]) -> [OcrLayoutBox] {
        guard boxes.count >= 2 else { return boxes }
        let sorted = boxes.sorted { a, b in
            if abs(a.midY - b.midY) > min(a.height, b.height) * 0.9 {
                return a.midY < b.midY
            }
            return a.x < b.x
        }
        var consumed = Set<Int>()
        var result: [OcrLayoutBox] = []

        for i in 0..<sorted.count {
            if consumed.contains(i) { continue }
            var cur = sorted[i]
            // Check if immediate right neighbor is a small raised exponent token (e.g. `2`, `n`, `-1`)
            for j in 0..<sorted.count where j != i && !consumed.contains(j) {
                let cand = sorted[j]
                let horizGap = cand.x - cur.maxX
                let isSmallExponent = cand.text.count <= 3
                    && cand.height <= cur.height * 0.78
                    && horizGap >= -cur.height * 0.25
                    && horizGap <= cur.height * 0.55
                    && cand.midY < cur.midY - cur.height * 0.16
                    && cand.maxY <= cur.midY + cur.height * 0.18
                    && cand.text.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "+" || $0 == "n" || $0 == "x" || $0 == "i" })
                    && cur.text.last.map({ $0.isLetter || $0.isNumber || $0 == ")" }) == true
                if isSmallExponent {
                    cur = OcrLayoutBox(
                        text: "\(cur.text)^{\(cand.text)}",
                        x: cur.x,
                        y: min(cur.y, cand.y),
                        width: max(cur.maxX, cand.maxX) - cur.x,
                        height: max(cur.maxY, cand.maxY) - min(cur.y, cand.y)
                    )
                    consumed.insert(j)
                }
            }
            result.append(cur)
        }
        return result
    }

    private static func groupIntoVisualRows(
        _ boxes: [OcrLayoutBox],
        horizontalLinesY: [Double]
    ) -> [[OcrLayoutBox]] {
        let sorted = boxes.sorted { a, b in
            if abs(a.midY - b.midY) > min(a.height, b.height) * 0.58 {
                return a.midY < b.midY
            }
            return a.x < b.x
        }

        func hasRuledLineBetween(_ y1: Double, _ y2: Double) -> Bool {
            let lo = min(y1, y2)
            let hi = max(y1, y2)
            guard hi - lo > 0.004 else { return false }
            return horizontalLinesY.contains { $0 > lo + 0.002 && $0 < hi - 0.002 }
        }

        var rows: [[OcrLayoutBox]] = []
        for box in sorted {
            if let lastIdx = rows.indices.last {
                let row = rows[lastIdx]
                let avgMidY = row.reduce(0.0) { $0 + $1.midY } / Double(row.count)
                let avgH = row.reduce(0.0) { $0 + $1.height } / Double(row.count)
                let sameBand = abs(box.midY - avgMidY) <= max(box.height, avgH) * 0.58
                if sameBand && !hasRuledLineBetween(avgMidY, box.midY) {
                    rows[lastIdx].append(box)
                    continue
                }
            }
            rows.append([box])
        }
        return rows.map { $0.sorted { $0.x < $1.x } }
    }

    private static func mergeAdjacentTokensInRow(
        _ sortedRow: [OcrLayoutBox],
        verticalLinesX: [Double]
    ) -> [OcrLayoutBox] {
        guard sortedRow.count >= 2 else { return sortedRow }

        func hasVerticalLineBetween(_ x1: Double, _ x2: Double) -> Bool {
            let lo = min(x1, x2)
            let hi = max(x1, x2)
            return verticalLinesX.contains { $0 >= lo - 0.004 && $0 <= hi + 0.004 }
        }

        var merged: [OcrLayoutBox] = [sortedRow[0]]
        for next in sortedRow.dropFirst() {
            let prev = merged[merged.count - 1]
            let gap = next.x - prev.maxX
            let refH = max(0.012, (prev.height + next.height) * 0.5)
            // Merge tokens within normal word spacing unless a vertical ruled line separates them
            let maxWordGap = max(0.022, refH * 1.15)
            if gap <= maxWordGap && !hasVerticalLineBetween(prev.maxX, next.x) {
                let combinedText = joinTokensNaturally([prev.text, next.text])
                let minY = min(prev.y, next.y)
                let maxY = max(prev.maxY, next.maxY)
                let minX = min(prev.x, next.x)
                let maxX = max(prev.maxX, next.maxX)
                merged[merged.count - 1] = OcrLayoutBox(
                    text: combinedText,
                    x: minX,
                    y: minY,
                    width: maxX - minX,
                    height: maxY - minY
                )
            } else {
                merged.append(next)
            }
        }
        return merged
    }

    private struct ExtractedTableSpan {
        let markdown: String
        let html: String
        let formulas: [String]
        let nextRowIndex: Int
    }

    private static func tryExtractTableBlock(
        rows: [[OcrLayoutBox]],
        startRow: Int,
        grid: OcrRuledGrid
    ) -> ExtractedTableSpan? {
        guard startRow + 1 < rows.count else { return nil }
        guard rows[startRow].count >= 2 else { return nil }

        // Collect contiguous candidate table rows (allowing an occasional 1-cell row inside a multi-row table if bounded by >=2-cell rows)
        var endRow = startRow
        while endRow < rows.count {
            let r = rows[endRow]
            if r.count >= 2 {
                endRow += 1
            } else if r.count == 1,
                      endRow > startRow,
                      endRow + 1 < rows.count,
                      rows[endRow + 1].count >= 2 {
                // Check vertical proximity so trailing paragraph isn't swallowed
                let prevMaxY = rows[endRow - 1].map(\.maxY).max() ?? 0
                let curMinY = r[0].y
                let avgH = rows[endRow - 1].reduce(0.0) { $0 + $1.height } / Double(rows[endRow - 1].count)
                if curMinY - prevMaxY <= max(0.06, avgH * 2.4) {
                    endRow += 1
                } else {
                    break
                }
            } else {
                break
            }
        }

        let candidateRows = Array(rows[startRow..<endRow])
        let multiCellRowCount = candidateRows.filter { $0.count >= 2 }.count
        guard multiCellRowCount >= 2 else { return nil }

        // Build column X spans `[minX, maxX]` across candidate rows
        let colAnchors = inferColumnAnchors(for: candidateRows, verticalLinesX: grid.verticalLinesX)
        let colCount = colAnchors.count
        guard colCount >= 2 && colCount <= 16 else { return nil }

        // Map every box into its best-matching column
        var gridCells = Array(
            repeating: Array(repeating: "", count: colCount),
            count: candidateRows.count
        )
        var nonEmptyRowCols = 0
        var formulasFound: [String] = []

        for (rOffset, row) in candidateRows.enumerated() {
            var usedColsInRow = Set<Int>()
            for box in row {
                let cIdx = bestColumnIndex(for: box, anchors: colAnchors)
                usedColsInRow.insert(cIdx)
                let mathCell = normalizeCellMath(box.text)
                if !mathCell.formulas.isEmpty {
                    formulasFound.append(contentsOf: mathCell.formulas)
                }
                let cleanPiece = mathCell.text
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if gridCells[rOffset][cIdx].isEmpty {
                    gridCells[rOffset][cIdx] = cleanPiece
                } else {
                    gridCells[rOffset][cIdx] = joinTokensNaturally([gridCells[rOffset][cIdx], cleanPiece])
                }
            }
            if usedColsInRow.count >= 2 {
                nonEmptyRowCols += 1
            }
        }

        guard nonEmptyRowCols >= 2 else { return nil }

        // Prune completely empty columns
        let activeCols = (0..<colCount).filter { col in
            gridCells.contains { !$0[col].isEmpty }
        }
        guard activeCols.count >= 2 else { return nil }

        let prunedGrid: [[String]] = gridCells.map { row in
            activeCols.map { row[$0] }
        }
        let finalColCount = activeCols.count

        // Detect numeric right-aligned columns (from body rows)
        var alignments: [String?] = Array(repeating: nil, count: finalColCount)
        if prunedGrid.count >= 2 {
            for col in 0..<finalColCount {
                let bodyVals = prunedGrid.dropFirst().map { $0[col] }.filter { !$0.isEmpty }
                if bodyVals.count >= 1 && bodyVals.allSatisfy({ isNumericOrCurrencyCell($0) }) {
                    alignments[col] = "right"
                }
            }
        }

        let tableMd = buildGfmTable(rows: prunedGrid, alignments: alignments)
        let tableHtml = buildHtmlTable(rows: prunedGrid, alignments: alignments)
        return ExtractedTableSpan(
            markdown: tableMd,
            html: tableHtml,
            formulas: formulasFound,
            nextRowIndex: endRow
        )
    }

    private struct ColumnAnchor {
        var minX: Double
        var maxX: Double
        var sumMidX: Double
        var count: Int
        var center: Double { sumMidX / Double(max(1, count)) }
    }

    private static func inferColumnAnchors(
        for rows: [[OcrLayoutBox]],
        verticalLinesX: [Double]
    ) -> [ColumnAnchor] {
        let allBoxes = rows.flatMap { $0 }
        guard !allBoxes.isEmpty else { return [] }

        let blockMinX = allBoxes.map(\.x).min() ?? 0.0
        let blockMaxX = allBoxes.map(\.maxX).max() ?? 1.0
        let internalVLines = verticalLinesX.filter { $0 > blockMinX - 0.03 && $0 < blockMaxX + 0.03 }

        // Tier 1: If ruled grid provides >= 2 vertical dividers (or >= 3 border+divider lines), build bins from vertical lines
        if internalVLines.count >= 2 {
            var boundaries: [Double] = []
            if let firstV = internalVLines.first, firstV > blockMinX + 0.05 {
                boundaries.append(max(0.0, blockMinX - 0.01))
            }
            boundaries.append(contentsOf: internalVLines)
            if let lastV = internalVLines.last, lastV < blockMaxX - 0.05 {
                boundaries.append(min(1.0, blockMaxX + 0.01))
            }
            if boundaries.count >= 3 {
                var bins: [ColumnAnchor] = []
                for i in 0..<(boundaries.count - 1) {
                    let lo = boundaries[i]
                    let hi = boundaries[i + 1]
                    if hi - lo >= 0.025 {
                        let mid = (lo + hi) * 0.5
                        bins.append(ColumnAnchor(minX: lo, maxX: hi, sumMidX: mid, count: 1))
                    }
                }
                if bins.count >= 2 {
                    return bins
                }
            }
        }

        // Tier 2: Interval overlap + center proximity clustering across all boxes in the table candidate
        let sortedByX = allBoxes.sorted { $0.midX < $1.midX }
        let avgH = allBoxes.reduce(0.0) { $0 + $1.height } / Double(allBoxes.count)
        let centerTol = max(0.045, avgH * 1.8)

        var anchors: [ColumnAnchor] = []
        for box in sortedByX {
            var bestIdx: Int?
            var bestScore = Double.greatestFiniteMagnitude
            for (idx, anc) in anchors.enumerated() {
                let overlap = min(box.maxX, anc.maxX) - max(box.x, anc.minX)
                let centerDist = abs(box.midX - anc.center)
                if overlap > 0.004 || centerDist <= centerTol {
                    if centerDist < bestScore {
                        bestScore = centerDist
                        bestIdx = idx
                    }
                }
            }
            if let hit = bestIdx {
                anchors[hit].minX = min(anchors[hit].minX, box.x)
                anchors[hit].maxX = max(anchors[hit].maxX, box.maxX)
                anchors[hit].sumMidX += box.midX
                anchors[hit].count += 1
            } else {
                anchors.append(ColumnAnchor(minX: box.x, maxX: box.maxX, sumMidX: box.midX, count: 1))
            }
        }

        anchors.sort { $0.center < $1.center }
        return anchors
    }

    private static func bestColumnIndex(for box: OcrLayoutBox, anchors: [ColumnAnchor]) -> Int {
        var bestIdx = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (idx, anc) in anchors.enumerated() {
            if box.midX >= anc.minX && box.midX <= anc.maxX {
                return idx
            }
            let dist = abs(box.midX - anc.center)
            if dist < bestDist {
                bestDist = dist
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private static func isNumericOrCurrencyCell(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "0123456789.,+-−%$¥€£()")
        var hasDigit = false
        for sc in trimmed.unicodeScalars {
            if CharacterSet.decimalDigits.contains(sc) {
                hasDigit = true
            } else if !allowed.contains(sc) && !CharacterSet.whitespaces.contains(sc) {
                return false
            }
        }
        return hasDigit
    }

    private static func escapeGfmCell(_ cell: String) -> String {
        cell
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func buildGfmTable(rows: [[String]], alignments: [String?] = []) -> String {
        guard let header = rows.first, !header.isEmpty else { return "" }
        let colCount = header.count
        let headerLine = "| " + header.map(escapeGfmCell).joined(separator: " | ") + " |"
        let delimCells: [String] = (0..<colCount).map { idx in
            let align = idx < alignments.count ? alignments[idx] : nil
            switch align {
            case "center": return ":---:"
            case "right": return "---:"
            case "left": return ":---"
            default: return "---"
            }
        }
        let delimLine = "| " + delimCells.joined(separator: " | ") + " |"
        var lines = [headerLine, delimLine]
        for bodyRow in rows.dropFirst() {
            let padded = (0..<colCount).map { idx in
                escapeGfmCell(idx < bodyRow.count ? bodyRow[idx] : "")
            }
            lines.append("| " + padded.joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    public static func buildHtmlTable(rows: [[String]], alignments: [String?] = []) -> String {
        guard let header = rows.first, !header.isEmpty else { return "" }
        let colCount = header.count
        var html = "<table class=\"rn-table\"><thead><tr>"
        for col in 0..<colCount {
            let alignAttr = (col < alignments.count ? alignments[col] : nil).map { " align=\"\($0)\"" } ?? ""
            html += "<th\(alignAttr)>\(NoteCodec.escapeHtml(header[col]))</th>"
        }
        html += "</tr></thead><tbody>"
        for bodyRow in rows.dropFirst() {
            html += "<tr>"
            for col in 0..<colCount {
                let val = col < bodyRow.count ? bodyRow[col] : ""
                let alignAttr = (col < alignments.count ? alignments[col] : nil).map { " align=\"\($0)\"" } ?? ""
                html += "<td\(alignAttr)>\(NoteCodec.escapeHtml(val))</td>"
            }
            html += "</tr>"
        }
        html += "</tbody></table>"
        return html
    }

    // MARK: - 4. Mathematical Formula Detection & LaTeX Normalization (`$...$` / `$$...$$`)

    private static let superscriptMap: [Character: Character] = [
        "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4",
        "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9",
        "⁺": "+", "⁻": "-", "⁼": "=", "⁽": "(", "⁾": ")",
        "ⁿ": "n", "ⁱ": "i", "ˣ": "x", "ʸ": "y",
    ]

    private static let subscriptMap: [Character: Character] = [
        "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4",
        "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9",
        "₊": "+", "₋": "-", "₌": "=", "₍": "(", "₎": ")",
        "ₐ": "a", "ₑ": "e", "ₒ": "o", "ₓ": "x", "ₕ": "h",
        "ₖ": "k", "ₗ": "l", "ₘ": "m", "ₙ": "n", "ₚ": "p",
        "ₛ": "s", "ₜ": "t", "ᵢ": "i", "ⱼ": "j",
    ]

    private static let mathSymbolLatexMap: [Character: String] = [
        "≤": "\\le",
        "≥": "\\ge",
        "≠": "\\ne",
        "≈": "\\approx",
        "≡": "\\equiv",
        "±": "\\pm",
        "∓": "\\mp",
        "×": "\\times",
        "÷": "\\div",
        "∞": "\\infty",
        "∑": "\\sum",
        "∏": "\\prod",
        "∫": "\\int",
        "∂": "\\partial",
        "∇": "\\nabla",
        "∈": "\\in",
        "∉": "\\notin",
        "⊂": "\\subset",
        "⊆": "\\subseteq",
        "∪": "\\cup",
        "∩": "\\cap",
        "→": "\\to",
        "⇒": "\\Rightarrow",
        "⇔": "\\Leftrightarrow",
        "∀": "\\forall",
        "∃": "\\exists",
        "α": "\\alpha",
        "β": "\\beta",
        "γ": "\\gamma",
        "δ": "\\delta",
        "ε": "\\epsilon",
        "ζ": "\\zeta",
        "η": "\\eta",
        "θ": "\\theta",
        "λ": "\\lambda",
        "μ": "\\mu",
        "π": "\\pi",
        "ρ": "\\rho",
        "σ": "\\sigma",
        "τ": "\\tau",
        "φ": "\\phi",
        "ω": "\\omega",
        "Δ": "\\Delta",
        "Σ": "\\Sigma",
        "Π": "\\Pi",
        "Φ": "\\Phi",
        "Ω": "\\Omega",
    ]

    private static let parenFractionRegex = try! NSRegularExpression(
        pattern: #"(\([^\(\)\n]+\)|[A-Za-z0-9]+(?:\^\{[^\}]+\})?)\s*/\s*(\([^\(\)\n]+\)|[A-Za-z][A-Za-z0-9]*(?:\^\{[^\}]+\})?)"#
    )

    public static func containsMathIndicators(_ text: String) -> Bool {
        if text.contains("^{") || text.contains("_{") || text.contains("\\sqrt") || text.contains("\\frac") {
            return true
        }
        for ch in text {
            if ch == "√" || superscriptMap[ch] != nil || subscriptMap[ch] != nil || mathSymbolLatexMap[ch] != nil {
                return true
            }
        }
        return false
    }

    public static func convertMathExpressionToLatex(_ expr: String) -> String {
        let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if (trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$")) || (trimmed.hasPrefix("$") && trimmed.hasSuffix("$")) {
            return trimmed
        }

        let chars = Array(trimmed)
        var out = ""
        var i = 0

        while i < chars.count {
            let ch = chars[i]

            // Radical `√(...)` or `√token`
            if ch == "√" {
                i += 1
                while i < chars.count && chars[i] == " " { i += 1 }
                if i < chars.count && chars[i] == "(" {
                    var depth = 0
                    let start = i + 1
                    var closeIdx: Int?
                    var k = i
                    while k < chars.count {
                        if chars[k] == "(" { depth += 1 }
                        else if chars[k] == ")" {
                            depth -= 1
                            if depth == 0 {
                                closeIdx = k
                                break
                            }
                        }
                        k += 1
                    }
                    if let cIdx = closeIdx {
                        let inner = convertMathExpressionToLatex(String(chars[start..<cIdx]))
                        out += "\\sqrt{\(inner)}"
                        i = cIdx + 1
                        continue
                    }
                }
                var radToken = ""
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || superscriptMap[chars[i]] != nil || subscriptMap[chars[i]] != nil) {
                    radToken.append(chars[i])
                    i += 1
                }
                if !radToken.isEmpty {
                    let inner = convertMathExpressionToLatex(radToken)
                    out += "\\sqrt{\(inner)}"
                } else {
                    out += "\\sqrt{}"
                }
                continue
            }

            // Contiguous Unicode superscripts
            if let firstSup = superscriptMap[ch] {
                var supRun = String(firstSup)
                i += 1
                while i < chars.count, let nextSup = superscriptMap[chars[i]] {
                    supRun.append(nextSup)
                    i += 1
                }
                out += "^{\(supRun)}"
                continue
            }

            // Contiguous Unicode subscripts
            if let firstSub = subscriptMap[ch] {
                var subRun = String(firstSub)
                i += 1
                while i < chars.count, let nextSub = subscriptMap[chars[i]] {
                    subRun.append(nextSub)
                    i += 1
                }
                out += "_{\(subRun)}"
                continue
            }

            // Mathematical & Greek symbols
            if let latexCmd = mathSymbolLatexMap[ch] {
                if let prev = out.last, prev.isASCII && prev.isLetter {
                    out += " "
                }
                out += latexCmd
                if i + 1 < chars.count, chars[i + 1].isASCII && chars[i + 1].isLetter {
                    out += " "
                }
                i += 1
                continue
            }

            out.append(ch)
            i += 1
        }

        // Convert explicit algebraic fractions like `(a + b) / (c + d)` or `(x^{2}+1)/2x` when safe
        let matches = parenFractionRegex.matches(
            in: out,
            range: NSRange(out.startIndex..<out.endIndex, in: out)
        )
        if !matches.isEmpty {
            var rewritten = out
            for m in matches.reversed() where m.numberOfRanges >= 3 {
                guard let fullR = Range(m.range(at: 0), in: rewritten),
                      let numR = Range(m.range(at: 1), in: out),
                      let denR = Range(m.range(at: 2), in: out) else {
                    continue
                }
                var num = String(out[numR]).trimmingCharacters(in: .whitespaces)
                var den = String(out[denR]).trimmingCharacters(in: .whitespaces)
                let hadParen = num.hasPrefix("(") || den.hasPrefix("(")
                if !hadParen && !out.contains("=") && !out.contains("\\") && !out.contains("^{") {
                    continue
                }
                if num.hasPrefix("(") && num.hasSuffix(")") && num.count >= 2 {
                    num = String(num.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                }
                if den.hasPrefix("(") && den.hasSuffix(")") && den.count >= 2 {
                    den = String(den.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                }
                rewritten.replaceSubrange(fullR, with: "\\frac{\(num)}{\(den)}")
            }
            out = rewritten
        }

        return out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalizeLineWithMath(_ rawLine: String) -> (line: String, formulas: [String]) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", []) }
        guard containsMathIndicators(trimmed) else { return (trimmed, []) }

        let cjkCount = trimmed.unicodeScalars.filter { FtsSearchEngine.isCjkScalar($0) }.count
        if cjkCount == 0 {
            let latex = convertMathExpressionToLatex(trimmed)
            let wrapped = "$$\(latex)$$"
            return (wrapped, [wrapped])
        }

        // Mixed CJK prose + inline math expressions: wrap contiguous non-CJK math segments containing math indicators
        var result = ""
        var formulas: [String] = []
        var nonCjkBuffer = ""
        let cjkPunct = Set<Character>("，。；：！？、“”‘’（）【】《》")

        func flushBuffer() {
            guard !nonCjkBuffer.isEmpty else { return }
            if containsMathIndicators(nonCjkBuffer) {
                let leadSpaces = String(nonCjkBuffer.prefix(while: { $0 == " " }))
                let trailSpaces = String(nonCjkBuffer.reversed().prefix(while: { $0 == " " }).reversed())
                let core = nonCjkBuffer.trimmingCharacters(in: .whitespaces)
                if !core.isEmpty {
                    let latex = convertMathExpressionToLatex(core)
                    let inline = "$\(latex)$"
                    formulas.append(inline)
                    result += "\(leadSpaces)\(inline)\(trailSpaces)"
                } else {
                    result += nonCjkBuffer
                }
            } else {
                result += nonCjkBuffer
            }
            nonCjkBuffer = ""
        }

        for ch in trimmed {
            let isCjk = ch.unicodeScalars.first.map { FtsSearchEngine.isCjkScalar($0) } ?? false
            if isCjk || cjkPunct.contains(ch) {
                flushBuffer()
                result.append(ch)
            } else {
                nonCjkBuffer.append(ch)
            }
        }
        flushBuffer()
        return (result, formulas)
    }

    private static func normalizeCellMath(_ cellText: String) -> (text: String, formulas: [String]) {
        let trimmed = cellText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, containsMathIndicators(trimmed) else {
            return (trimmed, [])
        }
        let cjkCount = trimmed.unicodeScalars.filter { FtsSearchEngine.isCjkScalar($0) }.count
        if cjkCount == 0 {
            let latex = convertMathExpressionToLatex(trimmed)
            let inline = "$\(latex)$"
            return (inline, [inline])
        }
        let res = normalizeLineWithMath(trimmed)
        return (text: res.line, formulas: res.formulas)
    }

    // MARK: - Token Joiner

    private static func joinTokensNaturally(_ tokens: [String]) -> String {
        var acc = ""
        for raw in tokens {
            let piece = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if acc.isEmpty {
                acc = piece
                continue
            }
            if let l = acc.last, let r = piece.first {
                let lCjk = l.unicodeScalars.first.map { FtsSearchEngine.isCjkScalar($0) } ?? false
                let rCjk = r.unicodeScalars.first.map { FtsSearchEngine.isCjkScalar($0) } ?? false
                if lCjk || rCjk || ".,!?;:)]}%'".contains(r) {
                    acc += piece
                } else {
                    acc += " \(piece)"
                }
            } else {
                acc += piece
            }
        }
        return acc
    }
}
