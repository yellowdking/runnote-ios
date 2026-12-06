import Foundation

/// Metadata and pluggable behavior descriptor for a RunNote document type (`text`, `sketch`, `mindmap`, `topology`, `voice`, or custom).
public struct NoteTypeDescriptor: Sendable {
    public let typeId: String
    public let defaultTitle: String
    public let defaultContentBuilder: @Sendable () -> [String: JSONValue]
    public let searchAndExcerptExtractor: @Sendable (Note) -> (searchText: String, excerpt: String)
    public let markdownExporter: (@Sendable (Note) -> String)?

    public init(
        typeId: String,
        defaultTitle: String,
        defaultContentBuilder: @escaping @Sendable () -> [String: JSONValue],
        searchAndExcerptExtractor: @escaping @Sendable (Note) -> (searchText: String, excerpt: String),
        markdownExporter: (@Sendable (Note) -> String)? = nil
    ) {
        self.typeId = typeId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.defaultTitle = defaultTitle
        self.defaultContentBuilder = defaultContentBuilder
        self.searchAndExcerptExtractor = searchAndExcerptExtractor
        self.markdownExporter = markdownExporter
    }
}

/// Pluggable search-text & fallback-excerpt extractor for inline HTML or JSON attachment blocks.
public struct NoteBlockExtractor: Sendable {
    public let id: String
    public let extractSearchTerms: @Sendable (_ content: [String: JSONValue], _ html: String, _ markdown: String) -> [String]
    public let fallbackExcerpt: (@Sendable (_ content: [String: JSONValue], _ html: String, _ markdown: String) -> String?)?

    public init(
        id: String,
        extractSearchTerms: @escaping @Sendable (_ content: [String: JSONValue], _ html: String, _ markdown: String) -> [String],
        fallbackExcerpt: (@Sendable (_ content: [String: JSONValue], _ html: String, _ markdown: String) -> String?)? = nil
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.extractSearchTerms = extractSearchTerms
        self.fallbackExcerpt = fallbackExcerpt
    }
}

/// Thread-safe registry for RunNote note types and inline HTML/JSON block search extractors (`v3.5.0`).
public final class NoteBlockRegistry: @unchecked Sendable {
    public static let shared = NoteBlockRegistry()

    private static let wsCollapseRegex = try! NSRegularExpression(pattern: "\\s+")
    private static let textAssetScanRegex = try! NSRegularExpression(
        pattern: #"(?:data-asset-id=["']|asset://)([a-f0-9]{64})"#,
        options: [.caseInsensitive]
    )
    private static let mdInlineAssetImgRegex = try! NSRegularExpression(
        pattern: "!\\[[^\\]]*\\]\\(asset://[a-f0-9]{64}\\)",
        options: [.caseInsensitive]
    )
    private static let mdInlineVoiceRegex = try! NSRegularExpression(
        pattern: "!\\[[^\\]]*\\]\\(voice://[A-Za-z0-9_-]{1,96}\\)",
        options: [.caseInsensitive]
    )
    private static let mdInlineDocRegex = try! NSRegularExpression(
        pattern: "!\\[[^\\]]*\\]\\(doc://[A-Za-z0-9_-]{1,96}\\)",
        options: [.caseInsensitive]
    )

    private let lock = NSLock()
    private var typeDescriptors: [String: NoteTypeDescriptor] = [:]
    private var blockExtractorOrder: [String] = []
    private var blockExtractorsById: [String: NoteBlockExtractor] = [:]

    public init(includeBuiltins: Bool = true) {
        if includeBuiltins {
            installBuiltinsUnlocked()
        }
    }

    // MARK: - Registration API

    public func registerNoteType(_ descriptor: NoteTypeDescriptor) {
        guard !descriptor.typeId.isEmpty else { return }
        lock.lock()
        typeDescriptors[descriptor.typeId] = descriptor
        lock.unlock()
    }

