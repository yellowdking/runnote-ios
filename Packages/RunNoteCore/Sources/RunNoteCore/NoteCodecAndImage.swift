import Foundation

public enum NoteBodyBlock: Equatable, Sendable {
    case text(String)
    case image(
        assetId: String,
        alt: String,
        widthPercent: Int = 100,
        wrapMode: String = "none",
        wrapXPct: Double? = nil,
        wrapYOffsetPt: Int? = nil
    )
    case voice(voiceId: String)
    case doc(docId: String)
    case video(videoId: String)
}

public struct ParsedImageAltMeta: Equatable, Sendable {
    public let alt: String
    public let widthPercent: Int
    public let wrapMode: String
    public let wrapXPct: Double?
    public let wrapYOffsetPt: Int?

    public init(
        alt: String,
        widthPercent: Int = 100,
        wrapMode: String = "none",
        wrapXPct: Double? = nil,
        wrapYOffsetPt: Int? = nil
    ) {
        self.alt = alt
        self.widthPercent = widthPercent
        self.wrapMode = wrapMode
        self.wrapXPct = wrapXPct
        self.wrapYOffsetPt = wrapYOffsetPt
    }
}

public struct ContinuousWrapPlacement: Equatable, Sendable {
    public let isWrapped: Bool
    public let wrapMode: String
    public let widthPercent: Int
    public let wrapXPct: Double?
    public let wrapYOffsetPt: Int?
    public let leftPt: Double
    public let topPt: Double
    public let exitEdge: String?
    public let badgeLabel: String

    public init(
        isWrapped: Bool,
        wrapMode: String,
        widthPercent: Int,
        wrapXPct: Double?,
        wrapYOffsetPt: Int?,
        leftPt: Double,
        topPt: Double,
        exitEdge: String? = nil,
        badgeLabel: String
    ) {
        self.isWrapped = isWrapped
        self.wrapMode = wrapMode
        self.widthPercent = widthPercent
        self.wrapXPct = wrapXPct
        self.wrapYOffsetPt = wrapYOffsetPt
        self.leftPt = leftPt
        self.topPt = topPt
        self.exitEdge = exitEdge
        self.badgeLabel = badgeLabel
    }
}

public enum InlineImageTapAction: String, Equatable, Sendable {
    case select
    case preview
}

public struct InlineImageInteractionPolicy: Equatable, Sendable {
    public let allow2DDrag: Bool
    public let tapAction: InlineImageTapAction
    public let showDeleteButton: Bool
    public let dragActivationThresholdPt: Double

    public init(
        allow2DDrag: Bool,
        tapAction: InlineImageTapAction,
        showDeleteButton: Bool,
        dragActivationThresholdPt: Double
    ) {
        self.allow2DDrag = allow2DDrag
        self.tapAction = tapAction
        self.showDeleteButton = showDeleteButton
        self.dragActivationThresholdPt = dragActivationThresholdPt
    }
}

