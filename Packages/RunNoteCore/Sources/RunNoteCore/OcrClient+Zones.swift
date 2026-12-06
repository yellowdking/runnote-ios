import Foundation

// MARK: - v0.6.0 Capabilities & Multi-Zone Query Helpers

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

    internal static func extractCapabilitiesFromModelsJSON(_ text: String) -> Set<String> {
        var caps = Set<String>()
        if let jv = try? JSONValue.parseJSONString(text),
           let arr = jv["capabilities"]?.arrayValue {
            for item in arr {
                if let s = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                    caps.insert(s)
                }
            }
        }
        return caps
    }

    /// Queries `/v1/models` and caches advertised server `capabilities` (e.g. `"zones_v1"`, `"pages_v1"`, `"dual_markdown"`).
    public static func fetchCapabilities(config: OcrConfig, timeout: TimeInterval = 8.0) async -> Set<String> {
        let cleanMode = RelayGate.normalizeMode(config.mode)
        if cleanMode == RelayGate.modeOffline {
            return []
        }
        let (effHost, effPort): (String, Int)
        if cleanMode == RelayGate.modeBuiltinCn {
            (effHost, effPort) = unsealBuiltinEndpoint()
        } else if cleanMode == RelayGate.modeCustom {
            (effHost, effPort) = (config.host, config.port)
        } else {
            return []
        }
        guard let ep = try? parseEndpoint(hostOrUrl: effHost, port: effPort), !ep.baseUrl.isEmpty else {
            return []
        }
        if let cached = capabilitiesStore.getValid(baseUrl: ep.baseUrl) {
            return cached
        }
        do {
            let (respBytes, _) = try await executeOhpRequest(
                endpoint: ep,
                pathWithQuery: "/v1/models",
                method: "GET",
                body: Data(),
                extraHeaders: ["Accept": "application/json"],
                timeout: max(2.0, min(timeout, 12.0)),
                forceHandshake: false
            )
            let caps = extractCapabilitiesFromModelsJSON(String(decoding: respBytes, as: UTF8.self))
            capabilitiesStore.put(baseUrl: ep.baseUrl, caps: caps)
            return caps
        } catch {
            return []
        }
    }

    /// Builds an `OHP-v1` HMAC-safe query path using strictly RFC-3986 unreserved parameter values (`[A-Za-z0-9._-]`).
    public static func buildZonesQueryPath(
        format: String = "json",
        includeMarkdown: Bool = true,
        pagesSpec: String? = nil,
        pageMapSpec: String? = nil,
        main: NormalizedRect? = nil,
        header: NormalizedRect? = nil,
        footer: NormalizedRect? = nil,
        mirrorEven: Bool = false
    ) -> String {
        let fmtClean: String = {
            let f = format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return ["text", "json", "markdown"].contains(f) ? f : "json"
        }()
        var parts: [String] = ["format=\(fmtClean)"]
        if includeMarkdown {
            parts.append("include_markdown=1")
        }
        if let pages = pagesSpec?.trimmingCharacters(in: .whitespacesAndNewlines), !pages.isEmpty {
            parts.append("pages=\(sanitizeUnreservedToken(pages))")
        }
        if let pmap = pageMapSpec?.trimmingCharacters(in: .whitespacesAndNewlines), !pmap.isEmpty {
            parts.append("page_map=\(sanitizeUnreservedToken(pmap))")
        }
        if let m = main {
            parts.append("z_main=\(m.toQueryToken())")
        }
        if let h = header {
            parts.append("z_header=\(h.toQueryToken())")
        }
        if let f = footer {
            parts.append("z_footer=\(f.toQueryToken())")
        }
        if mirrorEven {
            parts.append("mirror=1")
        }
        return "/v1/ocr?" + parts.joined(separator: "&")
    }

    private static func sanitizeUnreservedToken(_ raw: String) -> String {
        let replaced = raw.replacingOccurrences(of: ",", with: "_")
        var out = ""
        out.reserveCapacity(replaced.count)
        for ch in replaced {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-") {
                out.append(ch)
            }
        }
        return out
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

    public static func recognizeZonesBatch(
        payloadBytes: Data,
        mime: String,
        config: OcrConfig,
        pagesSpec: String? = nil,
        pageMapSpec: String? = nil,
        main: NormalizedRect?,
        header: NormalizedRect?,
        footer: NormalizedRect?,
        mirrorEven: Bool = false,
        includeMarkdown: Bool = true,
        timeout: TimeInterval = 110.0
    ) async -> RawZoneBatchResponse {
        let cleanMode = RelayGate.normalizeMode(config.mode)
        if cleanMode == RelayGate.modeOffline {
            guard !payloadBytes.isEmpty else {
                return RawZoneBatchResponse(ok: false, error: "图片数据无效", code: "INVALID_IMAGE")
            }
            guard payloadBytes.count <= maxUploadBytes else {
                return RawZoneBatchResponse(ok: false, error: "文件体积过大", code: "PAYLOAD_TOO_LARGE")
            }
            do {
                let res = try await Task.detached(priority: .userInitiated) {
                    try OfflineAiEngine.shared.recognizeImageData(payloadBytes)
                }.value
                let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let pair = ZoneTextPair(text: clean, markdown: clean)
                return RawZoneBatchResponse(ok: true, hasServerZones: false, main: pair, merged: pair)
            } catch let vErr as VaultError {
                return RawZoneBatchResponse(ok: false, error: vErr.localizedDescription, code: "OFFLINE_ERR")
            } catch {
                return RawZoneBatchResponse(ok: false, error: "识别失败", code: "OFFLINE_ERR")
            }
        }
        let (effHost, effPort): (String, Int)
        if cleanMode == RelayGate.modeBuiltinCn {
            (effHost, effPort) = unsealBuiltinEndpoint()
        } else if cleanMode == RelayGate.modeCustom {
            (effHost, effPort) = (config.host, config.port)
        } else {
            return RawZoneBatchResponse(ok: false, error: "连接失败", code: "RELAY_DISABLED")
        }

        let ep: ParsedEndpoint
        do {
            ep = try parseEndpoint(hostOrUrl: effHost, port: effPort)
        } catch {
            return RawZoneBatchResponse(ok: false, error: "服务地址无效", code: "INVALID_ENDPOINT")
        }
        guard !ep.baseUrl.isEmpty else {
            return RawZoneBatchResponse(ok: false, error: "未配置识别服务", code: "NOT_CONFIGURED")
        }
        guard !payloadBytes.isEmpty else {
            return RawZoneBatchResponse(ok: false, error: "图片数据无效", code: "INVALID_IMAGE")
        }
        guard payloadBytes.count <= maxUploadBytes else {
            return RawZoneBatchResponse(ok: false, error: "文件体积过大", code: "PAYLOAD_TOO_LARGE")
        }

        let pathWithQuery = buildZonesQueryPath(
            format: "json",
            includeMarkdown: includeMarkdown,
            pagesSpec: pagesSpec,
            pageMapSpec: pageMapSpec,
            main: main,
            header: header,
            footer: footer,
            mirrorEven: mirrorEven
        )
        let cleanMime = mime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "application/pdf" : mime

        do {
            let (respBytes, _) = try await executeOhpRequest(
                endpoint: ep,
                pathWithQuery: pathWithQuery,
                method: "POST",
                body: payloadBytes,
                extraHeaders: ["Content-Type": cleanMime, "Accept": "application/json"],
                timeout: max(5.0, timeout),
                forceHandshake: false
            )
            let decodedText = String(decoding: respBytes, as: UTF8.self)
            return parseZonesResponseJSON(decodedText)
        } catch let httpErr as OhpHttpError {
            let mapped = mapHttpError(httpErr.statusCode, body: httpErr.body)
            return RawZoneBatchResponse(ok: false, error: mapped.error, code: mapped.code)
        } catch {
            let mapped = mapNetworkError(error)
            return RawZoneBatchResponse(ok: false, error: mapped.error, code: mapped.code)
        }
    }
}
