import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - Normalized Multi-Zone Models (Contract 3)

public struct NormalizedRect: Sendable, Equatable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let defaultMain = NormalizedRect(x: 0.05, y: 0.09, width: 0.90, height: 0.81)
    public static let defaultHeader = NormalizedRect(x: 0.05, y: 0.02, width: 0.90, height: 0.07)
    public static let defaultFooter = NormalizedRect(x: 0.05, y: 0.90, width: 0.90, height: 0.08)

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    public func clamped() -> NormalizedRect {
        let safeX = x.isFinite ? min(0.99, max(0.0, x)) : 0.0
        let safeY = y.isFinite ? min(0.99, max(0.0, y)) : 0.0
        let maxW = max(0.01, 1.0 - safeX)
        let maxH = max(0.01, 1.0 - safeY)
        let safeW = width.isFinite ? min(maxW, max(0.01, width)) : maxW
        let safeH = height.isFinite ? min(maxH, max(0.01, height)) : maxH
        return NormalizedRect(x: safeX, y: safeY, width: safeW, height: safeH)
    }

    /// Mirrors `x` across the vertical gutter (`x' = 1 - x - width`), preserving `y`, `width`, `height`.
    public func mirroredHorizontally() -> NormalizedRect {
        let c = clamped()
        let mx = min(1.0 - c.width, max(0.0, 1.0 - c.x - c.width))
        return NormalizedRect(x: mx, y: c.y, width: c.width, height: c.height)
    }

    /// Formats as RFC-3986 unreserved `x_y_w_h` (`en_US_POSIX` dot separator).
    public func toQueryToken() -> String {
        let c = clamped()
        return String(
            format: "%.4f_%.4f_%.4f_%.4f",
            locale: Locale(identifier: "en_US_POSIX"),
            c.x,
            c.y,
            c.width,
            c.height
        )
    }
}

public struct PdfZonesConfig: Sendable, Equatable, Codable {
    public var main: NormalizedRect?
    public var header: NormalizedRect?
    public var footer: NormalizedRect?
    public var mirrorEven: Bool
    public var pageRangeSpec: String

    public init(
        main: NormalizedRect? = .defaultMain,
        header: NormalizedRect? = nil,
        footer: NormalizedRect? = nil,
        mirrorEven: Bool = false,
        pageRangeSpec: String = ""
    ) {
        self.main = main
        self.header = header
        self.footer = footer
        self.mirrorEven = mirrorEven
        self.pageRangeSpec = pageRangeSpec
    }
}

public struct ZoneTextPair: Sendable, Equatable, Codable {
    public var text: String
    public var markdown: String

    public init(text: String = "", markdown: String = "") {
        self.text = text
        self.markdown = markdown
    }
}

public struct MultiZoneRecognizeResult: Sendable, Equatable, Codable {
    public let ok: Bool
    public let main: ZoneTextPair
    public let header: ZoneTextPair
    public let footer: ZoneTextPair
    public let merged: ZoneTextPair
    public let processedPages: Int
    public let error: String
    public let code: String

    public init(
        ok: Bool,
        main: ZoneTextPair = ZoneTextPair(),
        header: ZoneTextPair = ZoneTextPair(),
        footer: ZoneTextPair = ZoneTextPair(),
        merged: ZoneTextPair = ZoneTextPair(),
        processedPages: Int = 0,
        error: String = "",
        code: String = ""
    ) {
        self.ok = ok
        self.main = main
        self.header = header
        self.footer = footer
        self.merged = merged
        self.processedPages = processedPages
        self.error = error
        self.code = code
    }
}

// MARK: - PDFKit Multi-Zone Slicer, OHP-v1 Batch Orchestrator & Cross-Page Stitcher

public enum PdfZoneProcessor {
    public static let maxPagesPerBatch: Int = 10
    public static let maxBatchBytes: Int = 9_961_472 // 9.5 MiB

    public struct BatchSegment: Sendable, Equatable {
        public let firstOrigPage: Int
        public let lastOrigPage: Int
        public let main: ZoneTextPair
        public let headerText: String
        public let footerText: String

        public init(
            firstOrigPage: Int,
            lastOrigPage: Int,
            main: ZoneTextPair,
            headerText: String = "",
            footerText: String = ""
        ) {
            self.firstOrigPage = firstOrigPage
            self.lastOrigPage = lastOrigPage
            self.main = main
            self.headerText = headerText
            self.footerText = footerText
        }
    }

    // MARK: - 1. Page Range Parser & Unreserved Formatter

