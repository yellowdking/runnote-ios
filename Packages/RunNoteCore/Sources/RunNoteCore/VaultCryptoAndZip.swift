import CArgon2
import CommonCrypto
import CryptoKit
import Foundation
import zlib

public enum VaultCrypto {
    public static let magic: [UInt8] = [0x52, 0x4E, 0x56, 0x54] // "RNVT"
    public static let formatVersion: Int = 1
    public static let headerSize: Int = 19 // magic(4) + ver(1) + kind(1) + flags(1) + nonce(12)

    public static let kindConfig: Int = 1
    public static let kindIndex: Int = 2
    public static let kindNote: Int = 3
    public static let kindAsset: Int = 4
    public static let kindHistory: Int = 5
    public static let kindSyncState: Int = 6

    public static let flagCompressed: Int = 0x01

    public static let defaultArgon2MemoryCost: Int = 65536 // 64 MiB
    public static let defaultArgon2Iterations: Int = 3
    public static let defaultArgon2Lanes: Int = 4
    public static let defaultPbkdf2Iterations: Int = 210_000

    private static let nonceBytes: Int = 12
    private static let gcmTagBytes: Int = 16
    private static let maxDecompressedBytes: Int = 64 * 1024 * 1024

    public static func b64Encode(_ raw: Data) -> String {
        raw.base64EncodedString()
    }

