import CryptoKit
import Foundation
import SyncToolSDK

public struct WebShareBlobUpload: Sendable {
    public let id: String
    public let mode: String
    public let mime: String
    public let name: String
    public let wireSize: Int
    public let tokenHash: String
    public let raw: Data
}

public struct PackedWebShare: Sendable {
    public let manifest: JSONValue
    public let blobs: [WebShareBlobUpload]
}

/// Temporary Web Share service (`runnote.share.v2`: split manifest + dual-track chunked disk blobs),
/// wire-compatible with Desktop (`runnote`), Android (`runnote-android`), and `runnote-share` v2.
public final class WebShareService: @unchecked Sendable {
    public static let aadData = Data("runnote.share.v2".utf8)
    public static let blobAadPrefix = "runnote.share.v2.blob:"
    public static let e2eeThresholdBytes: Int = 15 * 1024 * 1024
    public static let maxBlobBytes: Int = 200 * 1024 * 1024
    public static let maxShareBytes: Int = 300 * 1024 * 1024
    public static let maxManifestBytes: Int = 2 * 1024 * 1024
    public static let chunkBytes: Int = 8 * 1024 * 1024
    public static let maxBlobs: Int = 64

    private static let assetHex64Regex = try! NSRegularExpression(pattern: #"^[a-f0-9]{64}$"#)
    private static let inlineAssetUriRegex = try! NSRegularExpression(
        pattern: #"asset://([a-f0-9]{64})"#,
        options: [.caseInsensitive]
    )
    private static let htmlAssetIdRegex = try! NSRegularExpression(
        pattern: #"data-asset-id=["']([a-f0-9]{64})["']"#,
        options: [.caseInsensitive]
    )
    private static let safeImageMimeRegex = try! NSRegularExpression(
        pattern: #"^image/(?:png|jpeg|jpg|webp|gif)$"#,
        options: [.caseInsensitive]
    )
    private static let mimeExtMap: [String: String] = [
        "image/png": ".png",
        "image/jpeg": ".jpg",
        "image/jpg": ".jpg",
        "image/webp": ".webp",
        "image/gif": ".gif",
        "video/mp4": ".mp4",
        "video/webm": ".webm",
        "video/quicktime": ".mov",
        "audio/mp4": ".m4a",
        "audio/x-m4a": ".m4a",
        "audio/mpeg": ".mp3",
        "audio/wav": ".wav",
        "audio/webm": ".webm",
        "audio/ogg": ".ogg",
        "application/pdf": ".pdf",
    ]

    private static let sealMask: [UInt8] = [
        8, 91, 110, 246, 116, 89, 209, 42, 128, 159, 191, 94, 29, 48, 63, 112,
        101, 212, 46, 143, 92, 208, 85, 26, 44, 57, 130, 220, 220, 122, 245, 190,
    ]
    private static let sealBlob: [UInt8] = [
        115, 121, 27, 212, 78, 123, 185, 94, 244, 239, 204, 100, 50, 31, 77, 5,
        11, 186, 65, 251, 57, 254, 100, 46, 26, 10, 179, 233, 242, 2, 140, 196,
        42, 119, 76, 130, 86, 99, 243, 68, 203, 246, 217, 54, 72, 101, 105, 41,
        52, 227, 92, 184, 111, 180, 23, 42, 70, 107, 241, 171, 138, 78, 128, 138,
        57, 55, 40, 172, 60, 16, 176, 89, 194, 244, 206, 109, 40, 113, 6, 21,
        42, 236, 12, 242,
    ]

    private let vault: VaultManager
    private let keyStore: VaultSyncKeyStore
    private let session: URLSession

    internal init(vault: VaultManager, keyStore: VaultSyncKeyStore, session: URLSession = .shared) {
        self.vault = vault
        self.keyStore = keyStore
        self.session = session
    }

    internal static func unsealShareService() -> (baseUrl: String, token: String) {
        var bytes = [UInt8](repeating: 0, count: sealBlob.count)
        for i in 0..<sealBlob.count {
            bytes[i] = sealBlob[i] ^ sealMask[i % sealMask.count]
        }
        guard let jv = try? JSONValue.parseData(Data(bytes)),
              let obj = jv.objectValue else {
            return ("", "")
        }
        var base = (obj["u"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let tok = obj["t"]?.stringValue ?? ""
        return (base, tok)
    }

    private static func sha256HexAscii(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func buildMindmapTree(_ content: [String: JSONValue]) -> [String: JSONValue]? {
        if let root = content["root"]?.objectValue {
            return root
        }
        guard let nodes = content["nodes"]?.objectValue, !nodes.isEmpty else {
            return nil
        }
        let prefRoot = content["rootId"]?.stringValue ?? "root"
        let rootId = nodes[prefRoot] != nil ? prefRoot : (nodes.keys.sorted().first ?? "root")
        var seen = Set<String>()

        func walk(_ nid: String) -> [String: JSONValue] {
            seen.insert(nid)
            let nodeObj = nodes[nid]?.objectValue
            let rawLbl = nodeObj?["text"]?.stringValue ?? nodeObj?["title"]?.stringValue ?? "节点"
            let label = rawLbl.trimmingCharacters(in: .whitespacesAndNewlines)
            var childPairs: [(id: String, order: Double)] = []
            for (k, v) in nodes {
                guard let obj = v.objectValue else { continue }
                let cid = obj["id"]?.stringValue ?? k
                let pid = obj["parentId"]?.stringValue ?? ""
                if pid == nid && !seen.contains(cid) {
                    let ord = obj["order"]?.doubleValue ?? 0.0
                    childPairs.append((cid, ord))
                }
            }
            childPairs.sort { a, b in a.order != b.order ? a.order < b.order : a.id < b.id }
            return [
                "text": .string(label.isEmpty ? "节点" : label),
                "children": .array(childPairs.map { .object(walk($0.id)) }),
            ]
        }
        return walk(rootId)
    }

    private static func mindmapToMarkdown(_ node: [String: JSONValue]?, depth: Int = 0) -> [String] {
        guard let node else { return [] }
        let label = (node["text"]?.stringValue ?? node["title"]?.stringValue ?? node["label"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var lines: [String] = []
        if !label.isEmpty {
            lines.append("\(String(repeating: "  ", count: depth))- \(label)")
        }
        if let children = node["children"]?.arrayValue {
            for child in children {
                if let childObj = child.objectValue {
                    lines.append(contentsOf: mindmapToMarkdown(childObj, depth: depth + 1))
                }
            }
        }
        return lines
    }

    private static func topologyToMarkdown(_ content: [String: JSONValue]) -> String {
        let nodes = content["nodes"]?.arrayValue ?? []
        let edges = content["edges"]?.arrayValue ?? content["links"]?.arrayValue ?? []
        var idToName: [String: String] = [:]
        var lines: [String] = []
        if !nodes.isEmpty {
            lines.append("## 节点")
            for el in nodes {
                guard let obj = el.objectValue else { continue }
                let nid = obj["id"]?.stringValue ?? ""
                let rawName = obj["label"]?.stringValue ?? obj["name"]?.stringValue ?? ""
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (nid.isEmpty ? "节点" : nid)
                    : rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                let ip = (obj["ip"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                idToName[nid] = name
                lines.append(ip.isEmpty ? "- \(name)" : "- \(name) (`\(ip)`)")
            }
        }
        if !edges.isEmpty {
            lines.append("")
            lines.append("## 连接")
            for el in edges {
                guard let obj = el.objectValue else { continue }
                let sId = obj["source"]?.stringValue ?? obj["from"]?.stringValue ?? ""
                let tId = obj["target"]?.stringValue ?? obj["to"]?.stringValue ?? ""
                let lbl = (obj["label"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let s = idToName[sId] ?? sId
                let t = idToName[tId] ?? tId
                lines.append(lbl.isEmpty ? "- \(s) → \(t)" : "- \(s) → \(t)（\(lbl)）")
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct BlobSpec {
        let kind: String
        let ref: String
        let assetId: String
        let name: String
        let mime: String
        let transcript: String
    }

    private static func regexCaptures(_ regex: NSRegularExpression, in text: String) -> [String] {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return regex.matches(in: text, options: [], range: range).compactMap { m in
            guard m.numberOfRanges >= 2 else { return nil }
            let r = m.range(at: 1)
            return r.location != NSNotFound ? ns.substring(with: r) : nil
        }
    }

    private static func extractBlobSpecs(markdown: String, content: [String: JSONValue], ntype: String) -> [BlobSpec] {
        var specs: [BlobSpec] = []
        var seen = Set<String>()

        func addSpec(kind: String, ref: String, assetId: String, name: String, mime: String, tx: String = "") {
            let aid = assetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let r = NSRange(aid.startIndex..<aid.endIndex, in: aid)
            guard assetHex64Regex.firstMatch(in: aid, options: [], range: r) != nil,
                  specs.count < maxBlobs else { return }
            let cleanRef = ref.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? aid : ref.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "\(kind)|\(cleanRef)|\(aid)"
            guard seen.insert(key).inserted else { return }
            let cleanMime = mime.split(separator: ";").first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            specs.append(BlobSpec(
                kind: kind,
                ref: cleanRef,
                assetId: aid,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                mime: cleanMime,
                transcript: tx.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }

        let htmlStr = content["html"]?.stringValue ?? ""
        for aid in regexCaptures(inlineAssetUriRegex, in: markdown) + regexCaptures(htmlAssetIdRegex, in: htmlStr) {
            let low = aid.lowercased()
            addSpec(kind: "image", ref: low, assetId: low, name: "", mime: "")
        }

        for el in content["docAttachments"]?.arrayValue ?? [] {
            guard let obj = el.objectValue, let aid = obj["assetId"]?.stringValue else { continue }
            addSpec(
                kind: "doc",
                ref: obj["id"]?.stringValue ?? aid,
                assetId: aid,
                name: obj["fileName"]?.stringValue ?? "文档",
                mime: obj["mime"]?.stringValue ?? ""
            )
        }

        for el in content["videoAttachments"]?.arrayValue ?? [] {
            guard let obj = el.objectValue, let aid = obj["assetId"]?.stringValue else { continue }
            addSpec(
                kind: "video",
                ref: obj["id"]?.stringValue ?? aid,
                assetId: aid,
                name: obj["fileName"]?.stringValue ?? obj["title"]?.stringValue ?? "视频.mp4",
                mime: obj["mime"]?.stringValue ?? "video/mp4",
                tx: obj["transcript"]?.stringValue ?? ""
            )
        }

        for el in content["voiceClips"]?.arrayValue ?? [] {
            guard let clip = el.objectValue else { continue }
            let cid = clip["id"]?.stringValue ?? ""
            let clipTitle = clip["title"]?.stringValue ?? ""
            let clipTx = clip["transcript"]?.stringValue ?? ""
            for (idx, sEl) in (clip["segments"]?.arrayValue ?? []).enumerated() {
                guard let seg = sEl.objectValue, let aid = seg["assetId"]?.stringValue else { continue }
                let rawTx = seg["text"]?.stringValue ?? ""
                let segTx = rawTx.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (idx == 0 ? clipTx : "") : rawTx
                addSpec(
                    kind: "audio",
                    ref: cid.isEmpty ? aid : cid,
                    assetId: aid,
                    name: clipTitle.isEmpty ? "语音_\(idx + 1)" : clipTitle,
                    mime: seg["mime"]?.stringValue ?? "audio/mp4",
                    tx: segTx
                )
            }
        }

        if ntype == "voice" {
            for (idx, sEl) in (content["segments"]?.arrayValue ?? []).enumerated() {
                guard let seg = sEl.objectValue, let aid = seg["assetId"]?.stringValue else { continue }
                addSpec(
                    kind: "audio",
                    ref: seg["id"]?.stringValue ?? aid,
                    assetId: aid,
                    name: "语音_\(idx + 1)",
                    mime: seg["mime"]?.stringValue ?? "audio/mp4",
                    tx: seg["text"]?.stringValue ?? ""
                )
            }
        }

        return specs
    }

    public static func packNoteForWebShare(vault: VaultManager, noteId: String) throws -> PackedWebShare {
        let cleanId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            throw SyncUserError(code: "ERR_BAD_REQUEST", message: "请选择笔记")
        }
        if vault.isNoteLockedEffective(cleanId) {
            throw SyncUserError(code: "ERR_LOCKED", message: "已加锁笔记不支持网页分享")
        }
        let note = try vault.getNote(noteId: cleanId)
        if note.noteLock?.enabled == true {
            throw SyncUserError(code: "ERR_LOCKED", message: "已加锁笔记不支持网页分享")
        }

        let ntype = note.type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "text" : note.type
        let content = note.content
        var markdown = ""
        var mindmapRoot: JSONValue?
        var sketchObj: JSONValue?

        switch ntype {
        case "text":
            let md = (content["markdown"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let html = content["html"]?.stringValue ?? ""
            if !md.isEmpty {
                markdown = md
            } else if !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                markdown = NoteCodec.htmlToMarkdown(html).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case "mindmap":
            if let tree = buildMindmapTree(content) {
                mindmapRoot = .object(tree)
                markdown = mindmapToMarkdown(tree).joined(separator: "\n")
            }
        case "sketch":
            let bg = content["bg"]?.stringValue ?? "#ffffff"
            let strokes = content["strokes"] ?? .array([])
            sketchObj = .object(["bg": .string(bg), "strokes": strokes])
            markdown = (content["markdown"]?.stringValue ?? content["text"]?.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case "topology":
            markdown = topologyToMarkdown(content)
        case "voice":
            let segs = content["segments"]?.arrayValue ?? []
            let parts = segs.compactMap { el -> String? in
                let t = (el.objectValue?["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            markdown = (content["transcript"]?.stringValue
                ?? content["markdown"]?.stringValue
                ?? parts.joined(separator: "\n\n"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            break
        }

        let specs = extractBlobSpecs(markdown: markdown, content: content, ntype: ntype)
        var manifestBlobs: [String: JSONValue] = [:]
        var uploadBlobs: [WebShareBlobUpload] = []
        var totalWire = 0

        for spec in specs {
            guard let (rawBytes, loadedMime) = try? vault.getAssetBytes(assetId: spec.assetId),
                  !rawBytes.isEmpty else { continue }
            let cleanLoaded = loadedMime.split(separator: ";").first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let mime = !spec.mime.isEmpty ? spec.mime : (!cleanLoaded.isEmpty ? cleanLoaded : "application/octet-stream")
            if spec.kind == "image" {
                let mr = NSRange(mime.startIndex..<mime.endIndex, in: mime)
                guard safeImageMimeRegex.firstMatch(in: mime, options: [], range: mr) != nil else { continue }
            }
            if rawBytes.count > maxBlobBytes {
                throw SyncUserError(code: "ERR_TOO_LARGE", message: "单个附件大小超出限制（最大 200 MB）")
            }
            let mode = rawBytes.count <= e2eeThresholdBytes ? "e2ee" : "direct"
            let wireSize = mode == "e2ee" ? (rawBytes.count + 29) : rawBytes.count
            if totalWire + wireSize > maxShareBytes {
                throw SyncUserError(code: "ERR_TOO_LARGE", message: "笔记附件总大小超出限制（最大 300 MB）")
            }
            totalWire += wireSize

            let bid = "b\(uploadBlobs.count)"
            let ext = mimeExtMap[mime] ?? ""
            var name = spec.name
            if name.isEmpty {
                name = "\(bid)\(ext)"
            } else if !name.contains(".") && !ext.isEmpty {
                name += ext
            }
            name = String(name.prefix(120))

            let bt = SyncCrypto.b64uEncode(VaultCrypto.randomBytes(16))
            let btHash = sha256HexAscii(bt)
            var entry: [String: JSONValue] = [
                "kind": .string(spec.kind),
                "ref": .string(spec.ref),
                "name": .string(name),
                "mime": .string(mime),
                "size": .int(Int64(rawBytes.count)),
                "mode": .string(mode),
                "token": .string(bt),
            ]
            if !spec.transcript.isEmpty {
                entry["transcript"] = .string(String(spec.transcript.prefix(4000)))
            }
            manifestBlobs[bid] = .object(entry)
            uploadBlobs.append(WebShareBlobUpload(
                id: bid,
                mode: mode,
                mime: mime,
                name: name,
                wireSize: wireSize,
                tokenHash: btHash,
                raw: rawBytes
            ))
        }

        let cleanTitle = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var manifest: [String: JSONValue] = [
            "v": .int(2),
            "title": .string(String((cleanTitle.isEmpty ? "无标题" : cleanTitle).prefix(120))),
            "type": .string(ntype),
            "updatedAt": .string(note.updatedAt),
            "tags": .array(note.tags.prefix(16).map { .string($0) }),
            "markdown": .string(markdown),
            "blobs": .object(manifestBlobs),
        ]
        if let mm = mindmapRoot { manifest["mindmap"] = mm }
        if let sk = sketchObj { manifest["sketch"] = sk }
        return PackedWebShare(manifest: .object(manifest), blobs: uploadBlobs)
    }

    public static func encryptManifest(_ manifest: JSONValue, existingKey: Data? = nil) throws -> (wire: Data, key: Data, keyB64u: String) {
        let plain = try manifest.toJSONData(pretty: false)
        let keyData = existingKey ?? VaultCrypto.randomBytes(32)
        let ivData = VaultCrypto.randomBytes(12)
        let symKey = SymmetricKey(data: keyData)
        let nonce = try AES.GCM.Nonce(data: ivData)
        let sealed = try AES.GCM.seal(plain, using: symKey, nonce: nonce, authenticating: aadData)

        var wire = Data(capacity: 1 + 12 + sealed.ciphertext.count + sealed.tag.count)
        wire.append(2)
        wire.append(ivData)
        wire.append(sealed.ciphertext)
        wire.append(sealed.tag)

        if wire.count > maxManifestBytes {
            throw SyncUserError(code: "ERR_TOO_LARGE", message: "笔记正文过大，超出网页分享限制")
        }
        return (wire, keyData, SyncCrypto.b64uEncode(keyData))
    }

    public static func encryptBlob(_ rawBytes: Data, key: Data, blobId: String) throws -> Data {
        let ivData = VaultCrypto.randomBytes(12)
        let symKey = SymmetricKey(data: key)
        let nonce = try AES.GCM.Nonce(data: ivData)
        let aad = Data("\(blobAadPrefix)\(blobId)".utf8)
        let sealed = try AES.GCM.seal(rawBytes, using: symKey, nonce: nonce, authenticating: aad)
        var wire = Data(capacity: 1 + 12 + sealed.ciphertext.count + sealed.tag.count)
        wire.append(2)
        wire.append(ivData)
        wire.append(sealed.ciphertext)
        wire.append(sealed.tag)
        return wire
    }

    public static func decryptPayload(wire: Data, keyB64u: String) throws -> JSONValue {
        guard wire.count >= 29, wire[wire.startIndex] == 2 else {
            throw SyncUserError(code: "ERR_BAD_REQUEST", message: "无效的分享数据")
        }
        let keyData = try SyncCrypto.b64uDecode(keyB64u)
        let combined = wire.subdata(in: 1..<wire.count)
        let box = try AES.GCM.SealedBox(combined: combined)
        let plain = try AES.GCM.open(box, using: SymmetricKey(data: keyData), authenticating: aadData)
        return try JSONValue.parseData(plain)
    }

    public static func decryptBlob(wire: Data, keyB64u: String, blobId: String) throws -> Data {
        guard wire.count >= 29, wire[wire.startIndex] == 2 else {
            throw SyncUserError(code: "ERR_BAD_REQUEST", message: "无效的附件数据")
        }
        let keyData = try SyncCrypto.b64uDecode(keyB64u)
        let combined = wire.subdata(in: 1..<wire.count)
        let box = try AES.GCM.SealedBox(combined: combined)
        let aad = Data("\(blobAadPrefix)\(blobId)".utf8)
        return try AES.GCM.open(box, using: SymmetricKey(data: keyData), authenticating: aad)
    }

    private func httpJson(
        urlStr: String,
        method: String,
        body: Data,
        contentType: String,
        headers: [String: String],
        timeout: TimeInterval = 30
    ) async throws -> [String: JSONValue] {
        guard let url = URL(string: urlStr) else {
            throw SyncUserError(code: "ERR_CONFIG", message: "分享服务不可用")
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.httpBody = body
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            throw SyncUserError(code: "ERR_NET", message: "网络连接失败，请检查网络后重试")
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 413 { throw SyncUserError(code: "ERR_TOO_LARGE", message: "笔记内容过大，超出网页分享限制") }
        if status == 429 { throw SyncUserError(code: "ERR_RATE_LIMIT", message: "操作过于频繁，请稍后再试") }
        if status == 507 { throw SyncUserError(code: "ERR_STORAGE_FULL", message: "分享服务器存储空间不足，请稍后重试") }
        guard (200...299).contains(status),
              let respObj = (try? JSONValue.parseData(data))?.objectValue else {
            throw SyncUserError(code: "ERR_SHARE_FAILED", message: "生成链接失败，请稍后重试")
        }
        return respObj
    }

    public func createWebShare(
        noteId: String,
        ttlSec: Int = 86_400,
        burnAfterRead: Bool = false
    ) async throws -> WebShareRecord {
        guard vault.isUnlocked else { throw VaultError.locked }
        let packed = try Self.packNoteForWebShare(vault: vault, noteId: noteId)
        let (manifestWire, keyData, keyB64u) = try Self.encryptManifest(packed.manifest)
        let (base, tok) = Self.unsealShareService()
        let effTtl = min(max(ttlSec, 300), 7 * 86_400)
        let maxViews = burnAfterRead ? 1 : 0

        let initPayload = JSONValue.object([
            "ttl": .int(Int64(effTtl)),
            "maxViews": .int(Int64(maxViews)),
            "blobs": .array(packed.blobs.map { b in
                .object([
                    "id": .string(b.id),
                    "size": .int(Int64(b.wireSize)),
                    "mode": .string(b.mode),
                    "mime": .string(b.mime),
                    "name": .string(b.name),
                    "tokenHash": .string(b.tokenHash),
                ])
            }),
        ])
        let initData = try await httpJson(
            urlStr: "\(base)/api/v1/shares/init",
            method: "POST",
            body: try initPayload.toJSONData(pretty: false),
            contentType: "application/json",
            headers: ["Authorization": "Bearer \(tok)"]
        )

        let sid = (initData["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let uploadId = (initData["uploadId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let delTok = (initData["deleteToken"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let nowSec = Int64(Date().timeIntervalSince1970)
        let expAt = initData["expiresAt"]?.int64Value ?? (nowSec + Int64(effTtl))

        for b in packed.blobs {
            let payload = b.mode == "e2ee" ? try Self.encryptBlob(b.raw, key: keyData, blobId: b.id) : b.raw
            var offset = 0
            while offset < payload.count {
                let end = min(offset + Self.chunkBytes, payload.count)
                let chunk = payload.subdata(in: offset..<end)
                _ = try await httpJson(
                    urlStr: "\(base)/api/v1/shares/\(sid)/blobs/\(b.id)?offset=\(offset)",
                    method: "PUT",
                    body: chunk,
                    contentType: "application/octet-stream",
                    headers: [
                        "Authorization": "Bearer \(tok)",
                        "X-Upload-Id": uploadId,
                    ],
                    timeout: 60
                )
                offset = end
            }
        }

        let commitData = try await httpJson(
            urlStr: "\(base)/api/v1/shares/\(sid)/commit",
            method: "POST",
            body: manifestWire,
            contentType: "application/octet-stream",
            headers: [
                "Authorization": "Bearer \(tok)",
                "X-Upload-Id": uploadId,
            ]
        )
        var shareBase = (commitData["url"]?.stringValue ?? initData["url"]?.stringValue ?? "\(base)/s/\(sid)")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while shareBase.hasSuffix("/") { shareBase.removeLast() }
        let fullUrl = "\(shareBase)#\(keyB64u)"
        let title = (packed.manifest["title"]?.stringValue ?? "").isEmpty ? "无标题" : (packed.manifest["title"]?.stringValue ?? "无标题")

        let rec = WebShareRecord(
            id: sid,
            noteId: noteId.trimmingCharacters(in: .whitespacesAndNewlines),
            title: title,
            url: fullUrl,
            deleteToken: delTok,
            createdAt: nowSec,
            expiresAt: commitData["expiresAt"]?.int64Value ?? expAt,
            burnAfterRead: burnAfterRead
        )
        try await keyStore.saveWebShare(rec)
        return rec
    }

    private func fetchRemoteActiveIds(_ shareIds: [String]) async -> Set<String>? {
        guard !shareIds.isEmpty else { return [] }
        let (base, tok) = Self.unsealShareService()
        guard let url = URL(string: "\(base)/api/v1/shares/status") else { return nil }
        let payload = JSONValue.object(["ids": .array(shareIds.prefix(200).map { .string($0) })])
        guard let body = try? payload.toJSONData() else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let (data, resp) = try? await session.data(for: req),
              let code = (resp as? HTTPURLResponse)?.statusCode,
              (200...299).contains(code),
              let arr = (try? JSONValue.parseData(data))?.objectValue?["active"]?.arrayValue else {
            return nil
        }
        return Set(arr.compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }

    public func listWebShares(noteId: String? = nil, syncRemote: Bool = true) async -> [WebShareRecord] {
        guard vault.isUnlocked else { return [] }
        let allLocal = (try? await keyStore.listWebShares(noteId: nil)) ?? []
        if syncRemote && !allLocal.isEmpty {
            if let active = await fetchRemoteActiveIds(allLocal.map(\.id)) {
                try? await keyStore.retainWebShares(active)
            }
        }
        return (try? await keyStore.listWebShares(noteId: noteId)) ?? []
    }

    public func revokeWebShare(shareId: String) async throws {
        guard vault.isUnlocked else { throw VaultError.locked }
        let sid = shareId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        let all = (try? await keyStore.listWebShares(noteId: nil)) ?? []
        guard let target = all.first(where: { $0.id == sid }) else { return }
        if !target.deleteToken.isEmpty {
            let (base, _) = Self.unsealShareService()
            if let url = URL(string: "\(base)/api/v1/shares/\(sid)") {
                var req = URLRequest(url: url, timeoutInterval: 15)
                req.httpMethod = "DELETE"
                req.setValue(target.deleteToken, forHTTPHeaderField: "X-Delete-Token")
                let (_, resp): (Data, URLResponse)
                do {
                    (_, resp) = try await session.data(for: req)
                } catch {
                    throw SyncUserError(code: "ERR_NET", message: "网络连接失败，请检查网络后重试")
                }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if !(200...299).contains(code) && code != 404 {
                    throw SyncUserError(code: "ERR_REVOKE_FAILED", message: "撤销失败，请稍后重试")
                }
            }
        }
        try await keyStore.deleteWebShare(sid)
    }

    public func revokeAllWebShares(noteId: String? = nil) async throws -> Int {
        guard vault.isUnlocked else { throw VaultError.locked }
        let targets = (try? await keyStore.listWebShares(noteId: noteId)) ?? []
        var count = 0
        for rec in targets {
            try await revokeWebShare(shareId: rec.id)
            count += 1
        }
        return count
    }
}
