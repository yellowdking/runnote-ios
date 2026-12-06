import Foundation

extension OfficeCodec {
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
            let ppr = style.isEmpty ? "" : "\(b64s("PHc6cFByPjx3OnBTdHlsZSB3OnZhbD0i"))\(style)\(b64s("Ii8+PC93OnBQcj4="))"
            if text.isEmpty { return "\(b64s("PHc6cD4="))\(ppr)\(b64s("PC93OnA+"))" }
            return "\(b64s("PHc6cD4="))\(ppr)\(b64s("PHc6cj48dzp0IHhtbDpzcGFjZT0icHJlc2VydmUiPg=="))\(xmlEscape(text))\(b64s("PC93OnQ+PC93OnI+PC93OnA+"))"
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
                    let rpr = (rIdx == 0) ? b64s("PHc6clByPjx3OmIvPjwvdzpyUHI+") : ""
                    let tcs = padded.prefix(colN).map { cell in
                        "\(b64s("PHc6dGM+PHc6dGNQcj48dzp0Y1cgdzp3PSIyNDAwIiB3OnR5cGU9ImR4YSIvPjwvdzp0Y1ByPjx3OnA+PHc6cj4="))\(rpr)\(b64s("PHc6dCB4bWw6c3BhY2U9InByZXNlcnZlIj4="))\(xmlEscape(cell))\(b64s("PC93OnQ+PC93OnI+PC93OnA+PC93OnRjPg=="))"
                    }.joined()
                    return "\(b64s("PHc6dHI+"))\(tcs)\(b64s("PC93OnRyPg=="))"
                }.joined()
                bodyParts.append("\(b64s("PHc6dGJsPjx3OnRibFByPjx3OnRibEJvcmRlcnM+PHc6dG9wIHc6dmFsPSJzaW5nbGUiIHc6c3o9IjQiIHc6c3BhY2U9IjAiIHc6Y29sb3I9IkJGQkZCRiIvPjx3OmxlZnQgdzp2YWw9InNpbmdsZSIgdzpzej0iNCIgdzpzcGFjZT0iMCIgdzpjb2xvcj0iQkZCRkJGIi8+PHc6Ym90dG9tIHc6dmFsPSJzaW5nbGUiIHc6c3o9IjQiIHc6c3BhY2U9IjAiIHc6Y29sb3I9IkJGQkZCRiIvPjx3OnJpZ2h0IHc6dmFsPSJzaW5nbGUiIHc6c3o9IjQiIHc6c3BhY2U9IjAiIHc6Y29sb3I9IkJGQkZCRiIvPjx3Omluc2lkZUggdzp2YWw9InNpbmdsZSIgdzpzej0iNCIgdzpzcGFjZT0iMCIgdzpjb2xvcj0iRDlEOUQ5Ii8+PHc6aW5zaWRlViB3OnZhbD0ic2luZ2xlIiB3OnN6PSI0IiB3OnNwYWNlPSIwIiB3OmNvbG9yPSJEOUQ5RDkiLz48L3c6dGJsQm9yZGVycz48L3c6dGJsUHI+"))\(trs)\(b64s("PC93OnRibD4="))")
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
        if bodyParts.isEmpty { bodyParts.append(b64s("PHc6cC8+")) }

        let entries: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data("\(xmlProlog)\(b64s("PFR5cGVzIHhtbG5zPSI="))\(ctNs)\(b64s("Ij48RGVmYXVsdCBFeHRlbnNpb249InJlbHMiIENvbnRlbnRUeXBlPSJhcHBsaWNhdGlvbi92bmQub3BlbnhtbGZvcm1hdHMtcGFja2FnZS5yZWxhdGlvbnNoaXBzK3htbCIvPjxEZWZhdWx0IEV4dGVuc2lvbj0ieG1sIiBDb250ZW50VHlwZT0iYXBwbGljYXRpb24veG1sIi8+PE92ZXJyaWRlIFBhcnROYW1lPSIvd29yZC9kb2N1bWVudC54bWwiIENvbnRlbnRUeXBlPSI="))\(docxMime)\(b64s("Lm1haW4reG1sIi8+PE92ZXJyaWRlIFBhcnROYW1lPSIvd29yZC9zdHlsZXMueG1sIiBDb250ZW50VHlwZT0iYXBwbGljYXRpb24vdm5kLm9wZW54bWxmb3JtYXRzLW9mZmljZWRvY3VtZW50LndvcmRwcm9jZXNzaW5nbWwuc3R5bGVzK3htbCIvPjwvVHlwZXM+"))".utf8)),
            ("_rels/.rels", Data("\(xmlProlog)\(b64s("PFJlbGF0aW9uc2hpcHMgeG1sbnM9Ig=="))\(relPkgNs)\(b64s("Ij48UmVsYXRpb25zaGlwIElkPSJySWQxIiBUeXBlPSI="))\(relDocNs)\(b64s("L29mZmljZURvY3VtZW50IiBUYXJnZXQ9IndvcmQvZG9jdW1lbnQueG1sIi8+PC9SZWxhdGlvbnNoaXBzPg=="))".utf8)),
            ("word/_rels/document.xml.rels", Data("\(xmlProlog)\(b64s("PFJlbGF0aW9uc2hpcHMgeG1sbnM9Ig=="))\(relPkgNs)\(b64s("Ij48UmVsYXRpb25zaGlwIElkPSJySWQxIiBUeXBlPSI="))\(relDocNs)\(b64s("L3N0eWxlcyIgVGFyZ2V0PSJzdHlsZXMueG1sIi8+PC9SZWxhdGlvbnNoaXBzPg=="))".utf8)),
            ("word/styles.xml", Data("\(xmlProlog)\(b64s("PHc6c3R5bGVzIHhtbG5zOnc9Ig=="))\(wNs)\(b64s("Ij48dzpzdHlsZSB3OnR5cGU9InBhcmFncmFwaCIgdzpzdHlsZUlkPSJIZWFkaW5nMSI+PHc6bmFtZSB3OnZhbD0iaGVhZGluZyAxIi8+PHc6clByPjx3OmIvPjx3OnN6IHc6dmFsPSIzNiIvPjwvdzpyUHI+PC93OnN0eWxlPjx3OnN0eWxlIHc6dHlwZT0icGFyYWdyYXBoIiB3OnN0eWxlSWQ9IkhlYWRpbmcyIj48dzpuYW1lIHc6dmFsPSJoZWFkaW5nIDIiLz48dzpyUHI+PHc6Yi8+PHc6c3ogdzp2YWw9IjI4Ii8+PC93OnJQcj48L3c6c3R5bGU+PHc6c3R5bGUgdzp0eXBlPSJwYXJhZ3JhcGgiIHc6c3R5bGVJZD0iSGVhZGluZzMiPjx3Om5hbWUgdzp2YWw9ImhlYWRpbmcgMyIvPjx3OnJQcj48dzpiLz48dzpzeiB3OnZhbD0iMjQiLz48L3c6clByPjwvdzpzdHlsZT48L3c6c3R5bGVzPg=="))".utf8)),
            ("word/document.xml", Data("\(xmlProlog)\(b64s("PHc6ZG9jdW1lbnQgeG1sbnM6dz0i"))\(wNs)\(b64s("Ij48dzpib2R5Pg=="))\(bodyParts.joined())\(b64s("PHc6c2VjdFByPjx3OnBnU3ogdzp3PSIxMTkwNiIgdzpoPSIxNjgzOCIvPjx3OnBnTWFyIHc6dG9wPSIxNDQwIiB3OnJpZ2h0PSIxNDQwIiB3OmJvdHRvbT0iMTQ0MCIgdzpsZWZ0PSIxNDQwIi8+PC93OnNlY3RQcj48L3c6Ym9keT48L3c6ZG9jdW1lbnQ+"))".utf8)),
        ]
        return try MinimalZipArchive.createDeflatedZip(entries: entries)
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
            wbSheets.append("\(b64s("PHNoZWV0IG5hbWU9Ig=="))\(xmlEscape(safeName))\(b64s("IiBzaGVldElkPSI="))\(idx)\(b64s("IiByOmlkPSI="))\(rid)\(b64s("Ii8+"))")
            wbRels.append("\(b64s("PFJlbGF0aW9uc2hpcCBJZD0i"))\(rid)\(b64s("IiBUeXBlPSI="))\(relDocNs)\(b64s("L3dvcmtzaGVldCIgVGFyZ2V0PSJ3b3Jrc2hlZXRzL3NoZWV0"))\(idx)\(b64s("LnhtbCIvPg=="))")
            overrides.append("\(b64s("PE92ZXJyaWRlIFBhcnROYW1lPSIveGwvd29ya3NoZWV0cy9zaGVldA=="))\(idx)\(b64s("LnhtbCIgQ29udGVudFR5cGU9ImFwcGxpY2F0aW9uL3ZuZC5vcGVueG1sZm9ybWF0cy1vZmZpY2Vkb2N1bWVudC5zcHJlYWRzaGVldG1sLndvcmtzaGVldCt4bWwiLz4="))")

            var rowXmlParts: [String] = []
            for (rIdx0, row) in sh.rows.enumerated() {
                let rNum = rIdx0 + 1
                var cellParts: [String] = []
                for (cIdx0, cell) in row.enumerated() where !cell.isEmpty {
                    let ref = "\(colIndexToLetters(cIdx0))\(rNum)"
                    let nsCell = cell as NSString
                    if numberRegex.firstMatch(in: cell, range: NSRange(location: 0, length: nsCell.length)) != nil {
                        cellParts.append("\(b64s("PGMgcj0i"))\(ref)\(b64s("Ij48dj4="))\(cell)\(b64s("PC92PjwvYz4="))")
                    } else {
                        cellParts.append("\(b64s("PGMgcj0i"))\(ref)\(b64s("IiB0PSJpbmxpbmVTdHIiPjxpcz48dCB4bWw6c3BhY2U9InByZXNlcnZlIj4="))\(xmlEscape(cell))\(b64s("PC90PjwvaXM+PC9jPg=="))")
                    }
                }
                if !cellParts.isEmpty {
                    rowXmlParts.append("\(b64s("PHJvdyByPSI="))\(rNum)\(b64s("Ij4="))\(cellParts.joined())\(b64s("PC9yb3c+"))")
                }
            }
            let wsXml = "\(xmlProlog)\(b64s("PHdvcmtzaGVldCB4bWxucz0i"))\(xlNs)\(b64s("Ij48c2hlZXREYXRhPg=="))\(rowXmlParts.joined())\(b64s("PC9zaGVldERhdGE+PC93b3Jrc2hlZXQ+"))"
            wsEntries.append(("xl/worksheets/sheet\(idx).xml", Data(wsXml.utf8)))
        }

        let styleRid = "rId\(cleanSheets.count + 1)"
        wbRels.append("\(b64s("PFJlbGF0aW9uc2hpcCBJZD0i"))\(styleRid)\(b64s("IiBUeXBlPSI="))\(relDocNs)\(b64s("L3N0eWxlcyIgVGFyZ2V0PSJzdHlsZXMueG1sIi8+"))")
        overrides.append(b64s("PE92ZXJyaWRlIFBhcnROYW1lPSIveGwvc3R5bGVzLnhtbCIgQ29udGVudFR5cGU9ImFwcGxpY2F0aW9uL3ZuZC5vcGVueG1sZm9ybWF0cy1vZmZpY2Vkb2N1bWVudC5zcHJlYWRzaGVldG1sLnN0eWxlcyt4bWwiLz4="))

        var entries: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data("\(xmlProlog)\(b64s("PFR5cGVzIHhtbG5zPSI="))\(ctNs)\(b64s("Ij48RGVmYXVsdCBFeHRlbnNpb249InJlbHMiIENvbnRlbnRUeXBlPSJhcHBsaWNhdGlvbi92bmQub3BlbnhtbGZvcm1hdHMtcGFja2FnZS5yZWxhdGlvbnNoaXBzK3htbCIvPjxEZWZhdWx0IEV4dGVuc2lvbj0ieG1sIiBDb250ZW50VHlwZT0iYXBwbGljYXRpb24veG1sIi8+PE92ZXJyaWRlIFBhcnROYW1lPSIveGwvd29ya2Jvb2sueG1sIiBDb250ZW50VHlwZT0i"))\(xlsxMime)\(b64s("Lm1haW4reG1sIi8+"))\(overrides.joined())\(b64s("PC9UeXBlcz4="))".utf8)),
            ("_rels/.rels", Data("\(xmlProlog)\(b64s("PFJlbGF0aW9uc2hpcHMgeG1sbnM9Ig=="))\(relPkgNs)\(b64s("Ij48UmVsYXRpb25zaGlwIElkPSJySWQxIiBUeXBlPSI="))\(relDocNs)\(b64s("L29mZmljZURvY3VtZW50IiBUYXJnZXQ9InhsL3dvcmtib29rLnhtbCIvPjwvUmVsYXRpb25zaGlwcz4="))".utf8)),
            ("xl/workbook.xml", Data("\(xmlProlog)\(b64s("PHdvcmtib29rIHhtbG5zPSI="))\(xlNs)\(b64s("IiB4bWxuczpyPSI="))\(relDocNs)\(b64s("Ij48c2hlZXRzPg=="))\(wbSheets.joined())\(b64s("PC9zaGVldHM+PC93b3JrYm9vaz4="))".utf8)),
            ("xl/_rels/workbook.xml.rels", Data("\(xmlProlog)\(b64s("PFJlbGF0aW9uc2hpcHMgeG1sbnM9Ig=="))\(relPkgNs)\(b64s("Ij4="))\(wbRels.joined())\(b64s("PC9SZWxhdGlvbnNoaXBzPg=="))".utf8)),
            ("xl/styles.xml", Data("\(xmlProlog)\(b64s("PHN0eWxlU2hlZXQgeG1sbnM9Ig=="))\(xlNs)\(b64s("Ij48Zm9udHMgY291bnQ9IjEiPjxmb250PjxzeiB2YWw9IjExIi8+PG5hbWUgdmFsPSJDYWxpYnJpIi8+PC9mb250PjwvZm9udHM+PGZpbGxzIGNvdW50PSIyIj48ZmlsbD48cGF0dGVybkZpbGwgcGF0dGVyblR5cGU9Im5vbmUiLz48L2ZpbGw+PGZpbGw+PHBhdHRlcm5GaWxsIHBhdHRlcm5UeXBlPSJncmF5MTI1Ii8+PC9maWxsPjwvZmlsbHM+PGJvcmRlcnMgY291bnQ9IjEiPjxib3JkZXI+PGxlZnQvPjxyaWdodC8+PHRvcC8+PGJvdHRvbS8+PGRpYWdvbmFsLz48L2JvcmRlcj48L2JvcmRlcnM+PGNlbGxTdHlsZVhmcyBjb3VudD0iMSI+PHhmIG51bUZtdElkPSIwIiBmb250SWQ9IjAiIGZpbGxJZD0iMCIgYm9yZGVySWQ9IjAiLz48L2NlbGxTdHlsZVhmcz48Y2VsbFhmcyBjb3VudD0iMSI+PHhmIG51bUZtdElkPSIwIiBmb250SWQ9IjAiIGZpbGxJZD0iMCIgYm9yZGVySWQ9IjAiIHhmSWQ9IjAiLz48L2NlbGxYZnM+PC9zdHlsZVNoZWV0Pg=="))".utf8)),
        ]
        entries.append(contentsOf: wsEntries)
        return try MinimalZipArchive.createDeflatedZip(entries: entries)
    }

    public static func buildPptxBytes(_ slides: [OfficeSlideData]) throws -> Data {
        let cleanSlides = slides.isEmpty ? [OfficeSlideData(title: "演示标题", body: "")] : slides
        var overrides: [String] = [
            "\(b64s("PE92ZXJyaWRlIFBhcnROYW1lPSIvcHB0L3ByZXNlbnRhdGlvbi54bWwiIENvbnRlbnRUeXBlPSI="))\(pptxMime)\(b64s("Lm1haW4reG1sIi8+"))",
            b64s("PE92ZXJyaWRlIFBhcnROYW1lPSIvcHB0L3NsaWRlTWFzdGVycy9zbGlkZU1hc3RlcjEueG1sIiBDb250ZW50VHlwZT0iYXBwbGljYXRpb24vdm5kLm9wZW54bWxmb3JtYXRzLW9mZmljZWRvY3VtZW50LnByZXNlbnRhdGlvbm1sLnNsaWRlTWFzdGVyK3htbCIvPg=="),
            b64s("PE92ZXJyaWRlIFBhcnROYW1lPSIvcHB0L3NsaWRlTGF5b3V0cy9zbGlkZUxheW91dDEueG1sIiBDb250ZW50VHlwZT0iYXBwbGljYXRpb24vdm5kLm9wZW54bWxmb3JtYXRzLW9mZmljZWRvY3VtZW50LnByZXNlbnRhdGlvbm1sLnNsaWRlTGF5b3V0K3htbCIvPg=="),
            b64s("PE92ZXJyaWRlIFBhcnROYW1lPSIvcHB0L3RoZW1lL3RoZW1lMS54bWwiIENvbnRlbnRUeXBlPSJhcHBsaWNhdGlvbi92bmQub3BlbnhtbGZvcm1hdHMtb2ZmaWNlZG9jdW1lbnQudGhlbWUreG1sIi8+"),
        ]
        var presRels: [String] = [
            "\(b64s("PFJlbGF0aW9uc2hpcCBJZD0icklkMSIgVHlwZT0i"))\(relDocNs)\(b64s("L3NsaWRlTWFzdGVyIiBUYXJnZXQ9InNsaWRlTWFzdGVycy9zbGlkZU1hc3RlcjEueG1sIi8+"))",
            "\(b64s("PFJlbGF0aW9uc2hpcCBJZD0icklkMiIgVHlwZT0i"))\(relDocNs)\(b64s("L3RoZW1lIiBUYXJnZXQ9InRoZW1lL3RoZW1lMS54bWwiLz4="))",
        ]
        var sldIds: [String] = []
        var slideEntries: [(name: String, data: Data)] = []
        let slideRelData = Data("\(xmlProlog)\(b64s("PFJlbGF0aW9uc2hpcHMgeG1sbnM9Ig=="))\(relPkgNs)\(b64s("Ij48UmVsYXRpb25zaGlwIElkPSJySWQxIiBUeXBlPSI="))\(relDocNs)\(b64s("L3NsaWRlTGF5b3V0IiBUYXJnZXQ9Ii4uL3NsaWRlTGF5b3V0cy9zbGlkZUxheW91dDEueG1sIi8+PC9SZWxhdGlvbnNoaXBzPg=="))".utf8)

        for (idx0, sld) in cleanSlides.enumerated() {
            let idx = idx0 + 1
            let rid = "rId\(idx + 2)"
            sldIds.append("\(b64s("PHA6c2xkSWQgaWQ9Ig=="))\(255 + idx)\(b64s("IiByOmlkPSI="))\(rid)\(b64s("Ii8+"))")
            presRels.append("\(b64s("PFJlbGF0aW9uc2hpcCBJZD0i"))\(rid)\(b64s("IiBUeXBlPSI="))\(relDocNs)\(b64s("L3NsaWRlIiBUYXJnZXQ9InNsaWRlcy9zbGlkZQ=="))\(idx)\(b64s("LnhtbCIvPg=="))")
            overrides.append("\(b64s("PE92ZXJyaWRlIFBhcnROYW1lPSIvcHB0L3NsaWRlcy9zbGlkZQ=="))\(idx)\(b64s("LnhtbCIgQ29udGVudFR5cGU9ImFwcGxpY2F0aW9uL3ZuZC5vcGVueG1sZm9ybWF0cy1vZmZpY2Vkb2N1bWVudC5wcmVzZW50YXRpb25tbC5zbGlkZSt4bWwiLz4="))")

            let bodyLines = sld.body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            let effLines = bodyLines.isEmpty ? [""] : bodyLines
            let bodyPs = effLines.map { ln in
                "\(b64s("PGE6cD48YTpyPjxhOnJQciBsYW5nPSJ6aC1DTiIgc3o9IjIwMDAiIGRpcnR5PSIwIi8+PGE6dD4="))\(xmlEscape(ln))\(b64s("PC9hOnQ+PC9hOnI+PC9hOnA+"))"
            }.joined()

            let sXml = "\(xmlProlog)\(b64s("PHA6c2xkIHhtbG5zOmE9Ig=="))\(aNs)\(b64s("IiB4bWxuczpyPSI="))\(relDocNs)\(b64s("IiB4bWxuczpwPSI="))\(pNs)\(b64s("Ij48cDpjU2xkPjxwOnNwVHJlZT48cDpudkdycFNwUHI+PHA6Y052UHIgaWQ9IjEiIG5hbWU9IiIvPjxwOmNOdkdycFNwUHIvPjxwOm52UHIvPjwvcDpudkdycFNwUHI+PHA6Z3JwU3BQcj48YTp4ZnJtPjxhOm9mZiB4PSIwIiB5PSIwIi8+PGE6ZXh0IGN4PSIwIiBjeT0iMCIvPjxhOmNoT2ZmIHg9IjAiIHk9IjAiLz48YTpjaEV4dCBjeD0iMCIgY3k9IjAiLz48L2E6eGZybT48L3A6Z3JwU3BQcj48cDpzcD48cDpudlNwUHI+PHA6Y052UHIgaWQ9IjIiIG5hbWU9IlRpdGxlIDEiLz48cDpjTnZTcFByPjxhOnNwTG9ja3Mgbm9HcnA9IjEiLz48L3A6Y052U3BQcj48cDpudlByPjxwOnBoIHR5cGU9InRpdGxlIi8+PC9wOm52UHI+PC9wOm52U3BQcj48cDpzcFByPjxhOnhmcm0+PGE6b2ZmIHg9IjgzODIwMCIgeT0iNTQ4NjQwIi8+PGE6ZXh0IGN4PSIxMDUxNTYwMCIgY3k9IjExNDMwMDAiLz48L2E6eGZybT48L3A6c3BQcj48cDp0eEJvZHk+PGE6Ym9keVByLz48YTpsc3RTdHlsZS8+PGE6cD48YTpyPjxhOnJQciBsYW5nPSJ6aC1DTiIgc3o9IjMyMDAiIGI9IjEiIGRpcnR5PSIwIi8+PGE6dD4="))\(xmlEscape(sld.title))\(b64s("PC9hOnQ+PC9hOnI+PC9hOnA+PC9wOnR4Qm9keT48L3A6c3A+PHA6c3A+PHA6bnZTcFByPjxwOmNOdlByIGlkPSIzIiBuYW1lPSJDb250ZW50IDIiLz48cDpjTnZTcFByPjxhOnNwTG9ja3Mgbm9HcnA9IjEiLz48L3A6Y052U3BQcj48cDpudlByPjxwOnBoIGlkeD0iMSIvPjwvcDpudlByPjwvcDpudlNwUHI+PHA6c3BQcj48YTp4ZnJtPjxhOm9mZiB4PSI4MzgyMDAiIHk9IjE5MjAyNDAiLz48YTpleHQgY3g9IjEwNTE1NjAwIiBjeT0iNDM0MzQwMCIvPjwvYTp4ZnJtPjwvcDpzcFByPjxwOnR4Qm9keT48YTpib2R5UHIvPjxhOmxzdFN0eWxlLz4="))\(bodyPs)\(b64s("PC9wOnR4Qm9keT48L3A6c3A+PC9wOnNwVHJlZT48L3A6Y1NsZD48cDpjbHJNYXBPdnI+PGE6bWFzdGVyQ2xyTWFwcGluZy8+PC9wOmNsck1hcE92cj48L3A6c2xkPg=="))"
            slideEntries.append(("ppt/slides/slide\(idx).xml", Data(sXml.utf8)))
            slideEntries.append(("ppt/slides/_rels/slide\(idx).xml.rels", slideRelData))
        }

        var entries: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data("\(xmlProlog)\(b64s("PFR5cGVzIHhtbG5zPSI="))\(ctNs)\(b64s("Ij48RGVmYXVsdCBFeHRlbnNpb249InJlbHMiIENvbnRlbnRUeXBlPSJhcHBsaWNhdGlvbi92bmQub3BlbnhtbGZvcm1hdHMtcGFja2FnZS5yZWxhdGlvbnNoaXBzK3htbCIvPjxEZWZhdWx0IEV4dGVuc2lvbj0ieG1sIiBDb250ZW50VHlwZT0iYXBwbGljYXRpb24veG1sIi8+"))\(overrides.joined())\(b64s("PC9UeXBlcz4="))".utf8)),
            ("_rels/.rels", Data("\(xmlProlog)\(b64s("PFJlbGF0aW9uc2hpcHMgeG1sbnM9Ig=="))\(relPkgNs)\(b64s("Ij48UmVsYXRpb25zaGlwIElkPSJySWQxIiBUeXBlPSI="))\(relDocNs)\(b64s("L29mZmljZURvY3VtZW50IiBUYXJnZXQ9InBwdC9wcmVzZW50YXRpb24ueG1sIi8+PC9SZWxhdGlvbnNoaXBzPg=="))".utf8)),
            ("ppt/presentation.xml", Data("\(xmlProlog)\(b64s("PHA6cHJlc2VudGF0aW9uIHhtbG5zOmE9Ig=="))\(aNs)\(b64s("IiB4bWxuczpyPSI="))\(relDocNs)\(b64s("IiB4bWxuczpwPSI="))\(pNs)\(b64s("Ij48cDpzbGRNYXN0ZXJJZExzdD48cDpzbGRNYXN0ZXJJZCBpZD0iMjE0NzQ4MzY0OCIgcjppZD0icklkMSIvPjwvcDpzbGRNYXN0ZXJJZExzdD48cDpzbGRJZExzdD4="))\(sldIds.joined())\(b64s("PC9wOnNsZElkTHN0PjxwOnNsZFN6IGN4PSIxMjE5MjAwMCIgY3k9IjY4NTgwMDAiIHR5cGU9InNjcmVlbjE2eDkiLz48cDpub3Rlc1N6IGN4PSI2ODU4MDAwIiBjeT0iOTE0NDAwMCIvPjwvcDpwcmVzZW50YXRpb24+"))".utf8)),
            ("ppt/_rels/presentation.xml.rels", Data("\(xmlProlog)\(b64s("PFJlbGF0aW9uc2hpcHMgeG1sbnM9Ig=="))\(relPkgNs)\(b64s("Ij4="))\(presRels.joined())\(b64s("PC9SZWxhdGlvbnNoaXBzPg=="))".utf8)),
            ("ppt/slideMasters/slideMaster1.xml", Data("\(xmlProlog)\(b64s("PHA6c2xkTWFzdGVyIHhtbG5zOmE9Ig=="))\(aNs)\(b64s("IiB4bWxuczpyPSI="))\(relDocNs)\(b64s("IiB4bWxuczpwPSI="))\(pNs)\(b64s("Ij48cDpjU2xkPjxwOnNwVHJlZT48cDpudkdycFNwUHI+PHA6Y052UHIgaWQ9IjEiIG5hbWU9IiIvPjxwOmNOdkdycFNwUHIvPjxwOm52UHIvPjwvcDpudkdycFNwUHI+PHA6Z3JwU3BQcj48YTp4ZnJtPjxhOm9mZiB4PSIwIiB5PSIwIi8+PGE6ZXh0IGN4PSIwIiBjeT0iMCIvPjxhOmNoT2ZmIHg9IjAiIHk9IjAiLz48YTpjaEV4dCBjeD0iMCIgY3k9IjAiLz48L2E6eGZybT48L3A6Z3JwU3BQcj48L3A6c3BUcmVlPjwvcDpjU2xkPjxwOmNsck1hcCBiZzE9Imx0MSIgdHgxPSJkazEiIGJnMj0ibHQyIiB0eDI9ImRrMiIgYWNjZW50MT0iYWNjZW50MSIgYWNjZW50Mj0iYWNjZW50MiIgYWNjZW50Mz0iYWNjZW50MyIgYWNjZW50ND0iYWNjZW50NCIgYWNjZW50NT0iYWNjZW50NSIgYWNjZW50Nj0iYWNjZW50NiIgaGxpbms9ImhsaW5rIiBmb2xIbGluaz0iZm9sSGxpbmsiLz48cDpzbGRMYXlvdXRJZExzdD48cDpzbGRMYXlvdXRJZCBpZD0iMjE0NzQ4MzY0OSIgcjppZD0icklkMSIvPjwvcDpzbGRMYXlvdXRJZExzdD48L3A6c2xkTWFzdGVyPg=="))".utf8)),
            ("ppt/slideMasters/_rels/slideMaster1.xml.rels", Data("\(xmlProlog)\(b64s("PFJlbGF0aW9uc2hpcHMgeG1sbnM9Ig=="))\(relPkgNs)\(b64s("Ij48UmVsYXRpb25zaGlwIElkPSJySWQxIiBUeXBlPSI="))\(relDocNs)\(b64s("L3NsaWRlTGF5b3V0IiBUYXJnZXQ9Ii4uL3NsaWRlTGF5b3V0cy9zbGlkZUxheW91dDEueG1sIi8+PFJlbGF0aW9uc2hpcCBJZD0icklkMiIgVHlwZT0i"))\(relDocNs)\(b64s("L3RoZW1lIiBUYXJnZXQ9Ii4uL3RoZW1lL3RoZW1lMS54bWwiLz48L1JlbGF0aW9uc2hpcHM+"))".utf8)),
            ("ppt/slideLayouts/slideLayout1.xml", Data("\(xmlProlog)\(b64s("PHA6c2xkTGF5b3V0IHhtbG5zOmE9Ig=="))\(aNs)\(b64s("IiB4bWxuczpyPSI="))\(relDocNs)\(b64s("IiB4bWxuczpwPSI="))\(pNs)\(b64s("IiB0eXBlPSJ0aXRsZUFuZE9iaiIgcHJlc2VydmU9IjEiPjxwOmNTbGQgbmFtZT0iVGl0bGUgYW5kIENvbnRlbnQiPjxwOnNwVHJlZT48cDpudkdycFNwUHI+PHA6Y052UHIgaWQ9IjEiIG5hbWU9IiIvPjxwOmNOdkdycFNwUHIvPjxwOm52UHIvPjwvcDpudkdycFNwUHI+PHA6Z3JwU3BQcj48YTp4ZnJtPjxhOm9mZiB4PSIwIiB5PSIwIi8+PGE6ZXh0IGN4PSIwIiBjeT0iMCIvPjxhOmNoT2ZmIHg9IjAiIHk9IjAiLz48YTpjaEV4dCBjeD0iMCIgY3k9IjAiLz48L2E6eGZybT48L3A6Z3JwU3BQcj48L3A6c3BUcmVlPjwvcDpjU2xkPjxwOmNsck1hcE92cj48YTptYXN0ZXJDbHJNYXBwaW5nLz48L3A6Y2xyTWFwT3ZyPjwvcDpzbGRMYXlvdXQ+"))".utf8)),
            ("ppt/slideLayouts/_rels/slideLayout1.xml.rels", Data("\(xmlProlog)\(b64s("PFJlbGF0aW9uc2hpcHMgeG1sbnM9Ig=="))\(relPkgNs)\(b64s("Ij48UmVsYXRpb25zaGlwIElkPSJySWQxIiBUeXBlPSI="))\(relDocNs)\(b64s("L3NsaWRlTWFzdGVyIiBUYXJnZXQ9Ii4uL3NsaWRlTWFzdGVycy9zbGlkZU1hc3RlcjEueG1sIi8+PC9SZWxhdGlvbnNoaXBzPg=="))".utf8)),
            ("ppt/theme/theme1.xml", Data("\(xmlProlog)\(b64s("PGE6dGhlbWUgeG1sbnM6YT0i"))\(aNs)\(b64s("IiBuYW1lPSJSdW5Ob3RlIj48YTp0aGVtZUVsZW1lbnRzPjxhOmNsclNjaGVtZSBuYW1lPSJSdW5Ob3RlIj48YTpkazE+PGE6c3JnYkNsciB2YWw9IjIzMkIyNyIvPjwvYTpkazE+PGE6bHQxPjxhOnNyZ2JDbHIgdmFsPSJGRkZGRkYiLz48L2E6bHQxPjxhOmRrMj48YTpzcmdiQ2xyIHZhbD0iM0Q0QjQ0Ii8+PC9hOmRrMj48YTpsdDI+PGE6c3JnYkNsciB2YWw9IkY0RjJFQyIvPjwvYTpsdDI+PGE6YWNjZW50MT48YTpzcmdiQ2xyIHZhbD0iNEI4Qjc4Ii8+PC9hOmFjY2VudDE+PGE6YWNjZW50Mj48YTpzcmdiQ2xyIHZhbD0iM0I3REQ4Ii8+PC9hOmFjY2VudDI+PGE6YWNjZW50Mz48YTpzcmdiQ2xyIHZhbD0iRTA4QTJFIi8+PC9hOmFjY2VudDM+PGE6YWNjZW50ND48YTpzcmdiQ2xyIHZhbD0iRDk0QjRCIi8+PC9hOmFjY2VudDQ+PGE6YWNjZW50NT48YTpzcmdiQ2xyIHZhbD0iN0I2MUZGIi8+PC9hOmFjY2VudDU+PGE6YWNjZW50Nj48YTpzcmdiQ2xyIHZhbD0iMkE5RDhGIi8+PC9hOmFjY2VudDY+PGE6aGxpbms+PGE6c3JnYkNsciB2YWw9IjNCN0REOCIvPjwvYTpobGluaz48YTpmb2xIbGluaz48YTpzcmdiQ2xyIHZhbD0iNkM3NTdEIi8+PC9hOmZvbEhsaW5rPjwvYTpjbHJTY2hlbWU+PGE6Zm9udFNjaGVtZSBuYW1lPSJSdW5Ob3RlIj48YTptYWpvckZvbnQ+PGE6bGF0aW4gdHlwZWZhY2U9IkNhbGlicmkiLz48YTplYSB0eXBlZmFjZT0iUGluZ0ZhbmcgU0MiLz48YTpjcyB0eXBlZmFjZT0iIi8+PC9hOm1ham9yRm9udD48YTptaW5vckZvbnQ+PGE6bGF0aW4gdHlwZWZhY2U9IkNhbGlicmkiLz48YTplYSB0eXBlZmFjZT0iUGluZ0ZhbmcgU0MiLz48YTpjcyB0eXBlZmFjZT0iIi8+PC9hOm1pbm9yRm9udD48L2E6Zm9udFNjaGVtZT48YTpmbXRTY2hlbWUgbmFtZT0iUnVuTm90ZSI+PGE6ZmlsbFN0eWxlTHN0PjxhOnNvbGlkRmlsbD48YTpzY2hlbWVDbHIgdmFsPSJwaENsciIvPjwvYTpzb2xpZEZpbGw+PGE6c29saWRGaWxsPjxhOnNjaGVtZUNsciB2YWw9InBoQ2xyIi8+PC9hOnNvbGlkRmlsbD48YTpzb2xpZEZpbGw+PGE6c2NoZW1lQ2xyIHZhbD0icGhDbHIiLz48L2E6c29saWRGaWxsPjwvYTpmaWxsU3R5bGVMc3Q+PGE6bG5TdHlsZUxzdD48YTpsbiB3PSI5NTI1Ij48YTpzb2xpZEZpbGw+PGE6c2NoZW1lQ2xyIHZhbD0icGhDbHIiLz48L2E6c29saWRGaWxsPjwvYTpsbj48YTpsbiB3PSI5NTI1Ij48YTpzb2xpZEZpbGw+PGE6c2NoZW1lQ2xyIHZhbD0icGhDbHIiLz48L2E6c29saWRGaWxsPjwvYTpsbj48YTpsbiB3PSI5NTI1Ij48YTpzb2xpZEZpbGw+PGE6c2NoZW1lQ2xyIHZhbD0icGhDbHIiLz48L2E6c29saWRGaWxsPjwvYTpsbj48L2E6bG5TdHlsZUxzdD48YTplZmZlY3RTdHlsZUxzdD48YTplZmZlY3RTdHlsZT48YTplZmZlY3RMc3QvPjwvYTplZmZlY3RTdHlsZT48YTplZmZlY3RTdHlsZT48YTplZmZlY3RMc3QvPjwvYTplZmZlY3RTdHlsZT48YTplZmZlY3RTdHlsZT48YTplZmZlY3RMc3QvPjwvYTplZmZlY3RTdHlsZT48L2E6ZWZmZWN0U3R5bGVMc3Q+PGE6YmdGaWxsU3R5bGVMc3Q+PGE6c29saWRGaWxsPjxhOnNjaGVtZUNsciB2YWw9InBoQ2xyIi8+PC9hOnNvbGlkRmlsbD48YTpzb2xpZEZpbGw+PGE6c2NoZW1lQ2xyIHZhbD0icGhDbHIiLz48L2E6c29saWRGaWxsPjxhOnNvbGlkRmlsbD48YTpzY2hlbWVDbHIgdmFsPSJwaENsciIvPjwvYTpzb2xpZEZpbGw+PC9hOmJnRmlsbFN0eWxlTHN0PjwvYTpmbXRTY2hlbWU+PC9hOnRoZW1lRWxlbWVudHM+PC9hOnRoZW1lPg=="))".utf8)),
        ]
        entries.append(contentsOf: slideEntries)
        return try MinimalZipArchive.createDeflatedZip(entries: entries)
    }
}
