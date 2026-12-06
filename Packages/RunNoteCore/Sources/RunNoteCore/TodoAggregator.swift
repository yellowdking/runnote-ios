import Foundation

public struct AggregatedTodoItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var noteId: String
    public var noteTitle: String
    public var itemIndex: Int
    public var text: String
    public var checked: Bool
    public var dueAt: String
    public var dueDate: Date?

    public init(
        id: String = "",
        noteId: String,
        noteTitle: String,
        itemIndex: Int,
        text: String,
        checked: Bool,
        dueAt: String = "",
        dueDate: Date? = nil
    ) {
        let normalizedDue = TodoAggregator.normalizeDueString(dueAt)
        self.id = id.isEmpty ? "\(noteId)#\(itemIndex)" : id
        self.noteId = noteId
        self.noteTitle = noteTitle
        self.itemIndex = itemIndex
        self.text = text
        self.checked = checked
        self.dueAt = normalizedDue
        self.dueDate = dueDate ?? TodoAggregator.parseDueDate(normalizedDue)
    }

    public var hasExplicitTime: Bool {
        dueAt.count > 10 && dueAt.contains(":")
    }

    public func isDueToday(at now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let dueDate else { return false }
        return calendar.isDate(dueDate, inSameDayAs: now)
    }

    public func isOverdue(at now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard !checked, let dueDate else { return false }
        if hasExplicitTime {
            return dueDate < now
        }
        return calendar.startOfDay(for: dueDate) < calendar.startOfDay(for: now)
    }
}

public enum TodoAggregator {
    public static let defaultTodoNoteTitle = "待办清单"

