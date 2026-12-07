import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    private func makeV430Png(width: Int = 160, height: Int = 160, draw: (CGContext, Int, Int) -> Void) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw VaultError.ioError("Failed to allocate CGContext")
        }
        draw(ctx, width, height)
        guard let cgImg = ctx.makeImage() else {
            throw VaultError.ioError("Failed to build CGImage")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw VaultError.ioError("Failed to build PNG destination")
        }
        CGImageDestinationAddImage(dest, cgImg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    // MARK: - 1. Multi-Speaker Diarization, Multilingual ASR & Speech Denoising

    func testV430VoiceDiarizationMultiSpeakerClusteringAndSpeechDenoising() throws {
        let sr = OfflineVoicePlusEngine.targetSampleRate // 16,000 Hz
        let totalSec = 4.8
        let totalSamples = Int(totalSec * Double(sr))
        var samples = [Float](repeating: 0, count: totalSamples)

        func writeHarmonicVoice(startMs: Int, endMs: Int, f0: Double, upperBoost: Double) {
            let sIdx = max(0, (startMs * sr) / 1000)
            let eIdx = min(totalSamples, (endMs * sr) / 1000)
            for i in sIdx..<eIdx {
                let t = Double(i) / Double(sr)
                let h1 = 0.50 * sin(2.0 * .pi * f0 * t)
                let h2 = 0.28 * sin(2.0 * .pi * (f0 * 2.0) * t)
                let h3 = 0.16 * upperBoost * sin(2.0 * .pi * (f0 * 4.0) * t)
                let h4 = 0.10 * upperBoost * sin(2.0 * .pi * (f0 * 7.0) * t)
                samples[i] = Float(min(0.95, max(-0.95, h1 + h2 + h3 + h4)))
            }
        }

        // Speaker 1: low baritone voice (112 Hz), Speaker 2: bright soprano voice (265 Hz)
        writeHarmonicVoice(startMs: 160, endMs: 960, f0: 112.0, upperBoost: 0.4)
        writeHarmonicVoice(startMs: 1360, endMs: 2160, f0: 265.0, upperBoost: 2.2)
        writeHarmonicVoice(startMs: 2560, endMs: 3360, f0: 115.0, upperBoost: 0.45)
        writeHarmonicVoice(startMs: 3760, endMs: 4560, f0: 260.0, upperBoost: 2.1)

        let rawSegs: [TranscriptSegment] = [
            TranscriptSegment(startMs: 160, endMs: 960, text: "第一句低音发言"),
            TranscriptSegment(startMs: 1360, endMs: 2160, text: "第二句高音回应"),
            TranscriptSegment(startMs: 2560, endMs: 3360, text: "第三句低音补充"),
            TranscriptSegment(startMs: 3760, endMs: 4560, text: "第四句高音总结"),
        ]

        let labeled = OfflineVoicePlusEngine.assignSpeakersToSegments(
            segments: rawSegs,
            samples: samples,
            sampleRate: sr
        )
        XCTAssertEqual(labeled.count, 4)
        XCTAssertEqual(labeled.map(\.speaker), ["说话人 1", "说话人 2", "说话人 1", "说话人 2"])

        let vadTurns = OfflineVoicePlusEngine.diarizeAudioSamples(samples, sampleRate: sr)
        XCTAssertEqual(vadTurns.count, 4)
        XCTAssertEqual(vadTurns.map(\.speaker), ["说话人 1", "说话人 2", "说话人 1", "说话人 2"])

        let formatted = OfflineVoicePlusEngine.formatTranscriptWithSpeakers(labeled)
        XCTAssertTrue(formatted.contains("说话人 1：第一句低音发言"))
        XCTAssertTrue(formatted.contains("说话人 2：第二句高音回应"))

        // Verify `TranscriptSegment.speaker` Codable & VoiceClipData JSON round-trip
        let clip = VoiceClipData(
            id: "vc-diar",
            title: "双人会议",
            transcript: formatted,
            transcriptSegments: labeled
        )
        let encodedClip = encodeVoiceNoteContent(clip, includeClipMeta: true)
        let decodedClip = parseVoiceNoteContent(encodedClip)
        XCTAssertEqual(decodedClip.transcriptSegments.map(\.speaker), ["说话人 1", "说话人 2", "说话人 1", "说话人 2"])

        // Verify multilingual ASR language registry & read-aloud sentence splitter
        let langCodes = Set(OfflineAiEngine.supportedAsrLanguages.map(\.code))
        for expected in ["auto", "zh-CN", "yue-CN", "en-US", "ja-JP", "ko-KR"] {
            XCTAssertTrue(langCodes.contains(expected))
        }
        let mixedUtterances = OfflineAiEngine.shared.splitReadAloudUtterances(
            "今天天气很好。Hello world from RunNote! こんにちは世界。"
        )
        XCTAssertGreaterThanOrEqual(mixedUtterances.count, 3)
        XCTAssertEqual(mixedUtterances[0].bcp47Language, "zh-CN")
        XCTAssertEqual(mixedUtterances[1].bcp47Language, "en-US")

        // Verify speech denoising (`denoiseAudioData`) produces clean 16-bit WAV with reduced stationary/out-of-band noise
        var noisy = [Float](repeating: 0, count: sr * 2)
        var lcg: UInt64 = 0x1234_5678_9ABC_DEF0
        for i in 0..<noisy.count {
            lcg = lcg &* 6364136223846793005 &+ 1442695040888963407
            let white = Float(Int32(bitPattern: UInt32(truncatingIfNeeded: lcg >> 32))) / Float(Int32.max)
            let highHiss = 0.14 * Float(sin(2.0 * .pi * 7650.0 * Double(i) / Double(sr)))
            let subHum = 0.12 * Float(sin(2.0 * .pi * 28.0 * Double(i) / Double(sr)))
            var v = 0.06 * white + highHiss + subHum
            if i >= sr / 2 && i < (sr * 3) / 2 {
                let t = Double(i) / Double(sr)
                v += Float(0.55 * sin(2.0 * .pi * 180.0 * t) + 0.25 * sin(2.0 * .pi * 360.0 * t))
            }
            noisy[i] = max(-0.98, min(0.98, v))
        }

        let noisyWav = OfflineVoicePlusEngine.encodePcm16Wav(samples: noisy, sampleRate: sr)
        let denoisedWav = try OfflineVoicePlusEngine.denoiseAudioData(noisyWav, fileExtension: "wav")
        XCTAssertGreaterThan(denoisedWav.count, 44)
        XCTAssertEqual(String(decoding: denoisedWav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: denoisedWav.subdata(in: 8..<12), as: UTF8.self), "WAVE")

        let decodedClean = try OfflineVoicePlusEngine.decodeAudioDataToMono16k(denoisedWav, fileExtension: "wav")
        XCTAssertEqual(decodedClean.count, noisy.count)

        let noiseSpan = 600..<(sr / 2 - 600)
        let noisyFloorRms = sqrt(noisy[noiseSpan].reduce(Float(0)) { $0 + $1 * $1 } / Float(noiseSpan.count))
        let cleanFloorRms = sqrt(decodedClean[noiseSpan].reduce(Float(0)) { $0 + $1 * $1 } / Float(noiseSpan.count))
        XCTAssertLessThan(cleanFloorRms, noisyFloorRms * 0.45)

        let speechSpan = (sr / 2 + 600)..<((sr * 3) / 2 - 600)
        let cleanSpeechRms = sqrt(decodedClean[speechSpan].reduce(Float(0)) { $0 + $1 * $1 } / Float(speechSpan.count))
        XCTAssertGreaterThan(cleanSpeechRms, cleanFloorRms * 5.0)
    }

    // MARK: - 2. Layout-Aware OCR: Ruled Grid, Editable Table Reconstruction & Math Formula Recognition

    func testV430OcrLayoutTableReconstructionRuledGridAndMathFormulaLatex() throws {
        // 2a. Synthetic ruled grid CGImage detection
        let ruledPng = try makeV430Png(width: 320, height: 240) { ctx, w, h in
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setStrokeColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
            ctx.setLineWidth(2.0)
            for ry in [40, 100, 160, 210] {
                ctx.move(to: CGPoint(x: 24, y: ry))
                ctx.addLine(to: CGPoint(x: w - 24, y: ry))
                ctx.strokePath()
            }
            for rx in [24, 120, 216, 296] {
                ctx.move(to: CGPoint(x: rx, y: 40))
                ctx.addLine(to: CGPoint(x: rx, y: 210))
                ctx.strokePath()
            }
        }
        let src = try XCTUnwrap(CGImageSourceCreateWithData(ruledPng as CFData, nil))
        let ruledCg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let detectedGrid = OcrLayoutEngine.detectRuledGrid(in: ruledCg)
        XCTAssertTrue(detectedGrid.hasGrid)
        XCTAssertEqual(detectedGrid.horizontalLinesY.count, 4)
        XCTAssertEqual(detectedGrid.verticalLinesX.count, 4)

        // 2b. 2D Bounding-box table + superscript + math formula reconstruction
        let boxes: [OcrLayoutBox] = [
            OcrLayoutBox(text: "采购清单", x: 0.08, y: 0.05, width: 0.24, height: 0.045),
            // Row 1 (Header)
            OcrLayoutBox(text: "设备", x: 0.10, y: 0.18, width: 0.14, height: 0.04),
            OcrLayoutBox(text: "规格", x: 0.40, y: 0.18, width: 0.14, height: 0.04),
            OcrLayoutBox(text: "单价", x: 0.72, y: 0.18, width: 0.14, height: 0.04),
            // Row 2
            OcrLayoutBox(text: "核心路由", x: 0.10, y: 0.28, width: 0.18, height: 0.04),
            OcrLayoutBox(text: "10G", x: 0.40, y: 0.28, width: 0.12, height: 0.04),
            OcrLayoutBox(text: "¥1299", x: 0.72, y: 0.28, width: 0.14, height: 0.04),
            // Row 3
            OcrLayoutBox(text: "接入交换机", x: 0.10, y: 0.38, width: 0.20, height: 0.04),
            OcrLayoutBox(text: "2.5G", x: 0.40, y: 0.38, width: 0.12, height: 0.04),
            OcrLayoutBox(text: "¥399", x: 0.72, y: 0.38, width: 0.13, height: 0.04),
            // Formula line with geometric raised exponent `x` + raised `2`
            OcrLayoutBox(text: "x", x: 0.10, y: 0.56, width: 0.03, height: 0.04),
            OcrLayoutBox(text: "2", x: 0.135, y: 0.545, width: 0.02, height: 0.024),
            OcrLayoutBox(text: "+ y² ≤ √(a + b)", x: 0.18, y: 0.56, width: 0.36, height: 0.04),
        ]

        let layout = OcrLayoutEngine.reconstructLayout(from: boxes)
        XCTAssertTrue(layout.hasTable)
        XCTAssertTrue(layout.tableMarkdown.contains("| 设备 | 规格 | 单价 |"))
        XCTAssertTrue(layout.tableMarkdown.contains("| 核心路由 | 10G | ¥1299 |"))
        XCTAssertTrue(layout.tableHtml.contains("<table class=\"rn-table\">"))
        XCTAssertTrue(layout.tableHtml.contains("<th>设备</th>"))
        XCTAssertTrue(layout.hasFormula)
        XCTAssertTrue(layout.markdown.contains("x^{2}"))
        XCTAssertTrue(layout.markdown.contains("\\le"))
        XCTAssertTrue(layout.markdown.contains("\\sqrt{a + b}"))

        // 2c. Direct algebraic fraction, summation, integral & Greek symbol normalization
        let latex1 = OcrLayoutEngine.convertMathExpressionToLatex("(x² + 1) / (2x) ≥ ∑ αᵢ")
        XCTAssertTrue(latex1.contains("\\frac{x^{2} + 1}{2x}"))
        XCTAssertTrue(latex1.contains("\\ge"))
        XCTAssertTrue(latex1.contains("\\sum"))
        XCTAssertTrue(latex1.contains("\\alpha"))

        let mixedLine = OcrLayoutEngine.normalizeLineWithMath("能量公式 E = mc² 与积分 ∫ π dx 成立。")
        XCTAssertTrue(mixedLine.line.contains("$E = mc^{2}$"))
        XCTAssertTrue(mixedLine.line.contains("$\\int \\pi dx$"))
    }

    // MARK: - 3. Multimodal Zero-Text Photo Search (`搜图`), Encrypted Cache & Related Notes Privacy

    func testV430SemanticVisionZeroTextSearchEncryptedCacheAndRelatedNotesPrivacy() throws {
        let tmpDir = try makeTempDir("v430-semantic-vision")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Blue sky + ocean synthetic image (zero text!)
        let oceanPng = try makeV430Png { ctx, w, h in
            // Top half sky blue (CGContext y=0 is bottom, y=h is top)
            ctx.setFillColor(red: 0.08, green: 0.45, blue: 0.78, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h / 2))
            ctx.setFillColor(red: 0.28, green: 0.65, blue: 0.96, alpha: 1)
            ctx.fill(CGRect(x: 0, y: h / 2, width: w, height: h / 2))
        }
        // 2. Green foliage / meadow synthetic image
        let foliagePng = try makeV430Png { ctx, w, h in
            ctx.setFillColor(red: 0.18, green: 0.66, blue: 0.24, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        // 3. Dark code screen synthetic image (segmented syntax-highlighted code tokens)
        let darkCodePng = try makeV430Png { ctx, w, h in
            ctx.setFillColor(red: 0.08, green: 0.10, blue: 0.12, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for row in stride(from: 22, to: h - 22, by: 14) {
                ctx.setFillColor(red: 0.42, green: 0.85, blue: 0.68, alpha: 1)
                ctx.fill(CGRect(x: 18, y: row, width: 22, height: 4))
                ctx.setFillColor(red: 0.55, green: 0.76, blue: 0.96, alpha: 1)
                ctx.fill(CGRect(x: 46, y: row, width: 28 + ((row * 7) % 24), height: 4))
                ctx.setFillColor(red: 0.92, green: 0.72, blue: 0.48, alpha: 1)
                ctx.fill(CGRect(x: 104, y: row, width: 18, height: 4))
            }
        }
        // 4. Red stamp on white paper synthetic image
        let redStampPng = try makeV430Png { ctx, w, h in
            ctx.setFillColor(red: 0.98, green: 0.98, blue: 0.97, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setStrokeColor(red: 0.88, green: 0.12, blue: 0.14, alpha: 1)
            ctx.setLineWidth(7.0)
            ctx.strokeEllipse(in: CGRect(x: 84, y: 28, width: 52, height: 52))
        }

        let oceanTags = SemanticVisionEngine.extractVisualTags(from: oceanPng)
        XCTAssertTrue(oceanTags.contains("蓝天") && oceanTags.contains("海洋") && oceanTags.contains("ocean"))

        let greenTags = SemanticVisionEngine.extractVisualTags(from: foliagePng)
        XCTAssertTrue(greenTags.contains("绿植") && greenTags.contains("green"))

        let codeTags = SemanticVisionEngine.extractVisualTags(from: darkCodePng)
        XCTAssertTrue(codeTags.contains("代码") && codeTags.contains("code"))

        let stampTags = SemanticVisionEngine.extractVisualTags(from: redStampPng)
        XCTAssertTrue(stampTags.contains("红章") && stampTags.contains("stamp"))

        // Initialize password vault to verify zero-plaintext `visual_tags_cache.enc` & `lock()` wipe
        let vaultDir = tmpDir.appendingPathComponent("vault", isDirectory: true)
        let vault = VaultManager(
            dataDir: vaultDir,
            appVersion: "4.3.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "password", password: "Master#4300")
        for seed in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seed.id, permanent: true)
        }

        let oceanSaved = try vault.saveAsset(rawBytes: oceanPng, mime: "image/png", transcodeIfNeeded: false)
        let stampSaved = try vault.saveAsset(rawBytes: redStampPng, mime: "image/png", transcodeIfNeeded: false)

        let oceanNote = try vault.createNote(
            type: "text",
            title: "周末相册一",
            content: [
                "markdown": .string("![图片](asset://\(oceanSaved.assetId))"),
                "html": .string(NoteCodec.markdownToHtml("![图片](asset://\(oceanSaved.assetId))")),
                "embeds": .array([]),
            ]
        )
        let stampNote = try vault.createNote(
            type: "text",
            title: "归档合同原件",
            content: [
                "markdown": .string("![图片](asset://\(stampSaved.assetId))"),
                "html": .string(NoteCodec.markdownToHtml("![图片](asset://\(stampSaved.assetId))")),
                "embeds": .array([]),
            ]
        )

        // Zero-text photo search (`搜图`) in both `"image_semantic"` and `"all"` scopes
        let oceanHits = try vault.searchNotes(query: "海洋", scope: "image_semantic")
        XCTAssertEqual(oceanHits.map(\.summary.id), [oceanNote.id])
        XCTAssertEqual(oceanHits.first?.matchSource, "image_semantic")

        let allEnglishHits = try vault.searchNotes(query: "ocean", scope: "all")
        XCTAssertEqual(allEnglishHits.map(\.summary.id), [oceanNote.id])
        XCTAssertEqual(allEnglishHits.first?.matchSource, "image_semantic")

        // Verify `visual_tags_cache.enc` is encrypted on disk with zero plaintext leakage
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.visualTagsCacheFile.path))
        let rawCacheBytes = try Data(contentsOf: vault.visualTagsCacheFile)
        XCTAssertFalse(rawCacheBytes.range(of: Data("海洋".utf8)) != nil)
        XCTAssertFalse(rawCacheBytes.range(of: Data("ocean".utf8)) != nil)
        XCTAssertFalse(rawCacheBytes.range(of: Data(oceanSaved.assetId.utf8)) != nil)

        // Verify RAM wipe on `vault.lock()`
        XCTAssertFalse(vault.visualTagsCache.isEmpty)
        _ = try vault.lock()
        XCTAssertTrue(vault.visualTagsCache.isEmpty)
        XCTAssertEqual(vault.ftsEngine.indexedCount, 0)

        // Unlock and verify per-note privacy lock masks visual tags & relatedNotes!
        _ = try vault.unlock(password: "Master#4300")
        XCTAssertEqual(try vault.searchNotes(query: "红章", scope: "image_semantic").map(\.summary.id), [stampNote.id])

        _ = try vault.setNoteLock(noteId: stampNote.id, passcode: "9988")
        _ = try vault.relockNote(noteId: stampNote.id)
        XCTAssertTrue(vault.isNoteLockedEffective(stampNote.id))
        XCTAssertTrue(try vault.searchNotes(query: "红章", scope: "image_semantic").isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: "stamp", scope: "all").isEmpty)

        // Unlock the note with passcode -> visual search immediately works again
        _ = try vault.unlockNoteWithPasscode(noteId: stampNote.id, passcode: "9988")
        XCTAssertEqual(try vault.searchNotes(query: "红章", scope: "image_semantic").map(\.summary.id), [stampNote.id])
        _ = try vault.relockNote(noteId: stampNote.id)

        // Verify `vault.relatedNotes(for:)` excludes self, already-linked notes, and locked notes
        let linkedPeer = try vault.createNote(
            type: "text",
            title: "核心网关 BGP 邻居表",
            tags: ["网络", "路由"],
            content: [
                "markdown": .string("配置 BGP 自治系统与核心网关 OSPF 区域路由策略。"),
                "html": .string("<p>配置 BGP 自治系统与核心网关 OSPF 区域路由策略。</p>"),
                "embeds": .array([]),
            ]
        )
        let targetRouting = try vault.createNote(
            type: "text",
            title: "数据中心 BGP 路由优化",
            tags: ["网络", "路由"],
            content: [
                "markdown": .string("优化核心网关 BGP 路由收敛与 OSPF 策略，参见 [[\(linkedPeer.id)|\(linkedPeer.title)]]。"),
                "html": .string("<p>优化核心网关 BGP 路由收敛与 OSPF 策略。</p>"),
                "embeds": .array([]),
            ]
        )
        let unlinkedRelated = try vault.createNote(
            type: "text",
            title: "边界网关 BGP 与 OSPF 排障",
            tags: ["网络", "路由"],
            content: [
                "markdown": .string("排查 BGP 路由抖动、OSPF 邻居超时与核心网关重分发策略。"),
                "html": .string("<p>排查 BGP 路由抖动、OSPF 邻居超时与核心网关重分发策略。</p>"),
                "embeds": .array([]),
            ]
        )
        let lockedRelated = try vault.createNote(
            type: "text",
            title: "机密核心 BGP 路由密钥",
            tags: ["网络", "路由"],
            content: [
                "markdown": .string("核心网关 BGP MD5 密钥与 OSPF 路由策略机密清单。"),
                "html": .string("<p>核心网关 BGP MD5 密钥与 OSPF 路由策略机密清单。</p>"),
                "embeds": .array([]),
            ]
        )
        _ = try vault.setNoteLock(noteId: lockedRelated.id, passcode: "7766")
        _ = try vault.relockNote(noteId: lockedRelated.id)

        let recs = vault.relatedNotes(for: targetRouting.id, limit: 4)
        let recIds = recs.map(\.id)
        XCTAssertTrue(recIds.contains(unlinkedRelated.id))
        XCTAssertFalse(recIds.contains(targetRouting.id))
        XCTAssertFalse(recIds.contains(linkedPeer.id))
        XCTAssertFalse(recIds.contains(lockedRelated.id))
        XCTAssertTrue(vault.relatedNotes(for: lockedRelated.id, limit: 4).isEmpty)
    }

    // MARK: - 4. Sketch Shape Beautification (`图形规整`) & Handwriting OCR (`手写转文字`)

    func testV430SketchSmartBeautifyShapesAndHandwritingOcr() throws {
        // Build 4 rough hand-drawn strokes: circle, rectangle, triangle, and horizontal line
        var circlePts: [JSONValue] = []
        for i in 0...32 {
            let theta = (2.0 * Double.pi * Double(i)) / 33.0
            let wobble = 2.6 * sin(Double(i) * 1.9)
            let x = 140.0 + (55.0 + wobble) * cos(theta)
            let y = 140.0 + (53.0 - wobble * 0.7) * sin(theta)
            circlePts.append(.array([.double(x), .double(y), .double(1.0)]))
        }

        var rectPts: [JSONValue] = []
        let rectCorners = [(300.0, 60.0), (430.0, 62.0), (428.0, 152.0), (301.0, 150.0), (302.0, 63.0)]
        for seg in 0..<4 {
            let (x0, y0) = rectCorners[seg]
            let (x1, y1) = rectCorners[seg + 1]
            for s in 0..<8 {
                let t = Double(s) / 8.0
                let jitter = (s % 2 == 0) ? 1.6 : -1.6
                rectPts.append(.array([.double(x0 + (x1 - x0) * t + jitter), .double(y0 + (y1 - y0) * t - jitter * 0.5), .double(1.0)]))
            }
        }
        rectPts.append(.array([.double(302.0), .double(63.0), .double(1.0)]))

        var triPts: [JSONValue] = []
        let triCorners = [(140.0, 260.0), (210.0, 380.0), (70.0, 382.0), (138.0, 263.0)]
        for seg in 0..<3 {
            let (x0, y0) = triCorners[seg]
            let (x1, y1) = triCorners[seg + 1]
            for s in 0..<8 {
                let t = Double(s) / 8.0
                let jitter = (s % 2 == 0) ? 1.5 : -1.5
                triPts.append(.array([.double(x0 + (x1 - x0) * t + jitter), .double(y0 + (y1 - y0) * t), .double(1.0)]))
            }
        }
        triPts.append(.array([.double(138.0), .double(263.0), .double(1.0)]))

        var linePts: [JSONValue] = []
        for s in 0...12 {
            let t = Double(s) / 12.0
            let x = 280.0 + 180.0 * t
            let y = 320.0 + 2.5 * sin(Double(s) * 1.3)
            linePts.append(.array([.double(x), .double(y), .double(1.0)]))
        }

        let rawContent: [String: JSONValue] = [
            "background": .string("dot"),
            "viewport": .object(["x": .int(0), "y": .int(0), "zoom": .int(1)]),
            "strokes": .array([
                .object(["id": .string("s-circle"), "tool": .string("pen"), "color": .string("ink"), "width": .int(4), "points": .array(circlePts)]),
                .object(["id": .string("s-rect"), "tool": .string("pen"), "color": .string("#4B8B78"), "width": .int(4), "points": .array(rectPts)]),
                .object(["id": .string("s-tri"), "tool": .string("pen"), "color": .string("#4E7FA8"), "width": .int(4), "points": .array(triPts)]),
                .object(["id": .string("s-line"), "tool": .string("pen"), "color": .string("#C88A52"), "width": .int(4), "points": .array(linePts)]),
            ]),
            "shapes": .array([
                .object([
                    "id": .string("sh-txt"),
                    "kind": .string("text"),
                    "x": .int(80),
                    "y": .int(420),
                    "w": .int(180),
                    "h": .int(36),
                    "text": .string("架构草图"),
                ]),
            ]),
        ]

        let beautified = SketchSmartEngine.beautifySketchContent(rawContent)
        XCTAssertEqual(beautified.convertedCount, 4)

        let outStrokes = try XCTUnwrap(beautified.content["strokes"]?.arrayValue)
        XCTAssertEqual(outStrokes.count, 4)
        XCTAssertEqual(SketchSmartEngine.parseStrokePoints(outStrokes[0].objectValue?["points"]).count, 37) // crisp circle
        XCTAssertEqual(SketchSmartEngine.parseStrokePoints(outStrokes[1].objectValue?["points"]).count, 17) // crisp rectangle
        XCTAssertEqual(SketchSmartEngine.parseStrokePoints(outStrokes[2].objectValue?["points"]).count, 13) // crisp triangle
        let snappedLine = SketchSmartEngine.parseStrokePoints(outStrokes[3].objectValue?["points"])
        XCTAssertEqual(snappedLine.count, 2)
        XCTAssertEqual(snappedLine[0].y, snappedLine[1].y, accuracy: 0.01)

        // Second pass on already-snapped shapes should be idempotent (`convertedCount == 0`)
        let secondPass = SketchSmartEngine.beautifySketchContent(beautified.content)
        XCTAssertEqual(secondPass.convertedCount, 0)

        // Rasterization & handwriting OCR pipeline check
        let renderedPng = try XCTUnwrap(SketchSmartEngine.renderSketchToPngData(beautified.content))
        XCTAssertTrue(renderedPng.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        let recognized = try SketchSmartEngine.recognizeSketchHandwriting(beautified.content)
        XCTAssertTrue(recognized.contains("架构草图"))
    }

    // MARK: - 5. Inline Video Attachments (`videoAttachments`): Asset Sync/GC, FTS5, Privacy & PDF/PNG Export

    func testV430InlineVideoAttachmentsSyncAssetsOrphanGcFtsAndPdfExport() throws {
        let tmpDir = try makeTempDir("v430-video-attachments")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vaultDir = tmpDir.appendingPathComponent("vault", isDirectory: true)
        let vault = VaultManager(
            dataDir: vaultDir,
            appVersion: "4.3.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")
        for seed in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seed.id, permanent: true)
        }

        // Save synthetic MP4 video asset, JPEG poster asset, and one unreferenced orphan asset
        let fakeMp4Bytes = Data("ftypmp42-runnote-v430-demo-stream".utf8)
        let posterPng = try makeV430Png(width: 240, height: 135) { ctx, w, h in
            ctx.setFillColor(red: 0.22, green: 0.48, blue: 0.42, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        let orphanBytes = Data("orphan-unused-binary-payload-v430".utf8)

        let savedVideo = try vault.saveAsset(rawBytes: fakeMp4Bytes, mime: "video/mp4", transcodeIfNeeded: false)
        let savedPoster = try vault.saveAsset(rawBytes: posterPng, mime: "image/png", transcodeIfNeeded: false)
        let savedOrphan = try vault.saveAsset(rawBytes: orphanBytes, mime: "application/octet-stream", transcodeIfNeeded: false)

        let segs = [
            TranscriptSegment(startMs: 1_000, endMs: 5_200, text: "欢迎参加季度网关压测复盘", speaker: "说话人 1"),
            TranscriptSegment(startMs: 5_500, endMs: 11_000, text: "吞吐量提升了百分之四十", speaker: "说话人 2"),
        ]
        let videoItem = VideoAttachmentItem(
            id: "vid-q4review",
            assetId: savedVideo.assetId,
            posterAssetId: savedPoster.assetId,
            fileName: "网关压测演示.mp4",
            mime: "video/mp4",
            durationMs: 14_500,
            sizeBytes: Int64(fakeMp4Bytes.count),
            markers: [
                VideoMarker(id: "mk-1", timeMs: 3_200, text: "压测峰值图表"),
                VideoMarker(id: "mk-2", timeMs: 9_800, text: "尾延迟对比"),
            ],
            transcript: OfflineVoicePlusEngine.formatTranscriptWithSpeakers(segs),
            segments: segs
        )

        let mdBody = """
        # 压测记录

        | 指标 | 数值 |
        | --- | --- |
        | 峰值 | 120k |

        $$E = \\frac{x^{2} + 1}{2x}$$

        ![视频](video://vid-q4review)
        """
        let htmlBody = NoteCodec.markdownToHtml(mdBody)
        XCTAssertTrue(htmlBody.contains("data-video-id=\"vid-q4review\""))
        let roundTripMd = NoteCodec.htmlToMarkdown(htmlBody)
        XCTAssertTrue(roundTripMd.contains("![视频](video://vid-q4review)"))

        let parsedBlocks = NoteCodec.parseBodyBlocks(markdown: mdBody, knownVideoIds: [videoItem.id])
        XCTAssertTrue(parsedBlocks.contains(.video(videoId: "vid-q4review")))
        XCTAssertTrue(NoteCodec.serializeBodyBlocks(parsedBlocks).contains("![视频](video://vid-q4review)"))

        let created = try vault.createNote(
            type: "text",
            title: "季度复盘纪要",
            content: [
                "markdown": .string(mdBody),
                "html": .string(htmlBody),
                "embeds": .array([]),
                "videoAttachments": .array([.object(encodeVideoAttachmentJson(videoItem))]),
            ]
        )

        // 1. Verify NoteBlockRegistry & NoteParcelCodec extract BOTH `assetId` and `posterAssetId`
        let regAssets = Set(NoteBlockRegistry.shared.extractAssetIds(for: created))
        XCTAssertTrue(regAssets.contains(savedVideo.assetId))
        XCTAssertTrue(regAssets.contains(savedPoster.assetId))

        let parcelAssets = Set(NoteParcelCodec.collectNoteAssetIds(created))
        XCTAssertTrue(parcelAssets.contains(savedVideo.assetId))
        XCTAssertTrue(parcelAssets.contains(savedPoster.assetId))

        // 2. Verify orphan GC preserves both video & poster assets while pruning unreferenced orphan
        let pruned = try vault.pruneOrphanAssets(minAgeSec: 0)
        XCTAssertEqual(pruned, 1)
        XCTAssertTrue(vault.hasAsset(savedVideo.assetId))
        XCTAssertTrue(vault.hasAsset(savedPoster.assetId))
        XCTAssertFalse(vault.hasAsset(savedOrphan.assetId))

        // 3. Verify FTS5 indexes video filename, markers, and diarized subtitles (`all` + `attachment` scopes)
        let markerHits = try vault.searchNotes(query: "压测峰值图表", scope: "attachment")
        XCTAssertEqual(markerHits.map(\.summary.id), [created.id])
        XCTAssertEqual(markerHits.first?.matchSource, "attachment")

        let subtitleHits = try vault.searchNotes(query: "吞吐量提升", scope: "all")
        XCTAssertEqual(subtitleHits.map(\.summary.id), [created.id])

        // 4. Verify Markdown, PDF, and Long-PNG exports render cleanly
        let exportedMd = NoteCodec.exportNoteAsMarkdown(created)
        XCTAssertTrue(exportedMd.contains("**[视频]** 网关压测演示.mp4"))
        XCTAssertTrue(exportedMd.contains("压测峰值图表"))
        XCTAssertTrue(exportedMd.contains("说话人 1"))

        let pdfData = try PdfAndImageExporter.exportNoteAsPdf(note: created, vault: vault)
        XCTAssertTrue(pdfData.starts(with: Data("%PDF-".utf8)))
        XCTAssertGreaterThan(pdfData.count, 1_500)

        let longPngData = try PdfAndImageExporter.exportNoteAsLongPng(note: created, vault: vault, widthPx: 960)
        XCTAssertTrue(longPngData.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        XCTAssertGreaterThan(longPngData.count, 2_000)

        // 5. Verify per-note privacy lock masks video markers & subtitles in FTS5
        _ = try vault.setNoteLock(noteId: created.id, passcode: "4300")
        _ = try vault.relockNote(noteId: created.id)
        XCTAssertTrue(try vault.searchNotes(query: "压测峰值图表", scope: "attachment").isEmpty)
        XCTAssertTrue(try vault.searchNotes(query: "吞吐量提升", scope: "all").isEmpty)
    }
}
