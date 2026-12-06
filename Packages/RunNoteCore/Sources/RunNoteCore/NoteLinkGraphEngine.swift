import Foundation

public struct WikiLinkToken: Codable, Sendable, Equatable {
    public var raw: String
    public var targetNoteId: String
    public var targetTitle: String

    public init(raw: String, targetNoteId: String = "", targetTitle: String) {
        self.raw = raw
        self.targetNoteId = targetNoteId
        self.targetTitle = targetTitle
    }
}

public struct DiagramNodeDescriptor: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var subtitle: String
    public var depth: Int

    public init(id: String, label: String, subtitle: String = "", depth: Int = 0) {
        self.id = id
        self.label = label
        self.subtitle = subtitle
        self.depth = max(0, depth)
    }
}

public struct MountedNodeNoteRef: Codable, Sendable, Equatable, Identifiable {
    public var id: String { noteId }
    public var noteId: String
    public var noteTitle: String

    public init(noteId: String, noteTitle: String) {
        self.noteId = noteId
        self.noteTitle = noteTitle
    }
}

public struct NoteRelationItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var noteId: String
    public var noteTitle: String
    public var noteType: String
    public var exists: Bool
    public var viaNodeId: String?
    public var viaNodeLabel: String?
    public var snippet: String
    public var noteLocked: Bool

    public init(
        id: String = "",
        noteId: String,
        noteTitle: String,
        noteType: String = "text",
        exists: Bool = true,
        viaNodeId: String? = nil,
        viaNodeLabel: String? = nil,
        snippet: String = "",
        noteLocked: Bool = false
    ) {
        let fallbackKey = noteId.isEmpty ? "unresolved:\(noteTitle)" : noteId
        let computedId = viaNodeId.map { "\(fallbackKey)|node:\($0)" } ?? "\(fallbackKey)|wiki"
        self.id = id.isEmpty ? computedId : id
        self.noteId = noteId
        self.noteTitle = noteTitle
        self.noteType = noteType
        self.exists = exists
        self.viaNodeId = viaNodeId
        self.viaNodeLabel = viaNodeLabel
        self.snippet = snippet
        self.noteLocked = noteLocked
    }

    enum CodingKeys: String, CodingKey {
        case id, noteId, noteTitle, noteType, exists, viaNodeId, viaNodeLabel, snippet, noteLocked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedNoteId = (try? c.decodeIfPresent(String.self, forKey: .noteId)) ?? ""
        let decodedTitle = (try? c.decodeIfPresent(String.self, forKey: .noteTitle)) ?? ""
        let decodedViaNodeId = try? c.decodeIfPresent(String.self, forKey: .viaNodeId)
        let rawId = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        let fallbackKey = decodedNoteId.isEmpty ? "unresolved:\(decodedTitle)" : decodedNoteId
        let computedId = decodedViaNodeId.map { "\(fallbackKey)|node:\($0)" } ?? "\(fallbackKey)|wiki"

        self.id = rawId.isEmpty ? computedId : rawId
        self.noteId = decodedNoteId
        self.noteTitle = decodedTitle
        self.noteType = (try? c.decodeIfPresent(String.self, forKey: .noteType)) ?? "text"
        self.exists = (try? c.decodeIfPresent(Bool.self, forKey: .exists)) ?? true
        self.viaNodeId = decodedViaNodeId
        self.viaNodeLabel = try? c.decodeIfPresent(String.self, forKey: .viaNodeLabel)
        self.snippet = (try? c.decodeIfPresent(String.self, forKey: .snippet)) ?? ""
        self.noteLocked = (try? c.decodeIfPresent(Bool.self, forKey: .noteLocked)) ?? false
    }
}

public struct NoteRelations: Codable, Sendable, Equatable {
    public var noteId: String
    public var outgoing: [NoteRelationItem]
    public var backlinks: [NoteRelationItem]
    public var nodeLinks: [String: [MountedNodeNoteRef]]

    public init(
        noteId: String,
        outgoing: [NoteRelationItem] = [],
        backlinks: [NoteRelationItem] = [],
        nodeLinks: [String: [MountedNodeNoteRef]] = [:]
    ) {
        self.noteId = noteId
        self.outgoing = outgoing
        self.backlinks = backlinks
        self.nodeLinks = nodeLinks
    }
}

public struct GraphPoint2D: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x.isFinite ? x : 0.0
        self.y = y.isFinite ? y : 0.0
    }
}

public struct KnowledgeGraphNode: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var type: String
    public var degree: Int
    public var pinned: Bool
    public var favorite: Bool

    public init(
        id: String,
        title: String,
        type: String,
        degree: Int = 0,
        pinned: Bool = false,
        favorite: Bool = false
    ) {
        self.id = id
        self.title = title
        self.type = type
        self.degree = max(0, degree)
        self.pinned = pinned
        self.favorite = favorite
    }
}

public struct KnowledgeGraphEdge: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var sourceNoteId: String
    public var targetNoteId: String
    public var kind: String // "wikilink" | "nodeMount"
    public var viaNodeId: String?
    public var viaNodeLabel: String?

    public init(
        id: String = "",
        sourceNoteId: String,
        targetNoteId: String,
        kind: String = "wikilink",
        viaNodeId: String? = nil,
        viaNodeLabel: String? = nil
    ) {
        let computedId = viaNodeId.map { "\(sourceNoteId)->\(targetNoteId)#node:\($0)" }
            ?? "\(sourceNoteId)->\(targetNoteId)#\(kind)"
        self.id = id.isEmpty ? computedId : id
        self.sourceNoteId = sourceNoteId
        self.targetNoteId = targetNoteId
        self.kind = kind
        self.viaNodeId = viaNodeId
        self.viaNodeLabel = viaNodeLabel
    }
}

