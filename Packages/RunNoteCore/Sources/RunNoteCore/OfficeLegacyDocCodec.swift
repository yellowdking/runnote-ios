import CoreFoundation
import Foundation

enum OfficeLegacyDocCodec {
    private static let ole2Magic: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    private static let zipMagic: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    private static let ltStr = String(Unicode.Scalar(60 as UInt8))
    private static let gtStr = String(Unicode.Scalar(62 as UInt8))
    private static let cellChar = Character(Unicode.Scalar(7 as UInt8))
    private static let cellStr = String(Unicode.Scalar(7 as UInt8))
    private static let nulSet = CharacterSet(charactersIn: String(Unicode.Scalar(0 as UInt8)))
    private static let maxExtractedUtf16Units: Int = 8 * 1024 * 1024
    private static let maxMiniFatBytes: Int = 8 * 1024 * 1024

    private static let rtfSkipDests: Set<String> = [
        "fonttbl", "colortbl", "stylesheet", "info", "pict", "object",
        "header", "footer", "headerl", "headerr", "headerf", "footerl", "footerr", "footerf",
        "ftnsep", "ftnsepc", "aftnsep", "aftnsepc", "shpinst", "themedata",
        "colorschememapping", "latentstyles", "datastore", "xmlopen", "mmathPr",
    ]

    private static func u16le(_ bytes: [UInt8], _ off: Int) -> Int {
        Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
    }

    private static func i32le(_ bytes: [UInt8], _ off: Int) -> Int32 {
        let u = UInt32(bytes[off])
            | (UInt32(bytes[off + 1]) << 8)
            | (UInt32(bytes[off + 2]) << 16)
            | (UInt32(bytes[off + 3]) << 24)
        return Int32(bitPattern: u)
    }

    private static func u32le(_ bytes: [UInt8], _ off: Int) -> UInt32 {
        UInt32(bytes[off])
            | (UInt32(bytes[off + 1]) << 8)
            | (UInt32(bytes[off + 2]) << 16)
            | (UInt32(bytes[off + 3]) << 24)
    }

    private static func u64le(_ bytes: [UInt8], _ off: Int) -> UInt64 {
        var acc: UInt64 = 0
        for b in 0..<8 {
            acc |= UInt64(bytes[off + b]) << (b * 8)
        }
        return acc
    }

    private static func gbEncoding() -> String.Encoding {
        let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
    }

    private static func stripWordFieldsAndControls(_ rawText: String) -> String {
        var out = String.UnicodeScalarView()
        var inResultStack: [Bool] = []
        for sc in rawText.unicodeScalars {
            let code = sc.value
            if code == 0x13 {
                inResultStack.append(false)
                continue
            }
            if code == 0x14 {
                if !inResultStack.isEmpty {
                    inResultStack[inResultStack.count - 1] = true
                }
                continue
            }
            if code == 0x15 {
                if !inResultStack.isEmpty {
                    inResultStack.removeLast()
                }
                continue
            }
            if !inResultStack.isEmpty && !inResultStack.allSatisfy({ $0 }) {
                continue
            }
            if code == 0x1E {
                out.append("-")
            } else if code == 0x0B || code == 0x0C {
                out.append("\n")
            } else if code == 0x07 || code == 0x09 || code == 0x0A || code == 0x0D || code >= 0x20 {
                if code != 0xFFFC && code != 0xFFFD {
                    out.append(sc)
                }
            }
        }
        return String(out)
    }

