import Foundation
import XCTest
import RunNoteCore

extension RunNoteCoreTests {
    func testV350SevenTapTrackerWindowAndReset() {
        var tracker = SevenTapTracker(windowSeconds: 2.5, threshold: 7)

        // 1-6 taps within 2.5s do not unlock yet
        for step in 0..<6 {
            let triggered = tracker.registerTap(at: 100.0 + Double(step) * 0.35)
            XCTAssertFalse(triggered, "Tap \(step + 1) must not trigger before reaching threshold 7")
            XCTAssertEqual(tracker.tapCount, step + 1)
        }

        // 7th tap within 2.5s triggers unlock and resets counter
        XCTAssertTrue(tracker.registerTap(at: 102.1))
        XCTAssertEqual(tracker.tapCount, 0)

        // Subsequent tap starts a fresh sequence at 1
        XCTAssertFalse(tracker.registerTap(at: 102.3))
        XCTAssertEqual(tracker.tapCount, 1)

        // Accumulate up to 6 taps, then wait >2.5s -> counter resets to 1 on next tap
        for step in 1..<6 {
            XCTAssertFalse(tracker.registerTap(at: 102.3 + Double(step) * 0.3))
        }
        XCTAssertEqual(tracker.tapCount, 6)

        // Gap of 2.6s (> 2.5s window) resets streak instead of triggering 7th tap
        let afterGapAt = 102.3 + 5.0 * 0.3 + 2.6
        XCTAssertFalse(tracker.registerTap(at: afterGapAt))
        XCTAssertEqual(tracker.tapCount, 1)

        // Completing 6 more rapid taps (total 7 after reset) triggers unlock
        for step in 1...5 {
            XCTAssertFalse(tracker.registerTap(at: afterGapAt + Double(step) * 0.2))
        }
        XCTAssertTrue(tracker.registerTap(at: afterGapAt + 1.2))
        XCTAssertEqual(tracker.tapCount, 0)
    }

    func testV350RelayGateNormalizationLabelsAndPasscode() {
        // Mode normalization
        XCTAssertEqual(RelayGate.normalizeMode("offline"), "offline")
        XCTAssertEqual(RelayGate.normalizeMode("  OFFLINE \n"), "offline")
        XCTAssertEqual(RelayGate.normalizeMode("builtin"), "builtin")
        XCTAssertEqual(RelayGate.normalizeMode(""), "builtin")
        XCTAssertEqual(RelayGate.normalizeMode("unexpected_mode"), "builtin")
        XCTAssertEqual(RelayGate.normalizeMode("  BUILTIN_CN "), "builtin_cn")
        XCTAssertEqual(RelayGate.normalizeMode("Custom"), "custom")

        // Default blocked policy (`normalizeMode(mode) == "builtin"`)
        XCTAssertTrue(RelayGate.isDefaultBlocked("builtin"))
        XCTAssertTrue(RelayGate.isDefaultBlocked(""))
        XCTAssertFalse(RelayGate.isDefaultBlocked("offline"))
        XCTAssertFalse(RelayGate.isDefaultBlocked("builtin_cn"))
        XCTAssertFalse(RelayGate.isDefaultBlocked("custom"))

        // Concise minimalist status labels
        XCTAssertEqual(RelayGate.statusLabel(mode: "offline"), "本地离线")
        XCTAssertEqual(RelayGate.statusLabel(mode: "builtin"), "官方中继")
        XCTAssertEqual(RelayGate.statusLabel(mode: "builtin_cn"), "真·官方中继")
        XCTAssertEqual(RelayGate.statusLabel(mode: "custom", customEndpoint: ""), "未配置自定义中继")
        XCTAssertEqual(RelayGate.statusLabel(mode: "custom", customEndpoint: "127.0.0.1:18620"), "自定义中继")

        // Offline config propagation in OcrConfig / VoiceConfig (`v3.6.0` built-in offline engine active)
        let offlineOcr = OcrConfig(mode: "offline")
        XCTAssertEqual(offlineOcr.mode, "offline")
        XCTAssertTrue(offlineOcr.configured)
        XCTAssertEqual(offlineOcr.statusText, "本地离线")

        let offlineVoice = VoiceConfig(mode: "offline")
        XCTAssertEqual(offlineVoice.mode, "offline")
        XCTAssertTrue(offlineVoice.configured)
        XCTAssertEqual(offlineVoice.statusText, "本地离线")

        // Passcode verification via RelayGate -> OcrClient.verifyCnRelayPasscode (zero plaintext literal)
        let validBytes: [UInt8] = [0x31, 0x30, 0x30, 0x31, 0x78, 0x78, 0x62, 0x6F, 0x78]
        let validPass = String(decoding: validBytes, as: UTF8.self)
        XCTAssertTrue(RelayGate.verifyPasscode("  \(validPass)\n"))
        XCTAssertTrue(OcrClient.verifyCnRelayPasscode(validPass))
        XCTAssertFalse(RelayGate.verifyPasscode(""))
        XCTAssertFalse(RelayGate.verifyPasscode("wrong-passcode"))
    }

