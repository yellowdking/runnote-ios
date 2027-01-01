import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    func testV493SniffMimeAndExtDetectsMagicBytes() {
        let gif89a = Data("GIF89a".utf8) + Data([1, 0, 1, 0, 0, 0, 0])
        let gif87a = Data("GIF87a".utf8) + Data([1, 0, 1, 0, 0, 0, 0])
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let jpgBytes = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let webpBytes = Data("RIFF".utf8) + Data([0x10, 0x00, 0x00, 0x00]) + Data("WEBP".utf8)

        let rGif89 = ImageTranscoder.sniffMimeAndExt(bytes: gif89a, declaredMime: "image/png")
        XCTAssertEqual(rGif89.mime, "image/gif")
        XCTAssertEqual(rGif89.ext, "gif")

        let rGif87 = ImageTranscoder.sniffMimeAndExt(bytes: gif87a, declaredMime: "application/octet-stream")
        XCTAssertEqual(rGif87.mime, "image/gif")
        XCTAssertEqual(rGif87.ext, "gif")

        let rPng = ImageTranscoder.sniffMimeAndExt(bytes: pngBytes, declaredMime: "application/octet-stream")
        XCTAssertEqual(rPng.mime, "image/png")
        XCTAssertEqual(rPng.ext, "png")

        let rJpg = ImageTranscoder.sniffMimeAndExt(bytes: jpgBytes, declaredMime: "application/octet-stream")
        XCTAssertEqual(rJpg.mime, "image/jpeg")
        XCTAssertEqual(rJpg.ext, "jpg")

        let rWebp = ImageTranscoder.sniffMimeAndExt(bytes: webpBytes, declaredMime: "application/octet-stream")
        XCTAssertEqual(rWebp.mime, "image/webp")
        XCTAssertEqual(rWebp.ext, "webp")
    }

    func testV493PreviewPinchTransformClampAndReset() {
        let stageW = 1080.0
        let stageH = 1920.0

        let zoomed = PreviewTransformMath.computePinchTransform(
            currentScale: 1.0,
            currentOffsetX: 0.0,
            currentOffsetY: 0.0,
            centroidX: 810.0,
            centroidY: 1440.0,
            panX: 0.0,
            panY: 0.0,
            zoom: 2.0,
            stageWidth: stageW,
            stageHeight: stageH
        )
        XCTAssertEqual(zoomed.scale, 2.0, accuracy: 0.001)
        XCTAssertTrue(zoomed.offsetX < 0.0 && zoomed.offsetY < 0.0)

        let clampedMax = PreviewTransformMath.computePinchTransform(
            currentScale: zoomed.scale,
            currentOffsetX: zoomed.offsetX,
            currentOffsetY: zoomed.offsetY,
            centroidX: 540.0,
            centroidY: 960.0,
            panX: 0.0,
            panY: 0.0,
            zoom: 10.0,
            stageWidth: stageW,
            stageHeight: stageH
        )
        XCTAssertEqual(clampedMax.scale, 5.0, accuracy: 0.001)

        let reset = PreviewTransformMath.computePinchTransform(
            currentScale: 2.0,
            currentOffsetX: -120.0,
            currentOffsetY: 80.0,
            centroidX: 540.0,
            centroidY: 960.0,
            panX: 0.0,
            panY: 0.0,
            zoom: 0.25,
            stageWidth: stageW,
            stageHeight: stageH
        )
        XCTAssertEqual(reset.scale, 1.0, accuracy: 0.001)
        XCTAssertEqual(reset.offsetX, 0.0, accuracy: 0.001)
        XCTAssertEqual(reset.offsetY, 0.0, accuracy: 0.001)

        let zeroClamp = PreviewTransformMath.clampOffset(
            rawX: 100.0,
            rawY: 100.0,
            targetScale: 1.0,
            stageWidth: stageW,
            stageHeight: stageH
        )
        XCTAssertEqual(zeroClamp.x, 0.0, accuracy: 0.001)
        XCTAssertEqual(zeroClamp.y, 0.0, accuracy: 0.001)
    }

    func testV493SyncJadeThemeRelayCardAndIpadContracts() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 1. Version 5.0.0 / 50000 invariants
        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "5.0.0")

        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"5.0.0\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"50000\""))

        let appVmSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/AppViewModel.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(appVmSrc.contains("VaultManager(appVersion: \"5.0.0\")"))

        let settingsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/SettingsSheet.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(settingsSrc.contains("exportJSON(appVersion: \"5.0.0\")"))
        XCTAssertFalse(settingsSrc.contains("appearanceCard"))
        XCTAssertFalse(settingsSrc.contains("羊脂浅色"))
        XCTAssertFalse(settingsSrc.contains("墨玉深色"))

        // 2. Fixed Misty Glacial-Jade theme, brand mark, and iPad popover/layout helpers
        let themeSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/RunNoteTheme.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(themeSrc.contains("0xDCE5E6") && themeSrc.contains("0xE8EFEF") && themeSrc.contains("0x2E8B8A"))
        XCTAssertFalse(themeSrc.contains("inkJadeDark"))
        XCTAssertTrue(themeSrc.contains("struct RunNoteBrandMark"))
        XCTAssertTrue(themeSrc.contains("enum RunNoteAdaptiveLayout"))
        XCTAssertTrue(themeSrc.contains("popoverPresentationController"))

        let shellSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/MainShellView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(shellSrc.contains("RunNoteBrandMark("))
        XCTAssertTrue(shellSrc.contains(".navigationSplitViewStyle(.balanced)"))
        XCTAssertTrue(shellSrc.contains("navigationSplitViewColumnWidth"))

        let listSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/NoteListView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(listSrc.contains("RunNoteBrandMark("))

        // 3. Fullscreen image preview (no close X, gestures, media download)
        let componentsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteComponents.swift"),
            encoding: .utf8
        )
        let previewRange = componentsSrc.range(of: "struct FullscreenAssetImageViewer: View {")
        let markdownRange = componentsSrc.range(of: "// MARK: - Rich Markdown + GFM Pipe-Table Preview Pane")
        XCTAssertNotNil(previewRange)
        XCTAssertNotNil(markdownRange)
        if let pStart = previewRange?.lowerBound, let pEnd = markdownRange?.lowerBound, pStart < pEnd {
            let previewBlock = String(componentsSrc[pStart..<pEnd])
            XCTAssertFalse(previewBlock.contains("Image(systemName: \"xmark\")"))
            XCTAssertTrue(previewBlock.contains("MagnificationGesture"))
            XCTAssertTrue(previewBlock.contains("TapGesture(count: 2)"))
            XCTAssertTrue(previewBlock.contains("saveImageToPhotos"))
            XCTAssertTrue(previewBlock.contains("ImageTranscoder.sniffMimeAndExt"))
        }

        // 4. Redesigned SyncRelayConfigCard & zero plaintext passcode
        XCTAssertEqual(RelayGate.statusLabel(mode: "builtin"), "未配置中继")
        XCTAssertEqual(RelayGate.statusLabel(mode: "builtin_cn"), "官方默认中继")
        XCTAssertEqual(RelayGate.statusLabel(mode: "custom", customEndpoint: ""), "未配置中继")
        XCTAssertEqual(RelayGate.statusLabel(mode: "custom", customEndpoint: "https://relay.example.com"), "自定义中继")

        let relaySrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/RelayServiceSectionView.swift"),
            encoding: .utf8
        )
        let syncSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/SyncCenterSheet.swift"),
            encoding: .utf8
        )
        let cnPlain = String(bytes: [0x31, 0x30, 0x30, 0x31, 0x78, 0x78, 0x62, 0x6F, 0x78], encoding: .ascii)!
        XCTAssertFalse(relaySrc.contains(cnPlain))
        XCTAssertFalse(settingsSrc.contains(cnPlain))
        XCTAssertFalse(syncSrc.contains(cnPlain))
        for tok in ["连接测试", "配置中继", "修改名称", "自建中继", "未配置中继", "官方默认中继"] {
            XCTAssertTrue(relaySrc.contains(tok), "Missing token '\(tok)' in SyncRelayConfigCard")
        }
        XCTAssertTrue(settingsSrc.contains("SyncRelayConfigCard("))
        XCTAssertTrue(syncSrc.contains("SyncRelayConfigCard("))

        // 5. iPad WebCanvas ResizeObserver & macos-15 arm64 CI runner
        let bridgeJs = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/WebCanvas/ios-canvas-bridge.js"),
            encoding: .utf8
        )
        XCTAssertTrue(bridgeJs.contains("ResizeObserver"))

        let workflowYml = try String(
            contentsOf: repoRoot.appendingPathComponent(".github/workflows/release.yml"),
            encoding: .utf8
        )
        XCTAssertTrue(workflowYml.contains("runs-on: macos-26") || workflowYml.contains("runs-on: macos-15"))
        XCTAssertFalse(workflowYml.contains("-intel"))
    }
}
