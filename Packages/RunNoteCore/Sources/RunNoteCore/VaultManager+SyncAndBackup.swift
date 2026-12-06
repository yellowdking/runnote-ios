import Foundation

extension VaultManager {
    // MARK: - Full-Text & OCR Search

    public func searchNotes(query: String) throws -> [SearchResult] {
        try synchronized {
            _ = try requireUnlocked()
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty {
                return try listNotes(trashed: false).prefix(20).map {
                    SearchResult(summary: $0, snippet: $0.excerpt, matchSource: "content")
                }
            }
            let terms = q.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            var scored: [(score: Int, item: SearchResult)] = []

            for entry in index.values where !entry.trashed {
                let titleL = entry.title.lowercased()
                let tagsL = entry.tags.joined(separator: " ").lowercased()
                let bodyL = entry.searchText.lowercased()
                let ocrL = entry.ocrText.lowercased()
                let haystack = "\(titleL)\n\(tagsL)\n\(bodyL)\n\(ocrL)"
                guard terms.allSatisfy({ haystack.contains($0) }) else { continue }

                var score = 0
                let inTitle = terms.contains { titleL.contains($0) }
                let inTags = terms.contains { tagsL.contains($0) }
                let inBody = terms.contains { bodyL.contains($0) }
                let inOcr = terms.contains { ocrL.contains($0) }
                for t in terms {
                    if titleL.contains(t) { score += 10 }
                    if tagsL.contains(t) { score += 5 }
                    if bodyL.contains(t) { score += 2 }
                    if ocrL.contains(t) { score += 2 }
                }

                let firstTerm = terms[0]
                var snippet = entry.excerpt
                let matchSource: String
                if inOcr && !(inTitle || inTags || inBody) {
                    matchSource = "ocr"
                    let hitTerm = terms.first(where: { ocrL.contains($0) }) ?? firstTerm
                    snippet = extractSnippet(source: entry.ocrText, term: hitTerm, fallback: entry.excerpt)
                } else if inTitle {
                    matchSource = "title"
                } else if inTags {
                    matchSource = "tag"
                } else {
                    matchSource = "content"
                    let hitTerm = terms.first(where: { bodyL.contains($0) }) ?? firstTerm
                    snippet = extractSnippet(source: entry.searchText, term: hitTerm, fallback: entry.excerpt)
                }
                scored.append((score, SearchResult(summary: entry, snippet: snippet, matchSource: matchSource)))
            }

            scored.sort { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.item.summary.updatedAt > b.item.summary.updatedAt
            }
            return scored.prefix(50).map { $0.item }
        }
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
            _ = try requireUnlocked()
            return index[noteId]?.ocrText ?? ""
        }
    }

    @discardableResult
    public func updateNoteOcrText(noteId: String, ocrText: String, append: Bool = true) throws -> NoteSummary {
        try synchronized {
            let key = try requireUnlocked()
            guard var entry = index[noteId] else { throw VaultError.notFound("找不到该笔记") }
            let cleaned = ocrText.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            let merged: String
            if append && !entry.ocrText.isEmpty {
                merged = (!cleaned.isEmpty && !entry.ocrText.contains(cleaned)) ? "\(entry.ocrText) \(cleaned)" : entry.ocrText
            } else {
                merged = cleaned
            }
            let capped = String(merged.prefix(4000))
            if capped != entry.ocrText {
                let f = try noteFile(noteId)
                if FileManager.default.fileExists(atPath: f.path),
                   var cur = try? readEncryptedNote(f, noteId: noteId, key: key) {
                    var sm = NoteCodec.normalizeSyncMeta(cur.syncMeta, note: cur)
                    sm.ocrText = capped
                    cur.syncMeta = sm
                    try? writeEncryptedNote(cur, key: key)
                }
                entry.ocrText = capped
                index[noteId] = entry
                try persistIndex()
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
        let (_, excerpt) = NoteCodec.extractSearchAndExcerpt(note)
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
            let hdir = try noteHistoryDir(noteId)
            let files = (try? FileManager.default.contentsOfDirectory(at: hdir, includingPropertiesForKeys: nil)) ?? []
            let sorted = files.filter { $0.pathExtension == "rnh" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            return sorted.compactMap { file in
                let vid = file.deletingPathExtension().lastPathComponent
                guard let blob = try? Data(contentsOf: file),
                      let jv = try? VaultCrypto.decryptJSONValue(blob: blob, dek: key, expectedKind: VaultCrypto.kindHistory, fileId: "hist:\(noteId):\(vid)"),
                      let rec = try? NoteVersion.fromJSONValue(jv) else { return nil }
                return NoteVersionSummary(versionId: rec.versionId, createdAt: rec.createdAt, label: rec.label, auto: rec.auto, title: rec.title, excerpt: rec.excerpt)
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
            let prevOcr = String((index[noteId]?.ocrText ?? sm.ocrText).prefix(4000))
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
                let prevOcr = String((index[nid]?.ocrText ?? sm.ocrText).prefix(4000))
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
        autoPush: Bool? = nil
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

            sm.peers[peerId] = SyncPeerInfo(
                label: peerLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (prevPeer?.label ?? "已配对设备") : peerLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                platform: peerPlatform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (prevPeer?.platform ?? "") : peerPlatform.trimmingCharacters(in: .whitespacesAndNewlines),
                lastSyncedRev: curRev,
                lastSyncedHash: curHash,
                peerLastHash: effPeerHash,
                lastSyncedAt: NoteCodec.utcNowIso(),
                autoPush: autoPush ?? (prevPeer?.autoPush ?? false)
            )
            let prevOcr = String((index[noteId]?.ocrText ?? sm.ocrText).prefix(4000))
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
        incomingOcrAssetIds: [String] = []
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

            let incNormHash = NoteCodec.computeNoteContentHash(inc)
            let incHash = incomingContentHash.isEmpty ? incNormHash : incomingContentHash
            let incBase = incomingBaseHash.trimmingCharacters(in: .whitespacesAndNewlines)
            let incRev = max(1, max(incomingRev, inc.syncMeta.rev))
            let incOcr = String(incomingOcrText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
            let incOcrAids = Array(Set((incomingOcrAssetIds + inc.syncMeta.ocrAssetIds).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { NoteCodec.isValidAssetId($0) })).sorted()
            let peerKey = senderId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "peer:\(senderLabel.isEmpty ? "unknown" : senderLabel)" : senderId.trimmingCharacters(in: .whitespacesAndNewlines)

            // Case 1: New note
            if !FileManager.default.fileExists(atPath: try noteFile(cleanId).path) {
                var created = try createNoteInternal(inc, prevOcrText: incOcr, persistIdx: false)
                let savedHash = NoteCodec.computeNoteContentHash(created)
                let peerRec = SyncPeerInfo(
                    label: senderLabel.isEmpty ? "已配对设备" : senderLabel,
                    platform: senderPlatform,
                    lastSyncedRev: incRev,
                    lastSyncedHash: savedHash,
                    peerLastHash: incHash,
                    lastSyncedAt: NoteCodec.utcNowIso(),
                    autoPush: false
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
                    let prevOcr = String((index[cleanId]?.ocrText ?? sm.ocrText).prefix(4000))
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
                    syncedRev: max(localSync.rev, incRev)
                )
                return IncomingMergeResult(
                    action: metadataChanged ? "updated" : "unchanged",
                    note: try getNote(noteId: cleanId),
                    summary: summary
                )
            }

            let localCleanSinceSync = !lastSyncedHash.isEmpty && localHash == lastSyncedHash
            let knownCleanBases = Set([localHash, lastSyncedHash, peerLastHash].filter { !$0.isEmpty })
            let incomingExtendsLocal = !incBase.isEmpty && (incBase == localHash || (localCleanSinceSync && knownCleanBases.contains(incBase)))
            let isFastForward = incomingExtendsLocal || localCleanSinceSync || (incBase.isEmpty && lastSyncedHash.isEmpty)

            // Case 3: Clean fast-forward
            if isFastForward {
                _ = try? writeHistorySnapshot(localNote, label: "同步前", auto: true)
                var merged = localNote
                let cleanIncTitle = inc.title.trimmingCharacters(in: .whitespacesAndNewlines)
                merged.title = cleanIncTitle.isEmpty ? localNote.title : cleanIncTitle
                merged.tags = inc.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                merged.content = inc.content
                merged.trashed = inc.trashed
                merged.trashedAt = resolvedIncTrashedAt
                if inc.trashed {
                    merged.pinned = false
                }
                merged.updatedAt = inc.updatedAt.isEmpty ? NoteCodec.utcNowIso() : inc.updatedAt
                let savedHash = NoteCodec.computeNoteContentHash(merged)
                let mergedRev = max(localSync.rev, incRev)
                let prevOcr = String((index[cleanId]?.ocrText ?? localSync.ocrText).prefix(4000))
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
                    syncedRev: mergedRev
                )
                return IncomingMergeResult(action: "updated", note: try getNote(noteId: cleanId), summary: summary)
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
            let existingOcr = String((index[cleanId]?.ocrText ?? localSync.ocrText).prefix(4000))

            if incomingWinsMain {
                let copyNote = try createNoteInternal(
                    Note(
                        id: UUID().uuidString.lowercased(),
                        type: localNote.type,
                        title: "\(localNote.title)（冲突副本）",
                        notebookId: localNote.notebookId,
                        tags: localNote.tags,
                        pinned: false,
                        sortOrder: localNote.sortOrder + 1.0,
                        content: localNote.content,
                        conflictOf: cleanId
                    ),
                    prevOcrText: existingOcr,
                    persistIdx: true
                )
                let conflictSummary = index[copyNote.id]

                var mainNote = localNote
                let cleanIncTitle = inc.title.trimmingCharacters(in: .whitespacesAndNewlines)
                mainNote.title = cleanIncTitle.isEmpty ? localNote.title : cleanIncTitle
                mainNote.tags = inc.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                mainNote.content = inc.content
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
                    syncedRev: nextRev
                )
                return IncomingMergeResult(action: "conflict", note: try getNote(noteId: cleanId), summary: mainSummary, conflictCopy: conflictSummary)
            } else {
                let incTitle = inc.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? localNote.title : inc.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let copyNote = try createNoteInternal(
                    Note(
                        id: UUID().uuidString.lowercased(),
                        type: inc.type,
                        title: "\(incTitle)（冲突副本）",
                        notebookId: localNote.notebookId,
                        tags: inc.tags,
                        pinned: false,
                        sortOrder: localNote.sortOrder + 1.0,
                        content: inc.content,
                        conflictOf: cleanId
                    ),
                    prevOcrText: incOcr,
                    persistIdx: true
                )
                let conflictSummary = index[copyNote.id]
                let mainSummary = try recordNoteSynced(
                    noteId: cleanId,
                    peerId: peerKey,
                    peerLabel: senderLabel,
                    peerPlatform: senderPlatform,
                    syncedHash: incHash,
                    peerLastHash: incHash,
                    syncedRev: incRev
                )
                return IncomingMergeResult(action: "conflict", note: try getNote(noteId: cleanId), summary: mainSummary, conflictCopy: conflictSummary)
            }
        }
    }

    // MARK: - Encrypted `.rnbak` Backup & Sync-Identity-Isolated Restore

    private func collectBackupFileEntriesUnlocked() -> [(name: String, fileURL: URL)] {
        let fm = FileManager.default
        var fileEntries: [(name: String, fileURL: URL)] = []

        for rel in ["vault.json", "config.enc", "index.enc"] {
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

                let allowed = (name == "vault.json" || name == "config.enc" || name == "index.enc")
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
            let swapItems = ["notes", "assets", "history", "vault.json", "config.enc", "index.enc", "sync_state.enc"]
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
                for item in ["notes", "assets", "history", "vault.json", "config.enc", "index.enc"] {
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
}
