import CoreGraphics
import Foundation
import ImageIO
import PDFKit

// MARK: - Local On-Device Multi-Zone OCR Helpers (`v4.4.0`)

extension OcrClient {
    public struct PageZoneItem: Sendable, Equatable {
        public let page: Int
        public let main: ZoneTextPair
        public let headerText: String
        public let footerText: String

        public init(page: Int, main: ZoneTextPair = ZoneTextPair(), headerText: String = "", footerText: String = "") {
            self.page = page
            self.main = main
            self.headerText = headerText
            self.footerText = footerText
        }
    }

    public struct RawZoneBatchResponse: Sendable, Equatable {
        public let ok: Bool
        public let hasServerZones: Bool
        public let main: ZoneTextPair
        public let headerText: String
        public let footerText: String
        public let merged: ZoneTextPair
        public let pages: [PageZoneItem]
        public let error: String
        public let code: String

        public init(
            ok: Bool,
            hasServerZones: Bool = false,
            main: ZoneTextPair = ZoneTextPair(),
            headerText: String = "",
            footerText: String = "",
            merged: ZoneTextPair = ZoneTextPair(),
            pages: [PageZoneItem] = [],
            error: String = "",
            code: String = ""
        ) {
            self.ok = ok
            self.hasServerZones = hasServerZones
            self.main = main
            self.headerText = headerText
            self.footerText = footerText
            self.merged = merged
            self.pages = pages
            self.error = error
            self.code = code
        }
    }

    /// Advertises built-in local multi-zone, multi-page, and Markdown layout OCR support.
    public static func fetchCapabilities(config: OcrConfig = OcrConfig(), timeout: TimeInterval = 8.0) async -> Set<String> {
        ["zones_v1", "pages_v1", "dual_markdown"]
    }

    internal static func parseZonesResponseJSON(_ rawText: String) -> RawZoneBatchResponse {
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let jv = try? JSONValue.parseJSONString(rawText),
              let obj = jv.objectValue else {
            let plain = clean(rawText)
            let pair = ZoneTextPair(text: plain, markdown: plain)
            return RawZoneBatchResponse(ok: true, hasServerZones: false, main: pair, merged: pair)
        }

        let topText = clean(obj["text"]?.stringValue ?? "")
        let topMd = clean(obj["markdown"]?.stringValue ?? topText)

        guard let zonesObj = obj["zones"]?.objectValue else {
            let pair = ZoneTextPair(text: topText, markdown: topMd.isEmpty ? topText : topMd)
            return RawZoneBatchResponse(ok: true, hasServerZones: false, main: pair, merged: pair)
        }

        let mainObj = zonesObj["main"]?.objectValue
        let hdrObj = zonesObj["header"]?.objectValue
        let ftrObj = zonesObj["footer"]?.objectValue

        let mText = clean(mainObj?["text"]?.stringValue ?? topText)
        let mMdRaw = clean(mainObj?["markdown"]?.stringValue ?? topMd)
        let mainPair = ZoneTextPair(text: mText, markdown: mMdRaw.isEmpty ? mText : mMdRaw)

        let hdrText = clean(hdrObj?["text"]?.stringValue ?? "")
        let ftrText = clean(ftrObj?["text"]?.stringValue ?? "")

        let mergedObj = zonesObj["merged"]?.objectValue
        let mgText = clean(mergedObj?["text"]?.stringValue ?? mText)
        let mgMdRaw = clean(mergedObj?["markdown"]?.stringValue ?? mMdRaw)
        let mergedPair = ZoneTextPair(text: mgText, markdown: mgMdRaw.isEmpty ? mgText : mgMdRaw)

        var orderedPages: [Int] = []
        var seenPages = Set<Int>()
        var mainByPage: [Int: ZoneTextPair] = [:]
        var hdrByPage: [Int: String] = [:]
        var ftrByPage: [Int: String] = [:]

        func registerPage(_ p: Int) {
            if p >= 1 && seenPages.insert(p).inserted { orderedPages.append(p) }
        }
        if let arr = mainObj?["pages"]?.arrayValue {
            for item in arr {
                guard let p = item["page"]?.intValue else { continue }
                registerPage(p)
                let pt = clean(item["text"]?.stringValue ?? "")
                let pm = clean(item["markdown"]?.stringValue ?? pt)
                mainByPage[p] = ZoneTextPair(text: pt, markdown: pm.isEmpty ? pt : pm)
            }
        }
        if let arr = hdrObj?["pages"]?.arrayValue {
            for item in arr {
                guard let p = item["page"]?.intValue else { continue }
                registerPage(p)
                hdrByPage[p] = clean(item["text"]?.stringValue ?? "")
            }
        }
        if let arr = ftrObj?["pages"]?.arrayValue {
            for item in arr {
                guard let p = item["page"]?.intValue else { continue }
                registerPage(p)
                ftrByPage[p] = clean(item["text"]?.stringValue ?? "")
            }
        }
        orderedPages.sort()
        let pageItems = orderedPages.map { p in
            PageZoneItem(
                page: p,
                main: mainByPage[p] ?? ZoneTextPair(),
                headerText: hdrByPage[p] ?? "",
                footerText: ftrByPage[p] ?? ""
            )
        }

        return RawZoneBatchResponse(
            ok: true,
            hasServerZones: true,
            main: mainPair,
            headerText: hdrText,
            footerText: ftrText,
            merged: mergedPair,
            pages: pageItems
        )
    }

