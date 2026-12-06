import Foundation

public enum QuickCaptureService {
    private static let inlineCodeRegex = try! NSRegularExpression(pattern: "`[^`]+`")
    private static let mdLinkOrImageRegex = try! NSRegularExpression(pattern: #"!?\[[^\]]*\]\([^)]*\)"#)
    private static let urlSchemeRegex = try! NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9+.-]*://[^\s)\]>]+"#)
    private static let candidateHashtagRegex = try! NSRegularExpression(pattern: #"#([\p{L}\p{N}_][\p{L}\p{N}_-]{0,39})"#)
    private static let multiHorizontalSpaceRegex = try! NSRegularExpression(pattern: #"[ \t]{2,}"#)
    private static let markdownBlockStartRegex = try! NSRegularExpression(
        pattern: #"^(?:#{1,6}\s+|[-*+]\s+|\d+\.\s+|>\s*|```)"#
    )

    private static let allowedLeadingPunctuation: Set<Character> = [
        ",", "，", "。", "；", ";", "！", "!", "？", "?", "、",
    ]

    private static let allowedTrailingPunctuation: Set<Character> = [
        ",", "，", ".", "。", "；", ";", ":", "：", "！", "!", "？", "?", "、",
        ")", "）", "]", "】", "\"", "'", "“", "”", "‘", "’", "#",
    ]

    /// Extracts inline `#标签` tokens (CJK & ASCII) while preserving Markdown `#` headings,
    /// fenced/inline code blocks, Markdown links, and URLs containing `#anchor` fragments.
    public static func extractInlineTags(from rawText: String) -> (cleanText: String, tags: [String]) {
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ("", [])
        }

        let lines = normalized.components(separatedBy: "\n")
        var extractedTags: [String] = []
        var seenTags = Set<String>()
        var outputLines: [String] = []
        outputLines.reserveCapacity(lines.count)
        var inCodeFence = false

        for line in lines {
            let trimmedFenceCheck = line.trimmingCharacters(in: .whitespaces)
            if trimmedFenceCheck.hasPrefix("```") {
                inCodeFence.toggle()
                outputLines.append(line)
                continue
            }
            if inCodeFence {
                outputLines.append(line)
                continue
            }

            let nsLine = line as NSString
            let fullLineRange = NSRange(location: 0, length: nsLine.length)
            if fullLineRange.length == 0 {
                outputLines.append(line)
                continue
            }

            var protectedRanges: [NSRange] = []
            for regex in [inlineCodeRegex, mdLinkOrImageRegex, urlSchemeRegex] {
                for match in regex.matches(in: line, range: fullLineRange) {
                    protectedRanges.append(match.range)
                }
            }

            let candidates = candidateHashtagRegex.matches(in: line, range: fullLineRange)
            if candidates.isEmpty {
                outputLines.append(line)
                continue
            }

            var acceptedFullRanges: [Range<String.Index>] = []
            for match in candidates where match.numberOfRanges >= 2 {
                let matchRange = match.range(at: 0)
                let tagRange = match.range(at: 1)
                if protectedRanges.contains(where: { NSIntersectionRange($0, matchRange).length > 0 }) {
                    continue
                }
                guard let swiftFullRange = Range(matchRange, in: line),
                      let swiftTagRange = Range(tagRange, in: line) else {
                    continue
                }

                // Validate character before `#`
                if swiftFullRange.lowerBound > line.startIndex {
                    let prevChar = line[line.index(before: swiftFullRange.lowerBound)]
                    if !prevChar.isWhitespace && !allowedLeadingPunctuation.contains(prevChar) {
                        continue
                    }
                }

                // Validate character after `#tag`
                if swiftFullRange.upperBound < line.endIndex {
                    let nextChar = line[swiftFullRange.upperBound]
                    if !nextChar.isWhitespace && !allowedTrailingPunctuation.contains(nextChar) {
                        continue
                    }
                }

                let tagValue = String(line[swiftTagRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tagValue.isEmpty else { continue }
                if seenTags.insert(tagValue).inserted {
                    extractedTags.append(tagValue)
                }
                acceptedFullRanges.append(swiftFullRange)
            }

            if acceptedFullRanges.isEmpty {
                outputLines.append(line)
                continue
            }

            let removedLeadingTag = acceptedFullRanges.first.map {
                line[..<$0.lowerBound].allSatisfy(\.isWhitespace)
            } ?? false

            var cleanedLine = line
            for range in acceptedFullRanges.reversed() {
                cleanedLine.removeSubrange(range)
            }

            let cleanedNSRange = NSRange(cleanedLine.startIndex..<cleanedLine.endIndex, in: cleanedLine)
            cleanedLine = multiHorizontalSpaceRegex.stringByReplacingMatches(
                in: cleanedLine,
                range: cleanedNSRange,
                withTemplate: " "
            )
            cleanedLine = cleanedLine.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
            if removedLeadingTag {
                cleanedLine = cleanedLine.replacingOccurrences(of: #"^[ \t]+"#, with: "", options: .regularExpression)
            }

            // Drop lines that contained only hashtags so no dangling empty lines remain
            if cleanedLine.trimmingCharacters(in: .whitespaces).isEmpty {
                continue
            }
            outputLines.append(cleanedLine)
        }

        let cleanJoined = outputLines
            .joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleanJoined, extractedTags)
    }

    /// Formats the daily quick-capture aggregation note title (`"速记 · YYYY-MM-DD"`).
    public static func dailyNoteTitle(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = Int32(comps.year ?? 1970)
        let month = Int32(comps.month ?? 1)
        let day = Int32(comps.day ?? 1)
        return String(format: "速记 · %04d-%02d-%02d", year, month, day)
    }

    /// Encrypts and saves a quick-capture entry (text, inline `#标签`, images, and/or voice clip) into `vault`.
    @discardableResult
    public static func submitQuickCapture(
        vault: VaultManager,
        text: String,
        extraTags: [String] = [],
        imagePayloads: [(data: Data, mime: String)] = [],
        audioPayload: (data: Data, mime: String, durationMs: Int)? = nil,
        appendToDaily: Bool = false,
        now: Date = Date()
    ) throws -> NoteDetail {
        guard vault.isUnlocked else {
            throw VaultError.locked
        }

        let validImages = imagePayloads.filter { !$0.data.isEmpty }
        let validAudio: (data: Data, mime: String, durationMs: Int)? = {
            guard let audio = audioPayload, !audio.data.isEmpty else { return nil }
            return audio
        }()

        let (cleanText, inlineTags) = extractInlineTags(from: text)
        let mergedInputTags = deduplicateTags(inlineTags + extraTags)
        let trimmedText = cleanText.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedText.isEmpty && mergedInputTags.isEmpty && validImages.isEmpty && validAudio == nil {
            throw VaultError.invalidArgument("内容为空")
        }

        // 1. Encrypt & store attached images and audio into the vault
        var savedImages: [(assetId: String, mime: String)] = []
        savedImages.reserveCapacity(validImages.count)
        for img in validImages {
            let preferredMime = img.mime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "image/png"
                : img.mime
            let stored = try vault.saveAsset(rawBytes: img.data, mime: preferredMime, transcodeIfNeeded: true)
            savedImages.append(stored)
        }

        var savedAudio: (assetId: String, mime: String, durationMs: Int64)?
        if let audio = validAudio {
            let cleanMime = audio.mime.trimmingCharacters(in: .whitespacesAndNewlines)
            let effMime = cleanMime.isEmpty ? "audio/mp4" : cleanMime
            let stored = try vault.saveAsset(rawBytes: audio.data, mime: effMime, transcodeIfNeeded: false)
            savedAudio = (stored.assetId, stored.mime, Int64(max(0, audio.durationMs)))
        }

        let calendar = Calendar.current
        let hhmm = formatTimeHHmm(for: now, calendar: calendar)
        let nowIso = NoteCodec.utcNowIso(from: now)
        let inboxNotebookId = resolveInboxNotebookId(vault: vault)

        // 2. Daily aggregation mode (`"速记 · YYYY-MM-DD"`)
        if appendToDaily {
            let targetTitle = dailyNoteTitle(for: now, calendar: calendar)
            var inlineVoiceClip: VoiceClipData?
            if let audio = savedAudio {
                let clipId = "vc-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10))"
                inlineVoiceClip = VoiceClipData(
                    id: clipId,
                    title: "语音 \(hhmm)",
                    segments: [
                        VoiceSegment(
                            assetId: audio.assetId,
                            mime: audio.mime,
                            durationMs: audio.durationMs,
                            createdAt: nowIso
                        ),
                    ],
                    durationMs: audio.durationMs
                )
            }

            let entryMarkdown = buildDailyEntryMarkdown(
                hhmm: hhmm,
                cleanText: trimmedText,
                imageAssetIds: savedImages.map(\.assetId),
                voiceClipId: inlineVoiceClip?.id
            )

            let activeTextNotes = try vault.listNotes(trashed: false, type: "text")
            if let existingSummary = activeTextNotes.first(where: {
                $0.title == targetTitle && !vault.isNoteLockedEffective($0.id)
            }) {
                var existingNote = try vault.getNote(noteId: existingSummary.id)
                let prevMdRaw = existingNote.content["markdown"]?.stringValue ?? ""
                let prevHtmlRaw = existingNote.content["html"]?.stringValue ?? ""
                let baseMd = (!prevMdRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? prevMdRaw
                    : NoteCodec.htmlToMarkdown(prevHtmlRaw))
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let nextMd = baseMd.isEmpty ? entryMarkdown : "\(baseMd)\n\n\(entryMarkdown)"
                existingNote.content["markdown"] = .string(nextMd)
                existingNote.content["html"] = .string(NoteCodec.markdownToHtml(nextMd))
                if existingNote.content["embeds"] == nil {
                    existingNote.content["embeds"] = .array([])
                }
                if let newClip = inlineVoiceClip {
                    var clips = parseTextVoiceClips(existingNote.content)
                    clips.append(newClip)
                    existingNote.content["voiceClips"] = .array(
                        clips.map { .object(encodeVoiceNoteContent($0, includeClipMeta: true)) }
                    )
                }
                existingNote.tags = deduplicateTags(existingNote.tags + mergedInputTags)
                _ = try vault.saveNote(existingNote)
                return try vault.getNote(noteId: existingNote.id)
            } else {
                var content: [String: JSONValue] = [
                    "html": .string(NoteCodec.markdownToHtml(entryMarkdown)),
                    "markdown": .string(entryMarkdown),
                    "embeds": .array([]),
                ]
                if let newClip = inlineVoiceClip {
                    content["voiceClips"] = .array([
                        .object(encodeVoiceNoteContent(newClip, includeClipMeta: true)),
                    ])
                }
                return try vault.createNote(
                    type: "text",
                    title: targetTitle,
                    notebookId: inboxNotebookId,
                    tags: mergedInputTags,
                    content: content
                )
            }
        }

        // 3. Standalone note mode (`voice` note when pure audio; `text` note otherwise)
        if let audio = savedAudio, trimmedText.isEmpty && savedImages.isEmpty {
            let voiceTitle = "语音速记 \(hhmm)"
            let clipData = VoiceClipData(
                id: "voice",
                title: voiceTitle,
                segments: [
                    VoiceSegment(
                        assetId: audio.assetId,
                        mime: audio.mime,
                        durationMs: audio.durationMs,
                        createdAt: nowIso
                    ),
                ],
                durationMs: audio.durationMs
            )
            let content = encodeVoiceNoteContent(clipData, includeClipMeta: false)
            return try vault.createNote(
                type: "voice",
                title: voiceTitle,
                notebookId: inboxNotebookId,
                tags: mergedInputTags,
                content: content
            )
        }

        let resolvedTitle = deriveStandaloneTitle(
            from: trimmedText,
            hasImages: !savedImages.isEmpty,
            hhmm: hhmm
        )
        var bodyLines: [String] = []
        if !trimmedText.isEmpty {
            bodyLines.append(trimmedText)
        }
        for img in savedImages {
            bodyLines.append("![图片](asset://\(img.assetId))")
        }

        var voiceClips: [VoiceClipData] = []
        if let audio = savedAudio {
            let clipId = "vc-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10))"
            let clip = VoiceClipData(
                id: clipId,
                title: "语音 \(hhmm)",
                segments: [
                    VoiceSegment(
                        assetId: audio.assetId,
                        mime: audio.mime,
                        durationMs: audio.durationMs,
                        createdAt: nowIso
                    ),
                ],
                durationMs: audio.durationMs
            )
            voiceClips.append(clip)
            bodyLines.append("![语音](voice://\(clipId))")
        }

        let finalMarkdown = bodyLines.joined(separator: "\n")
        var content: [String: JSONValue] = [
            "html": .string(NoteCodec.markdownToHtml(finalMarkdown)),
            "markdown": .string(finalMarkdown),
            "embeds": .array([]),
        ]
        if !voiceClips.isEmpty {
            content["voiceClips"] = .array(
                voiceClips.map { .object(encodeVoiceNoteContent($0, includeClipMeta: true)) }
            )
        }

        return try vault.createNote(
            type: "text",
            title: resolvedTitle,
            notebookId: inboxNotebookId,
            tags: mergedInputTags,
            content: content
        )
    }

    // MARK: - Private Helpers

    private static func deduplicateTags(_ rawTags: [String]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for raw in rawTags {
            let clean = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && seen.insert(clean).inserted {
                out.append(clean)
            }
        }
        return out
    }

    private static func formatTimeHHmm(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", Int32(comps.hour ?? 0), Int32(comps.minute ?? 0))
    }

    private static func resolveInboxNotebookId(vault: VaultManager) -> String? {
        guard let cfg = try? vault.getConfig() else { return nil }
        if let inbox = cfg.notebooks.first(where: { $0.id == "nb-inbox" || $0.name == "随手记" }) {
            return inbox.id
        }
        return cfg.notebooks.first?.id
    }

    private static func buildDailyEntryMarkdown(
        hhmm: String,
        cleanText: String,
        imageAssetIds: [String],
        voiceClipId: String?
    ) -> String {
        var blocks: [String] = []
        if cleanText.isEmpty {
            blocks.append("**\(hhmm)**")
        } else {
            let lines = cleanText.components(separatedBy: "\n")
            let firstLine = lines[0].trimmingCharacters(in: .whitespaces)
            let firstRange = NSRange(firstLine.startIndex..<firstLine.endIndex, in: firstLine)
            if markdownBlockStartRegex.firstMatch(in: firstLine, range: firstRange) != nil {
                blocks.append("**\(hhmm)**\n\(cleanText)")
            } else if lines.count == 1 {
                blocks.append("**\(hhmm)** \(firstLine)")
            } else {
                let remainder = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if remainder.isEmpty {
                    blocks.append("**\(hhmm)** \(firstLine)")
                } else {
                    blocks.append("**\(hhmm)** \(firstLine)\n\n\(remainder)")
                }
            }
        }

        for aid in imageAssetIds {
            blocks.append("![图片](asset://\(aid))")
        }
        if let vid = voiceClipId {
            blocks.append("![语音](voice://\(vid))")
        }
        return blocks.joined(separator: "\n")
    }

    private static func deriveStandaloneTitle(from cleanText: String, hasImages: Bool, hhmm: String) -> String {
        for rawLine in cleanText.components(separatedBy: "\n") {
            var candidate = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.isEmpty || candidate.hasPrefix("```") {
                continue
            }
            candidate = candidate.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            candidate = candidate.replacingOccurrences(of: #"^[-*+]\s+\[[ xX]\]\s*"#, with: "", options: .regularExpression)
            candidate = candidate.replacingOccurrences(of: #"^[-*+]\s+"#, with: "", options: .regularExpression)
            candidate = candidate.replacingOccurrences(of: #"^\d+\.\s+"#, with: "", options: .regularExpression)
            candidate = candidate.replacingOccurrences(of: #"^>\s*"#, with: "", options: .regularExpression)
            candidate = candidate
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "==", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                return String(candidate.prefix(40))
            }
        }
        return hasImages ? "图片速记 \(hhmm)" : "速记 \(hhmm)"
    }
}