    private static let mdTaskLineRegex = try! NSRegularExpression(
        pattern: #"^([ \t]*[-*+][ \t]+\[)([ xX])(\][ \t]*)(.*)$"#
    )
    private static let inlineCodeRegex = try! NSRegularExpression(pattern: "`[^`]+`")
    private static let mdLinkOrImageRegex = try! NSRegularExpression(pattern: #"!?\[[^\]]*\]\([^)]*\)"#)
    private static let dueTokenRegex = try! NSRegularExpression(
        pattern: #"@(\d{4}-\d{2}-\d{2})(?:[ \t]+(\d{2}:\d{2}))?"#
    )
    private static let dueExactStringRegex = try! NSRegularExpression(
        pattern: #"^@?(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2}))?$"#
    )
    private static let multiHorizontalSpaceRegex = try! NSRegularExpression(pattern: #"[ \t]{2,}"#)

    private static let htmlPreBlockRegex = try! NSRegularExpression(
        pattern: #"<pre\b[^>]*>.*?</pre>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let htmlLiRegex = try! NSRegularExpression(
        pattern: #"<li\b([^>]*)>(.*?)</li>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let htmlTagRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#)
    private static let dataCheckedAttrRegex = try! NSRegularExpression(
        pattern: #"\bdata-checked\s*=\s*["'](true|false)["']"#,
        options: [.caseInsensitive]
    )
    private static let dataDueAttrRegex = try! NSRegularExpression(
        pattern: #"\bdata-due\s*=\s*["']([^"']*)["']"#,
        options: [.caseInsensitive]
    )
    private static let taskClassAttrRegex = try! NSRegularExpression(
        pattern: #"\bclass\s*=\s*["'][^"']*\b(?:task-list-item|todo-item|checklist-item)\b[^"']*["']"#,
        options: [.caseInsensitive]
    )
    private static let checkboxInputTagRegex = try! NSRegularExpression(
        pattern: #"<input\b([^>]*\btype\s*=\s*["']checkbox["'][^>]*)>"#,
        options: [.caseInsensitive]
    )
    private static let inputCheckedAttrRegex = try! NSRegularExpression(
        pattern: #"\s*\bchecked(?:\s*=\s*(?:["'][^"']*["']|[^\s>]+))?"#,
        options: [.caseInsensitive]
    )

    private static let allowedLeadingDueBoundary: Set<Character> = [
        " ", "\t", ",", "，", ";", "；", "(", "（", "[", "【",
    ]
    private static let allowedTrailingDueBoundary: Set<Character> = [
        " ", "\t", ",", "，", ".", "。", ";", "；", ":", "：", "!", "！", "?", "？", ")", "）", "]", "】",
    ]

    // MARK: - Public API

    /// Scans all non-trashed notes in `vault` and aggregates Markdown & HTML checklist items with optional deadlines.
    public static func listTodos(in vault: VaultManager, now: Date = Date()) throws -> [AggregatedTodoItem] {
        let summaries = try vault.listNotes(trashed: false)
        var aggregated: [AggregatedTodoItem] = []
        let cal = Calendar.current

        for summary in summaries where !summary.trashed {
            if vault.isNoteLockedEffective(summary.id) {
                continue
            }
            guard let note = try? vault.getNote(noteId: summary.id), !note.trashed else {
                continue
            }
            if note.noteLock?.enabled == true && vault.isNoteLockedEffective(note.id) {
                continue
            }
            let items = extractTodos(from: note, calendar: cal)
            aggregated.append(contentsOf: items)
        }
        _ = now
        return aggregated
    }

    /// Updates the exact `itemIndex` checkbox in both `markdown` and `html` of the source note and saves via `vault.saveNote(...)`.
    @discardableResult
    public static func setTodoChecked(
        vault: VaultManager,
        noteId: String,
        itemIndex: Int,
        checked: Bool
    ) throws -> Note {
        guard itemIndex >= 0 else {
            throw VaultError.invalidArgument("待办序号无效")
        }
        if vault.isNoteLockedEffective(noteId) {
            throw VaultError.locked
        }
        var note = try vault.getNote(noteId: noteId)
        if vault.isNoteLockedEffective(note.id) {
            throw VaultError.locked
        }
        guard !note.trashed else {
            throw VaultError.notFound("笔记位于废纸篓中")
        }

        let rawMd = note.content["markdown"]?.stringValue ?? ""
        let rawHtml = note.content["html"]?.stringValue ?? ""
        let hasMd = !rawMd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasHtml = !rawHtml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var updatedMd: String?
        var updatedHtml: String?

        if hasMd {
            updatedMd = mutateMarkdownTodoChecked(in: rawMd, itemIndex: itemIndex, checked: checked)
        }
        if hasHtml {
            updatedHtml = mutateHtmlTodoChecked(in: rawHtml, itemIndex: itemIndex, checked: checked)
        }

        guard updatedMd != nil || updatedHtml != nil else {
            throw VaultError.notFound("找不到目标待办项")
        }

        if let md = updatedMd {
            note.content["markdown"] = .string(md)
            if let html = updatedHtml {
                note.content["html"] = .string(html)
            } else {
                note.content["html"] = .string(NoteCodec.markdownToHtml(md))
            }
        } else if let html = updatedHtml {
            note.content["html"] = .string(html)
            let derivedMd = NoteCodec.htmlToMarkdown(html)
            note.content["markdown"] = .string(derivedMd)
        }

        if note.content["embeds"] == nil {
            note.content["embeds"] = .array([])
        }

        _ = try vault.saveNote(note)
        return try vault.getNote(noteId: note.id)
    }

    /// Writes or removes `@YYYY-MM-DD[ HH:mm]` and `data-due` on the exact `itemIndex` task in the source note and saves.
    @discardableResult
    public static func setTodoDue(
        vault: VaultManager,
        noteId: String,
        itemIndex: Int,
        dueAt: String
    ) throws -> Note {
        guard itemIndex >= 0 else {
            throw VaultError.invalidArgument("待办序号无效")
        }
        let trimmedDue = dueAt.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDue: String
        if trimmedDue.isEmpty {
            normalizedDue = ""
        } else {
            normalizedDue = normalizeDueString(trimmedDue)
            guard !normalizedDue.isEmpty else {
                throw VaultError.invalidArgument("无效的提醒时间")
            }
        }

        if vault.isNoteLockedEffective(noteId) {
            throw VaultError.locked
        }
        var note = try vault.getNote(noteId: noteId)
        if vault.isNoteLockedEffective(note.id) {
            throw VaultError.locked
        }
        guard !note.trashed else {
            throw VaultError.notFound("笔记位于废纸篓中")
        }

        let rawMd = note.content["markdown"]?.stringValue ?? ""
        let rawHtml = note.content["html"]?.stringValue ?? ""
        let hasMd = !rawMd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasHtml = !rawHtml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var updatedMd: String?
        var updatedHtml: String?

        if hasMd {
            updatedMd = mutateMarkdownTodoDue(in: rawMd, itemIndex: itemIndex, dueAt: normalizedDue)
        }
        if hasHtml {
            updatedHtml = mutateHtmlTodoDue(in: rawHtml, itemIndex: itemIndex, dueAt: normalizedDue)
        }

        guard updatedMd != nil || updatedHtml != nil else {
            throw VaultError.notFound("找不到目标待办项")
        }

        if let md = updatedMd {
            note.content["markdown"] = .string(md)
            if let html = updatedHtml {
                note.content["html"] = .string(html)
            } else {
                note.content["html"] = .string(NoteCodec.markdownToHtml(md))
            }
        } else if let html = updatedHtml {
            note.content["html"] = .string(html)
            let derivedMd = NoteCodec.htmlToMarkdown(html)
            note.content["markdown"] = .string(derivedMd)
        }

        if note.content["embeds"] == nil {
            note.content["embeds"] = .array([])
        }

        _ = try vault.saveNote(note)
        return try vault.getNote(noteId: note.id)
    }

    /// Appends a new unchecked task to `"待办清单"` note, creating it if absent.
    @discardableResult
    public static func quickAddTodo(
        vault: VaultManager,
        text: String,
        dueAt: String = ""
    ) throws -> Note {
        guard vault.isUnlocked else {
            throw VaultError.locked
        }

        let singleLineRaw = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLineRaw.isEmpty else {
            throw VaultError.invalidArgument("待办内容不能为空")
        }

        let trimmedExplicitDue = dueAt.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitDue: String
        if trimmedExplicitDue.isEmpty {
            explicitDue = ""
        } else {
            explicitDue = normalizeDueString(trimmedExplicitDue)
            guard !explicitDue.isEmpty else {
                throw VaultError.invalidArgument("无效的提醒时间")
            }
        }

        let (strippedInlineText, inlineDue) = extractInlineDue(from: singleLineRaw)
        let resolvedDue = !explicitDue.isEmpty ? explicitDue : inlineDue
        let cleanTaskBody = strippedInlineText.isEmpty ? singleLineRaw : strippedInlineText
        let markdownLine = resolvedDue.isEmpty
            ? "- [ ] \(cleanTaskBody)"
            : "- [ ] \(cleanTaskBody) @\(resolvedDue)"

        let activeTextNotes = try vault.listNotes(trashed: false, type: "text")
        if let targetSummary = activeTextNotes.first(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == defaultTodoNoteTitle
                && !vault.isNoteLockedEffective($0.id)
        }) {
            var existingNote = try vault.getNote(noteId: targetSummary.id)
            let prevMdRaw = existingNote.content["markdown"]?.stringValue ?? ""
            let prevHtmlRaw = existingNote.content["html"]?.stringValue ?? ""
            let baseMd = (!prevMdRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? prevMdRaw
                : NoteCodec.htmlToMarkdown(prevHtmlRaw))
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: #"\n+$"#, with: "", options: .regularExpression)

            let nextMd = baseMd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? markdownLine
                : "\(baseMd)\n\(markdownLine)"
            existingNote.content["markdown"] = .string(nextMd)

            let trimmedPrevHtml = prevHtmlRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedPrevHtml.isEmpty && trimmedPrevHtml != "<p></p>" {
                let singleLiHtml = NoteCodec.markdownToHtml(markdownLine)
                existingNote.content["html"] = .string(appendChecklistHtml(singleLiHtml, into: prevHtmlRaw, fallbackMarkdown: nextMd))
            } else {
                existingNote.content["html"] = .string(NoteCodec.markdownToHtml(nextMd))
            }
            if existingNote.content["embeds"] == nil {
                existingNote.content["embeds"] = .array([])
            }

            _ = try vault.saveNote(existingNote)
            return try vault.getNote(noteId: existingNote.id)
        } else {
            let inboxId = resolveInboxNotebookId(vault: vault)
            let content: [String: JSONValue] = [
                "html": .string(NoteCodec.markdownToHtml(markdownLine)),
                "markdown": .string(markdownLine),
                "embeds": .array([]),
            ]
            return try vault.createNote(
                type: "text",
                title: defaultTodoNoteTitle,
                notebookId: inboxId,
                tags: [],
                content: content
            )
        }
    }

    // MARK: - Deadline Parsing & Formatting Helpers

    /// Normalizes `"YYYY-MM-DD"` or `"YYYY-MM-DD HH:mm"` (returning `""` if invalid).
    public static func normalizeDueString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let m = dueExactStringRegex.firstMatch(in: trimmed, range: nsRange),
              let yR = Range(m.range(at: 1), in: trimmed),
              let moR = Range(m.range(at: 2), in: trimmed),
              let dR = Range(m.range(at: 3), in: trimmed),
              let year = Int(trimmed[yR]),
              let month = Int(trimmed[moR]),
              let day = Int(trimmed[dR]),
              (1970...9999).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return ""
        }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let checkComps = DateComponents(year: year, month: month, day: day)
        guard let validDate = gregorian.date(from: checkComps) else { return "" }
        let verified = gregorian.dateComponents([.year, .month, .day], from: validDate)
        guard verified.year == year, verified.month == month, verified.day == day else {
            return ""
        }

        if m.range(at: 4).location != NSNotFound,
           m.range(at: 5).location != NSNotFound,
           let hR = Range(m.range(at: 4), in: trimmed),
           let miR = Range(m.range(at: 5), in: trimmed),
           let hour = Int(trimmed[hR]),
           let minute = Int(trimmed[miR]) {
            guard (0...23).contains(hour), (0...59).contains(minute) else {
                return ""
            }
            return String(format: "%04d-%02d-%02d %02d:%02d", Int32(year), Int32(month), Int32(day), Int32(hour), Int32(minute))
        }

        return String(format: "%04d-%02d-%02d", Int32(year), Int32(month), Int32(day))
    }

