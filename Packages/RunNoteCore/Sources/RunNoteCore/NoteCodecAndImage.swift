import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum NoteCodec {
    internal static let safeIdRegex = try! NSRegularExpression(pattern: "^[A-Za-z0-9_-]{1,96}$")
    internal static let assetIdRegex = try! NSRegularExpression(pattern: "^[a-f0-9]{64}$", options: [.caseInsensitive])
    internal static let assetHexScanRegex = try! NSRegularExpression(pattern: "[a-f0-9]{64}", options: [.caseInsensitive])
    private static let htmlTagRegex = try! NSRegularExpression(pattern: "<[^>]+>")
    private static let wsRegex = try! NSRegularExpression(pattern: "\\s+")
    private static let textAssetRefRegex = try! NSRegularExpression(pattern: #"(?:data-asset-id=["']|asset://)([a-f0-9]{64})"#, options: [.caseInsensitive])
    private static let mdAssetLineRegex = try! NSRegularExpression(pattern: "^!\\[([^\\]]*)\\]\\(asset://([a-fA-F0-9]{64})\\)$")
    private static let mdInlineAssetImgRegex = try! NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(asset://[a-f0-9]{64}\\)", options: [.caseInsensitive])
    private static let mdHeadingRegex = try! NSRegularExpression(pattern: "^(#{1,3})\\s+(.*)$")
    private static let mdChecklistRegex = try! NSRegularExpression(pattern: "^[-*]\\s+\\[([ xX])\\]\\s*(.*)$")
    private static let mdUlRegex = try! NSRegularExpression(pattern: "^[-*+]\\s+(.*)$")
    private static let mdOlRegex = try! NSRegularExpression(pattern: "^\\d+\\.\\s+(.*)$")

    public static func utcNowIso() -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        return fmt.string(from: Date())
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
        switch type {
        case "sketch": return "未命名涂鸦画板"
        case "mindmap": return "未命名思维导图"
        case "topology": return "未命名网络拓扑"
        default: return "未命名图文笔记"
        }
    }

    public static func defaultContent(forType type: String) -> [String: JSONValue] {
        switch type {
        case "sketch":
            return [
                "background": .string("dot"),
                "viewport": .object(["x": .int(0), "y": .int(0), "zoom": .int(1)]),
                "strokes": .array([]),
                "shapes": .array([]),
            ]
        case "mindmap":
            return [
                "layout": .string("balanced"),
                "viewport": .object(["x": .int(0), "y": .int(0), "zoom": .int(1)]),
                "rootId": .string("root"),
                "nodes": .object([
                    "root": .object([
                        "id": .string("root"),
                        "parentId": .null,
                        "text": .string("中心主题"),
                        "color": .string("#4B8B78"),
                        "collapsed": .bool(false),
                        "order": .int(0),
                    ]),
                    "n1": .object([
                        "id": .string("n1"),
                        "parentId": .string("root"),
                        "text": .string("分支想法一"),
                        "color": .string("#4E7FA8"),
                        "collapsed": .bool(false),
                        "order": .int(0),
                    ]),
                    "n2": .object([
                        "id": .string("n2"),
                        "parentId": .string("root"),
                        "text": .string("分支想法二"),
                        "color": .string("#C88A52"),
                        "collapsed": .bool(false),
                        "order": .int(1),
                    ]),
                ]),
            ]
        case "topology":
            return [
                "gridSnap": .bool(true),
                "showGrid": .bool(true),
                "viewport": .object(["x": .int(0), "y": .int(0), "zoom": .int(1)]),
                "groups": .array([]),
                "nodes": .array([]),
                "links": .array([]),
            ]
        default:
            return [
                "html": .string("<p></p>"),
                "markdown": .string(""),
                "embeds": .array([]),
            ]
        }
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
        let payload: JSONValue = .object([
            "content": nfcContent,
            "tags": .array(sortedTags.map { JSONValue.string($0) }),
            "title": .string(cleanTitle),
            "type": .string(note.type.isEmpty ? "text" : note.type),
        ])
        return CanonicalJSON.encode(payload, sortKeys: true)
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
                autoPush: info.autoPush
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
        let noTags = regexReplace(htmlTagRegex, in: markup, with: " ")
        let unescaped = unescapeHtml(noTags)
        return regexReplace(wsRegex, in: unescaped, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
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
            var esc = escapeHtml(text)
            esc = esc.replacingOccurrences(of: "`([^`]+)`", with: "<code>$1</code>", options: .regularExpression)
            esc = esc.replacingOccurrences(of: "\\*\\*([^*]+)\\*\\*", with: "<strong>$1</strong>", options: .regularExpression)
            esc = esc.replacingOccurrences(of: "(?<!\\*)\\*([^*]+)\\*(?!\\*)", with: "<em>$1</em>", options: .regularExpression)
            esc = esc.replacingOccurrences(of: "==([^=]+)==", with: "<mark>$1</mark>", options: .regularExpression)
            return esc
        }

        for rawLine in lines {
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
                continue
            }
            if inCode {
                codeLines.append(rawLine)
                continue
            }
            if stripped.isEmpty {
                closeList()
                continue
            }

            if let groups = regexGroups(mdHeadingRegex, in: stripped) {
                closeList()
                let lvl = groups[1].count
                out.append("<h\(lvl)>\(formatInline(groups[2].trimmingCharacters(in: .whitespaces)))</h\(lvl)>")
                continue
            }

            if let groups = regexGroups(mdChecklistRegex, in: stripped) {
                if listMode != "checklist" {
                    closeList()
                    out.append("<ul class=\"checklist\">")
                    listMode = "checklist"
                }
                let checked = groups[1].lowercased() == "x" ? "true" : "false"
                out.append("<li data-checked=\"\(checked)\">\(formatInline(groups[2].trimmingCharacters(in: .whitespaces)))</li>")
                continue
            }

            if let groups = regexGroups(mdUlRegex, in: stripped) {
                if listMode != "ul" {
                    closeList()
                    out.append("<ul>")
                    listMode = "ul"
                }
                out.append("<li>\(formatInline(groups[1].trimmingCharacters(in: .whitespaces)))</li>")
                continue
            }

            if let groups = regexGroups(mdOlRegex, in: stripped) {
                if listMode != "ol" {
                    closeList()
                    out.append("<ol>")
                    listMode = "ol"
                }
                out.append("<li>\(formatInline(groups[1].trimmingCharacters(in: .whitespaces)))</li>")
                continue
            }

            if let groups = regexGroups(mdAssetLineRegex, in: stripped) {
                closeList()
                let altEsc = escapeHtml(groups[1])
                let aid = groups[2].lowercased()
                out.append("<figure class=\"rn-image-block\" contenteditable=\"false\" data-asset-id=\"\(aid)\" data-width=\"100\"><img data-asset-id=\"\(aid)\" alt=\"\(altEsc)\" /></figure>")
                continue
            }

            if stripped.hasPrefix(">") {
                closeList()
                let quoteBody = String(stripped.drop(while: { $0 == ">" })).trimmingCharacters(in: .whitespaces)
                out.append("<blockquote>\(formatInline(quoteBody))</blockquote>")
                continue
            }

            closeList()
            out.append("<p>\(formatInline(stripped))</p>")
        }

        if inCode {
            out.append("<pre><code>\(escapeHtml(codeLines.joined(separator: "\n")))</code></pre>")
        }
        closeList()
        let joined = out.joined()
        return joined.isEmpty ? "<p></p>" : joined
    }

    private static func inlineHtmlToMd(_ fragment: String) -> String {
        var s = fragment
        s = replaceDotAll("<(?:strong|b)[^>]*>(.*?)</(?:strong|b)>", in: s) { "**\($0[1])**" }
        s = replaceDotAll("<(?:em|i)[^>]*>(.*?)</(?:em|i)>", in: s) { "*\($0[1])*" }
        s = replaceDotAll("<code[^>]*>(.*?)</code>", in: s) { "`\($0[1])`" }
        s = replaceDotAll("<mark[^>]*>(.*?)</mark>", in: s) { "==\($0[1])==" }
        return unescapeHtml(regexReplace(htmlTagRegex, in: s, with: "")).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func htmlToMarkdown(_ htmlText: String) -> String {
        guard !htmlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        var s = htmlText.replacingOccurrences(of: "\r\n", with: "\n")

        s = replaceDotAll("<pre[^>]*><code[^>]*>(.*?)</code></pre>", in: s) { g in
            let inner = unescapeHtml(regexReplace(htmlTagRegex, in: g[1], with: ""))
            return "\n```\n\(inner)\n```\n"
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
        s = replaceDotAll(#"<li[^>]*data-checked=["']true["'][^>]*>(.*?)</li>"#, in: s) { g in
            "\n- [x] \(inlineHtmlToMd(g[1]))"
        }
        s = replaceDotAll(#"<li[^>]*data-checked=["']false["'][^>]*>(.*?)</li>"#, in: s) { g in
            "\n- [ ] \(inlineHtmlToMd(g[1]))"
        }
        s = replaceDotAll("<li[^>]*>(.*?)</li>", in: s) { g in
            "\n- \(inlineHtmlToMd(g[1]))"
        }
        s = replaceDotAll(#"<figure[^>]*data-asset-id=["']([a-f0-9]{64})["'][^>]*>.*?</figure>"#, in: s) { g in
            "\n![image](asset://\(g[1].lowercased()))\n"
        }
        s = replaceDotAll(#"<img[^>]*data-asset-id=["']([a-f0-9]{64})["'][^>]*/?>"#, in: s) { g in
            "\n![image](asset://\(g[1].lowercased()))\n"
        }
        s = replaceDotAll("<p[^>]*>(.*?)</p>", in: s) { g in
            "\n\(inlineHtmlToMd(g[1]))\n"
        }
        s = replaceDotAll("<br\\s*/?>", in: s) { _ in "\n" }
        s = unescapeHtml(regexReplace(htmlTagRegex, in: s, with: ""))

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
        let content = note.content
        var parts: [String] = []
        var excerpt = ""

        switch note.type {
        case "text":
            let htmlStr = content["html"]?.stringValue ?? ""
            let mdStr = content["markdown"]?.stringValue ?? ""
            let rawPlain = stripHtml(htmlStr).isEmpty ? stripHtml(markdownToHtml(mdStr)) : stripHtml(htmlStr)
            let plain = regexReplace(wsRegex, in: regexReplace(mdInlineAssetImgRegex, in: rawPlain, with: " "), with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !plain.isEmpty { parts.append(plain) }
            if let embeds = content["embeds"]?.arrayValue {
                for emb in embeds {
                    if let t = emb["title"]?.stringValue, !t.isEmpty { parts.append(t) }
                }
            }
            let combined = "\(htmlStr)\n\(mdStr)"
            let matches = textAssetRefRegex.matches(in: combined, range: NSRange(combined.startIndex..<combined.endIndex, in: combined))
            var uniqueAssets = Set<String>()
            for m in matches {
                if let r = Range(m.range(at: 1), in: combined) {
                    uniqueAssets.insert(combined[r].lowercased())
                }
            }
            let imgCount = max(uniqueAssets.count, content["embeds"]?.arrayValue?.count ?? 0)
            if !plain.isEmpty {
                excerpt = String(plain.prefix(96))
            } else if imgCount > 0 {
                excerpt = "[图片 · \(imgCount)张]"
            }
        case "mindmap":
            var labels: [String] = []
            if let nodesObj = content["nodes"]?.objectValue {
                for (_, val) in nodesObj {
                    if let t = val["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                        labels.append(t)
                    }
                    if let memo = val["notes"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !memo.isEmpty {
                        parts.append(memo)
                    }
                }
            }
            parts.insert(contentsOf: labels, at: 0)
            excerpt = String(labels.prefix(5).joined(separator: " · ").prefix(96))
        case "topology":
            if let groups = content["groups"]?.arrayValue {
                for g in groups {
                    for k in ["title", "subnet"] {
                        if let v = g[k]?.stringValue, !v.isEmpty { parts.append(v) }
                    }
                }
            }
            var devNames: [String] = []
            let nodes = content["nodes"]?.arrayValue ?? []
            for n in nodes {
                if let name = n["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    devNames.append(name)
                }
                for k in ["name", "ip", "mac", "role", "notes", "deviceType"] {
                    if let v = n[k]?.stringValue, !v.isEmpty { parts.append(v) }
                }
            }
            if let links = content["links"]?.arrayValue {
                for lnk in links {
                    for k in ["label", "vlan", "bandwidth"] {
                        if let v = lnk[k]?.stringValue, !v.isEmpty { parts.append(v) }
                    }
                }
            }
            excerpt = nodes.isEmpty ? "空白网络拓扑" : String("\(nodes.count) 台设备 · \(devNames.prefix(4).joined(separator: " / "))".prefix(96))
        case "sketch":
            let shapes = content["shapes"]?.arrayValue ?? []
            let strokes = content["strokes"]?.arrayValue ?? []
            var texts: [String] = []
            for sh in shapes {
                let kind = (sh["type"]?.stringValue ?? sh["kind"]?.stringValue ?? "").lowercased()
                if kind == "text", let txt = sh["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !txt.isEmpty {
                    texts.append(txt)
                }
            }
            parts.append(contentsOf: texts)
            if !texts.isEmpty {
                excerpt = String(texts.prefix(4).joined(separator: " · ").prefix(96))
            } else if !strokes.isEmpty || !shapes.isEmpty {
                excerpt = "\(strokes.count) 笔手绘 · \(shapes.count) 个图形"
            } else {
                excerpt = "空白涂鸦画板"
            }
        default:
            break
        }

        let joined = regexReplace(wsRegex, in: parts.joined(separator: " "), with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return (String(joined.prefix(4000)), excerpt)
    }

    public static func makeNoteSummary(note: Note, prevOcrText: String = "", fallbackSortOrder: Double = 0.0) -> NoteSummary {
        let (searchText, excerpt) = extractSearchAndExcerpt(note)
        let sm = normalizeSyncMeta(note.syncMeta, note: note)
        let (badge, peers, autoPush) = summarizeSyncMeta(sm)
        let effSort = note.sortOrder.isFinite ? note.sortOrder : fallbackSortOrder
        let effOcr = prevOcrText.isEmpty ? sm.ocrText : prevOcrText
        return NoteSummary(
            id: note.id,
            type: note.type,
            title: note.title,
            notebookId: note.notebookId,
            tags: note.tags,
            pinned: note.pinned,
            favorite: note.favorite,
            trashed: note.trashed,
            createdAt: note.createdAt.isEmpty ? utcNowIso() : note.createdAt,
            updatedAt: note.updatedAt.isEmpty ? utcNowIso() : note.updatedAt,
            sortOrder: effSort,
            rev: sm.rev,
            syncBadge: badge,
            syncedPeers: peers,
            autoPush: autoPush,
            excerpt: excerpt,
            searchText: searchText,
            ocrText: String(effOcr.prefix(4000))
        )
    }

    public static func extractTextEmbeds(content: [String: JSONValue], markdown: String) -> [TextEmbedItem] {
        var result: [TextEmbedItem] = []
        var seen = Set<String>()

        if let embeds = content["embeds"]?.arrayValue {
            for emb in embeds {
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

    public static func exportNoteAsMarkdown(_ note: Note) -> String {
        var lines: [String] = ["# \(note.title)"]
        if !note.tags.isEmpty {
            lines.append("标签：\(note.tags.map { "#\($0)" }.joined(separator: " "))")
        }
        lines.append("")

        switch note.type {
        case "text":
            let md = note.content["markdown"]?.stringValue ?? ""
            let html = note.content["html"]?.stringValue ?? ""
            lines.append(!md.isEmpty ? md : htmlToMarkdown(html))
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
        default:
            break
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
}

// MARK: - Cross-Platform Image Transcoder (HEIC / Display P3 / EXIF -> sRGB JPEG or PNG)

public enum ImageTranscoder {
    private static let passthroughMimes: Set<String> = ["image/svg+xml", "image/gif", "application/pdf"]

    /// Normalizes camera/photo library images (`HEIC/HEIF/TIFF/WebP/PNG/JPEG`) before vault encryption or OCR:
    /// - Bakes EXIF orientation so rotated iPhone photos display upright everywhere;
    /// - Converts Display P3 / HEIC into universally compatible sRGB `image/jpeg` (or `image/png` when alpha is present);
    /// - Downscales long edge to `<= maxLongEdge` and compresses to `<= maxBytes`.
    public static func normalizeForVault(
        _ rawData: Data,
        preferredMime: String? = nil,
        maxLongEdge: Int = 2048,
        maxBytes: Int = 2 * 1024 * 1024
    ) throws -> (data: Data, mime: String) {
        guard !rawData.isEmpty else {
            throw VaultError.invalidArgument("图片数据为空")
        }
        let hintMime = (preferredMime ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if passthroughMimes.contains(hintMime) {
            return (rawData, hintMime)
        }

        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            // If undecodable by ImageIO (e.g. raw SVG bytes without mime), preserve original if small
            let fallback = hintMime.isEmpty ? "image/png" : hintMime
            return (rawData, fallback)
        }

        let uti = (CGImageSourceGetType(source) as String?)?.lowercased() ?? ""
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? Int) ?? 1

        let srcW = cgImage.width
        let srcH = cgImage.height
        let isStandardJpegOrPng = (uti == UTType.jpeg.identifier.lowercased() || uti == UTType.png.identifier.lowercased())
            && !hintMime.contains("heic") && !hintMime.contains("heif")
        let longEdge = max(srcW, srcH)

        if isStandardJpegOrPng && orientation == 1 && longEdge <= maxLongEdge && rawData.count <= maxBytes {
            let cleanMime = uti == UTType.png.identifier.lowercased() ? "image/png" : "image/jpeg"
            return (rawData, cleanMime)
        }

        let orientedSwap = (5...8).contains(orientation)
        let orientedW = orientedSwap ? srcH : srcW
        let orientedH = orientedSwap ? srcW : srcH
        let curLong = max(orientedW, orientedH)
        let scale = curLong > maxLongEdge ? Double(maxLongEdge) / Double(curLong) : 1.0
        let dstW = max(1, Int((Double(orientedW) * scale).rounded()))
        let dstH = max(1, Int((Double(orientedH) * scale).rounded()))

        let hasAlpha: Bool = {
            switch cgImage.alphaInfo {
            case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
                return true
            default:
                return false
            }
        }()

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return (rawData, hintMime.isEmpty ? "image/jpeg" : hintMime)
        }
        let bitmapInfo: UInt32 = hasAlpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return (rawData, hintMime.isEmpty ? "image/jpeg" : hintMime)
        }

        if !hasAlpha {
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
        }
        ctx.interpolationQuality = .high
        applyExifTransform(ctx: ctx, orientation: orientation, dstW: CGFloat(dstW), dstH: CGFloat(dstH))

        let drawRect = orientedSwap
            ? CGRect(x: 0, y: 0, width: CGFloat(dstH), height: CGFloat(dstW))
            : CGRect(x: 0, y: 0, width: CGFloat(dstW), height: CGFloat(dstH))
        ctx.draw(cgImage, in: drawRect)

        guard let rendered = ctx.makeImage() else {
            return (rawData, hintMime.isEmpty ? "image/jpeg" : hintMime)
        }

        if hasAlpha && (hintMime.contains("png") || uti == UTType.png.identifier.lowercased()) {
            if let pngData = encodeCGImage(rendered, type: UTType.png.identifier as CFString, quality: nil),
               pngData.count <= maxBytes {
                return (pngData, "image/png")
            }
        }

        var quality: Double = 0.88
        while quality >= 0.48 {
            if let jpgData = encodeCGImage(rendered, type: UTType.jpeg.identifier as CFString, quality: quality) {
                if jpgData.count <= maxBytes || quality <= 0.50 {
                    return (jpgData, "image/jpeg")
                }
            }
            quality -= 0.12
        }
        return (rawData, hintMime.isEmpty ? "image/jpeg" : hintMime)
    }

    private static func encodeCGImage(_ image: CGImage, type: CFString, quality: Double?) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type, 1, nil) else { return nil }
        var opts: [CFString: Any] = [:]
        if let q = quality {
            opts[kCGImageDestinationLossyCompressionQuality] = q
        }
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static func applyExifTransform(ctx: CGContext, orientation: Int, dstW: CGFloat, dstH: CGFloat) {
        switch orientation {
        case 2: // Flip horizontal
            ctx.translateBy(x: dstW, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case 3: // Rotate 180
            ctx.translateBy(x: dstW, y: dstH)
            ctx.rotate(by: .pi)
        case 4: // Flip vertical
            ctx.translateBy(x: 0, y: dstH)
            ctx.scaleBy(x: 1, y: -1)
        case 5: // Transpose
            ctx.translateBy(x: 0, y: dstH)
            ctx.rotate(by: -.pi / 2)
            ctx.translateBy(x: dstH, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case 6: // Rotate 90 CW
            ctx.translateBy(x: 0, y: dstH)
            ctx.rotate(by: -.pi / 2)
        case 7: // Transverse
            ctx.translateBy(x: dstW, y: 0)
            ctx.rotate(by: .pi / 2)
            ctx.translateBy(x: dstH, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case 8: // Rotate 90 CCW
            ctx.translateBy(x: dstW, y: 0)
            ctx.rotate(by: .pi / 2)
        default:
            break
        }
    }
}
