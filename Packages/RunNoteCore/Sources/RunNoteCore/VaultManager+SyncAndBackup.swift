import Foundation
import PDFKit

extension VaultManager {
    // MARK: - In-Memory SQLite FTS5 Search & Deep Attachment Indexing

    private static let extractableDocExts: Set<String> = [
        ".docx", ".doc", ".rtf", ".xlsx", ".csv", ".tsv", ".pptx", ".txt", ".md", ".pdf"
    ]

    public func searchNotes(query: String, scope: String = "all") throws -> [SearchResultItem] {
        try synchronized {
            _ = try requireUnlocked()
            let normScope = FtsSearchEngine.normalizeScope(scope)
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty {
                let nonTrashedCount = index.values.reduce(0) { $0 + ($1.trashed ? 0 : 1) }
                if normScope == "image_semantic" && ftsEngine.indexedCount == 0 && nonTrashedCount > 0 {
                    rebuildFtsIndexUnlocked(persistDocCache: true)
                }
                let baseList = try listNotes(trashed: false).filter { entry in
                    switch normScope {
                    case "voice":
                        return entry.type == "voice"
                    case "text":
                        return entry.type != "voice"
                    case "ocr":
                        if isNoteLockedEffectiveUnlocked(entry.id) {
                            return false
                        }
                        if !entry.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return true
                        }
                        if let key = dek,
                           let f = try? noteFile(entry.id),
                           let diskNote = try? readEncryptedNote(f, noteId: entry.id, key: key) {
                            return !diskNote.syncMeta.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }
                        return false
                    case "image_semantic":
                        if isNoteLockedEffectiveUnlocked(entry.id) {
                            return false
                        }
                        if let indexed = ftsEngine.indexedDocument(for: entry.id) {
                            return !indexed.visualText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }
                        return false
                    default:
                        return true
                    }
                }
                return baseList.prefix(20).map { item in
                    if normScope == "image_semantic",
                       let indexed = ftsEngine.indexedDocument(for: item.id),
                       !indexed.visualText.isEmpty {
                        return SearchResultItem(
                            summary: item,
                            snippet: String(indexed.visualText.prefix(72)),
                            matchSource: "image_semantic"
                        )
                    }
                    return SearchResultItem(summary: item, snippet: item.excerpt, matchSource: "content")
                }
            }

            let nonTrashedCount = index.values.reduce(0) { $0 + (($1.trashed || Self.isSpaceId($1.notebookId)) ? 0 : 1) }
            if ftsEngine.indexedCount == 0 && nonTrashedCount > 0 {
                rebuildFtsIndexUnlocked(persistDocCache: true)
            }
            let localSummaries = index.filter { !Self.isSpaceId($0.value.notebookId) }
            return ftsEngine.search(query: q, scope: normScope, summaries: localSummaries, limit: 50)
        }
    }

    internal func rebuildFtsIndexUnlocked(persistDocCache: Bool) {
        guard let key = dek else {
            ftsEngine.close()
            return
        }
        var docs: [FtsIndexedDocument] = []
        docs.reserveCapacity(index.count)
        var cacheDirty = false
        var visualCacheDirty = false

        for (nid, summary) in index where !summary.trashed && !Self.isSpaceId(summary.notebookId) {
            guard let f = try? noteFile(nid),
                  FileManager.default.fileExists(atPath: f.path),
                  let note = try? readEncryptedNote(f, noteId: nid, key: key) else {
                let lockedFallback = isNoteLockedEffectiveUnlocked(summary.id)
                docs.append(
                    FtsIndexedDocument(
                        noteId: summary.id,
                        noteType: summary.type,
                        title: summary.title,
                        tags: summary.tags,
                        bodyText: lockedFallback ? "" : (summary.type == "voice" ? "" : summary.searchText),
                        ocrText: lockedFallback ? "" : summary.ocrText,
                        attachmentText: "",
                        voiceText: lockedFallback ? "" : (summary.type == "voice" ? summary.searchText : ""),
                        visualText: "",
                        excerpt: lockedFallback ? "已加锁" : summary.excerpt,
                        updatedAt: summary.updatedAt,
                        isLocked: lockedFallback
                    )
                )
                continue
            }
            let built = buildFtsDocumentUnlocked(note: note, summary: summary, key: key)
            if built.cacheDirtied { cacheDirty = true }
            if built.visualCacheDirtied { visualCacheDirty = true }
            docs.append(built.doc)
        }

        ftsEngine.replaceAll(docs)
        if cacheDirty && persistDocCache {
            try? persistDocTextCache()
        }
        if visualCacheDirty && persistDocCache {
            try? persistVisualTagsCache()
        }
    }

    internal func syncFtsForNoteUnlocked(_ note: Note, summary: NoteSummary, persistDocCache: Bool) {
        if note.trashed || summary.trashed || Self.isSpaceId(note.notebookId) || Self.isSpaceId(summary.notebookId) {
            ftsEngine.remove(noteId: note.id)
            return
        }
        guard let key = dek else { return }
        let built = buildFtsDocumentUnlocked(note: note, summary: summary, key: key)
        ftsEngine.upsert(built.doc)
        if built.cacheDirtied && persistDocCache {
            try? persistDocTextCache()
        }
        if built.visualCacheDirtied && persistDocCache {
            try? persistVisualTagsCache()
        }
    }

    private func buildFtsDocumentUnlocked(
        note: Note,
        summary: NoteSummary,
        key: Data
    ) -> (doc: FtsIndexedDocument, cacheDirtied: Bool, visualCacheDirtied: Bool) {
        let normType = note.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isNoteLockedEffectiveUnlocked(note.id, note: note) {
            let maskedDoc = FtsIndexedDocument(
                noteId: note.id,
                noteType: normType,
                title: note.title,
                tags: note.tags,
                bodyText: "",
                ocrText: "",
                attachmentText: "",
                voiceText: "",
                visualText: "",
                excerpt: "已加锁",
                updatedAt: summary.updatedAt,
                isLocked: true
            )
            return (maskedDoc, false, false)
        }

        let bodyText = NoteBlockRegistry.shared.extractBodySearchTextExcludingAttachmentsAndVoice(for: note)
        let voiceText = Self.extractVoiceSearchText(for: note)
        let (attachmentText, cacheDirtied) = extractAttachmentSearchTextUnlocked(for: note, key: key)
        let (visualText, visualCacheDirtied) = extractVisualSearchTextUnlocked(for: note, key: key)
        let effOcr = note.syncMeta.ocrText.isEmpty ? summary.ocrText : note.syncMeta.ocrText
        let (_, liveExcerpt) = NoteCodec.extractSearchAndExcerpt(note)

        let doc = FtsIndexedDocument(
            noteId: note.id,
            noteType: normType,
            title: note.title,
            tags: note.tags,
            bodyText: bodyText,
            ocrText: effOcr,
            attachmentText: attachmentText,
            voiceText: voiceText,
            visualText: visualText,
            excerpt: liveExcerpt,
            updatedAt: summary.updatedAt,
            isLocked: false
        )
        return (doc, cacheDirtied, visualCacheDirtied)
    }

    private func extractVisualSearchTextUnlocked(
        for note: Note,
        key: Data
    ) -> (text: String, cacheDirtied: Bool) {
        let candidateAids = NoteParcelCodec.collectNoteAssetIds(note)
        guard !candidateAids.isEmpty else { return ("", false) }

        var parts: [String] = []
        var seenTags = Set<String>()
        var cacheDirty = false

        func appendTags(_ raw: String) {
            for token in raw.split(whereSeparator: { $0.isWhitespace }) {
                let clean = String(token).trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty && seenTags.insert(clean).inserted {
                    parts.append(clean)
                }
            }
        }

        for aid in candidateAids {
            if let cached = visualTagsCache[aid] {
                if !cached.isEmpty {
                    appendTags(cached)
                }
                continue
            }
            if nonImageAssetIds.contains(aid) {
                continue
            }
            guard let (rawBytes, storedMime) = try? getAssetBytesUnlocked(assetId: aid, key: key) else {
                continue
            }
            let lowMime = storedMime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard lowMime.hasPrefix("image/") else {
                nonImageAssetIds.insert(aid)
                continue
            }
            let extracted = SemanticVisionEngine.extractVisualTags(from: rawBytes)
            visualTagsCache[aid] = extracted
            cacheDirty = true
            if !extracted.isEmpty {
                appendTags(extracted)
            }
        }

        guard !parts.isEmpty else { return ("", cacheDirty) }
        return (String(parts.joined(separator: " ").prefix(8_000)), cacheDirty)
    }

    /// Computes semantically related notes using TF-IDF + visual tags + NaturalLanguage embeddings,
    /// strictly excluding self, already-linked notes (outgoing/backlinks/nodeLinks/linkedDiagrams), and locked notes.
    public func relatedNotes(for noteId: String, limit: Int = 4) -> [NoteSummary] {
        synchronized {
            guard dek != nil, limit > 0 else { return [] }
            let cleanId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanId.isEmpty,
                  let targetSummary = index[cleanId],
                  !targetSummary.trashed,
                  !isNoteLockedEffectiveUnlocked(cleanId) else {
                return []
            }

            let nonTrashedCount = index.values.reduce(0) { $0 + ($1.trashed ? 0 : 1) }
            if ftsEngine.indexedCount == 0 && nonTrashedCount > 0 {
                rebuildFtsIndexUnlocked(persistDocCache: true)
            }

            var excluded: Set<String> = [cleanId]
            for (nid, summary) in index {
                if summary.trashed || Self.isSpaceId(summary.notebookId) || isNoteLockedEffectiveUnlocked(nid) {
                    excluded.insert(nid)
                }
            }

            if let rels = try? NoteLinkGraphEngine.relations(for: cleanId, in: self) {
                for item in rels.outgoing where !item.noteId.isEmpty {
                    excluded.insert(item.noteId)
                }
                for item in rels.backlinks where !item.noteId.isEmpty {
                    excluded.insert(item.noteId)
                }
                for list in rels.nodeLinks.values {
                    for ref in list where !ref.noteId.isEmpty {
                        excluded.insert(ref.noteId)
                    }
                }
            }

            if let key = dek,
               let f = try? noteFile(cleanId),
               let targetNote = try? readEncryptedNote(f, noteId: cleanId, key: key) {
                for diag in NoteCodec.extractLinkedDiagrams(content: targetNote.content) where !diag.sourceNoteId.isEmpty {
                    excluded.insert(diag.sourceNoteId)
                }
            }
            if let key = dek {
                for (nid, summary) in index where !summary.trashed && !excluded.contains(nid) {
                    if let f = try? noteFile(nid),
                       let otherNote = try? readEncryptedNote(f, noteId: nid, key: key) {
                        for diag in NoteCodec.extractLinkedDiagrams(content: otherNote.content) where diag.sourceNoteId == cleanId {
                            excluded.insert(nid)
                        }
                    }
                }
            }

            var corpus: [SemanticVisionEngine.SemanticCorpusItem] = []
            corpus.reserveCapacity(index.count)
            for (nid, summary) in index where !summary.trashed && !isNoteLockedEffectiveUnlocked(nid) {
                if let indexed = ftsEngine.indexedDocument(for: nid), !indexed.isLocked {
                    let fullBody = [
                        indexed.bodyText,
                        indexed.ocrText,
                        indexed.attachmentText,
                        indexed.voiceText,
                    ].filter { !$0.isEmpty }.joined(separator: "\n")
                    corpus.append(
                        SemanticVisionEngine.SemanticCorpusItem(
                            noteId: nid,
                            title: summary.title,
                            tags: summary.tags,
                            bodyText: fullBody,
                            visualText: indexed.visualText,
                            updatedAt: summary.updatedAt
                        )
                    )
                } else {
                    corpus.append(
                        SemanticVisionEngine.SemanticCorpusItem(
                            noteId: nid,
                            title: summary.title,
                            tags: summary.tags,
                            bodyText: "\(summary.searchText)\n\(summary.ocrText)",
                            visualText: "",
                            updatedAt: summary.updatedAt
                        )
                    )
                }
            }

            let rankedIds = SemanticVisionEngine.rankRelatedNoteIds(
                targetId: cleanId,
                corpus: corpus,
                excludedIds: excluded,
                limit: limit
            )
            return rankedIds.compactMap { index[$0] }
        }
    }

    internal static func extractVoiceSearchText(for note: Note) -> String {
        var parts: [String] = []
        let ntype = note.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        func appendClipTerms(_ clip: VoiceClipData) {
            if !clip.transcript.isEmpty { parts.append(clip.transcript) }
            for seg in clip.transcriptSegments {
                if !seg.speaker.isEmpty { parts.append(seg.speaker) }
                if !seg.text.isEmpty { parts.append(seg.text) }
            }
            if let tr = clip.translation?.text, !tr.isEmpty { parts.append(tr) }
            if !clip.summaryNote.isEmpty { parts.append(clip.summaryNote) }
            for ann in clip.annotations where !ann.text.isEmpty {
                parts.append(ann.text)
            }
        }

        if ntype == "voice" {
            let vData = parseVoiceNoteContent(note.content)
            appendClipTerms(vData)
        }

        for vc in parseTextVoiceClips(note.content) {
            if !vc.title.isEmpty && vc.title != "语音片段" {
                parts.append(vc.title)
            }
            appendClipTerms(vc)
        }

        if let rawMarkers = note.content["markers"]?.arrayValue ?? note.content["voiceMarkers"]?.arrayValue {
            for m in rawMarkers {
                if let obj = m.objectValue {
                    let lbl = (obj["label"]?.stringValue ?? obj["text"]?.stringValue ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !lbl.isEmpty { parts.append(lbl) }
                }
            }
        }

        guard !parts.isEmpty else { return "" }
        let collapsed = parts
            .joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(24_000))
    }

    private func extractAttachmentSearchTextUnlocked(
        for note: Note,
        key: Data
    ) -> (text: String, cacheDirtied: Bool) {
        struct CandidateDoc {
            var assetId: String
            var fileName: String
            var mime: String
            var explicitDoc: Bool
        }

        var candidatesByAid: [String: CandidateDoc] = [:]
        var orderedAids: [String] = []

        func registerCandidate(assetId: String, fileName: String, mime: String, explicitDoc: Bool) {
            let aid = assetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard NoteCodec.isValidAssetId(aid) else { return }
            if var existing = candidatesByAid[aid] {
                if existing.fileName.isEmpty && !fileName.isEmpty { existing.fileName = fileName }
                if existing.mime.isEmpty && !mime.isEmpty { existing.mime = mime }
                if explicitDoc { existing.explicitDoc = true }
                candidatesByAid[aid] = existing
            } else {
                orderedAids.append(aid)
                candidatesByAid[aid] = CandidateDoc(
                    assetId: aid,
                    fileName: fileName.trimmingCharacters(in: .whitespacesAndNewlines),
                    mime: mime.trimmingCharacters(in: .whitespacesAndNewlines),
                    explicitDoc: explicitDoc
                )
            }
        }

        var videoParts: [String] = []
        for vidAtt in parseTextVideoAttachments(note.content) {
            if !vidAtt.fileName.isEmpty {
                videoParts.append(vidAtt.fileName)
            }
            for m in vidAtt.markers where !m.text.isEmpty {
                videoParts.append(m.text)
            }
            if !vidAtt.transcript.isEmpty {
                videoParts.append(vidAtt.transcript)
            }
            for seg in vidAtt.segments {
                if !seg.speaker.isEmpty { videoParts.append(seg.speaker) }
                if !seg.text.isEmpty { videoParts.append(seg.text) }
            }
        }

        for docAtt in parseTextDocAttachments(note.content) {
            registerCandidate(
                assetId: docAtt.assetId,
                fileName: docAtt.fileName,
                mime: docAtt.mime,
                explicitDoc: true
            )
        }

        for arrKey in ["embeds", "attachments"] {
            if let arr = note.content[arrKey]?.arrayValue {
                for item in arr {
                    guard let obj = item.objectValue else { continue }
                    let aid = obj["assetId"]?.stringValue ?? ""
                    let name = obj["fileName"]?.stringValue ?? obj["name"]?.stringValue ?? ""
                    let mime = obj["mime"]?.stringValue ?? ""
                    let (_, ext) = OfficeCodec.normalizeMimeAndExt(fileName: name, mime: mime)
                    let isDoc = Self.extractableDocExts.contains(ext)
                    registerCandidate(assetId: aid, fileName: name, mime: mime, explicitDoc: isDoc)
                }
            }
        }

        for aid in NoteParcelCodec.collectNoteAssetIds(note) where candidatesByAid[aid] == nil {
            registerCandidate(assetId: aid, fileName: "", mime: "", explicitDoc: false)
        }

        guard !orderedAids.isEmpty || !videoParts.isEmpty else { return ("", false) }

        var parts: [String] = videoParts
        var cacheDirty = false

        for aid in orderedAids {
            guard let cand = candidatesByAid[aid] else { continue }
            if cand.explicitDoc && !cand.fileName.isEmpty {
                parts.append(cand.fileName)
            }

            if let cached = docTextCache[aid] {
                if !cached.isEmpty {
                    parts.append(cached)
                }
                continue
            }

            if nonDocAssetIds.contains(aid) {
                continue
            }

            if !cand.mime.isEmpty && !cand.explicitDoc {
                let lowMime = cand.mime.lowercased()
                if lowMime.hasPrefix("image/") || lowMime.hasPrefix("audio/") || lowMime.hasPrefix("video/") {
                    nonDocAssetIds.insert(aid)
                    continue
                }
            }

            guard let (rawBytes, storedMime) = try? getAssetBytesUnlocked(assetId: aid, key: key) else {
                continue
            }
            let effMime = cand.mime.isEmpty ? storedMime : cand.mime
            let (_, ext) = OfficeCodec.normalizeMimeAndExt(fileName: cand.fileName, mime: effMime)
            guard Self.extractableDocExts.contains(ext) else {
                nonDocAssetIds.insert(aid)
                continue
            }

            let extracted = Self.extractPlaintextFromDocumentBytes(
                rawBytes: rawBytes,
                fileName: cand.fileName.isEmpty ? "attachment\(ext)" : cand.fileName,
                mime: effMime
            )
            docTextCache[aid] = extracted
            cacheDirty = true
            if !extracted.isEmpty {
                parts.append(extracted)
            }
        }

        guard !parts.isEmpty else { return ("", cacheDirty) }
        let joined = parts
            .joined(separator: "\n")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (String(joined.prefix(48_000)), cacheDirty)
    }

    private func getAssetBytesUnlocked(assetId: String, key: Data) throws -> (data: Data, mime: String) {
        let aid = assetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard NoteCodec.isValidAssetId(aid) else { throw VaultError.invalidArgument("无效的资源 ID") }
        let assetFile = assetsDir.appendingPathComponent("\(aid).rna")
        guard FileManager.default.fileExists(atPath: assetFile.path) else {
            throw VaultError.notFound("找不到资源")
        }
        let payload = try VaultCrypto.decryptEnvelope(
            blob: try Data(contentsOf: assetFile),
            dek: key,
            expectedKind: VaultCrypto.kindAsset,
            fileId: aid
        )
        guard payload.count >= 4 else { throw VaultError.corrupt("资源数据已损坏") }
        let metaLen = Int(UInt32(payload[0]) << 24 | UInt32(payload[1]) << 16 | UInt32(payload[2]) << 8 | UInt32(payload[3]))
        guard metaLen > 0 && 4 + metaLen <= payload.count else {
            throw VaultError.corrupt("资源数据已损坏")
        }
        let meta = try JSONDecoder().decode(AssetHeaderMeta.self, from: payload.subdata(in: 4..<(4 + metaLen)))
        let raw = payload.subdata(in: (4 + metaLen)..<payload.count)
        return (raw, meta.mime.isEmpty ? "application/octet-stream" : meta.mime)
    }

    internal static func extractPlaintextFromDocumentBytes(
        rawBytes: Data,
        fileName: String,
        mime: String
    ) -> String {
        guard !rawBytes.isEmpty else { return "" }
        let (normMime, ext) = OfficeCodec.normalizeMimeAndExt(fileName: fileName, mime: mime)
        let maxChars = 32_000

        if ext == ".pdf" || normMime == "application/pdf" {
            guard let pdfDoc = PDFDocument(data: rawBytes), !pdfDoc.isLocked else {
                return ""
            }
            var pageTexts: [String] = []
            var total = 0
            let pageLimit = min(pdfDoc.pageCount, 300)
            for idx in 0..<pageLimit {
                if total >= maxChars { break }
                if let pageStr = pdfDoc.page(at: idx)?.string {
                    let clean = pageStr
                        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        let piece = String(clean.prefix(maxChars - total))
                        pageTexts.append(piece)
                        total += piece.count
                    }
                }
            }
            if pageTexts.isEmpty, let whole = pdfDoc.string {
                let clean = whole
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return String(clean.prefix(maxChars))
            }
            return pageTexts.joined(separator: "\n")
        }

        guard extractableDocExts.contains(ext),
              let parsed = try? OfficeCodec.parseBytes(rawBytes, fileName: fileName, mime: normMime) else {
            return ""
        }

        var chunks: [String] = []
        if !parsed.editableText.isEmpty {
            chunks.append(parsed.editableText)
        }
        if !parsed.extractedText.isEmpty {
            chunks.append(parsed.extractedText)
        }
        for sheet in parsed.sheets {
            if !sheet.name.isEmpty { chunks.append(sheet.name) }
            for row in sheet.rows {
                let nonEmpty = row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !nonEmpty.isEmpty {
                    chunks.append(nonEmpty.joined(separator: " "))
                }
            }
        }
        for slide in parsed.slides {
            if !slide.title.isEmpty { chunks.append(slide.title) }
            if !slide.body.isEmpty { chunks.append(slide.body) }
        }

        let collapsed = chunks
            .joined(separator: "\n")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(maxChars))
    }

    internal func extractSnippet(source: String, term: String, fallback: String) -> String {
        guard !term.isEmpty,
              let r = source.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return fallback
        }
        let sIdx = source.index(r.lowerBound, offsetBy: -20, limitedBy: source.startIndex) ?? source.startIndex
        let eIdx = source.index(r.upperBound, offsetBy: 60, limitedBy: source.endIndex) ?? source.endIndex
        let pfx = sIdx > source.startIndex ? "…" : ""
        let sfx = eIdx < source.endIndex ? "…" : ""
        return "\(pfx)\(source[sIdx..<eIdx])\(sfx)"
    }

    // MARK: - OCR Indexing

    public func getNoteOcrText(noteId: String) throws -> String {
        try synchronized {
            let key = try requireUnlocked()
            if isNoteLockedEffectiveUnlocked(noteId) {
                return ""
            }
            if let metaOcr = index[noteId]?.ocrText, !metaOcr.isEmpty {
                return metaOcr
            }
            if let f = try? noteFile(noteId),
               FileManager.default.fileExists(atPath: f.path),
               let diskNote = try? readEncryptedNote(f, noteId: noteId, key: key) {
                return diskNote.syncMeta.ocrText
            }
            return ""
        }
    }

    @discardableResult
    public func updateNoteOcrText(noteId: String, ocrText: String, append: Bool = true) throws -> NoteSummary {
        try synchronized {
            let key = try requireUnlocked()
            guard var entry = index[noteId] else { throw VaultError.notFound("找不到该笔记") }
            let f = try noteFile(noteId)
            let diskNote: Note? = FileManager.default.fileExists(atPath: f.path)
                ? (try? readEncryptedNote(f, noteId: noteId, key: key))
                : nil
            let existingOcr = (diskNote?.syncMeta.ocrText.isEmpty == false)
                ? diskNote!.syncMeta.ocrText
                : entry.ocrText
            let cleaned = ocrText.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            let merged: String
            if append && !existingOcr.isEmpty {
                merged = (!cleaned.isEmpty && !existingOcr.contains(cleaned)) ? "\(existingOcr) \(cleaned)" : existingOcr
            } else {
                merged = cleaned
            }
            let capped = String(merged.prefix(4000))
            if capped != existingOcr || entry.ocrText != (entry.noteLocked ? "" : capped) {
                var updatedNote: Note?
                if var cur = diskNote {
                    var sm = NoteCodec.normalizeSyncMeta(cur.syncMeta, note: cur)
                    sm.ocrText = capped
                    cur.syncMeta = sm
                    try? writeEncryptedNote(cur, key: key)
                    updatedNote = cur
                }
                entry.ocrText = entry.noteLocked ? "" : capped
                index[noteId] = entry
                try persistIndex()
                if let updatedNote {
                    syncFtsForNoteUnlocked(updatedNote, summary: entry, persistDocCache: false)
                }
            }
            return entry
        }
    }

    public func recordNoteOcrAsset(noteId: String, assetId: String) throws {
        try synchronized {
            let key = try requireUnlocked()
            let aid = assetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard NoteCodec.isValidAssetId(aid), index[noteId] != nil else { return }
            var note = try getNote(noteId: noteId)
            var sm = NoteCodec.normalizeSyncMeta(note.syncMeta, note: note)
            if !sm.ocrAssetIds.contains(aid) {
                sm.ocrAssetIds.append(aid)
                note.syncMeta = sm
                try writeEncryptedNote(note, key: key)
            }
        }
    }

    // MARK: - Version History

    internal func writeHistorySnapshot(_ note: Note, label: String = "", auto: Bool = true) throws -> NoteVersionSummary {
        let key = try requireUnlocked()
        let hdir = try noteHistoryDir(note.id)
        try FileManager.default.createDirectory(at: hdir, withIntermediateDirectories: true)
        let tsMs = Int64(Date().timeIntervalSince1970 * 1000)
        let randHex = VaultCrypto.randomBytes(4).map { String(format: "%02x", $0) }.joined()
        let vid = "\(tsMs)_\(randHex)"
        let (_, rawExcerpt) = NoteCodec.extractSearchAndExcerpt(note)
        let excerpt = (note.noteLock?.enabled == true) ? "已加锁" : rawExcerpt
        let fp = NoteCodec.computeNoteContentHash(note)
        let rec = NoteVersion(
            versionId: vid,
            noteId: note.id,
            createdAt: NoteCodec.utcNowIso(),
            label: String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)),
            auto: auto,
            title: note.title,
            excerpt: excerpt,
            fingerprint: fp,
            note: note
        )
        let blob = try VaultCrypto.encryptJSONValue(rec.toJSONValue(), dek: key, kind: VaultCrypto.kindHistory, fileId: "hist:\(note.id):\(vid)")
        try VaultCrypto.atomicWriteBytes(to: try versionFile(note.id, vid), data: blob)
        lastSnapshotMeta[note.id] = (Date().timeIntervalSince1970, fp)
        pruneNoteHistory(note.id)
        return NoteVersionSummary(versionId: rec.versionId, createdAt: rec.createdAt, label: rec.label, auto: rec.auto, title: rec.title, excerpt: rec.excerpt)
    }

    internal func pruneNoteHistory(_ noteId: String) {
        guard let hdir = try? noteHistoryDir(noteId),
              let files = try? FileManager.default.contentsOfDirectory(at: hdir, includingPropertiesForKeys: nil) else { return }
        let sorted = files.filter { $0.pathExtension == "rnh" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in sorted.dropFirst(historyMaxPerNote) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    internal func maybeAutoSnapshot(_ note: Note) throws {
        let fp = NoteCodec.computeNoteContentHash(note)
        let now = Date().timeIntervalSince1970
        if let last = lastSnapshotMeta[note.id] {
            if fp != last.hash && (now - last.ts) >= historyMinIntervalSec {
                _ = try writeHistorySnapshot(note, label: "", auto: true)
            }
            return
        }
        let key = try requireUnlocked()
        let hdir = try noteHistoryDir(note.id)
        if let files = try? FileManager.default.contentsOfDirectory(at: hdir, includingPropertiesForKeys: nil),
           let latest = files.filter({ $0.pathExtension == "rnh" }).max(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let vid = latest.deletingPathExtension().lastPathComponent
            if let blob = try? Data(contentsOf: latest),
               let jv = try? VaultCrypto.decryptJSONValue(blob: blob, dek: key, expectedKind: VaultCrypto.kindHistory, fileId: "hist:\(note.id):\(vid)"),
               let rec = try? NoteVersion.fromJSONValue(jv),
               rec.fingerprint == fp {
                lastSnapshotMeta[note.id] = (now, fp)
                return
            }
        }
        _ = try writeHistorySnapshot(note, label: "", auto: true)
    }

    public func listNoteHistory(noteId: String) throws -> [NoteVersionSummary] {
        try synchronized {
            let key = try requireUnlocked()
            let lockedNow = isNoteLockedEffectiveUnlocked(noteId)
            let hdir = try noteHistoryDir(noteId)
            let files = (try? FileManager.default.contentsOfDirectory(at: hdir, includingPropertiesForKeys: nil)) ?? []
            let sorted = files.filter { $0.pathExtension == "rnh" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            return sorted.compactMap { file in
                let vid = file.deletingPathExtension().lastPathComponent
                guard let blob = try? Data(contentsOf: file),
                      let jv = try? VaultCrypto.decryptJSONValue(blob: blob, dek: key, expectedKind: VaultCrypto.kindHistory, fileId: "hist:\(noteId):\(vid)"),
                      let rec = try? NoteVersion.fromJSONValue(jv) else { return nil }
                let safeExcerpt = (lockedNow || rec.note.noteLock?.enabled == true) ? "已加锁" : rec.excerpt
                return NoteVersionSummary(versionId: rec.versionId, createdAt: rec.createdAt, label: rec.label, auto: rec.auto, title: rec.title, excerpt: safeExcerpt)
            }
        }
    }

    public func getNoteVersion(noteId: String, versionId: String) throws -> NoteVersion {
        try synchronized {
            let key = try requireUnlocked()
            let vf = try versionFile(noteId, versionId)
            guard FileManager.default.fileExists(atPath: vf.path) else {
                throw VaultError.notFound("找不到该历史版本")
            }
            let blob = try Data(contentsOf: vf)
            let jv = try VaultCrypto.decryptJSONValue(blob: blob, dek: key, expectedKind: VaultCrypto.kindHistory, fileId: "hist:\(noteId):\(versionId)")
            return try NoteVersion.fromJSONValue(jv)
        }
    }

    public func createNoteSnapshot(noteId: String, label: String = "手动版本") throws -> NoteVersionSummary {
        try synchronized {
            let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "手动版本" : label
            return try writeHistorySnapshot(try getNote(noteId: noteId), label: cleanLabel, auto: false)
        }
    }

    public func restoreNoteVersion(noteId: String, versionId: String) throws -> Note {
        try synchronized {
            if isNoteLockedEffectiveUnlocked(noteId) {
                throw VaultError.locked
            }
            let current = try getNote(noteId: noteId)
            let ver = try getNoteVersion(noteId: noteId, versionId: versionId)
            _ = try writeHistorySnapshot(current, label: "恢复前", auto: true)
            var restored = current
            restored.title = ver.note.title.isEmpty ? current.title : ver.note.title
            restored.tags = ver.note.tags
            restored.content = ver.note.content
            _ = try saveNote(restored, skipAutoHistory: true)
            return try getNote(noteId: noteId)
        }
    }

    // MARK: - Sync State & Deterministic 4-Branch 3-Way Merge

    internal func saveSyncState(_ data: Data) throws {
        try synchronized {
            let key = try requireUnlocked()
            let enc = try VaultCrypto.encryptEnvelope(data: data, dek: key, kind: VaultCrypto.kindSyncState, fileId: "sync_state", compress: true)
            try VaultCrypto.atomicWriteBytes(to: syncStateFile, data: enc)
        }
    }

    internal func loadSyncState() throws -> Data? {
        try synchronized {
            let key = try requireUnlocked()
            guard FileManager.default.fileExists(atPath: syncStateFile.path) else { return nil }
            let blob = try Data(contentsOf: syncStateFile)
            return try VaultCrypto.decryptEnvelope(blob: blob, dek: key, expectedKind: VaultCrypto.kindSyncState, fileId: "sync_state")
        }
    }

    @discardableResult
    public func setNoteAutoPush(noteId: String, peerId: String, enabled: Bool) throws -> NoteSummary {
        try synchronized {
            let key = try requireUnlocked()
            let cleanPeer = peerId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanPeer.isEmpty else { throw VaultError.invalidArgument("无效的同步设备 ID") }
            var note = try getNote(noteId: noteId)
            var sm = NoteCodec.normalizeSyncMeta(note.syncMeta, note: note)
            var peerInfo = sm.peers[cleanPeer] ?? SyncPeerInfo(label: "已配对设备")
            peerInfo.autoPush = enabled
            sm.peers[cleanPeer] = peerInfo
            let prevOcr = String((!sm.ocrText.isEmpty ? sm.ocrText : (index[noteId]?.ocrText ?? "")).prefix(4000))
            sm.ocrText = prevOcr
            note.syncMeta = sm
            try writeEncryptedNote(note, key: key)
            let summary = NoteCodec.makeNoteSummary(note: note, prevOcrText: prevOcr)
            index[noteId] = summary
            try persistIndex()
            return summary
        }
    }

    @discardableResult
    internal func updatePeerDeviceLabel(peerId: String, label: String, platform: String = "") throws -> Int {
        try synchronized {
            let key = try requireUnlocked()
            let cleanPeer = peerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cleanLabel = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
            let cleanPlat = platform.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanPeer.isEmpty && !cleanLabel.isEmpty else { return 0 }

            var updatedCount = 0
            for nid in Array(index.keys) {
                guard let f = try? noteFile(nid),
                      FileManager.default.fileExists(atPath: f.path),
                      var note = try? readEncryptedNote(f, noteId: nid, key: key) else { continue }
                var sm = NoteCodec.normalizeSyncMeta(note.syncMeta, note: note)
                guard let matchedKey = sm.peers.keys.first(where: { $0.lowercased() == cleanPeer }),
                      var pinfo = sm.peers[matchedKey] else { continue }
                let platNeedsUpdate = !cleanPlat.isEmpty && pinfo.platform != cleanPlat
                guard pinfo.label != cleanLabel || platNeedsUpdate else { continue }
                pinfo.label = cleanLabel
                if !cleanPlat.isEmpty { pinfo.platform = cleanPlat }
                sm.peers[matchedKey] = pinfo
                let prevOcr = String((!sm.ocrText.isEmpty ? sm.ocrText : (index[nid]?.ocrText ?? "")).prefix(4000))
                sm.ocrText = prevOcr
                note.syncMeta = sm
                try writeEncryptedNote(note, key: key)
                index[nid] = NoteCodec.makeNoteSummary(note: note, prevOcrText: prevOcr)
                updatedCount += 1
            }
            if updatedCount > 0 {
                try persistIndex()
            }
            return updatedCount
        }
    }

    internal func clearAutoPushForPeer(peerId: String) throws {
        try synchronized {
            let key = try requireUnlocked()
            let cleanPeer = peerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleanPeer.isEmpty else { return }
            var changed = false
            for nid in Array(index.keys) {
                guard let summary = index[nid],
                      summary.syncedPeers.contains(where: { $0.deviceId.lowercased() == cleanPeer && $0.autoPush }),
                      let f = try? noteFile(nid),
                      var note = try? readEncryptedNote(f, noteId: nid, key: key) else { continue }
                var sm = NoteCodec.normalizeSyncMeta(note.syncMeta, note: note)
                for pKey in Array(sm.peers.keys) where pKey.lowercased() == cleanPeer {
                    sm.peers[pKey]?.autoPush = false
                }
                let prevOcr = String((summary.ocrText.isEmpty ? sm.ocrText : summary.ocrText).prefix(4000))
                sm.ocrText = prevOcr
                note.syncMeta = sm
                try writeEncryptedNote(note, key: key)
                index[nid] = NoteCodec.makeNoteSummary(note: note, prevOcrText: prevOcr)
                changed = true
            }
            if changed {
                try persistIndex()
            }
        }
    }

    internal func maxPeerLastSyncedEpochByDevice() -> [String: Int64] {
        synchronized {
            var out: [String: Int64] = [:]
            for summary in index.values {
                for peer in summary.syncedPeers {
                    let cleanId = peer.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !cleanId.isEmpty, let ts = NoteCodec.parseIsoEpoch(peer.lastSyncedAt), ts > 0 else { continue }
                    if ts > (out[cleanId] ?? 0) {
                        out[cleanId] = ts
                    }
                }
            }
            return out
        }
    }

    @discardableResult
    internal func recordNoteSynced(
        noteId: String,
        peerId: String,
        peerLabel: String = "",
        peerPlatform: String = "",
        syncedHash: String? = nil,
        peerLastHash: String? = nil,
        syncedRev: Int? = nil,
        localDeviceId: String = "",
        autoPush: Bool? = nil,
        syncedAssetIds: [String]? = nil
    ) throws -> NoteSummary {
        try synchronized {
            let key = try requireUnlocked()
            var note = try getNote(noteId: noteId)
            var sm = NoteCodec.normalizeSyncMeta(note.syncMeta, note: note)
            let localHash = NoteCodec.computeNoteContentHash(note)
            let curHash = (syncedHash?.isEmpty == false) ? syncedHash! : localHash
            let curRev = max(1, syncedRev ?? sm.rev)
            let prevPeer = sm.peers[peerId]
            let effPeerHash = (peerLastHash?.isEmpty == false) ? peerLastHash! : ((prevPeer?.peerLastHash.isEmpty == false) ? prevPeer!.peerLastHash : curHash)
            let mergedSyncedAssets: [String]
            if let explicit = syncedAssetIds {
                let combined = SyncPeerInfo.sanitizeAssetIds((prevPeer?.syncedAssetIds ?? []) + explicit)
                mergedSyncedAssets = combined.count > 500 ? Array(combined.suffix(500)) : combined
            } else {
                mergedSyncedAssets = prevPeer?.syncedAssetIds ?? []
            }

            sm.peers[peerId] = SyncPeerInfo(
                label: peerLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (prevPeer?.label ?? "已配对设备") : peerLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                platform: peerPlatform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (prevPeer?.platform ?? "") : peerPlatform.trimmingCharacters(in: .whitespacesAndNewlines),
                lastSyncedRev: curRev,
                lastSyncedHash: curHash,
                peerLastHash: effPeerHash,
                lastSyncedAt: NoteCodec.utcNowIso(),
                autoPush: autoPush ?? (prevPeer?.autoPush ?? false),
                syncedAssetIds: mergedSyncedAssets
            )
            let prevOcr = String((!sm.ocrText.isEmpty ? sm.ocrText : (index[noteId]?.ocrText ?? "")).prefix(4000))
            sm.contentHash = localHash
            sm.baseHash = curHash
            if !localDeviceId.isEmpty { sm.lastModifiedBy = localDeviceId }
            sm.ocrText = prevOcr
            note.syncMeta = sm

            try writeEncryptedNote(note, key: key)
            let summary = NoteCodec.makeNoteSummary(note: note, prevOcrText: prevOcr)
            index[noteId] = summary
            try persistIndex()
            return summary
        }
    }

    internal func applyIncomingSyncNote(
        incomingNote: Note,
        senderId: String = "",
        senderLabel: String = "已配对设备",
        senderPlatform: String = "",
        incomingRev: Int = 1,
        incomingContentHash: String = "",
        incomingBaseHash: String = "",
        incomingOcrText: String = "",
        incomingOcrAssetIds: [String] = [],
        incomingSyncedAssetIds: [String] = [],
        forceNotebookId: String? = nil,
        forceTrashed: Bool? = nil,
        forceSpaceOwnerId: String? = nil
    ) throws -> IncomingMergeResult {
        try synchronized {
            let key = try requireUnlocked()
            let rawIncType = incomingNote.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let ntype = NoteBlockRegistry.shared.isRegisteredNoteType(rawIncType) ? rawIncType : "text"

            var normContent = incomingNote.content
            if ntype == "text" {
                normContent = NoteCodec.sanitizeTextNoteContent(normContent)
                let htmlVal = normContent["html"]?.stringValue ?? ""
                let mdVal = normContent["markdown"]?.stringValue ?? ""
                if htmlVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !mdVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    normContent["html"] = .string(NoteCodec.markdownToHtml(mdVal))
                } else if htmlVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    normContent["html"] = .string("<p></p>")
                }
                if mdVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !htmlVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    normContent["markdown"] = .string(NoteCodec.htmlToMarkdown(htmlVal))
                }
                if normContent["embeds"] == nil {
                    normContent["embeds"] = .array([])
                }
            }

            let cleanId = (!incomingNote.id.isEmpty && NoteCodec.isValidSafeId(incomingNote.id)) ? incomingNote.id : UUID().uuidString.lowercased()
            var inc = incomingNote
            inc.id = cleanId
            inc.type = ntype
            inc.content = normContent
            if let fNb = forceNotebookId {
                inc.notebookId = fNb
            } else if Self.isSpaceId(inc.notebookId) {
                inc.notebookId = nil
            }
            if let fTrashed = forceTrashed {
                inc.trashed = fTrashed
                if !fTrashed { inc.trashedAt = nil }
            }
            if let fOwner = forceSpaceOwnerId {
                inc.spaceOwnerId = fOwner.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            } else if !Self.isSpaceId(inc.notebookId) {
                inc.spaceOwnerId = ""
                inc.spaceSourceNoteId = ""
            }

            let incNormHash = NoteCodec.computeNoteContentHash(inc)
            let incHash = incomingContentHash.isEmpty ? incNormHash : incomingContentHash
            let incBase = incomingBaseHash.trimmingCharacters(in: .whitespacesAndNewlines)
            let incRev = max(1, max(incomingRev, inc.syncMeta.rev))
            let incOcr = String(incomingOcrText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
            let incOcrAids = Array(Set((incomingOcrAssetIds + inc.syncMeta.ocrAssetIds).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { NoteCodec.isValidAssetId($0) })).sorted()
            let peerKey = senderId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "peer:\(senderLabel.isEmpty ? "unknown" : senderLabel)" : senderId.trimmingCharacters(in: .whitespacesAndNewlines)
            let verifiedSyncedAssets = SyncPeerInfo.sanitizeAssetIds(
                incomingSyncedAssetIds + NoteParcelCodec.collectNoteAssetIds(inc)
            ).filter { hasAsset($0) }

            // Case 1: New note (place newly received note at TOP of list)
            if !FileManager.default.fileExists(atPath: try noteFile(cleanId).path) {
                inc.sortOrder = nextTopSortOrder(pinned: inc.pinned)
                if Self.isSpaceId(inc.notebookId) {
                    inc.pinned = false
                    inc.favorite = false
                }
                var created = try createNoteInternal(inc, prevOcrText: incOcr, persistIdx: false)
                let savedHash = NoteCodec.computeNoteContentHash(created)
                let peerRec = SyncPeerInfo(
                    label: senderLabel.isEmpty ? "已配对设备" : senderLabel,
                    platform: senderPlatform,
                    lastSyncedRev: incRev,
                    lastSyncedHash: savedHash,
                    peerLastHash: incHash,
                    lastSyncedAt: NoteCodec.utcNowIso(),
                    autoPush: false,
                    syncedAssetIds: verifiedSyncedAssets
                )
                created.syncMeta = SyncMeta(
                    rev: incRev,
                    contentHash: savedHash,
                    baseHash: savedHash,
                    lastModifiedBy: peerKey,
                    ocrAssetIds: incOcrAids,
                    peers: [peerKey: peerRec],
                    ocrText: incOcr
                )
                try writeEncryptedNote(created, key: key)
                let summary = NoteCodec.makeNoteSummary(note: created, prevOcrText: incOcr)
                index[cleanId] = summary
                try persistIndex()
                syncFtsForNoteUnlocked(created, summary: summary, persistDocCache: true)
                return IncomingMergeResult(action: "created", note: created, summary: summary)
            }

            let localNote = try getNote(noteId: cleanId)
            let localSync = NoteCodec.normalizeSyncMeta(localNote.syncMeta, note: localNote)
            let localHash = NoteCodec.computeNoteContentHash(localNote)
            let prevPeer = localSync.peers[peerKey]
            let lastSyncedHash = (prevPeer?.lastSyncedHash.isEmpty == false) ? prevPeer!.lastSyncedHash : localSync.baseHash
            let peerLastHash = prevPeer?.peerLastHash ?? ""
            let resolvedIncTrashedAt: String? = inc.trashed
                ? ((inc.trashedAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? inc.trashedAt
                    : (inc.updatedAt.isEmpty ? NoteCodec.utcNowIso() : inc.updatedAt))
                : nil

            // Case 2: Identical content -> idempotent refresh (plus trash state propagation)
            if incHash == localHash || incNormHash == localHash || (!peerLastHash.isEmpty && incHash == peerLastHash && localHash == lastSyncedHash) {
                var updated = localNote
                var metadataChanged = false
                if updated.trashed != inc.trashed || (inc.trashed && updated.trashedAt != resolvedIncTrashedAt) {
                    updated.trashed = inc.trashed
                    updated.trashedAt = resolvedIncTrashedAt
                    if inc.trashed {
                        updated.pinned = false
                    }
                    if !inc.updatedAt.isEmpty {
                        updated.updatedAt = inc.updatedAt
                    }
                    metadataChanged = true
                }
                var sm = localSync
                sm.ocrAssetIds = Array(Set(localSync.ocrAssetIds + incOcrAids)).sorted()
                updated.syncMeta = sm
                try writeEncryptedNote(updated, key: key)
                if metadataChanged {
                    let prevOcr = String((!sm.ocrText.isEmpty ? sm.ocrText : (index[cleanId]?.ocrText ?? "")).prefix(4000))
                    index[cleanId] = NoteCodec.makeNoteSummary(note: updated, prevOcrText: prevOcr)
                    try persistIndex()
                }
                if !incOcr.isEmpty { _ = try updateNoteOcrText(noteId: cleanId, ocrText: incOcr, append: true) }
                let summary = try recordNoteSynced(
                    noteId: cleanId,
                    peerId: peerKey,
                    peerLabel: senderLabel,
                    peerPlatform: senderPlatform,
                    syncedHash: localHash,
                    peerLastHash: incHash,
                    syncedRev: max(localSync.rev, incRev),
                    syncedAssetIds: verifiedSyncedAssets
                )
                let finalNote = try getNote(noteId: cleanId)
                if metadataChanged {
                    syncFtsForNoteUnlocked(finalNote, summary: summary, persistDocCache: true)
                }
                return IncomingMergeResult(
                    action: metadataChanged ? "updated" : "unchanged",
                    note: finalNote,
                    summary: summary
                )
            }

            let localCleanSinceSync = !lastSyncedHash.isEmpty && localHash == lastSyncedHash
            let knownCleanBases = Set([localHash, lastSyncedHash, peerLastHash].filter { !$0.isEmpty })
            let incomingExtendsLocal = !incBase.isEmpty && (incBase == localHash || (localCleanSinceSync && knownCleanBases.contains(incBase)))
            let isSpaceUpdate = Self.isSpaceId(forceNotebookId ?? localNote.notebookId)
            let isFastForward = isSpaceUpdate || incomingExtendsLocal || localCleanSinceSync || (incBase.isEmpty && lastSyncedHash.isEmpty)

            // Case 3: Clean fast-forward (and owner-authoritative shared space updates)
            if isFastForward {
                if !isSpaceUpdate {
                    _ = try? writeHistorySnapshot(localNote, label: "同步前", auto: true)
                }
                var merged = localNote
                if let fNb = forceNotebookId {
                    merged.notebookId = fNb
                    if Self.isSpaceId(fNb) {
                        merged.pinned = false
                        merged.favorite = false
                    }
                }
                if let fOwner = forceSpaceOwnerId, !fOwner.isEmpty {
                    merged.spaceOwnerId = fOwner.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                }
                let cleanIncTitle = inc.title.trimmingCharacters(in: .whitespacesAndNewlines)
                merged.title = cleanIncTitle.isEmpty ? localNote.title : cleanIncTitle
                merged.tags = inc.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                merged.content = inc.content
                merged.noteLock = inc.noteLock
                if let nextLock = merged.noteLock, nextLock.enabled {
                    if localNote.noteLock?.enabled != true || localNote.noteLock?.verifier != nextLock.verifier {
                        unlockedNoteIds.remove(cleanId)
                    }
                } else {
                    unlockedNoteIds.remove(cleanId)
                }
                merged.trashed = inc.trashed
                merged.trashedAt = resolvedIncTrashedAt
                if inc.trashed {
                    merged.pinned = false
                }
                merged.updatedAt = inc.updatedAt.isEmpty ? NoteCodec.utcNowIso() : inc.updatedAt
                let savedHash = NoteCodec.computeNoteContentHash(merged)
                let mergedRev = max(localSync.rev, incRev)
                let prevOcr = String((!localSync.ocrText.isEmpty ? localSync.ocrText : (index[cleanId]?.ocrText ?? "")).prefix(4000))
                let mergedOcr = incOcr.isEmpty ? prevOcr : incOcr
                var nextSm = localSync
                nextSm.rev = mergedRev
                nextSm.contentHash = savedHash
                nextSm.baseHash = savedHash
                nextSm.lastModifiedBy = peerKey
                nextSm.ocrAssetIds = Array(Set(localSync.ocrAssetIds + incOcrAids)).sorted()
                nextSm.ocrText = mergedOcr
                merged.syncMeta = nextSm

                try writeEncryptedNote(merged, key: key)
                index[cleanId] = NoteCodec.makeNoteSummary(note: merged, prevOcrText: mergedOcr)
                try persistIndex()
                let summary = try recordNoteSynced(
                    noteId: cleanId,
                    peerId: peerKey,
                    peerLabel: senderLabel,
                    peerPlatform: senderPlatform,
                    syncedHash: savedHash,
                    peerLastHash: incHash,
                    syncedRev: mergedRev,
                    syncedAssetIds: verifiedSyncedAssets
                )
                let finalNote = try getNote(noteId: cleanId)
                syncFtsForNoteUnlocked(finalNote, summary: summary, persistDocCache: true)
                return IncomingMergeResult(action: "updated", note: finalNote, summary: summary)
            }

            // Case 4: Concurrent conflict -> preserve both versions!
            _ = try? writeHistorySnapshot(localNote, label: "冲突前", auto: true)
            let incomingWinsMain: Bool = {
                if let incTs = NoteCodec.parseIsoTimeInterval(inc.updatedAt),
                   let locTs = NoteCodec.parseIsoTimeInterval(localNote.updatedAt) {
                    return incTs >= locTs
                }
                return inc.updatedAt >= localNote.updatedAt
            }()
            let existingOcr = String((!localSync.ocrText.isEmpty ? localSync.ocrText : (index[cleanId]?.ocrText ?? "")).prefix(4000))

            let conflictTargetNotebook: String? = Self.isSpaceId(localNote.notebookId) ? nil : localNote.notebookId
            let hasDuplicateConflictCopy: (String) -> NoteSummary? = { targetHash in
                for (cid, csum) in self.index where !csum.trashed && cid != cleanId {
                    if let cf = try? self.noteFile(cid),
                       let cn = try? self.readEncryptedNote(cf, noteId: cid, key: key),
                       cn.conflictOf == cleanId,
                       NoteCodec.computeNoteContentHash(cn) == targetHash {
                        return csum
                    }
                }
                return nil
            }

            if incomingWinsMain {
                let conflictSummary: NoteSummary?
                if let existingDup = hasDuplicateConflictCopy(localHash) {
                    conflictSummary = existingDup
                } else {
                    let copyNote = try createNoteInternal(
                        Note(
                            id: UUID().uuidString.lowercased(),
                            type: localNote.type,
                            title: "\(localNote.title)（冲突副本）",
                            notebookId: conflictTargetNotebook,
                            tags: localNote.tags,
                            pinned: false,
                            sortOrder: localNote.sortOrder + 1.0,
                            content: localNote.content,
                            conflictOf: cleanId,
                            noteLock: localNote.noteLock
                        ),
                        prevOcrText: existingOcr,
                        persistIdx: true
                    )
                    conflictSummary = index[copyNote.id]
                }

                var mainNote = localNote
                let cleanIncTitle = inc.title.trimmingCharacters(in: .whitespacesAndNewlines)
                mainNote.title = cleanIncTitle.isEmpty ? localNote.title : cleanIncTitle
                mainNote.tags = inc.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                mainNote.content = inc.content
                mainNote.noteLock = inc.noteLock
                if let nextLock = mainNote.noteLock, nextLock.enabled {
                    if localNote.noteLock?.enabled != true || localNote.noteLock?.verifier != nextLock.verifier {
                        unlockedNoteIds.remove(cleanId)
                    }
                } else {
                    unlockedNoteIds.remove(cleanId)
                }
                mainNote.trashed = inc.trashed
                mainNote.trashedAt = resolvedIncTrashedAt
                if inc.trashed {
                    mainNote.pinned = false
                }
                mainNote.updatedAt = inc.updatedAt.isEmpty ? NoteCodec.utcNowIso() : inc.updatedAt
                let savedHash = NoteCodec.computeNoteContentHash(mainNote)
                let nextRev = max(localSync.rev, incRev) + 1
                let mergedOcr = incOcr.isEmpty ? existingOcr : incOcr
                var nextSm = localSync
                nextSm.rev = nextRev
                nextSm.contentHash = savedHash
                nextSm.baseHash = savedHash
                nextSm.lastModifiedBy = peerKey
                nextSm.ocrAssetIds = Array(Set(localSync.ocrAssetIds + incOcrAids)).sorted()
                nextSm.ocrText = mergedOcr
                mainNote.syncMeta = nextSm

                try writeEncryptedNote(mainNote, key: key)
                index[cleanId] = NoteCodec.makeNoteSummary(note: mainNote, prevOcrText: mergedOcr)
                try persistIndex()
                let mainSummary = try recordNoteSynced(
                    noteId: cleanId,
                    peerId: peerKey,
                    peerLabel: senderLabel,
                    peerPlatform: senderPlatform,
                    syncedHash: savedHash,
                    peerLastHash: incHash,
                    syncedRev: nextRev,
                    syncedAssetIds: verifiedSyncedAssets
                )
                let finalMain = try getNote(noteId: cleanId)
                syncFtsForNoteUnlocked(finalMain, summary: mainSummary, persistDocCache: true)
                return IncomingMergeResult(action: "conflict", note: finalMain, summary: mainSummary, conflictCopy: conflictSummary)
            } else {
                let incTitle = inc.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? localNote.title : inc.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let conflictSummary: NoteSummary?
                if let existingDup = hasDuplicateConflictCopy(incNormHash) {
                    conflictSummary = existingDup
                } else {
                    let copyNote = try createNoteInternal(
                        Note(
                            id: UUID().uuidString.lowercased(),
                            type: inc.type,
                            title: "\(incTitle)（冲突副本）",
                            notebookId: conflictTargetNotebook,
                            tags: inc.tags,
                            pinned: false,
                            sortOrder: localNote.sortOrder + 1.0,
                            content: inc.content,
                            conflictOf: cleanId,
                            noteLock: inc.noteLock
                        ),
                        prevOcrText: incOcr,
                        persistIdx: true
                    )
                    conflictSummary = index[copyNote.id]
                }
                let mainSummary = try recordNoteSynced(
                    noteId: cleanId,
                    peerId: peerKey,
                    peerLabel: senderLabel,
                    peerPlatform: senderPlatform,
                    syncedHash: localHash,
                    peerLastHash: incHash,
                    syncedRev: max(localSync.rev, incRev),
                    syncedAssetIds: verifiedSyncedAssets
                )
                let finalMain = try getNote(noteId: cleanId)
                syncFtsForNoteUnlocked(finalMain, summary: mainSummary, persistDocCache: true)
                return IncomingMergeResult(action: "conflict", note: finalMain, summary: mainSummary, conflictCopy: conflictSummary)
            }
        }
    }

    // MARK: - Encrypted `.rnbak` Backup & Sync-Identity-Isolated Restore

    private func collectBackupFileEntriesUnlocked() -> [(name: String, fileURL: URL)] {
        let fm = FileManager.default
        var fileEntries: [(name: String, fileURL: URL)] = []

        for rel in ["vault.json", "config.enc", "index.enc", "doc_text_cache.enc", "visual_tags_cache.enc"] {
            let p = dataDir.appendingPathComponent(rel)
            if fm.fileExists(atPath: p.path) {
                fileEntries.append((rel, p))
            }
        }
        for (folder, ext, dirURL) in [("notes", "rn", notesDir), ("assets", "rna", assetsDir)] {
            let items = ((try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == ext }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for f in items {
                fileEntries.append(("\(folder)/\(f.lastPathComponent)", f))
            }
        }
        let hDirs = ((try? fm.contentsOfDirectory(at: historyDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { NoteCodec.isValidSafeId($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for hd in hDirs {
            let rnhs = ((try? fm.contentsOfDirectory(at: hd, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "rnh" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for f in rnhs {
                fileEntries.append(("history/\(hd.lastPathComponent)/\(f.lastPathComponent)", f))
            }
        }
        return fileEntries
    }

    public func exportBackupData() throws -> Data {
        try synchronized {
            guard exists else { throw VaultError.notFound("尚未初始化保险库") }
            let fileEntries = collectBackupFileEntriesUnlocked()
            guard fileEntries.count <= MinimalZipArchive.maxStandardZipEntries else {
                throw VaultError.ioError("备份文件数量超出上限")
            }
            var entries: [(name: String, data: Data)] = []
            entries.reserveCapacity(fileEntries.count)
            for item in fileEntries {
                if let d = try? Data(contentsOf: item.fileURL) {
                    entries.append((item.name, d))
                }
            }
            return try MinimalZipArchive.createStoredZip(entries: entries)
        }
    }

    @discardableResult
    public func exportBackup(to destURL: URL) throws -> Int {
        try synchronized {
            guard exists else { throw VaultError.notFound("尚未初始化保险库") }
            let fileEntries = collectBackupFileEntriesUnlocked()
            return try MinimalZipArchive.writeStoredZip(fileEntries: fileEntries, to: destURL, excludeBackup: false)
        }
    }

    public func restoreBackup(from srcURL: URL) throws -> RestoreResult {
        let started = srcURL.startAccessingSecurityScopedResource()
        defer { if started { srcURL.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: srcURL.path) else {
            throw VaultError.notFound("找不到备份文件")
        }
        let data = try Data(contentsOf: srcURL)
        return try restoreBackupData(data)
    }

    /// Validates `.rnbak` archive and stages restore into a sibling staging directory before atomic swap
    /// while intentionally skipping any foreign `sync_state.enc` inside the archive (preventing cross-device
    /// sync identity cloning / split-brain). If this device already had a local sync identity unlocked prior
    /// to restore, re-wraps it under the restored vault's DEK on unlock.
    public func restoreBackupData(_ archiveData: Data) throws -> RestoreResult {
        try synchronized {
            try ensureDirs()
            let fm = FileManager.default
            let tok = VaultCrypto.randomBytes(6).map { String(format: "%02x", $0) }.joined()
            let stageDir = dataDir.appendingPathComponent(".restore_stage_\(tok)", isDirectory: true)
            let rollbackDir = dataDir.appendingPathComponent(".restore_prev_\(tok)", isDirectory: true)
            defer {
                try? fm.removeItem(at: stageDir)
                try? fm.removeItem(at: rollbackDir)
            }

            for sub in ["notes", "assets", "history"] {
                try fm.createDirectory(at: stageDir.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true)
            }

            var manifestBytes: Data?
            try MinimalZipArchive.extractToHandler(from: archiveData) { name, bytes in
                if name.contains("\\") || name.contains(":") || name.hasPrefix("/") {
                    throw VaultError.corrupt("备份包包含非法路径")
                }
                let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                if parts.contains("..") || parts.contains("") {
                    throw VaultError.corrupt("备份包包含非法路径")
                }

                // Strictly skip foreign `sync_state.enc` from the backup archive!
                if name == "sync_state.enc" {
                    return
                }

                let allowed = (name == "vault.json" || name == "config.enc" || name == "index.enc" || name == "doc_text_cache.enc" || name == "visual_tags_cache.enc")
                    || (parts.count == 2 && parts[0] == "notes" && parts[1].hasSuffix(".rn") && NoteCodec.isValidSafeId(String(parts[1].dropLast(3))))
                    || (parts.count == 2 && parts[0] == "assets" && parts[1].hasSuffix(".rna") && NoteCodec.isValidAssetId(String(parts[1].dropLast(4))))
                    || (parts.count == 3 && parts[0] == "history" && NoteCodec.isValidSafeId(parts[1]) && parts[2].hasSuffix(".rnh") && NoteCodec.isValidSafeId(String(parts[2].dropLast(4))))

                guard allowed else { return }
                if name == "vault.json" { manifestBytes = bytes }
                let stagedTarget = stageDir.appendingPathComponent(name)
                try VaultCrypto.atomicWriteBytes(to: stagedTarget, data: bytes)
            }

            guard let mfBytes = manifestBytes,
                  let mf = try? JSONDecoder().decode(VaultManifest.self, from: mfBytes),
                  !mf.vaultId.isEmpty,
                  !mf.wrappedDek.ciphertext.isEmpty else {
                throw VaultError.corrupt("无效的备份包")
            }

            let preservedLocalSync: Data? = (dek != nil) ? (try? loadSyncState()) : nil

            // Atomic two-phase directory & root-file swap with rollback if any move fails
            try fm.createDirectory(at: rollbackDir, withIntermediateDirectories: true)
            let swapItems = ["notes", "assets", "history", "vault.json", "config.enc", "index.enc", "doc_text_cache.enc", "visual_tags_cache.enc", "sync_state.enc"]
            var movedToRollback: [String] = []
            var movedFromStage: [String] = []

            do {
                for item in swapItems {
                    let liveURL = dataDir.appendingPathComponent(item)
                    if fm.fileExists(atPath: liveURL.path) {
                        try fm.moveItem(at: liveURL, to: rollbackDir.appendingPathComponent(item))
                        movedToRollback.append(item)
                    }
                }
                for item in ["notes", "assets", "history", "vault.json", "config.enc", "index.enc", "doc_text_cache.enc", "visual_tags_cache.enc"] {
                    let stagedURL = stageDir.appendingPathComponent(item)
                    if fm.fileExists(atPath: stagedURL.path) {
                        try fm.moveItem(at: stagedURL, to: dataDir.appendingPathComponent(item))
                        movedFromStage.append(item)
                    }
                }
                try ensureDirs()
            } catch {
                for item in movedFromStage {
                    try? fm.removeItem(at: dataDir.appendingPathComponent(item))
                }
                for item in movedToRollback {
                    let rbURL = rollbackDir.appendingPathComponent(item)
                    let liveURL = dataDir.appendingPathComponent(item)
                    try? fm.removeItem(at: liveURL)
                    try? fm.moveItem(at: rbURL, to: liveURL)
                }
                throw VaultError.ioError("恢复备份失败")
            }

            forceClearMemory()
            pendingMigratedSyncState = preservedLocalSync

            let st = status()
            if st.authMode == "local" {
                _ = try unlock(password: "")
                return RestoreResult(status: status(), needsUnlock: false)
            }
            return RestoreResult(status: st, needsUnlock: true)
        }
    }

    // MARK: - Rolling Local Encrypted Vault Snapshots (`snap_YYYYMMDD_HHMMSS_<4hex>.rnbak`)

    public static let maxLocalSnapshots: Int = 5
    public static let autoLocalSnapshotIntervalSec: TimeInterval = 24 * 3600

    private static let localSnapshotFileRegex = try! NSRegularExpression(
        pattern: "^snap_([0-9]{8}_[0-9]{6})_[0-9a-f]{4,16}\\.rnbak$",
        options: [.caseInsensitive]
    )

    private func resolveValidatedSnapshotURL(_ rawId: String) throws -> URL {
        let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(".."),
              !trimmed.contains(":"),
              !trimmed.contains("\0") else {
            throw VaultError.invalidArgument("无效的快照名称")
        }
        let candidateName = trimmed.lowercased().hasSuffix(".rnbak") ? trimmed : "\(trimmed).rnbak"
        let nsRange = NSRange(candidateName.startIndex..<candidateName.endIndex, in: candidateName)
        guard Self.localSnapshotFileRegex.firstMatch(in: candidateName, options: [], range: nsRange) != nil else {
            throw VaultError.invalidArgument("无效的快照名称")
        }
        let targetURL = backupsDir.appendingPathComponent(candidateName, isDirectory: false)
        let resolvedParent = targetURL.deletingLastPathComponent().standardizedFileURL.path
        let expectedParent = backupsDir.standardizedFileURL.path
        guard resolvedParent == expectedParent else {
            throw VaultError.invalidArgument("无效的快照路径")
        }
        return targetURL
    }

    private static func parseSnapshotTimestampIso(fileName: String, fallbackDate: Date?) -> String {
        let nsRange = NSRange(fileName.startIndex..<fileName.endIndex, in: fileName)
        if let m = localSnapshotFileRegex.firstMatch(in: fileName, options: [], range: nsRange),
           m.numberOfRanges >= 2,
           let r = Range(m.range(at: 1), in: fileName) {
            let stamp = String(fileName[r])
            let df = DateFormatter()
            df.calendar = Calendar(identifier: .gregorian)
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = "yyyyMMdd_HHmmss"
            if let parsedDate = df.date(from: stamp) {
                if let fb = fallbackDate, abs(fb.timeIntervalSince(parsedDate)) < 2.0 {
                    return NoteCodec.utcNowIso(from: fb)
                }
                return NoteCodec.utcNowIso(from: parsedDate)
            }
        }
        if let fb = fallbackDate {
            return NoteCodec.utcNowIso(from: fb)
        }
        return NoteCodec.utcNowIso()
    }

    private func nextSnapshotFileNameUnlocked(now: Date) -> String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyyMMdd_HHmmss"
        let secKey = df.string(from: now)

        let fracMs = Int((now.timeIntervalSince1970.truncatingRemainder(dividingBy: 1.0)) * 1000.0)
        let clampedMs = max(0, min(999, fracMs))
        let randNib = Int(VaultCrypto.randomBytes(1)[0] & 0x0F)
        let baseSub = min(0xFFE0, clampedMs * 16 + randNib)

        var subVal: Int
        if secKey == lastLocalSnapSecKey {
            subVal = min(0xFFFF, max(lastLocalSnapSubSeq + 1, baseSub))
        } else {
            lastLocalSnapSecKey = secKey
            subVal = baseSub
        }

        let fm = FileManager.default
        var candidate = String(format: "snap_%@_%04x.rnbak", secKey, subVal)
        while fm.fileExists(atPath: backupsDir.appendingPathComponent(candidate).path) {
            subVal += 1
            if subVal > 0xFFFF {
                let extraHex = VaultCrypto.randomBytes(3).map { String(format: "%02x", $0) }.joined()
                candidate = "snap_\(secKey)_ffff\(extraHex).rnbak"
                break
            }
            candidate = String(format: "snap_%@_%04x.rnbak", secKey, subVal)
        }
        lastLocalSnapSubSeq = subVal
        return candidate
    }

    internal func listLocalSnapshotsUnlocked() -> [LocalSnapshotInfo] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: backupsDir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey]
        ) else {
            return []
        }

        var items: [LocalSnapshotInfo] = []
        for u in urls {
            let name = u.lastPathComponent
            let nsRange = NSRange(name.startIndex..<name.endIndex, in: name)
            guard Self.localSnapshotFileRegex.firstMatch(in: name, options: [], range: nsRange) != nil else {
                continue
            }
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let mtime = vals?.contentModificationDate ?? vals?.creationDate
            let createdIso = Self.parseSnapshotTimestampIso(fileName: name, fallbackDate: mtime)
            items.append(LocalSnapshotInfo(id: name, createdAt: createdIso, sizeBytes: max(0, size)))
        }

        items.sort { a, b in
            a.id.lowercased() > b.id.lowercased()
        }
        return items
    }

    public func listLocalSnapshots() -> [LocalSnapshotInfo] {
        synchronized {
            listLocalSnapshotsUnlocked()
        }
    }

    @discardableResult
    public func createLocalSnapshot(now: Date = Date()) throws -> LocalSnapshotInfo {
        try synchronized {
            _ = try requireUnlocked()
            return try createLocalSnapshotUnlocked(now: now)
        }
    }

    @discardableResult
    internal func createLocalSnapshotUnlocked(now: Date = Date()) throws -> LocalSnapshotInfo {
        guard exists else { throw VaultError.notFound("尚未初始化保险库") }
        try ensureDirs()
        let fileName = nextSnapshotFileNameUnlocked(now: now)
        let destURL = backupsDir.appendingPathComponent(fileName, isDirectory: false)
        _ = try exportBackup(to: destURL)
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: destURL.path)

        let allSnaps = listLocalSnapshotsUnlocked()
        if allSnaps.count > Self.maxLocalSnapshots {
            for stale in allSnaps.dropFirst(Self.maxLocalSnapshots) {
                let staleURL = backupsDir.appendingPathComponent(stale.id, isDirectory: false)
                try? FileManager.default.removeItem(at: staleURL)
            }
        }

        let vals = try? destURL.resourceValues(forKeys: [.fileSizeKey])
        let sz = Int64(vals?.fileSize ?? 0)
        return LocalSnapshotInfo(
            id: fileName,
            createdAt: Self.parseSnapshotTimestampIso(fileName: fileName, fallbackDate: now),
            sizeBytes: max(0, sz)
        )
    }

    public func restoreLocalSnapshot(id: String) throws -> RestoreBackupResult {
        let snapURL = try synchronized {
            let u = try resolveValidatedSnapshotURL(id)
            guard FileManager.default.fileExists(atPath: u.path) else {
                throw VaultError.notFound("找不到该快照")
            }
            return u
        }
        return try restoreBackup(from: snapURL)
    }

    public func deleteLocalSnapshot(id: String) throws {
        try synchronized {
            _ = try requireUnlocked()
            let snapURL = try resolveValidatedSnapshotURL(id)
            guard FileManager.default.fileExists(atPath: snapURL.path) else {
                throw VaultError.notFound("找不到该快照")
            }
            try FileManager.default.removeItem(at: snapURL)
        }
    }

    internal func maybeCreateAutoLocalSnapshotUnlocked(now: Date = Date()) {
        guard dek != nil, exists, !index.isEmpty else { return }
        let existing = listLocalSnapshotsUnlocked()
        if let latest = existing.first {
            if let latestTs = NoteCodec.parseIsoTimeInterval(latest.createdAt) {
                if (now.timeIntervalSince1970 - latestTs) < Self.autoLocalSnapshotIntervalSec {
                    return
                }
            } else {
                return
            }
        }
        _ = try? createLocalSnapshotUnlocked(now: now)
    }
}