public enum NoteCodec {
    internal static let safeIdRegex = try! NSRegularExpression(pattern: "^[A-Za-z0-9_-]{1,96}$")
    internal static let assetIdRegex = try! NSRegularExpression(pattern: "^[a-f0-9]{64}$", options: [.caseInsensitive])
    internal static let assetHexScanRegex = try! NSRegularExpression(pattern: "[a-f0-9]{64}", options: [.caseInsensitive])
    private static let htmlTagRegex = try! NSRegularExpression(pattern: "<[^>]+>")
    private static let htmlWrapStrutRegex = try! NSRegularExpression(
        pattern: #"<span\b[^>]*\brn-wrap-strut\b[^>]*>.*?</span>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let wsRegex = try! NSRegularExpression(pattern: "\\s+")
    private static let textAssetRefRegex = try! NSRegularExpression(pattern: #"(?:data-asset-id=["']|asset://)([a-f0-9]{64})"#, options: [.caseInsensitive])
    private static let mdAssetLineRegex = try! NSRegularExpression(pattern: "^!\\[([^\\]]*)\\]\\(asset://([a-fA-F0-9]{64})\\)$")
    private static let mdInlineAssetImgRegex = try! NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(asset://[a-f0-9]{64}\\)", options: [.caseInsensitive])
    private static let mdVoiceLineRegex = try! NSRegularExpression(pattern: "^!\\[([^\\]]*)\\]\\(voice://([A-Za-z0-9_-]{1,96})\\)$")
    private static let mdInlineVoiceRegex = try! NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(voice://[A-Za-z0-9_-]{1,96}\\)", options: [.caseInsensitive])
    private static let mdDocLineRegex = try! NSRegularExpression(pattern: "^!\\[([^\\]]*)\\]\\(doc://([A-Za-z0-9_-]{1,96})\\)$")
    private static let mdInlineDocRegex = try! NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(doc://[A-Za-z0-9_-]{1,96}\\)", options: [.caseInsensitive])
    private static let mdVideoLineRegex = try! NSRegularExpression(pattern: "^!\\[([^\\]]*)\\]\\(video://([A-Za-z0-9_-]{1,96})\\)$")
    private static let mdInlineVideoRegex = try! NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(video://[A-Za-z0-9_-]{1,96}\\)", options: [.caseInsensitive])
    private static let mdInlineMediaBlockRegex = try! NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\((asset|voice|doc|video)://([A-Za-z0-9_-]+)\\)")
    private static let mdLinkedDiagramFooterRegex = try! NSRegularExpression(
        pattern: "(?:^|\\n+)(?:---\\s*\\n+)?##\\s*关联图示\\s*\\n+(?:-\\s*\\[[^\\]]*\\]\\(runnote://note/[^\\)]*\\)(?:\\s*\\([^\\)]*\\))?\\s*\\n*)+",
        options: [.anchorsMatchLines]
    )
    private static let htmlLinkedDiagramFooterRegex = try! NSRegularExpression(
        pattern: "(?:<hr\\s*/?>\\s*)?<h2[^>]*>\\s*关联图示\\s*</h2>\\s*<ul>(?:\\s*<li[^>]*>.*?runnote://note/.*?\\s*</li>)+\\s*</ul>",
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    public static let validDiagramEmbedTypes: Set<String> = ["sketch", "mindmap", "topology"]
    internal static let mdWikiLinkRegex = try! NSRegularExpression(pattern: #"\[\[([^\[\]\r\n]+?)\]\]"#)
    internal static let mdInlineCodeSpanRegex = try! NSRegularExpression(pattern: #"`([^`]+)`"#)
    internal static let htmlWikiLinkTagRegex = try! NSRegularExpression(
        pattern: #"<a\b([^>]*\bclass=["'][^"']*\brn-wikilink\b[^"']*["'][^>]*)>(.*?)</a>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let htmlDataNoteIdAttrRegex = try! NSRegularExpression(
        pattern: #"\bdata-note-id=["']([^"']*)["']"#,
        options: [.caseInsensitive]
    )
    private static let htmlDataNoteTitleAttrRegex = try! NSRegularExpression(
        pattern: #"\bdata-note-title=["']([^"']*)["']"#,
        options: [.caseInsensitive]
    )
    private static let mdHeadingRegex = try! NSRegularExpression(pattern: "^(#{1,3})\\s+(.*)$")
    private static let mdChecklistRegex = try! NSRegularExpression(pattern: "^[-*]\\s+\\[([ xX])\\]\\s*(.*)$")
    private static let mdUlRegex = try! NSRegularExpression(pattern: "^[-*+]\\s+(.*)$")
    private static let mdOlRegex = try! NSRegularExpression(pattern: "^\\d+\\.\\s+(.*)$")

    public static func utcNowIso(from date: Date = Date()) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        return fmt.string(from: date)
    }

    public static func parseIsoEpoch(_ raw: String?) -> Int64? {
        guard let ts = parseIsoTimeInterval(raw) else { return nil }
        return Int64(ts)
    }

    internal static func parseIsoTimeInterval(_ raw: String?) -> TimeInterval? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let fracFmt = ISO8601DateFormatter()
        fracFmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fracFmt.date(from: trimmed) {
            return d.timeIntervalSince1970
        }
        let stdFmt = ISO8601DateFormatter()
        stdFmt.formatOptions = [.withInternetDateTime]
        if let d = stdFmt.date(from: trimmed) {
            return d.timeIntervalSince1970
        }
        return nil
    }

    public static func isValidSafeId(_ id: String) -> Bool {
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return safeIdRegex.firstMatch(in: id, range: range) != nil
    }

    public static func isValidAssetId(_ id: String) -> Bool {
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return assetIdRegex.firstMatch(in: id, range: range) != nil
    }

    public static func defaultNotebooks() -> [Notebook] {
        [
            Notebook(id: "nb-inbox", name: "随手记", color: "#4B8B78"),
            Notebook(id: "nb-network", name: "网络与设备", color: "#4E7FA8"),
            Notebook(id: "nb-ideas", name: "灵感与规划", color: "#C88A52"),
        ]
    }

    public static func defaultTitle(forType type: String) -> String {
        NoteBlockRegistry.shared.defaultTitle(forType: type)
    }

    public static func defaultContent(forType type: String) -> [String: JSONValue] {
        NoteBlockRegistry.shared.defaultContent(forType: type)
    }

    internal static func buildSeedNotes() -> [Note] {
        let welcomeMd = """
        # 润记
        支持图文、涂鸦、思维导图与网络拓扑。

        ## 核心工作区
        - **图文笔记**：标题、待办、代码与附图文字识别
        - **涂鸦画板**：压感手绘、荧光笔、几何图形与双指缩放
        - **思维导图**：多级主题发散与拖拽重组
        - **网络拓扑**：设备连线、子网分组与局域网自动发现

        - [x] 打开第一篇笔记
        - [ ] 在设置或同步页扫码配对其他设备
        """
        let n1 = Note(
            id: UUID().uuidString.lowercased(),
            type: "text",
            title: "快速上手",
            notebookId: "nb-inbox",
            tags: ["指南"],
            pinned: true,
            favorite: true,
            sortOrder: 0.0,
            content: [
                "html": .string(markdownToHtml(welcomeMd)),
                "markdown": .string(welcomeMd),
                "embeds": .array([]),
            ]
        )
        let n2 = Note(
            id: UUID().uuidString.lowercased(),
            type: "topology",
            title: "家庭网络拓扑",
            notebookId: "nb-network",
            tags: ["拓扑"],
            pinned: false,
            favorite: false,
            sortOrder: sortStep,
            content: [
                "gridSnap": .bool(true),
                "showGrid": .bool(true),
                "viewport": .object(["x": .int(24), "y": .int(24), "zoom": .double(0.95)]),
                "groups": .array([
                    .object([
                        "id": .string("grp-lan"),
                        "title": .string("核心网段"),
                        "subnet": .string("192.168.1.0/24"),
                        "x": .int(220),
                        "y": .int(48),
                        "w": .int(380),
                        "h": .int(220),
                        "color": .string("#4B8B78"),
                    ]),
                ]),
                "nodes": .array([
                    .object([
                        "id": .string("dev-modem"),
                        "deviceType": .string("modem"),
                        "name": .string("光猫"),
                        "ip": .string("192.168.100.1"),
                        "mac": .string(""),
                        "role": .string("宽带接入"),
                        "status": .string("online"),
                        "notes": .string(""),
                        "x": .int(32),
                        "y": .int(112),
                        "color": .string("#6C9A5E"),
                    ]),
                    .object([
                        "id": .string("dev-router"),
                        "deviceType": .string("router"),
                        "name": .string("主路由"),
                        "ip": .string("192.168.1.1"),
                        "mac": .string(""),
                        "role": .string("核心网关"),
                        "status": .string("online"),
                        "notes": .string(""),
                        "x": .int(248),
                        "y": .int(112),
                        "color": .string("#4B8B78"),
                    ]),
                    .object([
                        "id": .string("dev-nas"),
                        "deviceType": .string("nas"),
                        "name": .string("NAS 存储"),
                        "ip": .string("192.168.1.10"),
                        "mac": .string(""),
                        "role": .string("数据中心"),
                        "status": .string("online"),
                        "notes": .string(""),
                        "x": .int(428),
                        "y": .int(112),
                        "color": .string("#C88A52"),
                    ]),
                ]),
                "links": .array([
                    .object([
                        "id": .string("lnk-1"),
                        "from": .string("dev-modem"),
                        "fromPort": .string("right"),
                        "to": .string("dev-router"),
                        "toPort": .string("left"),
                        "style": .string("orthogonal"),
                        "label": .string("WAN"),
                        "vlan": .string(""),
                        "bandwidth": .string("2.5G"),
                        "dashed": .bool(false),
                        "color": .string("#4B8B78"),
                    ]),
                    .object([
                        "id": .string("lnk-2"),
                        "from": .string("dev-router"),
                        "fromPort": .string("right"),
                        "to": .string("dev-nas"),
                        "toPort": .string("left"),
                        "style": .string("orthogonal"),
                        "label": .string("LAN"),
                        "vlan": .string(""),
                        "bandwidth": .string("2.5G"),
                        "dashed": .bool(false),
                        "color": .string("#4E7FA8"),
                    ]),
                ]),
            ]
        )
        let n3 = Note(
            id: UUID().uuidString.lowercased(),
            type: "mindmap",
            title: "项目灵感导图",
            notebookId: "nb-ideas",
            tags: ["规划"],
            pinned: false,
            favorite: false,
            sortOrder: sortStep * 2.0,
            content: defaultContent(forType: "mindmap")
        )
        return [n1, n2, n3]
    }

    // MARK: - Canonical Note Content Hash (NFC + CanonicalJSON SHA-256)

    private static func normalizeNFC(_ value: JSONValue) -> JSONValue {
        switch value {
        case .double(let d):
            // Cross-platform canonical integer parity (`1.0 == 1`, `0.0 == 0`) with Desktop & Android
            if d.isFinite && d.rounded(.towardZero) == d && abs(d) < 9_007_199_254_740_992.0 {
                return .int(Int64(d))
            }
            return value
        case .string(let s):
            return .string(s.precomposedStringWithCanonicalMapping)
        case .array(let arr):
            return .array(arr.map(normalizeNFC))
        case .object(let dict):
            var out: [String: JSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k.precomposedStringWithCanonicalMapping] = normalizeNFC(v)
            }
            return .object(out)
        default:
            return value
        }
    }

    public static func canonicalNotePayloadJSON(_ note: Note) -> String {
        let dedupTags = Set(
            note.tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping }
                .filter { !$0.isEmpty }
        )
        let sortedTags = dedupTags.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        let cleanTitle = note.title.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        let nfcContent = normalizeNFC(.object(note.content))
        var payloadDict: [String: JSONValue] = [
            "content": nfcContent,
            "tags": .array(sortedTags.map { JSONValue.string($0) }),
            "title": .string(cleanTitle),
            "type": .string(note.type.isEmpty ? "text" : note.type),
        ]
        if let nl = note.noteLock, nl.enabled {
            payloadDict["noteLock"] = nl.toJSONValue()
        }
        return CanonicalJSON.encode(.object(payloadDict), sortKeys: true)
    }

    public static func computeNoteContentHash(_ note: Note) -> String {
        let canonical = canonicalNotePayloadJSON(note)
        return VaultCrypto.sha256Hex(Data(canonical.utf8))
    }

    public static func normalizeSyncMeta(_ raw: SyncMeta?, note: Note) -> SyncMeta {
        let chash = computeNoteContentHash(note)
        guard let src = raw else {
            return SyncMeta(rev: 1, contentHash: chash)
        }
        var cleanPeers: [String: SyncPeerInfo] = [:]
        for (pid, info) in src.peers where !pid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cleanPeers[pid] = SyncPeerInfo(
                label: info.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "已配对设备" : info.label,
                platform: info.platform,
                lastSyncedRev: max(0, info.lastSyncedRev),
                lastSyncedHash: info.lastSyncedHash,
                peerLastHash: info.peerLastHash,
                lastSyncedAt: info.lastSyncedAt,
                autoPush: info.autoPush,
                syncedAssetIds: SyncPeerInfo.sanitizeAssetIds(info.syncedAssetIds)
            )
        }
        var seen = Set<String>()
        var dedupAids: [String] = []
        for aid in src.ocrAssetIds {
            let clean = aid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if isValidAssetId(clean), seen.insert(clean).inserted {
                dedupAids.append(clean)
            }
        }
        return SyncMeta(
            rev: max(1, src.rev),
            contentHash: src.contentHash.isEmpty ? chash : src.contentHash,
            baseHash: src.baseHash,
            lastModifiedBy: src.lastModifiedBy,
            ocrAssetIds: dedupAids,
            peers: cleanPeers,
            ocrText: String(src.ocrText.prefix(4000))
        )
    }

    public static func summarizeSyncMeta(_ syncMeta: SyncMeta) -> (badge: String, peers: [SyncedPeerSummary], autoPush: Bool) {
        if syncMeta.peers.isEmpty {
            return ("none", [], false)
        }
        let chash = syncMeta.contentHash
        var allSynced = true
        var anyAutoPush = false
        var list: [SyncedPeerSummary] = []
        for (pid, info) in syncMeta.peers {
            if chash.isEmpty || info.lastSyncedHash != chash {
                allSynced = false
            }
            if info.autoPush { anyAutoPush = true }
            list.append(
                SyncedPeerSummary(
                    deviceId: pid,
                    label: info.label.isEmpty ? "已配对设备" : info.label,
                    platform: info.platform,
                    lastSyncedRev: info.lastSyncedRev,
                    lastSyncedHash: info.lastSyncedHash,
                    lastSyncedAt: info.lastSyncedAt,
                    autoPush: info.autoPush
                )
            )
        }
        list.sort { $0.lastSyncedAt > $1.lastSyncedAt }
        return (allSynced ? "synced" : "dirty", list, anyAutoPush)
    }

    // MARK: - Markdown <-> HTML Conversion

    public static func escapeHtml(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&#x27;")
            default: out.append(ch)
            }
        }
        return out
    }

    public static func unescapeHtml(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    public static func stripHtml(_ markup: String) -> String {
        let withoutStruts = markup.range(of: "rn-wrap-strut", options: .caseInsensitive) != nil
            ? regexReplace(htmlWrapStrutRegex, in: markup, with: "")
            : markup
        let noTags = regexReplace(htmlTagRegex, in: withoutStruts, with: " ")
        let unescaped = unescapeHtml(noTags)
        return regexReplace(wsRegex, in: unescaped, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    internal static func formatWrapTenths(_ value: Double) -> String {
        let tenths = Int((value * 10.0).rounded())
        if tenths % 10 == 0 {
            return "\(tenths / 10)"
        }
        return "\(tenths / 10).\(abs(tenths % 10))"
    }

    public static func parseImageAltMetaFull(_ rawAlt: String) -> ParsedImageAltMeta {
        let s = rawAlt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pipeIdx = s.lastIndex(of: "|") else {
            return ParsedImageAltMeta(alt: s.isEmpty ? "图片" : s, widthPercent: 100, wrapMode: "none")
        }
        let base = String(s[..<pipeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let meta = String(s[s.index(after: pipeIdx)...])
        var wVal: Int?
        var wrapVal = "none"
        var sawAround = false
        var xVal: Double?
        var yVal: Int?
        var matched = false
        for part in meta.split(separator: ",") {
            let tok = part.trimmingCharacters(in: .whitespaces).lowercased()
            if tok.hasPrefix("w="), let n = Int(tok.dropFirst(2)) {
                wVal = min(100, max(20, n))
                matched = true
            } else if tok.hasPrefix("wrap=") {
                let wr = String(tok.dropFirst(5))
                if wr == "around" {
                    wrapVal = "left"
                    sawAround = true
                    matched = true
                } else if wr == "none" || wr == "left" || wr == "right" {
                    wrapVal = wr
                    matched = true
                }
            } else if tok.hasPrefix("x="), let xv = Double(tok.dropFirst(2)), xv.isFinite, xv >= 0.0, xv <= 85.0 {
                xVal = (xv * 10.0).rounded() / 10.0
                matched = true
            } else if tok.hasPrefix("y="), let yv = Double(tok.dropFirst(2)), yv.isFinite, yv >= 0.0, yv <= 50000.0 {
                yVal = min(4000, max(0, Int(yv.rounded())))
                matched = true
            }
        }
        guard matched else {
            return ParsedImageAltMeta(alt: s.isEmpty ? "图片" : s, widthPercent: 100, wrapMode: "none")
        }
        let effW = wVal ?? ((wrapVal == "left" || wrapVal == "right") ? 45 : 100)
        if sawAround && xVal == nil {
            xVal = ((Double(max(0, 100 - effW)) * 0.5) * 10.0).rounded() / 10.0
        }
        if wrapVal == "none" {
            xVal = nil
            yVal = nil
        } else {
            let maxLeft = Double(max(0, 100 - effW))
            if let xv = xVal {
                xVal = min(85.0, min(maxLeft, max(0.0, (xv * 10.0).rounded() / 10.0)))
            }
            if let yv = yVal, yv <= 0 {
                yVal = nil
            }
            if yVal == nil, let xv = xVal {
                let isFlushLeft = wrapVal == "left" && xv <= 0.5
                let isFlushRight = wrapVal == "right" && abs(xv - maxLeft) <= 0.5
                if isFlushLeft || isFlushRight {
                    xVal = nil
                }
            }
        }
        return ParsedImageAltMeta(
            alt: base.isEmpty ? "图片" : base,
            widthPercent: effW,
            wrapMode: wrapVal,
            wrapXPct: xVal,
            wrapYOffsetPt: yVal
        )
    }

    public static func parseImageAltMeta(_ rawAlt: String) -> (alt: String, widthPercent: Int, wrapMode: String) {
        let parsed = parseImageAltMetaFull(rawAlt)
        return (parsed.alt, parsed.widthPercent, parsed.wrapMode)
    }

    public static func computeLinearImageResizePercent(
        startPct: Int,
        totalDeltaGlobalWidth: Double,
        frozenFullWidth: Double,
        wrapMode: String = "none"
    ) -> Int {
        let dir: Double = (wrapMode == "right") ? -1.0 : 1.0
        let safeFull = max(240.0, frozenFullWidth)
        let maxPct = (wrapMode == "left" || wrapMode == "right") ? 65 : 100
        let clampedStart = min(maxPct, max(20, startPct))
        let delta = Int((((totalDeltaGlobalWidth * dir) / safeFull) * 100.0).rounded())
        return min(maxPct, max(20, clampedStart + delta))
    }

    public static func computePinchLinearImageResizeDouble(
        startPct: Double,
        magnification: Double,
        wrapMode: String = "none"
    ) -> Double {
        let maxPct: Double = (wrapMode == "left" || wrapMode == "right") ? 65.0 : 100.0
        let clampedStart = min(maxPct, max(20.0, startPct.isFinite ? startPct : 100.0))
        let safeMag = (magnification.isFinite && magnification > 0.0) ? magnification : 1.0
        return min(maxPct, max(20.0, clampedStart * safeMag))
    }

    public static func computePinchLinearImageResizePercent(
        startPct: Double,
        magnification: Double,
        wrapMode: String = "none"
    ) -> Int {
        Int(
            computePinchLinearImageResizeDouble(
                startPct: startPct,
                magnification: magnification,
                wrapMode: wrapMode
            ).rounded()
        )
    }

    public static func resolveInlineImageInteractionPolicy(
        isSelected: Bool,
        readOnly: Bool
    ) -> InlineImageInteractionPolicy {
        if readOnly {
            return InlineImageInteractionPolicy(
                allow2DDrag: false,
                tapAction: .preview,
                showDeleteButton: false,
                dragActivationThresholdPt: 12.0
            )
        }
        if !isSelected {
            return InlineImageInteractionPolicy(
                allow2DDrag: false,
                tapAction: .select,
                showDeleteButton: false,
                dragActivationThresholdPt: 12.0
            )
        }
        return InlineImageInteractionPolicy(
            allow2DDrag: true,
            tapAction: .preview,
            showDeleteButton: true,
            dragActivationThresholdPt: 12.0
        )
    }

    public static func resolveImageDragWrapMode(relativeX: Double) -> String {
        guard relativeX.isFinite else { return "none" }
        if relativeX < 0.34 {
            return "left"
        } else if relativeX > 0.66 {
            return "right"
        } else {
            return "none"
        }
    }

    public static func resolveImageDragWrapModeWithHysteresis(
        relativeX: Double,
        currentWrap: String
    ) -> String {
        let normCurrent = (currentWrap == "left" || currentWrap == "right") ? currentWrap : "none"
        guard relativeX.isFinite else { return normCurrent }
        switch normCurrent {
        case "left":
            if relativeX <= 0.38 {
                return "left"
            } else if relativeX > 0.68 {
                return "right"
            } else {
                return "none"
            }
        case "right":
            if relativeX >= 0.62 {
                return "right"
            } else if relativeX < 0.32 {
                return "left"
            } else {
                return "none"
            }
        default:
            if relativeX < 0.32 {
                return "left"
            } else if relativeX > 0.68 {
                return "right"
            } else {
                return "none"
            }
        }
    }

    public static func computeContinuousWrapPlacement(
        proposedLeftPt: Double,
        proposedTopPt: Double,
        currentWidthPercent: Int,
        imageHeightPt: Double = 136.0,
        containerWidthPt: Double,
        hostTextHeightPt: Double,
        edgeMagnetPt: Double = 10.0,
        topExitThresholdPt: Double = -24.0,
        bottomExitMarginPt: Double = 18.0
    ) -> ContinuousWrapPlacement {
        let safeW = max(180.0, containerWidthPt.isFinite ? containerWidthPt : 360.0)
        let standaloneW = min(100, max(20, currentWidthPercent))
        let hasHostText = hostTextHeightPt.isFinite && hostTextHeightPt > 4.0
        guard hasHostText else {
            return ContinuousWrapPlacement(
                isWrapped: false,
                wrapMode: "none",
                widthPercent: standaloneW,
                wrapXPct: nil,
                wrapYOffsetPt: nil,
                leftPt: 0.0,
                topPt: 0.0,
                exitEdge: nil,
                badgeLabel: "上下包裹"
            )
        }

        let propTop = proposedTopPt.isFinite ? proposedTopPt : 0.0
        if propTop < topExitThresholdPt {
            return ContinuousWrapPlacement(
                isWrapped: false,
                wrapMode: "none",
                widthPercent: standaloneW,
                wrapXPct: nil,
                wrapYOffsetPt: nil,
                leftPt: 0.0,
                topPt: 0.0,
                exitEdge: "top",
                badgeLabel: "上下包裹"
            )
        }
        if propTop > hostTextHeightPt + bottomExitMarginPt {
            return ContinuousWrapPlacement(
                isWrapped: false,
                wrapMode: "none",
                widthPercent: standaloneW,
                wrapXPct: nil,
                wrapYOffsetPt: nil,
                leftPt: 0.0,
                topPt: 0.0,
                exitEdge: "bottom",
                badgeLabel: "上下包裹"
            )
        }

        let wrappedW = currentWidthPercent > 65 ? 45 : min(65, max(20, currentWidthPercent))
        let imgWPt = safeW * (Double(wrappedW) / 100.0)
        let maxLeftPt = max(0.0, safeW - imgWPt)
        let propLeft = proposedLeftPt.isFinite ? proposedLeftPt : 0.0
        let clampedLeft = min(maxLeftPt, max(0.0, propLeft))
        let safeMagnet = max(0.0, edgeMagnetPt.isFinite ? edgeMagnetPt : 10.0)

        let resolvedLeftPt: Double
        if clampedLeft <= safeMagnet {
            resolvedLeftPt = 0.0
        } else if maxLeftPt - clampedLeft <= safeMagnet {
            resolvedLeftPt = maxLeftPt
        } else {
            resolvedLeftPt = clampedLeft
        }

        let maxXPct = min(85.0, Double(max(0, 100 - wrappedW)))
        let rawXPct = (resolvedLeftPt / safeW) * 100.0
        let roundedXPct = min(maxXPct, max(0.0, (rawXPct * 10.0).rounded() / 10.0))
        let wrapMode = (roundedXPct + Double(wrappedW) * 0.5 <= 50.0) ? "left" : "right"

        let maxTopPt = min(4000.0, max(0.0, hostTextHeightPt))
        let resolvedTopPt = min(maxTopPt, max(0.0, propTop))
        let roundedY = min(4000, max(0, Int(resolvedTopPt.rounded())))

        let isFlushLeft = resolvedLeftPt <= 1.5
        let isFlushRight = (maxLeftPt - resolvedLeftPt) <= 1.5
        let badgeLabel: String
        if isFlushLeft {
            badgeLabel = "左环绕"
        } else if isFlushRight {
            badgeLabel = "右环绕"
        } else {
            badgeLabel = "四周环绕"
        }

        let canonicalX: Double?
        let canonicalY: Int?
        if roundedY == 0 && ((wrapMode == "left" && roundedXPct <= 0.5) || (wrapMode == "right" && abs(roundedXPct - Double(100 - wrappedW)) <= 0.5)) {
            canonicalX = nil
            canonicalY = nil
        } else {
            canonicalX = roundedXPct
            canonicalY = roundedY > 0 ? roundedY : nil
        }

        return ContinuousWrapPlacement(
            isWrapped: true,
            wrapMode: wrapMode,
            widthPercent: wrappedW,
            wrapXPct: canonicalX,
            wrapYOffsetPt: canonicalY,
            leftPt: resolvedLeftPt,
            topPt: resolvedTopPt,
            exitEdge: nil,
            badgeLabel: badgeLabel
        )
    }

    public static func splitLastNonEmptyParagraph(
        from precedingText: String
    ) -> (remainingPreceding: String, extractedParagraph: String)? {
        let normalized = precedingText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard let lastIdx = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return nil
        }
        let extracted = lines[lastIdx]
        var headLines = Array(lines[..<lastIdx])
        while let tail = headLines.last, tail.trimmingCharacters(in: .whitespaces).isEmpty {
            headLines.removeLast()
        }
        return (headLines.joined(separator: "\n"), extracted)
    }

    public static func autoPairParagraphForImageWrap(
        blocks: [NoteBodyBlock],
        imageIndex: Int,
        nextWrap: String,
        nextXPct: Double? = nil,
        nextYOffsetPt: Int? = nil
    ) -> [NoteBodyBlock] {
        guard blocks.indices.contains(imageIndex),
              case .image(let aid, let alt, let curW, let curWrap, _, _) = blocks[imageIndex] else {
            return blocks
        }
        let normNext = nextWrap.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedWrap = (normNext == "around") ? "left" : ((normNext == "left" || normNext == "right") ? normNext : "none")
        let maxAllowed = (resolvedWrap == "left" || resolvedWrap == "right") ? 65 : 100
        let resolvedWidth: Int
        if (resolvedWrap == "left" || resolvedWrap == "right") && curW > 65 {
            resolvedWidth = 45
        } else {
            resolvedWidth = min(maxAllowed, max(20, curW))
        }

        var out = blocks
        var idx = imageIndex
        if resolvedWrap == "left" || resolvedWrap == "right" {
            if idx + 1 >= out.count {
                out.append(.text(""))
            } else if case .text(let nextTxt) = out[idx + 1] {
                if resolvedWrap != curWrap && nextTxt.hasPrefix("\n") {
                    out[idx + 1] = .text(String(nextTxt.drop(while: { $0 == "\n" })))
                }
            } else {
                out.insert(.text(""), at: idx + 1)
            }

            if curWrap == "none",
               idx + 1 < out.count,
               case .text(let trailingTxt) = out[idx + 1],
               trailingTxt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               idx - 1 >= 0,
               case .text(let precedingTxt) = out[idx - 1],
               let split = splitLastNonEmptyParagraph(from: precedingTxt) {
                out[idx - 1] = .text(split.remainingPreceding)
                out[idx + 1] = .text(split.extractedParagraph)
            }
        } else {
            if idx == 0 {
                out.insert(.text(""), at: 0)
                idx += 1
            }
            if idx + 1 >= out.count {
                out.append(.text(""))
            } else if case .text = out[idx + 1] {
                // Keep existing trailing text block
            } else {
                out.insert(.text(""), at: idx + 1)
            }
        }

        var resolvedX: Double? = nil
        var resolvedY: Int? = nil
        if resolvedWrap == "left" || resolvedWrap == "right" {
            let maxLeft = min(85.0, Double(max(0, 100 - resolvedWidth)))
            let rawX = nextXPct ?? (normNext == "around" ? (Double(100 - resolvedWidth) * 0.5) : nil)
            if let xv = rawX, xv.isFinite {
                resolvedX = min(maxLeft, max(0.0, (xv * 10.0).rounded() / 10.0))
            }
            if let yv = nextYOffsetPt, yv > 0 {
                resolvedY = min(4000, yv)
            }
            if resolvedY == nil, let xv = resolvedX {
                if (resolvedWrap == "left" && xv <= 0.5) || (resolvedWrap == "right" && abs(xv - Double(100 - resolvedWidth)) <= 0.5) {
                    resolvedX = nil
                }
            }
        }
        out[idx] = .image(
            assetId: aid,
            alt: alt,
            widthPercent: resolvedWidth,
            wrapMode: resolvedWrap,
            wrapXPct: resolvedX,
            wrapYOffsetPt: resolvedY
        )
        return out
    }

    public static func formatImageAltMeta(
        _ baseAlt: String,
        widthPercent: Int = 100,
        wrapMode: String = "none",
        wrapXPct: Double? = nil,
        wrapYOffsetPt: Int? = nil
    ) -> String {
        let firstPart = String(baseAlt.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            .replacingOccurrences(of: "]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBase = firstPart.isEmpty ? "图片" : firstPart
        let w = min(100, max(20, widthPercent))
        let normWrap = wrapMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let wr = (normWrap == "around") ? "left" : ((normWrap == "left" || normWrap == "right") ? normWrap : "none")
        var effXInput = wrapXPct
        if normWrap == "around" && effXInput == nil {
            effXInput = Double(max(0, 100 - w)) * 0.5
        }
        var parts: [String] = []
        if w != 100 { parts.append("w=\(w)") }
        if wr != "none" { parts.append("wrap=\(wr)") }
        if wr != "none" && (effXInput != nil || (wrapYOffsetPt ?? 0) > 0) {
            let maxLeft = min(85.0, Double(max(0, 100 - w)))
            let rawX = effXInput ?? (wr == "right" ? Double(max(0, 100 - w)) : 0.0)
            let effX = min(maxLeft, max(0.0, ((rawX.isFinite ? rawX : 0.0) * 10.0).rounded() / 10.0))
            let effY = min(4000, max(0, wrapYOffsetPt ?? 0))
            let isFlushDefault = (effY == 0) && (
                (wr == "left" && effX <= 0.5) ||
                (wr == "right" && abs(effX - Double(max(0, 100 - w))) <= 0.5)
            )
            if !isFlushDefault {
                parts.append("x=\(formatWrapTenths(effX))")
                if effY > 0 {
                    parts.append("y=\(effY)")
                }
            }
        }
        return parts.isEmpty ? cleanBase : "\(cleanBase)|\(parts.joined(separator: ","))"
    }

    public static func markdownToHtml(_ mdText: String) -> String {
        let normalized = mdText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var out: [String] = []
        var inCode = false
        var codeLines: [String] = []
        var listMode: String?

        func closeList() {
            if listMode == "ol" {
                out.append("</ol>")
            } else if listMode == "ul" || listMode == "checklist" {
                out.append("</ul>")
            }
            listMode = nil
        }

        func formatInline(_ text: String) -> String {
            var working = text
            var codePlaceholders: [String] = []
            let codeMatches = mdInlineCodeSpanRegex.matches(
                in: working,
                range: NSRange(working.startIndex..<working.endIndex, in: working)
            )
            for m in codeMatches.reversed() where m.numberOfRanges >= 2 {
                guard let fullRange = Range(m.range(at: 0), in: working),
                      let innerRange = Range(m.range(at: 1), in: working) else { continue }
                let idx = codePlaceholders.count
                codePlaceholders.append("<code>\(escapeHtml(String(working[innerRange])))</code>")
                working.replaceSubrange(fullRange, with: "\u{0000}RNCODE\(idx)\u{0000}")
            }

            var wikiPlaceholders: [String] = []
            let wikiMatches = mdWikiLinkRegex.matches(
                in: working,
                range: NSRange(working.startIndex..<working.endIndex, in: working)
            )
            for m in wikiMatches.reversed() where m.numberOfRanges >= 2 {
                guard let fullRange = Range(m.range(at: 0), in: working),
                      let innerRange = Range(m.range(at: 1), in: working),
                      let parsed = parseWikiLinkInner(String(working[innerRange])) else { continue }
                let idx = wikiPlaceholders.count
                wikiPlaceholders.append(formatWikiLinkHtml(noteId: parsed.noteId, noteTitle: parsed.noteTitle))
                working.replaceSubrange(fullRange, with: "\u{0000}RNWIKI\(idx)\u{0000}")
            }

            var esc = escapeHtml(working)
            esc = esc.replacingOccurrences(of: "\\*\\*([^*]+)\\*\\*", with: "<strong>$1</strong>", options: .regularExpression)
            esc = esc.replacingOccurrences(of: "(?<!\\*)\\*([^*]+)\\*(?!\\*)", with: "<em>$1</em>", options: .regularExpression)
            esc = esc.replacingOccurrences(of: "==([^=]+)==", with: "<mark>$1</mark>", options: .regularExpression)

            for (idx, html) in wikiPlaceholders.enumerated() {
                esc = esc.replacingOccurrences(of: "\u{0000}RNWIKI\(idx)\u{0000}", with: html)
            }
            for (idx, html) in codePlaceholders.enumerated() {
                esc = esc.replacingOccurrences(of: "\u{0000}RNCODE\(idx)\u{0000}", with: html)
            }
            return esc
        }

        var lineIdx = 0
        while lineIdx < lines.count {
            let rawLine = lines[lineIdx]
            let stripped = rawLine.trimmingCharacters(in: .whitespaces)
            if stripped.hasPrefix("```") {
                closeList()
                if inCode {
                    out.append("<pre><code>\(escapeHtml(codeLines.joined(separator: "\n")))</code></pre>")
                    codeLines.removeAll()
                    inCode = false
                } else {
                    inCode = true
                }
                lineIdx += 1
                continue
            }
            if inCode {
                codeLines.append(rawLine)
                lineIdx += 1
                continue
            }
            if stripped.isEmpty {
                closeList()
                lineIdx += 1
                continue
            }

            if let groups = regexGroups(mdHeadingRegex, in: stripped) {
                closeList()
                let lvl = groups[1].count
                out.append("<h\(lvl)>\(formatInline(groups[2].trimmingCharacters(in: .whitespaces)))</h\(lvl)>")
                lineIdx += 1
                continue
            }

            if let groups = regexGroups(mdChecklistRegex, in: stripped) {
                if listMode != "checklist" {
                    closeList()
                    out.append("<ul class=\"checklist\">")
                    listMode = "checklist"
                }
                let checked = groups[1].lowercased() == "x" ? "true" : "false"
                let rawBody = groups[2].trimmingCharacters(in: .whitespaces)
                let parsedDue = TodoAggregator.extractInlineDue(from: rawBody).dueAt
                let dueAttr = parsedDue.isEmpty ? "" : " data-due=\"\(escapeHtml(parsedDue))\""
                out.append("<li data-checked=\"\(checked)\"\(dueAttr)>\(formatInline(rawBody))</li>")
                lineIdx += 1
                continue
            }

            if let groups = regexGroups(mdUlRegex, in: stripped) {
                if listMode != "ul" {
                    closeList()
                    out.append("<ul>")
                    listMode = "ul"
                }
                out.append("<li>\(formatInline(groups[1].trimmingCharacters(in: .whitespaces)))</li>")
                lineIdx += 1
                continue
            }

            if let groups = regexGroups(mdOlRegex, in: stripped) {
                if listMode != "ol" {
                    closeList()
                    out.append("<ol>")
                    listMode = "ol"
                }
                out.append("<li>\(formatInline(groups[1].trimmingCharacters(in: .whitespaces)))</li>")
                lineIdx += 1
                continue
            }

            if let groups = regexGroups(mdVoiceLineRegex, in: stripped) {
                closeList()
                let vid = escapeHtml(groups[2].trimmingCharacters(in: .whitespacesAndNewlines))
                out.append("<div class=\"rn-voice-block\" contenteditable=\"false\" data-voice-id=\"\(vid)\"></div>")
                lineIdx += 1
                continue
            }

            if let groups = regexGroups(mdDocLineRegex, in: stripped) {
                closeList()
                let did = escapeHtml(groups[2].trimmingCharacters(in: .whitespacesAndNewlines))
                out.append("<div class=\"rn-doc-block\" contenteditable=\"false\" data-doc-id=\"\(did)\"></div>")
                lineIdx += 1
                continue
            }

            if let groups = regexGroups(mdVideoLineRegex, in: stripped) {
                closeList()
                let vid = escapeHtml(groups[2].trimmingCharacters(in: .whitespacesAndNewlines))
                out.append("<div class=\"rn-video-block\" contenteditable=\"false\" data-video-id=\"\(vid)\"></div>")
                lineIdx += 1
                continue
            }

            if let groups = regexGroups(mdAssetLineRegex, in: stripped) {
                closeList()
                let parsed = parseImageAltMetaFull(groups[1])
                let altEsc = escapeHtml(parsed.alt)
                let aid = groups[2].lowercased()
                let isWrapped = (parsed.wrapMode == "left" || parsed.wrapMode == "right")
                let wrapAttr = isWrapped ? " data-wrap=\"\(parsed.wrapMode)\"" : ""
                var xAttr = ""
                var yAttr = ""
                if isWrapped {
                    if let xv = parsed.wrapXPct {
                        xAttr = " data-x=\"\(formatWrapTenths(xv))\""
                    } else if let yv = parsed.wrapYOffsetPt, yv > 0 {
                        let fallbackX = parsed.wrapMode == "right" ? Double(max(0, 100 - parsed.widthPercent)) : 0.0
                        xAttr = " data-x=\"\(formatWrapTenths(fallbackX))\""
                    }
                    if let yv = parsed.wrapYOffsetPt, yv > 0 {
                        yAttr = " data-y=\"\(yv)\""
                    }
                }
                out.append("<figure class=\"rn-image-block\" contenteditable=\"false\" data-asset-id=\"\(aid)\" data-width=\"\(parsed.widthPercent)\"\(wrapAttr)\(xAttr)\(yAttr)><img data-asset-id=\"\(aid)\" alt=\"\(altEsc)\" /></figure>")
                lineIdx += 1
                continue
            }

            if stripped.hasPrefix(">") {
                closeList()
                let quoteBody = String(stripped.drop(while: { $0 == ">" })).trimmingCharacters(in: .whitespaces)
                out.append("<blockquote>\(formatInline(quoteBody))</blockquote>")
                lineIdx += 1
                continue
            }

            if stripped.contains("|"),
               lineIdx + 1 < lines.count,
               let aligns = parseGfmTableAlignments(lines[lineIdx + 1]) {
                let headerCells = splitGfmTableRow(stripped)
                if !headerCells.isEmpty && headerCells.count == aligns.count {
                    closeList()
                    lineIdx += 2
                    let colCount = headerCells.count
                    var thead = "<thead><tr>"
                    for col in 0..<colCount {
                        let attr = aligns[col].map { " align=\"\($0)\"" } ?? ""
                        thead.append("<th\(attr)>\(formatInline(headerCells[col]))</th>")
                    }
                    thead.append("</tr></thead>")

                    var tbody = "<tbody>"
                    while lineIdx < lines.count {
                        let rowStripped = lines[lineIdx].trimmingCharacters(in: .whitespaces)
                        if rowStripped.isEmpty || rowStripped.hasPrefix("```") || !rowStripped.contains("|") {
                            break
                        }
                        let rowCells = splitGfmTableRow(rowStripped)
                        tbody.append("<tr>")
                        for col in 0..<colCount {
                            let val = col < rowCells.count ? rowCells[col] : ""
                            let attr = aligns[col].map { " align=\"\($0)\"" } ?? ""
                            tbody.append("<td\(attr)>\(formatInline(val))</td>")
                        }
                        tbody.append("</tr>")
                        lineIdx += 1
                    }
                    tbody.append("</tbody>")
                    out.append("<table>\(thead)\(tbody)</table>")
                    continue
                }
            }

            closeList()
            out.append("<p>\(formatInline(stripped))</p>")
            lineIdx += 1
        }

        if inCode {
            out.append("<pre><code>\(escapeHtml(codeLines.joined(separator: "\n")))</code></pre>")
        }
        closeList()
        let joined = out.joined()
        return joined.isEmpty ? "<p></p>" : joined
    }

    public static func parseWikiLinkInner(_ rawInner: String) -> (noteId: String, noteTitle: String)? {
        let trimmed = rawInner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let pipeIdx = trimmed.firstIndex(of: "|") {
            let rawId = String(trimmed[..<pipeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTitle = String(trimmed[trimmed.index(after: pipeIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let effTitle = rawTitle.isEmpty ? rawId : rawTitle
            guard !effTitle.isEmpty else { return nil }
            return (rawId, effTitle)
        }
        return ("", trimmed)
    }

    public static func formatWikiLinkMarkdown(noteId: String = "", noteTitle: String) -> String {
        let cleanId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = noteTitle
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "|", with: "·")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effTitle = cleanTitle.isEmpty ? (cleanId.isEmpty ? "未命名笔记" : cleanId) : cleanTitle
        if cleanId.isEmpty {
            return "[[\(effTitle)]]"
        }
        return "[[\(cleanId)|\(effTitle)]]"
    }

    public static func formatWikiLinkHtml(noteId: String = "", noteTitle: String) -> String {
        let cleanId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = noteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let effTitle = cleanTitle.isEmpty ? cleanId : cleanTitle
        return "<a class=\"rn-wikilink\" data-note-id=\"\(escapeHtml(cleanId))\" data-note-title=\"\(escapeHtml(effTitle))\">[[\(escapeHtml(effTitle))]]</a>"
    }

    internal static func convertHtmlWikiLinks(_ fragment: String) -> String {
        guard fragment.range(of: "rn-wikilink", options: .caseInsensitive) != nil else {
            return fragment
        }
        let matches = htmlWikiLinkTagRegex.matches(
            in: fragment,
            range: NSRange(fragment.startIndex..<fragment.endIndex, in: fragment)
        )
        guard !matches.isEmpty else { return fragment }
        var result = fragment
        for m in matches.reversed() where m.numberOfRanges >= 3 {
            let attrs = Range(m.range(at: 1), in: fragment).map { String(fragment[$0]) } ?? ""
            let innerHtml = Range(m.range(at: 2), in: fragment).map { String(fragment[$0]) } ?? ""
            let rawId = regexGroups(htmlDataNoteIdAttrRegex, in: attrs)
                .map { unescapeHtml($0[1]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let attrTitle = regexGroups(htmlDataNoteTitleAttrRegex, in: attrs)
                .map { unescapeHtml($0[1]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            var fallbackTitle = stripHtml(innerHtml).trimmingCharacters(in: .whitespacesAndNewlines)
            if fallbackTitle.hasPrefix("[[") && fallbackTitle.hasSuffix("]]") && fallbackTitle.count >= 4 {
                fallbackTitle = String(fallbackTitle.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let resolvedTitle = attrTitle.isEmpty ? fallbackTitle : attrTitle
            guard !resolvedTitle.isEmpty || !rawId.isEmpty else { continue }
            let mdToken = formatWikiLinkMarkdown(noteId: rawId, noteTitle: resolvedTitle)
            if let fullRange = Range(m.range(at: 0), in: result) {
                result.replaceSubrange(fullRange, with: escapeHtml(mdToken))
            }
        }
        return result
    }

    private static func inlineHtmlToMd(_ fragment: String) -> String {
        var s = convertHtmlWikiLinks(fragment)
        s = replaceDotAll("<(?:strong|b)[^>]*>(.*?)</(?:strong|b)>", in: s) { "**\($0[1])**" }
        s = replaceDotAll("<(?:em|i)[^>]*>(.*?)</(?:em|i)>", in: s) { "*\($0[1])*" }
        s = replaceDotAll("<code[^>]*>(.*?)</code>", in: s) { "`\($0[1])`" }
        s = replaceDotAll("<mark[^>]*>(.*?)</mark>", in: s) { "==\($0[1])==" }
        return unescapeHtml(regexReplace(htmlTagRegex, in: s, with: "")).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func htmlToMarkdown(_ htmlText: String) -> String {
        guard !htmlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        var s = htmlText.replacingOccurrences(of: "\r\n", with: "\n")

        var preBlocks: [String] = []
        s = replaceDotAll("<pre[^>]*><code[^>]*>(.*?)</code></pre>", in: s) { g in
            let inner = unescapeHtml(regexReplace(htmlTagRegex, in: g[1], with: ""))
            let idx = preBlocks.count
            preBlocks.append("\n```\n\(inner)\n```\n")
            return "\u{0000}RNPRE\(idx)\u{0000}"
        }
        if s.range(of: "rn-wrap-strut", options: .caseInsensitive) != nil {
            s = regexReplace(htmlWrapStrutRegex, in: s, with: "")
        }
        s = convertHtmlWikiLinks(s)
        s = replaceDotAll("<table[^>]*>(.*?)</table>", in: s) { g in
            convertHtmlTableToMarkdown(g[1])
        }
        for lvl in 1...3 {
            let prefix = String(repeating: "#", count: lvl)
            s = replaceDotAll("<h\(lvl)[^>]*>(.*?)</h\(lvl)>", in: s) { g in
                "\n\(prefix) \(stripHtml(g[1]))\n"
            }
        }
        s = replaceDotAll("<blockquote[^>]*>(.*?)</blockquote>", in: s) { g in
            "\n> \(stripHtml(g[1]))\n"
        }
        let liDueAttrRe = try! NSRegularExpression(pattern: #"\bdata-due=["']([^"']+)["']"#, options: [.caseInsensitive])
        let liCheckboxInputRe = try! NSRegularExpression(pattern: #"^\s*<input\b([^>]*\btype=["']checkbox["'][^>]*)>\s*"#, options: [.caseInsensitive])
        let liInputCheckedRe = try! NSRegularExpression(pattern: #"\bchecked\b"#, options: [.caseInsensitive])
        func appendHtmlDueIfMissing(_ bodyMd: String, liFullTag: String) -> String {
            guard let dueMatch = regexGroups(liDueAttrRe, in: liFullTag) else { return bodyMd }
            let normDue = TodoAggregator.normalizeDueString(unescapeHtml(dueMatch[1]))
            guard !normDue.isEmpty else { return bodyMd }
            if !TodoAggregator.extractInlineDue(from: bodyMd).dueAt.isEmpty {
                return bodyMd
            }
            return bodyMd.isEmpty ? "@\(normDue)" : "\(bodyMd) @\(normDue)"
        }
        s = replaceDotAll(#"<li[^>]*data-checked=["']true["'][^>]*>(.*?)</li>"#, in: s) { g in
            let strippedInput = regexReplace(liCheckboxInputRe, in: g[1], with: "")
            let bodyMd = appendHtmlDueIfMissing(inlineHtmlToMd(strippedInput), liFullTag: g[0])
            return "\n- [x] \(bodyMd)"
        }
        s = replaceDotAll(#"<li[^>]*data-checked=["']false["'][^>]*>(.*?)</li>"#, in: s) { g in
            let strippedInput = regexReplace(liCheckboxInputRe, in: g[1], with: "")
            let bodyMd = appendHtmlDueIfMissing(inlineHtmlToMd(strippedInput), liFullTag: g[0])
            return "\n- [ ] \(bodyMd)"
        }
        s = replaceDotAll("<li[^>]*>(.*?)</li>", in: s) { g in
            if let inputGroups = regexGroups(liCheckboxInputRe, in: g[1]) {
                let isChecked = liInputCheckedRe.firstMatch(
                    in: inputGroups[1],
                    range: NSRange(inputGroups[1].startIndex..<inputGroups[1].endIndex, in: inputGroups[1])
                ) != nil
                let rest = regexReplace(liCheckboxInputRe, in: g[1], with: "")
                let bodyMd = appendHtmlDueIfMissing(inlineHtmlToMd(rest), liFullTag: g[0])
                return "\n- [\(isChecked ? "x" : " ")] \(bodyMd)"
            }
            return "\n- \(inlineHtmlToMd(g[1]))"
        }
        s = replaceDotAll(#"<div[^>]*data-voice-id=["']([A-Za-z0-9_-]{1,96})["'][^>]*>.*?</div>"#, in: s) { g in
            "\n![语音](voice://\(g[1].trimmingCharacters(in: .whitespacesAndNewlines)))\n"
        }
        s = replaceDotAll(#"<div[^>]*data-doc-id=["']([A-Za-z0-9_-]{1,96})["'][^>]*>.*?</div>"#, in: s) { g in
            "\n![文档](doc://\(g[1].trimmingCharacters(in: .whitespacesAndNewlines)))\n"
        }
        s = replaceDotAll(#"<div[^>]*data-video-id=["']([A-Za-z0-9_-]{1,96})["'][^>]*>.*?</div>"#, in: s) { g in
            "\n![视频](video://\(g[1].trimmingCharacters(in: .whitespacesAndNewlines)))\n"
        }
        let figWidthRe = try! NSRegularExpression(pattern: #"data-width=["'](\d+)["']"#, options: [.caseInsensitive])
        let figWrapRe = try! NSRegularExpression(pattern: #"data-wrap=["'](none|left|right|around)["']"#, options: [.caseInsensitive])
        let figXRe = try! NSRegularExpression(pattern: #"data-x=["'](\d+(?:\.\d+)?)["']"#, options: [.caseInsensitive])
        let figYRe = try! NSRegularExpression(pattern: #"data-y=["'](\d+(?:\.\d+)?)["']"#, options: [.caseInsensitive])
        let figAltRe = try! NSRegularExpression(pattern: #"<img[^>]*\balt=["']([^"']*)["']"#, options: [.caseInsensitive])
        s = replaceDotAll(#"<figure[^>]*data-asset-id=["']([a-f0-9]{64})["'][^>]*>.*?</figure>"#, in: s) { g in
            let full = g[0]
            let aid = g[1].lowercased()
            let rawAlt = regexGroups(figAltRe, in: full).map { unescapeHtml($0[1]) } ?? "image"
            let parsed = parseImageAltMetaFull(rawAlt)
            let w = regexGroups(figWidthRe, in: full).flatMap { Int($0[1]) } ?? parsed.widthPercent
            let wr = regexGroups(figWrapRe, in: full).map { $0[1].lowercased() } ?? parsed.wrapMode
            let attrX = regexGroups(figXRe, in: full).flatMap { Double($0[1]) }
            let attrY = regexGroups(figYRe, in: full).flatMap { Double($0[1]) }.map { Int($0.rounded()) }
            let xVal = attrX ?? parsed.wrapXPct
            let yVal = attrY ?? parsed.wrapYOffsetPt
            return "\n![\(formatImageAltMeta("image", widthPercent: w, wrapMode: wr, wrapXPct: xVal, wrapYOffsetPt: yVal))](asset://\(aid))\n"
        }
        s = replaceDotAll(#"<img[^>]*data-asset-id=["']([a-f0-9]{64})["'][^>]*/?>"#, in: s) { g in
            "\n![image](asset://\(g[1].lowercased()))\n"
        }
        s = replaceDotAll("<p[^>]*>(.*?)</p>", in: s) { g in
            "\n\(inlineHtmlToMd(g[1]))\n"
        }
        s = replaceDotAll("<br\\s*/?>", in: s) { _ in "\n" }
        s = unescapeHtml(regexReplace(htmlTagRegex, in: s, with: ""))
        for (idx, preMd) in preBlocks.enumerated() {
            s = s.replacingOccurrences(of: "\u{0000}RNPRE\(idx)\u{0000}", with: preMd)
        }

        var cleaned: [String] = []
        var blanks = 0
        for rawLn in s.components(separatedBy: "\n") {
            let ln = rawLn.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            if ln.trimmingCharacters(in: .whitespaces).isEmpty {
                blanks += 1
                if blanks <= 1 && !cleaned.isEmpty {
                    cleaned.append("")
                }
            } else {
                blanks = 0
                cleaned.append(ln)
            }
        }
        return cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Search & Excerpt & Markdown Export

    public static func extractSearchAndExcerpt(_ note: Note) -> (searchText: String, excerpt: String) {
        NoteBlockRegistry.shared.extractSearchAndExcerpt(for: note)
    }

    public static func makeNoteSummary(note: Note, prevOcrText: String = "", fallbackSortOrder: Double = 0.0) -> NoteSummary {
        let isLocked = note.noteLock?.enabled == true
        let (rawSearchText, rawExcerpt) = extractSearchAndExcerpt(note)
        let sm = normalizeSyncMeta(note.syncMeta, note: note)
        let (badge, peers, autoPush) = summarizeSyncMeta(sm)
        let effSort = note.sortOrder.isFinite ? note.sortOrder : fallbackSortOrder
        let effOcr = prevOcrText.isEmpty ? sm.ocrText : prevOcrText
        let maskedSearchText = ([note.title] + note.tags)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return NoteSummary(
            id: note.id,
            type: note.type,
            title: note.title,
            notebookId: note.notebookId,
            tags: note.tags,
            pinned: note.pinned,
            favorite: note.favorite,
            trashed: note.trashed,
            trashedAt: note.trashed ? note.trashedAt : nil,
            createdAt: note.createdAt.isEmpty ? utcNowIso() : note.createdAt,
            updatedAt: note.updatedAt.isEmpty ? utcNowIso() : note.updatedAt,
            sortOrder: effSort,
            rev: sm.rev,
            syncBadge: badge,
            syncedPeers: peers,
            autoPush: autoPush,
            excerpt: isLocked ? "已加锁" : rawExcerpt,
            searchText: isLocked ? maskedSearchText : rawSearchText,
            ocrText: isLocked ? "" : String(effOcr.prefix(4000)),
            noteLocked: isLocked,
            noteLockBiometric: isLocked ? (note.noteLock?.biometricAllowed ?? false) : false,
            spaceOwnerId: note.spaceOwnerId,
            spaceSourceNoteId: note.spaceSourceNoteId
        )
    }

    public static func stripLegacyDiagramFooterMarkdown(_ markdown: String) -> String {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        return regexReplace(mdLinkedDiagramFooterRegex, in: markdown, with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func extractLinkedDiagrams(content: [String: JSONValue]) -> [LinkedDiagramEmbed] {
        guard let arr = content["embeds"]?.arrayValue else { return [] }
        var out: [LinkedDiagramEmbed] = []
        for (idx, item) in arr.enumerated() {
            guard let obj = item.objectValue else { continue }
            let srcId = (obj["sourceNoteId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !srcId.isEmpty, srcId.lowercased() != "undefined", isValidSafeId(srcId) else { continue }
            let rawType = (obj["type"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let dtype = validDiagramEmbedTypes.contains(rawType) ? rawType : "sketch"
            let eid = (obj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (obj["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawAid = (obj["assetId"]?.stringValue ?? obj["snapshotAssetId"]?.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cleanAid = isValidAssetId(rawAid) ? rawAid : ""
            let updatedAt = (obj["updatedAt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(
                LinkedDiagramEmbed(
                    id: eid.isEmpty ? "emb-\(idx)-\(srcId)" : eid,
                    sourceNoteId: srcId,
                    type: dtype,
                    title: title.isEmpty ? "未命名图示" : title,
                    assetId: cleanAid,
                    updatedAt: updatedAt
                )
            )
        }
        return out
    }

    public static func sanitizeTextNoteContent(_ content: [String: JSONValue]) -> [String: JSONValue] {
        let rawMd = content["markdown"]?.stringValue ?? ""
        let rawHtml = content["html"]?.stringValue ?? ""
        var cleanMd = stripLegacyDiagramFooterMarkdown(rawMd)
        var cleanHtml = rawHtml.isEmpty ? "" : regexReplace(htmlLinkedDiagramFooterRegex, in: rawHtml, with: "")

        var hadInvalidEmbed = false
        var validDiagrams: [JSONValue] = []
        if let embeds = content["embeds"]?.arrayValue {
            var combinedLc = "\(cleanHtml)\n\(cleanMd)".lowercased()
            for item in embeds {
                guard var obj = item.objectValue else {
                    hadInvalidEmbed = true
                    continue
                }
                let srcId = (obj["sourceNoteId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !srcId.isEmpty, srcId.lowercased() != "undefined", isValidSafeId(srcId) {
                    let rawType = (obj["type"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    obj["sourceNoteId"] = .string(srcId)
                    obj["type"] = .string(validDiagramEmbedTypes.contains(rawType) ? rawType : "sketch")
                    validDiagrams.append(.object(obj))
                } else {
                    hadInvalidEmbed = true
                    let aid = (obj["assetId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if isValidAssetId(aid), !combinedLc.contains(aid) {
                        cleanMd = cleanMd.isEmpty ? "![图片](asset://\(aid))" : "\(cleanMd)\n\n![图片](asset://\(aid))"
                        let fig = "<figure class=\"rn-image-block\" contenteditable=\"false\" data-asset-id=\"\(aid)\" data-width=\"100\"><img data-asset-id=\"\(aid)\" alt=\"图片\" /></figure>"
                        cleanHtml = cleanHtml.isEmpty ? fig : "\(cleanHtml)\(fig)"
                        combinedLc += "\n\(aid)"
                    }
                }
            }
        }

        let rawMdTrimmed = rawMd.trimmingCharacters(in: .whitespacesAndNewlines)
        let mdChanged = (!rawMd.isEmpty && cleanMd != rawMdTrimmed) || (rawMd.isEmpty && !cleanMd.isEmpty)
        let htmlChanged = cleanHtml != rawHtml
        if !hadInvalidEmbed && !mdChanged && !htmlChanged {
            return content
        }

        var out = content
        if mdChanged {
            out["markdown"] = .string((rawMd.hasSuffix("\n") && !cleanMd.isEmpty) ? "\(cleanMd)\n" : cleanMd)
        }
        if htmlChanged {
            let fallbackHtml = cleanMd.isEmpty ? "<p></p>" : markdownToHtml(cleanMd)
            out["html"] = .string(cleanHtml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallbackHtml : cleanHtml)
        }
        if hadInvalidEmbed {
            out["embeds"] = .array(validDiagrams)
        }
        return out
    }

    public static func extractTextEmbeds(content: [String: JSONValue], markdown: String) -> [TextEmbedItem] {
        var result: [TextEmbedItem] = []
        var seen = Set<String>()

        if let embeds = content["embeds"]?.arrayValue {
            for emb in embeds {
                let srcId = (emb["sourceNoteId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !srcId.isEmpty && srcId.lowercased() != "undefined" {
                    continue
                }
                if let aid = emb["assetId"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   isValidAssetId(aid), seen.insert(aid).inserted {
                    let mime = emb["mime"]?.stringValue ?? "image/jpeg"
                    let name = emb["name"]?.stringValue ?? "image"
                    result.append(TextEmbedItem(assetId: aid, mime: mime, name: name))
                }
            }
        }

        let html = content["html"]?.stringValue ?? ""
        let combined = "\(html)\n\(markdown)"
        let matches = textAssetRefRegex.matches(in: combined, range: NSRange(combined.startIndex..<combined.endIndex, in: combined))
        for m in matches {
            if let r = Range(m.range(at: 1), in: combined) {
                let aid = combined[r].lowercased()
                if isValidAssetId(aid), seen.insert(aid).inserted {
                    result.append(TextEmbedItem(assetId: aid, mime: "image/jpeg", name: "image"))
                }
            }
        }
        return result
    }

    public static func parseBodyBlocks(
        markdown: String,
        knownAssetIds: [String] = [],
        knownVoiceIds: [String] = [],
        knownDocIds: [String] = [],
        knownVideoIds: [String] = []
    ) -> [NoteBodyBlock] {
        let norm = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let ns = norm as NSString
        let matches = mdInlineMediaBlockRegex.matches(in: norm, range: NSRange(location: 0, length: ns.length))
        var referenced = Set<String>()
        var referencedVoice = Set<String>()
        var referencedDoc = Set<String>()
        var referencedVideo = Set<String>()
        var out: [NoteBodyBlock] = []

        if matches.isEmpty {
            var extras: [String] = []
            var seenExtras = Set<String>()
            for raw in knownAssetIds {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !clean.isEmpty, seenExtras.insert(clean).inserted {
                    extras.append(clean)
                }
            }
            var voiceExtras: [String] = []
            var seenVoiceExtras = Set<String>()
            for raw in knownVoiceIds {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty, seenVoiceExtras.insert(clean).inserted {
                    voiceExtras.append(clean)
                }
            }
            var docExtras: [String] = []
            var seenDocExtras = Set<String>()
            for raw in knownDocIds {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty, seenDocExtras.insert(clean).inserted {
                    docExtras.append(clean)
                }
            }
            var videoExtras: [String] = []
            var seenVideoExtras = Set<String>()
            for raw in knownVideoIds {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty, seenVideoExtras.insert(clean).inserted {
                    videoExtras.append(clean)
                }
            }
            if extras.isEmpty && voiceExtras.isEmpty && docExtras.isEmpty && videoExtras.isEmpty {
                return [.text(norm)]
            }
            let lead = norm.hasSuffix("\n") ? String(norm.dropLast()) : norm
            out.append(.text(lead))
            for aid in extras {
                out.append(.image(assetId: aid, alt: "图片"))
                out.append(.text(""))
            }
            for vid in voiceExtras {
                out.append(.voice(voiceId: vid))
                out.append(.text(""))
            }
            for did in docExtras {
                out.append(.doc(docId: did))
                out.append(.text(""))
            }
            for vAtId in videoExtras {
                out.append(.video(videoId: vAtId))
                out.append(.text(""))
            }
            return out
        }

        var cursor = 0
        for (idx, m) in matches.enumerated() where m.numberOfRanges >= 4 {
            let sliceRange = NSRange(location: cursor, length: max(0, m.range.location - cursor))
            var rawSlice = ns.substring(with: sliceRange)
            if idx > 0 && rawSlice.hasPrefix("\n") {
                rawSlice.removeFirst()
            }
            if rawSlice.hasSuffix("\n") {
                rawSlice.removeLast()
            }
            out.append(.text(rawSlice))

            let scheme = ns.substring(with: m.range(at: 2)).lowercased()
            if scheme == "voice" {
                let vid = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
                referencedVoice.insert(vid)
                out.append(.voice(voiceId: vid))
            } else if scheme == "doc" {
                let did = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
                referencedDoc.insert(did)
                out.append(.doc(docId: did))
            } else if scheme == "video" {
                let vAtId = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
                referencedVideo.insert(vAtId)
                out.append(.video(videoId: vAtId))
            } else {
                let rawAlt = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let parsed = parseImageAltMetaFull(rawAlt)
                let aid = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                referenced.insert(aid)
                out.append(
                    .image(
                        assetId: aid,
                        alt: parsed.alt,
                        widthPercent: parsed.widthPercent,
                        wrapMode: parsed.wrapMode,
                        wrapXPct: parsed.wrapXPct,
                        wrapYOffsetPt: parsed.wrapYOffsetPt
                    )
                )
            }
            cursor = m.range.location + m.range.length
        }

        var tail = cursor < ns.length ? ns.substring(from: cursor) : ""
        if tail.hasPrefix("\n") {
            tail.removeFirst()
        }
        out.append(.text(tail))

        for raw in knownAssetIds {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty, referenced.insert(clean).inserted {
                out.append(.image(assetId: clean, alt: "图片"))
                out.append(.text(""))
            }
        }
        for rawVid in knownVoiceIds {
            let cleanVid = rawVid.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanVid.isEmpty, referencedVoice.insert(cleanVid).inserted {
                out.append(.voice(voiceId: cleanVid))
                out.append(.text(""))
            }
        }
        for rawDid in knownDocIds {
            let cleanDid = rawDid.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanDid.isEmpty, referencedDoc.insert(cleanDid).inserted {
                out.append(.doc(docId: cleanDid))
                out.append(.text(""))
            }
        }
        for rawVideoId in knownVideoIds {
            let cleanVideoId = rawVideoId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanVideoId.isEmpty, referencedVideo.insert(cleanVideoId).inserted {
                out.append(.video(videoId: cleanVideoId))
                out.append(.text(""))
            }
        }
        return out
    }

    public static func serializeBodyBlocks(_ blocks: [NoteBodyBlock]) -> String {
        guard !blocks.isEmpty else { return "" }
        let hasMedia = blocks.contains {
            switch $0 {
            case .image, .voice, .doc, .video: return true
            case .text: return false
            }
        }
        if !hasMedia {
            return blocks.compactMap {
                if case .text(let t) = $0 { return t }
                return nil
            }.joined(separator: "\n")
        }
        var parts: [String] = []
        parts.reserveCapacity(blocks.count)
        for b in blocks {
            switch b {
            case .text(let t):
                if !t.isEmpty {
                    parts.append(t)
                }
            case .image(let aid, let alt, let w, let wr, let xPct, let yOff):
                let cleanAid = aid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !cleanAid.isEmpty {
                    let formattedAlt = formatImageAltMeta(
                        alt,
                        widthPercent: w,
                        wrapMode: wr,
                        wrapXPct: xPct,
                        wrapYOffsetPt: yOff
                    )
                    parts.append("![\(formattedAlt)](asset://\(cleanAid))")
                }
            case .voice(let vid):
                let cleanVid = vid.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanVid.isEmpty {
                    parts.append("![语音](voice://\(cleanVid))")
                }
            case .doc(let did):
                let cleanDid = did.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanDid.isEmpty {
                    parts.append("![文档](doc://\(cleanDid))")
                }
            case .video(let videoId):
                let cleanVideoId = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanVideoId.isEmpty {
                    parts.append("![视频](video://\(cleanVideoId))")
                }
            }
        }
        return parts.joined(separator: "\n")
    }

    public static func countVisibleBodyChars(_ blocks: [NoteBodyBlock]) -> Int {
        var total = 0
        for b in blocks {
            if case .text(let t) = b {
                for scalar in t.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    total += 1
                }
            }
        }
        return total
    }

    public static func exportNoteAsMarkdown(_ note: Note) -> String {
        var lines: [String] = ["# \(note.title)"]
        if !note.tags.isEmpty {
            lines.append("标签：\(note.tags.map { "#\($0)" }.joined(separator: " "))")
        }
        lines.append("")

        switch note.type {
        case "text":
            let sanitized = sanitizeTextNoteContent(note.content)
            let md = sanitized["markdown"]?.stringValue ?? ""
            let html = sanitized["html"]?.stringValue ?? ""
            let baseMd = stripLegacyDiagramFooterMarkdown(!md.isEmpty ? md : htmlToMarkdown(html))

            let docList = parseTextDocAttachments(sanitized)
            var docMap: [String: DocAttachmentData] = [:]
            for doc in docList { docMap[doc.id] = doc }

            let voiceList = parseTextVoiceClips(sanitized)
            var voiceMap: [String: VoiceClipData] = [:]
            for vc in voiceList { voiceMap[vc.id] = vc }

            let videoList = parseTextVideoAttachments(sanitized)
            var videoMap: [String: VideoAttachmentItem] = [:]
            for vid in videoList { videoMap[vid.id] = vid }

            let diagrams = extractLinkedDiagrams(content: sanitized)

            func renderDocQuote(_ doc: DocAttachmentData?, fallback: String = "附件") -> String {
                guard let doc else {
                    let clean = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
                    return "> **[文档]** \(clean.isEmpty ? "附件" : clean)"
                }
                return "> **[文档]** \(doc.fileName)"
            }

            func renderVideoQuote(_ vid: VideoAttachmentItem?, fallback: String = "视频") -> String {
                guard let vid else {
                    let clean = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
                    return "> **[视频]** \(clean.isEmpty ? "视频" : clean)"
                }
                let name = vid.fileName.isEmpty ? "视频" : vid.fileName
                var vLines: [String] = ["> **[视频]** \(name)（\(formatAudioDurationMs(vid.durationMs))）"]
                for m in vid.markers {
                    let txt = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !txt.isEmpty {
                        vLines.append("> - [\(formatAudioDurationMs(m.timeMs))] \(txt)")
                    }
                }
                let tx = vid.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tx.isEmpty {
                    for ln in tx.components(separatedBy: "\n") {
                        vLines.append("> \(ln)")
                    }
                }
                return vLines.joined(separator: "\n")
            }

            func renderVoiceQuote(_ vc: VoiceClipData?, fallback: String = "语音片段") -> String {
                guard let vc else {
                    let clean = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
                    return "> **[语音]** \(clean.isEmpty ? "语音片段" : clean)"
                }
                let rawTitle = vc.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = rawTitle.isEmpty ? "语音片段" : rawTitle
                var vLines: [String] = ["> **[语音]** \(title)（\(formatAudioDurationMs(vc.durationMs))）"]
                let memo = vc.summaryNote.trimmingCharacters(in: .whitespacesAndNewlines)
                if !memo.isEmpty {
                    for ln in memo.components(separatedBy: "\n") {
                        vLines.append("> 备注：\(ln)")
                    }
                }
                for ann in vc.annotations {
                    let txt = ann.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !txt.isEmpty {
                        vLines.append("> - [\(formatAudioDurationMs(ann.timestampMs))] \(txt)")
                    }
                }
                let tx = vc.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tx.isEmpty {
                    for ln in tx.components(separatedBy: "\n") {
                        vLines.append("> \(ln)")
                    }
                }
                if let tr = vc.translation {
                    let trText = tr.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trText.isEmpty {
                        vLines.append("> 译文 (\(tr.targetLang))：\(trText)")
                    }
                }
                return vLines.joined(separator: "\n")
            }

            var referencedDocIds = Set<String>()
            var referencedVoiceIds = Set<String>()
            var referencedVideoIds = Set<String>()
            var expandedMd = baseMd
            let matches = mdInlineMediaBlockRegex.matches(
                in: baseMd,
                range: NSRange(baseMd.startIndex..<baseMd.endIndex, in: baseMd)
            )
            for m in matches.reversed() where m.numberOfRanges >= 4 {
                guard let fullRange = Range(m.range(at: 0), in: expandedMd),
                      let altRange = Range(m.range(at: 1), in: baseMd),
                      let schemeRange = Range(m.range(at: 2), in: baseMd),
                      let idRange = Range(m.range(at: 3), in: baseMd) else {
                    continue
                }
                let scheme = baseMd[schemeRange].lowercased()
                let refId = String(baseMd[idRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawAlt = String(baseMd[altRange])
                let replacement: String?
                if scheme == "doc" {
                    referencedDocIds.insert(refId)
                    replacement = renderDocQuote(docMap[refId], fallback: rawAlt)
                } else if scheme == "voice" {
                    referencedVoiceIds.insert(refId)
                    replacement = renderVoiceQuote(voiceMap[refId], fallback: rawAlt)
                } else if scheme == "video" {
                    referencedVideoIds.insert(refId)
                    replacement = renderVideoQuote(videoMap[refId], fallback: rawAlt)
                } else {
                    replacement = nil
                }
                if let rep = replacement {
                    let needsLeadNl = fullRange.lowerBound > expandedMd.startIndex
                        && expandedMd[expandedMd.index(before: fullRange.lowerBound)] != "\n"
                    let needsTrailNl = fullRange.upperBound < expandedMd.endIndex
                        && expandedMd[fullRange.upperBound] != "\n"
                    let padded = "\(needsLeadNl ? "\n" : "")\(rep)\(needsTrailNl ? "\n" : "")"
                    expandedMd.replaceSubrange(fullRange, with: padded)
                }
            }

            var bodyBlocks: [String] = []
            if !expandedMd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                bodyBlocks.append(expandedMd.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            for doc in docList where !referencedDocIds.contains(doc.id) {
                bodyBlocks.append(renderDocQuote(doc))
            }
            for vc in voiceList where !referencedVoiceIds.contains(vc.id) {
                bodyBlocks.append(renderVoiceQuote(vc))
            }
            for vid in videoList where !referencedVideoIds.contains(vid.id) {
                bodyBlocks.append(renderVideoQuote(vid))
            }
            if !diagrams.isEmpty {
                var diagLines: [String] = ["## 关联图示", ""]
                for diag in diagrams {
                    let typeLabel: String
                    switch diag.type {
                    case "mindmap": typeLabel = "思维导图"
                    case "topology": typeLabel = "网络拓扑"
                    default: typeLabel = "涂鸦画板"
                    }
                    diagLines.append("- \(diag.title)（\(typeLabel)）")
                }
                bodyBlocks.append(diagLines.joined(separator: "\n"))
            }
            lines.append(bodyBlocks.joined(separator: "\n\n"))
        case "mindmap":
            let rootId = note.content["rootId"]?.stringValue ?? "root"
            let nodesObj = note.content["nodes"]?.objectValue ?? [:]
            func walk(_ id: String, depth: Int) {
                guard let node = nodesObj[id]?.objectValue else { return }
                let text = node["text"]?.stringValue ?? ""
                let indent = String(repeating: "  ", count: depth)
                lines.append("\(indent)- \(text)")
                let children = nodesObj.values.compactMap { $0.objectValue }.filter { $0["parentId"]?.stringValue == id }
                    .sorted { ($0["order"]?.intValue ?? 0) < ($1["order"]?.intValue ?? 0) }
                for child in children {
                    if let cid = child["id"]?.stringValue {
                        walk(cid, depth: depth + 1)
                    }
                }
            }
            walk(rootId, depth: 0)
        case "topology":
            let nodes = note.content["nodes"]?.arrayValue ?? []
            for n in nodes {
                let name = n["name"]?.stringValue ?? "设备"
                let ip = n["ip"]?.stringValue ?? ""
                let role = n["role"]?.stringValue ?? ""
                let detail = [ip, role].filter { !$0.isEmpty }.joined(separator: " · ")
                lines.append("- **\(name)**\(detail.isEmpty ? "" : "（\(detail)）")")
            }
        case "sketch":
            let (_, excerpt) = extractSearchAndExcerpt(note)
            lines.append(excerpt)
        case "voice":
            let vData = parseVoiceNoteContent(note.content)
            lines.append("- 时长：\(formatAudioDurationMs(vData.durationMs))（\(vData.segments.count) 段录音）")
            if !vData.summaryNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("\n## 备注\n\n\(vData.summaryNote.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if !vData.annotations.isEmpty {
                lines.append("\n## 时间点批注\n")
                for ann in vData.annotations {
                    lines.append("- **[\(formatAudioDurationMs(ann.timestampMs))]** \(ann.text)")
                }
            }
            if !vData.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("\n## 语音转写\n\n\(vData.transcript.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            if let tr = vData.translation, !tr.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("\n## 译文 (\(tr.targetLang))\n\n\(tr.text.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        default:
            if let customBody = NoteBlockRegistry.shared.exportMarkdownBody(for: note), !customBody.isEmpty {
                lines.append(customBody)
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    // MARK: - Regex Helpers

    private static func regexReplace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func regexGroups(_ regex: NSRegularExpression, in text: String) -> [String]? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = regex.firstMatch(in: text, range: range) else { return nil }
        var out: [String] = []
        for idx in 0..<m.numberOfRanges {
            let r = m.range(at: idx)
            if let sr = Range(r, in: text) {
                out.append(String(text[sr]))
            } else {
                out.append("")
            }
        }
        return out
    }

    private static func replaceDotAll(_ pattern: String, in text: String, transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return text
        }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
        guard !matches.isEmpty else { return text }
        var result = text
        for m in matches.reversed() {
            var groups: [String] = []
            for idx in 0..<m.numberOfRanges {
                let r = m.range(at: idx)
                if let sr = Range(r, in: text) {
                    groups.append(String(text[sr]))
                } else {
                    groups.append("")
                }
            }
            if let fullRange = Range(m.range(at: 0), in: result) {
                result.replaceSubrange(fullRange, with: transform(groups))
            }
        }
        return result
    }

    // MARK: - GFM Pipe-Table Helpers

    internal static func splitGfmTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("|") {
            s.removeFirst()
        }
        if s.hasSuffix("|") {
            var trailingSlashes = 0
            var idx = s.index(before: s.endIndex)
            while idx > s.startIndex {
                let prev = s.index(before: idx)
                if s[prev] == "\\" {
                    trailingSlashes += 1
                    idx = prev
                } else {
                    break
                }
            }
            if trailingSlashes % 2 == 0 {
                s.removeLast()
            }
        }

        var cells: [String] = []
        var cur = ""
        let chars = Array(s)
        var i = 0
        var wikiDepth = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && i + 1 < chars.count && chars[i + 1] == "|" {
                cur.append("|")
                i += 2
                continue
            }
            if ch == "[" && i + 1 < chars.count && chars[i + 1] == "[" {
                wikiDepth += 1
                cur.append("[[")
                i += 2
                continue
            }
            if ch == "]" && i + 1 < chars.count && chars[i + 1] == "]" && wikiDepth > 0 {
                wikiDepth -= 1
                cur.append("]]")
                i += 2
                continue
            }
            if ch == "|" && wikiDepth == 0 {
                let cleaned = regexReplace(wsRegex, in: cur, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                cells.append(cleaned)
                cur = ""
                i += 1
                continue
            }
            cur.append(ch)
            i += 1
        }
        let cleanedLast = regexReplace(wsRegex, in: cur, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        cells.append(cleanedLast)
        return cells
    }

    internal static func parseGfmTableAlignments(_ delimLine: String) -> [String?]? {
        let trimmed = delimLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("|") else { return nil }
        let cells = splitGfmTableRow(trimmed)
        guard !cells.isEmpty else { return nil }

        var aligns: [String?] = []
        aligns.reserveCapacity(cells.count)
        for raw in cells {
            let c = raw.trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty else { return nil }
            let left = c.hasPrefix(":")
            let right = c.hasSuffix(":")
            var core = c
            if left { core.removeFirst() }
            if right && !core.isEmpty { core.removeLast() }
            guard core.count >= 1 && core.allSatisfy({ $0 == "-" }) else { return nil }
            if left && right {
                aligns.append("center")
            } else if right {
                aligns.append("right")
            } else if left {
                aligns.append("left")
            } else {
                aligns.append(nil)
            }
        }
        return aligns
    }

    private static let htmlTrRegex = try! NSRegularExpression(pattern: "<tr[^>]*>(.*?)</tr>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let htmlCellRegex = try! NSRegularExpression(pattern: "<(th|td)([^>]*)>(.*?)</(?:th|td)>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let htmlAlignAttrRegex = try! NSRegularExpression(pattern: #"(?:align=["']|text-align\s*:\s*)(left|center|right)"#, options: [.caseInsensitive])

    private static func convertHtmlTableToMarkdown(_ tableInner: String) -> String {
        let trMatches = htmlTrRegex.matches(in: tableInner, range: NSRange(tableInner.startIndex..<tableInner.endIndex, in: tableInner))
        guard !trMatches.isEmpty else { return "" }

        var parsedRows: [[(text: String, align: String?)]] = []
        for trm in trMatches {
            guard let trRange = Range(trm.range(at: 1), in: tableInner) else { continue }
            let rowHtml = String(tableInner[trRange])
            let cellMatches = htmlCellRegex.matches(in: rowHtml, range: NSRange(rowHtml.startIndex..<rowHtml.endIndex, in: rowHtml))
            guard !cellMatches.isEmpty else { continue }

            var rowCells: [(text: String, align: String?)] = []
            for cm in cellMatches {
                let attrs = Range(cm.range(at: 2), in: rowHtml).map { String(rowHtml[$0]) } ?? ""
                let rawBody = Range(cm.range(at: 3), in: rowHtml).map { String(rowHtml[$0]) } ?? ""
                let brNormalized = replaceDotAll("<br\\s*/?>", in: rawBody) { _ in " " }
                let inlineMd = inlineHtmlToMd(brNormalized)
                let collapsed = regexReplace(wsRegex, in: inlineMd, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                let pipeEscaped = escapePipesOutsideWikiLinks(collapsed)

                var cellAlign: String?
                if let am = htmlAlignAttrRegex.firstMatch(in: attrs, range: NSRange(attrs.startIndex..<attrs.endIndex, in: attrs)),
                   let ar = Range(am.range(at: 1), in: attrs) {
                    cellAlign = attrs[ar].lowercased()
                }
                rowCells.append((pipeEscaped, cellAlign))
            }
            parsedRows.append(rowCells)
        }

        guard let headerRow = parsedRows.first, !headerRow.isEmpty else { return "" }
        let colCount = headerRow.count
        let headerLine = "| " + headerRow.map(\.text).joined(separator: " | ") + " |"
        let delimCells: [String] = (0..<colCount).map { col in
            switch headerRow[col].align {
            case "center": return ":---:"
            case "right": return "---:"
            case "left": return ":---"
            default: return "---"
            }
        }
        let delimLine = "| " + delimCells.joined(separator: " | ") + " |"

        var outLines: [String] = [headerLine, delimLine]
        for bodyRow in parsedRows.dropFirst() {
            let cells: [String] = (0..<colCount).map { col in
                col < bodyRow.count ? bodyRow[col].text : ""
            }
            outLines.append("| " + cells.joined(separator: " | ") + " |")
        }
        return "\n" + outLines.joined(separator: "\n") + "\n"
    }

    private static func escapePipesOutsideWikiLinks(_ text: String) -> String {
        guard text.contains("|") else { return text }
        let chars = Array(text)
        var out = ""
        out.reserveCapacity(chars.count + 4)
        var i = 0
        var wikiDepth = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "[" && i + 1 < chars.count && chars[i + 1] == "[" {
                wikiDepth += 1
                out.append("[[")
                i += 2
                continue
            }
            if ch == "]" && i + 1 < chars.count && chars[i + 1] == "]" && wikiDepth > 0 {
                wikiDepth -= 1
                out.append("]]")
                i += 2
                continue
            }
            if ch == "|" && wikiDepth == 0 {
                out.append("\\|")
            } else {
                out.append(ch)
            }
            i += 1
        }
        return out
    }
}
