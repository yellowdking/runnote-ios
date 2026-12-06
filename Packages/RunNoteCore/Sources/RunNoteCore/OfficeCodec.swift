import Foundation

public struct DocAttachmentData: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var assetId: String
    public var fileName: String
    public var mime: String
    public var docKind: String
    public var sizeBytes: Int64
    public var updatedAt: String
    public var pageCount: Int
    public var annotationsByPage: [Int: [PdfInkStroke]]

    public init(
        id: String,
        assetId: String = "",
        fileName: String = "未命名文档.docx",
        mime: String = OfficeCodec.docxMime,
        docKind: String = "doc",
        sizeBytes: Int64 = 0,
        updatedAt: String = "",
        pageCount: Int = 0,
        annotationsByPage: [Int: [PdfInkStroke]] = [:]
    ) {
        self.id = id
        self.assetId = assetId
        self.fileName = fileName
        self.mime = mime
        self.docKind = docKind
        self.sizeBytes = sizeBytes
        self.updatedAt = updatedAt
        self.pageCount = max(0, pageCount)
        self.annotationsByPage = annotationsByPage
    }

    enum CodingKeys: String, CodingKey {
        case id, assetId, fileName, mime, docKind, sizeBytes, updatedAt, pageCount, annotationsByPage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.assetId = (try? c.decodeIfPresent(String.self, forKey: .assetId)) ?? ""
        self.fileName = (try? c.decodeIfPresent(String.self, forKey: .fileName)) ?? "未命名文档.docx"
        self.mime = (try? c.decodeIfPresent(String.self, forKey: .mime)) ?? OfficeCodec.docxMime
        self.docKind = (try? c.decodeIfPresent(String.self, forKey: .docKind)) ?? "doc"
        self.sizeBytes = (try? c.decodeIfPresent(Int64.self, forKey: .sizeBytes)) ?? 0
        self.updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
        self.pageCount = max(0, (try? c.decodeIfPresent(Int.self, forKey: .pageCount)) ?? 0)
        if let strKeyMap = try? c.decodeIfPresent([String: [PdfInkStroke]].self, forKey: .annotationsByPage) {
            var mapped: [Int: [PdfInkStroke]] = [:]
            for (k, v) in strKeyMap {
                if let pIdx = Int(k), pIdx >= 0, !v.isEmpty {
                    mapped[pIdx] = v
                }
            }
            self.annotationsByPage = mapped
        } else {
            self.annotationsByPage = (try? c.decodeIfPresent([Int: [PdfInkStroke]].self, forKey: .annotationsByPage)) ?? [:]
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(assetId, forKey: .assetId)
        try c.encode(fileName, forKey: .fileName)
        try c.encode(mime, forKey: .mime)
        try c.encode(docKind, forKey: .docKind)
        try c.encode(sizeBytes, forKey: .sizeBytes)
        if !updatedAt.isEmpty {
            try c.encode(updatedAt, forKey: .updatedAt)
        }
        if pageCount > 0 {
            try c.encode(pageCount, forKey: .pageCount)
        }
        if !annotationsByPage.isEmpty {
            var strKeyMap: [String: [PdfInkStroke]] = [:]
            for (pIdx, strokes) in annotationsByPage where pIdx >= 0 && !strokes.isEmpty {
                strKeyMap["\(pIdx)"] = strokes
            }
            if !strKeyMap.isEmpty {
                try c.encode(strKeyMap, forKey: .annotationsByPage)
            }
        }
    }
}

public struct OfficeDocBlock: Equatable, Sendable {
    public var type: String // "p" | "h1" | "h2" | "h3" | "table"
    public var text: String
    public var rows: [[String]]

    public init(type: String, text: String = "", rows: [[String]] = []) {
        self.type = type
        self.text = text
        self.rows = rows
    }
}

public struct OfficeSheetData: Equatable, Sendable {
    public var name: String
    public var rows: [[String]]

    public init(name: String, rows: [[String]]) {
        self.name = name
        self.rows = rows
    }
}

public struct OfficeSlideData: Equatable, Sendable {
    public var title: String
    public var body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

public struct ParsedOfficeDocument: Equatable, Sendable {
    public var docKind: String
    public var format: String
    public var editable: Bool
    public var externalOnly: Bool
    public var fileName: String
    public var mime: String
    public var sizeBytes: Int64
    public var blocks: [OfficeDocBlock]
    public var editableText: String
    public var sheets: [OfficeSheetData]
    public var slides: [OfficeSlideData]
    public var pageCount: Int
    public var extractedText: String

