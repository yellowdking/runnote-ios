import Foundation
import SQLite3

public struct FtsIndexedDocument: Sendable, Equatable {
    public var noteId: String
    public var noteType: String
    public var title: String
    public var tags: [String]
    public var bodyText: String
    public var ocrText: String
    public var attachmentText: String
    public var voiceText: String
    public var visualText: String
    public var excerpt: String
    public var updatedAt: String
    public var isLocked: Bool

    public init(
        noteId: String,
        noteType: String,
        title: String,
        tags: [String] = [],
        bodyText: String = "",
        ocrText: String = "",
        attachmentText: String = "",
        voiceText: String = "",
        visualText: String = "",
        excerpt: String = "",
        updatedAt: String = "",
        isLocked: Bool = false
    ) {
        self.noteId = noteId
        self.noteType = noteType
        self.title = title
        self.tags = tags
        self.bodyText = bodyText
        self.ocrText = ocrText
        self.attachmentText = attachmentText
        self.voiceText = voiceText
        self.visualText = visualText
        self.excerpt = excerpt
        self.updatedAt = updatedAt
        self.isLocked = isLocked
    }
}

/// Pure in-memory SQLite FTS5 full-text search engine (`sqlite3_open(":memory:", &db)`).
/// Never touches disk; closes SQLite handle and wipes all in-memory structures on `close()`.
public final class FtsSearchEngine: @unchecked Sendable {
    public static let validScopes: Set<String> = ["all", "text", "voice", "attachment", "ocr", "image_semantic"]

    internal struct ParsedQueryTerm {
        var raw: String
        var subWords: [String]
        var ftsTokens: [String]
        var isTagOnly: Bool
    }

    private let lock = NSLock()
    private var db: OpaquePointer?
    private var ftsAvailable: Bool = false
    private var documents: [String: FtsIndexedDocument] = [:]

    public init() {}

    deinit {
        close()
    }

    public var isFts5Active: Bool {
        lock.lock()
        defer { lock.unlock() }
        ensureOpenUnlocked()
        return db != nil && ftsAvailable
    }

