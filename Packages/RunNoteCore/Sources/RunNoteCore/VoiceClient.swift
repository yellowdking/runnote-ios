import Foundation

public let defaultVoicePort: Int = 18630

public let supportedTranslateLangs: [(key: String, label: String)] = [
    ("zh", "中文"),
    ("en", "英语"),
    ("ja", "日语"),
    ("ko", "韩语"),
]

public struct VoiceConfig: Codable, Sendable, Equatable {
    public var mode: String {
        didSet {
            if mode != RelayGate.modeOffline {
                mode = RelayGate.modeOffline
            }
        }
    }
    public var host: String {
        didSet {
            if !host.isEmpty {
                host = ""
            }
        }
    }
    public var port: Int

    public var configured: Bool {
        true
    }

    public var statusText: String {
        RelayGate.statusLabel(mode: RelayGate.modeOffline)
    }

    public init(mode: String = "offline", host: String = "", port: Int = defaultVoicePort) {
        self.mode = RelayGate.modeOffline
        self.host = ""
        self.port = defaultVoicePort
    }

    enum CodingKeys: String, CodingKey {
        case mode, host, port
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _ = try? c.decodeIfPresent(String.self, forKey: .mode)
        _ = try? c.decodeIfPresent(String.self, forKey: .host)
        _ = try? c.decodeIfPresent(Int.self, forKey: .port)
        self.mode = RelayGate.modeOffline
        self.host = ""
        self.port = defaultVoicePort
    }
}

public struct VoiceSegment: Codable, Sendable, Equatable, Identifiable {
    public var id: String { assetId }
    public var assetId: String
    public var mime: String
    public var durationMs: Int64
    public var createdAt: String

    public init(assetId: String, mime: String = "audio/mp4", durationMs: Int64 = 0, createdAt: String = "") {
        self.assetId = assetId.lowercased()
        self.mime = mime
        self.durationMs = max(0, durationMs)
        self.createdAt = createdAt
    }
}

public struct VoiceTranslation: Codable, Sendable, Equatable {
    public var targetLang: String
    public var text: String

    public init(targetLang: String = "en", text: String = "") {
        self.targetLang = targetLang
        self.text = text
    }
}

public struct VoiceAnnotation: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var timestampMs: Int64
    public var text: String
    public var createdAt: String

    public init(id: String, timestampMs: Int64 = 0, text: String = "", createdAt: String = "") {
        self.id = id
        self.timestampMs = max(0, timestampMs)
        self.text = text
        self.createdAt = createdAt
    }
}

public struct VoiceClipData: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var segments: [VoiceSegment]
    public var durationMs: Int64
    public var transcript: String
    public var transcriptSegments: [TranscriptSegment]
    public var translation: VoiceTranslation?
    public var annotations: [VoiceAnnotation]
    public var summaryNote: String

    public init(
        id: String = "voice",
        title: String = "语音片段",
        segments: [VoiceSegment] = [],
        durationMs: Int64 = 0,
        transcript: String = "",
        transcriptSegments: [TranscriptSegment] = [],
        translation: VoiceTranslation? = nil,
        annotations: [VoiceAnnotation] = [],
        summaryNote: String = ""
    ) {
        self.id = id
        self.title = title
        self.segments = segments
        self.durationMs = max(0, durationMs)
        self.transcript = transcript
        self.transcriptSegments = transcriptSegments
        self.translation = translation
        self.annotations = annotations
        self.summaryNote = summaryNote
    }
}

public func formatAudioDurationMs(_ ms: Int64) -> String {
    let totalSec = max(0, ms) / 1000
    let h = totalSec / 3600
    let m = (totalSec % 3600) / 60
    let s = totalSec % 60
    if h > 0 {
        return String(format: "%lld:%02lld:%02lld", h, m, s)
    }
    return String(format: "%02lld:%02lld", m, s)
}