    /// Parses `"YYYY-MM-DD"` (end-of-day 23:59 local) or `"YYYY-MM-DD HH:mm"` into `Date`.
    public static func parseDueDate(_ rawDue: String, calendar: Calendar = .current) -> Date? {
        let norm = normalizeDueString(rawDue)
        guard !norm.isEmpty else { return nil }
        let parts = norm.split(separator: " ")
        let dateParts = parts[0].split(separator: "-")
        guard dateParts.count == 3,
              let year = Int(dateParts[0]),
              let month = Int(dateParts[1]),
              let day = Int(dateParts[2]) else {
            return nil
        }

        var hour = 23
        var minute = 59
        if parts.count == 2 {
            let timeParts = parts[1].split(separator: ":")
            guard timeParts.count == 2,
                  let h = Int(timeParts[0]),
                  let m = Int(timeParts[1]) else {
                return nil
            }
            hour = h
            minute = m
        }

        let comps = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
        return calendar.date(from: comps)
    }

    public static func formatDueString(from date: Date, includeTime: Bool, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let y = Int32(comps.year ?? 2026)
        let mo = Int32(comps.month ?? 1)
        let d = Int32(comps.day ?? 1)
        if includeTime {
            let h = Int32(comps.hour ?? 9)
            let mi = Int32(comps.minute ?? 0)
            return String(format: "%04d-%02d-%02d %02d:%02d", y, mo, d, h, mi)
        }
        return String(format: "%04d-%02d-%02d", y, mo, d)
    }