public struct KnowledgeGraphSnapshot: Codable, Sendable, Equatable {
    public var nodes: [KnowledgeGraphNode]
    public var edges: [KnowledgeGraphEdge]
    public var layoutPositions: [String: GraphPoint2D]

    public init(
        nodes: [KnowledgeGraphNode] = [],
        edges: [KnowledgeGraphEdge] = [],
        layoutPositions: [String: GraphPoint2D] = [:]
    ) {
        self.nodes = nodes
        self.edges = edges
        self.layoutPositions = layoutPositions
    }
}

public enum NoteLinkGraphEngine {
    private static let fencedCodeRegex = try! NSRegularExpression(
        pattern: "```[\\s\\S]*?```",
        options: []
    )
    private static let htmlCodeOrPreRegex = try! NSRegularExpression(
        pattern: "<(?:pre|code)\\b[^>]*>[\\s\\S]*?</(?:pre|code)>",
        options: [.caseInsensitive]
    )
    private static let htmlTagStripRegex = try! NSRegularExpression(pattern: "<[^>]+>")
    private static let htmlDataNoteIdRegex = try! NSRegularExpression(
        pattern: #"\bdata-note-id=["']([^"']*)["']"#,
        options: [.caseInsensitive]
    )
    private static let htmlDataNoteTitleRegex = try! NSRegularExpression(
        pattern: #"\bdata-note-title=["']([^"']*)["']"#,
        options: [.caseInsensitive]
    )

    // MARK: - Wiki-Link Extraction

    public static func extractWikiLinks(fromMarkdown markdown: String) -> [WikiLinkToken] {
        guard markdown.contains("[[") else { return [] }
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let noFenced = regexReplace(fencedCodeRegex, in: normalized, with: "\n")
        let noInlineCode = regexReplace(NoteCodec.mdInlineCodeSpanRegex, in: noFenced, with: " ")

        let matches = NoteCodec.mdWikiLinkRegex.matches(
            in: noInlineCode,
            range: NSRange(noInlineCode.startIndex..<noInlineCode.endIndex, in: noInlineCode)
        )
        var out: [WikiLinkToken] = []
        var seen = Set<String>()
        for m in matches where m.numberOfRanges >= 2 {
            guard let fullRange = Range(m.range(at: 0), in: noInlineCode),
                  let innerRange = Range(m.range(at: 1), in: noInlineCode),
                  let parsed = NoteCodec.parseWikiLinkInner(String(noInlineCode[innerRange])) else {
                continue
            }
            let dedupKey = "\(parsed.noteId.lowercased())|\(parsed.noteTitle.lowercased())"
            if seen.insert(dedupKey).inserted {
                out.append(
                    WikiLinkToken(
                        raw: String(noInlineCode[fullRange]),
                        targetNoteId: parsed.noteId,
                        targetTitle: parsed.noteTitle
                    )
                )
            }
        }
        return out
    }