public func parseVoiceNoteContent(_ content: [String: JSONValue]) -> VoiceClipData {
    var segs: [VoiceSegment] = []
    if let rawSegs = content["segments"]?.arrayValue {
        for item in rawSegs {
            guard let obj = item.objectValue else { continue }
            let aid = (obj["assetId"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard NoteCodec.isValidAssetId(aid) else { continue }
            let mime = (obj["mime"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let dur = Int64(obj["durationMs"]?.doubleValue ?? Double(obj["durationMs"]?.intValue ?? 0))
            let created = (obj["createdAt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            segs.append(VoiceSegment(assetId: aid, mime: mime.isEmpty ? "audio/mp4" : mime, durationMs: max(0, dur), createdAt: created))
        }
    }
    let rawDur = Int64(content["durationMs"]?.doubleValue ?? Double(content["durationMs"]?.intValue ?? 0))
    let sumDur = segs.reduce(Int64(0)) { $0 + $1.durationMs }
    let totalDur = rawDur > 0 ? rawDur : sumDur

    let transcript = content["transcript"]?.stringValue ?? ""
    var tSegs: [TranscriptSegment] = []
    if let rawTSegs = content["transcriptSegments"]?.arrayValue {
        for item in rawTSegs {
            if let parsedSeg = TranscriptSegment.fromJSONValue(item) {
                tSegs.append(parsedSeg)
            }
        }
    }

    var translation: VoiceTranslation?
    if let trObj = content["translation"]?.objectValue {
        let tText = (trObj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tLang = (trObj["targetLang"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !tText.isEmpty {
            translation = VoiceTranslation(targetLang: tLang.isEmpty ? "en" : tLang, text: tText)
        }
    }

    var anns: [VoiceAnnotation] = []
    if let rawAnns = content["annotations"]?.arrayValue {
        for item in rawAnns {
            guard let obj = item.objectValue else { continue }
            let txt = (obj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { continue }
            let rawId = (obj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let id = rawId.isEmpty ? "ann-\(UUID().uuidString.prefix(8).lowercased())" : rawId
            let ts = Int64(obj["timestampMs"]?.doubleValue ?? Double(obj["timestampMs"]?.intValue ?? 0))
            let created = (obj["createdAt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            anns.append(VoiceAnnotation(id: id, timestampMs: max(0, ts), text: txt, createdAt: created))
        }
    }
    anns.sort { $0.timestampMs < $1.timestampMs }

    let summaryNote = content["summaryNote"]?.stringValue ?? ""
    let clipId = (content["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let clipTitle = (content["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return VoiceClipData(
        id: clipId.isEmpty ? "voice" : clipId,
        title: clipTitle.isEmpty ? "语音片段" : clipTitle,
        segments: segs,
        durationMs: max(0, totalDur),
        transcript: transcript,
        transcriptSegments: tSegs,
        translation: translation,
        annotations: anns,
        summaryNote: summaryNote
    )
}

public func encodeVoiceNoteContent(_ data: VoiceClipData, includeClipMeta: Bool = false) -> [String: JSONValue] {
    var out: [String: JSONValue] = [:]
    if includeClipMeta {
        out["id"] = .string(data.id)
        if !data.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out["title"] = .string(data.title)
        }
    }
    out["segments"] = .array(data.segments.map { seg in
        var obj: [String: JSONValue] = [
            "assetId": .string(seg.assetId.lowercased()),
            "mime": .string(seg.mime),
            "durationMs": .int(seg.durationMs),
        ]
        if !seg.createdAt.isEmpty { obj["createdAt"] = .string(seg.createdAt) }
        return .object(obj)
    })
    let sumDur = data.segments.reduce(Int64(0)) { $0 + $1.durationMs }
    out["durationMs"] = .int(data.durationMs > 0 ? data.durationMs : sumDur)
    out["transcript"] = .string(data.transcript)
    out["transcriptSegments"] = .array(data.transcriptSegments.map { $0.toJSONValue() })
    if let tr = data.translation, !tr.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        out["translation"] = .object([
            "targetLang": .string(tr.targetLang),
            "text": .string(tr.text),
        ])
    } else {
        out["translation"] = .null
    }
    let sortedAnns = data.annotations.sorted { $0.timestampMs < $1.timestampMs }
    out["annotations"] = .array(sortedAnns.map { ann in
        var obj: [String: JSONValue] = [
            "id": .string(ann.id),
            "timestampMs": .int(ann.timestampMs),
            "text": .string(ann.text),
        ]
        if !ann.createdAt.isEmpty { obj["createdAt"] = .string(ann.createdAt) }
        return .object(obj)
    })
    out["summaryNote"] = .string(data.summaryNote)
    return out
}

public func parseTextVoiceClips(_ content: [String: JSONValue]) -> [VoiceClipData] {
    guard let arr = content["voiceClips"]?.arrayValue else { return [] }
    var out: [VoiceClipData] = []
    for item in arr {
        guard let obj = item.objectValue else { continue }
        let id = (obj["id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, NoteCodec.isValidSafeId(id) else { continue }
        var parsed = parseVoiceNoteContent(obj)
        parsed.id = id
        out.append(parsed)
    }
    return out
}

/// Pure on-device speech transcription & 4-language translation client routing 100% of calls
/// directly to `OfflineAiEngine.shared` (`v4.4.0`).
public enum VoiceClient {
    public static let defaultPort: Int = defaultVoicePort
    public static let maxAudioUploadBytes: Int = 50 * 1024 * 1024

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

    public struct TranscribeResult: Sendable, Equatable {
        public let ok: Bool
        public let text: String
        public let segments: [TranscriptSegment]
        public let durationSec: Double
        public let error: String
        public let code: String

        public init(
            ok: Bool,
            text: String = "",
            segments: [TranscriptSegment] = [],
            durationSec: Double = 0.0,
            error: String = "",
            code: String = ""
        ) {
            self.ok = ok
            self.text = text
            self.segments = segments
            self.durationSec = durationSec
            self.error = error
            self.code = code
        }
    }

    public struct TranslateResult: Sendable, Equatable {
        public let ok: Bool
        public let text: String
        public let sourceLang: String
        public let targetLang: String
        public let error: String
        public let code: String

        public init(
            ok: Bool,
            text: String = "",
            sourceLang: String = "auto",
            targetLang: String = "en",
            error: String = "",
            code: String = ""
        ) {
            self.ok = ok
            self.text = text
            self.sourceLang = sourceLang
            self.targetLang = targetLang
            self.error = error
            self.code = code
        }
    }

    public static func ping(config: VoiceConfig = VoiceConfig()) async -> PingResult {
        OfflineAiEngine.shared.offlinePingVoice()
    }

    public static func ping(host: String = "", port: Int = defaultVoicePort, mode: String = "offline") async -> PingResult {
        OfflineAiEngine.shared.offlinePingVoice()
    }

    public static func transcribeBytes(
        audioBytes: Data,
        mime: String = "audio/mp4",
        config: VoiceConfig = VoiceConfig(),
        lang: String = "zh",
        diarize: Bool = true
    ) async -> TranscribeResult {
        guard !audioBytes.isEmpty else {
            return TranscribeResult(ok: false, error: "录音数据为空", code: "EMPTY")
        }
        guard audioBytes.count <= maxAudioUploadBytes else {
            return TranscribeResult(ok: false, error: "单段音频过大", code: "TOO_LARGE")
        }
        let lowerMime = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ext: String = {
            if lowerMime.contains("mpeg") || lowerMime.contains("mp3") { return "mp3" }
            if lowerMime.contains("wav") { return "wav" }
            if lowerMime.contains("aac") { return "aac" }
            if lowerMime.contains("ogg") { return "ogg" }
            if lowerMime.contains("quicktime") || lowerMime.contains("mov") { return "mov" }
            if lowerMime.contains("video/mp4") { return "mp4" }
            return "m4a"
        }()
        let cleanLang = lang.trimmingCharacters(in: .whitespacesAndNewlines)
        let effLang = cleanLang.isEmpty ? "auto" : cleanLang
        let startNs = DispatchTime.now().uptimeNanoseconds
        do {
            let res = try await OfflineAiEngine.shared.transcribeAudioData(
                audioBytes,
                fileExtension: ext,
                language: effLang,
                diarize: diarize
            )
            let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(domain: "voice", code: res.ok ? "OK_OFFLINE" : res.code, stage: "transcribe", ok: res.ok, durationMs: ms)
            return res
        } catch is CancellationError {
            return TranscribeResult(ok: false, error: "已取消", code: "CANCELLED")
        } catch {
            let ms = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(domain: "voice", code: "OFFLINE_ERR", stage: "transcribe", ok: false, durationMs: ms)
            return TranscribeResult(ok: false, error: "转写失败", code: "OFFLINE_ERR")
        }
    }

    public static func translateText(
        text: String,
        targetLang: String,
        sourceLang: String = "auto",
        config: VoiceConfig = VoiceConfig()
    ) async -> TranslateResult {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            return TranslateResult(ok: false, error: "待翻译内容为空", code: "EMPTY")
        }
        let cleanTarget = targetLang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["zh", "en", "ja", "ko"].contains(cleanTarget) else {
            return TranslateResult(ok: false, error: "不支持的目标语言", code: "INVALID_LANG")
        }
        let detectedSrc = OfflineAiEngine.shared.detectSourceLanguage(cleanText, targetLang: cleanTarget)
        if OfflineAiEngine.shared.resolveTranslationLanguages(for: cleanText, targetLang: cleanTarget) == nil {
            return TranslateResult(ok: true, text: cleanText, sourceLang: detectedSrc, targetLang: cleanTarget)
        }
        return TranslateResult(
            ok: false,
            sourceLang: detectedSrc,
            targetLang: cleanTarget,
            error: "当前系统版本暂不支持离线翻译",
            code: "OFFLINE_UI_REQUIRED"
        )
    }
}
