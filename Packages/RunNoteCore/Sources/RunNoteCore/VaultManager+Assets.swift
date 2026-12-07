import Foundation

extension VaultManager {
    // MARK: - Encrypted Assets (`.rna`)

    public func hasAsset(_ assetId: String) -> Bool {
        let aid = assetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard NoteCodec.isValidAssetId(aid) else { return false }
        return synchronized {
            guard dek != nil else { return false }
            return FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent("\(aid).rna").path)
        }
    }

    public func saveAsset(rawBytes: Data, mime: String = "image/png", transcodeIfNeeded: Bool = true) throws -> (assetId: String, mime: String) {
        guard isUnlocked else { throw VaultError.locked }
        guard !rawBytes.isEmpty else { throw VaultError.invalidArgument("图片数据为空") }

        // Perform CPU-heavy HEIC/48MP transcoding & SHA-256 outside `lockObj` so UI reads never stall
        let cleanMimeHint = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let shouldTranscodeImage = transcodeIfNeeded && cleanMimeHint.hasPrefix("image/")
        let (finalBytes, finalMime): (Data, String)
        if shouldTranscodeImage {
            (finalBytes, finalMime) = try ImageTranscoder.normalizeForVault(rawBytes, preferredMime: mime)
        } else {
            let clean = mime.trimmingCharacters(in: .whitespacesAndNewlines)
            (finalBytes, finalMime) = (rawBytes, clean.isEmpty ? "image/png" : clean)
        }
        let assetId = VaultCrypto.sha256Hex(finalBytes)

        return try synchronized {
            let key = try requireUnlocked()
            let assetFile = assetsDir.appendingPathComponent("\(assetId).rna")
            if !FileManager.default.fileExists(atPath: assetFile.path) {
                let metaBytes = Data(CanonicalJSON.encode(.object(["mime": .string(finalMime)]), sortKeys: true).utf8)
                var lenBE = UInt32(metaBytes.count).bigEndian
                var payload = Data(capacity: 4 + metaBytes.count + finalBytes.count)
                Swift.withUnsafeBytes(of: &lenBE) { payload.append(contentsOf: $0) }
                payload.append(metaBytes)
                payload.append(finalBytes)
                let blob = try VaultCrypto.encryptEnvelope(data: payload, dek: key, kind: VaultCrypto.kindAsset, fileId: assetId, compress: false)
                try VaultCrypto.atomicWriteBytes(to: assetFile, data: blob)
            }
            return (assetId, finalMime)
        }
    }

    public func saveAssetDataURL(_ dataURL: String, defaultMime: String = "image/png") throws -> (assetId: String, mime: String) {
        let trimmed = dataURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw VaultError.invalidArgument("图片数据为空") }
        var detectedMime = defaultMime
        var b64Part = trimmed
        if trimmed.hasPrefix("data:") {
            guard let comma = trimmed.firstIndex(of: ",") else {
                throw VaultError.invalidArgument("图片数据格式无效")
            }
            let header = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<comma])
            b64Part = String(trimmed[trimmed.index(after: comma)...])
            if let semi = header.firstIndex(of: ";") {
                let m = String(header[..<semi]).trimmingCharacters(in: .whitespaces)
                if !m.isEmpty { detectedMime = m }
            }
        }
        let cleanedB64 = b64Part.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        guard let raw = Data(base64Encoded: cleanedB64), !raw.isEmpty else {
            throw VaultError.invalidArgument("图片数据格式无效")
        }
        return try saveAsset(rawBytes: raw, mime: detectedMime, transcodeIfNeeded: true)
    }

    /// Atomically replaces an inline/embedded note image with a new content-addressed SHA-256 asset (`newAssetId`),
    /// preserving the old `.rna` file and writing a pre-replacement history snapshot for lossless rollback.
    @discardableResult
    public func replaceNoteAsset(
        noteId: String,
        oldAssetId: String,
        newRawBytes: Data,
        mime: String,
        markOcrIndexed: Bool = true
    ) throws -> (newAssetId: String, note: Note) {
        guard isUnlocked else { throw VaultError.locked }
        let cleanNoteId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldAid = oldAssetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard NoteCodec.isValidSafeId(cleanNoteId) else {
            throw VaultError.invalidArgument("无效的笔记 ID")
        }
        guard NoteCodec.isValidAssetId(oldAid) else {
            throw VaultError.invalidArgument("无效的资源 ID")
        }

        // Perform heavy HEIC/48MP transcode before acquiring `lockObj`
        let saved = try saveAsset(rawBytes: newRawBytes, mime: mime, transcodeIfNeeded: true)
        let newAid = saved.assetId

        return try synchronized {
            _ = try requireUnlocked()
            var curNote = try getNote(noteId: cleanNoteId)

            if newAid == oldAid {
                if markOcrIndexed {
                    try? recordNoteOcrAsset(noteId: cleanNoteId, assetId: newAid)
                    curNote = (try? getNote(noteId: cleanNoteId)) ?? curNote
                }
                return (newAid, curNote)
            }

            // Snapshot pre-replacement note so History rollback and orphan pruning preserve oldAid.rna
            if !curNote.trashed {
                _ = try? writeHistorySnapshot(curNote, label: "替换前原图", auto: true)
            }

            if let md = curNote.content["markdown"]?.stringValue, !md.isEmpty {
                let updatedMd = md.replacingOccurrences(
                    of: "asset://\(oldAid)",
                    with: "asset://\(newAid)",
                    options: [.caseInsensitive]
                )
                curNote.content["markdown"] = .string(updatedMd)
            }

            if let html = curNote.content["html"]?.stringValue, !html.isEmpty {
                let updatedHtml = html.replacingOccurrences(
                    of: oldAid,
                    with: newAid,
                    options: [.caseInsensitive]
                )
                curNote.content["html"] = .string(updatedHtml)
            } else if curNote.type == "text", let md = curNote.content["markdown"]?.stringValue {
                curNote.content["html"] = .string(NoteCodec.markdownToHtml(md))
            }

            if let embedsArr = curNote.content["embeds"]?.arrayValue {
                var newEmbeds: [JSONValue] = []
                var seenIds = Set<String>()
                for item in embedsArr {
                    guard var obj = item.objectValue else {
                        newEmbeds.append(item)
                        continue
                    }
                    let aid = (obj["assetId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if aid == oldAid {
                        obj["assetId"] = .string(newAid)
                        obj["mime"] = .string(saved.mime)
                        if seenIds.insert(newAid).inserted {
                            newEmbeds.append(.object(obj))
                        }
                    } else if aid.isEmpty || seenIds.insert(aid).inserted {
                        newEmbeds.append(.object(obj))
                    }
                }
                curNote.content["embeds"] = .array(newEmbeds)
            }

            _ = try saveNote(curNote, skipAutoHistory: true)
            if markOcrIndexed {
                try recordNoteOcrAsset(noteId: cleanNoteId, assetId: newAid)
            }
            let reloaded = try getNote(noteId: cleanNoteId)
            return (newAid, reloaded)
        }
    }

    public func getAssetBytes(assetId: String) throws -> (data: Data, mime: String) {
        try synchronized {
            let key = try requireUnlocked()
            let aid = assetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard NoteCodec.isValidAssetId(aid) else { throw VaultError.invalidArgument("无效的资源 ID") }
            let assetFile = assetsDir.appendingPathComponent("\(aid).rna")
            guard FileManager.default.fileExists(atPath: assetFile.path) else {
                throw VaultError.notFound("找不到图片资源")
            }
            let payload = try VaultCrypto.decryptEnvelope(blob: try Data(contentsOf: assetFile), dek: key, expectedKind: VaultCrypto.kindAsset, fileId: aid)
            guard payload.count >= 4 else { throw VaultError.corrupt("资源数据已损坏") }
            let metaLen = Int(UInt32(payload[0]) << 24 | UInt32(payload[1]) << 16 | UInt32(payload[2]) << 8 | UInt32(payload[3]))
            guard metaLen > 0 && 4 + metaLen <= payload.count else {
                throw VaultError.corrupt("资源数据已损坏")
            }
            let meta = try JSONDecoder().decode(AssetHeaderMeta.self, from: payload.subdata(in: 4..<(4 + metaLen)))
            let raw = payload.subdata(in: (4 + metaLen)..<payload.count)
            return (raw, meta.mime.isEmpty ? "image/png" : meta.mime)
        }
    }

    public func getAssetDataURL(assetId: String) throws -> (dataURL: String, mime: String) {
        let (raw, mime) = try getAssetBytes(assetId: assetId)
        return ("data:\(mime);base64,\(raw.base64EncodedString())", mime)
    }

    @discardableResult
    public func indexPdfAttachment(noteId: String, assetId: String, pdfData: Data) throws -> (pageCount: Int, extractedText: String) {
        let meta = PdfAndImageExporter.inspectPdfMetadata(pdfData)
        let clean = meta.extractedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            _ = try updateNoteOcrText(noteId: noteId, ocrText: clean, append: true)
            try recordNoteOcrAsset(noteId: noteId, assetId: assetId)
        }
        return meta
    }

    @discardableResult
    public func pruneOrphanAssets(minAgeSec: TimeInterval = 0, now: Date = Date()) throws -> Int {
        try synchronized {
            let key = try requireUnlocked()
            let fm = FileManager.default
            let files = (try? fm.contentsOfDirectory(
                at: assetsDir,
                includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey]
            )) ?? []
            var assetMap: [String: URL] = [:]
            for f in files where f.pathExtension == "rna" {
                let stem = f.deletingPathExtension().lastPathComponent
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if NoteCodec.isValidAssetId(stem) { assetMap[stem] = f }
            }
            guard !assetMap.isEmpty else { return 0 }

            let known = Set(assetMap.keys)
            var referenced = Set<String>()

            func collect(_ val: JSONValue) {
                switch val {
                case .string(let s):
                    let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if low.count == 64 && NoteCodec.isValidAssetId(low) && known.contains(low) {
                        referenced.insert(low)
                    } else if low.count >= 64 {
                        let nsRange = NSRange(low.startIndex..<low.endIndex, in: low)
                        for m in NoteCodec.assetHexScanRegex.matches(in: low, range: nsRange) {
                            if let r = Range(m.range, in: low) {
                                let cand = String(low[r])
                                if known.contains(cand) { referenced.insert(cand) }
                            }
                        }
                    }
                case .array(let arr):
                    arr.forEach(collect)
                case .object(let dict):
                    dict.values.forEach(collect)
                default:
                    break
                }
            }

            let noteFiles = (try? fm.contentsOfDirectory(at: notesDir, includingPropertiesForKeys: nil)) ?? []
            for nf in noteFiles where nf.pathExtension == "rn" {
                let nid = nf.deletingPathExtension().lastPathComponent
                guard let note = try? readEncryptedNote(nf, noteId: nid, key: key) else { return 0 }
                collect(.object(note.content))
                for regAid in NoteBlockRegistry.shared.extractAssetIds(for: note) where known.contains(regAid) {
                    referenced.insert(regAid)
                }
                for rawAid in note.syncMeta.ocrAssetIds {
                    let aid = rawAid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if known.contains(aid) {
                        referenced.insert(aid)
                    }
                }
            }

            let histDirs = (try? fm.contentsOfDirectory(at: historyDir, includingPropertiesForKeys: nil)) ?? []
            for hd in histDirs where NoteCodec.isValidSafeId(hd.lastPathComponent) {
                let rnhs = (try? fm.contentsOfDirectory(at: hd, includingPropertiesForKeys: nil)) ?? []
                for hf in rnhs where hf.pathExtension == "rnh" {
                    let vid = hf.deletingPathExtension().lastPathComponent
                    guard let blob = try? Data(contentsOf: hf),
                          let jv = try? VaultCrypto.decryptJSONValue(blob: blob, dek: key, expectedKind: VaultCrypto.kindHistory, fileId: "hist:\(hd.lastPathComponent):\(vid)"),
                          let ver = try? NoteVersion.fromJSONValue(jv) else { return 0 }
                    collect(.object(ver.note.content))
                    for rawAid in ver.note.syncMeta.ocrAssetIds {
                        let aid = rawAid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if known.contains(aid) {
                            referenced.insert(aid)
                        }
                    }
                }
            }

            let safeMinAge = max(0.0, minAgeSec)
            var removed = 0
            var cacheChanged = false
            var visualCacheChanged = false
            for (aid, url) in assetMap where !referenced.contains(aid) {
                if safeMinAge > 0 {
                    let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
                    if let mtime = vals?.contentModificationDate ?? vals?.creationDate,
                       now.timeIntervalSince(mtime) < safeMinAge {
                        continue
                    }
                }
                if (try? fm.removeItem(at: url)) != nil {
                    removed += 1
                    nonDocAssetIds.remove(aid)
                    nonImageAssetIds.remove(aid)
                    if docTextCache.removeValue(forKey: aid) != nil {
                        cacheChanged = true
                    }
                    if visualTagsCache.removeValue(forKey: aid) != nil {
                        visualCacheChanged = true
                    }
                }
            }
            if cacheChanged {
                try? persistDocTextCache()
            }
            if visualCacheChanged {
                try? persistVisualTagsCache()
            }
            return removed
        }
    }
}
