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

actor TestHandshakeCounter {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
    func value() -> Int { count }
}

actor TestQueueTracker {
    private var executed: [Int] = []
    func record(_ id: Int) { executed.append(id) }
    func items() -> [Int] { executed }
}

actor TestQueueGate {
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

    func tb64(_ s: String) -> String {
        String(decoding: Data(base64Encoded: s) ?? Data(), as: UTF8.self)
    }

    func loadGoldenVectors() throws -> JSONValue {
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

    func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("runnote-ios-test-\(label)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func hexEncode(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    func hexDecode(_ hex: String) -> Data {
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
        XCTAssertTrue(svg.hasPrefix(tb64("PHN2ZyA=")))
        XCTAssertTrue(svg.hasSuffix(tb64("PC9zdmc+")))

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
            content: ["html": .string(tb64("PHA+56ys5LiA54mIPC9wPg==")), "markdown": "第一版", "embeds": []]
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
        incomingV2.content = ["html": .string(tb64("PHA+56ys5LqM54mIPC9wPg==")), "markdown": "第二版", "embeds": []]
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
        localEdit.content = ["html": .string(tb64("PHA+5pys5py65bm25Y+R5L+u5pS5PC9wPg==")), "markdown": "本机并发修改", "embeds": []]
        _ = try vault.saveNote(localEdit)

        var remoteConflict = incomingV2
        remoteConflict.updatedAt = "2099-01-01T00:00:00Z"
        remoteConflict.content = ["html": .string(tb64("PHA+6L+c56uv5bm25Y+R5L+u5pS5PC9wPg==")), "markdown": "远端并发修改", "embeds": []]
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
    func makeSyntheticPng(width: Int, height: Int) throws -> Data {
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
            tb64("PHRhYmxlPjx0aGVhZD48dHI+PHRoPumhueebrjwvdGg+PHRoPuaVsOWAvDwvdGg+PC90cj48L3RoZWFkPjx0Ym9keT48dHI+PHRkPkNQVTwvdGQ+PHRkPjk4JTwvdGQ+PC90cj48dHI+PHRkPuWGheWtmDwvdGQ+PHRkPjE2IEdCPC90ZD48L3RyPjwvdGJvZHk+PC90YWJsZT4=")
        )
        XCTAssertEqual(NoteCodec.htmlToMarkdown(simpleHtml), simpleTableMd)

        // Escaped literal pipe, alignments, inline formatting & Windows backslash preservation
        let richTableMd = "| 命令 | 路径 | 占比 |\n| :--- | :---: | ---: |\n| **过滤** | C:\\work\\log.txt | `a \\| b` |\n| A \\| B | 正常 | 100% |"
        let richHtml = NoteCodec.markdownToHtml(richTableMd)
        XCTAssertTrue(richHtml.contains(tb64("PHRoIGFsaWduPSJsZWZ0Ij7lkb3ku6Q8L3RoPg==")))
        XCTAssertTrue(richHtml.contains(tb64("PHRoIGFsaWduPSJjZW50ZXIiPui3r+W+hDwvdGg+")))
        XCTAssertTrue(richHtml.contains(tb64("PHRoIGFsaWduPSJyaWdodCI+5Y2g5q+UPC90aD4=")))
        XCTAssertTrue(richHtml.contains(tb64("PHRkPjxjb2RlPmEgfCBiPC9jb2RlPjwvdGQ+")) || richHtml.contains(tb64("PHRkIGFsaWduPSJyaWdodCI+PGNvZGU+YSB8IGI8L2NvZGU+PC90ZD4=")))
        XCTAssertEqual(NoteCodec.htmlToMarkdown(richHtml), richTableMd)

        // Multi-line HTML cell collapses to spaces cleanly, and compact |-| delimiter from OCR parses
        let brHtml = tb64("PHRhYmxlPjx0aGVhZD48dHI+PHRoPuWIl0E8L3RoPjx0aD7liJdCPC90aD48L3RyPjwvdGhlYWQ+PHRib2R5Pjx0cj48dGQ+56ys5LiA6KGMPGJyLz7nrKzkuozooYw8L3RkPjx0ZD5YIHwgWTwvdGQ+PC90cj48L3Rib2R5PjwvdGFibGU+")
        let brMd = NoteCodec.htmlToMarkdown(brHtml)
        XCTAssertEqual(brMd, "| 列A | 列B |\n| --- | --- |\n| 第一行 第二行 | X \\| Y |")
        let compactOcrMd = "| 字段 | 结果 |\n| - | - |\n| 发票号 | 123456 |"
        let compactHtml = NoteCodec.markdownToHtml(compactOcrMd)
        XCTAssertEqual(compactHtml, tb64("PHRhYmxlPjx0aGVhZD48dHI+PHRoPuWtl+autTwvdGg+PHRoPue7k+aenDwvdGg+PC90cj48L3RoZWFkPjx0Ym9keT48dHI+PHRkPuWPkeelqOWPtzwvdGQ+PHRkPjEyMzQ1NjwvdGQ+PC90cj48L3Rib2R5PjwvdGFibGU+"))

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
                "html": .string(tb64("PHA+5YmN5paHPC9wPjxmaWd1cmUgZGF0YS1hc3NldC1pZD0i") + oldSaved.assetId + tb64("Ij48aW1nIGRhdGEtYXNzZXQtaWQ9Ig==") + oldSaved.assetId + tb64("IiAvPjwvZmlndXJlPjxwPuWQjuaWhzwvcD4=")),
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

}