    public static func b64Decode(_ text: String) throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decoded = Data(base64Encoded: trimmed) else {
            throw VaultError.corrupt("密钥编码无效")
        }
        return decoded
    }

    public static func randomBytes(_ count: Int) -> Data {
        var buf = [UInt8](repeating: 0, count: max(0, count))
        if count > 0 {
            _ = SecRandomCopyBytes(kSecRandomDefault, count, &buf)
        }
        return Data(buf)
    }

    public static func generateDek() -> Data {
        randomBytes(32)
    }

    public static func generateSalt(_ length: Int = 16) -> Data {
        randomBytes(length)
    }

    public static func zeroData(_ data: inout Data?) {
        guard var d = data, !d.isEmpty else {
            data = nil
            return
        }
        d.resetBytes(in: 0..<d.count)
        data = nil
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        var out = ""
        out.reserveCapacity(64)
        for byte in digest {
            out.append(String(format: "%02x", byte))
        }
        return out
    }

    // MARK: - Dual-Stack KDF (Argon2id + PBKDF2-HMAC-SHA256)

    public static func deriveKek(
        password: String,
        salt: Data,
        algorithm: String = "argon2id",
        memoryCost: Int = defaultArgon2MemoryCost,
        iterations: Int = defaultArgon2Iterations,
        lanes: Int = defaultArgon2Lanes,
        keyLen: Int = 32
    ) throws -> Data {
        guard keyLen >= 16 && keyLen <= 64 && !salt.isEmpty else {
            throw VaultError.corrupt("密钥参数无效")
        }
        let alg = algorithm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch alg {
        case "argon2id", "argon2":
            return try deriveArgon2id(
                password: password,
                salt: salt,
                memoryCost: max(8, memoryCost),
                iterations: max(1, iterations),
                lanes: max(1, lanes),
                keyLen: keyLen
            )
        case "pbkdf2_sha256", "pbkdf2-hmac-sha256", "pbkdf2":
            return try derivePbkdf2Sha256(
                password: password,
                salt: salt,
                iterations: max(1, iterations),
                keyLen: keyLen
            )
        default:
            throw VaultError.corrupt("不支持的密钥派生格式")
        }
    }

    internal static func deriveKek(password: String, kdf: KdfParams) throws -> Data {
        let salt = try b64Decode(kdf.salt)
        return try deriveKek(
            password: password,
            salt: salt,
            algorithm: kdf.algorithm,
            memoryCost: kdf.memoryCost ?? defaultArgon2MemoryCost,
            iterations: kdf.iterations,
            lanes: kdf.lanes ?? defaultArgon2Lanes,
            keyLen: kdf.keyLen
        )
    }

    public static func deriveArgon2id(
        password: String,
        salt: Data,
        memoryCost: Int = defaultArgon2MemoryCost,
        iterations: Int = defaultArgon2Iterations,
        lanes: Int = defaultArgon2Lanes,
        keyLen: Int = 32
    ) throws -> Data {
        var pwdBytes = [UInt8](password.utf8)
        defer {
            for i in pwdBytes.indices { pwdBytes[i] = 0 }
        }
        let saltBytes = [UInt8](salt)
        var out = [UInt8](repeating: 0, count: keyLen)
        let rc: Int32 = pwdBytes.withUnsafeBufferPointer { pwdBuf in
            saltBytes.withUnsafeBufferPointer { saltBuf in
                out.withUnsafeMutableBufferPointer { outBuf in
                    argon2id_hash_raw(
                        UInt32(max(1, iterations)),
                        UInt32(max(8, memoryCost)),
                        UInt32(max(1, lanes)),
                        pwdBuf.baseAddress,
                        pwdBuf.count,
                        saltBuf.baseAddress,
                        saltBuf.count,
                        outBuf.baseAddress,
                        outBuf.count
                    )
                }
            }
        }
        guard rc == ARGON2_OK.rawValue else {
            throw VaultError.corrupt("密钥派生失败")
        }
        return Data(out)
    }

    public static func derivePbkdf2Sha256(
        password: String,
        salt: Data,
        iterations: Int = defaultPbkdf2Iterations,
        keyLen: Int = 32
    ) throws -> Data {
        var pwdBytes = [Int8](password.utf8.map { Int8(bitPattern: $0) })
        defer {
            for i in pwdBytes.indices { pwdBytes[i] = 0 }
        }
        let saltBytes = [UInt8](salt)
        var out = [UInt8](repeating: 0, count: keyLen)
        let status: Int32 = pwdBytes.withUnsafeBufferPointer { pwdBuf in
            saltBytes.withUnsafeBufferPointer { saltBuf in
                out.withUnsafeMutableBufferPointer { outBuf in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pwdBuf.baseAddress,
                        pwdBuf.count,
                        saltBuf.baseAddress,
                        saltBuf.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(max(1, iterations)),
                        outBuf.baseAddress,
                        outBuf.count
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw VaultError.corrupt("密钥派生失败")
        }
        return Data(out)
    }

    // MARK: - DEK Wrapping & RNVT Envelope

    private static func wrapAad(vaultId: String, authMode: String, version: Int) -> Data {
        Data("runnote:wrap:v\(version):\(vaultId):\(authMode)".utf8)
    }

    internal static func wrapDek(
        dek: Data,
        kek: Data,
        vaultId: String,
        authMode: String,
        version: Int = formatVersion
    ) throws -> WrappedDek {
        let nonce = randomBytes(nonceBytes)
        let aad = wrapAad(vaultId: vaultId, authMode: authMode, version: version)
        let ctAndTag = try aesGcmEncrypt(plaintext: dek, key: kek, nonce: nonce, aad: aad)
        return WrappedDek(nonce: b64Encode(nonce), ciphertext: b64Encode(ctAndTag))
    }

    internal static func unwrapDek(
        wrapped: WrappedDek,
        kek: Data,
        vaultId: String,
        authMode: String,
        version: Int = formatVersion
    ) throws -> Data {
        let nonce = try b64Decode(wrapped.nonce)
        let ctAndTag = try b64Decode(wrapped.ciphertext)
        guard nonce.count == nonceBytes && ctAndTag.count >= gcmTagBytes else {
            throw VaultError.corrupt("无效的密钥封装参数")
        }
        let aad = wrapAad(vaultId: vaultId, authMode: authMode, version: version)
        let dek: Data
        do {
            dek = try aesGcmDecrypt(ciphertextAndTag: ctAndTag, key: kek, nonce: nonce, aad: aad)
        } catch {
            throw VaultError.wrongPassword
        }
        guard dek.count == 32 else {
            throw VaultError.corrupt("无效的数据密钥长度")
        }
        return dek
    }

    public static func encryptEnvelope(
        data: Data,
        dek: Data,
        kind: Int,
        fileId: String,
        compress: Bool = true
    ) throws -> Data {
        let flags: UInt8 = compress ? UInt8(flagCompressed) : 0
        let payload = compress ? try zlibCompress(data) : data
        let nonce = randomBytes(nonceBytes)

        var header = Data(capacity: headerSize)
        header.append(contentsOf: magic)
        header.append(UInt8(formatVersion & 0xFF))
        header.append(UInt8(kind & 0xFF))
        header.append(flags)
        header.append(nonce)

        var aad = Data(capacity: header.count + fileId.utf8.count)
        aad.append(header)
        aad.append(contentsOf: fileId.utf8)

        let ctAndTag = try aesGcmEncrypt(plaintext: payload, key: dek, nonce: nonce, aad: aad)
        var out = Data(capacity: header.count + ctAndTag.count)
        out.append(header)
        out.append(ctAndTag)
        return out
    }

    public static func decryptEnvelope(
        blob: Data,
        dek: Data,
        expectedKind: Int?,
        fileId: String
    ) throws -> Data {
        guard blob.count >= headerSize + gcmTagBytes else {
            throw VaultError.corrupt("加密文件已损坏或长度不足")
        }
        let header = blob.subdata(in: 0..<headerSize)
        let hdrBytes = [UInt8](header)
        guard hdrBytes[0] == magic[0], hdrBytes[1] == magic[1], hdrBytes[2] == magic[2], hdrBytes[3] == magic[3] else {
            throw VaultError.corrupt("非润记加密文件格式")
        }
        let version = Int(hdrBytes[4])
        let kind = Int(hdrBytes[5])
        let flags = Int(hdrBytes[6])
        let nonce = Data(hdrBytes[7..<headerSize])

        guard version == formatVersion else {
            throw VaultError.corrupt("不支持的加密格式版本: \(version)")
        }
        if let expectedKind = expectedKind, kind != expectedKind {
            throw VaultError.corrupt("文件类型标识不匹配")
        }

        var aad = Data(capacity: header.count + fileId.utf8.count)
        aad.append(header)
        aad.append(contentsOf: fileId.utf8)

        let ctAndTag = blob.subdata(in: headerSize..<blob.count)
        let payload: Data
        do {
            payload = try aesGcmDecrypt(ciphertextAndTag: ctAndTag, key: dek, nonce: nonce, aad: aad)
        } catch {
            throw VaultError.corrupt("文件校验失败，可能已损坏")
        }

        if (flags & flagCompressed) != 0 {
            return try zlibDecompress(payload)
        }
        return payload
    }

    public static func encryptJSONValue(_ value: JSONValue, dek: Data, kind: Int, fileId: String) throws -> Data {
        let raw = Data(CanonicalJSON.encode(value, sortKeys: false).utf8)
        return try encryptEnvelope(data: raw, dek: dek, kind: kind, fileId: fileId, compress: true)
    }

    public static func decryptJSONValue(blob: Data, dek: Data, expectedKind: Int?, fileId: String) throws -> JSONValue {
        let raw = try decryptEnvelope(blob: blob, dek: dek, expectedKind: expectedKind, fileId: fileId)
        do {
            return try JSONValue.parseData(raw)
        } catch {
            throw VaultError.corrupt("JSON 解析失败")
        }
    }

    public static func encryptCodable<T: Encodable>(_ obj: T, dek: Data, kind: Int, fileId: String) throws -> Data {
        let raw = try JSONEncoder().encode(obj)
        return try encryptEnvelope(data: raw, dek: dek, kind: kind, fileId: fileId, compress: true)
    }

    public static func decryptCodable<T: Decodable>(_ type: T.Type, blob: Data, dek: Data, expectedKind: Int?, fileId: String) throws -> T {
        let raw = try decryptEnvelope(blob: blob, dek: dek, expectedKind: expectedKind, fileId: fileId)
        do {
            return try JSONDecoder().decode(type, from: raw)
        } catch {
            throw VaultError.corrupt("JSON 解析失败")
        }
    }

    // MARK: - AES-256-GCM (CryptoKit)

    private static func aesGcmEncrypt(plaintext: Data, key: Data, nonce: Data, aad: Data) throws -> Data {
        guard key.count == 32 && nonce.count == nonceBytes else {
            throw VaultError.corrupt("无效的加密密钥或随机参数")
        }
        let symKey = SymmetricKey(data: key)
        let gcmNonce = try AES.GCM.Nonce(data: nonce)
        let sealed = try AES.GCM.seal(plaintext, using: symKey, nonce: gcmNonce, authenticating: aad)
        var combined = Data(capacity: sealed.ciphertext.count + sealed.tag.count)
        combined.append(sealed.ciphertext)
        combined.append(sealed.tag)
        return combined
    }

    private static func aesGcmDecrypt(ciphertextAndTag: Data, key: Data, nonce: Data, aad: Data) throws -> Data {
        guard key.count == 32 && nonce.count == nonceBytes && ciphertextAndTag.count >= gcmTagBytes else {
            throw VaultError.corrupt("密文长度无效")
        }
        let symKey = SymmetricKey(data: key)
        var combined = Data(capacity: nonce.count + ciphertextAndTag.count)
        combined.append(nonce)
        combined.append(ciphertextAndTag)
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: symKey, authenticating: aad)
    }

    // MARK: - RFC 1950 Zlib Compress / Decompress (`<zlib.h>`, NOT Apple raw-deflate `Compression`!)

    public static func zlibCompress(_ input: Data, level: Int32 = 6) throws -> Data {
        let srcBytes = [UInt8](input)
        var destLen = uLongf(compressBound(uLong(srcBytes.count)))
        var out = [UInt8](repeating: 0, count: max(Int(destLen), 64))
        let rc: Int32 = srcBytes.withUnsafeBufferPointer { srcBuf in
            out.withUnsafeMutableBufferPointer { dstBuf in
                compress2(dstBuf.baseAddress, &destLen, srcBuf.baseAddress, uLong(srcBuf.count), level)
            }
        }
        guard rc == Z_OK else {
            throw VaultError.corrupt("压缩失败")
        }
        return Data(out.prefix(Int(destLen)))
    }

    public static func zlibDecompress(_ input: Data) throws -> Data {
        return try inflateBuffer(input, windowBits: MAX_WBITS)
    }

    internal static func rawDeflateDecompress(_ input: Data) throws -> Data {
        return try inflateBuffer(input, windowBits: -MAX_WBITS)
    }

    private static func inflateBuffer(_ input: Data, windowBits: Int32) throws -> Data {
        guard !input.isEmpty else {
            throw VaultError.corrupt("解压数据为空")
        }
        let src = [UInt8](input)
        return try src.withUnsafeBufferPointer { srcBuf -> Data in
            var stream = z_stream()
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBuf.baseAddress)
            stream.avail_in = uInt(srcBuf.count)
            let initRc = inflateInit2_(&stream, windowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard initRc == Z_OK else {
                throw VaultError.corrupt("解压初始化失败")
            }
            defer { _ = inflateEnd(&stream) }

            var output = Data()
            output.reserveCapacity(max(srcBuf.count * 2, 256))
            var chunk = [UInt8](repeating: 0, count: 16_384)

            while true {
                let stepRc: Int32 = chunk.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunk.count - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxDecompressedBytes {
                        throw VaultError.corrupt("解压数据超过上限")
                    }
                    output.append(chunk, count: produced)
                }
                if stepRc == Z_STREAM_END {
                    break
                }
                if stepRc != Z_OK {
                    throw VaultError.corrupt("解压失败，文件可能已损坏")
                }
                if produced == 0 && stream.avail_in == 0 {
                    throw VaultError.corrupt("解压流截断")
                }
            }
            return output
        }
    }

    // MARK: - Atomic File Write & Backup Exclusion

    public static func excludeFromCloudBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    public static func atomicWriteBytes(to target: URL, data: Data, excludeBackup: Bool = true) throws {
        let fm = FileManager.default
        let dir = target.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tok = randomBytes(6).map { String(format: "%02x", $0) }.joined()
        let tmp = dir.appendingPathComponent(".\(target.lastPathComponent).\(tok).tmp")
        do {
            #if os(iOS)
            try data.write(to: tmp, options: [.completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: tmp, options: [])
            #endif
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: target)
            }
            if excludeBackup {
                excludeFromCloudBackup(target)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw VaultError.ioError("写入文件失败")
        }
    }

    public static func sweepStaleTempFiles(in dirs: [URL], maxAgeSec: TimeInterval = 3600) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-max(0, maxAgeSec))

        func cleanDirectory(_ dir: URL, recurseOneLevel: Bool) {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: []
            ) else { return }
            for item in items {
                let name = item.lastPathComponent
                let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                if vals?.isDirectory == true {
                    if recurseOneLevel && !name.hasPrefix(".") {
                        cleanDirectory(item, recurseOneLevel: false)
                    } else if name.hasPrefix(".restore_") {
                        if maxAgeSec <= 0 || (vals?.contentModificationDate ?? .distantPast) <= cutoff {
                            try? fm.removeItem(at: item)
                        }
                    }
                } else if name.hasPrefix(".") && name.hasSuffix(".tmp") {
                    if maxAgeSec <= 0 || (vals?.contentModificationDate ?? .distantPast) <= cutoff {
                        try? fm.removeItem(at: item)
                    }
                }
            }
        }

        for dir in dirs {
            cleanDirectory(dir, recurseOneLevel: true)
        }
    }
}