    static func wordRawTextToDocResult(_ rawText: String, format fmt: String = "doc") -> ParsedOfficeDocument {
        let cleaned = stripWordFieldsAndControls(rawText)
            .replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
        let chars = Array(cleaned)
        let total = chars.count

        var blocks: [OfficeDocBlock] = []
        var editLines: [String] = []

        func emitParagraph(_ pStr: String) {
            let s = pStr.trimmingCharacters(in: nulSet)
            blocks.append(OfficeDocBlock(type: "p", text: s))
            editLines.append(s)
        }

        func emitTable(_ rows: [[String]]) {
            guard !rows.isEmpty else { return }
            let colN = max(1, rows.map(\.count).max() ?? 1)
            let normRows = rows.map { r in r + Array(repeating: "", count: max(0, colN - r.count)) }
            blocks.append(OfficeDocBlock(type: "table", rows: normRows))
            if let last = editLines.last, !last.isEmpty {
                editLines.append("")
            }
            editLines.append("| " + normRows[0].map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |")
            editLines.append("| " + Array(repeating: "---", count: colN).joined(separator: " | ") + " |")
            for r in normRows.dropFirst() {
                editLines.append("| " + r.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |")
            }
            editLines.append("")
        }

        func indexOfChar(_ target: Character, from start: Int) -> Int? {
            guard start < total else { return nil }
            for idx in start..<total where chars[idx] == target {
                return idx
            }
            return nil
        }

        func lastIndexOfCr(from start: Int, before end: Int) -> Int? {
            guard start < end else { return nil }
            var k = min(end, total) - 1
            while k >= start {
                if chars[k] == "\r" { return k }
                k -= 1
            }
            return nil
        }

        func indexOfDoubleCell(from start: Int) -> Int? {
            guard start + 1 < total else { return nil }
            for idx in start..<(total - 1) where chars[idx] == cellChar && chars[idx + 1] == cellChar {
                return idx
            }
            return nil
        }

        var pos = 0
        while pos < total {
            guard let nextCell = indexOfChar(cellChar, from: pos) else {
                let rem = String(chars[pos..<total])
                for ln in rem.components(separatedBy: "\r") {
                    emitParagraph(ln)
                }
                break
            }

            if let lastCr = lastIndexOfCr(from: pos, before: nextCell) {
                let prefix = String(chars[pos..<lastCr])
                for ln in prefix.components(separatedBy: "\r") {
                    emitParagraph(ln)
                }
                pos = lastCr + 1
            }

            var tblRows: [[String]] = []
            while pos < total {
                guard let cIdx = indexOfChar(cellChar, from: pos) else { break }
                if let rIdx = indexOfChar("\r", from: pos), rIdx < cIdx {
                    break
                }
                guard let rowEnd = indexOfDoubleCell(from: pos) else {
                    let cellVal = String(chars[pos..<cIdx])
                        .replacingOccurrences(of: "\r", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cellVal.isEmpty {
                        tblRows.append([cellVal])
                    }
                    pos = cIdx + 1
                    break
                }
                let rowChunk = String(chars[pos..<rowEnd])
                let cells = rowChunk.components(separatedBy: cellStr).map {
                    $0.replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                tblRows.append(cells)
                pos = rowEnd + 2
                while pos < total && chars[pos] == "\r" {
                    let peekC = indexOfChar(cellChar, from: pos + 1)
                    let peekR = indexOfChar("\r", from: pos + 1)
                    if let pc = peekC, peekR == nil || pc < peekR! {
                        pos += 1
                    } else {
                        pos += 1
                        break
                    }
                }
            }
            if !tblRows.isEmpty {
                emitTable(tblRows)
            }
        }

        while let last = blocks.last, last.type == "p", last.text.isEmpty {
            blocks.removeLast()
        }
        return ParsedOfficeDocument(
            docKind: "doc",
            format: fmt,
            editable: true,
            blocks: blocks,
            editableText: editLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    static func parseRtf(_ raw: Data) -> ParsedOfficeDocument {
        let headStr = String(data: raw.prefix(1024), encoding: .isoLatin1) ?? ""
        var cpg = 936
        if let r = headStr.range(of: #"\\ansicpg(\d+)"#, options: .regularExpression) {
            let digits = headStr[r].filter(\.isNumber)
            if let parsedCpg = Int(digits) { cpg = parsedCpg }
        }

        let primaryEnc: String.Encoding = {
            switch cpg {
            case 65001: return .utf8
            case 1252: return .windowsCP1252
            case 932: return .shiftJIS
            default: return gbEncoding()
            }
        }()
        let gbEnc = gbEncoding()

        let bytes = [UInt8](raw)
        let n = bytes.count
        var outU16: [UInt16] = []
        var hexBuf: [UInt8] = []

        func appendU16(_ unit: UInt16) {
            guard outU16.count < maxExtractedUtf16Units else { return }
            outU16.append(unit)
        }

        func appendString(_ s: String) {
            let rem = maxExtractedUtf16Units - outU16.count
            guard rem > 0 else { return }
            let u16 = s.utf16
            if u16.count <= rem {
                outU16.append(contentsOf: u16)
            } else {
                outU16.append(contentsOf: u16.prefix(rem))
            }
        }

        func flushHex() {
            guard !hexBuf.isEmpty else { return }
            let d = Data(hexBuf)
            hexBuf.removeAll(keepingCapacity: true)
            for enc in [primaryEnc, gbEnc, .utf8, .windowsCP1252, .isoLatin1] {
                if let s = String(data: d, encoding: enc) {
                    appendString(s)
                    return
                }
            }
        }

        func hexVal(_ b: UInt8) -> UInt8? {
            if b >= 48 && b <= 57 { return b - 48 }
            if b >= 65 && b <= 70 { return b - 55 }
            if b >= 97 && b <= 102 { return b - 87 }
            return nil
        }

        var ucStack: [Int] = [1]
        var igStack: [Bool] = [false]
        var i = 0
        var skipChars = 0

        while i < n && outU16.count < maxExtractedUtf16Units {
            let b = bytes[i]
            if b == 0x7B { // '{'
                flushHex()
                ucStack.append(ucStack.last ?? 1)
                igStack.append(igStack.last ?? false)
                i += 1
                continue
            }
            if b == 0x7D { // '}'
                flushHex()
                if ucStack.count > 1 {
                    ucStack.removeLast()
                    igStack.removeLast()
                }
                i += 1
                continue
            }
            if b == 0x0D || b == 0x0A {
                i += 1
                continue
            }
            let ignoring = igStack.last ?? false
            if b == 0x5C { // '\'
                if i + 1 >= n { break }
                let nxt = bytes[i + 1]
                if nxt == 0x2A { // '*'
                    flushHex()
                    igStack[igStack.count - 1] = true
                    i += 2
                    continue
                }
                if nxt == 0x5C || nxt == 0x7B || nxt == 0x7D {
                    flushHex()
                    if skipChars > 0 {
                        skipChars -= 1
                    } else if !ignoring {
                        appendU16(UInt16(nxt))
                    }
                    i += 2
                    continue
                }
                if nxt == 0x27 { // '\''
                    if i + 3 < n, let hi = hexVal(bytes[i + 2]), let lo = hexVal(bytes[i + 3]) {
                        if skipChars > 0 {
                            skipChars -= 1
                        } else if !ignoring {
                            hexBuf.append((hi << 4) | lo)
                        }
                        i += 4
                        continue
                    }
                    i += 2
                    continue
                }
                if nxt == 0x7E { // '~'
                    flushHex()
                    if !ignoring { appendU16(0x20) }
                    i += 2
                    continue
                }
                if nxt == 0x2D || nxt == 0x5F {
                    flushHex()
                    if !ignoring && nxt == 0x5F { appendU16(0x2D) }
                    i += 2
                    continue
                }

                var j = i + 1
                while j < n && ((bytes[j] >= 65 && bytes[j] <= 90) || (bytes[j] >= 97 && bytes[j] <= 122)) {
                    j += 1
                }
                let word = String(bytes: bytes[(i + 1)..<j], encoding: .ascii) ?? ""
                var k = j
                if k < n && bytes[k] == 0x2D { k += 1 }
                while k < n && bytes[k] >= 48 && bytes[k] <= 57 { k += 1 }
                let numStr = String(bytes: bytes[j..<k], encoding: .ascii) ?? ""
                if k < n && bytes[k] == 0x20 { k += 1 }

                if word == "bin" {
                    flushHex()
                    if skipChars > 0 { skipChars -= 1 }
                    if let binLen = Int(numStr), binLen > 0 {
                        let clampedSkip = min(binLen, n - k)
                        i = k + clampedSkip
                    } else {
                        i = k
                    }
                    continue
                }

                if word != "u" { flushHex() }
                if rtfSkipDests.contains(word) {
                    igStack[igStack.count - 1] = true
                } else if word == "uc", let ucVal = Int(numStr) {
                    ucStack[ucStack.count - 1] = max(0, ucVal)
                } else if word == "u", let rawVal = Int(numStr) {
                    flushHex()
                    if !ignoring {
                        let u16 = rawVal < 0 ? (rawVal + 65536) : rawVal
                        if u16 >= 0 && u16 <= 0xFFFF {
                            appendU16(UInt16(u16))
                        }
                    }
                    skipChars = ucStack.last ?? 1
                } else if !ignoring {
                    switch word {
                    case "par", "line", "sect", "page": appendU16(0x0D)
                    case "tab": appendU16(0x09)
                    case "cell", "nestcell", "row", "nestrow": appendU16(0x07)
                    case "emdash": appendString("—")
                    case "endash": appendString("–")
                    case "lquote": appendString("‘")
                    case "rquote": appendString("’")
                    case "ldblquote": appendString("“")
                    case "rdblquote": appendString("”")
                    case "bullet": appendString("•")
                    default: break
                    }
                }
                i = k
                continue
            }
            flushHex()
            if skipChars > 0 {
                skipChars -= 1
            } else if !ignoring {
                appendU16(UInt16(b))
            }
            i += 1
        }
        flushHex()
        let decoded = String(utf16CodeUnits: outU16, count: outU16.count)
        return wordRawTextToDocResult(decoded, format: "rtf")
    }

    private static func extractOle2Streams(_ rawBytes: [UInt8]) throws -> [String: [UInt8]] {
        guard rawBytes.count >= 512, Array(rawBytes.prefix(8)) == ole2Magic else {
            throw VaultError.invalidArgument("不是有效的 OLE2 文档")
        }
        let sectorShift = u16le(rawBytes, 0x1E)
        let miniShift = u16le(rawBytes, 0x20)
        guard (7...16).contains(sectorShift), (4...12).contains(miniShift) else {
            throw VaultError.invalidArgument("OLE2 扇区参数异常")
        }
        let sectorSize = 1 << sectorShift
        let miniSectorSize = 1 << miniShift

        let firstDirSec = Int(i32le(rawBytes, 0x30))
        let rawCutoff = Int(u32le(rawBytes, 0x38))
        let miniCutoff = rawCutoff > 0 ? rawCutoff : 4096
        let firstMiniFatSec = Int(i32le(rawBytes, 0x3C))
        let numMiniFatSecs = Int(min(UInt64(u32le(rawBytes, 0x40)), UInt64(maxMiniFatBytes)))
        let firstDifatSec = Int(i32le(rawBytes, 0x44))
        let numDifatSecs = Int(min(UInt64(u32le(rawBytes, 0x48)), 4096))

        func secSlice(_ secId: Int) -> ArraySlice<UInt8>? {
            guard secId >= 0 else { return nil }
            let (inc, ov1) = secId.addingReportingOverflow(1)
            guard !ov1 else { return nil }
            let (off, ov2) = inc.multipliedReportingOverflow(by: sectorSize)
            guard !ov2, off >= 0, off < rawBytes.count else { return nil }
            return rawBytes[off..<min(rawBytes.count, off + sectorSize)]
        }

        var difat: [Int] = []
        var hPos = 0x4C
        while hPos < 0x200 {
            let sid = Int(i32le(rawBytes, hPos))
            if sid >= 0 { difat.append(sid) }
            hPos += 4
        }

        var curDifat = firstDifatSec
        var steps = 0
        let perDifat = (sectorSize / 4) - 1
        while curDifat >= 0 && steps < min(numDifatSecs + 4, 4096) {
            guard let slice = secSlice(curDifat), slice.count >= sectorSize else { break }
            let blk = Array(slice)
            for idx in 0..<perDifat {
                let sid = Int(i32le(blk, idx * 4))
                if sid >= 0 { difat.append(sid) }
            }
            curDifat = Int(i32le(blk, perDifat * 4))
            steps += 1
        }

        var fat: [Int] = []
        for fSid in difat {
            guard let slice = secSlice(fSid) else { continue }
            let blk = Array(slice)
            let cnt = blk.count / 4
            for idx in 0..<cnt {
                fat.append(Int(i32le(blk, idx * 4)))
            }
            if fat.count * 4 > OfficeCodec.maxOfficeRawBytes * 2 { break }
        }

        func readChain(_ startSec: Int, maxLen: Int) -> [UInt8] {
            guard startSec >= 0, maxLen > 0 else { return [] }
            var out: [UInt8] = []
            out.reserveCapacity(min(maxLen, 65536))
            var cur = startSec
            var seen = Set<Int>()
            while cur >= 0 && seen.insert(cur).inserted && out.count < maxLen {
                guard let chunk = secSlice(cur) else { break }
                let take = min(chunk.count, maxLen - out.count)
                out.append(contentsOf: chunk.prefix(take))
                cur = (cur < fat.count) ? fat[cur] : -2
            }
            return out
        }

        let dirBytes = readChain(firstDirSec, maxLen: 8 * 1024 * 1024)
        struct DirEntry {
            let name: String
            let objType: UInt8
            let startSec: Int
            let size: Int
        }
        var entries: [DirEntry] = []
        var dOff = 0
        while dOff + 128 <= dirBytes.count {
            let nameCb = u16le(dirBytes, dOff + 0x40)
            let objType = dirBytes[dOff + 0x42]
            if objType != 0 && nameCb >= 2 {
                let nameLen = min(64, nameCb - 2)
                let nameData = Data(dirBytes[dOff..<(dOff + nameLen)])
                let name = (String(data: nameData, encoding: .utf16LittleEndian) ?? "")
                    .trimmingCharacters(in: nulSet)
                let startSec = Int(i32le(dirBytes, dOff + 0x74))
                let szU64 = (sectorSize == 4096) ? u64le(dirBytes, dOff + 0x78) : UInt64(u32le(dirBytes, dOff + 0x78))
                let capped = Int(min(szU64, UInt64(OfficeCodec.maxOfficeRawBytes)))
                entries.append(DirEntry(name: name, objType: objType, startSec: startSec, size: capped))
            }
            dOff += 128
        }

        let miniStream: [UInt8] = {
            if let root = entries.first(where: { $0.objType == 5 && $0.startSec >= 0 && $0.size > 0 }) {
                return readChain(root.startSec, maxLen: root.size)
            }
            return []
        }()

        var miniFat: [Int] = []
        if firstMiniFatSec >= 0 && numMiniFatSecs > 0 {
            let (mulBytes, mulOverflow) = numMiniFatSecs.multipliedReportingOverflow(by: sectorSize)
            let cappedMiniFatLen = mulOverflow ? maxMiniFatBytes : min(max(sectorSize, mulBytes), maxMiniFatBytes)
            let mfBytes = readChain(firstMiniFatSec, maxLen: cappedMiniFatLen)
            for idx in 0..<(mfBytes.count / 4) {
                miniFat.append(Int(i32le(mfBytes, idx * 4)))
            }
        }

        func readMiniChain(_ startMsec: Int, size: Int) -> [UInt8] {
            guard startMsec >= 0, size > 0, !miniStream.isEmpty else { return [] }
            var out: [UInt8] = []
            out.reserveCapacity(size)
            var cur = startMsec
            var seen = Set<Int>()
            while cur >= 0 && seen.insert(cur).inserted && out.count < size {
                let off = cur * miniSectorSize
                guard off >= 0, off < miniStream.count else { break }
                let take = min(miniSectorSize, min(miniStream.count - off, size - out.count))
                out.append(contentsOf: miniStream[off..<(off + take)])
                cur = (cur < miniFat.count) ? miniFat[cur] : -2
            }
            return out
        }

        let wanted: Set<String> = ["worddocument", "1table", "0table"]
        var streams: [String: [UInt8]] = [:]
        for ent in entries {
            let low = ent.name.lowercased()
            if ent.objType == 2 && wanted.contains(low) && ent.size > 0 {
                if ent.size < miniCutoff && !miniStream.isEmpty {
                    streams[low] = readMiniChain(ent.startSec, size: ent.size)
                } else {
                    streams[low] = readChain(ent.startSec, maxLen: ent.size)
                }
            }
        }
        return streams
    }

    private static func parseMsDocOle2(_ rawBytes: [UInt8]) throws -> ParsedOfficeDocument {
        let streams = try extractOle2Streams(rawBytes)
        guard let wordDoc = streams["worddocument"], wordDoc.count >= 68 else {
            throw VaultError.invalidArgument("未找到 WordDocument 正文流")
        }

        let nFib = u16le(wordDoc, 0x02)
        let flags = u16le(wordDoc, 0x0A)
        let tblKey = ((flags & 0x0200) != 0) ? "1table" : "0table"
        let tblStream = streams[tblKey] ?? streams["1table"] ?? streams["0table"]

        var extractedText: String?

        if let tblStream, wordDoc.count >= 156 {
            var pos = 32
            let csw = u16le(wordDoc, pos)
            pos += 2 + csw * 2
            if pos + 2 <= wordDoc.count {
                let cslw = u16le(wordDoc, pos)
                let lwStart = pos + 2
                if lwStart + 16 <= wordDoc.count {
                    let ccpText = Int(i32le(wordDoc, lwStart + 12))
                    pos = lwStart + cslw * 4
                    if pos + 2 <= wordDoc.count {
                        let cbFcLcb = u16le(wordDoc, pos)
                        let fcLcbStart = pos + 2
                        if cbFcLcb > 33 && fcLcbStart + 34 * 8 <= wordDoc.count && ccpText > 0 {
                            let fcClx = Int(u32le(wordDoc, fcLcbStart + 33 * 8))
                            let lcbClx = Int(u32le(wordDoc, fcLcbStart + 33 * 8 + 4))
                            if fcClx >= 0 && lcbClx > 0 && fcClx + lcbClx <= tblStream.count {
                                let clx = Array(tblStream[fcClx..<(fcClx + lcbClx)])
                                var p = 0
                                while p < clx.count && clx[p] == 0x01 {
                                    if p + 3 > clx.count { break }
                                    let cbGrp = u16le(clx, p + 1)
                                    p += 3 + cbGrp
                                }
                                if p + 5 <= clx.count && clx[p] == 0x02 {
                                    let lcbPcd = Int(u32le(clx, p + 1))
                                    if lcbPcd >= 16 && p + 5 + lcbPcd <= clx.count && (lcbPcd - 4) % 12 == 0 {
                                        let plc = Array(clx[(p + 5)..<(p + 5 + lcbPcd)])
                                        let nPieces = (lcbPcd - 4) / 12
                                        let pcdBase = (nPieces + 1) * 4
                                        var piecesOut = ""
                                        var prevCp = 0
                                        var totalUtf16Units = 0
                                        for idx in 0..<nPieces {
                                            let rawCp0 = u32le(plc, idx * 4)
                                            let rawCp1 = u32le(plc, (idx + 1) * 4)
                                            guard rawCp0 <= UInt32(Int.max), rawCp1 <= UInt32(Int.max) else { break }
                                            let cp0 = Int(rawCp0)
                                            var cp1 = Int(rawCp1)
                                            guard cp0 >= prevCp else { break }
                                            if cp0 >= ccpText { break }
                                            if cp1 > ccpText { cp1 = ccpText }
                                            guard cp1 >= cp0 else { break }
                                            prevCp = cp1
                                            let remUnits = maxExtractedUtf16Units - totalUtf16Units
                                            if remUnits <= 0 { break }
                                            let charCnt = min(cp1 - cp0, remUnits)
                                            if charCnt <= 0 { continue }
                                            let fcRaw = u32le(plc, pcdBase + idx * 8 + 2)
                                            let isComp = (fcRaw & 0x4000_0000) != 0
                                            let fcVal = Int(fcRaw & 0x3FFF_FFFF)
                                            if isComp {
                                                let bOff = fcVal / 2
                                                if bOff >= 0 && bOff < wordDoc.count {
                                                    let (sumEnd, ov) = bOff.addingReportingOverflow(charCnt)
                                                    let end = ov ? wordDoc.count : min(wordDoc.count, sumEnd)
                                                    if end > bOff {
                                                        let d = Data(wordDoc[bOff..<end])
                                                        if let s = String(data: d, encoding: .windowsCP1252)
                                                            ?? String(data: d, encoding: .isoLatin1) {
                                                            piecesOut += s
                                                            totalUtf16Units += s.utf16.count
                                                        }
                                                    }
                                                }
                                            } else {
                                                let bOff = fcVal
                                                if bOff >= 0 && bOff < wordDoc.count {
                                                    let (byteCnt, ov1) = charCnt.multipliedReportingOverflow(by: 2)
                                                    let (sumEnd, ov2) = bOff.addingReportingOverflow(ov1 ? wordDoc.count : byteCnt)
                                                    let end = (ov1 || ov2) ? wordDoc.count : min(wordDoc.count, sumEnd)
                                                    let evenLen = (end - bOff) & ~1
                                                    if evenLen > 0 {
                                                        let d = Data(wordDoc[bOff..<(bOff + evenLen)])
                                                        if let s = String(data: d, encoding: .utf16LittleEndian) {
                                                            piecesOut += s
                                                            totalUtf16Units += s.utf16.count
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        extractedText = piecesOut
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        if extractedText == nil {
            let fcMin = Int(u32le(wordDoc, 0x18))
            let fcMac = Int(u32le(wordDoc, 0x1C))
            let sliceData: Data = {
                if fcMin > 0 && fcMin < fcMac && fcMac <= wordDoc.count {
                    return Data(wordDoc[fcMin..<fcMac])
                }
                let start = min(512, wordDoc.count)
                return Data(wordDoc[start..<wordDoc.count])
            }()
            let cappedSlice = sliceData.prefix(maxExtractedUtf16Units * 2)
            if nFib >= 0x00C1 && cappedSlice.count >= 2 && cappedSlice[cappedSlice.startIndex + 1] == 0 {
                let evenBytes = cappedSlice.count & ~1
                extractedText = evenBytes > 0 ? String(data: Data(cappedSlice.prefix(evenBytes)), encoding: .utf16LittleEndian) : ""
            } else {
                extractedText = String(data: Data(cappedSlice), encoding: gbEncoding())
                    ?? String(data: Data(cappedSlice), encoding: .windowsCP1252)
                    ?? String(decoding: cappedSlice, as: UTF8.self)
            }
        }
        return wordRawTextToDocResult(extractedText ?? "", format: "doc")
    }

    private static func b64s(_ s: String) -> String {
        String(decoding: Data(base64Encoded: s) ?? Data(), as: UTF8.self)
    }

    private static func parseHtmlDoc(_ raw: Data, textDecoder: (Data) -> String) -> ParsedOfficeDocument {
        let lt = ltStr
        let gt = gtStr
        var htmlStr = textDecoder(raw)
        if let bodyRange = htmlStr.range(of: b64s("PGJvZHlbXj5dKj4oW1xzXFNdKj8pPC9ib2R5Pg=="), options: [.regularExpression, .caseInsensitive]) {
            let sub = String(htmlStr[bodyRange])
            if let firstGt = sub.firstIndex(of: Character(gt)), let lastLt = sub.lastIndex(of: Character(lt)), firstGt < lastLt {
                htmlStr = String(sub[sub.index(after: firstGt)..<lastLt])
            }
        }
        for pat in [
            b64s("PHNjcmlwdFtePl0qPltcc1xTXSo/PC9zY3JpcHQ+"),
            b64s("PHN0eWxlW14+XSo+W1xzXFNdKj88L3N0eWxlPg=="),
            b64s("PGhlYWRbXj5dKj5bXHNcU10qPzwvaGVhZD4="),
            b64s("PHhtbFtePl0qPltcc1xTXSo/PC94bWw+"),
        ] {
            htmlStr = htmlStr.replacingOccurrences(of: pat, with: "", options: [.regularExpression, .caseInsensitive])
        }
        htmlStr = htmlStr.replacingOccurrences(of: b64s("PGJyXHMqLz8+"), with: "\n", options: [.regularExpression, .caseInsensitive])
        htmlStr = htmlStr.replacingOccurrences(of: b64s("PC8ocHxkaXZ8aDF8aDJ8aDN8aDR8bGl8dHIpPg=="), with: "\r", options: [.regularExpression, .caseInsensitive])
        htmlStr = htmlStr.replacingOccurrences(of: b64s("PC8odGR8dGgpPg=="), with: "\t", options: [.regularExpression, .caseInsensitive])
        htmlStr = htmlStr.replacingOccurrences(of: b64s("PFtePl0rPg=="), with: "", options: .regularExpression)
        for (ent, rep) in [
            (b64s("Jm5ic3A7"), " "),
            (b64s("Jmx0Ow=="), lt),
            (b64s("Jmd0Ow=="), gt),
            (b64s("JnF1b3Q7"), "\""),
            (b64s("JiMzOTs="), "'"),
            (b64s("JmFtcDs="), "&"),
        ] {
            htmlStr = htmlStr.replacingOccurrences(of: ent, with: rep)
        }
        return wordRawTextToDocResult(htmlStr, format: "doc")
    }

    static func parseDocLegacy(
        _ raw: Data,
        docxFallback: (Data) throws -> ParsedOfficeDocument,
        wordXmlParser: (Data) throws -> ParsedOfficeDocument,
        textDecoder: (Data) -> String
    ) throws -> ParsedOfficeDocument {
        if raw.isEmpty {
            return ParsedOfficeDocument(docKind: "doc", format: "doc", editable: true)
        }
        let bytes = [UInt8](raw)
        if bytes.count >= 4 && Array(bytes.prefix(4)) == zipMagic {
            return try docxFallback(raw)
        }
        if bytes.count >= 8 && Array(bytes.prefix(8)) == ole2Magic {
            return try parseMsDocOle2(bytes)
        }
        var sOff = 0
        while sOff < bytes.count && bytes[sOff] <= 0x20 { sOff += 1 }
        let headCount = min(bytes.count - sOff, 2048)
        let headAscii = String(bytes: bytes[sOff..<(sOff + headCount)], encoding: .isoLatin1) ?? ""
        let headLow = headAscii.lowercased()
        if headLow.hasPrefix(b64s("e1xydGY=")) {
            return parseRtf(raw)
        }
        if headAscii.hasPrefix(b64s("PD94bWw=")) || headLow.contains(b64s("PHc6d29yZGRvY3VtZW50")) || headLow.contains(b64s("PHBrZzpwYWNrYWdl")) {
            let trimmed = Data(bytes[sOff..<bytes.count])
            return try wordXmlParser(trimmed)
        }
        if headLow.contains(b64s("PGh0bWw=")) || headLow.contains(b64s("PCFkb2N0eXBlIGh0bWw=")) || headLow.hasPrefix(b64s("bWltZS12ZXJzaW9uOg==")) {
            return parseHtmlDoc(raw, textDecoder: textDecoder)
        }
        let txt = textDecoder(raw).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blks = txt.components(separatedBy: "\n").map { OfficeDocBlock(type: "p", text: $0) }
        return ParsedOfficeDocument(docKind: "doc", format: "doc", editable: true, blocks: blks, editableText: txt)
    }
}