    /// Extracts `@YYYY-MM-DD[ HH:mm]` from a task line while ignoring inline code and Markdown links.
    public static func extractInlineDue(from rawLineBody: String) -> (cleanText: String, dueAt: String) {
        guard rawLineBody.contains("@") else {
            return (stripSimpleMarkdownFormatting(rawLineBody), "")
        }
        let (strippedRaw, dueAt) = stripInlineDuePreservingMarkdown(from: rawLineBody)
        return (stripSimpleMarkdownFormatting(strippedRaw), dueAt)
    }

    // MARK: - Internal Extraction & Surgical Mutation

    public static func extractTodos(from note: Note, calendar: Calendar = .current) -> [AggregatedTodoItem] {
        guard !note.trashed else { return [] }
        let rawMd = note.content["markdown"]?.stringValue ?? ""
        let rawHtml = note.content["html"]?.stringValue ?? ""
        let noteTitle = note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名笔记" : note.title

        let htmlParsed = parseHtmlChecklistItems(in: rawHtml)
        let hasMd = !rawMd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if hasMd {
            let mdParsed = parseMarkdownChecklistItems(in: rawMd)
            if !mdParsed.isEmpty {
                return mdParsed.enumerated().map { idx, entry in
                    var resolvedDue = entry.dueAt
                    if resolvedDue.isEmpty, idx < htmlParsed.count, !htmlParsed[idx].dueAt.isEmpty {
                        resolvedDue = htmlParsed[idx].dueAt
                    }
                    return AggregatedTodoItem(
                        noteId: note.id,
                        noteTitle: noteTitle,
                        itemIndex: idx,
                        text: entry.text,
                        checked: entry.checked,
                        dueAt: resolvedDue,
                        dueDate: parseDueDate(resolvedDue, calendar: calendar)
                    )
                }
            }
        }

        if !htmlParsed.isEmpty {
            return htmlParsed.enumerated().map { idx, entry in
                AggregatedTodoItem(
                    noteId: note.id,
                    noteTitle: noteTitle,
                    itemIndex: idx,
                    text: entry.text,
                    checked: entry.checked,
                    dueAt: entry.dueAt,
                    dueDate: parseDueDate(entry.dueAt, calendar: calendar)
                )
            }
        }

        return []
    }