// MARK: - Pure-Swift + zlib ZIP_STORED / ZIP_DEFLATED Archive Reader & Writer (for `.rnbak`)

internal enum MinimalZipArchive {
    private static let sigLFH: UInt32 = 0x04034B50
    private static let sigCDH: UInt32 = 0x02014B50
    private static let sigEOCD: UInt32 = 0x06054B50
    internal static let defaultMaxTotalUncompressedBytes: Int = 1_536 * 1024 * 1024
    internal static let defaultMaxSingleEntryBytes: Int = 256 * 1024 * 1024
    internal static let maxStandardZipEntries: Int = Int(UInt16.max)

    static func createStoredZip(entries: [(name: String, data: Data)]) throws -> Data {
        guard entries.count <= maxStandardZipEntries else {
            throw VaultError.ioError("备份文件数量超出上限")
        }
        var out = Data()
        var centralDir = Data()
        var records: [(nameBytes: [UInt8], crc: UInt32, size: UInt32, offset: UInt32)] = []
        records.reserveCapacity(entries.count)

        for entry in entries {
            let nameBytes = [UInt8](entry.name.utf8)
            guard nameBytes.count <= Int(UInt16.max),
                  entry.data.count <= Int(UInt32.max),
                  out.count <= Int(UInt32.max) else {
                throw VaultError.ioError("备份包体积超出上限")
            }
            let crcVal: UInt32 = entry.data.withUnsafeBytes { rawBuf in
                let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress
                return UInt32(zlib.crc32(0, ptr, uInt(entry.data.count)) & 0xFFFF_FFFF)
            }
            let size = UInt32(entry.data.count)
            let offset = UInt32(out.count)

            let lfh = buildLocalFileHeader(nameBytes: nameBytes, crc: crcVal, size: size)
            guard Int64(out.count) + Int64(lfh.count) + Int64(entry.data.count) <= Int64(UInt32.max) else {
                throw VaultError.ioError("备份包体积超出上限")
            }
            out.append(lfh)
            out.append(entry.data)

            records.append((nameBytes, crcVal, size, offset))
        }

        guard out.count <= Int(UInt32.max) else {
            throw VaultError.ioError("备份包体积超出上限")
        }
        let cdOffset = UInt32(out.count)
        appendCentralDirectoryAndEocd(records: records, cdOffset: cdOffset, into: &centralDir)
        out.append(centralDir)
        return out
    }

