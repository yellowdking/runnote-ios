import CoreGraphics
import Foundation
import ImageIO
import PDFKit
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif
#if canImport(Speech)
import Speech
#endif
#if canImport(Vision)
import Vision
#endif

public typealias OcrResult = OcrClient.RecognizeResult
public typealias VoiceTranscribeResult = VoiceClient.TranscribeResult
public typealias VoiceTranscriptSegment = TranscriptSegment

/// Built-in 100% on-device offline AI engine powered by Apple `Vision`, `Speech`, and `NaturalLanguage` (`v3.6.0`).
public final class OfflineAiEngine: @unchecked Sendable {
    public static let shared = OfflineAiEngine()

    private let ocrQueue = DispatchQueue(label: "com.yellowdking.runnote.offline.ocr", qos: .userInitiated)

    public init() {}

    // MARK: - Offline Health Probes

    public func offlinePingOcr() -> OcrClient.PingResult {
        #if canImport(Vision)
        DiagLogger.shared.record(domain: "ocr", code: "OK_OFFLINE", stage: "ping", ok: true, durationMs: 0)
        return OcrClient.PingResult(ok: true, latencyMs: 0, statusText: "已就绪")
        #else
        DiagLogger.shared.record(domain: "ocr", code: "UNSUPPORTED", stage: "ping", ok: false)
        return OcrClient.PingResult(ok: false, error: "当前设备不支持", code: "UNSUPPORTED")
        #endif
    }

    public func offlinePingVoice() -> VoiceClient.PingResult {
        #if canImport(Speech)
        DiagLogger.shared.record(domain: "voice", code: "OK_OFFLINE", stage: "ping", ok: true, durationMs: 0)
        return VoiceClient.PingResult(ok: true, latencyMs: 0, statusText: "已就绪")
        #else
        DiagLogger.shared.record(domain: "voice", code: "UNSUPPORTED", stage: "ping", ok: false)
        return VoiceClient.PingResult(ok: false, error: "当前设备不支持", code: "UNSUPPORTED")
        #endif
    }

    // MARK: - 1. On-Device Offline OCR (ImageIO + Vision + Layout Table/Formula Engine)

    public func recognizeImageLayoutData(_ imageData: Data) throws -> OcrLayoutResult {
        guard !imageData.isEmpty else {
            throw VaultError.invalidArgument("图片数据无效")
        }
        return try ocrQueue.sync {
            try OcrLayoutEngine.recognizeLayout(imageData: imageData)
        }
    }

    public func recognizeImageData(_ imageData: Data, format: String = "text") throws -> OcrResult {
        guard !imageData.isEmpty else {
            throw VaultError.invalidArgument("图片数据无效")
        }
        let cleanFmt = format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleanFmt == "markdown" || cleanFmt == "md" || cleanFmt == "table" {
            let layout = try recognizeImageLayoutData(imageData)
            let chosen = layout.markdown.isEmpty ? layout.plainText : layout.markdown
            return OcrResult(ok: true, text: chosen, elapsedMs: layout.elapsedMs)
        }
        return try ocrQueue.sync {
            try performRecognizeImageData(imageData)
        }
    }

    private func performRecognizeImageData(_ imageData: Data) throws -> OcrResult {
        #if canImport(Vision)
        let startNs = DispatchTime.now().uptimeNanoseconds

        if ImageTranscoder.isPdfBytes(imageData) {
            guard let doc = PDFDocument(data: imageData), doc.pageCount > 0 else {
                throw VaultError.invalidArgument("读取文件失败")
            }
            if doc.isLocked {
                throw VaultError.invalidArgument("文件已加密")
            }
            var pageTexts: [String] = []
            let maxPages = min(doc.pageCount, 50)
            for idx in 0..<maxPages {
                let pageText: String? = autoreleasepool {
                    guard let page = doc.page(at: idx),
                          let cgImg = PdfZoneProcessor.renderUprightPageCGImage(page, maxEdge: 2200) else {
                        return nil
                    }
                    return try? recognizeCGImage(cgImg, orientation: .up)
                }
                if let clean = pageText?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty {
                    pageTexts.append(clean)
                }
            }
            let elapsedMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            let joined = pageTexts.joined(separator: "\n\n")
            return OcrResult(ok: true, text: joined, elapsedMs: elapsedMs)
        }

        let recognizedText: String = try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
                  let rawCG = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw VaultError.invalidArgument("图片数据无效")
            }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let rawOrientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
            let cgOrientation = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up

