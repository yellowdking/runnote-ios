import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {
    private func renderSyntheticPngV440(_ text: String, width: Int = 960, height: Int = 280) throws -> Data {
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
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 76.0, nil)
        let darkInk = try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [0.04, 0.04, 0.04, 1.0]))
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

    private func renderSyntheticTwoPageZonePdfV440() throws -> Data {
        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 600, height: 800)
        let consumer = try XCTUnwrap(CGDataConsumer(data: pdfData as CFMutableData))
        let ctx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let darkInk = try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [0.05, 0.05, 0.05, 1.0]))
        let headerFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 22.0, nil)
        let bodyFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 42.0, nil)

        func drawLine(_ text: String, font: CTFont, x: CGFloat, yFromBottom: CGFloat) {
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: darkInk,
            ]
            guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
                return
            }
            let line = CTLineCreateWithAttributedString(attrStr)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: x, y: yFromBottom)
            CTLineDraw(line, ctx)
        }

        for pageNum in 1...2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            ctx.fill(mediaBox)
            // Header zone (`y: 0.02..0.09` from top -> `yFromBottom` near 755)
            drawLine("CHAPTER FOUR", font: headerFont, x: 60, yFromBottom: 752)
            // Main zone (`y: 0.09..0.90` from top -> `yFromBottom` near 420)
            drawLine("LOCAL ZONE 440 P\(pageNum)", font: bodyFont, x: 60, yFromBottom: 420)
            // Footer zone (`y: 0.90..0.98` from top -> `yFromBottom` near 40): bare page number
            drawLine("- \(pageNum) -", font: headerFont, x: 270, yFromBottom: 38)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return pdfData as Data
    }

    func testV440AlwaysOfflineConfigsAndLegacyJsonMigration() throws {
        // 1. Out-of-the-box `OcrConfig()` and `VoiceConfig()` are ALWAYS `mode == "offline"`, `host == ""`, `configured == true`
        var defaultOcr = OcrConfig()
        XCTAssertEqual(defaultOcr.mode, "offline")
        XCTAssertEqual(defaultOcr.host, "")
        XCTAssertTrue(defaultOcr.configured)
        XCTAssertTrue(defaultOcr.autoIndex)
        XCTAssertEqual(defaultOcr.statusText, "本地离线")

        // Even explicit legacy arguments or property mutations clamp back to pure local offline
        defaultOcr.mode = "builtin"
        defaultOcr.host = "192.168.1.99"
        XCTAssertEqual(defaultOcr.mode, "offline")
        XCTAssertEqual(defaultOcr.host, "")
        XCTAssertTrue(defaultOcr.configured)

        var defaultVoice = VoiceConfig()
        XCTAssertEqual(defaultVoice.mode, "offline")
        XCTAssertEqual(defaultVoice.host, "")
        XCTAssertTrue(defaultVoice.configured)
        XCTAssertEqual(defaultVoice.statusText, "本地离线")

        defaultVoice.mode = "custom"
        defaultVoice.host = "10.0.0.8"
        XCTAssertEqual(defaultVoice.mode, "offline")
        XCTAssertEqual(defaultVoice.host, "")
        XCTAssertTrue(defaultVoice.configured)

        // 2. Legacy `config.enc` JSON payloads decode seamlessly to `mode == "offline", configured == true` while preserving `autoIndex`
        let legacyHost = ["43", "155", "231", "14"].joined(separator: ".")
        let legacyOcrJson = Data(#"{"mode":"builtin","host":"\#(legacyHost)","port":18620,"autoIndex":false}"#.utf8)
        let migratedOcr = try JSONDecoder().decode(OcrConfig.self, from: legacyOcrJson)
        XCTAssertEqual(migratedOcr.mode, "offline")
        XCTAssertEqual(migratedOcr.host, "")
        XCTAssertTrue(migratedOcr.configured)
        XCTAssertFalse(migratedOcr.autoIndex)

        let legacyVoiceJson = Data(#"{"mode":"builtin_cn","host":"\#(legacyHost)","port":18630}"#.utf8)
        let migratedVoice = try JSONDecoder().decode(VoiceConfig.self, from: legacyVoiceJson)
        XCTAssertEqual(migratedVoice.mode, "offline")
        XCTAssertEqual(migratedVoice.host, "")
        XCTAssertTrue(migratedVoice.configured)

        let legacyAppJson = Data(
            #"{"theme":"dark","idleLockMin":5,"ocr":{"mode":"custom","host":"127.0.0.1","port":18620,"autoIndex":false},"voice":{"mode":"builtin","host":"","port":18630}}"#.utf8
        )
        let migratedApp = try JSONDecoder().decode(AppConfig.self, from: legacyAppJson)
        XCTAssertEqual(migratedApp.theme, "dark")
        XCTAssertEqual(migratedApp.idleLockMin, 5)
        XCTAssertEqual(migratedApp.ocr.mode, "offline")
        XCTAssertEqual(migratedApp.ocr.host, "")
        XCTAssertTrue(migratedApp.ocr.configured)
        XCTAssertFalse(migratedApp.ocr.autoIndex)
        XCTAssertEqual(migratedApp.voice.mode, "offline")
        XCTAssertEqual(migratedApp.voice.host, "")
        XCTAssertTrue(migratedApp.voice.configured)
    }

    func testV440OutOfBoxLocalPingsVisionOcrAndPdfZoneOcr() async throws {
        // 1. Out-of-the-box `OcrClient.ping` & `VoiceClient.ping` succeed locally (`ok == true`)
        let ocrPing1 = await OcrClient.ping()
        let ocrPing2 = await OcrClient.ping(config: OcrConfig())
        XCTAssertTrue(ocrPing1.ok)
        XCTAssertTrue(ocrPing2.ok)
        XCTAssertEqual(ocrPing1.statusText, "已就绪")

        let voicePing1 = await VoiceClient.ping()
        let voicePing2 = await VoiceClient.ping(config: VoiceConfig())
        XCTAssertTrue(voicePing1.ok)
        XCTAssertTrue(voicePing2.ok)
        XCTAssertEqual(voicePing1.statusText, "已就绪")

        // 2. Direct `OcrClient.recognize` & `recognizeForAutoIndex` on synthetic PNG with default `OcrConfig()`
        let pngData = try renderSyntheticPngV440("RUNNOTE 440")
        let recRes = await OcrClient.recognize(imageBytes: pngData, mime: "image/png", config: OcrConfig())
        XCTAssertTrue(recRes.ok)
        let upperRec = recRes.text.uppercased()
        XCTAssertTrue(upperRec.contains("RUNNOTE") && upperRec.contains("440"), "Unexpected OCR text: '\(recRes.text)'")

        let autoRes = await OcrClient.recognizeForAutoIndex(imageBytes: pngData, mime: "image/png", config: OcrConfig())
        XCTAssertTrue(autoRes.ok)
        XCTAssertTrue(autoRes.text.uppercased().contains("440"))

        // 3. Local CoreGraphics (`CGPDFDocument`) multi-zone PDF recognition without any remote server
        let pdfBytes = try renderSyntheticTwoPageZonePdfV440()
        let tmpDir = try makeTempDir("v440-local-pdf-zones")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let pdfUrl = tmpDir.appendingPathComponent("zones_440.pdf")
        try pdfBytes.write(to: pdfUrl, options: .atomic)

        let zonesCfg = PdfZonesConfig(
            main: .defaultMain,
            header: .defaultHeader,
            footer: .defaultFooter,
            mirrorEven: false,
            pageRangeSpec: "1-2"
        )
        let mzRes = await PdfZoneProcessor.recognizePdfFile(url: pdfUrl, zones: zonesCfg, ocrConfig: OcrConfig())
        XCTAssertTrue(mzRes.ok)
        XCTAssertEqual(mzRes.processedPages, 2)
        XCTAssertTrue(mzRes.main.text.uppercased().contains("440"), "Unexpected PDF zone main text: '\(mzRes.main.text)'")
        // Bare page numbers `- 1 -` and `- 2 -` must be filtered out of footer
        XCTAssertEqual(mzRes.footer.text, "")

        let batchRes = await OcrClient.recognizeZonesBatch(
            payloadBytes: pdfBytes,
            mime: "application/pdf",
            config: OcrConfig(),
            pagesSpec: "1-2",
            main: .defaultMain,
            header: .defaultHeader,
            footer: .defaultFooter
        )
        XCTAssertTrue(batchRes.ok)
        XCTAssertEqual(batchRes.pages.count, 2)
        XCTAssertTrue(batchRes.main.text.uppercased().contains("440"))
    }

    func testV440SyncRelayGateSevenTapAndPasscodePreserved() async throws {
        // Multi-device Sync Relay (`RelayGate` + `SevenTapTracker` + `SyncBridge`) remains 100% intact
        XCTAssertTrue(RelayGate.isDefaultBlocked("builtin"))
        XCTAssertFalse(RelayGate.isDefaultBlocked("builtin_cn"))
        XCTAssertFalse(RelayGate.isDefaultBlocked("custom"))

        var tracker = SevenTapTracker(windowSeconds: 2.5, threshold: 7)
        for step in 0..<6 {
            XCTAssertFalse(tracker.registerTap(at: 500.0 + Double(step) * 0.25))
        }
        XCTAssertTrue(tracker.registerTap(at: 501.6))

        let passBytes: [UInt8] = [0x31, 0x30, 0x30, 0x31, 0x78, 0x78, 0x62, 0x6F, 0x78]
        let validPass = String(decoding: passBytes, as: UTF8.self)
        XCTAssertTrue(RelayGate.verifyPasscode(validPass))
        XCTAssertTrue(SyncBridge.verifyCnRelayPasscode(validPass))
        XCTAssertFalse(RelayGate.verifyPasscode("wrong"))

        let tmpDir = try makeTempDir("v440-sync-intact")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "4.4.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")
        let bridge = SyncBridge(vault: vault, tempDir: tmpDir.appendingPathComponent("sync-tmp", isDirectory: true))
        let st = await bridge.getRelayStatus()
        XCTAssertEqual(st.mode, .builtin)
        XCTAssertFalse(st.configured)
        XCTAssertTrue(st.hasBuiltin)
        XCTAssertEqual(st.statusText, "未配置中继")
    }
}