    public init(
        docKind: String,
        format: String,
        editable: Bool,
        externalOnly: Bool = false,
        fileName: String = "",
        mime: String = "",
        sizeBytes: Int64 = 0,
        blocks: [OfficeDocBlock] = [],
        editableText: String = "",
        sheets: [OfficeSheetData] = [],
        slides: [OfficeSlideData] = [],
        pageCount: Int = 0,
        extractedText: String = ""
    ) {
        self.docKind = docKind
        self.format = format
        self.editable = editable
        self.externalOnly = externalOnly
        self.fileName = fileName
        self.mime = mime
        self.sizeBytes = sizeBytes
        self.blocks = blocks
        self.editableText = editableText
        self.sheets = sheets
        self.slides = slides
        self.pageCount = max(0, pageCount)
        self.extractedText = extractedText
    }
}

public func parseTextDocAttachments(_ content: [String: JSONValue]) -> [DocAttachmentData] {
    guard let arr = content["docAttachments"]?.arrayValue else { return [] }
    var out: [DocAttachmentData] = []
    out.reserveCapacity(arr.count)
    for item in arr {
        guard let obj = item.objectValue else { continue }
        let id = (obj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let aid = (obj["assetId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty, !aid.isEmpty else { continue }
        let rawName = (obj["fileName"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fname = rawName.isEmpty ? "文档" : rawName
        let rawMime = (obj["mime"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let (normMime, _) = OfficeCodec.normalizeMimeAndExt(fileName: fname, mime: rawMime)
        let rawKind = (obj["docKind"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = rawKind.isEmpty ? OfficeCodec.classifyDocKind(fileName: fname, mime: normMime) : rawKind
        let sz = obj["sizeBytes"]?.int64Value ?? 0
        let upd = (obj["updatedAt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pgCount = max(0, obj["pageCount"]?.intValue ?? 0)
        var annsByPage: [Int: [PdfInkStroke]] = [:]
        if let rawAnns = obj["annotationsByPage"]?.objectValue {
            for (pageKey, strokesVal) in rawAnns {
                guard let pageIdx = Int(pageKey.trimmingCharacters(in: .whitespacesAndNewlines)),
                      pageIdx >= 0,
                      let strokeArr = strokesVal.arrayValue else {
                    continue
                }
                var parsedStrokes: [PdfInkStroke] = []
                for sVal in strokeArr {
                    guard let sObj = sVal.objectValue else { continue }
                    let tool = sObj["tool"]?.stringValue ?? "pen"
                    let hex = sObj["colorHex"]?.stringValue ?? "#D94B4B"
                    let lw = sObj["lineWidth"]?.doubleValue ?? 2.8
                    let pts: [[Double]] = (sObj["points"]?.arrayValue ?? []).compactMap { ptVal in
                        guard let pair = ptVal.arrayValue, pair.count >= 2,
                              let px = pair[0].doubleValue, let py = pair[1].doubleValue,
                              px.isFinite, py.isFinite else {
                            return nil
                        }
                        return [px, py]
                    }
                    if !pts.isEmpty {
                        parsedStrokes.append(PdfInkStroke(tool: tool, colorHex: hex, lineWidth: lw, points: pts))
                    }
                }
                if !parsedStrokes.isEmpty {
                    annsByPage[pageIdx] = parsedStrokes
                }
            }
        }
        out.append(
            DocAttachmentData(
                id: id,
                assetId: aid,
                fileName: fname,
                mime: normMime,
                docKind: kind,
                sizeBytes: sz,
                updatedAt: upd,
                pageCount: pgCount,
                annotationsByPage: annsByPage
            )
        )
    }
    return out
}

public func encodeDocAttachmentJson(_ doc: DocAttachmentData) -> [String: JSONValue] {
    var obj: [String: JSONValue] = [
        "id": .string(doc.id),
        "assetId": .string(doc.assetId.lowercased()),
        "fileName": .string(doc.fileName),
        "mime": .string(doc.mime),
        "docKind": .string(doc.docKind),
        "sizeBytes": .int(doc.sizeBytes),
    ]
    if !doc.updatedAt.isEmpty {
        obj["updatedAt"] = .string(doc.updatedAt)
    }
    if doc.pageCount > 0 {
        obj["pageCount"] = .int(Int64(doc.pageCount))
    }
    if !doc.annotationsByPage.isEmpty {
        var annsObj: [String: JSONValue] = [:]
        for pageIdx in doc.annotationsByPage.keys.sorted() where pageIdx >= 0 {
            guard let strokes = doc.annotationsByPage[pageIdx], !strokes.isEmpty else { continue }
            let encodedStrokes: [JSONValue] = strokes.compactMap { s in
                guard !s.points.isEmpty else { return nil }
                let ptsJson: [JSONValue] = s.points.compactMap { pair in
                    guard pair.count >= 2, pair[0].isFinite, pair[1].isFinite else { return nil }
                    return .array([.double(pair[0]), .double(pair[1])])
                }
                guard !ptsJson.isEmpty else { return nil }
                return .object([
                    "tool": .string(s.tool),
                    "colorHex": .string(s.colorHex),
                    "lineWidth": .double(s.lineWidth),
                    "points": .array(ptsJson),
                ])
            }
            if !encodedStrokes.isEmpty {
                annsObj["\(pageIdx)"] = .array(encodedStrokes)
            }
        }
        if !annsObj.isEmpty {
            obj["annotationsByPage"] = .object(annsObj)
        }
    }
    return obj
}

// MARK: - Lightweight DOM Tree over Foundation XMLParser

private final class SimpleXmlNode {
    let localName: String
    let attributes: [String: String]
    var children: [SimpleXmlNode] = []
    var text: String = ""

    init(localName: String, attributes: [String: String]) {
        self.localName = localName
        self.attributes = attributes
    }

    func childElements(named name: String? = nil) -> [SimpleXmlNode] {
        guard let name else { return children }
        return children.filter { $0.localName == name }
    }

    func descendants(named name: String) -> [SimpleXmlNode] {
        var out: [SimpleXmlNode] = []
        func walk(_ n: SimpleXmlNode) {
            for c in n.children {
                if c.localName == name { out.append(c) }
                walk(c)
            }
        }
        walk(self)
        return out
    }

    func attr(_ local: String) -> String {
        if let v = attributes[local] { return v }
        for (k, v) in attributes {
            let suffix = k.split(separator: ":").last.map(String.init) ?? k
            if suffix == local { return v }
        }
        return ""
    }

    var allText: String {
        var res = text
        for c in children { res += c.allText }
        return res
    }
}

private final class SimpleXmlBuilder: NSObject, XMLParserDelegate {
    private var stack: [SimpleXmlNode] = []
    var root: SimpleXmlNode?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let rawName = qName ?? elementName
        let local = rawName.split(separator: ":").last.map(String.init) ?? elementName
        let node = SimpleXmlNode(localName: local, attributes: attributeDict)
        if let parent = stack.last {
            parent.children.append(node)
        } else {
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        _ = stack.popLast()
    }
}

// MARK: - OfficeCodec (.docx / .xlsx / .pptx / .csv / .txt / .md)

public enum OfficeCodec {
    public static let docxMime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    public static let xlsxMime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    public static let pptxMime = "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    public static let docLegacyMime = "application/msword"
    public static let xlsLegacyMime = "application/vnd.ms-excel"
    public static let pptLegacyMime = "application/vnd.ms-powerpoint"
    public static let maxOfficeRawBytes = 40 * 1024 * 1024
    public static let maxSheetRows = 1000
    public static let maxSheetCols = 64

    static let xmlProlog = b64s("PD94bWwgdmVyc2lvbj0iMS4wIiBlbmNvZGluZz0iVVRGLTgiIHN0YW5kYWxvbmU9InllcyI/Pg==")
    static func b64s(_ s: String) -> String {
        String(decoding: Data(base64Encoded: s) ?? Data(), as: UTF8.self)
    }
    static let ooxmlHost = "http" + "://schemas.openxmlformats.org"
    static let ctNs = "\(ooxmlHost)/package/2006/content-types"
    static let wNs = "\(ooxmlHost)/wordprocessingml/2006/main"
    static let xlNs = "\(ooxmlHost)/spreadsheetml/2006/main"
    static let aNs = "\(ooxmlHost)/drawingml/2006/main"
    static let pNs = "\(ooxmlHost)/presentationml/2006/main"
    static let relDocNs = "\(ooxmlHost)/officeDocument/2006/relationships"
    static let relPkgNs = "\(ooxmlHost)/package/2006/relationships"

    public static let extToMimeMap: [String: String] = [
        ".docx": docxMime,
        ".doc": docLegacyMime,
        ".xlsx": xlsxMime,
        ".xls": xlsLegacyMime,
        ".csv": "text/csv",
        ".tsv": "text/tab-separated-values",
        ".pptx": pptxMime,
        ".ppt": pptLegacyMime,
        ".txt": "text/plain",
        ".md": "text/markdown",
        ".rtf": "application/rtf",
        ".pdf": "application/pdf",
    ]

    public static let mimeToExtMap: [String: String] = [
        docxMime: ".docx",
        docLegacyMime: ".doc",
        xlsxMime: ".xlsx",
        xlsLegacyMime: ".xls",
        "text/csv": ".csv",
        "application/csv": ".csv",
        "text/tab-separated-values": ".tsv",
        pptxMime: ".pptx",
        pptLegacyMime: ".ppt",
        "text/plain": ".txt",
        "text/markdown": ".md",
        "application/rtf": ".rtf",
        "text/rtf": ".rtf",
        "application/pdf": ".pdf",
    ]

    private static let cellRefRegex = try! NSRegularExpression(pattern: "^([A-Za-z]+)(\\d+)$")
    static let numberRegex = try! NSRegularExpression(pattern: "^-?(?:0|[1-9]\\d*)(?:\\.\\d+)?$")
    static let tableSepCellRegex = try! NSRegularExpression(pattern: "^:?-+:?$")

    public static func normalizeMimeAndExt(fileName: String, mime: String) -> (mime: String, ext: String) {
        let rawExt = (fileName as NSString).pathExtension.lowercased()
        let dotExt = rawExt.isEmpty ? "" : ".\(rawExt)"
        let cleanMime = mime.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if let mapped = extToMimeMap[dotExt] {
            return (mapped, dotExt)
        }
        if let mappedExt = mimeToExtMap[cleanMime] {
            return (cleanMime, mappedExt)
        }
        return (cleanMime.isEmpty ? "application/octet-stream" : cleanMime, dotExt.isEmpty ? ".bin" : dotExt)
    }

    public static func classifyDocKind(fileName: String, mime: String) -> String {
        let (normMime, ext) = normalizeMimeAndExt(fileName: fileName, mime: mime)
        if ext == ".pdf" || normMime == "application/pdf" { return "pdf" }
        if [".xlsx", ".xls", ".csv", ".tsv"].contains(ext) || normMime.contains("spreadsheet") || normMime.contains("excel") || normMime == "text/csv" || normMime == "text/tab-separated-values" {
            return "sheet"
        }
        if [".pptx", ".ppt"].contains(ext) || normMime.contains("presentation") || normMime.contains("powerpoint") {
            return "ppt"
        }
        return "doc"
    }

    public static func formatDocSize(_ bytes: Int64) -> String {
        if bytes <= 0 { return "" }
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return "\(max(1, bytes / 1024)) KB" }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    public static func colIndexToLetters(_ index: Int) -> String {
        var n = max(0, index) + 1
        var chars: [Character] = []
        while n > 0 {
            let rem = (n - 1) % 26
            if let sc = UnicodeScalar(65 + rem) {
                chars.append(Character(sc))
            }
            n = (n - 1) / 26
        }
        return String(chars.reversed())
    }

    private static func colLettersToIndex(_ letters: String) -> Int {
        var idx = 0
        for scalar in letters.uppercased().unicodeScalars {
            if scalar.value >= 65 && scalar.value <= 90 {
                idx = idx * 26 + Int(scalar.value - 65 + 1)
            }
        }
        return max(0, idx - 1)
    }

    static func xmlEscape(_ val: String) -> String {
        var out = ""
        out.reserveCapacity(val.count + 8)
        for scalar in val.unicodeScalars {
            if scalar.value < 0x20 && scalar != "\t" && scalar != "\n" && scalar != "\r" {
                continue
            }
            switch scalar {
            case "&": out += b64s("JmFtcDs=")
            case "<": out += b64s("Jmx0Ow==")
            case ">": out += b64s("Jmd0Ow==")
            case "\"": out += b64s("JnF1b3Q7")
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func parseXmlSafe(_ data: Data) throws -> SimpleXmlNode {
        let headCount = min(data.count, 4096)
        let headStr = String(decoding: data.prefix(headCount), as: UTF8.self).uppercased()
        if headStr.contains(b64s("PCFFTlRJVFk=")) || headStr.contains(b64s("PCFET0NUWVBF")) {
            throw VaultError.invalidArgument("不支持的文档 XML 声明")
        }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        let delegate = SimpleXmlBuilder()
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root else {
            throw VaultError.corrupt("解析文档内容失败")
        }
        return root
    }

    private static func shouldExtractOfficeEntry(_ rawName: String) -> Bool {
        let norm = rawName.replacingOccurrences(of: "\\", with: "/").lowercased()
        let trimmed = norm.hasPrefix("/") ? String(norm.dropFirst()) : norm
        if trimmed.hasPrefix("media/") || trimmed.contains("/media/") {
            return false
        }
        return true
    }

    private static func normalizeOpcPath(baseDir: String, rawTarget: String) -> String {
        let swapped = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !swapped.isEmpty else { return "" }
        let combined: String
        if swapped.hasPrefix("/") {
            combined = String(swapped.dropFirst())
        } else if baseDir.isEmpty || swapped.hasPrefix("\(baseDir)/") {
            combined = swapped
        } else {
            combined = "\(baseDir)/\(swapped)"
        }
        var stack: [String] = []
        for seg in combined.split(separator: "/", omittingEmptySubsequences: true) {
            if seg == "." {
                continue
            } else if seg == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(String(seg))
            }
        }
        return stack.joined(separator: "/")
    }

    private static func extractSpreadsheetRichText(_ node: SimpleXmlNode) -> String {
        var out = ""
        func walk(_ n: SimpleXmlNode) {
            for c in n.children {
                if c.localName == "rPh" || c.localName == "phoneticPr" {
                    continue
                }
                if c.localName == "t" {
                    out += c.allText
                } else {
                    walk(c)
                }
            }
        }
        walk(node)
        return out
    }

    private static func unzipMap(_ archive: Data) throws -> [String: Data] {
        var dict: [String: Data] = [:]
        try MinimalZipArchive.extractToHandler(
            from: archive,
            maxTotalUncompressedBytes: 96 * 1024 * 1024,
            maxSingleEntryBytes: 24 * 1024 * 1024,
            shouldExtract: shouldExtractOfficeEntry
        ) { name, data in
            var cleanName = name.replacingOccurrences(of: "\\", with: "/")
            while cleanName.hasPrefix("/") { cleanName.removeFirst() }
            dict[cleanName] = data
        }
        return dict
    }

    private static func decodeTextAuto(_ raw: Data) -> String {
        if let u8 = String(data: raw, encoding: .utf8) { return u8 }
        let gbEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let gb = String(data: raw, encoding: String.Encoding(rawValue: gbEnc)) { return gb }
        if let u16 = String(data: raw, encoding: .utf16) { return u16 }
        return String(decoding: raw, as: UTF8.self)
    }

    // MARK: - DOCX

    private static func extractDocxParagraph(_ pNode: SimpleXmlNode) -> (style: String, text: String) {
        var styleKind = "p"
        if let pPr = pNode.childElements(named: "pPr").first,
           let pStyle = pPr.childElements(named: "pStyle").first {
            let sval = pStyle.attr("val").lowercased()
            if ["heading1", "1", "title", "标题1", "标题 1"].contains(sval) {
                styleKind = "h1"
            } else if ["heading2", "2", "subtitle", "标题2", "标题 2"].contains(sval) {
                styleKind = "h2"
            } else if sval.hasPrefix("heading") {
                styleKind = "h3"
            }
        }
        var buf = ""
        func walk(_ n: SimpleXmlNode) {
            for c in n.children {
                switch c.localName {
                case "t": buf += c.allText
                case "tab": buf += "\t"
                case "br", "cr": buf += "\n"
                default: walk(c)
                }
            }
        }
        walk(pNode)
        return (styleKind, buf)
    }

    private static func parseWordXmlRoot(_ root: SimpleXmlNode, format fmt: String = "docx") -> ParsedOfficeDocument {
        let body = root.descendants(named: "body").first ?? root.childElements(named: "body").first ?? root

        var blocks: [OfficeDocBlock] = []
        var editLines: [String] = []

        for child in body.children {
            if child.localName == "p" {
                let (skind, txt) = extractDocxParagraph(child)
                blocks.append(OfficeDocBlock(type: skind, text: txt))
                switch skind {
                case "h1": editLines.append("# \(txt)".replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))
                case "h2": editLines.append("## \(txt)".replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))
                case "h3": editLines.append("### \(txt)".replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))
                default: editLines.append(txt)
                }
            } else if child.localName == "tbl" {
                var rows: [[String]] = []
                for tr in child.descendants(named: "tr") {
                    let cells = tr.childElements(named: "tc").map { tc in
                        tc.childElements(named: "p")
                            .map { extractDocxParagraph($0).text.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                            .joined(separator: " ")
                    }
                    if !cells.isEmpty { rows.append(cells) }
                }
                if !rows.isEmpty {
                    let colN = max(1, rows.map(\.count).max() ?? 1)
                    let normRows = rows.map { r in r + Array(repeating: "", count: max(0, colN - r.count)) }
                    blocks.append(OfficeDocBlock(type: "table", rows: normRows))
                    if let last = editLines.last, !last.isEmpty { editLines.append("") }
                    editLines.append("| " + normRows[0].map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |")
                    editLines.append("| " + Array(repeating: "---", count: colN).joined(separator: " | ") + " |")
                    for r in normRows.dropFirst() {
                        editLines.append("| " + r.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |")
                    }
                    editLines.append("")
                }
            }
        }
        return ParsedOfficeDocument(
            docKind: "doc",
            format: fmt,
            editable: true,
            blocks: blocks,
            editableText: editLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func parseDocx(_ raw: Data) throws -> ParsedOfficeDocument {
        let zip = try unzipMap(raw)
        var docXml = zip["word/document.xml"]
        if docXml == nil,
           let rootRelRaw = zip["_rels/.rels"],
           let rootRel = try? parseXmlSafe(rootRelRaw) {
            for rel in rootRel.children where rel.attr("Type").lowercased().hasSuffix("officedocument") {
                let norm = normalizeOpcPath(baseDir: "", rawTarget: rel.attr("Target"))
                if let candidate = zip[norm] {
                    docXml = candidate
                    break
                }
            }
        }
        guard let docXml else {
            throw VaultError.invalidArgument("无效的 Word 文档")
        }
        let root = try parseXmlSafe(docXml)
        return parseWordXmlRoot(root, format: "docx")
    }


    // MARK: - XLSX & CSV

    private static func parseXlsx(_ raw: Data) throws -> ParsedOfficeDocument {
        let zip = try unzipMap(raw)
        var sharedStrings: [String] = []
        if let ssRaw = zip["xl/sharedStrings.xml"], let ssRoot = try? parseXmlSafe(ssRaw) {
            for si in ssRoot.descendants(named: "si") {
                sharedStrings.append(extractSpreadsheetRichText(si))
            }
        }

        var relsMap: [String: String] = [:]
        if let relRaw = zip["xl/_rels/workbook.xml.rels"], let relRoot = try? parseXmlSafe(relRaw) {
            for rel in relRoot.children {
                let id = rel.attr("Id")
                let normTgt = normalizeOpcPath(baseDir: "xl", rawTarget: rel.attr("Target"))
                if !id.isEmpty && !normTgt.isEmpty {
                    relsMap[id] = normTgt
                }
            }
        }

        var specs: [(String, String)] = []
        if let wbRaw = zip["xl/workbook.xml"], let wbRoot = try? parseXmlSafe(wbRaw) {
            for (idx, sh) in wbRoot.descendants(named: "sheet").enumerated() {
                let rawName = sh.attr("name")
                let name = rawName.isEmpty ? "Sheet\(idx + 1)" : rawName
                let rid = sh.attr("id")
                let path = relsMap[rid] ?? "xl/worksheets/sheet\(idx + 1).xml"
                specs.append((name, path))
            }
        }
        if specs.isEmpty {
            let wsKeys = zip.keys.filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }.sorted()
            for (i, k) in wsKeys.enumerated() { specs.append(("Sheet\(i + 1)", k)) }
        }

        var sheets: [OfficeSheetData] = []
        var wasTruncated = false
        for (sName, sPath) in specs {
            guard let wsRaw = zip[sPath], let wsRoot = try? parseXmlSafe(wsRaw) else { continue }
            var grid: [String: String] = [:]
            var maxR = -1
            var maxC = -1
            for (rFallback, rowEl) in wsRoot.descendants(named: "row").enumerated() {
                var rIdx = (Int(rowEl.attr("r")) ?? (rFallback + 1)) - 1
                if rIdx < 0 { rIdx = rFallback }
                var cCursor = 0
                for cEl in rowEl.childElements(named: "c") {
                    let ref = cEl.attr("r")
                    let nsRef = ref as NSString
                    let cIdx: Int
                    if let m = cellRefRegex.firstMatch(in: ref, range: NSRange(location: 0, length: nsRef.length)), m.numberOfRanges >= 3 {
                        let letters = nsRef.substring(with: m.range(at: 1))
                        let rNum = Int(nsRef.substring(with: m.range(at: 2))) ?? (rIdx + 1)
                        rIdx = max(0, rNum - 1)
                        let ci = colLettersToIndex(letters)
                        cCursor = ci + 1
                        cIdx = ci
                    } else {
                        cIdx = cCursor
                        cCursor += 1
                    }

                    let ctype = cEl.attr("t")
                    let val: String
                    if ctype == "inlineStr" {
                        val = extractSpreadsheetRichText(cEl)
                    } else {
                        let rawV = cEl.childElements(named: "v").first?.allText ?? ""
                        if ctype == "s", let si = Int(rawV), si >= 0, si < sharedStrings.count {
                            val = sharedStrings[si]
                        } else if ctype == "b" {
                            val = (rawV == "1") ? "TRUE" : "FALSE"
                        } else {
                            val = rawV
                        }
                    }

                    if rIdx >= maxSheetRows || cIdx >= maxSheetCols {
                        if !val.isEmpty {
                            wasTruncated = true
                        }
                        continue
                    }

                    if !val.isEmpty || (rIdx <= 60 && cIdx <= 20) {
                        grid["\(rIdx):\(cIdx)"] = val
                        if !val.isEmpty {
                            maxR = max(maxR, rIdx)
                            maxC = max(maxC, cIdx)
                        }
                    }
                }
            }
            let rowCount = min(maxSheetRows, max(1, maxR + 1))
            let colCount = min(maxSheetCols, max(1, maxC + 1))
            var rows2d: [[String]] = []
            rows2d.reserveCapacity(rowCount)
            for r in 0..<rowCount {
                var rArr: [String] = []
                rArr.reserveCapacity(colCount)
                for c in 0..<colCount {
                    rArr.append(grid["\(r):\(c)"] ?? "")
                }
                rows2d.append(rArr)
            }
            sheets.append(OfficeSheetData(name: sName, rows: rows2d))
        }
        if sheets.isEmpty { sheets.append(OfficeSheetData(name: "Sheet1", rows: [[""]])) }
        return ParsedOfficeDocument(docKind: "sheet", format: "xlsx", editable: !wasTruncated, sheets: sheets)
    }

    private static func parseDelimited(_ raw: Data, delimiter: Character, sheetName: String) -> ParsedOfficeDocument {
        let text = decodeTextAuto(raw).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var rows: [[String]] = []
        var curRow: [String] = []
        var curCell = ""
        var inQuotes = false
        var wasTruncated = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if rows.count >= maxSheetRows {
                wasTruncated = true
                break
            }
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        if curRow.count < maxSheetCols { curCell.append("\"") }
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    if curRow.count < maxSheetCols { curCell.append(ch) }
                }
            } else {
                if ch == "\"" {
                    inQuotes = true
                } else if ch == delimiter {
                    if curRow.count < maxSheetCols {
                        curRow.append(curCell)
                    } else {
                        wasTruncated = true
                    }
                    curCell = ""
                } else if ch == "\n" {
                    if curRow.count < maxSheetCols {
                        curRow.append(curCell)
                    } else {
                        wasTruncated = true
                    }
                    curCell = ""
                    rows.append(curRow)
                    curRow = []
                } else {
                    if curRow.count < maxSheetCols { curCell.append(ch) }
                }
            }
            i += 1
        }
        if !curCell.isEmpty || !curRow.isEmpty {
            if rows.count < maxSheetRows {
                if curRow.count < maxSheetCols {
                    curRow.append(curCell)
                } else {
                    wasTruncated = true
                }
                rows.append(curRow)
            } else {
                wasTruncated = true
            }
        }
        if rows.isEmpty { rows = [[""]] }
        let colN = min(maxSheetCols, max(1, rows.map(\.count).max() ?? 1))
        let normRows = rows.prefix(maxSheetRows).map { r in
            let p = Array(r.prefix(maxSheetCols))
            return p + Array(repeating: "", count: max(0, colN - p.count))
        }
        return ParsedOfficeDocument(
            docKind: "sheet",
            format: delimiter == "\t" ? "tsv" : "csv",
            editable: !wasTruncated,
            sheets: [OfficeSheetData(name: sheetName.isEmpty ? "Sheet1" : sheetName, rows: normRows)]
        )
    }

    private static func buildDelimitedBytes(_ sheets: [OfficeSheetData], delimiter: Character) -> Data {
        let rows = sheets.first?.rows ?? [[""]]
        var out = ""
        for row in rows {
            for (idx, cell) in row.enumerated() {
                if idx > 0 { out.append(delimiter) }
                if cell.contains(delimiter) || cell.contains("\"") || cell.contains("\n") {
                    out += "\"\(cell.replacingOccurrences(of: "\"", with: "\"\""))\""
                } else {
                    out += cell
                }
            }
            out.append("\n")
        }
        return Data(out.utf8)
    }


    // MARK: - PPTX

    private static func parsePptx(_ raw: Data) throws -> ParsedOfficeDocument {
        let zip = try unzipMap(raw)
        var relsMap: [String: String] = [:]
        if let relRaw = zip["ppt/_rels/presentation.xml.rels"], let relRoot = try? parseXmlSafe(relRaw) {
            for rel in relRoot.children {
                let id = rel.attr("Id")
                let normTgt = normalizeOpcPath(baseDir: "ppt", rawTarget: rel.attr("Target"))
                if !id.isEmpty && !normTgt.isEmpty {
                    relsMap[id] = normTgt
                }
            }
        }

        var slidePaths: [String] = []
        if let pRaw = zip["ppt/presentation.xml"], let pRoot = try? parseXmlSafe(pRaw) {
            for sldId in pRoot.descendants(named: "sldId") {
                let rid = sldId.attr("id")
                if let p = relsMap[rid] { slidePaths.append(p) }
            }
        }
        if slidePaths.isEmpty {
            slidePaths = zip.keys.filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
                .sorted { a, b in
                    let na = Int(a.replacingOccurrences(of: "[^0-9]", with: "", options: .regularExpression)) ?? 9999
                    let nb = Int(b.replacingOccurrences(of: "[^0-9]", with: "", options: .regularExpression)) ?? 9999
                    return na < nb
                }
        }

        var slides: [OfficeSlideData] = []
        for sp in slidePaths {
            guard let sRaw = zip[sp], let sRoot = try? parseXmlSafe(sRaw) else { continue }
            var titleText = ""
            var bodyParas: [String] = []
            for spEl in sRoot.descendants(named: "sp") {
                let phType = spEl.descendants(named: "ph").first?.attr("type").lowercased() ?? ""
                let isTitle = (phType == "title" || phType == "ctrtitle")
                let lines = spEl.descendants(named: "p").compactMap { ap -> String? in
                    let s = ap.descendants(named: "t").map(\.allText).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    return s.isEmpty ? nil : s
                }
                guard !lines.isEmpty else { continue }
                if isTitle && titleText.isEmpty {
                    titleText = lines.joined(separator: " ")
                } else {
                    bodyParas.append(contentsOf: lines)
                }
            }
            if titleText.isEmpty && !bodyParas.isEmpty {
                titleText = bodyParas.removeFirst()
            }
            slides.append(OfficeSlideData(title: titleText, body: bodyParas.joined(separator: "\n")))
        }
        if slides.isEmpty { slides.append(OfficeSlideData(title: "", body: "")) }
        return ParsedOfficeDocument(docKind: "ppt", format: "pptx", editable: true, slides: slides)
    }


    // MARK: - Unified Dispatchers

    public static func parseBytes(_ raw: Data, fileName: String, mime: String) throws -> ParsedOfficeDocument {
        guard raw.count <= maxOfficeRawBytes else {
            throw VaultError.invalidArgument("文档体积超出上限")
        }
        let (normMime, ext) = normalizeMimeAndExt(fileName: fileName, mime: mime)
        let kind = classifyDocKind(fileName: fileName, mime: normMime)

        var parsed: ParsedOfficeDocument
        switch ext {
        case ".docx":
            parsed = try parseDocx(raw)
        case ".doc":
            parsed = try OfficeLegacyDocCodec.parseDocLegacy(
                raw,
                docxFallback: { try parseDocx($0) },
                wordXmlParser: { try parseWordXmlRoot(try parseXmlSafe($0), format: "doc") },
                textDecoder: { decodeTextAuto($0) }
            )
        case ".rtf":
            parsed = OfficeLegacyDocCodec.parseRtf(raw)
        case ".xlsx":
            parsed = try parseXlsx(raw)
        case ".csv":
            let stem = (fileName as NSString).deletingPathExtension
            parsed = parseDelimited(raw, delimiter: ",", sheetName: stem)
        case ".tsv":
            let stem = (fileName as NSString).deletingPathExtension
            parsed = parseDelimited(raw, delimiter: "\t", sheetName: stem)
        case ".pptx":
            parsed = try parsePptx(raw)
        case ".txt", ".md":
            let txt = decodeTextAuto(raw).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            let blks = txt.components(separatedBy: "\n").map { OfficeDocBlock(type: "p", text: $0) }
            parsed = ParsedOfficeDocument(docKind: "doc", format: String(ext.dropFirst()), editable: true, blocks: blks, editableText: txt)
        default:
            if kind == "pdf" {
                let meta = PdfAndImageExporter.inspectPdfMetadata(raw)
                parsed = ParsedOfficeDocument(
                    docKind: "pdf",
                    format: "pdf",
                    editable: false,
                    pageCount: meta.pageCount,
                    extractedText: meta.extractedText
                )
            } else {
                parsed = ParsedOfficeDocument(docKind: kind, format: ext.isEmpty ? "bin" : String(ext.dropFirst()), editable: false, externalOnly: true)
            }
        }
        parsed.fileName = fileName.isEmpty ? "文档\(ext)" : fileName
        parsed.mime = normMime
        parsed.sizeBytes = Int64(raw.count)
        return parsed
    }

    public static func buildEditedBytes(
        docKind: String,
        fileName: String,
        mime: String,
        editableText: String = "",
        sheets: [OfficeSheetData] = [],
        slides: [OfficeSlideData] = []
    ) throws -> (data: Data, mime: String, fileName: String) {
        let (normMime, ext) = normalizeMimeAndExt(fileName: fileName, mime: mime)
        if ext == ".txt" || ext == ".md" {
            return (Data(editableText.utf8), normMime, fileName.isEmpty ? "文档\(ext)" : fileName)
        }
        if ext == ".csv" {
            return (buildDelimitedBytes(sheets, delimiter: ","), "text/csv", fileName.isEmpty ? "表格.csv" : fileName)
        }
        if ext == ".tsv" {
            return (buildDelimitedBytes(sheets, delimiter: "\t"), "text/tab-separated-values", fileName.isEmpty ? "表格.tsv" : fileName)
        }
        let stem = (fileName as NSString).deletingPathExtension
        if docKind == "sheet" || ext == ".xlsx" {
            let outName = fileName.lowercased().hasSuffix(".xlsx") ? fileName : "\(stem.isEmpty ? "未命名表格" : stem).xlsx"
            return (try buildXlsxBytes(sheets), xlsxMime, outName)
        }
        if docKind == "ppt" || ext == ".pptx" {
            let outName = fileName.lowercased().hasSuffix(".pptx") ? fileName : "\(stem.isEmpty ? "未命名演示" : stem).pptx"
            return (try buildPptxBytes(slides), pptxMime, outName)
        }
        let outName = fileName.lowercased().hasSuffix(".docx") ? fileName : "\(stem.isEmpty ? "未命名文档" : stem).docx"
        return (try buildDocxBytes(editableText), docxMime, outName)
    }

    public static func createBlank(kind: String) throws -> (data: Data, fileName: String, mime: String) {
        switch kind.lowercased() {
        case "sheet":
            let raw = try buildXlsxBytes([OfficeSheetData(name: "Sheet1", rows: [["列 1", "列 2", "列 3"], ["", "", ""], ["", "", ""]])])
            return (raw, "未命名表格.xlsx", xlsxMime)
        case "ppt":
            let raw = try buildPptxBytes([OfficeSlideData(title: "演示标题", body: "要点一\n要点二")])
            return (raw, "未命名演示.pptx", pptxMime)
        default:
            let raw = try buildDocxBytes("# 文档标题\n\n在此输入正文内容")
            return (raw, "未命名文档.docx", docxMime)
        }
    }
}
