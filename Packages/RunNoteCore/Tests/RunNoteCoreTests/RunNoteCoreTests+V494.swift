import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    func testV494SketchSelectionBridgeAndHostContracts() throws {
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

        // 2. ios-canvas-bridge.js contracts
        let bridgeSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/WebCanvas/ios-canvas-bridge.js"),
            encoding: .utf8
        )
        XCTAssertTrue(bridgeSrc.contains(".rn-sketch-selection-pill"))
        XCTAssertTrue(bridgeSrc.contains("function getSketchActiveTool()"))
        XCTAssertTrue(bridgeSrc.contains("function needsSketchTentativeBuffer()"))
        XCTAssertTrue(bridgeSrc.contains("ResizeObserver"))
        XCTAssertFalse(bridgeSrc.contains("currentType !== 'sketch'"))

        // 3. canvas-host.html contracts
        let hostSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/WebCanvas/canvas-host.html"),
            encoding: .utf8
        )
        XCTAssertTrue(hostSrc.contains("html[data-readonly=\"true\"] .rn-sketch-selection-pill"))
        XCTAssertTrue(hostSrc.contains("@media (max-width: 679px)"))
    }
}
