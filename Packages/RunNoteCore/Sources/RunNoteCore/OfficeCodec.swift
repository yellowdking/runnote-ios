import Foundation

public struct DocAttachmentData: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var assetId: String
    public var fileName: String
    public var mime: String
    public var docKind: String
    public var sizeBytes: Int64
    public var updatedAt: String

    public init(
        id: String,
        assetId: String = "",
        fileName: String = "未命名文档.docx",
        mime: String = OfficeCodec.docxMime,
        docKind: String = "doc",
        sizeBytes: Int64 = 0,
        updatedAt: String = ""
    ) {
        self.id = id
        self.assetId = assetId
        self.fileName = fileName
        self.mime = mime
        self.docKind = docKind
        self.sizeBytes = sizeBytes
        self.updatedAt = updatedAt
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
        slides: [OfficeSlideData] = []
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
        let sz = Int64(obj["sizeBytes"]?.intValue ?? 0)
        let upd = (obj["updatedAt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        out.append(DocAttachmentData(id: id, assetId: aid, fileName: fname, mime: normMime, docKind: kind, sizeBytes: sz, updatedAt: upd))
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
        "sizeBytes": .number(Double(doc.sizeBytes)),
    ]
    if !doc.updatedAt.isEmpty {
        obj["updatedAt"] = .string(doc.updatedAt)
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

    private static let wNs = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let xlNs = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let aNs = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let pNs = "http://schemas.openxmlformats.org/presentationml/2006/main"
    private static let relDocNs = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let relPkgNs = "http://schemas.openxmlformats.org/package/2006/relationships"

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
    private static let numberRegex = try! NSRegularExpression(pattern: "^-?(?:0|[1-9]\\d*)(?:\\.\\d+)?$")
    private static let tableSepCellRegex = try! NSRegularExpression(pattern: "^:?-+:?$")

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

    private static func xmlEscape(_ val: String) -> String {
        var out = ""
        out.reserveCapacity(val.count + 8)
        for scalar in val.unicodeScalars {
            if scalar.value < 0x20 && scalar != "\t" && scalar != "\n" && scalar != "\r" {
                continue
            }
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func parseXmlSafe(_ data: Data) throws -> SimpleXmlNode {
        let headCount = min(data.count, 4096)
        let headStr = String(decoding: data.prefix(headCount), as: UTF8.self).uppercased()
        if headStr.contains("<!ENTITY") || headStr.contains("<!DOCTYPE") {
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

    private static func unzipMap(_ archive: Data) throws -> [String: Data] {
        let list = try MinimalZipArchive.extractAll(
            from: archive,
            maxTotalUncompressedBytes: 96 * 1024 * 1024,
            maxSingleEntryBytes: 24 * 1024 * 1024
        )
        var dict: [String: Data] = [:]
        for item in list {
            let cleanName = item.name.hasPrefix("/") ? String(item.name.dropFirst()) : item.name
            dict[cleanName] = item.data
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

    private static func parseDocx(_ raw: Data) throws -> ParsedOfficeDocument {
        let zip = try unzipMap(raw)
        guard let docXml = zip["word/document.xml"] else {
            throw VaultError.invalidArgument("无效的 Word 文档")
        }
        let root = try parseXmlSafe(docXml)
        let body = root.childElements(named: "body").first ?? root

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
            format: "docx",
            editable: true,
            blocks: blocks,
            editableText: editLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func splitPipeRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        var out: [String] = []
        var cur = ""
        var esc = false
        for ch in s {
            if esc {
                if ch == "|" { cur.append("|") } else { cur.append("\\"); cur.append(ch) }
                esc = false
            } else if ch == "\\" {
                esc = true
            } else if ch == "|" {
                out.append(cur.trimmingCharacters(in: .whitespaces))
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out
    }

    private static func isMdTableSep(_ line: String) -> Bool {
        let s = line.trimmingCharacters(in: .whitespaces)
        guard s.contains("|"), s.contains("-") else { return false }
        let cells = splitPipeRow(s)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { c in
            let ns = c as NSString
            return !c.isEmpty && tableSepCellRegex.firstMatch(in: c, range: NSRange(location: 0, length: ns.length)) != nil
        }
    }

    public static func buildDocxBytes(_ editableText: String) throws -> Data {
        let lines = editableText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var bodyParts: [String] = []
        var idx = 0

        func pXml(_ text: String, style: String = "") -> String {
            let ppr = style.isEmpty ? "" : "<w:pPr><w:pStyle w:val=\"\(style)\"/></w:pPr>"
            if text.isEmpty { return "<w:p>\(ppr)</w:p>" }
            return "<w:p>\(ppr)<w:r><w:t xml:space=\"preserve\">\(xmlEscape(text))</w:t></w:r></w:p>"
        }

        while idx < lines.count {
            let line = lines[idx]
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if stripped.contains("|") && idx + 1 < lines.count && isMdTableSep(lines[idx + 1]) {
                var tblRows: [[String]] = [splitPipeRow(stripped)]
                idx += 2
                while idx < lines.count && lines[idx].contains("|") {
                    tblRows.append(splitPipeRow(lines[idx]))
                    idx += 1
                }
                let colN = max(1, tblRows.map(\.count).max() ?? 1)
                let trs = tblRows.enumerated().map { rIdx, r in
                    let padded = r + Array(repeating: "", count: max(0, colN - r.count))
                    let rpr = (rIdx == 0) ? "<w:rPr><w:b/></w:rPr>" : ""
                    let tcs = padded.prefix(colN).map { cell in
                        "<w:tc><w:tcPr><w:tcW w:w=\"2400\" w:type=\"dxa\"/></w:tcPr><w:p><w:r>\(rpr)<w:t xml:space=\"preserve\">\(xmlEscape(cell))</w:t></w:r></w:p></w:tc>"
                    }.joined()
                    return "<w:tr>\(tcs)</w:tr>"
                }.joined()
                bodyParts.append("<w:tbl><w:tblPr><w:tblBorders><w:top w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\"/><w:left w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\"/><w:bottom w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\"/><w:right w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\"/><w:insideH w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D9D9D9\"/><w:insideV w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D9D9D9\"/></w:tblBorders></w:tblPr>\(trs)</w:tbl>")
                continue
            }
            if stripped.hasPrefix("### ") {
                bodyParts.append(pXml(String(stripped.dropFirst(4)).trimmingCharacters(in: .whitespaces), style: "Heading3"))
            } else if stripped.hasPrefix("## ") {
                bodyParts.append(pXml(String(stripped.dropFirst(3)).trimmingCharacters(in: .whitespaces), style: "Heading2"))
            } else if stripped.hasPrefix("# ") {
                bodyParts.append(pXml(String(stripped.dropFirst(2)).trimmingCharacters(in: .whitespaces), style: "Heading1"))
            } else {
                bodyParts.append(pXml(line))
            }
            idx += 1
        }
        if bodyParts.isEmpty { bodyParts.append("<w:p/>") }

        let entries: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"\(docxMime).main+xml\"/><Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/></Types>".utf8)),
            ("_rels/.rels", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"\(relPkgNs)\"><Relationship Id=\"rId1\" Type=\"\(relDocNs)/officeDocument\" Target=\"word/document.xml\"/></Relationships>".utf8)),
            ("word/_rels/document.xml.rels", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"\(relPkgNs)\"><Relationship Id=\"rId1\" Type=\"\(relDocNs)/styles\" Target=\"styles.xml\"/></Relationships>".utf8)),
            ("word/styles.xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:styles xmlns:w=\"\(wNs)\"><w:style w:type=\"paragraph\" w:styleId=\"Heading1\"><w:name w:val=\"heading 1\"/><w:rPr><w:b/><w:sz w:val=\"36\"/></w:rPr></w:style><w:style w:type=\"paragraph\" w:styleId=\"Heading2\"><w:name w:val=\"heading 2\"/><w:rPr><w:b/><w:sz w:val=\"28\"/></w:rPr></w:style><w:style w:type=\"paragraph\" w:styleId=\"Heading3\"><w:name w:val=\"heading 3\"/><w:rPr><w:b/><w:sz w:val=\"24\"/></w:rPr></w:style></w:styles>".utf8)),
            ("word/document.xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:document xmlns:w=\"\(wNs)\"><w:body>\(bodyParts.joined())<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1440\" w:right=\"1440\" w:bottom=\"1440\" w:left=\"1440\"/></w:sectPr></w:body></w:document>".utf8)),
        ]
        return try MinimalZipArchive.createStoredZip(entries: entries)
    }

    // MARK: - XLSX & CSV

    private static func parseXlsx(_ raw: Data) throws -> ParsedOfficeDocument {
        let zip = try unzipMap(raw)
        var sharedStrings: [String] = []
        if let ssRaw = zip["xl/sharedStrings.xml"], let ssRoot = try? parseXmlSafe(ssRaw) {
            for si in ssRoot.descendants(named: "si") {
                sharedStrings.append(si.descendants(named: "t").map(\.allText).joined())
            }
        }

        var relsMap: [String: String] = [:]
        if let relRaw = zip["xl/_rels/workbook.xml.rels"], let relRoot = try? parseXmlSafe(relRaw) {
            for rel in relRoot.children {
                let id = rel.attr("Id")
                var tgt = rel.attr("Target")
                if tgt.hasPrefix("/") { tgt.removeFirst() }
                if !id.isEmpty && !tgt.isEmpty {
                    if !tgt.hasPrefix("xl/") {
                        if tgt.hasPrefix("./") { tgt.removeFirst(2) }
                        tgt = "xl/\(tgt)"
                    }
                    relsMap[id] = tgt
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
                        val = cEl.descendants(named: "t").map(\.allText).joined()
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
                    if !val.isEmpty || (rIdx <= 60 && cIdx <= 20) {
                        grid["\(rIdx):\(cIdx)"] = val
                        if !val.isEmpty {
                            maxR = max(maxR, rIdx)
                            maxC = max(maxC, cIdx)
                        }
                    }
                }
            }
            let rowCount = max(1, maxR + 1)
            let colCount = max(1, maxC + 1)
            var rows2d: [[String]] = []
            for r in 0..<rowCount {
                var rArr: [String] = []
                for c in 0..<colCount {
                    rArr.append(grid["\(r):\(c)"] ?? "")
                }
                rows2d.append(rArr)
            }
            sheets.append(OfficeSheetData(name: sName, rows: rows2d))
        }
        if sheets.isEmpty { sheets.append(OfficeSheetData(name: "Sheet1", rows: [[""]])) }
        return ParsedOfficeDocument(docKind: "sheet", format: "xlsx", editable: true, sheets: sheets)
    }

    private static func parseDelimited(_ raw: Data, delimiter: Character, sheetName: String) -> ParsedOfficeDocument {
        let text = decodeTextAuto(raw).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var rows: [[String]] = []
        var curRow: [String] = []
        var curCell = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        curCell.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    curCell.append(ch)
                }
            } else {
                if ch == "\"" {
                    inQuotes = true
                } else if ch == delimiter {
                    curRow.append(curCell)
                    curCell = ""
                } else if ch == "\n" {
                    curRow.append(curCell)
                    curCell = ""
                    rows.append(curRow)
                    curRow = []
                } else {
                    curCell.append(ch)
                }
            }
            i += 1
        }
        if !curCell.isEmpty || !curRow.isEmpty {
            curRow.append(curCell)
            rows.append(curRow)
        }
        if rows.isEmpty { rows = [[""]] }
        let colN = max(1, rows.map(\.count).max() ?? 1)
        let normRows = rows.map { r in r + Array(repeating: "", count: max(0, colN - r.count)) }
        return ParsedOfficeDocument(
            docKind: "sheet",
            format: delimiter == "\t" ? "tsv" : "csv",
            editable: true,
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

    public static func buildXlsxBytes(_ sheets: [OfficeSheetData]) throws -> Data {
        let cleanSheets = sheets.isEmpty ? [OfficeSheetData(name: "Sheet1", rows: [["", ""], ["", ""]])] : sheets
        var overrides: [String] = []
        var wbSheets: [String] = []
        var wbRels: [String] = []
        var wsEntries: [(name: String, data: Data)] = []
        var usedNames = Set<String>()

        for (idx0, sh) in cleanSheets.enumerated() {
            let idx = idx0 + 1
            let cleaned = sh.name.replacingOccurrences(of: "[:\\\\/?*\\[\\]]", with: "_", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            let rawName = cleaned.isEmpty ? "Sheet\(idx)" : String(cleaned.prefix(31))
            var safeName = rawName
            var suf = 2
            while !usedNames.insert(safeName.lowercased()).inserted {
                safeName = "\(rawName.prefix(27))_\(suf)"
                suf += 1
            }
            let rid = "rId\(idx)"
            wbSheets.append("<sheet name=\"\(xmlEscape(safeName))\" sheetId=\"\(idx)\" r:id=\"\(rid)\"/>")
            wbRels.append("<Relationship Id=\"\(rid)\" Type=\"\(relDocNs)/worksheet\" Target=\"worksheets/sheet\(idx).xml\"/>")
            overrides.append("<Override PartName=\"/xl/worksheets/sheet\(idx).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>")

            var rowXmlParts: [String] = []
            for (rIdx0, row) in sh.rows.enumerated() {
                let rNum = rIdx0 + 1
                var cellParts: [String] = []
                for (cIdx0, cell) in row.enumerated() where !cell.isEmpty {
                    let ref = "\(colIndexToLetters(cIdx0))\(rNum)"
                    let nsCell = cell as NSString
                    if numberRegex.firstMatch(in: cell, range: NSRange(location: 0, length: nsCell.length)) != nil {
                        cellParts.append("<c r=\"\(ref)\"><v>\(cell)</v></c>")
                    } else {
                        cellParts.append("<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(xmlEscape(cell))</t></is></c>")
                    }
                }
                if !cellParts.isEmpty {
                    rowXmlParts.append("<row r=\"\(rNum)\">\(cellParts.joined())</row>")
                }
            }
            let wsXml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet xmlns=\"\(xlNs)\"><sheetData>\(rowXmlParts.joined())</sheetData></worksheet>"
            wsEntries.append(("xl/worksheets/sheet\(idx).xml", Data(wsXml.utf8)))
        }

        let styleRid = "rId\(cleanSheets.count + 1)"
        wbRels.append("<Relationship Id=\"\(styleRid)\" Type=\"\(relDocNs)/styles\" Target=\"styles.xml\"/>")
        overrides.append("<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>")

        var entries: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"\(xlsxMime).main+xml\"/>\(overrides.joined())</Types>".utf8)),
            ("_rels/.rels", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"\(relPkgNs)\"><Relationship Id=\"rId1\" Type=\"\(relDocNs)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>".utf8)),
            ("xl/workbook.xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><workbook xmlns=\"\(xlNs)\" xmlns:r=\"\(relDocNs)\"><sheets>\(wbSheets.joined())</sheets></workbook>".utf8)),
            ("xl/_rels/workbook.xml.rels", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"\(relPkgNs)\">\(wbRels.joined())</Relationships>".utf8)),
            ("xl/styles.xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><styleSheet xmlns=\"\(xlNs)\"><fonts count=\"1\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts><fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills><borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs><cellXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/></cellXfs></styleSheet>".utf8)),
        ]
        entries.append(contentsOf: wsEntries)
        return try MinimalZipArchive.createStoredZip(entries: entries)
    }

    // MARK: - PPTX

    private static func parsePptx(_ raw: Data) throws -> ParsedOfficeDocument {
        let zip = try unzipMap(raw)
        var relsMap: [String: String] = [:]
        if let relRaw = zip["ppt/_rels/presentation.xml.rels"], let relRoot = try? parseXmlSafe(relRaw) {
            for rel in relRoot.children {
                let id = rel.attr("Id")
                var tgt = rel.attr("Target")
                if tgt.hasPrefix("/") { tgt.removeFirst() }
                if !id.isEmpty && !tgt.isEmpty {
                    if !tgt.hasPrefix("ppt/") {
                        if tgt.hasPrefix("./") { tgt.removeFirst(2) }
                        tgt = "ppt/\(tgt)"
                    }
                    relsMap[id] = tgt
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

    public static func buildPptxBytes(_ slides: [OfficeSlideData]) throws -> Data {
        let cleanSlides = slides.isEmpty ? [OfficeSlideData(title: "演示标题", body: "")] : slides
        var overrides: [String] = [
            "<Override PartName=\"/ppt/presentation.xml\" ContentType=\"\(pptxMime).main+xml\"/>",
            "<Override PartName=\"/ppt/slideMasters/slideMaster1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml\"/>",
            "<Override PartName=\"/ppt/slideLayouts/slideLayout1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml\"/>",
            "<Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>",
        ]
        var presRels: [String] = [
            "<Relationship Id=\"rId1\" Type=\"\(relDocNs)/slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/>",
            "<Relationship Id=\"rId2\" Type=\"\(relDocNs)/theme\" Target=\"theme/theme1.xml\"/>",
        ]
        var sldIds: [String] = []
        var slideEntries: [(name: String, data: Data)] = []
        let slideRelData = Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"\(relPkgNs)\"><Relationship Id=\"rId1\" Type=\"\(relDocNs)/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/></Relationships>".utf8)

        for (idx0, sld) in cleanSlides.enumerated() {
            let idx = idx0 + 1
            let rid = "rId\(idx + 2)"
            sldIds.append("<p:sldId id=\"\(255 + idx)\" r:id=\"\(rid)\"/>")
            presRels.append("<Relationship Id=\"\(rid)\" Type=\"\(relDocNs)/slide\" Target=\"slides/slide\(idx).xml\"/>")
            overrides.append("<Override PartName=\"/ppt/slides/slide\(idx).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>")

            let bodyLines = sld.body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            let effLines = bodyLines.isEmpty ? [""] : bodyLines
            let bodyPs = effLines.map { ln in
                "<a:p><a:r><a:rPr lang=\"zh-CN\" sz=\"2000\" dirty=\"0\"/><a:t>\(xmlEscape(ln))</a:t></a:r></a:p>"
            }.joined()

            let sXml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><p:sld xmlns:a=\"\(aNs)\" xmlns:r=\"\(relDocNs)\" xmlns:p=\"\(pNs)\"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr><p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Title 1\"/><p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr><p:nvPr><p:ph type=\"title\"/></p:nvPr></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"838200\" y=\"548640\"/><a:ext cx=\"10515600\" cy=\"1143000\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr lang=\"zh-CN\" sz=\"3200\" b=\"1\" dirty=\"0\"/><a:t>\(xmlEscape(sld.title))</a:t></a:r></a:p></p:txBody></p:sp><p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Content 2\"/><p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr><p:nvPr><p:ph idx=\"1\"/></p:nvPr></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"838200\" y=\"1920240\"/><a:ext cx=\"10515600\" cy=\"4343400\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/>\(bodyPs)</p:txBody></p:sp></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>"
            slideEntries.append(("ppt/slides/slide\(idx).xml", Data(sXml.utf8)))
            slideEntries.append(("ppt/slides/_rels/slide\(idx).xml.rels", slideRelData))
        }

        var entries: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>\(overrides.joined())</Types>".utf8)),
            ("_rels/.rels", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"\(relPkgNs)\"><Relationship Id=\"rId1\" Type=\"\(relDocNs)/officeDocument\" Target=\"ppt/presentation.xml\"/></Relationships>".utf8)),
            ("ppt/presentation.xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><p:presentation xmlns:a=\"\(aNs)\" xmlns:r=\"\(relDocNs)\" xmlns:p=\"\(pNs)\"><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst><p:sldIdLst>\(sldIds.joined())</p:sldIdLst><p:sldSz cx=\"12192000\" cy=\"6858000\" type=\"screen16x9\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>".utf8)),
            ("ppt/_rels/presentation.xml.rels", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"\(relPkgNs)\">\(presRels.joined())</Relationships>".utf8)),
            ("ppt/slideMasters/slideMaster1.xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><p:sldMaster xmlns:a=\"\(aNs)\" xmlns:r=\"\(relDocNs)\" xmlns:p=\"\(pNs)\"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld><p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/><p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst></p:sldMaster>".utf8)),
            ("ppt/slideMasters/_rels/slideMaster1.xml.rels", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"\(relPkgNs)\"><Relationship Id=\"rId1\" Type=\"\(relDocNs)/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/><Relationship Id=\"rId2\" Type=\"\(relDocNs)/theme\" Target=\"../theme/theme1.xml\"/></Relationships>".utf8)),
            ("ppt/slideLayouts/slideLayout1.xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><p:sldLayout xmlns:a=\"\(aNs)\" xmlns:r=\"\(relDocNs)\" xmlns:p=\"\(pNs)\" type=\"titleAndObj\" preserve=\"1\"><p:cSld name=\"Title and Content\"><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>".utf8)),
            ("ppt/slideLayouts/_rels/slideLayout1.xml.rels", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"\(relPkgNs)\"><Relationship Id=\"rId1\" Type=\"\(relDocNs)/slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/></Relationships>".utf8)),
            ("ppt/theme/theme1.xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><a:theme xmlns:a=\"\(aNs)\" name=\"RunNote\"><a:themeElements><a:clrScheme name=\"RunNote\"><a:dk1><a:srgbClr val=\"232B27\"/></a:dk1><a:lt1><a:srgbClr val=\"FFFFFF\"/></a:lt1><a:dk2><a:srgbClr val=\"3D4B44\"/></a:dk2><a:lt2><a:srgbClr val=\"F4F2EC\"/></a:lt2><a:accent1><a:srgbClr val=\"4B8B78\"/></a:accent1><a:accent2><a:srgbClr val=\"3B7DD8\"/></a:accent2><a:accent3><a:srgbClr val=\"E08A2E\"/></a:accent3><a:accent4><a:srgbClr val=\"D94B4B\"/></a:accent4><a:accent5><a:srgbClr val=\"7B61FF\"/></a:accent5><a:accent6><a:srgbClr val=\"2A9D8F\"/></a:accent6><a:hlink><a:srgbClr val=\"3B7DD8\"/></a:hlink><a:folHlink><a:srgbClr val=\"6C757D\"/></a:folHlink></a:clrScheme><a:fontScheme name=\"RunNote\"><a:majorFont><a:latin typeface=\"Calibri\"/><a:ea typeface=\"PingFang SC\"/><a:cs typeface=\"\"/></a:majorFont><a:minorFont><a:latin typeface=\"Calibri\"/><a:ea typeface=\"PingFang SC\"/><a:cs typeface=\"\"/></a:minorFont></a:fontScheme><a:fmtScheme name=\"RunNote\"><a:fillStyleLst><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:fillStyleLst><a:lnStyleLst><a:ln w=\"9525\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln><a:ln w=\"9525\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln><a:ln w=\"9525\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>".utf8)),
        ]
        entries.append(contentsOf: slideEntries)
        return try MinimalZipArchive.createStoredZip(entries: entries)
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
                parsed = ParsedOfficeDocument(docKind: "pdf", format: "pdf", editable: false)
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