    public func unregisterNoteType(_ typeId: String) {
        let key = typeId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        lock.lock()
        typeDescriptors.removeValue(forKey: key)
        lock.unlock()
    }

    public func descriptor(forType typeId: String) -> NoteTypeDescriptor? {
        let key = typeId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        lock.lock()
        defer { lock.unlock() }
        return typeDescriptors[key]
    }

    public func isRegisteredNoteType(_ typeId: String) -> Bool {
        let key = typeId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        return typeDescriptors[key] != nil
    }

    public func registeredNoteTypes() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(typeDescriptors.keys)
    }

    public func registerBlockExtractor(_ extractor: NoteBlockExtractor) {
        let key = extractor.id
        guard !key.isEmpty else { return }
        lock.lock()
        if blockExtractorsById[key] == nil {
            blockExtractorOrder.append(key)
        }
        blockExtractorsById[key] = extractor
        lock.unlock()
    }

    public func registerBlockExtractor(
        id: String,
        fallbackExcerpt: (@Sendable (_ content: [String: JSONValue], _ html: String, _ markdown: String) -> String?)? = nil,
        extractSearchTerms: @escaping @Sendable (_ content: [String: JSONValue], _ html: String, _ markdown: String) -> [String]
    ) {
        registerBlockExtractor(
            NoteBlockExtractor(
                id: id,
                extractSearchTerms: extractSearchTerms,
                fallbackExcerpt: fallbackExcerpt
            )
        )
    }

    public func unregisterBlockExtractor(id: String) {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        blockExtractorsById.removeValue(forKey: key)
        blockExtractorOrder.removeAll { $0 == key }
        lock.unlock()
    }

    public func registeredBlockExtractorIds() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return blockExtractorOrder
    }

    public func resetToBuiltins() {
        lock.lock()
        typeDescriptors.removeAll()
        blockExtractorOrder.removeAll()
        blockExtractorsById.removeAll()
        installBuiltinsUnlocked()
        lock.unlock()
    }

    // MARK: - Dispatch Helpers

    public func defaultTitle(forType typeId: String) -> String {
        if let desc = descriptor(forType: typeId) {
            return desc.defaultTitle
        }
        return descriptor(forType: "text")?.defaultTitle ?? "未命名图文笔记"
    }

    public func defaultContent(forType typeId: String) -> [String: JSONValue] {
        if let desc = descriptor(forType: typeId) {
            return desc.defaultContentBuilder()
        }
        return descriptor(forType: "text")?.defaultContentBuilder() ?? [
            "html": .string("<p></p>"),
            "markdown": .string(""),
            "embeds": .array([]),
        ]
    }

    public func extractSearchAndExcerpt(for note: Note) -> (searchText: String, excerpt: String) {
        let normalizedType = note.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let (desc, extractors): (NoteTypeDescriptor?, [NoteBlockExtractor]) = {
            lock.lock()
            defer { lock.unlock() }
            let d = typeDescriptors[normalizedType]
            let list = blockExtractorOrder.compactMap { blockExtractorsById[$0] }
            return (d, list)
        }()

        var parts: [String] = []
        var excerpt = ""

        if let desc {
            let base = desc.searchAndExcerptExtractor(note)
            if !base.searchText.isEmpty {
                parts.append(base.searchText)
            }
            excerpt = base.excerpt
        }

        let effectiveContent: [String: JSONValue]
        if normalizedType == "text" {
            effectiveContent = NoteCodec.sanitizeTextNoteContent(note.content)
        } else {
            effectiveContent = note.content
        }
        let htmlStr = effectiveContent["html"]?.stringValue ?? ""
        let mdStr = effectiveContent["markdown"]?.stringValue ?? ""

        for ext in extractors {
            if normalizedType != "text" && ext.id.hasPrefix("builtin.text.") {
                continue
            }
            let extracted = ext.extractSearchTerms(effectiveContent, htmlStr, mdStr)
            for term in extracted {
                let clean = term.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    parts.append(clean)
                }
            }
            if excerpt.isEmpty,
               let fallback = ext.fallbackExcerpt?(effectiveContent, htmlStr, mdStr)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !fallback.isEmpty {
                excerpt = String(fallback.prefix(96))
            }
        }

        let joined = Self.collapseWhitespace(parts.joined(separator: " "))
        return (String(joined.prefix(4000)), excerpt)
    }

    internal func extractBodySearchTextExcludingAttachmentsAndVoice(for note: Note) -> String {
        let normalizedType = note.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedType == "voice" {
            return ""
        }
        let (desc, extractors): (NoteTypeDescriptor?, [NoteBlockExtractor]) = {
            lock.lock()
            defer { lock.unlock() }
            let d = typeDescriptors[normalizedType]
            let list = blockExtractorOrder.compactMap { blockExtractorsById[$0] }
            return (d, list)
        }()

        var parts: [String] = []
        if let desc {
            let base = desc.searchAndExcerptExtractor(note)
            if !base.searchText.isEmpty {
                parts.append(base.searchText)
            }
        }

        let effectiveContent: [String: JSONValue] = (normalizedType == "text")
            ? NoteCodec.sanitizeTextNoteContent(note.content)
            : note.content
        let htmlStr = effectiveContent["html"]?.stringValue ?? ""
        let mdStr = effectiveContent["markdown"]?.stringValue ?? ""

        for ext in extractors {
            if ext.id == "builtin.text.voiceClips" || ext.id == "builtin.text.docs" {
                continue
            }
            if normalizedType != "text" && ext.id.hasPrefix("builtin.text.") {
                continue
            }
            let extracted = ext.extractSearchTerms(effectiveContent, htmlStr, mdStr)
            for term in extracted {
                let clean = term.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    parts.append(clean)
                }
            }
        }

        return String(Self.collapseWhitespace(parts.joined(separator: " ")).prefix(16_000))
    }

    public func exportMarkdownBody(for note: Note) -> String? {
        descriptor(forType: note.type)?.markdownExporter?(note)
    }

    // MARK: - Built-in Note Types & Inline Block Extractors

    private func installBuiltinsUnlocked() {
        typeDescriptors["text"] = NoteTypeDescriptor(
            typeId: "text",
            defaultTitle: "未命名图文笔记",
            defaultContentBuilder: {
                [
                    "html": .string("<p></p>"),
                    "markdown": .string(""),
                    "embeds": .array([]),
                ]
            },
            searchAndExcerptExtractor: { note in
                Self.extractBuiltinTextNoteBase(note)
            }
        )

        typeDescriptors["voice"] = NoteTypeDescriptor(
            typeId: "voice",
            defaultTitle: "未命名语音笔记",
            defaultContentBuilder: {
                encodeVoiceNoteContent(VoiceClipData(id: "voice", title: "未命名语音笔记"))
            },
            searchAndExcerptExtractor: { note in
                Self.extractBuiltinVoiceNote(note)
            }
        )

        typeDescriptors["mindmap"] = NoteTypeDescriptor(
            typeId: "mindmap",
            defaultTitle: "未命名思维导图",
            defaultContentBuilder: {
                [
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
            },
            searchAndExcerptExtractor: { note in
                Self.extractBuiltinMindmapNote(note)
            }
        )

        typeDescriptors["topology"] = NoteTypeDescriptor(
            typeId: "topology",
            defaultTitle: "未命名网络拓扑",
            defaultContentBuilder: {
                [
                    "gridSnap": .bool(true),
                    "showGrid": .bool(true),
                    "viewport": .object(["x": .int(0), "y": .int(0), "zoom": .int(1)]),
                    "groups": .array([]),
                    "nodes": .array([]),
                    "links": .array([]),
                ]
            },
            searchAndExcerptExtractor: { note in
                Self.extractBuiltinTopologyNote(note)
            }
        )

        typeDescriptors["sketch"] = NoteTypeDescriptor(
            typeId: "sketch",
            defaultTitle: "未命名涂鸦画板",
            defaultContentBuilder: {
                [
                    "background": .string("dot"),
                    "viewport": .object(["x": .int(0), "y": .int(0), "zoom": .int(1)]),
                    "strokes": .array([]),
                    "shapes": .array([]),
                ]
            },
            searchAndExcerptExtractor: { note in
                Self.extractBuiltinSketchNote(note)
            }
        )

        let builtinExtractors: [NoteBlockExtractor] = [
            NoteBlockExtractor(
                id: "builtin.text.diagrams",
                extractSearchTerms: { content, _, _ in
                    NoteCodec.extractLinkedDiagrams(content: content)
                        .map(\.title)
                        .filter { !$0.isEmpty }
                }
            ),
            NoteBlockExtractor(
                id: "builtin.text.docs",
                extractSearchTerms: { content, _, _ in
                    parseTextDocAttachments(content)
                        .map(\.fileName)
                        .filter { !$0.isEmpty }
                }
            ),
            NoteBlockExtractor(
                id: "builtin.text.voiceClips",
                extractSearchTerms: { content, _, _ in
                    var terms: [String] = []
                    for vc in parseTextVoiceClips(content) {
                        if !vc.title.isEmpty { terms.append(vc.title) }
                        if !vc.transcript.isEmpty { terms.append(vc.transcript) }
                        if let tr = vc.translation?.text, !tr.isEmpty { terms.append(tr) }
                        if !vc.summaryNote.isEmpty { terms.append(vc.summaryNote) }
                        for ann in vc.annotations where !ann.text.isEmpty {
                            terms.append(ann.text)
                        }
                    }
                    return terms
                }
            ),
        ]

        for ext in builtinExtractors {
            blockExtractorOrder.append(ext.id)
            blockExtractorsById[ext.id] = ext
        }
    }

    private static func extractBuiltinTextNoteBase(_ note: Note) -> (searchText: String, excerpt: String) {
        let sanitized = NoteCodec.sanitizeTextNoteContent(note.content)
        let htmlStr = sanitized["html"]?.stringValue ?? ""
        let mdStr = sanitized["markdown"]?.stringValue ?? ""
        let rawPlain = NoteCodec.stripHtml(htmlStr).isEmpty
            ? NoteCodec.stripHtml(NoteCodec.markdownToHtml(mdStr))
            : NoteCodec.stripHtml(htmlStr)
        let strippedMedia = regexReplace(
            mdInlineDocRegex,
            in: regexReplace(mdInlineVoiceRegex, in: regexReplace(mdInlineAssetImgRegex, in: rawPlain, with: " "), with: " "),
            with: " "
        )
        let plain = collapseWhitespace(strippedMedia)

        let diagrams = NoteCodec.extractLinkedDiagrams(content: sanitized)
        let docAtts = parseTextDocAttachments(sanitized)
        let voiceClips = parseTextVoiceClips(sanitized)

        let combined = "\(htmlStr)\n\(mdStr)"
        let matches = textAssetScanRegex.matches(
            in: combined,
            range: NSRange(combined.startIndex..<combined.endIndex, in: combined)
        )
        var uniqueAssets = Set<String>()
        for m in matches {
            if let r = Range(m.range(at: 1), in: combined) {
                uniqueAssets.insert(combined[r].lowercased())
            }
        }
        let imgCount = uniqueAssets.count

        let excerpt: String
        if !plain.isEmpty {
            excerpt = String(plain.prefix(96))
        } else if !docAtts.isEmpty {
            excerpt = "[文档 · \(docAtts.count)]"
        } else if !voiceClips.isEmpty {
            if let firstTx = voiceClips.first(where: { !$0.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.transcript {
                excerpt = String(firstTx.prefix(96))
            } else {
                excerpt = "[语音 · \(voiceClips.count)段]"
            }
        } else if imgCount > 0 {
            excerpt = "[图片 · \(imgCount)张]"
        } else if !diagrams.isEmpty {
            excerpt = "[关联图示 · \(diagrams.count)]"
        } else {
            excerpt = ""
        }

        return (plain, excerpt)
    }

    private static func extractBuiltinVoiceNote(_ note: Note) -> (searchText: String, excerpt: String) {
        let vData = parseVoiceNoteContent(note.content)
        var parts: [String] = []
        if !vData.transcript.isEmpty { parts.append(vData.transcript) }
        if let tr = vData.translation?.text, !tr.isEmpty { parts.append(tr) }
        if !vData.summaryNote.isEmpty { parts.append(vData.summaryNote) }
        for ann in vData.annotations where !ann.text.isEmpty {
            parts.append(ann.text)
        }
        let cleanTx = collapseWhitespace(vData.transcript)
        let cleanMemo = collapseWhitespace(vData.summaryNote)
        let excerpt: String
        if !cleanTx.isEmpty {
            excerpt = String(cleanTx.prefix(96))
        } else if !vData.annotations.isEmpty {
            let joinedAnns = vData.annotations.prefix(3)
                .map { "[\(formatAudioDurationMs($0.timestampMs))] \($0.text)" }
                .joined(separator: " · ")
            excerpt = String(joinedAnns.prefix(96))
        } else if !cleanMemo.isEmpty {
            excerpt = String(cleanMemo.prefix(96))
        } else if !vData.segments.isEmpty || vData.durationMs > 0 {
            excerpt = "[语音 · \(formatAudioDurationMs(vData.durationMs))]"
        } else {
            excerpt = "空白语音笔记"
        }
        return (collapseWhitespace(parts.joined(separator: " ")), excerpt)
    }

    private static func extractBuiltinMindmapNote(_ note: Note) -> (searchText: String, excerpt: String) {
        var labels: [String] = []
        var memos: [String] = []
        if let nodesObj = note.content["nodes"]?.objectValue {
            for (_, val) in nodesObj {
                if let t = val["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                    labels.append(t)
                }
                if let memo = val["notes"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !memo.isEmpty {
                    memos.append(memo)
                }
            }
        }
        let parts = labels + memos
        let excerpt = String(labels.prefix(5).joined(separator: " · ").prefix(96))
        return (collapseWhitespace(parts.joined(separator: " ")), excerpt)
    }

    private static func extractBuiltinTopologyNote(_ note: Note) -> (searchText: String, excerpt: String) {
        let content = note.content
        var parts: [String] = []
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
        let excerpt = nodes.isEmpty
            ? "空白网络拓扑"
            : String("\(nodes.count) 台设备 · \(devNames.prefix(4).joined(separator: " / "))".prefix(96))
        return (collapseWhitespace(parts.joined(separator: " ")), excerpt)
    }

    private static func extractBuiltinSketchNote(_ note: Note) -> (searchText: String, excerpt: String) {
        let content = note.content
        let shapes = content["shapes"]?.arrayValue ?? []
        let strokes = content["strokes"]?.arrayValue ?? []
        var texts: [String] = []
        for sh in shapes {
            let kind = (sh["type"]?.stringValue ?? sh["kind"]?.stringValue ?? "").lowercased()
            if kind == "text", let txt = sh["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !txt.isEmpty {
                texts.append(txt)
            }
        }
        let excerpt: String
        if !texts.isEmpty {
            excerpt = String(texts.prefix(4).joined(separator: " · ").prefix(96))
        } else if !strokes.isEmpty || !shapes.isEmpty {
            excerpt = "\(strokes.count) 笔手绘 · \(shapes.count) 个图形"
        } else {
            excerpt = "空白涂鸦画板"
        }
        return (collapseWhitespace(texts.joined(separator: " ")), excerpt)
    }

    private static func regexReplace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func collapseWhitespace(_ raw: String) -> String {
        regexReplace(wsCollapseRegex, in: raw, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
