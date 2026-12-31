import CryptoKit
import Foundation
import SyncToolSDK

/// Zero-trust temporary Web Share service (`runnote.share.v1`), wire-compatible with
/// Desktop (`runnote`) and Android (`runnote-android`).
///
/// All note payloads + embedded images are encrypted client-side with a fresh random
/// 256-bit AES-GCM key; the key lives strictly in the URL `#fragment` and is never sent
/// to the share server.
public final class WebShareService: @unchecked Sendable {
    public static let aadData = Data("runnote.share.v1".utf8)
    public static let maxWireBytes: Int = 20 * 1024 * 1024
    public static let maxRawAssetsBytes: Int = 13 * 1024 * 1024

    private static let assetHex64Regex = try! NSRegularExpression(pattern: #"^[a-f0-9]{64}$"#)
    private static let safeImageMimeRegex = try! NSRegularExpression(
        pattern: #"^image/(?:png|jpeg|jpg|webp|gif|svg\+xml)$"#,
        options: [.caseInsensitive]
    )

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
        let edges = content["edges"]?.arrayValue ?? []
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

    public static func packNoteForWebShare(vault: VaultManager, noteId: String) throws -> JSONValue {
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
            if let root = content["root"]?.objectValue {
                mindmapRoot = .object(root)
                markdown = mindmapToMarkdown(root).joined(separator: "\n")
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

        var assetsObj: [String: JSONValue] = [:]
        var usedBytes = 0
        var seenAids = Set<String>()
        for rawAid in NoteParcelCodec.collectNoteAssetIds(note) {
            let aid = rawAid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let r = NSRange(aid.startIndex..<aid.endIndex, in: aid)
            guard assetHex64Regex.firstMatch(in: aid, options: [], range: r) != nil,
                  seenAids.insert(aid).inserted else { continue }
            guard let (rawBytes, mime) = try? vault.getAssetBytes(assetId: aid) else { continue }
            let cleanMime = mime.split(separator: ";").first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let mr = NSRange(cleanMime.startIndex..<cleanMime.endIndex, in: cleanMime)
            guard safeImageMimeRegex.firstMatch(in: cleanMime, options: [], range: mr) != nil else { continue }
            if usedBytes + rawBytes.count > maxRawAssetsBytes {
                throw SyncUserError(code: "ERR_TOO_LARGE", message: "笔记图片总大小超出限制（最大 13 MB）")
            }
            usedBytes += rawBytes.count
            assetsObj[aid] = .object([
                "mime": .string(cleanMime),
                "data": .string(rawBytes.base64EncodedString()),
            ])
        }

        let cleanTitle = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var bundle: [String: JSONValue] = [
            "v": .int(1),
            "title": .string(String((cleanTitle.isEmpty ? "无标题" : cleanTitle).prefix(120))),
            "type": .string(ntype),
            "updatedAt": .string(note.updatedAt),
            "tags": .array(note.tags.prefix(16).map { .string($0) }),
            "markdown": .string(markdown),
            "assets": .object(assetsObj),
        ]
        if let mm = mindmapRoot { bundle["mindmap"] = mm }
        if let sk = sketchObj { bundle["sketch"] = sk }
        return .object(bundle)
    }

    public static func encryptBundle(_ bundle: JSONValue) throws -> (wire: Data, keyB64u: String) {
        let plain = try bundle.toJSONData(pretty: false)
        let keyData = VaultCrypto.randomBytes(32)
        let ivData = VaultCrypto.randomBytes(12)
        let symKey = SymmetricKey(data: keyData)
        let nonce = try AES.GCM.Nonce(data: ivData)
        let sealed = try AES.GCM.seal(plain, using: symKey, nonce: nonce, authenticating: aadData)

        var wire = Data(capacity: 1 + 12 + sealed.ciphertext.count + sealed.tag.count)
        wire.append(1)
        wire.append(ivData)
        wire.append(sealed.ciphertext)
        wire.append(sealed.tag)

        if wire.count > maxWireBytes {
            throw SyncUserError(code: "ERR_TOO_LARGE", message: "笔记内容过大，超出网页分享限制")
        }
        let keyB64u = SyncCrypto.b64uEncode(keyData)
        return (wire, keyB64u)
    }

    public static func decryptPayload(wire: Data, keyB64u: String) throws -> JSONValue {
        guard wire.count >= 29, wire[wire.startIndex] == 1 else {
            throw SyncUserError(code: "ERR_BAD_REQUEST", message: "无效的分享数据")
        }
        let keyData = try SyncCrypto.b64uDecode(keyB64u)
        let combined = wire.subdata(in: 1..<wire.count)
        let box = try AES.GCM.SealedBox(combined: combined)
        let plain = try AES.GCM.open(box, using: SymmetricKey(data: keyData), authenticating: aadData)
        return try JSONValue.parseData(plain)
    }

    public func createWebShare(
        noteId: String,
        ttlSec: Int = 86_400,
        burnAfterRead: Bool = false
    ) async throws -> WebShareRecord {
        guard vault.isUnlocked else { throw VaultError.locked }
        let bundle = try Self.packNoteForWebShare(vault: vault, noteId: noteId)
        let (wire, keyB64u) = try Self.encryptBundle(bundle)
        let (base, tok) = Self.unsealShareService()
        guard let url = URL(string: "\(base)/api/v1/shares") else {
            throw SyncUserError(code: "ERR_CONFIG", message: "分享服务不可用")
        }
        let effTtl = min(max(ttlSec, 300), 7 * 86_400)
        var req = URLRequest(url: url, timeoutInterval: 25)
        req.httpMethod = "POST"
        req.httpBody = wire
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("\(effTtl)", forHTTPHeaderField: "X-Share-TTL")
        req.setValue(burnAfterRead ? "1" : "0", forHTTPHeaderField: "X-Share-Max-Views")

        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            throw SyncUserError(code: "ERR_NET", message: "网络连接失败，请检查网络后重试")
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 413 { throw SyncUserError(code: "ERR_TOO_LARGE", message: "笔记内容过大，超出网页分享限制") }
        if status == 429 { throw SyncUserError(code: "ERR_RATE_LIMIT", message: "操作过于频繁，请稍后再试") }
        guard (200...299).contains(status),
              let respObj = (try? JSONValue.parseData(data))?.objectValue else {
            throw SyncUserError(code: "ERR_SHARE_FAILED", message: "生成链接失败，请稍后重试")
        }

        let sid = (respObj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let delTok = (respObj["deleteToken"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let nowSec = Int64(Date().timeIntervalSince1970)
        let expAt = respObj["expiresAt"]?.int64Value ?? (nowSec + Int64(effTtl))
        var shareBase = (respObj["url"]?.stringValue ?? "\(base)/s/\(sid)").trimmingCharacters(in: .whitespacesAndNewlines)
        while shareBase.hasSuffix("/") { shareBase.removeLast() }
        let fullUrl = "\(shareBase)#\(keyB64u)"
        let title = (bundle["title"]?.stringValue ?? "").isEmpty ? "无标题" : (bundle["title"]?.stringValue ?? "无标题")

        let rec = WebShareRecord(
            id: sid,
            noteId: noteId.trimmingCharacters(in: .whitespacesAndNewlines),
            title: title,
            url: fullUrl,
            deleteToken: delTok,
            createdAt: nowSec,
            expiresAt: expAt,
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