    private struct RawParsedTodo {
        var text: String
        var checked: Bool
        var dueAt: String
    }

    private static func parseMarkdownChecklistItems(in markdown: String) -> [RawParsedTodo] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var items: [RawParsedTodo] = []
        var inCodeFence = false

        for line in lines {
            let trimmedFence = line.trimmingCharacters(in: .whitespaces)
            if trimmedFence.hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }

            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let m = mdTaskLineRegex.firstMatch(in: line, range: nsRange),
                  let markR = Range(m.range(at: 2), in: line),
                  let bodyR = Range(m.range(at: 4), in: line) else {
                continue
            }
            let isChecked = line[markR].lowercased() == "x"
            let rawBody = String(line[bodyR]).trimmingCharacters(in: .whitespaces)
            let (cleanText, dueAt) = extractInlineDue(from: rawBody)
            items.append(RawParsedTodo(text: cleanText, checked: isChecked, dueAt: dueAt))
        }
        return items
    }

    private struct HtmlChecklistMatch {
        var fullRange: NSRange
        var attrs: String
        var inner: String
        var checked: Bool
        var attrDue: String
    }

    private static func findHtmlChecklistMatches(in html: String) -> [HtmlChecklistMatch] {
        guard !html.isEmpty else { return [] }
        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        let preRanges = htmlPreBlockRegex.matches(in: html, range: fullRange).map(\.range)
        let liMatches = htmlLiRegex.matches(in: html, range: fullRange)
        var results: [HtmlChecklistMatch] = []

        for m in liMatches where m.numberOfRanges >= 3 {
            if preRanges.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) {
                continue
            }
            guard let attrsR = Range(m.range(at: 1), in: html),
                  let innerR = Range(m.range(at: 2), in: html) else {
                continue
            }
            let attrs = String(html[attrsR])
            let inner = String(html[innerR])

            let attrsNSRange = NSRange(attrs.startIndex..<attrs.endIndex, in: attrs)
            let innerNSRange = NSRange(inner.startIndex..<inner.endIndex, in: inner)

            var isTask = false
            var isChecked = false

            if let dcMatch = dataCheckedAttrRegex.firstMatch(in: attrs, range: attrsNSRange),
               let valR = Range(dcMatch.range(at: 1), in: attrs) {
                isTask = true
                isChecked = attrs[valR].lowercased() == "true"
            } else if let inputMatch = checkboxInputTagRegex.firstMatch(in: inner, range: innerNSRange),
                      let inputAttrsR = Range(inputMatch.range(at: 1), in: inner) {
                isTask = true
                let inputAttrs = String(inner[inputAttrsR])
                let iaRange = NSRange(inputAttrs.startIndex..<inputAttrs.endIndex, in: inputAttrs)
                isChecked = inputCheckedAttrRegex.firstMatch(in: inputAttrs, range: iaRange) != nil
            } else if taskClassAttrRegex.firstMatch(in: attrs, range: attrsNSRange) != nil {
                isTask = true
                isChecked = false
            }

            guard isTask else { continue }

            var attrDue = ""
            if let dueMatch = dataDueAttrRegex.firstMatch(in: attrs, range: attrsNSRange),
               let dueValR = Range(dueMatch.range(at: 1), in: attrs) {
                attrDue = normalizeDueString(NoteCodec.unescapeHtml(String(attrs[dueValR])))
            } else if let innerDueMatch = dataDueAttrRegex.firstMatch(in: inner, range: innerNSRange),
                      let dueValR = Range(innerDueMatch.range(at: 1), in: inner) {
                attrDue = normalizeDueString(NoteCodec.unescapeHtml(String(inner[dueValR])))
            }

            results.append(
                HtmlChecklistMatch(
                    fullRange: m.range,
                    attrs: attrs,
                    inner: inner,
                    checked: isChecked,
                    attrDue: attrDue
                )
            )
        }
        return results
    }

    private static func parseHtmlChecklistItems(in html: String) -> [RawParsedTodo] {
        let matches = findHtmlChecklistMatches(in: html)
        return matches.map { item in
            let innerNoInput = checkboxInputTagRegex.stringByReplacingMatches(
                in: item.inner,
                range: NSRange(item.inner.startIndex..<item.inner.endIndex, in: item.inner),
                withTemplate: " "
            )
            let plain = NoteCodec.stripHtml(innerNoInput)
            let (cleanText, inlineDue) = extractInlineDue(from: plain)
            let resolvedDue = !item.attrDue.isEmpty ? item.attrDue : inlineDue
            return RawParsedTodo(text: cleanText, checked: item.checked, dueAt: resolvedDue)
        }
    }

    private static func mutateMarkdownTodoChecked(in markdown: String, itemIndex: Int, checked: Bool) -> String? {
        let hasCrLf = markdown.contains("\r\n")
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        var inCodeFence = false
        var currentIdx = 0

        for lineIdx in lines.indices {
            let line = lines[lineIdx]
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }

            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let m = mdTaskLineRegex.firstMatch(in: line, range: nsRange),
                  let g1 = Range(m.range(at: 1), in: line),
                  let g3 = Range(m.range(at: 3), in: line),
                  let g4 = Range(m.range(at: 4), in: line) else {
                continue
            }
            if currentIdx == itemIndex {
                let mark = checked ? "x" : " "
                lines[lineIdx] = "\(line[g1])\(mark)\(line[g3])\(line[g4])"
                return lines.joined(separator: hasCrLf ? "\r\n" : "\n")
            }
            currentIdx += 1
        }
        return nil
    }

    private static func mutateMarkdownTodoDue(in markdown: String, itemIndex: Int, dueAt: String) -> String? {
        let hasCrLf = markdown.contains("\r\n")
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        var inCodeFence = false
        var currentIdx = 0

        for lineIdx in lines.indices {
            let line = lines[lineIdx]
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }

            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let m = mdTaskLineRegex.firstMatch(in: line, range: nsRange),
                  let g1 = Range(m.range(at: 1), in: line),
                  let g2 = Range(m.range(at: 2), in: line),
                  let g3 = Range(m.range(at: 3), in: line),
                  let g4 = Range(m.range(at: 4), in: line) else {
                continue
            }
            if currentIdx == itemIndex {
                let prefix = String(line[g1])
                let mark = String(line[g2])
                let rawBracketTail = String(line[g3])
                let sep = (rawBracketTail.hasSuffix(" ") || rawBracketTail.hasSuffix("\t"))
                    ? rawBracketTail
                    : "\(rawBracketTail) "
                let (cleanBody, _) = stripInlineDuePreservingMarkdown(from: String(line[g4]))
                if dueAt.isEmpty {
                    lines[lineIdx] = cleanBody.isEmpty ? "\(prefix)\(mark)]" : "\(prefix)\(mark)\(sep)\(cleanBody)"
                } else {
                    lines[lineIdx] = cleanBody.isEmpty
                        ? "\(prefix)\(mark)\(sep)@\(dueAt)"
                        : "\(prefix)\(mark)\(sep)\(cleanBody) @\(dueAt)"
                }
                return lines.joined(separator: hasCrLf ? "\r\n" : "\n")
            }
            currentIdx += 1
        }
        return nil
    }

    private static func mutateHtmlTodoChecked(in html: String, itemIndex: Int, checked: Bool) -> String? {
        let matches = findHtmlChecklistMatches(in: html)
        guard matches.indices.contains(itemIndex),
              let fullSwiftRange = Range(matches[itemIndex].fullRange, in: html) else {
            return nil
        }
        let target = matches[itemIndex]
        let boolStr = checked ? "true" : "false"

        var nextAttrs = target.attrs
        let attrsNSRange = NSRange(nextAttrs.startIndex..<nextAttrs.endIndex, in: nextAttrs)
        if let dcMatch = dataCheckedAttrRegex.firstMatch(in: nextAttrs, range: attrsNSRange),
           let dcRange = Range(dcMatch.range, in: nextAttrs) {
            nextAttrs.replaceSubrange(dcRange, with: "data-checked=\"\(boolStr)\"")
        } else {
            nextAttrs += " data-checked=\"\(boolStr)\""
        }

        var nextInner = target.inner
        let innerNSRange = NSRange(nextInner.startIndex..<nextInner.endIndex, in: nextInner)
        if let cbMatch = checkboxInputTagRegex.firstMatch(in: nextInner, range: innerNSRange),
           let cbFullRange = Range(cbMatch.range, in: nextInner) {
            var inputTag = String(nextInner[cbFullRange])
            inputTag = inputCheckedAttrRegex.stringByReplacingMatches(
                in: inputTag,
                range: NSRange(inputTag.startIndex..<inputTag.endIndex, in: inputTag),
                withTemplate: ""
            )
            if checked {
                if inputTag.hasSuffix("/>") {
                    inputTag = String(inputTag.dropLast(2)).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) + " checked />"
                } else if inputTag.hasSuffix(">") {
                    inputTag = String(inputTag.dropLast()).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) + " checked>"
                }
            }
            nextInner.replaceSubrange(cbFullRange, with: inputTag)
        }

        var out = html
        out.replaceSubrange(fullSwiftRange, with: "<li\(nextAttrs)>\(nextInner)</li>")
        return out
    }

    private static func mutateHtmlTodoDue(in html: String, itemIndex: Int, dueAt: String) -> String? {
        let matches = findHtmlChecklistMatches(in: html)
        guard matches.indices.contains(itemIndex),
              let fullSwiftRange = Range(matches[itemIndex].fullRange, in: html) else {
            return nil
        }
        let target = matches[itemIndex]

        var nextAttrs = target.attrs
        let attrsNSRange = NSRange(nextAttrs.startIndex..<nextAttrs.endIndex, in: nextAttrs)
        if dueAt.isEmpty {
            let removeDueRe = try! NSRegularExpression(
                pattern: #"\s*\bdata-due\s*=\s*["'][^"']*["']"#,
                options: [.caseInsensitive]
            )
            nextAttrs = removeDueRe.stringByReplacingMatches(in: nextAttrs, range: attrsNSRange, withTemplate: "")
        } else {
            let escapedDue = NoteCodec.escapeHtml(dueAt)
            if let dueMatch = dataDueAttrRegex.firstMatch(in: nextAttrs, range: attrsNSRange),
               let dueRange = Range(dueMatch.range, in: nextAttrs) {
                nextAttrs.replaceSubrange(dueRange, with: "data-due=\"\(escapedDue)\"")
            } else {
                nextAttrs += " data-due=\"\(escapedDue)\""
            }
        }

        let nextInner = updateDueInHtmlInner(target.inner, dueAt: dueAt)
        var out = html
        out.replaceSubrange(fullSwiftRange, with: "<li\(nextAttrs)>\(nextInner)</li>")
        return out
    }

    private static func updateDueInHtmlInner(_ inner: String, dueAt: String) -> String {
        let fullRange = NSRange(inner.startIndex..<inner.endIndex, in: inner)
        let tagMatches = htmlTagRegex.matches(in: inner, range: fullRange)

        var pieces: [(isTag: Bool, text: String)] = []
        var cursor = inner.startIndex
        for tm in tagMatches {
            guard let tr = Range(tm.range, in: inner) else { continue }
            if cursor < tr.lowerBound {
                pieces.append((false, String(inner[cursor..<tr.lowerBound])))
            }
            pieces.append((true, String(inner[tr])))
            cursor = tr.upperBound
        }
        if cursor < inner.endIndex {
            pieces.append((false, String(inner[cursor..<inner.endIndex])))
        }

        var inCodeTag = false
        for idx in pieces.indices {
            if pieces[idx].isTag {
                let low = pieces[idx].text.lowercased()
                if low.hasPrefix("<code") {
                    inCodeTag = true
                } else if low.hasPrefix("</code") {
                    inCodeTag = false
                }
                continue
            }
            if inCodeTag { continue }
            let (cleanedSlice, _) = stripInlineDuePreservingMarkdown(from: pieces[idx].text, trimEdges: false)
            pieces[idx].text = cleanedSlice
        }

        var rebuilt = pieces.map(\.text).joined()
        rebuilt = rebuilt.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
        if !dueAt.isEmpty {
            let escapedDue = NoteCodec.escapeHtml(dueAt)
            if rebuilt.isEmpty {
                rebuilt = "@\(escapedDue)"
            } else {
                rebuilt += " @\(escapedDue)"
            }
        }
        return rebuilt
    }

    private static func stripInlineDuePreservingMarkdown(
        from rawBody: String,
        trimEdges: Bool = true
    ) -> (cleanBody: String, dueAt: String) {
        let fullNSRange = NSRange(rawBody.startIndex..<rawBody.endIndex, in: rawBody)
        guard fullNSRange.length > 0 else { return ("", "") }

        var protectedRanges: [NSRange] = []
        for regex in [inlineCodeRegex, mdLinkOrImageRegex] {
            for m in regex.matches(in: rawBody, range: fullNSRange) {
                protectedRanges.append(m.range)
            }
        }

        let candidates = dueTokenRegex.matches(in: rawBody, range: fullNSRange)
        if candidates.isEmpty {
            return (trimEdges ? rawBody.trimmingCharacters(in: .whitespaces) : rawBody, "")
        }

        var acceptedRanges: [Range<String.Index>] = []
        var lastValidDue = ""

        for m in candidates {
            let matchNSRange = m.range(at: 0)
            if protectedRanges.contains(where: { NSIntersectionRange($0, matchNSRange).length > 0 }) {
                continue
            }
            guard let fullSwiftRange = Range(matchNSRange, in: rawBody),
                  let dateSwiftRange = Range(m.range(at: 1), in: rawBody) else {
                continue
            }

            if fullSwiftRange.lowerBound > rawBody.startIndex {
                let prev = rawBody[rawBody.index(before: fullSwiftRange.lowerBound)]
                if !allowedLeadingDueBoundary.contains(prev) {
                    continue
                }
            }
            if fullSwiftRange.upperBound < rawBody.endIndex {
                let next = rawBody[fullSwiftRange.upperBound]
                if !allowedTrailingDueBoundary.contains(next) {
                    continue
                }
            }

            var candidateStr = String(rawBody[dateSwiftRange])
            if m.range(at: 2).location != NSNotFound,
               let timeSwiftRange = Range(m.range(at: 2), in: rawBody) {
                candidateStr += " \(rawBody[timeSwiftRange])"
            }
            let normalized = normalizeDueString(candidateStr)
            guard !normalized.isEmpty else { continue }

            lastValidDue = normalized
            acceptedRanges.append(fullSwiftRange)
        }

        guard !acceptedRanges.isEmpty else {
            return (trimEdges ? rawBody.trimmingCharacters(in: .whitespaces) : rawBody, "")
        }

        let removedAtEnd = acceptedRanges.last?.upperBound == rawBody.endIndex
        var cleaned = rawBody
        for r in acceptedRanges.reversed() {
            cleaned.removeSubrange(r)
        }
        cleaned = multiHorizontalSpaceRegex.stringByReplacingMatches(
            in: cleaned,
            range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned),
            withTemplate: " "
        )
        if trimEdges {
            cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        } else if removedAtEnd {
            cleaned = cleaned.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
        }
        return (cleaned, lastValidDue)
    }

    private static func stripSimpleMarkdownFormatting(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "==", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func appendChecklistHtml(_ singleChecklistHtml: String, into existingHtml: String, fallbackMarkdown: String) -> String {
        guard let liStart = singleChecklistHtml.range(of: "<li"),
              let liEnd = singleChecklistHtml.range(of: "</li>", options: .backwards) else {
            return NoteCodec.markdownToHtml(fallbackMarkdown)
        }
        let liTag = String(singleChecklistHtml[liStart.lowerBound..<liEnd.upperBound])
        let trimmed = existingHtml.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("</ul>"),
           let lastUlOpen = trimmed.range(of: "<ul", options: [.backwards, .caseInsensitive]),
           trimmed[lastUlOpen.lowerBound...].lowercased().contains("checklist") {
            let prefix = trimmed.dropLast(5)
            return "\(prefix)\(liTag)</ul>"
        }
        return "\(trimmed)\(singleChecklistHtml)"
    }

    private static func resolveInboxNotebookId(vault: VaultManager) -> String? {
        guard let cfg = try? vault.getConfig() else { return nil }
        if let inbox = cfg.notebooks.first(where: { $0.id == "nb-inbox" || $0.name == "随手记" }) {
            return inbox.id
        }
        return cfg.notebooks.first?.id
    }
}
