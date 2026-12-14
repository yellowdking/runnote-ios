import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    func testV495SelfSaveRemountGuardAndTouchMoveContracts() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 1. Version 4.9.5 / 40905 invariants
        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "4.9.5")

        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"4.9.5\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"40905\""))

        let appVmSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/AppViewModel.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(appVmSrc.contains("VaultManager(appVersion: \"4.9.5\")"))

        let settingsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/SettingsSheet.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(settingsSrc.contains("exportJSON(appVersion: \"4.9.5\")"))

        // 2. Self-save remount guard in WebCanvasView.swift
        let webCanvasViewSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/WebCanvasView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(webCanvasViewSrc.contains("isSelfOriginatedNoteUpdate"))
        XCTAssertTrue(webCanvasViewSrc.contains("lastSelfSavedContentHash"))
        XCTAssertTrue(webCanvasViewSrc.contains("!isSelfOriginated && nextCanvasOnly != curCanvasOnly"))

        // 3. touchmove non-passive preventDefault guard in ios-canvas-bridge.js
        let bridgeSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/WebCanvas/ios-canvas-bridge.js"),
            encoding: .utf8
        )
        XCTAssertTrue(bridgeSrc.contains("'touchmove'"))
        XCTAssertTrue(bridgeSrc.contains("ResizeObserver"))
        XCTAssertTrue(bridgeSrc.contains("needsSketchTentativeBuffer"))
    }
}
