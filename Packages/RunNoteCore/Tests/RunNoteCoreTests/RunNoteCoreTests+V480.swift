import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    // MARK: - 1. Hysteresis Drag Wrap Thresholds (`resolveImageDragWrapModeWithHysteresis`)

    func testV480ImageDragWrapModeWithHysteresisBoundarySweeps() {
        // 1a. Starting from `"none"`: switches at `< 0.32` -> `"left"` and `> 0.68` -> `"right"`
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: -0.10, currentWrap: "none"), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.0, currentWrap: "none"), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.319, currentWrap: "none"), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.32, currentWrap: "none"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.50, currentWrap: "none"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.68, currentWrap: "none"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.681, currentWrap: "none"), "right")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 1.10, currentWrap: "none"), "right")

        // 1b. Starting from `"left"`: stays `"left"` until `relativeX > 0.38`
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.10, currentWrap: "left"), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.33, currentWrap: "left"), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.38, currentWrap: "left"), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.381, currentWrap: "left"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.68, currentWrap: "left"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.681, currentWrap: "left"), "right")

        // 1c. Starting from `"right"`: stays `"right"` until `relativeX < 0.62`
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.90, currentWrap: "right"), "right")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.65, currentWrap: "right"), "right")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.62, currentWrap: "right"), "right")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.619, currentWrap: "right"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.32, currentWrap: "right"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.319, currentWrap: "right"), "left")

        // 1d. Invalid `currentWrap` falls back to `"none"` hysteresis band; NaN/Infinity preserve normalized state
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: 0.35, currentWrap: "unknown"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: .nan, currentWrap: "none"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: .infinity, currentWrap: "none"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: -.infinity, currentWrap: "none"), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: .nan, currentWrap: "left"), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: .infinity, currentWrap: "right"), "right")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapModeWithHysteresis(relativeX: -.infinity, currentWrap: "invalid"), "none")

        // 1e. 1-arg `resolveImageDragWrapMode(relativeX:)` remains intact
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.25), "left")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.50), "none")
        XCTAssertEqual(NoteCodec.resolveImageDragWrapMode(relativeX: 0.75), "right")
    }

    // MARK: - 2. Smart Paragraph Pairing When Transitioning Image From `"none"` to `"left"` / `"right"`

    func testV480AutoPairParagraphForImageWrap() {
        let aid = "b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90a1"

        // 2a. Multi-paragraph preceding text + empty trailing text -> pulls last non-empty paragraph into trailing wrap slot
        let blocksMulti: [NoteBodyBlock] = [
            .text("第一段导语\n\n紧邻图片上方的长段落，开启左环绕后应立即环绕在图片右侧。\n"),
            .image(assetId: aid, alt: "图片", widthPercent: 100, wrapMode: "none"),
            .text(""),
        ]
        let pairedLeft = NoteCodec.autoPairParagraphForImageWrap(
            blocks: blocksMulti,
            imageIndex: 1,
            nextWrap: "left"
        )
        XCTAssertEqual(
            pairedLeft,
            [
                .text("第一段导语"),
                .image(assetId: aid, alt: "图片", widthPercent: 45, wrapMode: "left"),
                .text("紧邻图片上方的长段落，开启左环绕后应立即环绕在图片右侧。"),
            ]
        )

        // 2b. Single-paragraph preceding text + empty trailing text -> pulls that paragraph cleanly
        let blocksSingle: [NoteBodyBlock] = [
            .text("唯一一段正文内容"),
            .image(assetId: aid, alt: "图片", widthPercent: 55, wrapMode: "none"),
            .text(""),
        ]
        let pairedRight = NoteCodec.autoPairParagraphForImageWrap(
            blocks: blocksSingle,
            imageIndex: 1,
            nextWrap: "right"
        )
        XCTAssertEqual(
            pairedRight,
            [
                .text(""),
                .image(assetId: aid, alt: "图片", widthPercent: 55, wrapMode: "right"),
                .text("唯一一段正文内容"),
            ]
        )

        // 2c. Non-empty trailing text already exists -> preserves both preceding and trailing text untouched
        let blocksAlreadyPaired: [NoteBodyBlock] = [
            .text("上方段落"),
            .image(assetId: aid, alt: "图片", widthPercent: 100, wrapMode: "none"),
            .text("下方已有环绕段落"),
        ]
        let preserved = NoteCodec.autoPairParagraphForImageWrap(
            blocks: blocksAlreadyPaired,
            imageIndex: 1,
            nextWrap: "left"
        )
        XCTAssertEqual(
            preserved,
            [
                .text("上方段落"),
                .image(assetId: aid, alt: "图片", widthPercent: 45, wrapMode: "left"),
                .text("下方已有环绕段落"),
            ]
        )
    }

    // MARK: - 3. Word-Style TextKit `exclusionPaths` Square Wrap, 2D Gesture & `v4.8.0` Version Contracts

    func testV480WordStyleExclusionPaths2DGestureAndVersionContracts() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 3a. Version sync (`4.8.0` / `40800`) across VERSION, project.yml, AppViewModel & SettingsSheet
        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "4.9.0")

        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"4.9.0\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"40900\""))

        let appVmSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/AppViewModel.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(appVmSrc.contains("VaultManager(appVersion: \"4.9.0\")"))

        let settingsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/SettingsSheet.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(settingsSrc.contains("exportJSON(appVersion: \"4.9.0\")"))

        // 3b. Native TextKit `exclusionPaths` L-shaped square wrap in Edit & Preview modes
        let representablesSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextEditorRepresentables.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(representablesSrc.contains("var exclusionRect: CGRect? = nil"))
        XCTAssertTrue(representablesSrc.contains("textContainer.exclusionPaths"))
        XCTAssertTrue(representablesSrc.contains("UIBezierPath(rect: containerRect)"))

        let componentsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteComponents.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(componentsSrc.contains("WrappedMarkdownExclusionTextView"))
        XCTAssertTrue(componentsSrc.contains("textContainer.exclusionPaths"))

        // 3c. Grip clutter & horizontal-only pan block removed; 2D short-press drag + long-press OCR + centered `"none"` wrap active
        XCTAssertFalse(componentsSrc.contains("circle.grid.2x3.fill"), "Top-leading grip icon clutter must be removed")
        XCTAssertFalse(componentsSrc.contains("Grip2DPanGestureRecognizer"), "Corner-restricted grip recognizer must be removed")
        XCTAssertFalse(componentsSrc.contains("abs(vel.x) > abs(vel.y) * 1.25"), "Horizontal-only pan velocity lock must be removed")

        XCTAssertTrue(componentsSrc.contains("image2DPanRecognizer"))
        XCTAssertTrue(componentsSrc.contains("shouldBeRequiredToFailBy"))
        XCTAssertTrue(componentsSrc.contains("minimumPressDuration = 0.50"))
        XCTAssertTrue(componentsSrc.contains("allowableMovement = 10"))
        XCTAssertTrue(componentsSrc.contains("resolveImageDragWrapModeWithHysteresis"))
        XCTAssertTrue(componentsSrc.contains("onLiveWrapCommit"))
        XCTAssertTrue(componentsSrc.contains("updateEdgeAutoScroll"))
        XCTAssertTrue(componentsSrc.contains("wrapMode == \"left\" ? .leading : (wrapMode == \"right\" ? .trailing : .center)"))

        // 3d. Editor `ZStack` L-wrap, measured image height, smart paragraph pairing & Preview 2D vertical move wiring
        let editorSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteEditorView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(editorSrc.contains("wrappedImageHeightById"))
        XCTAssertTrue(editorSrc.contains("exclusionRect: excl"))
        XCTAssertTrue(editorSrc.contains("splitLastNonEmptyParagraph"))
        XCTAssertTrue(editorSrc.contains("moveImageLineByAssetId"))
        XCTAssertTrue(editorSrc.contains("onMoveAsset:"))
    }
}