            // If image is an ultra-long vertical screenshot, normalize upright & slice vertically to preserve glyph clarity
            let swapDims = (5...8).contains(Int(rawOrientation))
            let orientedW = swapDims ? rawCG.height : rawCG.width
            let orientedH = swapDims ? rawCG.width : rawCG.height
            if orientedH > 3600 && orientedH > orientedW * 2 {
                if let (normBytes, _) = try? ImageTranscoder.normalizeForOcr(imageData),
                   let normSrc = CGImageSourceCreateWithData(normBytes as CFData, nil),
                   let uprightCG = CGImageSourceCreateImageAtIndex(normSrc, 0, nil) {
                    return try recognizeTallCGImageInTiles(uprightCG)
                }
            }

            return try recognizeCGImage(rawCG, orientation: cgOrientation)
        }

        let elapsedMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
        let cleanText = recognizedText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return OcrResult(ok: true, text: cleanText, elapsedMs: elapsedMs)
        #else
        throw VaultError.ioError("当前设备不支持")
        #endif
    }

    #if canImport(Vision)
    private func recognizeTallCGImageInTiles(_ uprightCG: CGImage) throws -> String {
        let totalW = uprightCG.width
        let totalH = uprightCG.height
        let tileH = 2600
        let overlap = 140
        let step = max(400, tileH - overlap)

        var allLines: [String] = []
        var y = 0
        while y < totalH {
            let curH = min(tileH, totalH - y)
            let cropRect = CGRect(x: 0, y: y, width: totalW, height: curH)
            if let tileCG = uprightCG.cropping(to: cropRect) {
                let chunk = (try? recognizeCGImage(tileCG, orientation: .up)) ?? ""
                let chunkLines = chunk
                    .components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                for line in chunkLines {
                    let recentTail = allLines.suffix(3)
                    if !recentTail.contains(line) {
                        allLines.append(line)
                    }
                }
            }
            if y + curH >= totalH { break }
            y += step
        }
        return allLines.joined(separator: "\n")
    }

    private func recognizeCGImage(_ cgImage: CGImage, orientation: CGImagePropertyOrientation) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request])

        guard let observations = request.results, !observations.isEmpty else {
            return ""
        }

        struct TextBox {
            let text: String
            let minX: CGFloat
            let midY: CGFloat
            let height: CGFloat
        }

        var boxes: [TextBox] = []
        boxes.reserveCapacity(observations.count)
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let bb = obs.boundingBox
            boxes.append(
                TextBox(
                    text: trimmed,
                    minX: bb.minX,
                    midY: bb.midY,
                    height: max(0.002, bb.height)
                )
            )
        }
        guard !boxes.isEmpty else { return "" }

        // Vision boundingBox uses bottom-left origin (y=1 at top, y=0 at bottom).
        boxes.sort { a, b in
            if abs(a.midY - b.midY) > min(a.height, b.height) * 0.55 {
                return a.midY > b.midY
            }
            return a.minX < b.minX
        }

        var groupedRows: [[TextBox]] = []
        for box in boxes {
            if let lastIdx = groupedRows.indices.last {
                let row = groupedRows[lastIdx]
                let avgMidY = row.reduce(CGFloat(0)) { $0 + $1.midY } / CGFloat(row.count)
                let avgH = row.reduce(CGFloat(0)) { $0 + $1.height } / CGFloat(row.count)
                if abs(box.midY - avgMidY) <= min(box.height, avgH) * 0.55 {
                    groupedRows[lastIdx].append(box)
                    continue
                }
            }
            groupedRows.append([box])
        }

        var lines: [String] = []
        lines.reserveCapacity(groupedRows.count)
        for var row in groupedRows {
            row.sort { $0.minX < $1.minX }
            var lineText = ""
            for item in row {
                if lineText.isEmpty {
                    lineText = item.text
                } else {
                    lineText = Self.joinAdjacentTokens(lineText, item.text)
                }
            }
            if !lineText.isEmpty {
                lines.append(lineText)
            }
        }
        return lines.joined(separator: "\n")
    }
    #endif

    // MARK: - 2. On-Device Multilingual Offline ASR + Speaker Diarization (Speech Framework + Accelerate)

    public static let supportedAsrLanguages: [(key: String, label: String)] = [
        ("auto", "自动"),
        ("zh-CN", "普通话"),
        ("yue-CN", "粤语"),
        ("en-US", "英语"),
        ("ja-JP", "日语"),
        ("ko-KR", "韩语"),
    ]

    public func transcribeAudioData(
        _ audioData: Data,
        fileExtension: String = "m4a",
        language: String = "zh-CN",
        diarize: Bool = true
    ) async throws -> VoiceTranscribeResult {
        guard !audioData.isEmpty else {
            return VoiceTranscribeResult(ok: false, error: "录音数据为空", code: "EMPTY")
        }
        try Task.checkCancellation()

        let safeExt = Self.sanitizeFileExtension(fileExtension)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rn_asr_\(UUID().uuidString).\(safeExt)")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }
        try audioData.write(to: tempURL, options: .atomic)
        return try await transcribeMediaURL(tempURL, language: language, diarize: diarize)
    }

    public func transcribeMediaURL(
        _ mediaURL: URL,
        language: String = "auto",
        diarize: Bool = true
    ) async throws -> VoiceTranscribeResult {
        try Task.checkCancellation()

        #if canImport(Speech)
        let authStatus = await Self.resolveSpeechAuthorization()
        guard authStatus == .authorized else {
            return VoiceTranscribeResult(ok: false, error: "请在系统设置开启语音识别权限", code: "SPEECH_AUTH_DENIED")
        }

        let candidateLocales = Self.resolveCandidateSpeechLocales(language)
        var recognizers: [SFSpeechRecognizer] = []
        var seenLocaleIds = Set<String>()
        for locId in candidateLocales {
            if let rec = SFSpeechRecognizer(locale: Locale(identifier: locId)),
               rec.isAvailable,
               seenLocaleIds.insert(rec.locale.identifier).inserted {
                recognizers.append(rec)
            }
        }
        if recognizers.isEmpty {
            for fallbackId in ["zh-CN", "en-US"] {
                if let rec = SFSpeechRecognizer(locale: Locale(identifier: fallbackId)),
                   seenLocaleIds.insert(rec.locale.identifier).inserted {
                    recognizers.append(rec)
                }
            }
        }
        guard !recognizers.isEmpty else {
            return VoiceTranscribeResult(ok: false, error: "语音识别不可用", code: "UNAVAILABLE")
        }

        var chosenTranscription: SFTranscription?
        for (idx, recognizer) in recognizers.enumerated() {
            try Task.checkCancellation()
            do {
                let candidate = try await Self.runSingleRecognizer(recognizer, url: mediaURL)
                let trimmed = candidate.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty || !candidate.segments.isEmpty {
                    chosenTranscription = candidate
                    break
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if idx == recognizers.count - 1 {
                    return VoiceTranscribeResult(ok: false, error: "未识别到语音内容", code: "ASR_FAILED")
                }
            }
        }

        guard let transcription = chosenTranscription else {
            return VoiceTranscribeResult(ok: false, error: "未识别到语音内容", code: "EMPTY_SPEECH")
        }

        let fullText = transcription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTokens: [(substring: String, timestamp: TimeInterval, duration: TimeInterval)] =
            transcription.segments.map { ($0.substring, $0.timestamp, $0.duration) }
        var grouped = Self.groupSpeechSegments(rawTokens, fallbackText: fullText)
        let maxEndMs = grouped.last?.endMs ?? 0
        let durationSec = Double(maxEndMs) / 1000.0

        if fullText.isEmpty && grouped.isEmpty {
            return VoiceTranscribeResult(ok: false, error: "未识别到语音内容", code: "EMPTY_SPEECH")
        }

        let baseText = fullText.isEmpty
            ? grouped.map(\.text).joined(separator: " ")
            : fullText

        if diarize && !grouped.isEmpty {
            #if canImport(AVFoundation)
            if let mono16k = try? OfflineVoicePlusEngine.decodeAudioURLToMono16k(mediaURL), !mono16k.isEmpty {
                grouped = OfflineVoicePlusEngine.assignSpeakersToSegments(
                    segments: grouped,
                    samples: mono16k,
                    sampleRate: OfflineVoicePlusEngine.targetSampleRate
                )
            }
            #endif
        }

        let resolvedText = diarize
            ? OfflineVoicePlusEngine.formatTranscriptWithSpeakers(grouped, fallbackText: baseText)
            : baseText

        return VoiceTranscribeResult(
            ok: true,
            text: resolvedText,
            segments: grouped,
            durationSec: durationSec
        )
        #else
        return VoiceTranscribeResult(ok: false, error: "当前设备不支持", code: "UNSUPPORTED")
        #endif
    }

    #if canImport(Speech)
    private static func runSingleRecognizer(_ recognizer: SFSpeechRecognizer, url: URL) async throws -> SFTranscription {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        final class RecognitionStateBox: @unchecked Sendable {
            private let lock = NSLock()
            private var didResume = false
            private var task: SFSpeechRecognitionTask?
            private var latestTranscription: SFTranscription?

            func setTask(_ t: SFSpeechRecognitionTask) {
                lock.lock()
                task = t
                lock.unlock()
            }

            func updateLatest(_ t: SFTranscription) {
                lock.lock()
                latestTranscription = t
                lock.unlock()
            }

            func takeLatest() -> SFTranscription? {
                lock.lock()
                defer { lock.unlock() }
                return latestTranscription
            }

            func claimResume() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if didResume { return false }
                didResume = true
                return true
            }

            func cancel() {
                lock.lock()
                let cur = task
                lock.unlock()
                cur?.cancel()
            }
        }

        let stateBox = RecognitionStateBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let recTask = recognizer.recognitionTask(with: request) { result, error in
                    if let best = result?.bestTranscription {
                        stateBox.updateLatest(best)
                    }
                    if let result, result.isFinal {
                        if stateBox.claimResume() {
                            continuation.resume(returning: result.bestTranscription)
                        }
                        return
                    }
                    if let error {
                        if stateBox.claimResume() {
                            if let partial = stateBox.takeLatest(),
                               !partial.formattedString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                continuation.resume(returning: partial)
                            } else {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                }
                stateBox.setTask(recTask)
            }
        } onCancel: {
            stateBox.cancel()
        }
    }
    #endif

    #if canImport(Speech)
    private static func resolveSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else {
            return current
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
    #endif

    internal static func groupSpeechSegments(
        _ rawTokens: [(substring: String, timestamp: TimeInterval, duration: TimeInterval)],
        fallbackText: String = ""
    ) -> [VoiceTranscriptSegment] {
        var result: [VoiceTranscriptSegment] = []
        var curText = ""
        var curStartMs: Int64 = 0
        var curEndMs: Int64 = 0
        var hasOpenPhrase = false

        let clauseEnders = Set<Character>("。！？；，.!?;,\n")

        func flushCurrent() {
            let trimmed = curText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result.append(VoiceTranscriptSegment(startMs: curStartMs, endMs: max(curStartMs, curEndMs), text: trimmed))
            }
            curText = ""
            hasOpenPhrase = false
        }

        for tok in rawTokens {
            let piece = tok.substring.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            let stSec = tok.timestamp.isFinite ? max(0.0, tok.timestamp) : 0.0
            let durSec = tok.duration.isFinite ? max(0.0, tok.duration) : 0.0
            let stMs = Int64((stSec * 1000.0).rounded())
            let edMs = max(stMs, Int64(((stSec + durSec) * 1000.0).rounded()))

            if !hasOpenPhrase {
                curStartMs = stMs
                curEndMs = edMs
                curText = piece
                hasOpenPhrase = true
            } else {
                let gapMs = stMs - curEndMs
                let spanMs = edMs - curStartMs
                if gapMs >= 650 || curText.count >= 28 || spanMs >= 8_000 {
                    flushCurrent()
                    curStartMs = stMs
                    curEndMs = edMs
                    curText = piece
                    hasOpenPhrase = true
                } else {
                    curText = joinAdjacentTokens(curText, piece)
                    curEndMs = max(curEndMs, edMs)
                }
            }

            if let lastChar = piece.last, clauseEnders.contains(lastChar) {
                flushCurrent()
            }
        }

        flushCurrent()

        if result.isEmpty {
            let trimmedFallback = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedFallback.isEmpty {
                result.append(VoiceTranscriptSegment(startMs: 0, endMs: 0, text: trimmedFallback))
            }
        }
        return result
    }

    // MARK: - 3. On-Device Language Detection & Translation Helpers (NaturalLanguage)

    /// Detects `zh`, `en`, `ja`, or `ko` 100% offline using Hangul/Kana/Hanzi script heuristics + `NLLanguageRecognizer`.
    public func detectSourceLanguage(_ text: String, targetLang: String = "") -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTarget = Self.normalizeShortLang(targetLang)
        let fallbackLang = (cleanTarget == "zh") ? "en" : "zh"
        guard !trimmed.isEmpty else {
            return fallbackLang
        }

        let counts = Self.countScripts(in: trimmed)

        // Hangul is unique to Korean
        if counts.hangul > 0 && counts.hangul >= counts.kana {
            if counts.hangul * 3 >= (counts.hanzi + counts.latin) || counts.hangul >= 2 {
                return "ko"
            }
        }

        // Hiragana / Katakana are unique to Japanese
        if counts.kana > 0 {
            return "ja"
        }

        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [
            .simplifiedChinese,
            .traditionalChinese,
            .english,
            .japanese,
            .korean,
        ]
        recognizer.processString(trimmed)
        let nlDetected: String? = {
            switch recognizer.dominantLanguage {
            case .simplifiedChinese, .traditionalChinese:
                return "zh"
            case .english:
                return "en"
            case .japanese:
                return "ja"
            case .korean:
                return "ko"
            default:
                return nil
            }
        }()
        #else
        let nlDetected: String? = nil
        #endif

        if counts.hanzi > 0 {
            // Without Kana or Hangul, Hanzi-dominant text is Chinese unless NLLanguageRecognizer strongly sees Japanese Kanji
            if counts.latin > counts.hanzi * 3 && nlDetected == "en" {
                return "en"
            }
            return "zh"
        }

        if let nlDetected {
            if counts.latin > 0 && counts.hanzi == 0 && counts.kana == 0 && counts.hangul == 0 {
                return "en"
            }
            return nlDetected
        }

        if counts.latin > 0 {
            return "en"
        }
        return fallbackLang
    }

    /// Resolves `(source, target)` short language codes (`zh`, `en`, `ja`, `ko`) for `TranslationSession`.
    /// Returns `nil` when source text is already solely in `targetLang` (no cross-language translation needed).
    public func resolveTranslationLanguages(for text: String, targetLang: String) -> (source: String, target: String)? {
        let cleanTarget = Self.normalizeShortLang(targetLang)
        let target = ["zh", "en", "ja", "ko"].contains(cleanTarget) ? cleanTarget : "en"
        let detected = detectSourceLanguage(text, targetLang: target)
        if detected != target {
            return (detected, target)
        }
        // Check whether mixed script contains a secondary language different from `target`
        let counts = Self.countScripts(in: text)
        if target != "ko" && counts.hangul > 0 { return ("ko", target) }
        if target != "ja" && counts.kana > 0 { return ("ja", target) }
        if target != "zh" && counts.hanzi > 0 { return ("zh", target) }
        if target != "en" && counts.latin > 0 { return ("en", target) }
        return nil
    }

    public static func appleTranslationLanguageIdentifier(for shortCode: String) -> String {
        switch normalizeShortLang(shortCode) {
        case "zh":
            return "zh-Hans"
        case "ja":
            return "ja"
        case "ko":
            return "ko"
        default:
            return "en"
        }
    }

    // MARK: - 4. Local Read-Aloud Sentence & Language Segmentation (`v4.3.0`)

    public struct ReadAloudUtteranceItem: Sendable, Equatable {
        public var text: String
        public var bcp47Language: String

        public init(text: String, bcp47Language: String) {
            self.text = text
            self.bcp47Language = bcp47Language
        }
    }

    public func buildReadAloudUtterances(for note: Note) -> [ReadAloudUtteranceItem] {
        var chunks: [String] = []
        let cleanTitle = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            chunks.append(cleanTitle)
        }

        switch note.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "voice":
            let vData = parseVoiceNoteContent(note.content)
            if !vData.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chunks.append(vData.transcript)
            }
            if !vData.summaryNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chunks.append(vData.summaryNote)
            }
        case "text":
            let sanitized = NoteCodec.sanitizeTextNoteContent(note.content)
            let md = sanitized["markdown"]?.stringValue ?? ""
            let html = sanitized["html"]?.stringValue ?? ""
            let rawMd = !md.isEmpty ? md : NoteCodec.htmlToMarkdown(html)
            let cleanedBody = Self.cleanMarkdownForSpeech(rawMd)
            if !cleanedBody.isEmpty {
                chunks.append(cleanedBody)
            }
            for vc in parseTextVoiceClips(sanitized) where !vc.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chunks.append(vc.transcript)
            }
            for vid in parseTextVideoAttachments(sanitized) where !vid.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chunks.append(vid.transcript)
            }
        default:
            let (searchText, excerpt) = NoteCodec.extractSearchAndExcerpt(note)
            let body = !searchText.isEmpty ? searchText : excerpt
            if !body.isEmpty {
                chunks.append(body)
            }
        }

        return splitReadAloudUtterances(chunks.joined(separator: "\n"))
    }

    public func splitReadAloudUtterances(_ rawText: String) -> [ReadAloudUtteranceItem] {
        let cleaned = Self.cleanMarkdownForSpeech(rawText)
        guard !cleaned.isEmpty else { return [] }

        let sentenceEnders = Set<Character>("。！？；.!?;:\n")
        var sentences: [String] = []
        var buf = ""

        for ch in cleaned {
            if ch == "\n" {
                let s = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { sentences.append(s) }
                buf = ""
                continue
            }
            buf.append(ch)
            if sentenceEnders.contains(ch) || buf.count >= 140 {
                let s = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { sentences.append(s) }
                buf = ""
            }
        }
        let tail = buf.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            sentences.append(tail)
        }

        return sentences.map { sentence in
            let langShort = detectSourceLanguage(sentence, targetLang: "")
            let bcp47: String
            switch langShort {
            case "en": bcp47 = "en-US"
            case "ja": bcp47 = "ja-JP"
            case "ko": bcp47 = "ko-KR"
            default: bcp47 = "zh-CN"
            }
            return ReadAloudUtteranceItem(text: sentence, bcp47Language: bcp47)
        }
    }

    internal static func cleanMarkdownForSpeech(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Strip inline media blocks `![...](asset|voice|doc|video://...)`
        text = text.replacingOccurrences(
            of: "!\\[[^\\]]*\\]\\((?:asset|voice|doc|video)://[^\\)]+\\)",
            with: " ",
            options: .regularExpression
        )
        // Unwrap wiki-links `[[id|Title]]` -> `Title`, `[[Title]]` -> `Title`
        text = text.replacingOccurrences(
            of: "\\[\\[(?:[^\\[\\]\\|]+\\|)?([^\\[\\]]+)\\]\\]",
            with: "$1",
            options: .regularExpression
        )
        // Strip GFM table delimiter lines `| --- | --- |`
        var keptLines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { continue }
            if NoteCodec.parseGfmTableAlignments(trimmed) != nil { continue }
            var ln = trimmed
            while ln.hasPrefix("#") { ln.removeFirst() }
            if ln.hasPrefix("- [ ] ") || ln.lowercased().hasPrefix("- [x] ") {
                ln = String(ln.dropFirst(6))
            } else if ln.hasPrefix("- ") || ln.hasPrefix("* ") || ln.hasPrefix("> ") {
                ln = String(ln.dropFirst(2))
            }
            ln = ln
                .replacingOccurrences(of: "$$", with: " ")
                .replacingOccurrences(of: "$", with: " ")
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "==", with: "")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "|", with: "，")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !ln.isEmpty {
                keptLines.append(ln)
            }
        }
        return keptLines.joined(separator: "\n")
    }

    // MARK: - Internal String & Script Utilities

    private struct ScriptCounts {
        var hanzi: Int = 0
        var kana: Int = 0
        var hangul: Int = 0
        var latin: Int = 0
    }

    private static func countScripts(in text: String) -> ScriptCounts {
        var counts = ScriptCounts()
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0xAC00...0xD7A3).contains(v)
                || (0x1100...0x11FF).contains(v)
                || (0x3130...0x318F).contains(v)
                || (0xA960...0xA97F).contains(v)
                || (0xD7B0...0xD7FF).contains(v) {
                counts.hangul += 1
            } else if (0x3040...0x309F).contains(v)
                || (0x30A0...0x30FF).contains(v)
                || (0x31F0...0x31FF).contains(v)
                || (0xFF66...0xFF9D).contains(v) {
                counts.kana += 1
            } else if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0xF900...0xFAFF).contains(v) {
                counts.hanzi += 1
            } else if (0x0041...0x005A).contains(v)
                || (0x0061...0x007A).contains(v)
                || (0x00C0...0x024F).contains(v) {
                counts.latin += 1
            }
        }
        return counts
    }

    private static func normalizeShortLang(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("zh") { return "zh" }
        if lower.hasPrefix("en") { return "en" }
        if lower.hasPrefix("ja") || lower.hasPrefix("jp") { return "ja" }
        if lower.hasPrefix("ko") || lower.hasPrefix("kr") { return "ko" }
        return lower
    }

    internal static func resolveCandidateSpeechLocales(_ raw: String) -> [String] {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "auto" || lower.isEmpty {
            var order: [String] = []
            if let sysFirst = Locale.preferredLanguages.first {
                let mappedSys = resolveSpeechLocaleIdentifier(sysFirst)
                if !mappedSys.isEmpty { order.append(mappedSys) }
            }
            for item in ["zh-CN", "en-US", "yue-CN", "zh-HK", "ja-JP", "ko-KR"] where !order.contains(item) {
                order.append(item)
            }
            return order
        }
        if lower == "yue" || lower == "yue-cn" || lower == "yue_cn" || lower == "zh-hk" || lower == "zh_hk" {
            return ["yue-CN", "zh-HK", "zh-TW"]
        }
        let primary = resolveSpeechLocaleIdentifier(raw)
        return [primary, "zh-CN", "en-US"]
    }

    private static func resolveSpeechLocaleIdentifier(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty || lower == "zh" || lower == "zh-cn" || lower == "zh_cn" || lower.hasPrefix("zh-hans") {
            return "zh-CN"
        }
        if lower == "yue" || lower == "yue-cn" || lower == "yue_cn" {
            return "yue-CN"
        }
        if lower == "zh-hk" || lower == "zh_hk" {
            return "zh-HK"
        }
        if lower == "zh-tw" || lower == "zh_tw" || lower.hasPrefix("zh-hant") {
            return "zh-TW"
        }
        if lower == "en" || lower.hasPrefix("en-") || lower.hasPrefix("en_") {
            return "en-US"
        }
        if lower == "ja" || lower.hasPrefix("ja-") || lower.hasPrefix("ja_") {
            return "ja-JP"
        }
        if lower == "ko" || lower.hasPrefix("ko-") || lower.hasPrefix("ko_") {
            return "ko-KR"
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeFileExtension(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        let allowed = cleaned.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return allowed.isEmpty ? "m4a" : allowed
    }

    private static func isCjkScalar(_ ch: Character) -> Bool {
        guard let v = ch.unicodeScalars.first?.value else { return false }
        return (0x3000...0x9FFF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFF00...0xFFEF).contains(v)
    }

    private static func joinAdjacentTokens(_ left: String, _ right: String) -> String {
        guard let lLast = left.last, let rFirst = right.first else {
            return left + right
        }
        if isCjkScalar(lLast) || isCjkScalar(rFirst) {
            return left + right
        }
        let noLeadingSpacePunctuation = Set<Character>(".,!?;:)]}%'")
        if noLeadingSpacePunctuation.contains(rFirst) {
            return left + right
        }
        return "\(left) \(right)"
    }
}
