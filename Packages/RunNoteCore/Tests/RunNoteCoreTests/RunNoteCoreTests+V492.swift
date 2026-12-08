import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    func testV492TtsReadAloudRemovalAndVersionContracts() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 1. Version `4.9.2` (`40902`) invariants across VERSION, project.yml, AppViewModel, and SettingsSheet
        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "4.9.2")

        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"4.9.2\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"40902\""))

        let appVmSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/AppViewModel.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(appVmSrc.contains("VaultManager(appVersion: \"4.9.2\")"))

        let settingsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/SettingsSheet.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(settingsSrc.contains("exportJSON(appVersion: \"4.9.2\")"))

        // 2. Dedicated TTS player file must be completely deleted
        let ttsPlayerUrl = repoRoot.appendingPathComponent("RunNoteApp/Sources/OfflineTtsPlayer.swift")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: ttsPlayerUrl.path),
            "OfflineTtsPlayer.swift must be deleted"
        )

        // 3. Zero remaining TTS / read-aloud UI or engine symbols across app & core sources
        let checkedRelPaths = [
            "RunNoteApp/Sources/AppViewModel.swift",
            "RunNoteApp/Sources/MainShellView.swift",
            "RunNoteApp/Sources/EditorMetaSheetView.swift",
            "RunNoteApp/Sources/TextNoteEditorView.swift",
            "RunNoteApp/Sources/VoiceNoteEditorView.swift",
            "Packages/RunNoteCore/Sources/RunNoteCore/OfflineAiEngine.swift",
        ]
        let forbiddenTokens = [
            "OfflineTtsPlayer",
            "FloatingReadAloudBar",
            "ReadAloudUtteranceItem",
            "buildReadAloudUtterances",
            "splitReadAloudUtterances",
            "cleanMarkdownForSpeech",
            "AVSpeechSynthesizer",
            "AVSpeechUtterance",
            "暂无可朗读内容",
            "停止朗读",
            "Label(\"朗读\"",
            "Text(\"朗读\")",
        ]
        for rel in checkedRelPaths {
            let src = try String(contentsOf: repoRoot.appendingPathComponent(rel), encoding: .utf8)
            for token in forbiddenTokens {
                XCTAssertFalse(src.contains(token), "\(rel) must not contain removed TTS token: \(token)")
            }
        }

        // 4. Offline ASR speech-to-text, 4-language translation, voice DSP, and Vision OCR remain intact
        let asrKeys = Set(OfflineAiEngine.supportedAsrLanguages.map(\.key))
        XCTAssertTrue(asrKeys.isSuperset(of: ["auto", "zh-CN", "yue-CN", "en-US", "ja-JP", "ko-KR"]))
        XCTAssertEqual(OfflineAiEngine.shared.detectSourceLanguage("今天完成离线语音转写校验。", targetLang: "en"), "zh")
        XCTAssertEqual(OfflineAiEngine.shared.detectSourceLanguage("Hello from RunNote offline engine.", targetLang: "zh"), "en")
        XCTAssertEqual(OfflineAiEngine.shared.detectSourceLanguage("こんにちは世界。", targetLang: "zh"), "ja")
        XCTAssertEqual(OfflineAiEngine.shared.detectSourceLanguage("안녕하세요 반갑습니다.", targetLang: "zh"), "ko")
        XCTAssertEqual(OcrConfig().mode, "offline")
        XCTAssertEqual(VoiceConfig().mode, "offline")
    }
}