    func testV350DiagLoggerRingBufferCapAndRedaction() throws {
        DiagLogger.shared.clear()
        defer { DiagLogger.shared.clear() }

        let sampleIpv4 = ["198", "51", "100", "42"].joined(separator: ".")
        let sampleTokenHex = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
        let unixVarPath = "/var/mobile/Containers/Data/Application/ABCD-1234/Documents/vault.json"
        let unixUserPath = "/Users/tester/Library/ApplicationSupport/RunNote/index.enc"
        let winPath = #"C:\Users\tester\AppData\Local\RunNote\config.enc"#

        // Record 245 entries into default 200-capacity singleton ring buffer
        for idx in 0..<245 {
            let detail: String
            if idx == 244 {
                detail = "endpoint=http://\(sampleIpv4):18620 var=\(unixVarPath) usr=\(unixUserPath) win=\(winPath) tok=\(sampleTokenHex)"
            } else {
                detail = "event-\(idx)"
            }
            DiagLogger.shared.record(
                domain: "sync",
                code: "STAGE_\(idx)",
                stage: "probe",
                ok: idx % 2 == 0,
                durationMs: idx,
                detail: detail
            )
        }

        XCTAssertEqual(DiagLogger.shared.count, 200)
        let exported = DiagLogger.shared.exportJSON(appVersion: "3.5.0")

        // Must never leak raw IP, filesystem paths, or hex tokens
        XCTAssertFalse(exported.contains(sampleIpv4))
        XCTAssertFalse(exported.contains("/var/mobile"))
        XCTAssertFalse(exported.contains("/Users/tester"))
        XCTAssertFalse(exported.contains(#"C:\Users"#))
        XCTAssertFalse(exported.contains(sampleTokenHex))
        XCTAssertTrue(exported.contains("[IP]"))
        XCTAssertTrue(exported.contains("[PATH]"))
        XCTAssertTrue(exported.contains("[REDACTED]"))

        let payload = try JSONDecoder().decode(DiagLogger.ExportPayload.self, from: Data(exported.utf8))
        XCTAssertEqual(payload.appVersion, "3.5.0")
        XCTAssertEqual(payload.count, 200)
        XCTAssertEqual(payload.entries.count, 200)
        // Oldest 45 entries (0..<45) were evicted; entry 45 is first and entry 244 is last
        XCTAssertEqual(payload.entries.first?.code, "STAGE_45")
        XCTAssertEqual(payload.entries.last?.code, "STAGE_244")
    }

    func testV350NoteBlockRegistryCustomExtractorAndVaultIntegration() throws {
        let extractorId = "custom.test.callout_and_html"
        let customTypeId = "kanban_test"
        defer {
            NoteBlockRegistry.shared.unregisterBlockExtractor(id: extractorId)
            NoteBlockRegistry.shared.unregisterNoteType(customTypeId)
        }

        // 1. Register a custom inline JSON + HTML block extractor
        NoteBlockRegistry.shared.registerBlockExtractor(
            id: extractorId,
            fallbackExcerpt: { content, _, _ in
                if let cards = content["calloutBlocks"]?.arrayValue,
                   let first = cards.first?["summary"]?.stringValue,
                   !first.isEmpty {
                    return "[卡片] \(first)"
                }
                return nil
            },
            extractSearchTerms: { content, html, _ in
                var terms: [String] = []
                if let cards = content["calloutBlocks"]?.arrayValue {
                    for card in cards {
                        if let summary = card["summary"]?.stringValue, !summary.isEmpty {
                            terms.append(summary)
                        }
                        if let owner = card["owner"]?.stringValue, !owner.isEmpty {
                            terms.append(owner)
                        }
                    }
                }
                if let widgetRegex = try? NSRegularExpression(
                    pattern: #"data-callout=["']([^"']+)["']"#,
                    options: [.caseInsensitive]
                ) {
                    let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
                    for match in widgetRegex.matches(in: html, options: [], range: nsRange) {
                        if let r = Range(match.range(at: 1), in: html) {
                            terms.append(String(html[r]))
                        }
                    }
                }
                return terms
            }
        )

        // 2. Register a custom pluggable note type descriptor
        NoteBlockRegistry.shared.registerNoteType(
            NoteTypeDescriptor(
                typeId: customTypeId,
                defaultTitle: "未命名看板",
                defaultContentBuilder: {
                    ["columns": .array([.string("待办"), .string("进行中")])]
                },
                searchAndExcerptExtractor: { note in
                    let cols = note.content["columns"]?.arrayValue?.compactMap(\.stringValue) ?? []
                    let joined = cols.joined(separator: " ")
                    return (joined, cols.isEmpty ? "空白看板" : cols.joined(separator: " / "))
                },
                markdownExporter: { note in
                    let cols = note.content["columns"]?.arrayValue?.compactMap(\.stringValue) ?? []
                    return cols.map { "- \($0)" }.joined(separator: "\n")
                }
            )
        )

        let tmpRoot = try makeTempDir("v350-registry")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let vault = VaultManager(
            dataDir: tmpRoot.appendingPathComponent("vault", isDirectory: true),
            appVersion: "3.5.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")

        let richBlockNote = try vault.createNote(
            type: "text",
            title: "模块化设计评审",
            content: [
                "html": .string(#"<div class="rn-callout" data-callout="零耦合插件检索词"></div>"#),
                "markdown": .string(""),
                "embeds": .array([]),
                "calloutBlocks": .array([
                    .object([
                        "summary": .string("里程碑验收清单"),
                        "owner": .string("架构组"),
                    ]),
                ]),
            ]
        )

        let summary = try vault.listNotes().first { $0.id == richBlockNote.id }
        XCTAssertEqual(summary?.excerpt, "[卡片] 里程碑验收清单")

        let jsonHits = try vault.searchNotes(query: "里程碑验收清单")
        XCTAssertEqual(jsonHits.first?.summary.id, richBlockNote.id)

        let htmlHits = try vault.searchNotes(query: "零耦合插件检索词")
        XCTAssertEqual(htmlHits.first?.summary.id, richBlockNote.id)

        let customNote = try vault.createNote(type: customTypeId)
        XCTAssertEqual(customNote.type, customTypeId)
        XCTAssertEqual(customNote.title, "未命名看板")
        let kanbanHits = try vault.searchNotes(query: "进行中")
        XCTAssertTrue(kanbanHits.contains { $0.summary.id == customNote.id })
        XCTAssertTrue(NoteCodec.exportNoteAsMarkdown(customNote).contains("- 进行中"))
    }
}