    /// Executes multi-zone recognition 100% locally via `CoreGraphics` (`CGPDFDocument`) page rendering,
    /// zone cropping, and `OfflineAiEngine.shared.recognizeImageData(...)`.
    public static func recognizeZonesBatch(
        payloadBytes: Data,
        mime: String = "application/pdf",
        config: OcrConfig = OcrConfig(),
        pagesSpec: String? = nil,
        pageMapSpec: String? = nil,
        main: NormalizedRect?,
        header: NormalizedRect?,
        footer: NormalizedRect?,
        mirrorEven: Bool = false,
        includeMarkdown: Bool = true,
        timeout: TimeInterval = 110.0
    ) async -> RawZoneBatchResponse {
        guard !payloadBytes.isEmpty else {
            return RawZoneBatchResponse(ok: false, error: "图片数据无效", code: "INVALID_IMAGE")
        }
        guard payloadBytes.count <= maxUploadBytes else {
            return RawZoneBatchResponse(ok: false, error: "文件体积过大", code: "PAYLOAD_TOO_LARGE")
        }

        let cleanMime = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ImageTranscoder.isPdfBytes(payloadBytes, mimeHint: cleanMime) {
            guard let provider = CGDataProvider(data: payloadBytes as CFData),
                  let cgDoc = CGPDFDocument(provider) else {
                return RawZoneBatchResponse(ok: false, error: "读取文件失败", code: "INVALID_PDF")
            }
            let effMain = (main == nil && header == nil && footer == nil)
                ? NormalizedRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
                : main
            let zonesCfg = PdfZonesConfig(
                main: effMain,
                header: header,
                footer: footer,
                mirrorEven: mirrorEven,
                pageRangeSpec: pagesSpec ?? ""
            )
            let pdfDoc = PDFDocument(data: payloadBytes)
            let localOut = await PdfZoneProcessor.recognizeCGPDFDocumentLocally(
                cgDoc: cgDoc,
                pdfDoc: pdfDoc,
                zones: zonesCfg,
                includeMarkdown: includeMarkdown
            )
            guard localOut.result.ok else {
                return RawZoneBatchResponse(
                    ok: false,
                    error: localOut.result.error,
                    code: localOut.result.code
                )
            }
            return RawZoneBatchResponse(
                ok: true,
                hasServerZones: true,
                main: localOut.result.main,
                headerText: localOut.result.header.text,
                footerText: localOut.result.footer.text,
                merged: localOut.result.merged,
                pages: localOut.pages
            )
        }

        // Single raster image with optional lossless zone crops
        if main != nil || header != nil || footer != nil {
            guard let pre = try? OcrPreprocessEngine.decodeAndNormalizeImage(payloadBytes) else {
                return RawZoneBatchResponse(ok: false, error: "图片数据无效", code: "INVALID_IMAGE")
            }
            let cgImg = pre.cgImage
            let mCropCG = main.flatMap { PdfZoneProcessor.cropPageCGImage(cgImg, rect: $0) }
            let hCropCG = header.flatMap { PdfZoneProcessor.cropPageCGImage(cgImg, rect: $0) }
            let fCropCG = footer.flatMap { PdfZoneProcessor.cropPageCGImage(cgImg, rect: $0) }

            var mainPair = ZoneTextPair()
            var hdrText = ""
            var ftrText = ""

            if let cropCG = mCropCG {
                if let res = try? await Task.detached(priority: .userInitiated, operation: {
                    try OfflineAiEngine.shared.recognizeCGImageDirect(
                        cropCG,
                        format: includeMarkdown ? "markdown" : "text"
                    )
                }).value, res.ok {
                    let mdClean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let plainClean = includeMarkdown ? NoteCodec.stripHtml(NoteCodec.markdownToHtml(mdClean)) : mdClean
                    mainPair = ZoneTextPair(text: plainClean.isEmpty ? mdClean : plainClean, markdown: mdClean)
                }
            }
            if let cropCG = hCropCG {
                if let res = try? await Task.detached(priority: .userInitiated, operation: {
                    try OfflineAiEngine.shared.recognizeCGImageDirect(cropCG, format: "text")
                }).value, res.ok {
                    hdrText = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if let cropCG = fCropCG {
                if let res = try? await Task.detached(priority: .userInitiated, operation: {
                    try OfflineAiEngine.shared.recognizeCGImageDirect(cropCG, format: "text")
                }).value, res.ok {
                    let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !PdfZoneProcessor.isBarePageNumber(clean) {
                        ftrText = clean
                    }
                }
            }
            let seg = PdfZoneProcessor.BatchSegment(
                firstOrigPage: 1,
                lastOrigPage: 1,
                main: mainPair,
                headerText: hdrText.isEmpty ? "" : "[P1] \(hdrText)",
                footerText: ftrText.isEmpty ? "" : "[P1] \(ftrText)"
            )
            let merged = PdfZoneProcessor.mergeBatchSegments([seg], processedPages: 1)
            return RawZoneBatchResponse(
                ok: true,
                hasServerZones: true,
                main: merged.main,
                headerText: merged.header.text,
                footerText: merged.footer.text,
                merged: merged.merged,
                pages: [PageZoneItem(page: 1, main: mainPair, headerText: hdrText, footerText: ftrText)]
            )
        }

        do {
            let fmt = includeMarkdown ? "markdown" : "text"
            let res = try await Task.detached(priority: .userInitiated) {
                try OfflineAiEngine.shared.recognizeImageData(payloadBytes, format: fmt)
            }.value
            let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let plain = includeMarkdown ? NoteCodec.stripHtml(NoteCodec.markdownToHtml(clean)) : clean
            let pair = ZoneTextPair(text: plain.isEmpty ? clean : plain, markdown: clean)
            return RawZoneBatchResponse(ok: true, hasServerZones: false, main: pair, merged: pair)
        } catch let vErr as VaultError {
            return RawZoneBatchResponse(ok: false, error: vErr.localizedDescription, code: "OFFLINE_ERR")
        } catch {
            return RawZoneBatchResponse(ok: false, error: "识别失败", code: "OFFLINE_ERR")
        }
    }
}