    public var indexedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return documents.count
    }

    public func indexedDocument(for noteId: String) -> FtsIndexedDocument? {
        lock.lock()
        defer { lock.unlock() }
        return documents[noteId]
    }

    // MARK: - CJK + ASCII Tokenizer

    public static func isCjkScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x3040...0x30FF).contains(v)
            || (0x3400...0x9FFF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0x20000...0x2FA1F).contains(v)
    }

    private static func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
        if isCjkScalar(scalar) {
            return false
        }
        let v = scalar.value
        if (0x30...0x39).contains(v) || (0x61...0x7A).contains(v) || (0x41...0x5A).contains(v) {
            return true
        }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    /// Lowercases, emits ASCII/Latin alphanumeric tokens AND CJK unigrams + adjacent CJK bigrams
    /// so both single-character and multi-character Chinese/Japanese/Korean + English queries match via FTS5.
    public static func tokenizeForFts(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let normalized = text.precomposedStringWithCanonicalMapping.lowercased()
        var tokens: [String] = []
        var wordBuf = String.UnicodeScalarView()
        var cjkBuf: [UnicodeScalar] = []

        func flushWord() {
            guard !wordBuf.isEmpty else { return }
            tokens.append(String(wordBuf))
            wordBuf.removeAll(keepingCapacity: true)
        }

        func flushCjk() {
            guard !cjkBuf.isEmpty else { return }
            let count = cjkBuf.count
            for i in 0..<count {
                tokens.append(String(cjkBuf[i]))
                if i + 1 < count {
                    var bigram = String.UnicodeScalarView()
                    bigram.append(cjkBuf[i])
                    bigram.append(cjkBuf[i + 1])
                    tokens.append(String(bigram))
                }
            }
            cjkBuf.removeAll(keepingCapacity: true)
        }

        for sc in normalized.unicodeScalars {
            if isCjkScalar(sc) {
                flushWord()
                cjkBuf.append(sc)
            } else if isWordScalar(sc) {
                flushCjk()
                wordBuf.append(sc)
            } else {
                flushWord()
                flushCjk()
            }
        }
        flushWord()
        flushCjk()
        return tokens.joined(separator: " ")
    }

    private static func buildQueryTerm(_ rawInput: String) -> ParsedQueryTerm? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let isTag = trimmed.hasPrefix("#")
        let bodyRaw = isTag ? String(trimmed.drop(while: { $0 == "#" })) : trimmed
        let normalized = bodyRaw.precomposedStringWithCanonicalMapping.lowercased()
        guard !normalized.isEmpty else { return nil }

        var ftsTokens: [String] = []
        var subWords: [String] = []
        var wordBuf = String.UnicodeScalarView()
        var cjkBuf: [UnicodeScalar] = []

        func quoteFts(_ token: String, prefixWildcard: Bool) -> String {
            let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
            return prefixWildcard ? "\"\(escaped)\"*" : "\"\(escaped)\""
        }

        func flushWord() {
            guard !wordBuf.isEmpty else { return }
            let w = String(wordBuf)
            subWords.append(w)
            ftsTokens.append(quoteFts(w, prefixWildcard: true))
            wordBuf.removeAll(keepingCapacity: true)
        }

        func flushCjk() {
            guard !cjkBuf.isEmpty else { return }
            var runView = String.UnicodeScalarView()
            for s in cjkBuf { runView.append(s) }
            subWords.append(String(runView))
            if cjkBuf.count == 1 {
                ftsTokens.append(quoteFts(String(cjkBuf[0]), prefixWildcard: false))
            } else {
                for i in 0..<(cjkBuf.count - 1) {
                    var bg = String.UnicodeScalarView()
                    bg.append(cjkBuf[i])
                    bg.append(cjkBuf[i + 1])
                    ftsTokens.append(quoteFts(String(bg), prefixWildcard: false))
                }
            }
            cjkBuf.removeAll(keepingCapacity: true)
        }

        for sc in normalized.unicodeScalars {
            if isCjkScalar(sc) {
                flushWord()
                cjkBuf.append(sc)
            } else if isWordScalar(sc) {
                flushCjk()
                wordBuf.append(sc)
            } else {
                flushWord()
                flushCjk()
            }
        }
        flushWord()
        flushCjk()

        guard !ftsTokens.isEmpty else { return nil }
        return ParsedQueryTerm(
            raw: normalized,
            subWords: subWords,
            ftsTokens: ftsTokens,
            isTagOnly: isTag
        )
    }

    // MARK: - SQLite `:memory:` Lifecycle & Mutation

    private static func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) -> Int32 {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let clean = value.replacingOccurrences(of: "\0", with: "")
        return clean.withCString { cStr in
            sqlite3_bind_text(stmt, index, cStr, -1, transient)
        }
    }

    private func ensureOpenUnlocked() {
        if db != nil { return }
        var handle: OpaquePointer? = nil
        let rc = sqlite3_open(":memory:", &handle)
        guard rc == SQLITE_OK, let opened = handle else {
            if let h = handle {
                _ = sqlite3_close_v2(h)
            }
            db = nil
            ftsAvailable = false
            return
        }

        let ddl = """
        CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
            note_id UNINDEXED,
            title_tok,
            tags_tok,
            body_tok,
            ocr_tok,
            attach_tok,
            voice_tok,
            visual_tok,
            tokenize='unicode61'
        );
        """
        let ddlRc = ddl.withCString { cSql in
            sqlite3_exec(opened, cSql, nil, nil, nil)
        }
        if ddlRc == SQLITE_OK {
            db = opened
            ftsAvailable = true
        } else {
            _ = sqlite3_close_v2(opened)
            db = nil
            ftsAvailable = false
        }
    }

    private func insertRowUnlocked(_ handle: OpaquePointer, doc: FtsIndexedDocument) {
        let sql = "INSERT INTO notes_fts(note_id, title_tok, tags_tok, body_tok, ocr_tok, attach_tok, voice_tok, visual_tok) VALUES (?, ?, ?, ?, ?, ?, ?, ?);"
        var stmt: OpaquePointer? = nil
        let prepRc = sql.withCString { cSql in
            sqlite3_prepare_v2(handle, cSql, -1, &stmt, nil)
        }
        defer {
            if let s = stmt {
                sqlite3_finalize(s)
            }
        }
        guard prepRc == SQLITE_OK, let s = stmt else { return }

        let tagsJoined = doc.tags.joined(separator: " ")
        _ = Self.bindText(s, 1, doc.noteId)
        _ = Self.bindText(s, 2, Self.tokenizeForFts(doc.title))
        _ = Self.bindText(s, 3, Self.tokenizeForFts(tagsJoined))
        _ = Self.bindText(s, 4, Self.tokenizeForFts(doc.bodyText))
        _ = Self.bindText(s, 5, Self.tokenizeForFts(doc.ocrText))
        _ = Self.bindText(s, 6, Self.tokenizeForFts(doc.attachmentText))
        _ = Self.bindText(s, 7, Self.tokenizeForFts(doc.voiceText))
        _ = Self.bindText(s, 8, Self.tokenizeForFts(doc.isLocked ? "" : doc.visualText))
        _ = sqlite3_step(s)
    }

    private func deleteRowUnlocked(_ handle: OpaquePointer, noteId: String) {
        let sql = "DELETE FROM notes_fts WHERE note_id = ?;"
        var stmt: OpaquePointer? = nil
        let prepRc = sql.withCString { cSql in
            sqlite3_prepare_v2(handle, cSql, -1, &stmt, nil)
        }
        defer {
            if let s = stmt {
                sqlite3_finalize(s)
            }
        }
        guard prepRc == SQLITE_OK, let s = stmt else { return }
        _ = Self.bindText(s, 1, noteId)
        _ = sqlite3_step(s)
    }

    public func replaceAll(_ docs: [FtsIndexedDocument]) {
        lock.lock()
        defer { lock.unlock() }
        documents.removeAll(keepingCapacity: false)
        for doc in docs {
            documents[doc.noteId] = doc
        }
        ensureOpenUnlocked()
        guard let handle = db, ftsAvailable else { return }
        _ = "BEGIN IMMEDIATE; DELETE FROM notes_fts;".withCString { sqlite3_exec(handle, $0, nil, nil, nil) }
        for doc in docs {
            insertRowUnlocked(handle, doc: doc)
        }
        _ = "COMMIT;".withCString { sqlite3_exec(handle, $0, nil, nil, nil) }
    }

    public func upsert(_ doc: FtsIndexedDocument) {
        lock.lock()
        defer { lock.unlock() }
        documents[doc.noteId] = doc
        ensureOpenUnlocked()
        guard let handle = db, ftsAvailable else { return }
        deleteRowUnlocked(handle, noteId: doc.noteId)
        insertRowUnlocked(handle, doc: doc)
    }

    public func remove(noteId: String) {
        lock.lock()
        defer { lock.unlock() }
        documents.removeValue(forKey: noteId)
        guard let handle = db, ftsAvailable else { return }
        deleteRowUnlocked(handle, noteId: noteId)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle = db {
            _ = "DELETE FROM notes_fts;".withCString { sqlite3_exec(handle, $0, nil, nil, nil) }
            _ = sqlite3_close_v2(handle)
            db = nil
        }
        ftsAvailable = false
        documents.removeAll(keepingCapacity: false)
    }

    // MARK: - Scoped FTS5 Query + Ranked Pure-Swift Fallback

    public static func normalizeScope(_ rawScope: String) -> String {
        let low = rawScope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return validScopes.contains(low) ? low : "all"
    }

    public func search(
        query: String,
        scope: String = "all",
        summaries: [String: NoteSummary],
        limit: Int = 50
    ) -> [SearchResultItem] {
        let normScope = Self.normalizeScope(scope)
        let rawPieces = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        let terms = rawPieces.compactMap { Self.buildQueryTerm($0) }
        guard !terms.isEmpty else { return [] }

        lock.lock()
        defer { lock.unlock() }
        ensureOpenUnlocked()

        if let handle = db, ftsAvailable {
            if let ftsHits = executeFtsQueryUnlocked(
                handle: handle,
                terms: terms,
                scope: normScope,
                summaries: summaries,
                limit: limit
            ) {
                return ftsHits
            }
        }
        return executeFallbackSearchUnlocked(
            terms: terms,
            scope: normScope,
            summaries: summaries,
            limit: limit
        )
    }

    private static func buildFtsMatchExpression(terms: [ParsedQueryTerm], scope: String) -> String {
        var clauses: [String] = []
        clauses.reserveCapacity(terms.count)
        for term in terms {
            let inner = term.ftsTokens.joined(separator: " AND ")
            if term.isTagOnly {
                clauses.append("(tags_tok : (\(inner)))")
            } else {
                switch scope {
                case "text":
                    clauses.append("({title_tok tags_tok body_tok} : (\(inner)))")
                case "voice":
                    clauses.append("({title_tok tags_tok voice_tok} : (\(inner)))")
                case "attachment":
                    clauses.append("(attach_tok : (\(inner)))")
                case "ocr":
                    clauses.append("(ocr_tok : (\(inner)))")
                case "image_semantic":
                    clauses.append("(visual_tok : (\(inner)))")
                default:
                    clauses.append("(\(inner))")
                }
            }
        }
        return clauses.joined(separator: " AND ")
    }

    private func executeFtsQueryUnlocked(
        handle: OpaquePointer,
        terms: [ParsedQueryTerm],
        scope: String,
        summaries: [String: NoteSummary],
        limit: Int
    ) -> [SearchResultItem]? {
        let matchExpr = Self.buildFtsMatchExpression(terms: terms, scope: scope)
        guard !matchExpr.isEmpty else { return [] }

        let sql = """
        SELECT note_id, bm25(notes_fts, 10.0, 6.0, 2.0, 2.0, 2.5, 2.5, 2.8) AS rank_score
        FROM notes_fts
        WHERE notes_fts MATCH ?
        ORDER BY rank_score ASC
        LIMIT 200;
        """
        var stmt: OpaquePointer? = nil
        let prepRc = sql.withCString { cSql in
            sqlite3_prepare_v2(handle, cSql, -1, &stmt, nil)
        }
        defer {
            if let s = stmt {
                sqlite3_finalize(s)
            }
        }
        guard prepRc == SQLITE_OK, let s = stmt else { return nil }
        guard Self.bindText(s, 1, matchExpr) == SQLITE_OK else { return nil }

        var candidates: [(noteId: String, bm25Score: Double)] = []
        while true {
            let stepRc = sqlite3_step(s)
            if stepRc == SQLITE_ROW {
                guard let idPtr = sqlite3_column_text(s, 0) else { continue }
                let nid = String(cString: idPtr)
                let bm25Val = sqlite3_column_double(s, 1)
                candidates.append((nid, bm25Val))
            } else if stepRc == SQLITE_DONE {
                break
            } else {
                return nil
            }
        }

        var results: [(adjustedRank: Double, updatedAt: String, item: SearchResultItem)] = []
        for cand in candidates {
            guard let doc = documents[cand.noteId],
                  let summary = summaries[cand.noteId],
                  !summary.trashed else {
                continue
            }
            guard let evaluated = Self.evaluateDocumentMatch(
                doc: doc,
                summary: summary,
                terms: terms,
                scope: scope
            ) else {
                continue
            }
            // Note: SQLite FTS5 `bm25` is negative (smaller/more negative = higher relevance)
            let adjusted = cand.bm25Score - evaluated.phraseBoost
            results.append((adjusted, summary.updatedAt, evaluated.item))
        }

        results.sort { a, b in
            if abs(a.adjustedRank - b.adjustedRank) > 1e-6 {
                return a.adjustedRank < b.adjustedRank
            }
            return a.updatedAt > b.updatedAt
        }
        return Array(results.prefix(max(1, limit)).map(\.item))
    }

    private func executeFallbackSearchUnlocked(
        terms: [ParsedQueryTerm],
        scope: String,
        summaries: [String: NoteSummary],
        limit: Int
    ) -> [SearchResultItem] {
        var scored: [(score: Double, updatedAt: String, item: SearchResultItem)] = []
        for (nid, doc) in documents {
            guard let summary = summaries[nid], !summary.trashed else { continue }
            guard let evaluated = Self.evaluateDocumentMatch(
                doc: doc,
                summary: summary,
                terms: terms,
                scope: scope
            ) else {
                continue
            }
            scored.append((evaluated.fallbackScore + evaluated.phraseBoost, summary.updatedAt, evaluated.item))
        }
        scored.sort { a, b in
            if abs(a.score - b.score) > 1e-6 {
                return a.score > b.score
            }
            return a.updatedAt > b.updatedAt
        }
        return Array(scored.prefix(max(1, limit)).map(\.item))
    }

    // MARK: - Scope Verification, Match Source & Contextual Snippet

    private static func textContainsTerm(_ text: String, _ term: ParsedQueryTerm) -> Bool {
        guard !text.isEmpty else { return false }
        if text.range(of: term.raw, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            return true
        }
        return !term.subWords.isEmpty && term.subWords.allSatisfy { sub in
            text.range(of: sub, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private static func evaluateDocumentMatch(
        doc: FtsIndexedDocument,
        summary: NoteSummary,
        terms: [ParsedQueryTerm],
        scope: String
    ) -> (item: SearchResultItem, phraseBoost: Double, fallbackScore: Double)? {
        if scope == "text" && doc.noteType == "voice" {
            return nil
        }
        if scope == "image_semantic" && doc.isLocked {
            return nil
        }

        let safeVisualText = doc.isLocked ? "" : doc.visualText
        let tagsJoined = doc.tags.joined(separator: " ")
        let scopedHaystack: String
        switch scope {
        case "text":
            scopedHaystack = "\(doc.title)\n\(tagsJoined)\n\(doc.bodyText)"
        case "voice":
            if doc.noteType == "voice" {
                scopedHaystack = "\(doc.title)\n\(tagsJoined)\n\(doc.voiceText)"
            } else {
                scopedHaystack = doc.voiceText
            }
        case "attachment":
            scopedHaystack = doc.attachmentText
        case "ocr":
            scopedHaystack = doc.ocrText
        case "image_semantic":
            scopedHaystack = safeVisualText
        default:
            scopedHaystack = "\(doc.title)\n\(tagsJoined)\n\(doc.bodyText)\n\(doc.ocrText)\n\(doc.attachmentText)\n\(doc.voiceText)\n\(safeVisualText)"
        }

        for term in terms {
            if term.isTagOnly {
                let matchedTag = doc.tags.contains { tag in
                    textContainsTerm(tag, term)
                }
                if !matchedTag { return nil }
            } else if !textContainsTerm(scopedHaystack, term) {
                return nil
            }
        }

        let nonTagTerms = terms.filter { !$0.isTagOnly }
        let probeTerms = nonTagTerms.isEmpty ? terms : nonTagTerms

        let inTitle = probeTerms.contains { textContainsTerm(doc.title, $0) }
        let inTags = terms.contains { $0.isTagOnly } || probeTerms.contains { textContainsTerm(tagsJoined, $0) }
        let inBody = probeTerms.contains { textContainsTerm(doc.bodyText, $0) }
        let inAttachment = probeTerms.contains { textContainsTerm(doc.attachmentText, $0) }
        let inVoice = probeTerms.contains { textContainsTerm(doc.voiceText, $0) }
        let inOcr = probeTerms.contains { textContainsTerm(doc.ocrText, $0) }
        let inVisual = probeTerms.contains { textContainsTerm(safeVisualText, $0) }

        var fallbackScore = 0.0
        var phraseBoost = 0.0
        for term in terms {
            if term.isTagOnly {
                fallbackScore += 8.0
                phraseBoost += 2.0
                continue
            }
            if textContainsTerm(doc.title, term) {
                fallbackScore += 10.0
                if doc.title.range(of: term.raw, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    phraseBoost += 4.0
                }
            }
            if textContainsTerm(tagsJoined, term) { fallbackScore += 6.0 }
            if textContainsTerm(doc.bodyText, term) {
                fallbackScore += 2.5
                if doc.bodyText.range(of: term.raw, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    phraseBoost += 1.5
                }
            }
            if textContainsTerm(doc.attachmentText, term) {
                fallbackScore += 3.0
                if doc.attachmentText.range(of: term.raw, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    phraseBoost += 1.5
                }
            }
            if textContainsTerm(doc.voiceText, term) {
                fallbackScore += 3.0
                if doc.voiceText.range(of: term.raw, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    phraseBoost += 1.5
                }
            }
            if textContainsTerm(doc.ocrText, term) {
                fallbackScore += 2.5
                if doc.ocrText.range(of: term.raw, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    phraseBoost += 1.0
                }
            }
            if textContainsTerm(safeVisualText, term) {
                fallbackScore += 2.8
                if safeVisualText.range(of: term.raw, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    phraseBoost += 1.2
                }
            }
        }

        let fallbackExcerpt = doc.excerpt.isEmpty ? summary.excerpt : doc.excerpt
        let matchSource: String
        let rawSnippet: String

        switch scope {
        case "attachment":
            matchSource = "attachment"
            rawSnippet = extractContextualSnippet(in: doc.attachmentText, terms: probeTerms, fallback: fallbackExcerpt)
        case "ocr":
            matchSource = "ocr"
            rawSnippet = extractContextualSnippet(in: doc.ocrText, terms: probeTerms, fallback: fallbackExcerpt)
        case "image_semantic":
            matchSource = "image_semantic"
            rawSnippet = extractContextualSnippet(in: safeVisualText, terms: probeTerms, fallback: fallbackExcerpt)
        case "voice":
            matchSource = "voice"
            rawSnippet = extractContextualSnippet(in: doc.voiceText, terms: probeTerms, fallback: fallbackExcerpt)
        case "text":
            if terms.allSatisfy(\.isTagOnly) || (inTags && !inTitle && !inBody) {
                matchSource = "tag"
                rawSnippet = fallbackExcerpt
            } else if inTitle {
                matchSource = "title"
                rawSnippet = inBody
                    ? extractContextualSnippet(in: doc.bodyText, terms: probeTerms, fallback: fallbackExcerpt)
                    : fallbackExcerpt
            } else {
                matchSource = "content"
                rawSnippet = extractContextualSnippet(in: doc.bodyText, terms: probeTerms, fallback: fallbackExcerpt)
            }
        default:
            if terms.allSatisfy(\.isTagOnly) {
                matchSource = "tag"
                rawSnippet = fallbackExcerpt
            } else if inAttachment && !(inTitle || inTags || inBody) {
                matchSource = "attachment"
                rawSnippet = extractContextualSnippet(in: doc.attachmentText, terms: probeTerms, fallback: fallbackExcerpt)
            } else if inVoice && !(inTitle || inTags || inBody) {
                matchSource = "voice"
                rawSnippet = extractContextualSnippet(in: doc.voiceText, terms: probeTerms, fallback: fallbackExcerpt)
            } else if inOcr && !(inTitle || inTags || inBody) {
                matchSource = "ocr"
                rawSnippet = extractContextualSnippet(in: doc.ocrText, terms: probeTerms, fallback: fallbackExcerpt)
            } else if inVisual && !(inTitle || inTags || inBody || inOcr || inAttachment || inVoice) {
                matchSource = "image_semantic"
                rawSnippet = extractContextualSnippet(in: safeVisualText, terms: probeTerms, fallback: fallbackExcerpt)
            } else if inTitle {
                matchSource = "title"
                rawSnippet = inBody
                    ? extractContextualSnippet(in: doc.bodyText, terms: probeTerms, fallback: fallbackExcerpt)
                    : fallbackExcerpt
            } else if inTags && !inBody {
                matchSource = "tag"
                rawSnippet = fallbackExcerpt
            } else {
                matchSource = "content"
                rawSnippet = extractContextualSnippet(in: doc.bodyText, terms: probeTerms, fallback: fallbackExcerpt)
            }
        }

        let snippet = doc.isLocked ? "已加锁" : rawSnippet

        return (
            SearchResultItem(summary: summary, snippet: snippet, matchSource: matchSource),
            phraseBoost,
            fallbackScore
        )
    }

    internal static func extractContextualSnippet(
        in source: String,
        terms: [ParsedQueryTerm],
        fallback: String
    ) -> String {
        let collapsed = source
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return fallback }

        var candidates: [String] = []
        for t in terms {
            if !t.raw.isEmpty { candidates.append(t.raw) }
            candidates.append(contentsOf: t.subWords.filter { !$0.isEmpty })
        }

        for cand in candidates {
            if let r = collapsed.range(of: cand, options: [.caseInsensitive, .diacriticInsensitive]) {
                let sIdx = collapsed.index(r.lowerBound, offsetBy: -22, limitedBy: collapsed.startIndex) ?? collapsed.startIndex
                let eIdx = collapsed.index(r.upperBound, offsetBy: 64, limitedBy: collapsed.endIndex) ?? collapsed.endIndex
                let pfx = sIdx > collapsed.startIndex ? "…" : ""
                let sfx = eIdx < collapsed.endIndex ? "…" : ""
                return "\(pfx)\(collapsed[sIdx..<eIdx])\(sfx)"
            }
        }
        return fallback.isEmpty ? String(collapsed.prefix(80)) : fallback
    }
}