    /// Parses a 1-based page range spec (e.g. `""`, `"全部"`, `"1-15"`, `"1-5, 8, 12-15"`, `"2-5_8"`)
    /// into a sorted, deduplicated `[Int]` in `1...totalPages`.
    public static func parsePageSelection(_ spec: String, totalPages: Int) throws -> [Int] {
        guard totalPages > 0 else {
            throw VaultError.invalidArgument("PDF 页数无效")
        }
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "全部" || trimmed.lowercased() == "all" || trimmed == "*" {
            return Array(1...totalPages)
        }

        let normalizedSeparators = trimmed
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "、", with: ",")
            .replacingOccurrences(of: "；", with: ",")
            .replacingOccurrences(of: ";", with: ",")
            .replacingOccurrences(of: "_", with: ",")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "~", with: "-")
            .replacingOccurrences(of: "～", with: "-")

        let tokens = normalizedSeparators
            .components(separatedBy: CharacterSet(charactersIn: ", \t\n\r"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty else {
            return Array(1...totalPages)
        }

        var selected = Set<Int>()
        for tok in tokens {
            if tok.contains("-") {
                let parts = tok.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 2,
                      let start = Int(parts[0]),
                      let end = Int(parts[1]),
                      start >= 1,
                      end >= start,
                      end <= totalPages else {
                    throw VaultError.invalidArgument("页码范围无效")
                }
                for p in start...end {
                    selected.insert(p)
                }
            } else {
                guard let page = Int(tok), page >= 1, page <= totalPages else {
                    throw VaultError.invalidArgument("页码范围无效")
                }
                selected.insert(page)
            }
        }

        guard !selected.isEmpty else {
            throw VaultError.invalidArgument("页码范围无效")
        }
        return selected.sorted()
    }

    /// Compresses sorted 1-based page numbers `[2, 3, 4, 8, 11, 12]` into RFC-3986 unreserved `"2-4_8_11-12"`.
    public static func formatPageMap(_ pages: [Int]) -> String {
        let sorted = Array(Set(pages)).sorted()
        guard !sorted.isEmpty else { return "" }
        var groups: [String] = []
        var rangeStart = sorted[0]
        var prev = sorted[0]

        for p in sorted.dropFirst() {
            if p == prev + 1 {
                prev = p
            } else {
                groups.append(rangeStart == prev ? "\(rangeStart)" : "\(rangeStart)-\(prev)")
                rangeStart = p
                prev = p
            }
        }
        groups.append(rangeStart == prev ? "\(rangeStart)" : "\(rangeStart)-\(prev)")
        return groups.joined(separator: "_")
    }

    // MARK: - 2. Upright PDF Geometry & Lossless Vector Sub-PDF Slicing

    /// Returns upright visual point size `(width, height)` honoring `.cropBox` and `page.rotation` (`0/90/180/270`).
    public static func uprightPageSize(for page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox)
        let rot = ((page.rotation % 360) + 360) % 360
        let swap = (rot == 90 || rot == 270)
        let w = max(1.0, swap ? box.height : box.width)
        let h = max(1.0, swap ? box.width : box.height)
        return CGSize(width: w, height: h)
    }

    /// Slices 1-based pages from `document` into a lossless vector sub-PDF without rasterizing native text layers.
    public static func buildSubPdfData(from document: PDFDocument, oneBasedPages: [Int]) -> Data? {
        guard !oneBasedPages.isEmpty else { return nil }
        var outData: Data?
        autoreleasepool {
            let subDoc = PDFDocument()
            var insertIdx = 0
            for oneBased in oneBasedPages {
                let zeroIdx = oneBased - 1
                guard zeroIdx >= 0, zeroIdx < document.pageCount,
                      let pageCopy = document.page(at: zeroIdx)?.copy() as? PDFPage else {
                    continue
                }
                subDoc.insert(pageCopy, at: insertIdx)
                insertIdx += 1
            }
            if subDoc.pageCount > 0 {
                outData = subDoc.dataRepresentation()
            }
        }
        return outData
    }

    // MARK: - 3. End-to-End Multi-Zone PDF Recognition

    public static func recognizePdfFile(
        url: URL,
        zones: PdfZonesConfig,
        ocrConfig: OcrConfig,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> MultiZoneRecognizeResult {
        guard zones.main != nil || zones.header != nil || zones.footer != nil else {
            return MultiZoneRecognizeResult(ok: false, error: "请至少选择一个识别区域", code: "INVALID_ZONES")
        }
        if Task.isCancelled {
            return MultiZoneRecognizeResult(ok: false, error: "已取消", code: "CANCELLED")
        }
        let cleanOcrMode = ocrConfig.mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleanOcrMode != "builtin_cn" && cleanOcrMode != "custom" {
            return MultiZoneRecognizeResult(ok: false, error: "连接失败", code: "RELAY_DISABLED")
        }

        guard let doc = openPdfDocumentSafely(url: url) else {
            return MultiZoneRecognizeResult(ok: false, error: "读取文件失败", code: "INVALID_PDF")
        }
        if doc.isLocked {
            return MultiZoneRecognizeResult(ok: false, error: "文件已加密", code: "ENCRYPTED_PDF")
        }
        let totalDocPages = doc.pageCount
        guard totalDocPages > 0 else {
            return MultiZoneRecognizeResult(ok: false, error: "文件无有效页面", code: "EMPTY_PDF")
        }

        let selectedPages: [Int]
        do {
            selectedPages = try parsePageSelection(zones.pageRangeSpec, totalPages: totalDocPages)
        } catch let vErr as VaultError {
            return MultiZoneRecognizeResult(ok: false, error: vErr.localizedDescription, code: "INVALID_PAGE_RANGE")
        } catch {
            return MultiZoneRecognizeResult(ok: false, error: "页码范围无效", code: "INVALID_PAGE_RANGE")
        }

        let totalSelected = selectedPages.count
        onProgress?(0, totalSelected)

        let cleanMain = zones.main?.clamped()
        let cleanHeader = zones.header?.clamped()
        let cleanFooter = zones.footer?.clamped()

        let caps = await OcrClient.fetchCapabilities(config: ocrConfig)
        let supportsZonesV1 = caps.contains("zones_v1")

        var segments: [BatchSegment] = []
        var completed = 0
        var lastError = ""
        var lastCode = ""

        if supportsZonesV1 {
            // Split selectedPages into contiguous-index or max-10-page chunks, subdividing if sub-PDF > 9.5 MiB
            var idx = 0
            while idx < selectedPages.count {
                if Task.isCancelled {
                    return MultiZoneRecognizeResult(ok: false, processedPages: completed, error: "已取消", code: "CANCELLED")
                }
                let end = min(selectedPages.count, idx + maxPagesPerBatch)
                let candidatePages = Array(selectedPages[idx..<end])
                let subBatches = prepareUploadBatches(doc: doc, pages: candidatePages)

                for unit in subBatches {
                    if Task.isCancelled {
                        return MultiZoneRecognizeResult(ok: false, processedPages: completed, error: "已取消", code: "CANCELLED")
                    }
                    let pageMap = formatPageMap(unit.pages)
                    let batchRes = await OcrClient.recognizeZonesBatch(
                        payloadBytes: unit.data,
                        mime: unit.mime,
                        config: ocrConfig,
                        pagesSpec: nil,
                        pageMapSpec: pageMap,
                        main: cleanMain,
                        header: cleanHeader,
                        footer: cleanFooter,
                        mirrorEven: zones.mirrorEven,
                        includeMarkdown: cleanMain != nil,
                        timeout: 110.0
                    )
                    if !batchRes.ok {
                        lastError = batchRes.error
                        lastCode = batchRes.code
                        if batchRes.code == "AUTH_FAILED" || batchRes.code == "NOT_CONFIGURED" || batchRes.code == "INVALID_ENDPOINT" || batchRes.code == "RELAY_DISABLED" {
                            return MultiZoneRecognizeResult(
                                ok: false,
                                processedPages: completed,
                                error: batchRes.error,
                                code: batchRes.code
                            )
                        }
                    } else if !batchRes.pages.isEmpty {
                        for pItem in batchRes.pages {
                            segments.append(
                                BatchSegment(
                                    firstOrigPage: pItem.page,
                                    lastOrigPage: pItem.page,
                                    main: pItem.main,
                                    headerText: pItem.headerText,
                                    footerText: pItem.footerText
                                )
                            )
                        }
                    } else if let firstP = unit.pages.first, let lastP = unit.pages.last {
                        segments.append(
                            BatchSegment(
                                firstOrigPage: firstP,
                                lastOrigPage: lastP,
                                main: batchRes.main,
                                headerText: batchRes.headerText,
                                footerText: batchRes.footerText
                            )
                        )
                    }
                    completed += unit.pages.count
                    onProgress?(min(completed, totalSelected), totalSelected)
                }
                idx = end
            }
        } else {
            // Legacy custom v0.5.0 server fallback: local upright PDFPage render + zone crop JPEGs (inflight = 1)
            for origPage in selectedPages {
                if Task.isCancelled {
                    return MultiZoneRecognizeResult(ok: false, processedPages: completed, error: "已取消", code: "CANCELLED")
                }
                // Render upright `CGImage` and encode JPEG zone crops inside an `autoreleasepool` so
                // full-page CoreGraphics bitmaps are immediately reclaimed before awaiting network OCR!
                let pageCrops: (mCrop: Data?, hCrop: Data?, fCrop: Data?)? = autoreleasepool {
                    guard let pdfPage = doc.page(at: origPage - 1),
                          let pageCG = renderUprightPageCGImage(pdfPage, maxEdge: 2200) else {
                        return nil
                    }
                    let pageSize = uprightPageSize(for: pdfPage)
                    let isLandscapeFoldout = pageSize.width > pageSize.height * 1.05
                    let shouldMirror = zones.mirrorEven && (origPage % 2 == 0) && !isLandscapeFoldout

                    func effectiveRect(_ r: NormalizedRect?) -> NormalizedRect? {
                        guard let r else { return nil }
                        return shouldMirror ? r.mirroredHorizontally() : r
                    }

                    let mCrop = effectiveRect(cleanMain).flatMap { cropPageCGImageToJpeg(pageCG, rect: $0) }
                    let hCrop = effectiveRect(cleanHeader).flatMap { cropPageCGImageToJpeg(pageCG, rect: $0) }
                    let fCrop = effectiveRect(cleanFooter).flatMap { cropPageCGImageToJpeg(pageCG, rect: $0) }
                    return (mCrop, hCrop, fCrop)
                }

                guard let crops = pageCrops else {
                    completed += 1
                    onProgress?(completed, totalSelected)
                    continue
                }

                var pageMain = ZoneTextPair()
                var pageHdr = ""
                var pageFtr = ""

                if let cropData = crops.mCrop {
                    let mdRes = await OcrClient.recognize(
                        imageBytes: cropData,
                        mime: "image/jpeg",
                        config: ocrConfig,
                        format: "markdown",
                        timeout: 90.0
                    )
                    if mdRes.ok {
                        let mdClean = mdRes.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let plainClean = NoteCodec.stripHtml(NoteCodec.markdownToHtml(mdClean))
                        pageMain = ZoneTextPair(
                            text: plainClean.isEmpty ? mdClean : plainClean,
                            markdown: mdClean
                        )
                    } else {
                        lastError = mdRes.error
                        lastCode = mdRes.code
                    }
                }

                if let cropData = crops.hCrop {
                    let hRes = await OcrClient.recognize(
                        imageBytes: cropData,
                        mime: "image/jpeg",
                        config: ocrConfig,
                        format: "text",
                        timeout: 60.0
                    )
                    if hRes.ok {
                        let clean = collapseInlineLines(hRes.text)
                        if !clean.isEmpty {
                            pageHdr = "[P\(origPage)] \(clean)"
                        }
                    }
                }

                if let cropData = crops.fCrop {
                    let fRes = await OcrClient.recognize(
                        imageBytes: cropData,
                        mime: "image/jpeg",
                        config: ocrConfig,
                        format: "text",
                        timeout: 60.0
                    )
                    if fRes.ok {
                        let clean = collapseInlineLines(fRes.text)
                        if !clean.isEmpty && !isBarePageNumber(clean) {
                            pageFtr = "[P\(origPage)] \(clean)"
                        }
                    }
                }

                segments.append(
                    BatchSegment(
                        firstOrigPage: origPage,
                        lastOrigPage: origPage,
                        main: pageMain,
                        headerText: pageHdr,
                        footerText: pageFtr
                    )
                )
                completed += 1
                onProgress?(completed, totalSelected)
            }
        }

        guard !segments.isEmpty else {
            return MultiZoneRecognizeResult(
                ok: false,
                processedPages: completed,
                error: lastError.isEmpty ? "未识别到文字" : lastError,
                code: lastCode.isEmpty ? "EMPTY_RESULT" : lastCode
            )
        }

        let aggregated = mergeBatchSegments(segments, processedPages: completed)
        let hasAnyText = !aggregated.merged.text.isEmpty
            || !aggregated.main.text.isEmpty
            || !aggregated.header.text.isEmpty
            || !aggregated.footer.text.isEmpty
        if !hasAnyText && !lastError.isEmpty {
            return MultiZoneRecognizeResult(
                ok: false,
                processedPages: completed,
                error: lastError,
                code: lastCode.isEmpty ? "OCR_FAILED" : lastCode
            )
        }
        return aggregated
    }

    // MARK: - 4. Cross-Batch Stitching, Header Deduplication & Bare Page-Number Filtering

    /// Aggregates ordered `BatchSegment` results into a unified `MultiZoneRecognizeResult`:
    /// - Continuously stitches `main.text` & `main.markdown` ONLY across consecutive original pages (`next.first == prev.last + 1`).
    /// - Deduplicates identical consecutive headers into `[P1-20] ...` (and `> ...（P1-20）` in `merged`).
    /// - Filters bare page numbers in `footer` while retaining `[P3] ...` footnotes.
    public static func mergeBatchSegments(_ segments: [BatchSegment], processedPages: Int) -> MultiZoneRecognizeResult {
        var stitchedMainText = ""
        var stitchedMainMd = ""
        var prevMainTextPage: Int?
        var prevMainMdPage: Int?

        var headerItems: [(start: Int, end: Int, content: String)] = []
        var footerLines: [String] = []

        for seg in segments {
            let segText = seg.main.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !segText.isEmpty {
                let isConsecutiveText = (prevMainTextPage != nil) && (seg.firstOrigPage == prevMainTextPage! + 1)
                stitchedMainText = stitchTwoBlocks(prev: stitchedMainText, next: segText, consecutive: isConsecutiveText)
                prevMainTextPage = seg.lastOrigPage
            }

            let segMdRaw = seg.main.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            let segMd = segMdRaw.isEmpty ? segText : segMdRaw
            if !segMd.isEmpty {
                let isConsecutiveMd = (prevMainMdPage != nil) && (seg.firstOrigPage == prevMainMdPage! + 1)
                stitchedMainMd = stitchTwoBlocks(prev: stitchedMainMd, next: segMd, consecutive: isConsecutiveMd)
                prevMainMdPage = seg.lastOrigPage
            }

            for parsedHdr in parseTaggedHeaderLines(seg.headerText, fallbackPage: seg.firstOrigPage) {
                if let lastIdx = headerItems.indices.last,
                   normalizeHeaderCompareKey(headerItems[lastIdx].content) == normalizeHeaderCompareKey(parsedHdr.content),
                   parsedHdr.start == headerItems[lastIdx].end + 1 {
                    headerItems[lastIdx].end = max(headerItems[lastIdx].end, parsedHdr.end)
                } else {
                    headerItems.append(parsedHdr)
                }
            }

            for fLine in parseFilteredFooterLines(seg.footerText, fallbackPage: seg.firstOrigPage) {
                if footerLines.last != fLine {
                    footerLines.append(fLine)
                }
            }
        }

        let finalHeaderLines: [String] = headerItems.map { item in
            let tag = item.start == item.end ? "[P\(item.start)]" : "[P\(item.start)-\(item.end)]"
            return "\(tag) \(item.content)"
        }
        let headerJoined = finalHeaderLines.joined(separator: "\n")
        let footerJoined = footerLines.joined(separator: "\n")

        let mainPair = ZoneTextPair(
            text: stitchedMainText,
            markdown: stitchedMainMd.isEmpty ? stitchedMainText : stitchedMainMd
        )
        let headerPair = ZoneTextPair(text: headerJoined, markdown: headerJoined)
        let footerPair = ZoneTextPair(text: footerJoined, markdown: footerJoined)

        let mergedPair: ZoneTextPair
        if headerItems.isEmpty && footerLines.isEmpty {
            mergedPair = mainPair
        } else {
            let headerQuotes: String = headerItems.map { item in
                let pRange = item.start == item.end ? "P\(item.start)" : "P\(item.start)-\(item.end)"
                return "> \(item.content)（\(pRange)）"
            }.joined(separator: "\n")

            func assembleMerged(body: String) -> String {
                var blocks: [String] = []
                if !headerQuotes.isEmpty {
                    blocks.append(headerQuotes)
                }
                if !body.isEmpty {
                    blocks.append(body)
                }
                if !footerJoined.isEmpty {
                    blocks.append("---\n\n\(footerJoined)")
                }
                return blocks.joined(separator: "\n\n")
            }

            mergedPair = ZoneTextPair(
                text: assembleMerged(body: mainPair.text),
                markdown: assembleMerged(body: mainPair.markdown)
            )
        }

        return MultiZoneRecognizeResult(
            ok: true,
            main: mainPair,
            header: headerPair,
            footer: footerPair,
            merged: mergedPair,
            processedPages: processedPages
        )
    }

    internal static func stitchTwoBlocks(prev: String, next: String, consecutive: Bool) -> String {
        let a = prev.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = next.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        guard consecutive else {
            return "\(a)\n\n\(b)"
        }

        let aLines = a.components(separatedBy: "\n")
        let bLines = b.components(separatedBy: "\n")
        guard let lastLineRaw = aLines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              let firstLineRaw = bLines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return "\(a)\n\n\(b)"
        }

        let lastLine = lastLineRaw.trimmingCharacters(in: .whitespaces)
        let firstLineTrimmed = firstLineRaw.trimmingCharacters(in: .whitespaces)

        // Never stitch headings, markdown tables, blockquotes, lists, or fullwidth-indented new paragraphs
        if lastLine.hasPrefix("#") || lastLine.hasPrefix("|") || lastLine.hasSuffix("|") {
            return "\(a)\n\n\(b)"
        }
        if firstLineRaw.hasPrefix("　　")
            || firstLineTrimmed.hasPrefix("#")
            || firstLineTrimmed.hasPrefix("- ")
            || firstLineTrimmed.hasPrefix("* ")
            || firstLineTrimmed.hasPrefix(">")
            || firstLineTrimmed.hasPrefix("|")
            || firstLineTrimmed.range(of: #"^\d+[.、)]\s*"#, options: .regularExpression) != nil {
            return "\(a)\n\n\(b)"
        }

        // Terminal punctuation check
        let terminalChars = Set("。！？；：.!?;:”’）)】』]|\"")
        if let lastChar = lastLine.last, terminalChars.contains(lastChar) {
            return "\(a)\n\n\(b)"
        }

        // Visual width heuristic against median line width when multiple lines are present
        let nonEmptyWidths = aLines
            .map { visualLineWidth($0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 > 0 }
            .sorted()
        if nonEmptyWidths.count >= 3 {
            let medianW = nonEmptyWidths[nonEmptyWidths.count / 2]
            if medianW >= 12.0 && visualLineWidth(lastLine) < 0.72 * medianW {
                return "\(a)\n\n\(b)"
            }
        }

        // English hyphenated line wrap (`[A-Za-z]-` + `[A-Za-z]`)
        if a.count >= 2,
           a.hasSuffix("-"),
           let beforeDash = a.dropLast().last,
           beforeDash.isASCII && beforeDash.isLetter,
           let nextFirst = firstLineTrimmed.first,
           nextFirst.isASCII && nextFirst.isLetter {
            let prefix = String(a.dropLast())
            let restB = ([firstLineTrimmed] + bLines.dropFirst()).joined(separator: "\n")
            return prefix + restB
        }

        let lastCh = lastLine.last!
        let nextCh = firstLineTrimmed.first!
        let joinSep = (isCjkOrFullwidth(lastCh) || isCjkOrFullwidth(nextCh)) ? "" : " "
        let restB = ([firstLineTrimmed] + bLines.dropFirst()).joined(separator: "\n")
        return a + joinSep + restB
    }

    public static func isBarePageNumber(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return true }
        let patterns = [
            #"^[-—–~\s]*\d{1,5}[-—–~\s]*$"#,
            #"^\d{1,5}\s*[/／|]\s*\d{1,5}$"#,
            #"^(?:page|p\.?|pp\.?)\s*\d{1,5}$"#,
            #"^第\s*\d{1,5}\s*页(?:\s*[/／共]\s*\d{1,5}\s*页?)?$"#,
            #"^[ivxlcdm]{1,8}$"#,
        ]
        for pat in patterns {
            if s.range(of: pat, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        }
        return false
    }

    // MARK: - Private Batch Slicing, Rendering & Parsing Helpers

    private static func openPdfDocumentSafely(url: URL) -> PDFDocument? {
        if let doc = PDFDocument(url: url) {
            return doc
        }
        // Only fall back to reading raw bytes into RAM if file size is known and <= 15 MiB (prevents Jetsam OOM on 200 MB corrupt files)
        let maxFallbackBytes = 15 * 1024 * 1024
        if let vals = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = vals.fileSize,
           fileSize > 0 && fileSize <= maxFallbackBytes,
           let raw = try? Data(contentsOf: url) {
            return PDFDocument(data: raw)
        }
        return nil
    }

    private struct PreparedUploadUnit {
        let pages: [Int]
        let data: Data
        let mime: String
    }

    private static func prepareUploadBatches(doc: PDFDocument, pages: [Int]) -> [PreparedUploadUnit] {
        guard !pages.isEmpty else { return [] }
        if let subData = buildSubPdfData(from: doc, oneBasedPages: pages),
           subData.count <= maxBatchBytes {
            return [PreparedUploadUnit(pages: pages, data: subData, mime: "application/pdf")]
        }
        if pages.count > 1 {
            let mid = pages.count / 2
            let left = prepareUploadBatches(doc: doc, pages: Array(pages[..<mid]))
            let right = prepareUploadBatches(doc: doc, pages: Array(pages[mid...]))
            return left + right
        }
        // Single page > 9.5 MiB: rasterize upright page to sRGB JPEG <= 2400px so it stays well under 15 MiB
        let singlePage = pages[0]
        if let pdfPage = doc.page(at: singlePage - 1),
           let cg = renderUprightPageCGImage(pdfPage, maxEdge: 2400),
           let jpg = encodeCGImageJpeg(cg, quality: 0.88) {
            return [PreparedUploadUnit(pages: [singlePage], data: jpg, mime: "image/jpeg")]
        }
        if let subData = buildSubPdfData(from: doc, oneBasedPages: [singlePage]) {
            return [PreparedUploadUnit(pages: [singlePage], data: subData, mime: "application/pdf")]
        }
        return []
    }

    internal static func renderUprightPageCGImage(_ page: PDFPage, maxEdge: CGFloat) -> CGImage? {
        guard let cgPage = page.pageRef,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let pts = uprightPageSize(for: page)
        let scale = maxEdge / max(1.0, max(pts.width, pts.height))
        let pxW = max(1, Int((pts.width * scale).rounded()))
        let pxH = max(1, Int((pts.height * scale).rounded()))

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.interpolationQuality = .high
        ctx.saveGState()
        ctx.scaleBy(x: CGFloat(pxW) / pts.width, y: CGFloat(pxH) / pts.height)
        ctx.concatenate(page.transform(for: .cropBox))
        ctx.drawPDFPage(cgPage)
        ctx.restoreGState()
        return ctx.makeImage()
    }

    private static func cropPageCGImageToJpeg(_ pageCG: CGImage, rect: NormalizedRect) -> Data? {
        let c = rect.clamped()
        let W = Double(pageCG.width)
        let H = Double(pageCG.height)
        let cropRect = CGRect(
            x: max(0.0, (c.x * W).rounded(.down)),
            y: max(0.0, (c.y * H).rounded(.down)),
            width: max(1.0, (c.width * W).rounded()),
            height: max(1.0, (c.height * H).rounded())
        ).intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard cropRect.width >= 2, cropRect.height >= 2,
              let cropped = pageCG.cropping(to: cropRect) else {
            return nil
        }
        return encodeCGImageJpeg(cropped, quality: 0.88)
    }

    private static func encodeCGImageJpeg(_ image: CGImage, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static let headerTagRegex = try! NSRegularExpression(pattern: #"^\[P(\d+)(?:-(\d+))?\]\s*(.+)$"#)
    private static let headerQuoteRegex = try! NSRegularExpression(pattern: #"^>\s*(.+?)[（(]P(\d+)(?:-(\d+))?[）)]$"#)

    private static func parseTaggedHeaderLines(_ raw: String, fallbackPage: Int) -> [(start: Int, end: Int, content: String)] {
        var result: [(start: Int, end: Int, content: String)] = []
        for rawLn in raw.components(separatedBy: "\n") {
            let ln = rawLn.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ln.isEmpty else { continue }
            let nsRange = NSRange(ln.startIndex..<ln.endIndex, in: ln)
            if let m = headerTagRegex.firstMatch(in: ln, range: nsRange),
               let r1 = Range(m.range(at: 1), in: ln),
               let r3 = Range(m.range(at: 3), in: ln),
               let s = Int(ln[r1]) {
                let e: Int
                if m.range(at: 2).location != NSNotFound, let r2 = Range(m.range(at: 2), in: ln), let parsedE = Int(ln[r2]) {
                    e = max(s, parsedE)
                } else {
                    e = s
                }
                let body = stripHeaderEdgePageNumber(String(ln[r3]), startPage: s, endPage: e)
                if !body.isEmpty && !isBarePageNumber(body) {
                    result.append((s, e, body))
                }
            } else if let m = headerQuoteRegex.firstMatch(in: ln, range: nsRange),
                      let r1 = Range(m.range(at: 1), in: ln),
                      let r2 = Range(m.range(at: 2), in: ln),
                      let s = Int(ln[r2]) {
                let e: Int
                if m.range(at: 3).location != NSNotFound, let r3 = Range(m.range(at: 3), in: ln), let parsedE = Int(ln[r3]) {
                    e = max(s, parsedE)
                } else {
                    e = s
                }
                let body = stripHeaderEdgePageNumber(String(ln[r1]), startPage: s, endPage: e)
                if !body.isEmpty && !isBarePageNumber(body) {
                    result.append((s, e, body))
                }
            } else if !isBarePageNumber(ln) {
                let body = stripHeaderEdgePageNumber(ln, startPage: fallbackPage, endPage: fallbackPage)
                if !body.isEmpty && !isBarePageNumber(body) {
                    result.append((fallbackPage, fallbackPage, body))
                }
            }
        }
        return result
    }

    private static func parseFilteredFooterLines(_ raw: String, fallbackPage: Int) -> [String] {
        var out: [String] = []
        for rawLn in raw.components(separatedBy: "\n") {
            let ln = rawLn.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ln.isEmpty else { continue }
            let nsRange = NSRange(ln.startIndex..<ln.endIndex, in: ln)
            if let m = headerTagRegex.firstMatch(in: ln, range: nsRange),
               let r1 = Range(m.range(at: 1), in: ln),
               let r3 = Range(m.range(at: 3), in: ln) {
                let body = String(ln[r3]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty && !isBarePageNumber(body) {
                    out.append("[P\(ln[r1])] \(body)")
                }
            } else if !isBarePageNumber(ln) {
                out.append("[P\(fallbackPage)] \(ln)")
            }
        }
        return out
    }

    private static let chapterSuffixRegex = try! NSRegularExpression(
        pattern: #"(?:chapter|chap\.?|section|sec\.?|part|unit|vol\.?|lesson|第)\s*$"#,
        options: [.caseInsensitive]
    )
    private static let leadPageNumRegex = try! NSRegularExpression(pattern: #"^(\d{1,4})\s+(.+)$"#)
    private static let trailPageNumRegex = try! NSRegularExpression(pattern: #"^(.+?)\s+(\d{1,4})$"#)

    private static func stripHeaderEdgePageNumber(_ raw: String, startPage: Int, endPage: Int) -> String {
        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var disp = collapseInlineLines(trimmedRaw)
        guard !disp.isEmpty else { return "" }

        let sStr = "\(startPage)"
        let eStr = "\(endPage)"

        let leadNs = NSRange(disp.startIndex..<disp.endIndex, in: disp)
        if let m = leadPageNumRegex.firstMatch(in: disp, range: leadNs),
           let r1 = Range(m.range(at: 1), in: disp),
           let r2 = Range(m.range(at: 2), in: disp) {
            let numStr = String(disp[r1])
            let hasWideGap = trimmedRaw.range(of: #"^\d{1,4}\s{2,}"#, options: .regularExpression) != nil
            if numStr == sStr || numStr == eStr || hasWideGap {
                let cand = String(disp[r2]).trimmingCharacters(in: .whitespaces)
                if !cand.isEmpty && !isBarePageNumber(cand) {
                    disp = cand
                }
            }
        }

        let trailNs = NSRange(disp.startIndex..<disp.endIndex, in: disp)
        if let m = trailPageNumRegex.firstMatch(in: disp, range: trailNs),
           let r1 = Range(m.range(at: 1), in: disp),
           let r2 = Range(m.range(at: 2), in: disp) {
            let prefix = String(disp[r1]).trimmingCharacters(in: .whitespaces)
            let numStr = String(disp[r2])
            let pfxRange = NSRange(prefix.startIndex..<prefix.endIndex, in: prefix)
            let isChapterWord = chapterSuffixRegex.firstMatch(in: prefix, range: pfxRange) != nil
            let hasWideGap = trimmedRaw.range(of: #"\s{2,}\d{1,4}$"#, options: .regularExpression) != nil
            if !isChapterWord && (numStr == sStr || numStr == eStr || hasWideGap) {
                if !prefix.isEmpty && !isBarePageNumber(prefix) {
                    disp = prefix
                }
            }
        }
        return disp
    }

    private static func normalizeHeaderCompareKey(_ s: String) -> String {
        collapseInlineLines(s).lowercased()
    }

    private static func collapseInlineLines(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func visualLineWidth(_ s: String) -> Double {
        var w = 0.0
        for ch in s {
            w += isCjkOrFullwidth(ch) ? 2.0 : 1.0
        }
        return w
    }

    private static func isCjkOrFullwidth(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x2E80...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE30...0xFE4F).contains(v)
            || (0xFF00...0xFFEF).contains(v)
            || (0x20000...0x2FA1F).contains(v)
    }
}
