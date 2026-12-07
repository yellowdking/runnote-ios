import CryptoKit
import Foundation

/// Unified relay mode normalization, default-block policy, passcode verification, and concise status labels.
public enum RelayGate {
    public static let modeOffline = "offline"
    public static let modeBuiltin = "builtin"
    public static let modeBuiltinCn = "builtin_cn"
    public static let modeCustom = "custom"

    public static let supportedModes: Set<String> = [
        modeOffline,
        modeBuiltin,
        modeBuiltinCn,
        modeCustom,
    ]

    private static let cnRelayPassSha256 = "3653351a69ff17d6cc59561cc83999e5e727b8d65a900def8baf079d3a64328a"

    public static func normalizeMode(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch cleaned {
        case modeOffline:
            return modeOffline
        case modeBuiltinCn:
            return modeBuiltinCn
        case modeCustom:
            return modeCustom
        case modeBuiltin:
            return modeBuiltin
        default:
            return modeBuiltin
        }
    }

    public static func isDefaultBlocked(_ mode: String) -> Bool {
        normalizeMode(mode) == modeBuiltin
    }

    public static func isRelayActive(_ mode: String) -> Bool {
        let normalized = normalizeMode(mode)
        return normalized == modeBuiltinCn || normalized == modeCustom
    }

    public static func verifyPasscode(_ input: String) -> Bool {
        let cand = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cand.isEmpty else { return false }
        let digest = SHA256.hash(data: Data("runnote:cn-relay:\(cand)".utf8))
        let chars = Array("0123456789abcdef".utf8)
        var hexBytes = [UInt8](repeating: 0, count: 64)
        for (i, b) in digest.enumerated() {
            hexBytes[i * 2] = chars[Int(b >> 4)]
            hexBytes[i * 2 + 1] = chars[Int(b & 0x0F)]
        }
        let expected = Array(cnRelayPassSha256.utf8)
        guard hexBytes.count == expected.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(hexBytes, expected) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

    public static func statusLabel(mode: String, customEndpoint: String = "") -> String {
        switch normalizeMode(mode) {
        case modeOffline:
            return "本地离线"
        case modeBuiltinCn:
            return "真·官方中继"
        case modeCustom:
            let cleanEndpoint = customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleanEndpoint.isEmpty ? "未配置自定义中继" : "自定义中继"
        default:
            return "官方中继"
        }
    }
}

/// Deterministic 7-tap gesture tracker within a bounded inter-tap window (`2.5s` default).
public struct SevenTapTracker: Sendable, Equatable {
    public let windowSeconds: TimeInterval
    public let threshold: Int
    public private(set) var tapCount: Int = 0
    private var lastTapAt: TimeInterval?

    public init(windowSeconds: TimeInterval = 2.5, threshold: Int = 7) {
        self.windowSeconds = max(0.05, windowSeconds)
        self.threshold = max(1, threshold)
    }

    public mutating func registerTap(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if let prev = lastTapAt, now >= prev, (now - prev) <= windowSeconds {
            tapCount += 1
        } else {
            tapCount = 1
        }
        lastTapAt = now

        if tapCount >= threshold {
            reset()
            return true
        }
        return false
    }

    public mutating func reset() {
        tapCount = 0
        lastTapAt = nil
    }
}
