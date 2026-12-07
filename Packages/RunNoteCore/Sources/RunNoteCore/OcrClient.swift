import Foundation

/// Pure on-device local OCR client routing 100% of health probes, single-image/PDF recognition,
/// and serialized background auto-indexing directly to `OfflineAiEngine.shared` (`v4.4.0`).
public enum OcrClient {
    public static let defaultPort: Int = defaultOcrPort
    public static let maxUploadBytes: Int = 15 * 1024 * 1024

    public struct PingResult: Sendable, Equatable {
        public let ok: Bool
        public let latencyMs: Int
        public let statusText: String
        public let error: String
        public let code: String

        public init(ok: Bool, latencyMs: Int = 0, statusText: String = "", error: String = "", code: String = "") {
            self.ok = ok
            self.latencyMs = latencyMs
            self.statusText = statusText
            self.error = error
            self.code = code
        }
    }

    public struct RecognizeResult: Sendable, Equatable {
        public let ok: Bool
        public let text: String
        public let elapsedMs: Int
        public let error: String
        public let code: String

        public init(ok: Bool, text: String = "", elapsedMs: Int = 0, error: String = "", code: String = "") {
            self.ok = ok
            self.text = text
            self.elapsedMs = elapsedMs
            self.error = error
            self.code = code
        }
    }

    internal typealias AutoIndexSerialQueue = OcrAutoIndexSerialQueue
    private static let autoIndexQueue = AutoIndexSerialQueue()

    // MARK: - Public Ping & Recognize Entrypoints

    public static func ping(config: OcrConfig = OcrConfig()) async -> PingResult {
        OfflineAiEngine.shared.offlinePingOcr()
    }

    public static func ping(host: String = "", port: Int = defaultOcrPort, mode: String = "offline") async -> PingResult {
        OfflineAiEngine.shared.offlinePingOcr()
    }

    public static func isLongScreenshot(_ imageBytes: Data) -> Bool {
        guard let dims = ImageTranscoder.orientedDimensions(of: imageBytes) else { return false }
        return ImageTranscoder.isUltraLongDimensions(width: dims.width, height: dims.height)
    }

    public static func enqueueAutoIndex(
        imageBytes: Data,
        mime: String = "image/jpeg",
        config: OcrConfig = OcrConfig()
    ) async -> RecognizeResult {
        await autoIndexQueue.enqueue {
            await recognize(
                imageBytes: imageBytes,
                mime: mime,
                config: config,
                format: "text",
                timeout: 90.0
            )
        }
    }

    public static func recognizeForAutoIndex(
        imageBytes: Data,
        mime: String = "image/jpeg",
        config: OcrConfig = OcrConfig()
    ) async -> RecognizeResult {
        await enqueueAutoIndex(imageBytes: imageBytes, mime: mime, config: config)
    }

    public static func recognize(
        imageBytes: Data,
        mime: String = "image/jpeg",
        config: OcrConfig = OcrConfig(),
        format: String = "text",
        timeout: TimeInterval = 90.0
    ) async -> RecognizeResult {
        guard !imageBytes.isEmpty else {
            return RecognizeResult(ok: false, error: "图片数据无效", code: "INVALID_IMAGE")
        }
        guard imageBytes.count <= maxUploadBytes else {
            return RecognizeResult(ok: false, error: "文件体积过大", code: "PAYLOAD_TOO_LARGE")
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        let reqFormat = format
        do {
            let res = try await Task.detached(priority: .userInitiated) {
                try OfflineAiEngine.shared.recognizeImageData(imageBytes, format: reqFormat)
            }.value
            let ms = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(domain: "ocr", code: "OK_OFFLINE", stage: "recognize", ok: res.ok, durationMs: ms)
            return res
        } catch let vErr as VaultError {
            let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(domain: "ocr", code: "OFFLINE_ERR", stage: "recognize", ok: false, durationMs: ms)
            return RecognizeResult(ok: false, error: vErr.localizedDescription, code: "OFFLINE_ERR")
        } catch {
            let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(domain: "ocr", code: "OFFLINE_ERR", stage: "recognize", ok: false, durationMs: ms)
            return RecognizeResult(ok: false, error: "识别失败", code: "OFFLINE_ERR")
        }
    }
}

internal actor OcrAutoIndexSerialQueue {
    private var tail: Task<Void, Never>?

    func enqueue(_ operation: @escaping @Sendable () async -> OcrClient.RecognizeResult) async -> OcrClient.RecognizeResult {
        if Task.isCancelled {
            return OcrClient.RecognizeResult(ok: false, error: "已取消", code: "CANCELLED")
        }
        let previous = tail
        let current = Task<OcrClient.RecognizeResult, Never> {
            if let previous {
                await previous.value
            }
            if Task.isCancelled {
                return OcrClient.RecognizeResult(ok: false, error: "已取消", code: "CANCELLED")
            }
            return await operation()
        }
        tail = Task<Void, Never> {
            _ = await current.value
        }
        return await withTaskCancellationHandler {
            await current.value
        } onCancel: {
            current.cancel()
        }
    }
}
