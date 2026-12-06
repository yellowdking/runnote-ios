import CommonCrypto
import CryptoKit
import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

public enum NotePrivacyLockEngine {
    public static let defaultIterations: Int = 120_000
    public static let saltByteCount: Int = 16
    public static let derivedKeyByteCount: Int = 32
    public static let minPasscodeLength: Int = 4

    public static func pbkdf2HmacSha256(
        password: Data,
        salt: Data,
        iterations: Int,
        keyLen: Int = 32
    ) throws -> Data {
        guard keyLen > 0, iterations > 0, !salt.isEmpty else {
            throw VaultError.invalidArgument("口令参数无效")
        }
        var pwdChars: [Int8] = password.isEmpty ? [0] : password.map { Int8(bitPattern: $0) }
        let pwdLen = password.count
        defer {
            for idx in pwdChars.indices {
                pwdChars[idx] = 0
            }
        }
        let saltBytes = [UInt8](salt)
        var derived = [UInt8](repeating: 0, count: keyLen)
        let status: Int32 = pwdChars.withUnsafeBufferPointer { pwdBuf in
            saltBytes.withUnsafeBufferPointer { saltBuf in
                derived.withUnsafeMutableBufferPointer { outBuf in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pwdBuf.baseAddress,
                        pwdLen,
                        saltBuf.baseAddress,
                        saltBuf.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        outBuf.baseAddress,
                        outBuf.count
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw VaultError.corrupt("密钥派生失败")
        }
        return Data(derived)
    }

    public static func computeVerifierData(
        noteId: String,
        passcode: String,
        saltData: Data,
        iterations: Int
    ) throws -> Data {
        let cleanId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty, iterations > 0, !saltData.isEmpty else {
            throw VaultError.invalidArgument("口令参数无效")
        }
        var passwordBytes: Data? = Data(passcode.utf8)
        defer { VaultCrypto.zeroData(&passwordBytes) }

        var dk: Data? = try pbkdf2HmacSha256(
            password: passwordBytes!,
            salt: saltData,
            iterations: iterations,
            keyLen: derivedKeyByteCount
        )
        defer { VaultCrypto.zeroData(&dk) }

        let contextBytes = Data("runnote:note-lock:v1:\(cleanId)".utf8)
        let mac = HMAC<SHA256>.authenticationCode(
            for: contextBytes,
            using: SymmetricKey(data: dk!)
        )
        return Data(mac)
    }

    public static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == derivedKeyByteCount && b.count == derivedKeyByteCount else {
            return false
        }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    public static func createNoteLockInfo(
        noteId: String,
        passcode: String,
        biometricAllowed: Bool = true,
        iterations: Int = defaultIterations,
        saltData: Data? = nil,
        nowIso: String = NoteCodec.utcNowIso()
    ) throws -> NoteLockInfo {
        let cleanId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            throw VaultError.invalidArgument("无效的笔记 ID")
        }
        guard passcode.count >= minPasscodeLength else {
            throw VaultError.invalidArgument("口令至少 4 位")
        }
        let effSalt = saltData ?? VaultCrypto.generateSalt(saltByteCount)
        guard !effSalt.isEmpty else {
            throw VaultError.invalidArgument("口令参数无效")
        }
        let effIterations = max(1, iterations)
        let verifierData = try computeVerifierData(
            noteId: cleanId,
            passcode: passcode,
            saltData: effSalt,
            iterations: effIterations
        )
        let resolvedIso = nowIso.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? NoteCodec.utcNowIso()
            : nowIso
        return NoteLockInfo(
            enabled: true,
            salt: effSalt.base64EncodedString(),
            iterations: effIterations,
            verifier: verifierData.base64EncodedString(),
            biometricAllowed: biometricAllowed,
            updatedAt: resolvedIso
        )
    }

    public static func verifyNotePasscode(
        noteId: String,
        passcode: String,
        lockInfo: NoteLockInfo
    ) -> Bool {
        guard lockInfo.enabled,
              lockInfo.iterations > 0,
              !passcode.isEmpty,
              let saltData = decodeBase64Flexible(lockInfo.salt),
              !saltData.isEmpty,
              let expectedVerifier = decodeVerifierBytes(lockInfo.verifier),
              expectedVerifier.count == derivedKeyByteCount else {
            return false
        }
        guard let candidateVerifier = try? computeVerifierData(
            noteId: noteId,
            passcode: passcode,
            saltData: saltData,
            iterations: lockInfo.iterations
        ) else {
            return false
        }
        return constantTimeEquals(candidateVerifier, expectedVerifier)
    }

    public static func canUseBiometrics() -> Bool {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        var authError: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
        #else
        return false
        #endif
    }

    public static func biometricSymbolName() -> String {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        var authError: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
        if context.biometryType == .touchID {
            return "touchid"
        }
        return "faceid"
        #else
        return "faceid"
        #endif
    }

    public static func evaluateBiometrics(reason: String = "解锁笔记") async -> Bool {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.localizedCancelTitle = "口令"
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) else {
            return false
        }
        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveReason = trimmedReason.isEmpty ? "解锁笔记" : trimmedReason
        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: effectiveReason
            )
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    internal static func decodeBase64Flexible(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let std = Data(base64Encoded: trimmed) {
            return std
        }
        var b64 = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 {
            b64 += String(repeating: "=", count: 4 - rem)
        }
        return Data(base64Encoded: b64)
    }

    internal static func decodeVerifierBytes(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count == 64 {
            var bytes = Data(capacity: 32)
            var idx = trimmed.startIndex
            var validHex = true
            while idx < trimmed.endIndex {
                let next = trimmed.index(idx, offsetBy: 2)
                if let b = UInt8(trimmed[idx..<next], radix: 16) {
                    bytes.append(b)
                } else {
                    validHex = false
                    break
                }
                idx = next
            }
            if validHex && bytes.count == 32 {
                return bytes
            }
        }
        if let decoded = decodeBase64Flexible(trimmed), decoded.count == derivedKeyByteCount {
            return decoded
        }
        return nil
    }
}
