import Foundation
import PDFKit
import XCTest
import SyncToolSDK
@testable import RunNoteCore
#if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

private typealias JSONValue = RunNoteCore.JSONValue

private actor TestHandshakeCounter {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
    func value() -> Int { count }
}

private actor TestQueueTracker {
    private var executed: [Int] = []
    func record(_ id: Int) { executed.append(id) }
    func items() -> [Int] { executed }
}

private actor TestQueueGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func markStarted() {
        started = true
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func waitStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func waitRelease() async {
        if released { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

final class RunNoteCoreTests: XCTestCase {

    // MARK: - Fixture Loader

    private func loadGoldenVectors() throws -> JSONValue {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent() // RunNoteCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // RunNoteCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repoRoot
        let fixtureURL = repoRoot
            .appendingPathComponent("Tests")
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("golden_vectors.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixtureURL.path), "Missing golden_vectors.json at \(fixtureURL.path)")
        let data = try Data(contentsOf: fixtureURL)
        return try JSONValue.parseData(data)
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("runnote-ios-test-\(label)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func hexEncode(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private func hexDecode(_ hex: String) -> Data {
        var out = Data()
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            out.append(UInt8(hex[idx..<next], radix: 16)!)
            idx = next
        }
        return out
    }

    // MARK: - 1. RNVT Envelope Golden Vectors (Compressed & Uncompressed)

    func testGoldenRnvtEnvelopes() throws {
        let root = try loadGoldenVectors()
        guard let rnvt = root["rnvtEnvelopes"],
              let dekB64 = rnvt["dekBase64"]?.stringValue,
              let dekHex = rnvt["dekHex"]?.stringValue,
              let cases = rnvt["cases"]?.arrayValue else {
            XCTFail("Malformed rnvtEnvelopes in golden_vectors.json")
            return
        }

        let dek = try VaultCrypto.b64Decode(dekB64)
        XCTAssertEqual(hexEncode(dek), dekHex)
        XCTAssertEqual(cases.count, 4)

        for item in cases {
            let name = item["name"]?.stringValue ?? "unknown"
            let kind = item["kind"]?.intValue ?? 0
            let compressed = item["compressed"]?.boolValue ?? false
            let fileId = item["fileId"]?.stringValue ?? ""
            let ptB64 = item["plaintextBase64"]?.stringValue ?? ""
            let envB64 = item["envelopeBase64"]?.stringValue ?? ""

            let expectedPlain = try VaultCrypto.b64Decode(ptB64)
            let envBlob = try VaultCrypto.b64Decode(envB64)

            let decrypted = try VaultCrypto.decryptEnvelope(
                blob: envBlob,
                dek: dek,
                expectedKind: kind,
                fileId: fileId
            )
            XCTAssertEqual(decrypted, expectedPlain, "Plaintext mismatch for \(name)")

            if let expectedUtf8 = item["plaintextUtf8"]?.stringValue {
                XCTAssertEqual(String(decoding: decrypted, as: UTF8.self), expectedUtf8, "UTF-8 mismatch for \(name)")
            }

            // Verify round-trip re-encryption and AAD binding rejection
            let reEncrypted = try VaultCrypto.encryptEnvelope(
                data: expectedPlain,
                dek: dek,
                kind: kind,
                fileId: fileId,
                compress: compressed
            )
            let roundTrip = try VaultCrypto.decryptEnvelope(
                blob: reEncrypted,
                dek: dek,
                expectedKind: kind,
                fileId: fileId
            )
            XCTAssertEqual(roundTrip, expectedPlain)

            XCTAssertThrowsError(
                try VaultCrypto.decryptEnvelope(blob: envBlob, dek: dek, expectedKind: kind, fileId: fileId + "-tampered"),
                "Tampered AAD fileId must fail authentication for \(name)"
            )
        }
    }

    // MARK: - 2. Dual KDF (`argon2id` + `pbkdf2_sha256`) & Cross-Platform `.rnbak` Restore Isolation

    func testGoldenKdfAndCrossPlatformBackups() async throws {
        let root = try loadGoldenVectors()
        guard let kdfSec = root["kdfAndBackups"],
              let password = kdfSec["password"]?.stringValue,
              let expectedIdsArr = kdfSec["expectedNoteIds"]?.arrayValue,
              let expectedTypesArr = kdfSec["expectedNoteTypes"]?.arrayValue,
              let argonSec = kdfSec["argon2id"],
              let pbkdfSec = kdfSec["pbkdf2_sha256"] else {
            XCTFail("Malformed kdfAndBackups section")
            return
        }

        let expectedIds = Set(expectedIdsArr.compactMap(\.stringValue))
        let expectedTypes = Set(expectedTypesArr.compactMap(\.stringValue))

        // 2a. Exact Argon2id (64 MiB, t=3, p=4) KEK derivation
        let argonSalt = hexDecode(argonSec["saltHex"]!.stringValue!)
        let argonKek = try VaultCrypto.deriveArgon2id(
            password: password,
            salt: argonSalt,
            memoryCost: 65536,
            iterations: 3,
            lanes: 4,
            keyLen: 32
        )
        XCTAssertEqual(hexEncode(argonKek), argonSec["derivedKekHex"]?.stringValue)

        // 2b. Exact PBKDF2-HMAC-SHA256 (210,000 iterations) KEK derivation
        let pbkdfSalt = hexDecode(pbkdfSec["saltHex"]!.stringValue!)
        let pbkdfKek = try VaultCrypto.derivePbkdf2Sha256(
            password: password,
            salt: pbkdfSalt,
            iterations: 210_000,
            keyLen: 32
        )
        XCTAssertEqual(hexEncode(pbkdfKek), pbkdfSec["derivedKekHex"]?.stringValue)

        // 2c. Restore both Argon2id and PBKDF2 `.rnbak` archives (each containing a foreign `sync_state.enc` sentinel)
        for (label, section) in [("argon2id", argonSec), ("pbkdf2", pbkdfSec)] {
            let dir = try makeTempDir("restore-\(label)")
            defer { try? FileManager.default.removeItem(at: dir) }

            let rnbakBytes = try VaultCrypto.b64Decode(section["rnbakBase64"]!.stringValue!)
            let vault = VaultManager(dataDir: dir, argon2MemoryCost: 8192, argon2Iterations: 2, argon2Lanes: 1)

            let restoreRes = try vault.restoreBackupData(rnbakBytes)
            XCTAssertTrue(restoreRes.needsUnlock, "\(label) password vault must require unlock after restore")
            XCTAssertFalse(FileManager.default.fileExists(atPath: vault.syncStateFile.path), "Foreign sync_state.enc must be stripped on restore (\(label))")

            XCTAssertThrowsError(try vault.unlock(password: "Wrong-Password!"))
            let unlockedStatus = try vault.unlock(password: password)
            XCTAssertTrue(unlockedStatus.unlocked)
            XCTAssertEqual(unlockedStatus.authMode, "password")
            XCTAssertFalse(FileManager.default.fileExists(atPath: vault.syncStateFile.path), "Foreign sync_state.enc must remain absent after unlock (\(label))")

            let summaries = try vault.listNotes(trashed: false)
            XCTAssertEqual(Set(summaries.map(\.id)), expectedIds, "Restored note IDs mismatch for \(label)")
            XCTAssertEqual(Set(summaries.map(\.type)), expectedTypes, "Restored note types mismatch for \(label)")

            for nid in expectedIds {
                let fullNote = try vault.getNote(noteId: nid)
                XCTAssertEqual(fullNote.id, nid)
            }

            // Password change & password removal round-trip
            _ = try vault.setOrChangePassword(currentPassword: password, newPassword: "Next-Password-2026")
            _ = try vault.lock()
            XCTAssertFalse(vault.isUnlocked)
            _ = try vault.unlock(password: "Next-Password-2026")
            XCTAssertTrue(vault.isUnlocked)

            let localSt = try vault.removePassword(currentPassword: "Next-Password-2026")
            XCTAssertEqual(localSt.authMode, "local")
            let cfg = try vault.getConfig()
            XCTAssertEqual(cfg.idleLockMin, 0)
        }

        // 2d. Verify existing local `VaultSyncKeyStore` masterSeed is preserved across `.rnbak` restore!
        let localDir = try makeTempDir("preserve-sync-seed")
        defer { try? FileManager.default.removeItem(at: localDir) }
        let pairedVault = VaultManager(dataDir: localDir, argon2MemoryCost: 8192, argon2Iterations: 2, argon2Lanes: 1)
        _ = try pairedVault.initVault(mode: "local")
        let keyStore = VaultSyncKeyStore(vault: pairedVault)
        let originalSeed = try await keyStore.loadOrCreateMasterSeed()
        XCTAssertTrue(FileManager.default.fileExists(atPath: pairedVault.syncStateFile.path))

        let foreignArchive = try VaultCrypto.b64Decode(pbkdfSec["rnbakBase64"]!.stringValue!)
        let res = try pairedVault.restoreBackupData(foreignArchive)
        XCTAssertTrue(res.needsUnlock)
        _ = try pairedVault.unlock(password: password)

        let reloadedStore = VaultSyncKeyStore(vault: pairedVault)
        let preservedSeed = try await reloadedStore.loadOrCreateMasterSeed()
        XCTAssertEqual(preservedSeed, originalSeed, "Local device sync masterSeed must survive foreign .rnbak restore")
    }

    // MARK: - 3. CanonicalJSON & NFC Content Hash Golden Vectors

    func testGoldenCanonicalContentHashes() throws {
        let root = try loadGoldenVectors()
        guard let vectors = root["canonicalContentHashes"]?.arrayValue else {
            XCTFail("Missing canonicalContentHashes")
            return
        }
        XCTAssertEqual(vectors.count, 5)

        for vec in vectors {
            let vid = vec["id"]?.stringValue ?? "unknown"
            guard let noteObj = vec["note"]?.objectValue,
                  let expectedJson = vec["expectedCanonicalJson"]?.stringValue,
                  let expectedHash = vec["expectedContentHash"]?.stringValue else {
                XCTFail("Malformed vector \(vid)")
                continue
            }

            let note = Note(
                id: "vec-\(vid)",
                type: noteObj["type"]?.stringValue ?? "text",
                title: noteObj["title"]?.stringValue ?? "",
                tags: (noteObj["tags"]?.arrayValue ?? []).compactMap(\.stringValue),
                content: noteObj["content"]?.objectValue ?? [:]
            )

            let gotCanonical = NoteCodec.canonicalNotePayloadJSON(note)
            let gotHash = NoteCodec.computeNoteContentHash(note)
            XCTAssertEqual(gotCanonical, expectedJson, "Canonical JSON mismatch for \(vid)")
            XCTAssertEqual(gotHash, expectedHash, "Content SHA-256 mismatch for \(vid)")
        }
    }

    // MARK: - 4. OHP-v1 Golden Vectors & Sealed Endpoints (Zero Plaintext Official IP)

    func testGoldenOhpV1VectorsAndSealedEndpoints() throws {
        let root = try loadGoldenVectors()
        guard let ohp = root["ohpV1Vectors"],
              let hs = ohp["handshake"],
              let sk = ohp["sessionKeyDerivation"],
              let signedReqs = ohp["signedRequests"]?.arrayValue else {
            XCTFail("Missing ohpV1Vectors")
            return
        }

        let proof = OcrClient.computeHandshakeProof(
            timestamp: hs["timestamp"]!.int64Value!,
            clientNonce: hs["clientNonce"]!.stringValue!,
            clientName: hs["clientName"]!.stringValue!
        )
        XCTAssertEqual(proof, hs["expectedProof"]?.stringValue)

        let sessionKey = OcrClient.deriveSessionKey(
            clientNonce: sk["clientNonce"]!.stringValue!,
            serverNonce: sk["serverNonce"]!.stringValue!
        )
        XCTAssertEqual(sessionKey, sk["expectedSessionKey"]?.stringValue)

        for req in signedReqs {
            let name = req["name"]?.stringValue ?? ""
            let method = req["method"]!.stringValue!
            let path = req["pathWithQuery"]!.stringValue!
            let body = try VaultCrypto.b64Decode(req["bodyBase64"]?.stringValue ?? "")
            let ticket = req["ticket"]!.stringValue!
            let ts = req["timestamp"]!.stringValue!
            let nonce = req["nonce"]!.stringValue!
            let expected = req["expectedHeaders"]!.objectValue!

            let headers = OcrClient.buildHmacHeaders(
                sessionKey: sessionKey,
                method: method,
                pathWithQuery: path,
                body: body,
                ticket: ticket,
                timestamp: ts,
                nonce: nonce
            )
            XCTAssertEqual(headers["X-OCR-Timestamp"], expected["X-OCR-Timestamp"]?.stringValue, "Timestamp mismatch for \(name)")
            XCTAssertEqual(headers["X-OCR-Nonce"], expected["X-OCR-Nonce"]?.stringValue, "Nonce mismatch for \(name)")
            XCTAssertEqual(headers["X-OCR-Signature"], expected["X-OCR-Signature"]?.stringValue, "Signature mismatch for \(name)")
            XCTAssertEqual(headers["X-OCR-Ticket"], expected["X-OCR-Ticket"]?.stringValue, "Ticket mismatch for \(name)")
        }

        // Verify sealed builtin OCR & Relay endpoints unseal cleanly in RAM
        XCTAssertTrue(OcrClient.hasBuiltinOcr)
        let unsealedOcr = OcrClient.unsealBuiltinEndpoint()
        XCTAssertFalse(unsealedOcr.host.isEmpty)
        XCTAssertEqual(unsealedOcr.port, 18620)
        XCTAssertTrue(OcrClient.isBuiltinOcrHost(unsealedOcr.host))
        let scrubbed = OcrClient.redactBuiltinOcr("Error connecting to http://\(unsealedOcr.host):18620/v1/ocr")
        XCTAssertFalse(scrubbed.contains(unsealedOcr.host))
        XCTAssertTrue(scrubbed.contains("[已隐藏]"))

        XCTAssertTrue(SyncBridge.hasBuiltinRelay)
        let relayUri = SyncBridge.unsealBuiltinRelayUri()
        let parsedRelay = try SyncUri.parseRelayUri(relayUri)
        XCTAssertFalse(parsedRelay.endpoint.isEmpty)
        XCTAssertFalse(parsedRelay.spkiPins.isEmpty)
    }

    // MARK: - 5. QR Encoder, Image Transcoder, LAN Fake-IP Filter & 3-Way Causal Merge

    func testQrGeneratorImageTranscoderLanFilterAndThreeWayMerge() throws {
        // 5a. QR Matrix & SVG (including Version >= 7 alignment pattern preservation on timing line 6)
        let longUri = "synctool://pair?r=ABCD2345&m=1&p=pair&v=1&u=https%3A%2F%2Frelay.example.com%3A54843&exp=1790000000#s=0123456789abcdef012345"
        let matrix = try QrCodeGenerator.encodeMatrix(longUri)
        XCTAssertGreaterThanOrEqual(matrix.count, 45) // Version >= 7
        XCTAssertEqual(matrix.count, matrix[0].count)
        // Finder top-left corner (0,0) and inner center (3,3) must be dark
        XCTAssertTrue(matrix[0][0])
        XCTAssertTrue(matrix[3][3])
        let svg = try QrCodeGenerator.encodeSVG(longUri)
        XCTAssertTrue(svg.hasPrefix("<svg "))
        XCTAssertTrue(svg.hasSuffix("</svg>"))

        // 5b. ImageTranscoder on 4x4 PNG fixture
        let root = try loadGoldenVectors()
        let rawPngB64 = root["rnvtEnvelopes"]!["cases"]![2]!["rawImageBase64"]!.stringValue!
        let rawPng = try VaultCrypto.b64Decode(rawPngB64)
        let transcoded = try ImageTranscoder.normalizeForVault(rawPng, preferredMime: "image/png")
        XCTAssertFalse(transcoded.data.isEmpty)
        XCTAssertTrue(transcoded.mime == "image/png" || transcoded.mime == "image/jpeg")

        // 5c. LAN Scanner VPN/Fake-IP (`198.18.0.0/15`, `100.64.0.0/10`, `utun*`) & Proxy Hijack Filters
        XCTAssertTrue(LanScanner.isIgnoredVirtualInterface("utun3"))
        XCTAssertTrue(LanScanner.isIgnoredVirtualInterface("pdp_ip0"))
        XCTAssertTrue(LanScanner.isIgnoredVirtualInterface("awdl0"))
        XCTAssertFalse(LanScanner.isIgnoredVirtualInterface("en0"))

        XCTAssertTrue(LanScanner.isIgnoredVirtualIPv4(LanScanner.ipv4ToUInt32("198.18.0.1")!))
        XCTAssertTrue(LanScanner.isIgnoredVirtualIPv4(LanScanner.ipv4ToUInt32("198.19.254.12")!))
        XCTAssertTrue(LanScanner.isIgnoredVirtualIPv4(LanScanner.ipv4ToUInt32("100.64.12.5")!))
        XCTAssertFalse(LanScanner.isIgnoredVirtualIPv4(LanScanner.ipv4ToUInt32("192.168.1.25")!))
        XCTAssertTrue(LanScanner.isPrivateRFC1918IPv4(LanScanner.ipv4ToUInt32("192.168.1.25")!))
        XCTAssertTrue(LanScanner.isLikelyProxyHijack(aliveCount: 245, identicalZeroLatencyCount: 180, subnetHostCount: 254))
        XCTAssertFalse(LanScanner.isLikelyProxyHijack(aliveCount: 8, identicalZeroLatencyCount: 1, subnetHostCount: 254))

        let sampleDevices = [
            LanScanner.LanDevice(ip: "192.168.1.1", name: "默认网关", deviceType: "router", role: "核心网关", openPorts: [53, 80], latencyMs: 2, isGateway: true, isSelf: false),
            LanScanner.LanDevice(ip: "192.168.1.20", name: "本机 iOS", deviceType: "phone", role: "本机终端", openPorts: [], latencyMs: 1, isGateway: false, isSelf: true, vendor: "Apple")
        ]
        let topo = LanScanner.buildTopologyContent(cidr: "192.168.1.0/24", devices: sampleDevices, gatewayIp: "192.168.1.1")
        XCTAssertEqual(topo["nodes"]?.arrayValue?.count, 2)
        XCTAssertEqual(topo["links"]?.arrayValue?.count, 1)

        // 5d. Deterministic 4-Branch 3-Way Causal Merge
        let mergeDir = try makeTempDir("three-way-merge")
        defer { try? FileManager.default.removeItem(at: mergeDir) }
        let vault = VaultManager(dataDir: mergeDir)
        _ = try vault.initVault(mode: "local")

        let incomingV1 = Note(
            id: "sync-note-1",
            type: "text",
            title: "初始标题",
            tags: ["同步"],
            updatedAt: "2026-06-01T10:00:00Z",
            content: ["html": "<p>第一版</p>", "markdown": "第一版", "embeds": []]
        )
        let r1 = try vault.applyIncomingSyncNote(incomingNote: incomingV1, senderId: "peer-mac", senderLabel: "Mac", senderPlatform: "macos", incomingRev: 1)
        XCTAssertEqual(r1.action, "created")

        // Idempotent re-delivery -> unchanged
        let r2 = try vault.applyIncomingSyncNote(incomingNote: incomingV1, senderId: "peer-mac", senderLabel: "Mac", senderPlatform: "macos", incomingRev: 1)
        XCTAssertEqual(r2.action, "unchanged")

        // Remote clean fast-forward -> updated
        let baseHashV1 = r1.note.syncMeta.contentHash
        var incomingV2 = incomingV1
        incomingV2.title = "远端推进标题"
        incomingV2.updatedAt = "2026-06-01T10:05:00Z"
        incomingV2.content = ["html": "<p>第二版</p>", "markdown": "第二版", "embeds": []]
        let r3 = try vault.applyIncomingSyncNote(
            incomingNote: incomingV2,
            senderId: "peer-mac",
            senderLabel: "Mac",
            senderPlatform: "macos",
            incomingRev: 2,
            incomingBaseHash: baseHashV1
        )
        XCTAssertEqual(r3.action, "updated")
        XCTAssertEqual(r3.note.title, "远端推进标题")

        // Concurrent local edit + conflicting remote edit -> conflict preserving both!
        var localEdit = try vault.getNote(noteId: "sync-note-1")
        localEdit.content = ["html": "<p>本机并发修改</p>", "markdown": "本机并发修改", "embeds": []]
        _ = try vault.saveNote(localEdit)

        var remoteConflict = incomingV2
        remoteConflict.updatedAt = "2099-01-01T00:00:00Z"
        remoteConflict.content = ["html": "<p>远端并发修改</p>", "markdown": "远端并发修改", "embeds": []]
        let r4 = try vault.applyIncomingSyncNote(
            incomingNote: remoteConflict,
            senderId: "peer-mac",
            senderLabel: "Mac",
            senderPlatform: "macos",
            incomingRev: 3,
            incomingBaseHash: baseHashV1
        )
        XCTAssertEqual(r4.action, "conflict")
        XCTAssertNotNil(r4.conflictCopy)
    }

    // MARK: - 6. v1.0.1 GFM Pipe-Tables, Long Screenshots (`1179x8000`), PDF Passthrough & 15 MiB Guard

    #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
    private func makeSyntheticPng(width: Int, height: Int) throws -> Data {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.setFillColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.18, green: 0.42, blue: 0.68, alpha: 1.0)
        ctx.fill(CGRect(x: 16, y: 16, width: max(1, width - 32), height: min(96, max(1, height - 32))))
        let cgImg = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }
    #endif

    func testV101GfmTablesLongScreenshotsPdfAndSizeGuard() async throws {
        // 6a. GFM Pipe-Table lossless Markdown <-> HTML round-trip
        let simpleTableMd = "| 项目 | 数值 |\n| --- | --- |\n| CPU | 98% |\n| 内存 | 16 GB |"
        let simpleHtml = NoteCodec.markdownToHtml(simpleTableMd)
        XCTAssertEqual(
            simpleHtml,
            "<table><thead><tr><th>项目</th><th>数值</th></tr></thead><tbody><tr><td>CPU</td><td>98%</td></tr><tr><td>内存</td><td>16 GB</td></tr></tbody></table>"
        )
        XCTAssertEqual(NoteCodec.htmlToMarkdown(simpleHtml), simpleTableMd)

        // Escaped literal pipe, alignments, inline formatting & Windows backslash preservation
        let richTableMd = "| 命令 | 路径 | 占比 |\n| :--- | :---: | ---: |\n| **过滤** | C:\\work\\log.txt | `a \\| b` |\n| A \\| B | 正常 | 100% |"
        let richHtml = NoteCodec.markdownToHtml(richTableMd)
        XCTAssertTrue(richHtml.contains(#"<th align="left">命令</th>"#))
        XCTAssertTrue(richHtml.contains(#"<th align="center">路径</th>"#))
        XCTAssertTrue(richHtml.contains(#"<th align="right">占比</th>"#))
        XCTAssertTrue(richHtml.contains("<td><code>a | b</code></td>") || richHtml.contains(#"<td align="right"><code>a | b</code></td>"#))
        XCTAssertEqual(NoteCodec.htmlToMarkdown(richHtml), richTableMd)

        // Multi-line HTML cell (<br>) collapses to spaces cleanly, and compact |-| delimiter from OCR parses
        let brHtml = "<table><thead><tr><th>列A</th><th>列B</th></tr></thead><tbody><tr><td>第一行<br/>第二行</td><td>X | Y</td></tr></tbody></table>"
        let brMd = NoteCodec.htmlToMarkdown(brHtml)
        XCTAssertEqual(brMd, "| 列A | 列B |\n| --- | --- |\n| 第一行 第二行 | X \\| Y |")
        let compactOcrMd = "| 字段 | 结果 |\n| - | - |\n| 发票号 | 123456 |"
        let compactHtml = NoteCodec.markdownToHtml(compactOcrMd)
        XCTAssertEqual(compactHtml, "<table><thead><tr><th>字段</th><th>结果</th></tr></thead><tbody><tr><td>发票号</td><td>123456</td></tr></tbody></table>")

        // 6b. Long screenshot (`1179x8000`) preservation & aspect-ratio-aware bounds
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
        let normalImg = try makeSyntheticPng(width: 1200, height: 1600)
        XCTAssertFalse(OcrClient.isLongScreenshot(normalImg))

        let longPng = try makeSyntheticPng(width: 1179, height: 8000)
        XCTAssertTrue(OcrClient.isLongScreenshot(longPng))

        // Fast-path PNG preservation
        let vaultOut = try ImageTranscoder.normalizeForVault(longPng, preferredMime: "image/png")
        XCTAssertLessThanOrEqual(vaultOut.data.count, 6 * 1024 * 1024)
        let vaultDims = try XCTUnwrap(ImageTranscoder.orientedDimensions(of: vaultOut.data))
        XCTAssertEqual(vaultDims.width, 1179)
        XCTAssertEqual(vaultDims.height, 8000)

        // Forced full re-render (simulating HEIC long screenshot) must also preserve 1179x8000!
        let ocrReencoded = try ImageTranscoder.normalizeForOcr(longPng, preferredMime: "image/heic")
        XCTAssertEqual(ocrReencoded.mime, "image/jpeg")
        XCTAssertLessThanOrEqual(ocrReencoded.data.count, 8 * 1024 * 1024)
        let ocrDims = try XCTUnwrap(ImageTranscoder.orientedDimensions(of: ocrReencoded.data))
        XCTAssertEqual(ocrDims.width, 1179)
        XCTAssertEqual(ocrDims.height, 8000)

        // Wide ultra-long screenshot (`1800x9000`) caps shortEdge at 1440 (`1440x7200`) without crushing longEdge to 3840
        let wideLongPng = try makeSyntheticPng(width: 1800, height: 9000)
        let wideOut = try ImageTranscoder.normalizeForOcr(wideLongPng, preferredMime: "image/png")
        let wideDims = try XCTUnwrap(ImageTranscoder.orientedDimensions(of: wideOut.data))
        XCTAssertEqual(wideDims.width, 1440)
        XCTAssertEqual(wideDims.height, 7200)
        #endif

        // 6c. `application/pdf` untouched passthrough
        let samplePdf = Data("%PDF-1.7\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF\n".utf8)
        XCTAssertFalse(OcrClient.isLongScreenshot(samplePdf))
        let vaultPdf = try ImageTranscoder.normalizeForVault(samplePdf, preferredMime: "application/pdf")
        XCTAssertEqual(vaultPdf.mime, "application/pdf")
        XCTAssertEqual(vaultPdf.data, samplePdf)
        let ocrPdf = try ImageTranscoder.normalizeForOcr(samplePdf, preferredMime: "image/png")
        XCTAssertEqual(ocrPdf.mime, "application/pdf")
        XCTAssertEqual(ocrPdf.data, samplePdf)

        // 6d. 15 MiB OCR payload guard & serialized autoIndex queue
        let oversizedPdf = Data("%PDF-1.7\n".utf8) + Data(repeating: 0x30, count: OcrClient.maxUploadBytes)
        XCTAssertGreaterThan(oversizedPdf.count, OcrClient.maxUploadBytes)
        let testCfg = OcrConfig(mode: "custom", host: "127.0.0.1", port: 18620)
        let tooLargeRes = await OcrClient.recognize(
            imageBytes: oversizedPdf,
            mime: "application/pdf",
            config: testCfg,
            format: "markdown",
            timeout: 15.0
        )
        XCTAssertFalse(tooLargeRes.ok)
        XCTAssertEqual(tooLargeRes.code, "PAYLOAD_TOO_LARGE")
        XCTAssertEqual(tooLargeRes.error, "文件体积过大")

        async let q1 = OcrClient.enqueueAutoIndex(imageBytes: oversizedPdf, mime: "application/pdf", config: testCfg)
        async let q2 = OcrClient.enqueueAutoIndex(imageBytes: Data(), mime: "image/png", config: testCfg)
        let (r1, r2) = await (q1, q2)
        XCTAssertEqual(r1.code, "PAYLOAD_TOO_LARGE")
        XCTAssertEqual(r2.code, "INVALID_IMAGE")
    }

    // MARK: - 7. v2.0.0 Perspective Rectifier, Zhang–He Aspect, PDF Multi-Zone & Asset Replacement

    func testV200PerspectiveRectifierPdfZonesAndReplaceAsset() throws {
        // 7a. Zhang–He 2-VP true physical aspect-ratio recovery on 42° yaw + 18° pitch 16:9 classroom slide
        let imgW = 4000.0
        let imgH = 3000.0
        let f = 0.78 * imgW
        let yaw = 42.0 * .pi / 180.0
        let pitch = 18.0 * .pi / 180.0
        let cy = cos(yaw), sy = sin(yaw)
        let cp = cos(pitch), sp = sin(pitch)

        func project3D(_ X: Double, _ Y: Double) -> CGPoint {
            // Rotate around Y (yaw), then around X (pitch), translate to Z0 = 4.2m
            let x1 = X * cy
            let z1 = -X * sy
            let y2 = Y * cp - z1 * sp
            let z2 = Y * sp + z1 * cp + 4.2
            let px = (imgW * 0.5) + f * (x1 / z2)
            let py = (imgH * 0.5) + f * (y2 / z2)
            return CGPoint(x: px / imgW, y: py / imgH)
        }

        let skewed16x9 = NormalizedQuad(
            topLeft: project3D(-0.8, -0.45),
            topRight: project3D(0.8, -0.45),
            bottomRight: project3D(0.8, 0.45),
            bottomLeft: project3D(-0.8, 0.45)
        )
        XCTAssertTrue(skewed16x9.isConvex)
        let recoveredRatio = PerspectiveRectifier.estimatePhysicalAspectRatio(
            quad: skewed16x9,
            imageWidth: imgW,
            imageHeight: imgH
        )
        XCTAssertEqual(recoveredRatio, 16.0 / 9.0, accuracy: 0.025)

        // Bowtie / self-intersecting quad must fail convexity and reject rectify
        let bowtie = NormalizedQuad(
            topLeft: CGPoint(x: 0.1, y: 0.1),
            topRight: CGPoint(x: 0.9, y: 0.9),
            bottomRight: CGPoint(x: 0.1, y: 0.9),
            bottomLeft: CGPoint(x: 0.9, y: 0.1)
        )
        XCTAssertFalse(bowtie.isConvex)

        // 7b. Vision detectQuad + CoreImage rectify + 90° clockwise turn + continuous-tone enhance
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
        let slidePng = try makeSyntheticPng(width: 2000, height: 1500)
        XCTAssertThrowsError(try PerspectiveRectifier.rectify(imageData: slidePng, quad: bowtie))

        let detectedQuad = PerspectiveRectifier.detectQuad(imageData: slidePng)
        XCTAssertTrue(detectedQuad.isConvex)

        let warpedJpeg = try PerspectiveRectifier.rectify(
            imageData: slidePng,
            quad: skewed16x9,
            quarterTurnsClockwise: 0,
            aspectPreset: .auto,
            enhance: true,
            maxOutputEdge: 3808
        )
        XCTAssertFalse(warpedJpeg.isEmpty)
        let warpedDims = try XCTUnwrap(ImageTranscoder.orientedDimensions(of: warpedJpeg))
        XCTAssertLessThanOrEqual(max(warpedDims.width, warpedDims.height), 3808)
        XCTAssertEqual(Double(warpedDims.width) / Double(warpedDims.height), 16.0 / 9.0, accuracy: 0.03)

        let rotatedJpeg = try PerspectiveRectifier.rectify(
            imageData: slidePng,
            quad: .defaultInset,
            quarterTurnsClockwise: 1,
            aspectPreset: .ratio16x9,
            enhance: false,
            maxOutputEdge: 1600
        )
        let rotDims = try XCTUnwrap(ImageTranscoder.orientedDimensions(of: rotatedJpeg))
        XCTAssertEqual(rotDims.width, 1600)
        XCTAssertEqual(rotDims.height, 900)
        #endif

        // 7c. Page range parser, horizontal gutter mirror, OHP-v1 unreserved query & PDFKit sub-PDF slicing
        XCTAssertEqual(try PdfZoneProcessor.parsePageSelection("", totalPages: 4), [1, 2, 3, 4])
        XCTAssertEqual(try PdfZoneProcessor.parsePageSelection("全部", totalPages: 3), [1, 2, 3])
        XCTAssertEqual(try PdfZoneProcessor.parsePageSelection("2-4，8, 11~12", totalPages: 15), [2, 3, 4, 8, 11, 12])
        XCTAssertEqual(PdfZoneProcessor.formatPageMap([2, 3, 4, 8, 11, 12]), "2-4_8_11-12")
        XCTAssertThrowsError(try PdfZoneProcessor.parsePageSelection("0-2", totalPages: 10))
        XCTAssertThrowsError(try PdfZoneProcessor.parsePageSelection("6-3", totalPages: 10))
        XCTAssertThrowsError(try PdfZoneProcessor.parsePageSelection("1-11", totalPages: 10))

        let oddRect = NormalizedRect(x: 0.08, y: 0.10, width: 0.80, height: 0.78)
        let evenRect = oddRect.mirroredHorizontally()
        XCTAssertEqual(evenRect.x, 0.12, accuracy: 1e-6)
        XCTAssertEqual(evenRect.mirroredHorizontally().x, 0.08, accuracy: 1e-6)

        let queryPath = OcrClient.buildZonesQueryPath(
            format: "json",
            includeMarkdown: true,
            pagesSpec: "1-10",
            pageMapSpec: "2-11",
            main: .defaultMain,
            header: .defaultHeader,
            footer: .defaultFooter,
            mirrorEven: true
        )
        XCTAssertNotNil(URL(string: "http://127.0.0.1:18620\(queryPath)"))
        XCTAssertFalse(queryPath.contains("%"))
        XCTAssertTrue(queryPath.contains("page_map=2-11"))
        XCTAssertTrue(queryPath.contains("z_main=0.0500_0.0900_0.9000_0.8100"))
        XCTAssertTrue(queryPath.contains("mirror=1"))

        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        if let pdfConsumer = CGDataConsumer(data: pdfData as CFMutableData),
           let pdfCtx = CGContext(consumer: pdfConsumer, mediaBox: &mediaBox, nil) {
            for i in 1...3 {
                pdfCtx.beginPDFPage(nil)
                pdfCtx.setFillColor(red: 0.1 * CGFloat(i), green: 0.2, blue: 0.3, alpha: 1.0)
                pdfCtx.fill(CGRect(x: 40, y: 40, width: 200, height: 60))
                pdfCtx.endPDFPage()
            }
            pdfCtx.closePDF()
        }
        let fullDoc = try XCTUnwrap(PDFDocument(data: pdfData as Data))
        XCTAssertEqual(fullDoc.pageCount, 3)
        let slicedBytes = try XCTUnwrap(PdfZoneProcessor.buildSubPdfData(from: fullDoc, oneBasedPages: [2, 3]))
        let slicedDoc = try XCTUnwrap(PDFDocument(data: slicedBytes))
        XCTAssertEqual(slicedDoc.pageCount, 2)

        // 7d. Cross-batch stitching (CJK + Latin hyphen), header [P1-20] dedup & bare page-number filtering
        let seg1 = PdfZoneProcessor.BatchSegment(
            firstOrigPage: 1,
            lastOrigPage: 10,
            main: ZoneTextPair(text: "传输控制协议在拥塞窗口增长过快时会触发慢启"),
            headerText: "[P1-10] 第三章 传输层",
            footerText: "[P3] ① 参见 RFC 9293\n[P4] - 4 -"
        )
        let seg2 = PdfZoneProcessor.BatchSegment(
            firstOrigPage: 11,
            lastOrigPage: 20,
            main: ZoneTextPair(text: "动阈值减半机制。随后进入拥塞避免阶段，支持 trans-"),
            headerText: "[P11-20] 第三章 传输层 20",
            footerText: "第 12 页"
        )
        let seg3 = PdfZoneProcessor.BatchSegment(
            firstOrigPage: 21,
            lastOrigPage: 21,
            main: ZoneTextPair(text: "mission reliability across lossy links."),
            headerText: "[P21] 第四章 网络层",
            footerText: ""
        )
        let segJump = PdfZoneProcessor.BatchSegment(
            firstOrigPage: 25,
            lastOrigPage: 26,
            main: ZoneTextPair(text: "跳页后的独立段落"),
            headerText: "",
            footerText: ""
        )
        let stitched = PdfZoneProcessor.mergeBatchSegments([seg1, seg2, seg3, segJump], processedPages: 23)
        XCTAssertTrue(stitched.ok)
        XCTAssertTrue(stitched.main.text.contains("触发慢启动阈值减半机制。"))
        XCTAssertTrue(stitched.main.text.contains("支持 transmission reliability"))
        XCTAssertTrue(stitched.main.text.hasSuffix("\n\n跳页后的独立段落"))
        XCTAssertEqual(stitched.header.text, "[P1-20] 第三章 传输层\n[P21] 第四章 网络层")
        XCTAssertEqual(stitched.footer.text, "[P3] ① 参见 RFC 9293")
        XCTAssertTrue(stitched.merged.text.hasPrefix("> 第三章 传输层（P1-20）\n> 第四章 网络层（P21）"))
        XCTAssertTrue(stitched.merged.text.hasSuffix("---\n\n[P3] ① 参见 RFC 9293"))

        // Preserve English "Chapter 3" vs "Chapter 4" without collapsing chapter numbers!
        let chSeg1 = PdfZoneProcessor.BatchSegment(firstOrigPage: 1, lastOrigPage: 3, main: ZoneTextPair(text: "A."), headerText: "[P1-3] Chapter 3")
        let chSeg2 = PdfZoneProcessor.BatchSegment(firstOrigPage: 4, lastOrigPage: 6, main: ZoneTextPair(text: "B."), headerText: "[P4-6] Chapter 4")
        let chMerged = PdfZoneProcessor.mergeBatchSegments([chSeg1, chSeg2], processedPages: 6)
        XCTAssertEqual(chMerged.header.text, "[P1-3] Chapter 3\n[P4-6] Chapter 4")

        // Parse per-page `zones.*.pages` from ocr-hub v0.6.0 & ensure blank boundary page 10 prevents false stitch P9->P11!
        let sampleV06Json = #"{"text":"p9","markdown":"p9","zones":{"main":{"text":"p9","markdown":"p9","pages":[{"page":9,"text":"半截未完待续","markdown":"半截未完待续"},{"page":10,"text":"","markdown":""}]},"header":{"text":"[P9] 第三章","pages":[{"page":9,"text":"第三章 9"}]},"footer":{"text":"","pages":[]},"merged":{"text":"p9","markdown":"p9"}}}"#
        let parsedBatch1 = OcrClient.parseZonesResponseJSON(sampleV06Json)
        XCTAssertEqual(parsedBatch1.pages.count, 2)
        XCTAssertEqual(parsedBatch1.pages[0].page, 9)
        XCTAssertEqual(parsedBatch1.pages[1].page, 10)
        XCTAssertEqual(parsedBatch1.pages[1].main.text, "")

        let blankBoundarySegs: [PdfZoneProcessor.BatchSegment] = parsedBatch1.pages.map {
            PdfZoneProcessor.BatchSegment(firstOrigPage: $0.page, lastOrigPage: $0.page, main: $0.main, headerText: $0.headerText, footerText: $0.footerText)
        } + [
            PdfZoneProcessor.BatchSegment(firstOrigPage: 11, lastOrigPage: 11, main: ZoneTextPair(text: "下页新起内容"), headerText: "第三章 11")
        ]
        let blankMerged = PdfZoneProcessor.mergeBatchSegments(blankBoundarySegs, processedPages: 3)
        XCTAssertEqual(blankMerged.main.text, "半截未完待续\n\n下页新起内容")
        XCTAssertEqual(blankMerged.header.text, "[P9] 第三章\n[P11] 第三章")

        // 7e. VaultManager.replaceNoteAsset immutable SHA-256 replacement + history + ocrAssetIds
        let vaultDir = try makeTempDir("replace-asset-v200")
        defer { try? FileManager.default.removeItem(at: vaultDir) }
        let vault = VaultManager(dataDir: vaultDir)
        _ = try vault.initVault(mode: "local")

        let root = try loadGoldenVectors()
        let rawPngB64 = root["rnvtEnvelopes"]!["cases"]![2]!["rawImageBase64"]!.stringValue!
        let oldRaw = try VaultCrypto.b64Decode(rawPngB64)
        let oldSaved = try vault.saveAsset(rawBytes: oldRaw, mime: "image/png", transcodeIfNeeded: false)

        let note = try vault.createNote(
            type: "text",
            title: "课堂板书",
            content: [
                "markdown": .string("前文\n![图片](asset://\(oldSaved.assetId))\n后文"),
                "html": .string("<p>前文</p><figure data-asset-id=\"\(oldSaved.assetId)\"><img data-asset-id=\"\(oldSaved.assetId)\" /></figure><p>后文</p>"),
                "embeds": .array([
                    .object(["assetId": .string(oldSaved.assetId), "mime": .string("image/png"), "name": .string("image")])
                ]),
            ]
        )

        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(UniformTypeIdentifiers)
        let newRaw = try makeSyntheticPng(width: 320, height: 240)
        #else
        let newRaw = oldRaw + Data([0x00])
        #endif

        let replaced = try vault.replaceNoteAsset(
            noteId: note.id,
            oldAssetId: oldSaved.assetId,
            newRawBytes: newRaw,
            mime: "image/png",
            markOcrIndexed: true
        )
        XCTAssertNotEqual(replaced.newAssetId, oldSaved.assetId)
        XCTAssertTrue(replaced.note.content["markdown"]?.stringValue?.contains("asset://\(replaced.newAssetId)") == true)
        XCTAssertFalse(replaced.note.content["markdown"]?.stringValue?.contains(oldSaved.assetId) == true)
        XCTAssertTrue(replaced.note.content["html"]?.stringValue?.contains(replaced.newAssetId) == true)
        XCTAssertEqual(replaced.note.content["embeds"]?.arrayValue?.first?["assetId"]?.stringValue, replaced.newAssetId)
        XCTAssertTrue(replaced.note.syncMeta.ocrAssetIds.contains(replaced.newAssetId))
        XCTAssertGreaterThanOrEqual(replaced.note.syncMeta.rev, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.assetsDir.appendingPathComponent("\(oldSaved.assetId).rna").path))
        XCTAssertFalse((try vault.listNoteHistory(noteId: note.id)).isEmpty)
    }

    // MARK: - 8. v2.1.0 Trash 30-Day Auto-Purge, Rename Sync, 7-Day Prune & Version Preview

    func testV210TrashPurgeDeviceRenameInactivePruneAndHistoryPreview() async throws {
        let vaultDir = try makeTempDir("v210-suite")
        let restoreDir = try makeTempDir("v210-restore")
        defer {
            try? FileManager.default.removeItem(at: vaultDir)
            try? FileManager.default.removeItem(at: restoreDir)
        }

        let vault = VaultManager(dataDir: vaultDir)
        _ = try vault.initVault(mode: "local")

        // 8a. Trash `trashedAt` lifecycle, content-hash invariance, `.rnbak` round-trip & 30-day purge + orphan asset GC
        let orphanAsset = try vault.saveAsset(rawBytes: Data("exclusive-trash-asset".utf8), mime: "image/png", transcodeIfNeeded: false)
        let sharedAsset = try vault.saveAsset(rawBytes: Data("shared-keep-asset".utf8), mime: "image/png", transcodeIfNeeded: false)

        let activeKeep = try vault.createNote(
            type: "text",
            title: "保留笔记",
            content: [
                "markdown": .string("![图](asset://\(sharedAsset.assetId))"),
                "html": .string("<p><img data-asset-id=\"\(sharedAsset.assetId)\" /></p>"),
                "embeds": .array([.object(["assetId": .string(sharedAsset.assetId), "mime": .string("image/png"), "name": .string("keep")])]),
            ]
        )

        let doomed = try vault.createNote(
            type: "text",
            title: "待清理笔记",
            tags: ["临时"],
            content: [
                "markdown": .string("![图](asset://\(orphanAsset.assetId))\n![共](asset://\(sharedAsset.assetId))"),
                "html": .string("<p><img data-asset-id=\"\(orphanAsset.assetId)\" /><img data-asset-id=\"\(sharedAsset.assetId)\" /></p>"),
                "embeds": .array([]),
            ]
        )
        let hashBeforeTrash = NoteCodec.computeNoteContentHash(doomed)

        try vault.deleteNote(noteId: doomed.id, permanent: false)
        let trashedNote = try vault.getNote(noteId: doomed.id)
        XCTAssertTrue(trashedNote.trashed)
        XCTAssertNotNil(trashedNote.trashedAt)
        XCTAssertEqual(NoteCodec.computeNoteContentHash(trashedNote), hashBeforeTrash)

        let backupBlob = try vault.exportBackupData()
        let restoredVault = VaultManager(dataDir: restoreDir)
        _ = try restoredVault.restoreBackupData(backupBlob)
        let roundTrippedTrash = try restoredVault.getNote(noteId: doomed.id)
        XCTAssertEqual(roundTrippedTrash.trashedAt, trashedNote.trashedAt)

        // Restore clears `trashedAt`, then re-trash to test legacy missing-trashedAt backfill + 30d window
        let untrashedSummary = try vault.restoreNote(noteId: doomed.id)
        XCTAssertFalse(untrashedSummary.trashed)
        XCTAssertNil(untrashedSummary.trashedAt)
        XCTAssertNil(try vault.getNote(noteId: doomed.id).trashedAt)

        // Simulate a legacy v2.0 soft-deleted note with `trashed = true` and `trashedAt = nil` via JSON round-trip
        let legacyJson = try JSONValue.parseJSONString(
            #"{"schemaVersion":2,"id":"legacy-trash-1","type":"text","title":"旧版回收站","tags":[],"pinned":false,"favorite":false,"trashed":true,"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-02T00:00:00Z","sortOrder":0,"content":{"html":"<p>old</p>","markdown":"old","embeds":[]}}"#
        )
        let legacyDecoded = try Note.fromJSONValue(legacyJson)
        XCTAssertTrue(legacyDecoded.trashed)
        XCTAssertNil(legacyDecoded.trashedAt)

        try vault.deleteNote(noteId: doomed.id, permanent: false)
        let t0Epoch = try XCTUnwrap(NoteCodec.parseIsoEpoch(try vault.getNote(noteId: doomed.id).trashedAt))
        let t0 = Date(timeIntervalSince1970: TimeInterval(t0Epoch))

        // Clock rollback (`now < trashedAt`) and `< 30d` must never delete
        XCTAssertEqual(try vault.purgeExpiredTrash(retentionDays: 30, now: t0.addingTimeInterval(-86_400)), 0)
        XCTAssertEqual(try vault.purgeExpiredTrash(retentionDays: 30, now: t0.addingTimeInterval(29 * 86_400)), 0)

        // At `30d + 5s`, `doomed` is purged and its exclusive `orphanAsset` is GC'd while `sharedAsset` remains
        XCTAssertEqual(try vault.purgeExpiredTrash(retentionDays: 30, now: t0.addingTimeInterval(30 * 86_400 + 5)), 1)
        XCTAssertThrowsError(try vault.getNote(noteId: doomed.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.assetsDir.appendingPathComponent("\(orphanAsset.assetId).rna").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.assetsDir.appendingPathComponent("\(sharedAsset.assetId).rna").path))

        // 8b. Legacy `PersistedVaultSyncState` decode, `runnote.profile.v1` rename sync & 7-day inactive auto-prune
        let legacySyncJson = Data(#"{"version":1,"relayMode":"builtin","customRelayUri":"","masterSeedB64u":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","localLabel":"iPhone","replayWatermarkTs":0,"pendingTokenDeletes":[],"relays":{},"devices":{},"seenMsgs":{},"sealedManifestCache":{},"sealedCheckpoints":{}}"#.utf8)
        let legacySyncState = try JSONDecoder().decode(PersistedVaultSyncState.self, from: legacySyncJson)
        XCTAssertEqual(legacySyncState.localLabel, "iPhone")
        XCTAssertFalse(legacySyncState.transferActivityMigrated)
        XCTAssertTrue(legacySyncState.deviceLastTransferAt.isEmpty)

        let renameParcel = NoteParcelCodec.encodeDeviceRenameParcel(
            deviceId: "00112233445566778899aabbccddeeff",
            label: "办公室 Mac",
            platform: "macos",
            updatedAt: 1_765_000_100
        )
        XCTAssertEqual(renameParcel.schema, "runnote.profile.v1")
        XCTAssertTrue(renameParcel.blobs.isEmpty)
        XCTAssertTrue(NoteParcelCodec.isProfileControlSchema("runnote.profile.v1"))
        XCTAssertFalse(NoteParcelCodec.isProfileControlSchema("runnote.note.v2"))

        let ks = VaultSyncKeyStore(vault: vault)
        let stalePeerId = "11111111111111111111111111111111"
        let freshPeerId = "22222222222222222222222222222222"
        let baseTs: Int64 = 1_765_000_000

        try await ks.putDevice(DeviceCard(
            deviceId: stalePeerId,
            label: "旧电脑名",
            platform: "windows",
            signPk: "s1",
            kemPk: "k1",
            issuedAt: baseTs,
            cardSig: "sig1",
            pairedAt: baseTs - 20 * 86_400
        ))
        try await ks.putDevice(DeviceCard(
            deviceId: freshPeerId,
            label: "新手机",
            platform: "android",
            signPk: "s2",
            kemPk: "k2",
            issuedAt: baseTs,
            cardSig: "sig2",
            pairedAt: baseTs
        ))

        _ = try vault.recordNoteSynced(
            noteId: activeKeep.id,
            peerId: stalePeerId,
            peerLabel: "旧电脑名",
            peerPlatform: "windows",
            autoPush: true
        )

        // Upgrade migration protects existing paired devices starting at `baseTs`
        try await ks.ensureTransferActivityMigrated(fallbackSyncEpochs: [:], nowSec: baseTs)
        let immCandidates = try await ks.getInactiveDeviceCandidates(nowSec: baseTs + 86_400, maxIdleSec: SyncBridge.inactiveDeviceRetentionSec)
        XCTAssertTrue(immCandidates.isEmpty)

        // Ordered peer rename updates both `VaultSyncKeyStore` and `Note.syncMeta.peers`, rejecting stale timestamps
        let changed1 = try await ks.updatePeerLabelIfNewer(deviceId: stalePeerId, newLabel: "书房台式机", platform: "windows", msgTs: baseTs + 50)
        XCTAssertTrue(changed1)
        _ = try vault.updatePeerDeviceLabel(peerId: stalePeerId, label: "书房台式机", platform: "windows")
        XCTAssertEqual(try vault.getNote(noteId: activeKeep.id).syncMeta.peers[stalePeerId]?.label, "书房台式机")

        let staleRejected = try await ks.updatePeerLabelIfNewer(deviceId: stalePeerId, newLabel: "过期旧包名", platform: "windows", msgTs: baseTs + 10)
        XCTAssertFalse(staleRejected)
        let currentStaleDev = try await ks.getDevice(stalePeerId)
        XCTAssertEqual(currentStaleDev?.label, "书房台式机")

        // Record transfer only on `freshPeerId` at day +4; at day +8, `stalePeerId` is >= 7d idle while `freshPeerId` is 4d idle
        try await ks.recordDeviceTransfer(deviceId: freshPeerId, at: baseTs + 4 * 86_400)
        // Clock rollback guard
        let rollbackCands = try await ks.getInactiveDeviceCandidates(nowSec: baseTs - 100, maxIdleSec: SyncBridge.inactiveDeviceRetentionSec)
        XCTAssertTrue(rollbackCands.isEmpty)

        let bridge = SyncBridge(vault: vault)

        // Spoofed `deviceId != sender.deviceId` or unknown `op` on `runnote.profile.v1` must not overwrite label,
        // and `NoteParcelCodec.importReceivedParcel` must return `nil` on control parcels!
        let spoofedManifest = Manifest(
            msgId: "0123456789abcdef0123456789abcdef",
            appId: "com.yellowdking.runnote",
            schema: "runnote.profile.v1",
            createdAt: baseTs + 200,
            sender: SenderInfo(deviceId: stalePeerId, label: "伪造名称", platform: "windows"),
            inlinePayload: [
                "op": .string("device_rename"),
                "deviceId": .string(freshPeerId),
                "label": .string("伪造名称"),
                "platform": .string("windows"),
                "updatedAt": .int(baseTs + 200),
            ],
            blobs: []
        )
        let wasCtrl = await bridge.applyAuthenticatedManifestMeta(manifest: spoofedManifest, client: nil, silentBurnItemId: nil)
        XCTAssertTrue(wasCtrl)
        let afterSpoofCheck = await bridge.listDevices(pruneBeforeListing: false)
        XCTAssertEqual(afterSpoofCheck.first(where: { $0.deviceId == stalePeerId })?.label, "书房台式机")
        XCTAssertNil(try NoteParcelCodec.importReceivedParcel(ReceivedParcel(manifest: spoofedManifest), into: vault))

        let validCtrlManifest = Manifest(
            msgId: "fedcba9876543210fedcba9876543210",
            appId: "com.yellowdking.runnote",
            schema: "runnote.profile.v1",
            createdAt: baseTs + 300,
            sender: SenderInfo(deviceId: stalePeerId, label: "书房主力机", platform: "windows"),
            inlinePayload: [
                "op": .string("device_rename"),
                "deviceId": .string(stalePeerId),
                "label": .string("书房主力机"),
                "platform": .string("windows"),
                "updatedAt": .int(baseTs + 300),
            ],
            blobs: []
        )
        let wasCtrlValid = await bridge.applyAuthenticatedManifestMeta(manifest: validCtrlManifest, client: nil, silentBurnItemId: nil)
        XCTAssertTrue(wasCtrlValid)
        let remainingCheck = await bridge.listDevices(pruneBeforeListing: false)
        XCTAssertEqual(remainingCheck.first(where: { $0.deviceId == stalePeerId })?.label, "书房主力机")
        XCTAssertEqual(try vault.getNote(noteId: activeKeep.id).syncMeta.peers[stalePeerId]?.label, "书房主力机")

        let prunedPeers = await bridge.pruneInactiveDevices(
            force: true,
            now: Date(timeIntervalSince1970: TimeInterval(baseTs + 8 * 86_400))
        )
        XCTAssertEqual(prunedPeers, 1)
        let remainingDevices = await bridge.listDevices(pruneBeforeListing: false)
        XCTAssertEqual(remainingDevices.map(\.deviceId), [freshPeerId])
        XCTAssertEqual(try vault.getNote(noteId: activeKeep.id).syncMeta.peers[stalePeerId]?.autoPush, false)

        // 8c. Version history full read-only snapshot retrieval + pre-restore `"恢复前"` snapshot + rev increment
        let snap1 = try vault.createNoteSnapshot(noteId: activeKeep.id, label: "初稿")
        var editedKeep = try vault.getNote(noteId: activeKeep.id)
        editedKeep.title = "修改后标题"
        editedKeep.content["markdown"] = .string("修改后正文")
        editedKeep.content["html"] = .string("<p>修改后正文</p>")
        _ = try vault.saveNote(editedKeep)
        let revBeforeRestore = try vault.getNote(noteId: activeKeep.id).syncMeta.rev

        let previewRec = try vault.getNoteVersion(noteId: activeKeep.id, versionId: snap1.versionId)
        XCTAssertEqual(previewRec.note.title, "保留笔记")
        XCTAssertTrue(previewRec.note.content["markdown"]?.stringValue?.contains(sharedAsset.assetId) == true)

        let restoredNote = try vault.restoreNoteVersion(noteId: activeKeep.id, versionId: snap1.versionId)
        XCTAssertEqual(restoredNote.title, "保留笔记")
        XCTAssertGreaterThan(restoredNote.syncMeta.rev, revBeforeRestore)
        let historyAfter = try vault.listNoteHistory(noteId: activeKeep.id)
        XCTAssertTrue(historyAfter.contains(where: { $0.label == "恢复前" }))

        // 8d. `ReceiveOptions.onManifestReady` compile & callback signature check
        let recvOpts = ReceiveOptions(
            onSASDisplay: { _ in },
            onSASConfirm: { _ in true },
            onManifestReady: { _ in },
            appId: "com.yellowdking.runnote",
            autoAck: true
        )
        XCTAssertEqual(recvOpts.appId, "com.yellowdking.runnote")
        XCTAssertNotNil(recvOpts.onManifestReady)
    }

    // MARK: - 9. v2.1.1 SyncToolSDK v0.5.0 KeyStore (`listAllDevices`, `O(1)` `markSeenMsgId`) & OcrClient v0.7.0 Hardening

    func testV211SyncToolV050AndOcrClientV070Hardening() async throws {
        let vaultDir = try makeTempDir("v211-vault")
        defer { try? FileManager.default.removeItem(at: vaultDir) }

        let vault = VaultManager(dataDir: vaultDir)
        _ = try vault.initVault(mode: "local")
        let ks = VaultSyncKeyStore(vault: vault)

        // 9a. `listAllDevices()` returns all devices (including `revoked == true`) sorted by `deviceId`,
        // while `listDevices()` returns only `!revoked`.
        let devC = "cccccccccccccccccccccccccccccccc"
        let devA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let devB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        try await ks.putDevice(DeviceCard(deviceId: devC, label: "C", platform: "windows", signPk: "sc", kemPk: "kc", issuedAt: 100, cardSig: "sigc", pairedAt: 30, revoked: false))
        try await ks.putDevice(DeviceCard(deviceId: devA, label: "A", platform: "macos", signPk: "sa", kemPk: "ka", issuedAt: 100, cardSig: "siga", pairedAt: 10, revoked: false))
        try await ks.putDevice(DeviceCard(deviceId: devB, label: "B", platform: "android", signPk: "sb", kemPk: "kb", issuedAt: 100, cardSig: "sigb", pairedAt: 20, revoked: true))

        let allDevs = try await ks.listAllDevices()
        let activeDevs = try await ks.listDevices()
        XCTAssertEqual(allDevs.map(\.deviceId), [devA, devB, devC])
        XCTAssertEqual(activeDevs.map(\.deviceId), [devA, devC])

        // 9b. `markSeenMsgId` / `markSeenMsgIdInternal` amortized `O(1)` `minSeenAtCache` & `defaultSeenMsgMaxEntries`
        XCTAssertEqual(defaultSeenMsgMaxEntries, 65_536)
        let nowBase: Int64 = 1_765_500_000

        // Seed 8 fresh entries (`minEntries: 4, maxEntries: 8`)
        for idx in 1...8 {
            let mid = String(format: "%032x", idx)
            try await ks.markSeenMsgIdInternal(
                mid,
                createdAt: nowBase + Int64(idx * 10),
                seenAt: nowBase + Int64(idx * 100),
                nowSec: nowBase + 1_000,
                minEntries: 4,
                maxEntries: 8,
                persistToDisk: false
            )
        }
        let st8 = try await ks.debugSeenMsgState()
        XCTAssertEqual(st8.count, 8)
        XCTAssertEqual(st8.minSeenAtCache, nowBase + 100)

        // Updating the current minimum entry to a newer `seenAt` invalidates and recomputes `minSeenAtCache`
        try await ks.markSeenMsgIdInternal(
            String(format: "%032x", 1),
            createdAt: nowBase + 10,
            seenAt: nowBase + 950,
            nowSec: nowBase + 1_000,
            minEntries: 4,
            maxEntries: 8,
            persistToDisk: false
        )
        let stRecomputed = try await ks.debugSeenMsgState()
        XCTAssertEqual(stRecomputed.count, 8)
        XCTAssertEqual(stRecomputed.minSeenAtCache, nowBase + 200)

        // Inserting a 9th fresh entry (`overMax == 1`) triggers O(1) single-victim eviction of idx=2 (`seenAt = nowBase + 200`, `createdAt = nowBase + 20`)
        try await ks.markSeenMsgIdInternal(
            String(format: "%032x", 9),
            createdAt: nowBase + 90,
            seenAt: nowBase + 900,
            nowSec: nowBase + 1_000,
            minEntries: 4,
            maxEntries: 8,
            persistToDisk: true
        )
        let stAfterSingleEvict = try await ks.debugSeenMsgState()
        XCTAssertEqual(stAfterSingleEvict.count, 8)
        XCTAssertEqual(stAfterSingleEvict.minSeenAtCache, nowBase + 300)
        XCTAssertEqual(stAfterSingleEvict.watermark, nowBase + 20)
        let seen2 = try await ks.hasSeenMsgId(String(format: "%032x", 2))
        let seen9 = try await ks.hasSeenMsgId(String(format: "%032x", 9))
        XCTAssertFalse(seen2)
        XCTAssertTrue(seen9)

        // Advancing clock past 30d retention evicts expired entries down to `minEntries` (4)
        let farFuture = nowBase + 31 * 86_400
        try await ks.markSeenMsgIdInternal(
            String(format: "%032x", 10),
            createdAt: farFuture,
            seenAt: farFuture,
            nowSec: farFuture,
            minEntries: 4,
            maxEntries: 8,
            persistToDisk: true
        )
        let stAfterTtl = try await ks.debugSeenMsgState()
        XCTAssertEqual(stAfterTtl.count, 4)
        XCTAssertGreaterThanOrEqual(stAfterTtl.watermark, nowBase + 50)

        // 9c. `OcrClient` v0.7.0 hardening: adaptive margin, dual-clock freshness, single-flight coalescing,
        // `X-OCR-Server-Time` fallback, `3xx`/`64 MiB` guards, and FastAPI `422` `loc: msg` formatting
        XCTAssertEqual(OcrClient.maxResponseBytes, 64 * 1024 * 1024)
        XCTAssertEqual(OcrClient.computeRefreshMargin(expiresIn: 10.0), 5.0, accuracy: 0.001)
        XCTAssertEqual(OcrClient.computeRefreshMargin(expiresIn: 100.0), 20.0, accuracy: 0.001)
        XCTAssertEqual(OcrClient.computeRefreshMargin(expiresIn: 600.0), 60.0, accuracy: 0.001)

        let mono0: TimeInterval = 1_000.0
        let wall0: TimeInterval = 1_765_500_000.0
        let sess = OcrClient.CachedSession(
            ticket: "tkt-1",
            sessionKey: "sk-1",
            expiresAtUptime: mono0 + 600.0,
            expiresAtWall: wall0 + 600.0,
            refreshMarginSec: 60.0,
            clockOffsetSec: 0.0
        )
        XCTAssertTrue(OcrClient.isSessionFresh(sess, failedTicket: nil, nowUptime: mono0 + 100.0, nowWall: wall0 + 100.0))
        XCTAssertFalse(OcrClient.isSessionFresh(sess, failedTicket: "tkt-1", nowUptime: mono0 + 10.0, nowWall: wall0 + 10.0))
        XCTAssertTrue(OcrClient.isSessionFresh(sess, failedTicket: "tkt-old", nowUptime: mono0 + 10.0, nowWall: wall0 + 10.0))
        // Simulated background deep sleep: monotonic uptime barely advanced (+5s), wall clock advanced +550s -> stale!
        XCTAssertFalse(OcrClient.isSessionFresh(sess, failedTicket: nil, nowUptime: mono0 + 5.0, nowWall: wall0 + 550.0))

        // Single-flight handshake coalescing + `failedTicket` race protection
        let counter = TestHandshakeCounter()
        let testStore = OcrClient.SessionStore()
        let coordinator = OcrClient.HandshakeCoordinator()
        let testEp = try OcrClient.parseEndpoint(hostOrUrl: "127.0.0.1", port: 18620)

        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let s = try await coordinator.ensureSession(
                        endpoint: testEp,
                        failedTicket: nil,
                        force: false,
                        timeout: 5.0,
                        store: testStore
                    ) { ep, _ in
                        let idx = await counter.next()
                        try await Task.sleep(nanoseconds: 25_000_000)
                        let nowM = ProcessInfo.processInfo.systemUptime
                        let nowW = Date().timeIntervalSince1970
                        let minted = OcrClient.CachedSession(
                            ticket: "coalesced-\(idx)",
                            sessionKey: "sk-\(idx)",
                            expiresAtUptime: nowM + 600.0,
                            expiresAtWall: nowW + 600.0,
                            refreshMarginSec: 60.0,
                            clockOffsetSec: 0.0
                        )
                        testStore.put(baseUrl: ep.baseUrl, session: minted)
                        return minted
                    }
                    return s.ticket
                }
            }
            for try await tkt in group {
                XCTAssertEqual(tkt, "coalesced-1")
            }
        }
        let firstCount = await counter.value()
        XCTAssertEqual(firstCount, 1)

        // When a sibling already rotated ticket to `coalesced-2`, retrying with `failedTicket: "coalesced-1"` reuses `coalesced-2` without extra handshake
        let rotated = OcrClient.CachedSession(
            ticket: "coalesced-2",
            sessionKey: "sk-2",
            expiresAtUptime: ProcessInfo.processInfo.systemUptime + 600.0,
            expiresAtWall: Date().timeIntervalSince1970 + 600.0,
            refreshMarginSec: 60.0,
            clockOffsetSec: 3.5
        )
        testStore.put(baseUrl: testEp.baseUrl, session: rotated)
        let reusedAfterSibling = try await coordinator.ensureSession(
            endpoint: testEp,
            failedTicket: "coalesced-1",
            force: false,
            timeout: 5.0,
            store: testStore
        ) { _, _ in
            _ = await counter.next()
            throw URLError(.cannotConnectToHost)
        }
        let secondCount = await counter.value()
        XCTAssertEqual(reusedAfterSibling.ticket, "coalesced-2")
        XCTAssertEqual(secondCount, 1)

        // `X-OCR-Server-Time` header fallback & JSON body extraction
        let bodyTime = OcrClient.extractServerTime(body: Data(#"{"server_time":1765500123.5}"#.utf8), headerValue: "1765500999")
        XCTAssertEqual(bodyTime ?? 0, 1_765_500_123.5, accuracy: 0.01)
        let hdrFallback = OcrClient.extractServerTime(body: Data(#"{"detail":"unauthorized"}"#.utf8), headerValue: " 1765500456.25 ")
        XCTAssertEqual(hdrFallback ?? 0, 1_765_500_456.25, accuracy: 0.01)
        XCTAssertNil(OcrClient.extractServerTime(body: Data(), headerValue: "invalid"))

        // Request path normalization & FastAPI 422 `detail` array formatting + built-in host redaction
        XCTAssertEqual(OcrClient.normalizeRequestPath("v1/ocr?format=text&model=a b#frag"), "/v1/ocr?format=text&model=a%20b")
        XCTAssertEqual(OcrClient.normalizeRequestPath("/v1/models?#anchor"), "/v1/models")

        let builtinHost = OcrClient.unsealBuiltinEndpoint().host
        let err422Raw = Data(#"{"detail":[{"loc":["query","roi"],"msg":"invalid roi box"},{"loc":["body",0],"msg":"upstream \#(builtinHost) rejected"}]}"#.utf8)
        let mapped422 = OcrClient.mapHttpError(422, body: err422Raw)
        XCTAssertEqual(mapped422.code, "BAD_REQUEST")
        XCTAssertTrue(mapped422.error.contains("query.roi: invalid roi box"))
        XCTAssertTrue(mapped422.error.contains("body.0:"))
        XCTAssertFalse(mapped422.error.contains(builtinHost))

        XCTAssertEqual(OcrClient.mapNetworkError(OcrClient.OhpRedirectBlockedError(statusCode: 302)).code, "REDIRECT_BLOCKED")
        XCTAssertEqual(OcrClient.mapNetworkError(OcrClient.OhpResponseTooLargeError()).code, "RESPONSE_TOO_LARGE")
    }

    // MARK: - 10. v3.0.0 LTS Deep Cross-Audit Hardening Suite

    func testV300LtsHardeningSuite() async throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 10a. Version & XcodeGen project metadata alignment (`3.4.0` / `30400`)
        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "3.4.0")
        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains(#"MARKETING_VERSION: "3.4.0""#))
        XCTAssertTrue(projYml.contains(#"CURRENT_PROJECT_VERSION: "30400""#))

        // 10a-1b. Inline body blocks round-trip without exposing raw `asset://` tags in text segments
        let inlineAid1 = "e988dc8c253f70e6a966586737944376a431bfab19456751fd8ad08702b927fe"
        let inlineAid2 = "7bbe294136a0c06097d5a518d976c9db29170617f0ea7643f10a56d2286017bb"
        let roundTripCases = [
            "",
            "纯文本段落\n第二行",
            "![图片](asset://\(inlineAid1))",
            "第一段\n![图片](asset://\(inlineAid1))",
            "![图片](asset://\(inlineAid1))\n第二段",
            "第一段\n![图片](asset://\(inlineAid1))\n第二段",
            "第一段\n\n![图片](asset://\(inlineAid1))\n\n第二段",
            "![图片](asset://\(inlineAid1))\n![图片](asset://\(inlineAid2))",
        ]
        for mdCase in roundTripCases {
            let parsedBlocks = NoteCodec.parseBodyBlocks(markdown: mdCase)
            if case .text = parsedBlocks.first {} else { XCTFail("First block must be .text") }
            if case .text = parsedBlocks.last {} else { XCTFail("Last block must be .text") }
            for blk in parsedBlocks {
                if case .text(let s) = blk {
                    XCTAssertFalse(s.contains("asset://"), "Raw asset:// URI leaked into .text block: \(s)")
                }
            }
            XCTAssertEqual(NoteCodec.serializeBodyBlocks(parsedBlocks), mdCase)
        }
        let charCheckBlocks = NoteCodec.parseBodyBlocks(markdown: "课堂笔记\n![图片](asset://\(inlineAid1))\n重点整理")
        XCTAssertEqual(NoteCodec.countVisibleBodyChars(charCheckBlocks), 8)

        // 10a-2. Linked diagrams separation & legacy `runnote://note/undefined` auto-cleanup
        let sampleAid = "7bbe294136a0c06097d5a518d976c9db29170617f0ea7643f10a56d2286017bb"
        let pollutedContent: [String: JSONValue] = [
            "markdown": .string("![图片](asset://\(sampleAid))\n## 关联图示\n\n- [未命名图示](runnote://note/undefined) (undefined)\n"),
            "html": .string("<p><img data-asset-id=\"\(sampleAid)\" /></p><h2>关联图示</h2><ul><li>[未命名图示](runnote://note/undefined) (undefined)</li></ul>"),
            "embeds": .array([
                .object(["assetId": .string(sampleAid), "mime": .string("image/jpeg"), "name": .string("image")])
            ]),
        ]
        let sanitizedPolluted = NoteCodec.sanitizeTextNoteContent(pollutedContent)
        XCTAssertEqual(sanitizedPolluted["embeds"]?.arrayValue?.count, 0)
        XCTAssertFalse(sanitizedPolluted["markdown"]?.stringValue?.contains("runnote://note/undefined") ?? true)
        XCTAssertTrue(sanitizedPolluted["markdown"]?.stringValue?.contains("asset://\(sampleAid)") ?? false)

        let realDiagramContent: [String: JSONValue] = [
            "markdown": .string("正文"),
            "html": .string("<p>正文</p>"),
            "embeds": .array([
                .object([
                    "id": .string("emb-1"),
                    "sourceNoteId": .string("topo-01"),
                    "type": .string("topology"),
                    "title": .string("核心网络"),
                    "assetId": .string(sampleAid),
                ])
            ]),
        ]
        let parsedDiags = NoteCodec.extractLinkedDiagrams(content: realDiagramContent)
        XCTAssertEqual(parsedDiags.count, 1)
        XCTAssertEqual(parsedDiags[0].sourceNoteId, "topo-01")
        XCTAssertEqual(parsedDiags[0].title, "核心网络")
        XCTAssertTrue(NoteCodec.extractTextEmbeds(content: realDiagramContent, markdown: "正文").isEmpty)

        // 10b. P0 `LanScanner.parseHttpBanner` Unicode case-folding `String.Index` safety (`İ` 2B -> `i\u{0307}` 3B)
        let trickyHtml = "HTTP/1.1 200 OK\r\nX-Banner: İİİİİİ\r\n\r\n<html><head><TITLE lang=\"tr\">OpenWrt 网关 İ1</TITLE></head></html>"
        let parsedBanner = LanScanner.parseHttpBanner(trickyHtml)
        XCTAssertEqual(parsedBanner.title, "OpenWrt 网关 İ1")
        XCTAssertEqual(parsedBanner.vendor, "OpenWrt")

        // 10c. P0 `OcrClient` astronomical `server_time` / `Int64` overflow guard & `AutoIndexSerialQueue` cancellation
        XCTAssertNil(OcrClient.extractServerTime(body: Data(#"{"server_time":1e30}"#.utf8), headerValue: "9e50"))
        let validFallbackTs = OcrClient.extractServerTime(body: Data(#"{"server_time":-999}"#.utf8), headerValue: "1765500500")
        XCTAssertEqual(validFallbackTs ?? 0, 1_765_500_500.0, accuracy: 0.01)
        XCTAssertEqual(OcrClient.clampClockOffset(1e100), OcrClient.maxClockOffsetSec, accuracy: 0.001)
        XCTAssertEqual(OcrClient.clampClockOffset(.infinity), 0.0, accuracy: 0.001)
        let clampedSafeTs = OcrClient.safeTimestampInt64(nowWall: 1_765_500_000.0, offsetSec: 1e100)
        XCTAssertEqual(clampedSafeTs, 1_765_586_400)

        let serialQueue = OcrClient.AutoIndexSerialQueue()
        let tracker = TestQueueTracker()
        let gate = TestQueueGate()
        let job1 = Task {
            await serialQueue.enqueue {
                await tracker.record(1)
                await gate.markStarted()
                await gate.waitRelease()
                return OcrClient.RecognizeResult(ok: true, text: "one")
            }
        }
        await gate.waitStarted()
        let job2 = Task {
            await serialQueue.enqueue {
                await tracker.record(2)
                return OcrClient.RecognizeResult(ok: true, text: "two")
            }
        }
        try await Task.sleep(nanoseconds: 25_000_000)
        let job3 = Task {
            await serialQueue.enqueue {
                await tracker.record(3)
                return OcrClient.RecognizeResult(ok: true, text: "three")
            }
        }
        try await Task.sleep(nanoseconds: 25_000_000)
        job2.cancel()
        await gate.release()

        let r1 = await job1.value
        let r2 = await job2.value
        let r3 = await job3.value
        let ranOrder = await tracker.items()
        XCTAssertTrue(r1.ok)
        XCTAssertFalse(r2.ok)
        XCTAssertEqual(r2.code, "CANCELLED")
        XCTAssertTrue(r3.ok)
        XCTAssertEqual(ranOrder, [1, 3])

        // 10d. P1 `ReceivedParcel` cleartext temp cleanup + note-first validation (zero orphan `.rna` on bad parcel)
        let rootTmp = try makeTempDir("v300-suite")
        defer { try? FileManager.default.removeItem(at: rootTmp) }

        let vaultDir = rootTmp.appendingPathComponent("vaultA", isDirectory: true)
        let vault = VaultManager(dataDir: vaultDir, argon2MemoryCost: 8192, argon2Iterations: 1, argon2Lanes: 1)
        _ = try vault.initVault(mode: "local")

        let badMsgDir = rootTmp.appendingPathComponent("synctool-tmp-test/badmsg00112233445566778899aabbcc", isDirectory: true)
        try FileManager.default.createDirectory(at: badMsgDir, withIntermediateDirectories: true)
        let badJsonBytes = Data("{broken-json".utf8)
        let badJsonFile = badMsgDir.appendingPathComponent("part_1.verified")
        try badJsonBytes.write(to: badJsonFile)
        let attachmentBytes = Data("orphan-candidate-bytes".utf8)
        let attachmentFile = badMsgDir.appendingPathComponent("part_2.verified")
        try attachmentBytes.write(to: attachmentFile)

        let badDesc1 = BlobDescriptor(
            partId: 1,
            role: "note",
            name: "note.json",
            mime: "application/json",
            size: Int64(badJsonBytes.count),
            sha256: VaultCrypto.sha256Hex(badJsonBytes),
            key: String(repeating: "A", count: 43)
        )
        let badDesc2 = BlobDescriptor(
            partId: 2,
            role: "asset",
            name: "asset_0.png",
            mime: "image/png",
            size: Int64(attachmentBytes.count),
            sha256: VaultCrypto.sha256Hex(attachmentBytes),
            key: String(repeating: "B", count: 43)
        )
        let badManifest = Manifest(
            msgId: "badmsg00112233445566778899aabbcc",
            appId: "com.yellowdking.runnote",
            schema: "runnote.note.v2",
            createdAt: 1_765_500_000,
            sender: SenderInfo(deviceId: "11111111111111111111111111111111", label: "Peer", platform: "windows"),
            blobs: [badDesc1, badDesc2]
        )
        let badParcel = ReceivedParcel(
            itemId: "it-bad",
            manifest: badManifest,
            blobs: [
                ReceivedBlob(descriptor: badDesc1, safeFileURL: badJsonFile, safeName: "note.json"),
                ReceivedBlob(descriptor: badDesc2, safeFileURL: attachmentFile, safeName: "asset_0.png"),
            ]
        )
        let assetsBefore = (try? FileManager.default.contentsOfDirectory(atPath: vault.assetsDir.path)) ?? []
        let badImported = try NoteParcelCodec.importReceivedParcel(badParcel, into: vault)
        XCTAssertNil(badImported)
        let assetsAfterBad = (try? FileManager.default.contentsOfDirectory(atPath: vault.assetsDir.path)) ?? []
        XCTAssertEqual(assetsAfterBad.count, assetsBefore.count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: badJsonFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachmentFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: badMsgDir.path))

        // Valid parcel imports note + asset AND immediately deletes `part_*.verified` and `<msgId>` dir
        let goodMsgDir = rootTmp.appendingPathComponent("synctool-tmp-test/00112233445566778899aabbccddeeff", isDirectory: true)
        try FileManager.default.createDirectory(at: goodMsgDir, withIntermediateDirectories: true)
        let goodAssetId = VaultCrypto.sha256Hex(attachmentBytes)
        let incomingNote = Note(
            id: "synced-v300-note",
            type: "text",
            title: "跨端安全清理测试",
            content: [
                "markdown": .string("正文 ![图](asset://\(goodAssetId))"),
                "html": .string("<p>正文</p>"),
                "embeds": .array([]),
            ]
        )
        let goodJsonBytes = Data(try incomingNote.toJSONValue().toJSONString().utf8)
        let goodJsonFile = goodMsgDir.appendingPathComponent("part_1.verified")
        let goodAttFile = goodMsgDir.appendingPathComponent("part_2.verified")
        try goodJsonBytes.write(to: goodJsonFile)
        try attachmentBytes.write(to: goodAttFile)

        let goodDesc1 = BlobDescriptor(
            partId: 1,
            role: "note",
            name: "note.json",
            mime: "application/json",
            size: Int64(goodJsonBytes.count),
            sha256: VaultCrypto.sha256Hex(goodJsonBytes),
            key: String(repeating: "A", count: 43)
        )
        let goodDesc2 = BlobDescriptor(
            partId: 2,
            role: "asset",
            name: "asset_0.png",
            mime: "image/png",
            size: Int64(attachmentBytes.count),
            sha256: goodAssetId,
            key: String(repeating: "B", count: 43)
        )
        let goodManifest = Manifest(
            msgId: "00112233445566778899aabbccddeeff",
            appId: "com.yellowdking.runnote",
            schema: "runnote.note.v2",
            createdAt: 1_765_500_010,
            sender: SenderInfo(deviceId: "11111111111111111111111111111111", label: "Peer", platform: "windows"),
            blobs: [goodDesc1, goodDesc2]
        )
        let goodParcel = ReceivedParcel(
            itemId: "it-good",
            manifest: goodManifest,
            blobs: [
                ReceivedBlob(descriptor: goodDesc1, safeFileURL: goodJsonFile, safeName: "note.json"),
                ReceivedBlob(descriptor: goodDesc2, safeFileURL: goodAttFile, safeName: "asset_0.png"),
            ]
        )
        let goodImported = try NoteParcelCodec.importReceivedParcel(goodParcel, into: vault)
        XCTAssertNotNil(goodImported)
        XCTAssertFalse(FileManager.default.fileExists(atPath: goodJsonFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: goodAttFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: goodMsgDir.path))
        XCTAssertEqual(try vault.getAssetBytes(assetId: goodAssetId).data, attachmentBytes)

        // 10e. P1 `SyncBridge.runCancellableRoom` token guard + `pingRelayDraft` + `VaultSyncKeyStore` `stateEpoch`
        let bridge = SyncBridge(vault: vault, tempDir: rootTmp.appendingPathComponent("bridge-tmp", isDirectory: true))
        let invalidDraftPing = await bridge.pingRelayDraft(rawUri: "https://not-a-synctool-uri.example")
        XCTAssertFalse(invalidDraftPing.ok)
        XCTAssertEqual(invalidDraftPing.error, "链接格式不正确")

        let roomA = Task<String, Error> {
            try await bridge.runCancellableRoomForTesting {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return "A"
            }
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(bridge.hasActiveRoomSession)

        let roomB = Task<String, Error> {
            try await bridge.runCancellableRoomForTesting {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return "B"
            }
        }
        // Wait for Room A cancellation & `defer` exit — Room B's `hasActiveRoomSession` MUST remain `true`!
        var roomACancelled = false
        do {
            _ = try await roomA.value
        } catch is CancellationError {
            roomACancelled = true
        }
        XCTAssertTrue(roomACancelled)
        try await Task.sleep(nanoseconds: 25_000_000)
        XCTAssertTrue(bridge.hasActiveRoomSession)

        bridge.cancelActiveRoom()
        var roomBCancelled = false
        do {
            _ = try await roomB.value
        } catch is CancellationError {
            roomBCancelled = true
        }
        XCTAssertTrue(roomBCancelled)
        XCTAssertFalse(bridge.hasActiveRoomSession)

        // Verify `VaultSyncKeyStore` `stateEpoch` reload & `wipeMemory(upToEpoch:)` race protection
        let ks = VaultSyncKeyStore(vault: vault)
        let epochBefore = vault.stateEpoch
        try await ks.setLocalLabel("初始设备名")
        let lbl1 = try await ks.getLocalLabel()
        XCTAssertEqual(lbl1, "初始设备名")

        // Simulate stale `wipeMemory` from an earlier epoch arriving after a newer unlock epoch
        if epochBefore > 1 {
            await ks.wipeMemory(upToEpoch: epochBefore - 1)
            let lblStill = try await ks.getLocalLabel()
            XCTAssertEqual(lblStill, "初始设备名")
        }

        // Streaming `.rnbak` file export + atomic rollback-safe `restoreBackupData` + Unicode snippet + `.tmp` sweep
        let staleTmp = vault.notesDir.appendingPathComponent(".orphan.deadbeef.tmp")
        try Data("stale".utf8).write(to: staleTmp)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleTmp.path))
        VaultCrypto.sweepStaleTempFiles(in: [vault.dataDir], maxAgeSec: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleTmp.path))

        let snip = vault.extractSnippet(source: "前缀 İİİİİ 关键命中词RunNote 后缀文本", term: "runnote", fallback: "fallback")
        XCTAssertTrue(snip.contains("关键命中词RunNote"))

        let bakFile = rootTmp.appendingPathComponent("streamed.rnbak")
        let exportedCount = try vault.exportBackup(to: bakFile)
        XCTAssertGreaterThanOrEqual(exportedCount, 4)

        // Attempting to restore a corrupt `.rnbak` into `vault` MUST roll back cleanly and preserve all existing notes!
        let countBeforeCorrupt = try vault.listNotes().count
        XCTAssertThrowsError(try vault.restoreBackupData(Data("not-a-valid-zip-archive".utf8)))
        XCTAssertEqual(try vault.listNotes().count, countBeforeCorrupt)
        XCTAssertEqual(try vault.getNote(noteId: "synced-v300-note").title, "跨端安全清理测试")

        // Cumulative uncompressed cap (`extractAll`) blocks zip-bomb amplification
        let validArchiveBytes = try Data(contentsOf: bakFile)
        XCTAssertThrowsError(try MinimalZipArchive.extractAll(from: validArchiveBytes, maxTotalUncompressedBytes: 32))

        // Restore streamed `.rnbak` into a fresh vault and verify full fidelity + `stateEpoch` bump
        let restoredDir = rootTmp.appendingPathComponent("vaultRestored", isDirectory: true)
        let restoredVault = VaultManager(dataDir: restoredDir)
        let epoch0 = restoredVault.stateEpoch
        let restoreRes = try restoredVault.restoreBackup(from: bakFile)
        XCTAssertFalse(restoreRes.needsUnlock)
        XCTAssertGreaterThan(restoredVault.stateEpoch, epoch0)
        XCTAssertEqual(try restoredVault.getNote(noteId: "synced-v300-note").title, "跨端安全清理测试")

        // v3.1.0 CN official relay unsealing & passcode check + image resize/wrap round-trip
        let cnHost = ["62", "234", "66", "51"].joined(separator: ".")
        let cnCode = String([Character("1"), "0", "0", "1", "x", "x", "b", "o", "x"])
        let cnUri = SyncBridge.unsealCnBuiltinRelayUri()
        let defUri = SyncBridge.unsealBuiltinRelayUri()
        XCTAssertTrue(cnUri.hasPrefix("synctool://relay?v=1&u=https%3A%2F%2F\(cnHost)%3A36125"))
        XCTAssertNotEqual(cnUri, defUri)
        XCTAssertTrue(SyncBridge.verifyCnRelayPasscode(cnCode))
        XCTAssertFalse(SyncBridge.verifyCnRelayPasscode("invalid"))

        let wrapAid = String(repeating: "c", count: 64)
        let wrapMd = "导语\n![图片|w=48,wrap=left](asset://\(wrapAid))\n正文环绕"
        let wrapBlocks = NoteCodec.parseBodyBlocks(markdown: wrapMd)
        XCTAssertEqual(NoteCodec.serializeBodyBlocks(wrapBlocks), wrapMd)
        let wrapHtml = NoteCodec.markdownToHtml("![图片|w=48,wrap=right](asset://\(wrapAid))")
        XCTAssertTrue(wrapHtml.contains("data-width=\"48\""))
        XCTAssertTrue(wrapHtml.contains("data-wrap=\"right\""))
        XCTAssertEqual(NoteCodec.htmlToMarkdown(wrapHtml), "![image|w=48,wrap=right](asset://\(wrapAid))")

        // v3.2.0 VoiceClient VHP-v1 primitives, voice notes, timestamped annotations & inline voice blocks
        let expectedVoiceIp = ["43", "155", "231", "14"].joined(separator: ".")
        let unsealedVoice = VoiceClient.unsealBuiltinEndpoint()
        XCTAssertEqual(unsealedVoice.host, expectedVoiceIp)
        XCTAssertEqual(unsealedVoice.port, 18630)
        XCTAssertFalse(VoiceClient.redactBuiltinVoice("http://\(expectedVoiceIp):18630/v1").contains(expectedVoiceIp))
        let proof = VoiceClient.computeHandshakeProof(timestamp: 1_765_500_000, clientNonce: "00112233445566778899aabbccddeeff")
        XCTAssertEqual(proof.count, 64)
        let skey = VoiceClient.deriveSessionKey(clientNonce: "0011", serverNonce: "2233")
        let sig = VoiceClient.signRequest(sessionKey: skey, ts: 1_765_500_005, nonce: "aabbcc", method: "POST", pathWithQuery: "/v1/translate", body: Data("{}".utf8))
        XCTAssertEqual(sig.count, 64)

        let voiceBlockMd = "纪要\n![语音](voice://vc-test01)\n后续行动"
        let parsedVoiceBlocks = NoteCodec.parseBodyBlocks(markdown: voiceBlockMd)
        XCTAssertEqual(parsedVoiceBlocks.count, 3)
        if case .voice(let vid) = parsedVoiceBlocks[1] {
            XCTAssertEqual(vid, "vc-test01")
        } else {
            XCTFail("Expected .voice block")
        }
        XCTAssertEqual(NoteCodec.serializeBodyBlocks(parsedVoiceBlocks), voiceBlockMd)
        let vHtml = NoteCodec.markdownToHtml(voiceBlockMd)
        XCTAssertTrue(vHtml.contains("data-voice-id=\"vc-test01\""))
        XCTAssertEqual(NoteCodec.htmlToMarkdown(vHtml), "纪要\n\n![语音](voice://vc-test01)\n\n后续行动")

        let rawM4a = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41, 0x20])
        let savedAudio = try restoredVault.saveAsset(rawBytes: rawM4a, mime: "audio/mp4", transcodeIfNeeded: true)
        XCTAssertEqual(savedAudio.mime, "audio/mp4")
        XCTAssertEqual(try restoredVault.getAssetBytes(assetId: savedAudio.assetId).data, rawM4a)

        let vNote = Note(
            id: "voice-v320-1",
            type: "voice",
            title: "全天峰会录音",
            content: encodeVoiceNoteContent(
                VoiceClipData(
                    id: "voice",
                    title: "全天峰会录音",
                    segments: [VoiceSegment(assetId: savedAudio.assetId, mime: "audio/mp4", durationMs: 600_000)],
                    durationMs: 600_000,
                    transcript: "确认跨语种翻译方案",
                    annotations: [VoiceAnnotation(id: "ann-1", timestampMs: 95_000, text: "重点讨论")]
                )
            )
        )
        XCTAssertEqual(NoteParcelCodec.collectNoteAssetIds(vNote), [savedAudio.assetId])
        let (vSearch, _) = NoteCodec.extractSearchAndExcerpt(vNote)
        XCTAssertTrue(vSearch.contains("重点讨论"))
        XCTAssertTrue(vSearch.contains("确认跨语种翻译方案"))
        XCTAssertTrue(NoteCodec.exportNoteAsMarkdown(vNote).contains("[01:35]"))

        // v3.3.0 Video (<60s) -> Animated GIF adaptive plan & Vault GIF passthrough
        let plan8s = try VideoGifConverter.computeAdaptivePlan(width: 1920, height: 1080, durationSec: 8.0)
        XCTAssertEqual(plan8s.outWidth, 480)
        XCTAssertEqual(plan8s.outHeight, 270)
        XCTAssertEqual(plan8s.frameCount, 80)

        let plan58s = try VideoGifConverter.computeAdaptivePlan(width: 1080, height: 1920, durationSec: 58.0)
        XCTAssertEqual(plan58s.outHeight, 360)
        XCTAssertTrue((2...240).contains(plan58s.frameCount))

        XCTAssertThrowsError(try VideoGifConverter.computeAdaptivePlan(width: 1280, height: 720, durationSec: 60.0)) { err in
            XCTAssertTrue(err.localizedDescription.contains("60"))
        }

        let sampleGif = Data("GIF89a".utf8) + Data([0x02, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x3B])
        XCTAssertTrue(ImageTranscoder.isGifBytes(sampleGif))
        let savedGif = try restoredVault.saveAsset(rawBytes: sampleGif, mime: "image/jpeg", transcodeIfNeeded: true)
        XCTAssertEqual(savedGif.mime, "image/gif")
        XCTAssertEqual(try restoredVault.getAssetBytes(assetId: savedGif.assetId).data, sampleGif)

        // v3.3.1 Linear image resize math (global coordinates + frozen container reference)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 100, totalDeltaGlobalWidth: -36.0, frozenFullWidth: 360.0), 90)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 100, totalDeltaGlobalWidth: -108.0, frozenFullWidth: 360.0), 70)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 100, totalDeltaGlobalWidth: -320.0, frozenFullWidth: 360.0), 20)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 45, totalDeltaGlobalWidth: -36.0, frozenFullWidth: 360.0, wrapMode: "right"), 55)
        XCTAssertEqual(NoteCodec.computeLinearImageResizePercent(startPct: 45, totalDeltaGlobalWidth: 36.0, frozenFullWidth: 360.0, wrapMode: "right"), 35)

        // v3.4.0 OfficeCodec (.docx / .xlsx / .pptx) & inline doc:// block round-trip
        let docxRaw = try OfficeCodec.buildDocxBytes("# 方案标题\n\n第一段说明\n\n| 模块 | 进度 |\n| --- | --- |\n| 核心库 | 100% |")
        let parsedDocx = try OfficeCodec.parseBytes(docxRaw, fileName: "方案.docx", mime: OfficeCodec.docxMime)
        XCTAssertTrue(parsedDocx.editable)
        XCTAssertEqual(parsedDocx.docKind, "doc")
        XCTAssertTrue(parsedDocx.blocks.contains(where: { $0.type == "h1" && $0.text == "方案标题" }))
        XCTAssertTrue(parsedDocx.blocks.contains(where: { $0.type == "table" && $0.rows.count == 2 }))

        let xlsxRaw = try OfficeCodec.buildXlsxBytes([
            OfficeSheetData(name: "预算表", rows: [["科目", "金额"], ["服务器", "3600"]]),
            OfficeSheetData(name: "进度", rows: [["阶段", "状态"], ["v3.4", "完成"]]),
        ])
        let parsedXlsx = try OfficeCodec.parseBytes(xlsxRaw, fileName: "预算.xlsx", mime: OfficeCodec.xlsxMime)
        XCTAssertEqual(parsedXlsx.docKind, "sheet")
        XCTAssertEqual(parsedXlsx.sheets.count, 2)
        XCTAssertEqual(parsedXlsx.sheets[0].rows[1], ["服务器", "3600"])

        let pptxRaw = try OfficeCodec.buildPptxBytes([
            OfficeSlideData(title: "季度总结", body: "目标达成\n下阶段计划"),
            OfficeSlideData(title: "致谢", body: "Q&A"),
        ])
        let parsedPptx = try OfficeCodec.parseBytes(pptxRaw, fileName: "总结.pptx", mime: OfficeCodec.pptxMime)
        XCTAssertEqual(parsedPptx.docKind, "ppt")
        XCTAssertEqual(parsedPptx.slides.count, 2)
        XCTAssertEqual(parsedPptx.slides[0].title, "季度总结")

        let savedDocAsset = try restoredVault.saveAsset(rawBytes: xlsxRaw, mime: OfficeCodec.xlsxMime, transcodeIfNeeded: true)
        XCTAssertEqual(savedDocAsset.mime, OfficeCodec.xlsxMime)
        XCTAssertEqual(try restoredVault.getAssetBytes(assetId: savedDocAsset.assetId).data, xlsxRaw)

        let docBlockMd = "前文\n![文档](doc://doc-test01)\n后文"
        let docBlocks = NoteCodec.parseBodyBlocks(markdown: docBlockMd)
        XCTAssertEqual(docBlocks.count, 3)
        if case .doc(let did) = docBlocks[1] {
            XCTAssertEqual(did, "doc-test01")
        } else {
            XCTFail("Expected .doc block at index 1")
        }
        XCTAssertEqual(NoteCodec.serializeBodyBlocks(docBlocks), docBlockMd)
        let docHtml = NoteCodec.markdownToHtml(docBlockMd)
        XCTAssertTrue(docHtml.contains("data-doc-id=\"doc-test01\""))
        XCTAssertEqual(NoteCodec.htmlToMarkdown(docHtml), "前文\n\n![文档](doc://doc-test01)\n\n后文")
    }
}