    static func writeStoredZip(
        fileEntries: [(name: String, fileURL: URL)],
        to destURL: URL,
        excludeBackup: Bool = false
    ) throws -> Int {
        guard fileEntries.count <= maxStandardZipEntries else {
            throw VaultError.ioError("备份文件数量超出上限")
        }
        let fm = FileManager.default
        let dir = destURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tok = VaultCrypto.randomBytes(6).map { String(format: "%02x", $0) }.joined()
        let tmp = dir.appendingPathComponent(".\(destURL.lastPathComponent).\(tok).tmp")

        let created = fm.createFile(atPath: tmp.path, contents: nil)
        #if os(iOS)
        if created {
            try? fm.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: tmp.path
            )
        }
        #endif
        guard created, let outFh = try? FileHandle(forWritingTo: tmp) else {
            try? fm.removeItem(at: tmp)
            throw VaultError.ioError("写入备份文件失败")
        }

        do {
            var outClosed = false
            defer {
                if !outClosed {
                    try? outFh.close()
                }
            }

            var records: [(nameBytes: [UInt8], crc: UInt32, size: UInt32, offset: UInt32)] = []
            records.reserveCapacity(fileEntries.count)
            var currentOffset: Int64 = 0

            for entry in fileEntries {
                let nameBytes = [UInt8](entry.name.utf8)
                guard nameBytes.count <= Int(UInt16.max), currentOffset <= Int64(UInt32.max) else {
                    throw VaultError.ioError("备份包体积超出上限")
                }
                guard let inFh = try? FileHandle(forReadingFrom: entry.fileURL) else {
                    continue
                }
                defer { try? inFh.close() }

                var crcAcc: uLong = zlib.crc32(0, nil, 0)
                var byteLen: Int64 = 0
                while let chunk = try inFh.read(upToCount: 65_536), !chunk.isEmpty {
                    byteLen += Int64(chunk.count)
                    guard byteLen <= Int64(UInt32.max) else {
                        throw VaultError.ioError("备份包体积超出上限")
                    }
                    chunk.withUnsafeBytes { rawBuf in
                        let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress
                        crcAcc = zlib.crc32(crcAcc, ptr, uInt(chunk.count))
                    }
                }

                let crcVal = UInt32(crcAcc & 0xFFFF_FFFF)
                let size32 = UInt32(byteLen)
                let offset32 = UInt32(currentOffset)
                let lfh = buildLocalFileHeader(nameBytes: nameBytes, crc: crcVal, size: size32)
                guard currentOffset + Int64(lfh.count) + byteLen <= Int64(UInt32.max) else {
                    throw VaultError.ioError("备份包体积超出上限")
                }

                try outFh.write(contentsOf: lfh)
                currentOffset += Int64(lfh.count)

                try inFh.seek(toOffset: 0)
                var copied: Int64 = 0
                while let chunk = try inFh.read(upToCount: 65_536), !chunk.isEmpty {
                    copied += Int64(chunk.count)
                    guard copied <= byteLen else {
                        throw VaultError.ioError("备份源文件并发变更")
                    }
                    try outFh.write(contentsOf: chunk)
                }
                guard copied == byteLen else {
                    throw VaultError.ioError("备份源文件读取不完整")
                }
                currentOffset += copied
                records.append((nameBytes, crcVal, size32, offset32))
            }

            guard currentOffset <= Int64(UInt32.max) else {
                throw VaultError.ioError("备份包体积超出上限")
            }
            var tail = Data()
            appendCentralDirectoryAndEocd(records: records, cdOffset: UInt32(currentOffset), into: &tail)
            try outFh.write(contentsOf: tail)
            try outFh.synchronize()
            try outFh.close()
            outClosed = true

            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: destURL)
            }
            if excludeBackup {
                VaultCrypto.excludeFromCloudBackup(destURL)
            }
            return records.count
        } catch let ve as VaultError {
            try? fm.removeItem(at: tmp)
            throw ve
        } catch {
            try? fm.removeItem(at: tmp)
            throw VaultError.ioError("写入备份文件失败")
        }
    }

    private static func buildLocalFileHeader(nameBytes: [UInt8], crc: UInt32, size: UInt32) -> Data {
        var hdr = Data(capacity: 30 + nameBytes.count)
        hdr.appendLE32(sigLFH)
        hdr.appendLE16(20)     // version needed: 2.0
        hdr.appendLE16(0x0800) // UTF-8 filename flag
        hdr.appendLE16(0)      // compression: 0 (ZIP_STORED)
        hdr.appendLE16(0)      // mod time
        hdr.appendLE16(0x0021) // mod date (1980-01-01)
        hdr.appendLE32(crc)
        hdr.appendLE32(size)
        hdr.appendLE32(size)
        hdr.appendLE16(UInt16(nameBytes.count))
        hdr.appendLE16(0)      // extra len
        hdr.append(contentsOf: nameBytes)
        return hdr
    }

    private static func appendCentralDirectoryAndEocd(
        records: [(nameBytes: [UInt8], crc: UInt32, size: UInt32, offset: UInt32)],
        cdOffset: UInt32,
        into out: inout Data
    ) {
        let cdStart = out.count
        for rec in records {
            out.appendLE32(sigCDH)
            out.appendLE16(20)     // version made by
            out.appendLE16(20)     // version needed
            out.appendLE16(0x0800) // UTF-8 flag
            out.appendLE16(0)      // method: STORED
            out.appendLE16(0)
            out.appendLE16(0x0021)
            out.appendLE32(rec.crc)
            out.appendLE32(rec.size)
            out.appendLE32(rec.size)
            out.appendLE16(UInt16(rec.nameBytes.count))
            out.appendLE16(0) // extra
            out.appendLE16(0) // comment
            out.appendLE16(0) // disk start
            out.appendLE16(0) // internal attr
            out.appendLE32(0) // external attr
            out.appendLE32(rec.offset)
            out.append(contentsOf: rec.nameBytes)
        }
        let cdSize = UInt32(clamping: out.count - cdStart)
        let entryCount = UInt16(records.count)
        out.appendLE32(sigEOCD)
        out.appendLE16(0)
        out.appendLE16(0)
        out.appendLE16(entryCount)
        out.appendLE16(entryCount)
        out.appendLE32(cdSize)
        out.appendLE32(cdOffset)
        out.appendLE16(0)
    }

    static func extractAll(
        from archive: Data,
        maxTotalUncompressedBytes: Int = defaultMaxTotalUncompressedBytes,
        maxSingleEntryBytes: Int = defaultMaxSingleEntryBytes,
        maxEntries: Int = maxStandardZipEntries
    ) throws -> [(name: String, data: Data)] {
        var out: [(name: String, data: Data)] = []
        try extractToHandler(
            from: archive,
            maxTotalUncompressedBytes: maxTotalUncompressedBytes,
            maxSingleEntryBytes: maxSingleEntryBytes,
            maxEntries: maxEntries
        ) { name, data in
            out.append((name: name, data: data))
        }
        return out
    }

    static func extractToHandler(
        from archive: Data,
        maxTotalUncompressedBytes: Int = defaultMaxTotalUncompressedBytes,
        maxSingleEntryBytes: Int = defaultMaxSingleEntryBytes,
        maxEntries: Int = maxStandardZipEntries,
        onEntry: (String, Data) throws -> Void
    ) throws {
        guard archive.count >= 22 else {
            throw VaultError.corrupt("备份文件已损坏或格式无效")
        }

        let minEocdPos = max(0, archive.count - 65_557)
        var eocdPos: Int?
        var scan = archive.count - 22
        while scan >= minEocdPos {
            if archive.readLE32(atOffset: scan) == sigEOCD {
                let commentLen = Int(archive.readLE16(atOffset: scan + 20))
                if scan + 22 + commentLen == archive.count {
                    eocdPos = scan
                    break
                }
            }
            scan -= 1
        }
        guard let eocd = eocdPos else {
            throw VaultError.corrupt("备份文件已损坏或格式无效")
        }

        let totalEntries = Int(archive.readLE16(atOffset: eocd + 10))
        guard totalEntries <= maxEntries else {
            throw VaultError.corrupt("备份文件条目数超出上限")
        }
        let cdSize = Int(archive.readLE32(atOffset: eocd + 12))
        let cdOffset = Int(archive.readLE32(atOffset: eocd + 16))
        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= eocd else {
            throw VaultError.corrupt("备份文件目录结构已损坏")
        }

        var pos = cdOffset
        let cdEnd = cdOffset + cdSize
        var cumulativeUncompressed: Int64 = 0

        for _ in 0..<totalEntries {
            guard pos + 46 <= cdEnd, archive.readLE32(atOffset: pos) == sigCDH else {
                throw VaultError.corrupt("备份文件目录项无效")
            }
            let method = archive.readLE16(atOffset: pos + 10)
            let expectedCrc = archive.readLE32(atOffset: pos + 16)
            let compSize = Int(archive.readLE32(atOffset: pos + 20))
            let uncompSize = Int(archive.readLE32(atOffset: pos + 24))
            let nameLen = Int(archive.readLE16(atOffset: pos + 28))
            let extraLen = Int(archive.readLE16(atOffset: pos + 30))
            let commentLen = Int(archive.readLE16(atOffset: pos + 32))
            let lfhOffset = Int(archive.readLE32(atOffset: pos + 42))

            let nameStart = pos + 46
            let nextPos = nameStart + nameLen + extraLen + commentLen
            guard nextPos <= cdEnd else {
                throw VaultError.corrupt("备份文件名越界")
            }
            let nameBase = archive.startIndex + nameStart
            guard let name = String(data: archive[nameBase..<(nameBase + nameLen)], encoding: .utf8) else {
                throw VaultError.corrupt("备份文件名编码无效")
            }
            pos = nextPos

            if name.hasSuffix("/") {
                continue
            }
            guard uncompSize >= 0,
                  uncompSize <= maxSingleEntryBytes,
                  cumulativeUncompressed + Int64(uncompSize) <= Int64(maxTotalUncompressedBytes) else {
                throw VaultError.corrupt("备份文件解压体积超出安全上限")
            }
            guard lfhOffset >= 0, lfhOffset + 30 <= cdOffset, archive.readLE32(atOffset: lfhOffset) == sigLFH else {
                throw VaultError.corrupt("备份文件数据头无效")
            }
            let lfhNameLen = Int(archive.readLE16(atOffset: lfhOffset + 26))
            let lfhExtraLen = Int(archive.readLE16(atOffset: lfhOffset + 28))
            let dataStart = lfhOffset + 30 + lfhNameLen + lfhExtraLen
            let dataEnd = dataStart + compSize
            guard compSize >= 0, dataEnd <= cdOffset else {
                throw VaultError.corrupt("备份文件数据越界")
            }

            let sliceStart = archive.startIndex + dataStart
            let compSlice = Data(archive[sliceStart..<(sliceStart + compSize)])
            let fileData: Data
            switch method {
            case 0:
                fileData = compSlice
            case 8:
                fileData = compSlice.isEmpty ? Data() : try VaultCrypto.rawDeflateDecompress(compSlice)
            default:
                throw VaultError.corrupt("不支持的备份压缩算法")
            }

            guard fileData.count == uncompSize else {
                throw VaultError.corrupt("备份文件大小校验失败")
            }
            cumulativeUncompressed += Int64(fileData.count)
            let gotCrc: UInt32 = fileData.withUnsafeBytes { rawBuf in
                let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress
                return UInt32(zlib.crc32(0, ptr, uInt(fileData.count)) & 0xFFFF_FFFF)
            }
            guard gotCrc == expectedCrc else {
                throw VaultError.corrupt("备份文件已损坏")
            }
            try onEntry(name, fileData)
        }
    }
}

private extension Data {
    mutating func appendLE16(_ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE32(_ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readLE16(atOffset offset: Int) -> UInt16 {
        let base = startIndex + offset
        return UInt16(self[base]) | (UInt16(self[base + 1]) << 8)
    }

    func readLE32(atOffset offset: Int) -> UInt32 {
        let base = startIndex + offset
        return UInt32(self[base])
            | (UInt32(self[base + 1]) << 8)
            | (UInt32(self[base + 2]) << 16)
            | (UInt32(self[base + 3]) << 24)
    }
}
