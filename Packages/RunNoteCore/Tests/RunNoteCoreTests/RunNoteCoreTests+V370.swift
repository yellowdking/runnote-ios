import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {
    func testV370QuickCaptureExtractInlineTagsPreservesHeadingsAndUrls() {
        let raw = """
        # 架构会议纪要
        ## 进展同步
        参考文档 https://example.com/docs/guide#install-step 与 [内部章节](#section-2) #灵感 #SwiftUI
        推进快捷速记弹窗设计，#工作_2026 #todo-list #灵感
        """

        let parsed = QuickCaptureService.extractInlineTags(from: raw)
        XCTAssertEqual(parsed.tags, ["灵感", "SwiftUI", "工作_2026", "todo-list"])
        XCTAssertTrue(parsed.cleanText.contains("# 架构会议纪要"))
        XCTAssertTrue(parsed.cleanText.contains("## 进展同步"))
        XCTAssertTrue(parsed.cleanText.contains("https://example.com/docs/guide#install-step"))
        XCTAssertTrue(parsed.cleanText.contains("[内部章节](#section-2)"))
        XCTAssertFalse(parsed.cleanText.contains("#灵感"))
        XCTAssertFalse(parsed.cleanText.contains("#SwiftUI"))
        XCTAssertFalse(parsed.cleanText.contains("#工作_2026"))
        XCTAssertFalse(parsed.cleanText.contains("#todo-list"))

        // Leading hashtag on single line & tag-only line cleanup
        let leading = QuickCaptureService.extractInlineTags(from: "#随手记 买咖啡和牛奶\n#生活 #待办")
        XCTAssertEqual(leading.cleanText, "买咖啡和牛奶")
        XCTAssertEqual(leading.tags, ["随手记", "生活", "待办"])
    }

    func testV370StandaloneQuickCaptureTextImagesAndPureVoice() throws {
        let tmpDir = try makeTempDir("v370-standalone")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "3.7.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")

        let pngBytes = try makeSyntheticPng(width: 120, height: 90)
        let captured = try QuickCaptureService.submitQuickCapture(
            vault: vault,
            text: "# 现场白板拍照\n补充关键参数说明 #项目A #现场",
            extraTags: ["归档", "项目A"],
            imagePayloads: [(data: pngBytes, mime: "image/png")],
            appendToDaily: false
        )

        XCTAssertEqual(captured.type, "text")
        XCTAssertEqual(captured.title, "现场白板拍照")
        XCTAssertEqual(captured.notebookId, "nb-inbox")
        XCTAssertEqual(captured.tags, ["项目A", "现场", "归档"])

        let html = captured.content["html"]?.stringValue ?? ""
        let md = captured.content["markdown"]?.stringValue ?? ""
        XCTAssertTrue(md.contains("补充关键参数说明"))
        XCTAssertFalse(md.contains("#项目A"))

        let embeds = NoteCodec.extractTextEmbeds(content: captured.content, markdown: md)
        XCTAssertEqual(embeds.count, 1)
        let storedAsset = try vault.getAssetBytes(assetId: embeds[0].assetId)
        XCTAssertFalse(storedAsset.data.isEmpty)
        XCTAssertTrue(html.contains(embeds[0].assetId))

        // Pure audio without text/images creates a standalone `voice` note
        let sampleM4a = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41, 0x20])
        let voiceCaptured = try QuickCaptureService.submitQuickCapture(
            vault: vault,
            text: "",
            extraTags: ["语音速记"],
            audioPayload: (data: sampleM4a, mime: "audio/mp4", durationMs: 4200),
            appendToDaily: false
        )
        XCTAssertEqual(voiceCaptured.type, "voice")
        XCTAssertEqual(voiceCaptured.tags, ["语音速记"])
        let parsedVoice = parseVoiceNoteContent(voiceCaptured.content)
        XCTAssertEqual(parsedVoice.segments.count, 1)
        XCTAssertEqual(parsedVoice.durationMs, 4200)
        XCTAssertEqual(try vault.getAssetBytes(assetId: parsedVoice.segments[0].assetId).data, sampleM4a)
    }

    func testV370DailyQuickCaptureCreatesAndAppendsTimestampedEntries() throws {
        let tmpDir = try makeTempDir("v370-daily")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "3.7.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")

        var cal = Calendar.current
        cal.timeZone = TimeZone.current

        let morning = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 9, minute: 5)))
        let afternoon = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 14, minute: 38)))

        let expectedTitle = QuickCaptureService.dailyNoteTitle(for: morning, calendar: cal)
        XCTAssertEqual(expectedTitle, "速记 · 2026-12-06")

        // 1st submission creates `"速记 · 2026-12-06"`
        let first = try QuickCaptureService.submitQuickCapture(
            vault: vault,
            text: "早会确认发布节奏 #工作",
            extraTags: ["日报"],
            appendToDaily: true,
            now: morning
        )
        XCTAssertEqual(first.type, "text")
        XCTAssertEqual(first.title, "速记 · 2026-12-06")
        XCTAssertEqual(first.tags, ["工作", "日报"])
        let firstHtml = first.content["html"]?.stringValue ?? ""
        XCTAssertTrue(firstHtml.contains("<p><strong>09:05</strong> 早会确认发布节奏</p>"))

        // 2nd submission on the same day appends into the SAME note and merges tags + pasted image
        let pngBytes = try makeSyntheticPng(width: 80, height: 80)
        let second = try QuickCaptureService.submitQuickCapture(
            vault: vault,
            text: "补充剪贴板截图与结论 #评审 #工作",
            extraTags: ["跟进"],
            imagePayloads: [(data: pngBytes, mime: "image/png")],
            appendToDaily: true,
            now: afternoon
        )

        XCTAssertEqual(second.id, first.id)
        XCTAssertEqual(second.title, "速记 · 2026-12-06")
        XCTAssertEqual(second.tags, ["工作", "日报", "评审", "跟进"])

        let secondHtml = second.content["html"]?.stringValue ?? ""
        let secondMd = second.content["markdown"]?.stringValue ?? ""
        XCTAssertTrue(secondHtml.contains("<p><strong>09:05</strong> 早会确认发布节奏</p>"))
        XCTAssertTrue(secondHtml.contains("<p><strong>14:38</strong> 补充剪贴板截图与结论</p>"))

        let dailyEmbeds = NoteCodec.extractTextEmbeds(content: second.content, markdown: secondMd)
        XCTAssertEqual(dailyEmbeds.count, 1)
        XCTAssertTrue(secondHtml.contains(dailyEmbeds[0].assetId))

        let matchingDailyNotes = try vault.listNotes(trashed: false, type: "text").filter {
            $0.title == "速记 · 2026-12-06"
        }
        XCTAssertEqual(matchingDailyNotes.count, 1)
    }

    func testV370InfoPlistQuickActionsAndUrlSchemeMetadata() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let plistURL = repoRoot.appendingPathComponent("RunNoteApp/Info.plist")
        let plistData = try Data(contentsOf: plistURL)
        let root = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        )

        let shortcuts = try XCTUnwrap(root["UIApplicationShortcutItems"] as? [[String: Any]])
        XCTAssertEqual(shortcuts.count, 3)
        let types = shortcuts.compactMap { $0["UIApplicationShortcutItemType"] as? String }
        XCTAssertEqual(
            types,
            [
                "com.yellowdking.runnote.quick.text",
                "com.yellowdking.runnote.quick.clipboard",
                "com.yellowdking.runnote.quick.voice",
            ]
        )

        let urlTypes = try XCTUnwrap(root["CFBundleURLTypes"] as? [[String: Any]])
        let allSchemes = urlTypes.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
        XCTAssertTrue(allSchemes.contains("runnote"))
    }
}
