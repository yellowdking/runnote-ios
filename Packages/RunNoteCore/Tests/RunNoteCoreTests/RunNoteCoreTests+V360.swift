import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {
    private func renderCrispTextPng(_ text: String, width: Int = 960, height: Int = 280) throws -> Data {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        )

        // Pure high-contrast white background
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 76.0, nil)
        let darkInk = try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [0.05, 0.05, 0.05, 1.0]))
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: darkInk,
        ]
        let attrString = try XCTUnwrap(
            CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)
        )
        let line = CTLineCreateWithAttributedString(attrString)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let originX = max(40.0, (CGFloat(width) - bounds.width) * 0.5)
        let originY = max(60.0, (CGFloat(height) - bounds.height) * 0.5)

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: originX, y: originY)
        CTLineDraw(line, ctx)

        let cgImage = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(
            CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testV360OfflineConfigAndHealthPings() async throws {
        let ocrCfg = OcrConfig(mode: "offline")
        XCTAssertEqual(ocrCfg.mode, "offline")
        XCTAssertTrue(ocrCfg.configured)
        XCTAssertEqual(ocrCfg.statusText, "本地离线")

        let voiceCfg = VoiceConfig(mode: "offline")
        XCTAssertEqual(voiceCfg.mode, "offline")
        XCTAssertTrue(voiceCfg.configured)
        XCTAssertEqual(voiceCfg.statusText, "本地离线")

        let directOcrPing = OfflineAiEngine.shared.offlinePingOcr()
        XCTAssertTrue(directOcrPing.ok)
        XCTAssertEqual(directOcrPing.statusText, "已就绪")

        let directVoicePing = OfflineAiEngine.shared.offlinePingVoice()
        XCTAssertTrue(directVoicePing.ok)
        XCTAssertEqual(directVoicePing.statusText, "已就绪")

        let clientOcrPing = await OcrClient.ping(config: ocrCfg)
        XCTAssertTrue(clientOcrPing.ok)
        XCTAssertEqual(clientOcrPing.statusText, "已就绪")

        let clientVoicePing = await VoiceClient.ping(config: voiceCfg)
        XCTAssertTrue(clientVoicePing.ok)
        XCTAssertEqual(clientVoicePing.statusText, "已就绪")

        // Vault persistence round-trip for offline OCR & Voice configs
        let tmpDir = try makeTempDir("v360-offline-cfg")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "3.6.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")
        let savedOcr = try vault.saveOcrConfig(host: "", port: 18620, autoIndex: true, mode: "offline")
        XCTAssertEqual(savedOcr.mode, "offline")
        XCTAssertTrue(savedOcr.configured)
        let savedVoice = try vault.saveVoiceConfig(host: "", port: 18630, mode: "offline")
        XCTAssertEqual(savedVoice.mode, "offline")
        XCTAssertTrue(savedVoice.configured)
    }

    func testV360OfflineVisionOcrRecognizesRenderedImage() async throws {
        let pngData = try renderCrispTextPng("RUNNOTE 360")
        XCTAssertFalse(pngData.isEmpty)

        // 1. Direct OfflineAiEngine recognition on background queue
        let directRes = try OfflineAiEngine.shared.recognizeImageData(pngData)
        XCTAssertTrue(directRes.ok)
        let normalizedDirect = directRes.text
            .uppercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(
            normalizedDirect.contains("RUNNOTE") && normalizedDirect.contains("360"),
            "Unexpected direct offline OCR output: '\(directRes.text)'"
        )

        // 2. OcrClient routing in `mode == "offline"` (zero network calls)
        let offlineCfg = OcrConfig(mode: "offline")
        let clientRes = await OcrClient.recognize(
            imageBytes: pngData,
            mime: "image/png",
            config: offlineCfg,
            format: "text"
        )
        XCTAssertTrue(clientRes.ok)
        let normalizedClient = clientRes.text
            .uppercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(
            normalizedClient.contains("RUNNOTE") && normalizedDirect.contains("360"),
            "Unexpected OcrClient offline output: '\(clientRes.text)'"
        )

        // 3. AutoIndex serial queue in `mode == "offline"`
        let autoRes = await OcrClient.enqueueAutoIndex(
            imageBytes: pngData,
            mime: "image/png",
            config: offlineCfg
        )
        XCTAssertTrue(autoRes.ok)
        XCTAssertTrue(autoRes.text.uppercased().contains("360"))
    }

    func testV360OfflineDetectSourceLanguageAndSpeechSegmentGrouping() {
        let engine = OfflineAiEngine.shared

        XCTAssertEqual(engine.detectSourceLanguage("今天下午三点进行架构评审会议，请准时参加。", targetLang: "en"), "zh")
        XCTAssertEqual(engine.detectSourceLanguage("Offline optical character recognition runs locally on device.", targetLang: "zh"), "en")
        XCTAssertEqual(engine.detectSourceLanguage("明日の午後三時からプロジェクト会議を開催します。", targetLang: "zh"), "ja")
        XCTAssertEqual(engine.detectSourceLanguage("오늘 오후 세 시에 프로젝트 회의가 있습니다.", targetLang: "zh"), "ko")

        // Same-language no-op resolution vs cross-language pair resolution
        XCTAssertNil(engine.resolveTranslationLanguages(for: "Pure English sentence.", targetLang: "en"))
        let zhToEn = engine.resolveTranslationLanguages(for: "这是一段中文笔记内容", targetLang: "en")
        XCTAssertEqual(zhToEn?.source, "zh")
        XCTAssertEqual(zhToEn?.target, "en")
        XCTAssertEqual(OfflineAiEngine.appleTranslationLanguageIdentifier(for: "zh"), "zh-Hans")
        XCTAssertEqual(OfflineAiEngine.appleTranslationLanguageIdentifier(for: "ja"), "ja")
        XCTAssertEqual(OfflineAiEngine.appleTranslationLanguageIdentifier(for: "ko"), "ko")
        XCTAssertEqual(OfflineAiEngine.appleTranslationLanguageIdentifier(for: "en"), "en")

        // Deterministic SFTranscriptionSegment token -> phrase grouping
        let grouped = OfflineAiEngine.groupSpeechSegments([
            (substring: "今天", timestamp: 0.10, duration: 0.30),
            (substring: "讨论", timestamp: 0.42, duration: 0.32),
            (substring: "离线方案。", timestamp: 0.76, duration: 0.44),
            (substring: "下一步", timestamp: 2.10, duration: 0.35),
            (substring: "推进测试", timestamp: 2.48, duration: 0.42),
        ])
        XCTAssertEqual(grouped.count, 2)
        XCTAssertEqual(grouped[0].text, "今天讨论离线方案。")
        XCTAssertEqual(grouped[0].startMs, 100)
        XCTAssertEqual(grouped[0].endMs, 1200)
        XCTAssertEqual(grouped[1].text, "下一步推进测试")
        XCTAssertEqual(grouped[1].startMs, 2100)
        XCTAssertEqual(grouped[1].endMs, 2900)
    }
}
