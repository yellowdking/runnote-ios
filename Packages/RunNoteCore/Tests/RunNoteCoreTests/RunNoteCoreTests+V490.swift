import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    func testV490SelectFirstInlineImageInteractionPolicy() {
        // 1. Default unselected editable image: 100% scroll pass-through (allow2DDrag == false), tap selects, no delete overlay
        let unselected = NoteCodec.resolveInlineImageInteractionPolicy(isSelected: false, readOnly: false)
        XCTAssertFalse(unselected.allow2DDrag)
        XCTAssertEqual(unselected.tapAction, .select)
        XCTAssertFalse(unselected.showDeleteButton)
        XCTAssertEqual(unselected.dragActivationThresholdPt, 12.0, accuracy: 1e-9)

        // 2. Selected editable image: 2D drag enabled (>= 12pt), second tap opens fullscreen preview, delete button visible
        let selected = NoteCodec.resolveInlineImageInteractionPolicy(isSelected: true, readOnly: false)
        XCTAssertTrue(selected.allow2DDrag)
        XCTAssertEqual(selected.tapAction, .preview)
        XCTAssertTrue(selected.showDeleteButton)
        XCTAssertEqual(selected.dragActivationThresholdPt, 12.0, accuracy: 1e-9)

        // 3. Read-only / locked preview image: never drags or shows delete button, tap opens fullscreen preview directly
        let roUnselected = NoteCodec.resolveInlineImageInteractionPolicy(isSelected: false, readOnly: true)
        XCTAssertFalse(roUnselected.allow2DDrag)
        XCTAssertEqual(roUnselected.tapAction, .preview)
        XCTAssertFalse(roUnselected.showDeleteButton)

        let roSelected = NoteCodec.resolveInlineImageInteractionPolicy(isSelected: true, readOnly: true)
        XCTAssertFalse(roSelected.allow2DDrag)
        XCTAssertEqual(roSelected.tapAction, .preview)
        XCTAssertFalse(roSelected.showDeleteButton)
    }

    func testV490ScrollSafeSelectFirstSourceAndVersionContracts() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "4.9.0")

        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"4.9.0\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"40900\""))

        let componentsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteComponents.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(componentsSrc.contains("resolveInlineImageInteractionPolicy"))
        XCTAssertTrue(componentsSrc.contains("var allow2DDrag: Bool = false"))
        XCTAssertTrue(componentsSrc.contains("var dragActivationThresholdPt: CGFloat = 12.0"))
        XCTAssertTrue(componentsSrc.contains("dragActivatedBeyondDeadzone"))
        XCTAssertTrue(componentsSrc.contains("if policy.showDeleteButton"))
        XCTAssertTrue(componentsSrc.contains("selectedPreviewImageKey"))

        let editorSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteEditorView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(editorSrc.contains("selectedImageSegmentId"))
        XCTAssertTrue(editorSrc.contains("isSelected: selectedImageSegmentId == imgId"))
        XCTAssertTrue(editorSrc.contains("onSelect: { selectedImageSegmentId = imgId }"))
    }
}