    public static func extractWikiLinks(fromHtml html: String) -> [WikiLinkToken] {
        guard !html.isEmpty else { return [] }
        let strippedCode = regexReplace(htmlCodeOrPreRegex, in: html, with: " ")
        var out: [WikiLinkToken] = []
        var seen = Set<String>()

        let anchorMatches = NoteCodec.htmlWikiLinkTagRegex.matches(
            in: strippedCode,
            range: NSRange(strippedCode.startIndex..<strippedCode.endIndex, in: strippedCode)
        )
        for m in anchorMatches where m.numberOfRanges >= 3 {
            let attrs = Range(m.range(at: 1), in: strippedCode).map { String(strippedCode[$0]) } ?? ""
            let innerHtml = Range(m.range(at: 2), in: strippedCode).map { String(strippedCode[$0]) } ?? ""
            let rawId = firstGroup(htmlDataNoteIdRegex, in: attrs)
                .map { NoteCodec.unescapeHtml($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let attrTitle = firstGroup(htmlDataNoteTitleRegex, in: attrs)
                .map { NoteCodec.unescapeHtml($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            var innerPlain = NoteCodec.unescapeHtml(regexReplace(htmlTagStripRegex, in: innerHtml, with: ""))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if innerPlain.hasPrefix("[[") && innerPlain.hasSuffix("]]") && innerPlain.count >= 4 {
                innerPlain = String(innerPlain.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let effTitle = attrTitle.isEmpty ? (innerPlain.isEmpty ? rawId : innerPlain) : attrTitle
            guard !effTitle.isEmpty else { continue }
            let mdRaw = NoteCodec.formatWikiLinkMarkdown(noteId: rawId, noteTitle: effTitle)
            let dedupKey = "\(rawId.lowercased())|\(effTitle.lowercased())"
            if seen.insert(dedupKey).inserted {
                out.append(WikiLinkToken(raw: mdRaw, targetNoteId: rawId, targetTitle: effTitle))
            }
        }

        // Also scan any plain `[[...]]` outside anchor tags
        let withoutAnchors = regexReplace(NoteCodec.htmlWikiLinkTagRegex, in: strippedCode, with: " ")
        let plainText = NoteCodec.unescapeHtml(regexReplace(htmlTagStripRegex, in: withoutAnchors, with: " "))
        for tok in extractWikiLinks(fromMarkdown: plainText) {
            let dedupKey = "\(tok.targetNoteId.lowercased())|\(tok.targetTitle.lowercased())"
            if seen.insert(dedupKey).inserted {
                out.append(tok)
            }
        }
        return out
    }

    public static func extractWikiLinks(from note: Note) -> [WikiLinkToken] {
        var combined: [WikiLinkToken] = []
        var seen = Set<String>()

        func merge(_ tokens: [WikiLinkToken]) {
            for tok in tokens {
                let key = tok.targetNoteId.isEmpty
                    ? "title:\(tok.targetTitle.lowercased())"
                    : "id:\(tok.targetNoteId.lowercased())"
                if seen.insert(key).inserted {
                    combined.append(tok)
                }
            }
        }

        let md = note.content["markdown"]?.stringValue ?? ""
        let html = note.content["html"]?.stringValue ?? ""
        if !md.isEmpty {
            merge(extractWikiLinks(fromMarkdown: md))
        }
        if !html.isEmpty {
            merge(extractWikiLinks(fromHtml: html))
        }

        if note.type == "voice" {
            let vData = parseVoiceNoteContent(note.content)
            if !vData.summaryNote.isEmpty {
                merge(extractWikiLinks(fromMarkdown: vData.summaryNote))
            }
            for ann in vData.annotations where !ann.text.isEmpty {
                merge(extractWikiLinks(fromMarkdown: ann.text))
            }
        } else if note.type == "text" {
            for vc in parseTextVoiceClips(note.content) {
                if !vc.summaryNote.isEmpty {
                    merge(extractWikiLinks(fromMarkdown: vc.summaryNote))
                }
                for ann in vc.annotations where !ann.text.isEmpty {
                    merge(extractWikiLinks(fromMarkdown: ann.text))
                }
            }
        }
        return combined
    }

    // MARK: - Diagram Nodes & Node Mounts (`note.content["nodeLinks"]`)

    public static func extractDiagramNodes(from note: Note) -> [DiagramNodeDescriptor] {
        extractDiagramNodes(type: note.type, content: note.content)
    }

    public static func extractDiagramNodes(type: String, content: [String: JSONValue]) -> [DiagramNodeDescriptor] {
        var out: [DiagramNodeDescriptor] = []
        var visited = Set<String>()

        // 1. Nested `content["root"]` tree format (cross-platform Mindmap `root` tree)
        if let rootObj = content["root"]?.objectValue {
            func walkTree(_ obj: [String: JSONValue], depth: Int) {
                let nid = (obj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !nid.isEmpty, visited.insert(nid).inserted {
                    let lbl = firstNonEmptyString([
                        obj["text"]?.stringValue,
                        obj["label"]?.stringValue,
                        obj["name"]?.stringValue,
                        obj["title"]?.stringValue,
                    ]) ?? nid
                    let memo = (obj["notes"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    out.append(DiagramNodeDescriptor(id: nid, label: lbl, subtitle: memo, depth: depth))
                }
                if let children = obj["children"]?.arrayValue {
                    for child in children {
                        if let childObj = child.objectValue {
                            walkTree(childObj, depth: depth + 1)
                        }
                    }
                }
            }
            walkTree(rootObj, depth: 0)
        }

        // 2. Flat dictionary `content["nodes"]` format (WebCanvas `mindmap-editor.js` `rootId` + `nodes` map)
        if let nodesDict = content["nodes"]?.objectValue {
            let rootKey = (content["rootId"]?.stringValue ?? "root").trimmingCharacters(in: .whitespacesAndNewlines)
            var childrenMap: [String: [(id: String, order: Int, obj: [String: JSONValue])]] = [:]
            var allEntries: [(id: String, order: Int, obj: [String: JSONValue])] = []

            for (dictKey, val) in nodesDict {
                guard let obj = val.objectValue else { continue }
                let nid = firstNonEmptyString([obj["id"]?.stringValue, dictKey]) ?? dictKey
                let ord = obj["order"]?.intValue ?? 0
                allEntries.append((nid, ord, obj))
                if let pid = obj["parentId"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !pid.isEmpty {
                    childrenMap[pid, default: []].append((nid, ord, obj))
                }
            }

            func emitNode(_ nid: String, _ obj: [String: JSONValue], depth: Int) {
                guard !nid.isEmpty, visited.insert(nid).inserted else { return }
                let lbl = firstNonEmptyString([
                    obj["text"]?.stringValue,
                    obj["label"]?.stringValue,
                    obj["name"]?.stringValue,
                    obj["title"]?.stringValue,
                ]) ?? nid
                let memo = (obj["notes"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(DiagramNodeDescriptor(id: nid, label: lbl, subtitle: memo, depth: depth))
                let kids = (childrenMap[nid] ?? []).sorted { a, b in
                    if a.order != b.order { return a.order < b.order }
                    return a.id < b.id
                }
                for kid in kids {
                    emitNode(kid.id, kid.obj, depth: depth + 1)
                }
            }

            if let rootEntry = allEntries.first(where: { $0.id == rootKey }) {
                emitNode(rootEntry.id, rootEntry.obj, depth: 0)
            }
            let remaining = allEntries.sorted { a, b in
                if a.order != b.order { return a.order < b.order }
                return a.id < b.id
            }
            for item in remaining where !visited.contains(item.id) {
                emitNode(item.id, item.obj, depth: 0)
            }
        }

        // 3. Array `content["nodes"]` format (Topology `nodes` array or array-based mindmap)
        if let nodesArray = content["nodes"]?.arrayValue {
            for item in nodesArray {
                guard let obj = item.objectValue else { continue }
                let nid = (obj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !nid.isEmpty, visited.insert(nid).inserted else { continue }
                let lbl = firstNonEmptyString([
                    obj["name"]?.stringValue,
                    obj["label"]?.stringValue,
                    obj["text"]?.stringValue,
                    obj["title"]?.stringValue,
                    obj["ip"]?.stringValue,
                ]) ?? nid
                let subParts = [
                    obj["ip"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                    obj["role"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                ].filter { !$0.isEmpty }
                out.append(
                    DiagramNodeDescriptor(
                        id: nid,
                        label: lbl,
                        subtitle: subParts.joined(separator: " · "),
                        depth: 0
                    )
                )
            }
        }

        return out
    }

    public static func nodeLabelMap(for note: Note) -> [String: String] {
        var map: [String: String] = [:]
        for node in extractDiagramNodes(from: note) {
            map[node.id] = node.label
        }
        return map
    }

    public static func parseNodeLinks(from content: [String: JSONValue]) -> [String: [MountedNodeNoteRef]] {
        guard let rawMap = content["nodeLinks"]?.objectValue else { return [:] }
        var out: [String: [MountedNodeNoteRef]] = [:]
        for (rawNodeId, val) in rawMap {
            let nodeId = rawNodeId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !nodeId.isEmpty, let arr = val.arrayValue else { continue }
            var refs: [MountedNodeNoteRef] = []
            var seenNoteIds = Set<String>()
            for entry in arr {
                guard let obj = entry.objectValue else { continue }
                let nid = (obj["noteId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let ntitle = (obj["noteTitle"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !nid.isEmpty else { continue }
                if seenNoteIds.insert(nid).inserted {
                    refs.append(MountedNodeNoteRef(noteId: nid, noteTitle: ntitle.isEmpty ? "未命名笔记" : ntitle))
                }
            }
            if !refs.isEmpty {
                out[nodeId] = refs
            }
        }
        return out
    }

    public static func encodeNodeLinks(_ map: [String: [MountedNodeNoteRef]]) -> JSONValue {
        var out: [String: JSONValue] = [:]
        for (nodeId, refs) in map {
            let cleanNodeId = nodeId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanNodeId.isEmpty, !refs.isEmpty else { continue }
            out[cleanNodeId] = .array(
                refs.map { ref in
                    .object([
                        "noteId": .string(ref.noteId),
                        "noteTitle": .string(ref.noteTitle),
                    ])
                }
            )
        }
        return .object(out)
    }

    public static func strippingNodeLinks(_ content: [String: JSONValue]) -> [String: JSONValue] {
        var copy = content
        copy.removeValue(forKey: "nodeLinks")
        return copy
    }

    public static func mergePreservingNodeLinks(
        existingContent: [String: JSONValue],
        incomingCanvasContent: [String: JSONValue],
        noteType: String = ""
    ) -> [String: JSONValue] {
        if incomingCanvasContent["nodeLinks"] != nil {
            return incomingCanvasContent
        }
        let existingLinks = parseNodeLinks(from: existingContent)
        guard !existingLinks.isEmpty else {
            return incomingCanvasContent
        }
        let canvasNodes = extractDiagramNodes(type: noteType, content: incomingCanvasContent)
        let validIds = Set(canvasNodes.map(\.id))
        let filtered: [String: [MountedNodeNoteRef]]
        if !validIds.isEmpty {
            filtered = existingLinks.filter { validIds.contains($0.key) }
        } else if incomingCanvasContent["nodes"]?.arrayValue?.isEmpty == true {
            // Topology canvas explicitly cleared all nodes
            filtered = [:]
        } else {
            filtered = existingLinks
        }
        var merged = incomingCanvasContent
        merged["nodeLinks"] = encodeNodeLinks(filtered)
        return merged
    }

    // MARK: - Mount / Unmount & Wiki-Link Resolution

    @discardableResult
    public static func mountNoteOnNode(
        vault: VaultManager,
        diagramNoteId: String,
        nodeId: String,
        targetNoteId: String = "",
        createTitle: String = ""
    ) throws -> Note {
        let cleanDiagramId = diagramNoteId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNodeId = nodeId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanDiagramId.isEmpty else {
            throw VaultError.invalidArgument("图示笔记 ID 不能为空")
        }
        guard !cleanNodeId.isEmpty else {
            throw VaultError.invalidArgument("节点 ID 不能为空")
        }

        var diagram = try vault.getNote(noteId: cleanDiagramId)
        guard !diagram.trashed else {
            throw VaultError.invalidArgument("图示笔记位于废纸篓中")
        }

        let targetNote: Note
        let cleanTargetId = targetNoteId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCreateTitle = createTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        if !cleanTargetId.isEmpty {
            guard cleanTargetId != diagram.id else {
                throw VaultError.invalidArgument("不能挂载当前图示自身")
            }
            let fetched = try vault.getNote(noteId: cleanTargetId)
            guard !fetched.trashed else {
                throw VaultError.notFound("目标笔记位于废纸篓中")
            }
            targetNote = fetched
        } else if !cleanCreateTitle.isEmpty {
            targetNote = try vault.createNote(
                type: "text",
                title: cleanCreateTitle,
                notebookId: diagram.notebookId
            )
        } else {
            throw VaultError.invalidArgument("未指定关联笔记")
        }

        var linksMap = parseNodeLinks(from: diagram.content)
        var list = linksMap[cleanNodeId] ?? []
        if let idx = list.firstIndex(where: { $0.noteId == targetNote.id }) {
            list[idx].noteTitle = targetNote.title
        } else {
            list.append(MountedNodeNoteRef(noteId: targetNote.id, noteTitle: targetNote.title))
        }
        linksMap[cleanNodeId] = list
        diagram.content["nodeLinks"] = encodeNodeLinks(linksMap)
        _ = try vault.saveNote(diagram)
        return try vault.getNote(noteId: diagram.id)
    }

    @discardableResult
    public static func unmountNoteFromNode(
        vault: VaultManager,
        diagramNoteId: String,
        nodeId: String,
        targetNoteId: String
    ) throws -> Note {
        let cleanDiagramId = diagramNoteId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNodeId = nodeId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTargetId = targetNoteId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanDiagramId.isEmpty, !cleanNodeId.isEmpty, !cleanTargetId.isEmpty else {
            throw VaultError.invalidArgument("参数不能为空")
        }

        var diagram = try vault.getNote(noteId: cleanDiagramId)
        var linksMap = parseNodeLinks(from: diagram.content)
        if var list = linksMap[cleanNodeId] {
            list.removeAll { $0.noteId == cleanTargetId }
            if list.isEmpty {
                linksMap.removeValue(forKey: cleanNodeId)
            } else {
                linksMap[cleanNodeId] = list
            }
            diagram.content["nodeLinks"] = encodeNodeLinks(linksMap)
            _ = try vault.saveNote(diagram)
        }
        return try vault.getNote(noteId: diagram.id)
    }

    public static func resolveOrCreateWikiLink(
        vault: VaultManager,
        idOrTitle: String
    ) throws -> (note: Note, created: Bool) {
        var cleaned = idOrTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("[[") && cleaned.hasSuffix("]]") && cleaned.count >= 4 {
            cleaned = String(cleaned.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else {
            throw VaultError.invalidArgument("链接标题不能为空")
        }

        let explicitId: String
        let candidateTitle: String
        if let parsed = NoteCodec.parseWikiLinkInner(cleaned), !parsed.noteId.isEmpty {
            explicitId = parsed.noteId
            candidateTitle = parsed.noteTitle
        } else {
            explicitId = ""
            candidateTitle = cleaned
        }

        if !explicitId.isEmpty, NoteCodec.isValidSafeId(explicitId),
           let byId = try? vault.getNote(noteId: explicitId), !byId.trashed {
            return (byId, false)
        }

        if explicitId.isEmpty, NoteCodec.isValidSafeId(cleaned),
           let directById = try? vault.getNote(noteId: cleaned), !directById.trashed {
            return (directById, false)
        }

        let activeSummaries = try vault.listNotes(trashed: false)
        if let exact = activeSummaries.first(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == candidateTitle
        }), let existing = try? vault.getNote(noteId: exact.id), !existing.trashed {
            return (existing, false)
        }

        if let ciMatch = activeSummaries.first(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(candidateTitle) == .orderedSame
        }), let existing = try? vault.getNote(noteId: ciMatch.id), !existing.trashed {
            return (existing, false)
        }

        let created = try vault.createNote(type: "text", title: candidateTitle)
        return (created, true)
    }

    public static func searchLinkableNotes(
        in vault: VaultManager,
        query: String,
        excludingNoteId: String? = nil
    ) throws -> [NoteSummary] {
        let all = try vault.listNotes(trashed: false).filter { summary in
            guard let ex = excludingNoteId, !ex.isEmpty else { return true }
            return summary.id != ex
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return all }
        let qLower = trimmed.lowercased()

        var scored: [(score: Int, summary: NoteSummary)] = []
        for s in all {
            let titleClean = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let titleLower = titleClean.lowercased()
            let tagsLower = s.tags.joined(separator: " ").lowercased()
            if titleLower == qLower {
                scored.append((100, s))
            } else if titleLower.hasPrefix(qLower) {
                scored.append((80, s))
            } else if titleLower.contains(qLower) {
                scored.append((60, s))
            } else if tagsLower.contains(qLower) {
                scored.append((40, s))
            } else if isSubsequence(qLower, in: titleLower) {
                scored.append((25, s))
            } else if !vault.isNoteLockedEffective(s.id) && s.searchText.lowercased().contains(qLower) {
                scored.append((15, s))
            }
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.summary.updatedAt > b.summary.updatedAt
        }
        return scored.map(\.summary)
    }

    // MARK: - Bidirectional Relations (`outgoing`, `backlinks`, `nodeLinks`)

    public static func relations(for noteId: String, in vault: VaultManager) throws -> NoteRelations {
        let cleanId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetNote = try vault.getNote(noteId: cleanId)
        let summaries = try vault.listNotes(trashed: false)

        var activeNotesById: [String: Note] = [:]
        var orderedActiveNotes: [Note] = []
        orderedActiveNotes.reserveCapacity(summaries.count)
        for summary in summaries where !summary.trashed {
            if let full = try? vault.getNote(noteId: summary.id), !full.trashed {
                activeNotesById[full.id] = full
                orderedActiveNotes.append(full)
            }
        }

        func resolveTokenTarget(_ token: WikiLinkToken) -> Note? {
            if !token.targetNoteId.isEmpty, let byId = activeNotesById[token.targetNoteId] {
                return byId
            }
            let titleNorm = token.targetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !titleNorm.isEmpty else { return nil }
            if let exact = orderedActiveNotes.first(where: {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == titleNorm
            }) {
                return exact
            }
            return orderedActiveNotes.first(where: {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(titleNorm) == .orderedSame
            })
        }

        // 1. Refresh target's own `nodeLinks` & build `outgoing`
        let targetIsLocked = vault.isNoteLockedEffective(targetNote.id)
        let rawOwnNodeLinks = targetIsLocked ? [:] : parseNodeLinks(from: targetNote.content)
        let ownNodeLabels = targetIsLocked ? [:] : nodeLabelMap(for: targetNote)
        var refreshedOwnNodeLinks: [String: [MountedNodeNoteRef]] = [:]
        var outgoing: [NoteRelationItem] = []
        var seenOutgoingKeys = Set<String>()

        if !targetIsLocked {
            for token in extractWikiLinks(from: targetNote) {
                if let resolved = resolveTokenTarget(token) {
                    guard resolved.id != targetNote.id else { continue }
                    let key = "wiki:\(resolved.id)"
                    if seenOutgoingKeys.insert(key).inserted {
                        let resolvedLocked = vault.isNoteLockedEffective(resolved.id)
                        let outSnippet = resolvedLocked
                            ? "已加锁"
                            : NoteCodec.extractSearchAndExcerpt(resolved).excerpt
                        outgoing.append(
                            NoteRelationItem(
                                id: "\(resolved.id)|wiki",
                                noteId: resolved.id,
                                noteTitle: resolved.title,
                                noteType: resolved.type,
                                exists: true,
                                viaNodeId: nil,
                                viaNodeLabel: nil,
                                snippet: outSnippet,
                                noteLocked: resolvedLocked
                            )
                        )
                    }
                } else {
                    let key = "unresolved:\(token.targetTitle.lowercased())"
                    if seenOutgoingKeys.insert(key).inserted {
                        outgoing.append(
                            NoteRelationItem(
                                id: "unresolved:\(token.targetTitle)|wiki",
                                noteId: "",
                                noteTitle: token.targetTitle,
                                noteType: "unresolved",
                                exists: false,
                                viaNodeId: nil,
                                viaNodeLabel: nil,
                                snippet: "",
                                noteLocked: false
                            )
                        )
                    }
                }
            }

            let sortedOwnNodeIds = orderedNodeKeys(rawOwnNodeLinks, orderedDescriptors: extractDiagramNodes(from: targetNote))
            for nid in sortedOwnNodeIds {
                guard let refs = rawOwnNodeLinks[nid] else { continue }
                var refreshedRefs: [MountedNodeNoteRef] = []
                let nLabel = ownNodeLabels[nid] ?? nid
                for ref in refs {
                    if let resolved = activeNotesById[ref.noteId] {
                        refreshedRefs.append(MountedNodeNoteRef(noteId: resolved.id, noteTitle: resolved.title))
                        if resolved.id != targetNote.id {
                            let key = "node:\(nid):\(resolved.id)"
                            if seenOutgoingKeys.insert(key).inserted {
                                let resolvedLocked = vault.isNoteLockedEffective(resolved.id)
                                let outSnippet = resolvedLocked
                                    ? "已加锁"
                                    : NoteCodec.extractSearchAndExcerpt(resolved).excerpt
                                outgoing.append(
                                    NoteRelationItem(
                                        id: "\(resolved.id)|node:\(nid)",
                                        noteId: resolved.id,
                                        noteTitle: resolved.title,
                                        noteType: resolved.type,
                                        exists: true,
                                        viaNodeId: nid,
                                        viaNodeLabel: nLabel,
                                        snippet: outSnippet,
                                        noteLocked: resolvedLocked
                                    )
                                )
                            }
                        }
                    } else {
                        refreshedRefs.append(ref)
                    }
                }
                if !refreshedRefs.isEmpty {
                    refreshedOwnNodeLinks[nid] = refreshedRefs
                }
            }
        }

        // 2. Scan all non-trashed vault notes to collect `backlinks` pointing to `targetNote`
        var backlinks: [NoteRelationItem] = []
        var seenBacklinkKeys = Set<String>()

        for source in orderedActiveNotes where source.id != targetNote.id {
            let sourceLocked = vault.isNoteLockedEffective(source.id)
            for token in extractWikiLinks(from: source) {
                if let resolved = resolveTokenTarget(token), resolved.id == targetNote.id {
                    let key = "\(source.id)|wiki"
                    if seenBacklinkKeys.insert(key).inserted {
                        let backSnippet = extractBacklinkSnippet(
                            from: source,
                            matchingRawToken: token.raw,
                            isSourceLocked: sourceLocked
                        )
                        backlinks.append(
                            NoteRelationItem(
                                id: key,
                                noteId: source.id,
                                noteTitle: source.title,
                                noteType: source.type,
                                exists: true,
                                viaNodeId: nil,
                                viaNodeLabel: nil,
                                snippet: backSnippet,
                                noteLocked: sourceLocked
                            )
                        )
                    }
                }
            }

            let srcNodeLinks = parseNodeLinks(from: source.content)
            if !srcNodeLinks.isEmpty {
                let srcDescriptors = extractDiagramNodes(from: source)
                let srcLabels = Dictionary(uniqueKeysWithValues: srcDescriptors.map { ($0.id, $0.label) })
                for srcNodeId in orderedNodeKeys(srcNodeLinks, orderedDescriptors: srcDescriptors) {
                    guard let refs = srcNodeLinks[srcNodeId] else { continue }
                    for ref in refs where ref.noteId == targetNote.id {
                        let key = "\(source.id)|node:\(srcNodeId)"
                        if seenBacklinkKeys.insert(key).inserted {
                            let resolvedNodeLabel = srcLabels[srcNodeId] ?? srcNodeId
                            backlinks.append(
                                NoteRelationItem(
                                    id: key,
                                    noteId: source.id,
                                    noteTitle: source.title,
                                    noteType: source.type,
                                    exists: true,
                                    viaNodeId: srcNodeId,
                                    viaNodeLabel: sourceLocked ? nil : resolvedNodeLabel,
                                    snippet: sourceLocked ? "已加锁" : resolvedNodeLabel,
                                    noteLocked: sourceLocked
                                )
                            )
                        }
                    }
                }
            }
        }

        return NoteRelations(
            noteId: targetNote.id,
            outgoing: outgoing,
            backlinks: backlinks,
            nodeLinks: refreshedOwnNodeLinks
        )
    }

    // MARK: - Knowledge Graph Builder & Deterministic 2D Force Layout

    public static func buildKnowledgeGraph(in vault: VaultManager) throws -> KnowledgeGraphSnapshot {
        let summaries = try vault.listNotes(trashed: false)
        var activeNotes: [Note] = []
        var notesById: [String: Note] = [:]
        activeNotes.reserveCapacity(summaries.count)

        for summary in summaries where !summary.trashed {
            if let full = try? vault.getNote(noteId: summary.id), !full.trashed {
                activeNotes.append(full)
                notesById[full.id] = full
            }
        }

        func resolveTokenTarget(_ token: WikiLinkToken) -> Note? {
            if !token.targetNoteId.isEmpty, let byId = notesById[token.targetNoteId] {
                return byId
            }
            let titleNorm = token.targetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !titleNorm.isEmpty else { return nil }
            if let exact = activeNotes.first(where: {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == titleNorm
            }) {
                return exact
            }
            return activeNotes.first(where: {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(titleNorm) == .orderedSame
            })
        }

        var edges: [KnowledgeGraphEdge] = []
        var seenEdgeIds = Set<String>()
        var degreeByNodeId: [String: Int] = [:]

        for source in activeNotes {
            for token in extractWikiLinks(from: source) {
                guard let target = resolveTokenTarget(token), target.id != source.id else { continue }
                let edge = KnowledgeGraphEdge(
                    sourceNoteId: source.id,
                    targetNoteId: target.id,
                    kind: "wikilink",
                    viaNodeId: nil,
                    viaNodeLabel: nil
                )
                if seenEdgeIds.insert(edge.id).inserted {
                    edges.append(edge)
                    degreeByNodeId[source.id, default: 0] += 1
                    degreeByNodeId[target.id, default: 0] += 1
                }
            }

            let srcNodeLinks = parseNodeLinks(from: source.content)
            if !srcNodeLinks.isEmpty {
                let descriptors = extractDiagramNodes(from: source)
                let labelMap = Dictionary(uniqueKeysWithValues: descriptors.map { ($0.id, $0.label) })
                for nid in orderedNodeKeys(srcNodeLinks, orderedDescriptors: descriptors) {
                    guard let refs = srcNodeLinks[nid] else { continue }
                    let nLabel = labelMap[nid] ?? nid
                    for ref in refs {
                        guard let target = notesById[ref.noteId], target.id != source.id else { continue }
                        let edge = KnowledgeGraphEdge(
                            sourceNoteId: source.id,
                            targetNoteId: target.id,
                            kind: "nodeMount",
                            viaNodeId: nid,
                            viaNodeLabel: nLabel
                        )
                        if seenEdgeIds.insert(edge.id).inserted {
                            edges.append(edge)
                            degreeByNodeId[source.id, default: 0] += 1
                            degreeByNodeId[target.id, default: 0] += 1
                        }
                    }
                }
            }
        }

        let graphNodes: [KnowledgeGraphNode] = activeNotes.map { n in
            KnowledgeGraphNode(
                id: n.id,
                title: n.title,
                type: n.type,
                degree: degreeByNodeId[n.id] ?? 0,
                pinned: n.pinned,
                favorite: n.favorite
            )
        }

        let positions = computeDeterministicForceLayout(nodes: graphNodes, edges: edges)
        return KnowledgeGraphSnapshot(
            nodes: graphNodes,
            edges: edges,
            layoutPositions: positions
        )
    }

    public static func computeDeterministicForceLayout(
        nodes: [KnowledgeGraphNode],
        edges: [KnowledgeGraphEdge],
        iterations: Int = 96
    ) -> [String: GraphPoint2D] {
        guard !nodes.isEmpty else { return [:] }
        let sortedNodes = nodes.sorted { $0.id < $1.id }
        let count = sortedNodes.count
        if count == 1 {
            return [sortedNodes[0].id: GraphPoint2D(x: 0.0, y: 0.0)]
        }

        var indexById: [String: Int] = [:]
        indexById.reserveCapacity(count)
        for (idx, node) in sortedNodes.enumerated() {
            indexById[node.id] = idx
        }

        // Seed deterministic golden-angle phyllotaxis spiral
        let goldenAngle = 2.39996322972865332
        var xs = [Double](repeating: 0.0, count: count)
        var ys = [Double](repeating: 0.0, count: count)
        for i in 0..<count {
            let r = 88.0 * sqrt(Double(i + 1))
            let theta = Double(i) * goldenAngle
            xs[i] = r * cos(theta)
            ys[i] = r * sin(theta)
        }

        var uniquePairs: [(Int, Int)] = []
        var seenPairs = Set<String>()
        for e in edges {
            guard let u = indexById[e.sourceNoteId],
                  let v = indexById[e.targetNoteId],
                  u != v else { continue }
            let lo = min(u, v)
            let hi = max(u, v)
            let pairKey = "\(lo):\(hi)"
            if seenPairs.insert(pairKey).inserted {
                uniquePairs.append((lo, hi))
            }
        }

        let idealLength = 138.0
        let kSq = idealLength * idealLength
        let steps = max(16, iterations)
        var dispX = [Double](repeating: 0.0, count: count)
        var dispY = [Double](repeating: 0.0, count: count)

        for step in 0..<steps {
            for i in 0..<count {
                dispX[i] = 0.0
                dispY[i] = 0.0
            }

            // Pairwise Coulomb-like repulsion
            for i in 0..<count {
                for j in (i + 1)..<count {
                    var dx = xs[i] - xs[j]
                    var dy = ys[i] - ys[j]
                    var distSq = dx * dx + dy * dy
                    if distSq < 1e-4 || !distSq.isFinite {
                        let fallbackAngle = Double((i * 7 + j * 13) % 360) * (.pi / 180.0)
                        dx = cos(fallbackAngle)
                        dy = sin(fallbackAngle)
                        distSq = 1.0
                    }
                    let dist = sqrt(distSq)
                    let repForce = kSq / max(1.0, dist)
                    let fx = (dx / dist) * repForce
                    let fy = (dy / dist) * repForce
                    dispX[i] += fx
                    dispY[i] += fy
                    dispX[j] -= fx
                    dispY[j] -= fy
                }
            }

            // Hooke-like spring attraction along connected edges
            for (u, v) in uniquePairs {
                let dx = xs[v] - xs[u]
                let dy = ys[v] - ys[u]
                let dist = max(1.0, hypot(dx, dy))
                let attForce = (dist * dist) / idealLength
                let fx = (dx / dist) * attForce
                let fy = (dy / dist) * attForce
                dispX[u] += fx
                dispY[u] += fy
                dispX[v] -= fx
                dispY[v] -= fy
            }

            // Gentle central gravity keeps disconnected notes cleanly framed
            for i in 0..<count {
                dispX[i] -= xs[i] * 0.065
                dispY[i] -= ys[i] * 0.065
            }

            let cooling = 1.0 - (Double(step) / Double(steps))
            let maxStep = 84.0 * cooling + 1.5
            for i in 0..<count {
                let mag = hypot(dispX[i], dispY[i])
                if mag > 1e-6 && mag.isFinite {
                    let scale = min(maxStep, mag) / mag
                    xs[i] += dispX[i] * scale
                    ys[i] += dispY[i] * scale
                }
            }
        }

        // Recenter centroid around (0, 0)
        var sumX = 0.0
        var sumY = 0.0
        for i in 0..<count {
            sumX += xs[i].isFinite ? xs[i] : 0.0
            sumY += ys[i].isFinite ? ys[i] : 0.0
        }
        let meanX = sumX / Double(count)
        let meanY = sumY / Double(count)

        var out: [String: GraphPoint2D] = [:]
        out.reserveCapacity(count)
        for (i, node) in sortedNodes.enumerated() {
            let cx = (xs[i] - meanX)
            let cy = (ys[i] - meanY)
            out[node.id] = GraphPoint2D(
                x: cx.isFinite ? (cx * 100.0).rounded() / 100.0 : 0.0,
                y: cy.isFinite ? (cy * 100.0).rounded() / 100.0 : 0.0
            )
        }
        return out
    }

    internal static func extractBacklinkSnippet(
        from source: Note,
        matchingRawToken rawToken: String,
        isSourceLocked: Bool
    ) -> String {
        if isSourceLocked {
            return "已加锁"
        }
        let md = source.content["markdown"]?.stringValue ?? ""
        let html = source.content["html"]?.stringValue ?? ""
        let candidateBody = !md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? md
            : NoteCodec.stripHtml(html)
        let lines = candidateBody
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !rawToken.isEmpty,
               trimmed.range(of: rawToken, options: [.caseInsensitive]) != nil {
                return String(trimmed.prefix(120))
            }
        }
        return NoteCodec.extractSearchAndExcerpt(source).excerpt
    }

    // MARK: - Private Helpers

    private static func orderedNodeKeys(
        _ map: [String: [MountedNodeNoteRef]],
        orderedDescriptors: [DiagramNodeDescriptor]
    ) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for desc in orderedDescriptors where map[desc.id] != nil {
            if seen.insert(desc.id).inserted {
                result.append(desc.id)
            }
        }
        for key in map.keys.sorted() where !seen.contains(key) {
            result.append(key)
        }
        return result
    }

    private static func firstNonEmptyString(_ candidates: [String?]) -> String? {
        for raw in candidates {
            if let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
        }
        return nil
    }

    private static func isSubsequence(_ needle: String, in haystack: String) -> Bool {
        guard !needle.isEmpty else { return true }
        var idx = needle.startIndex
        for ch in haystack {
            if ch == needle[idx] {
                idx = needle.index(after: idx)
                if idx == needle.endIndex {
                    return true
                }
            }
        }
        return false
    }

    private static func regexReplace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func firstGroup(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = regex.firstMatch(in: text, range: range), m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }
}
