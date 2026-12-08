import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {

    func testV491Codec2DWrapCoordsBackwardCompatAndHtmlRoundtrip() {
        let aid = String(repeating: "a", count: 64)

        // 1. Classic flush-left, flush-right, and standalone "none" remain 100% byte-for-byte unchanged
        let classicLeft = NoteCodec.parseImageAltMeta("图片|w=45,wrap=left")
        XCTAssertEqual(classicLeft.alt, "图片")
        XCTAssertEqual(classicLeft.widthPercent, 45)
        XCTAssertEqual(classicLeft.wrapMode, "left")

        let classicLeftFull = NoteCodec.parseImageAltMetaFull("图片|w=45,wrap=left")
        XCTAssertEqual(classicLeftFull, ParsedImageAltMeta(alt: "图片", widthPercent: 45, wrapMode: "left", wrapXPct: nil, wrapYOffsetPt: nil))

        XCTAssertEqual(NoteCodec.formatImageAltMeta("图片", widthPercent: 45, wrapMode: "left"), "图片|w=45,wrap=left")
        XCTAssertEqual(
            NoteCodec.formatImageAltMeta("图片", widthPercent: 45, wrapMode: "left", wrapXPct: 0.0, wrapYOffsetPt: 0),
            "图片|w=45,wrap=left"
        )
        XCTAssertEqual(
            NoteCodec.formatImageAltMeta("图片", widthPercent: 45, wrapMode: "right", wrapXPct: 55.0, wrapYOffsetPt: 0),
            "图片|w=45,wrap=right"
        )
        XCTAssertEqual(
            NoteCodec.formatImageAltMeta("图片", widthPercent: 100, wrapMode: "none", wrapXPct: 28.5, wrapYOffsetPt: 92),
            "图片"
        )

        // 2. Continuous 2D interior & vertical offset coordinates parse, serialize, and roundtrip Markdown <-> HTML
        let parsed2D = NoteCodec.parseImageAltMetaFull("示意图|w=40,wrap=left,x=28.5,y=92")
        XCTAssertEqual(
            parsed2D,
            ParsedImageAltMeta(alt: "示意图", widthPercent: 40, wrapMode: "left", wrapXPct: 28.5, wrapYOffsetPt: 92)
        )
        XCTAssertEqual(
            NoteCodec.formatImageAltMeta("示意图", widthPercent: 40, wrapMode: "left", wrapXPct: 28.5, wrapYOffsetPt: 92),
            "示意图|w=40,wrap=left,x=28.5,y=92"
        )

        let blocks: [NoteBodyBlock] = [
            .text("第一段导语"),
            .image(assetId: aid, alt: "示意图", widthPercent: 40, wrapMode: "left", wrapXPct: 28.5, wrapYOffsetPt: 92),
            .text("正文围绕图片四周自然排布"),
        ]
        let mdSerialized = NoteCodec.serializeBodyBlocks(blocks)
        XCTAssertTrue(mdSerialized.contains("![示意图|w=40,wrap=left,x=28.5,y=92](asset://\(aid))"))
        XCTAssertEqual(NoteCodec.parseBodyBlocks(markdown: mdSerialized), blocks)

        let html = NoteCodec.markdownToHtml(mdSerialized)
        XCTAssertTrue(html.contains("data-width=\"40\""))
        XCTAssertTrue(html.contains("data-wrap=\"left\""))
        XCTAssertTrue(html.contains("data-x=\"28.5\""))
        XCTAssertTrue(html.contains("data-y=\"92\""))

        // 3. Desktop synced HTML with class="text-image-wrap", data-wrap="around", and transient .rn-wrap-strut spans
        let htmlWithStrut = html.replacingOccurrences(
            of: "正文围绕",
            with: "正文<span class=\"rn-wrap-strut\" contenteditable=\"false\" style=\"width:240px\"></span>围绕"
        )
        let mdOut = NoteCodec.htmlToMarkdown(htmlWithStrut)
        XCTAssertTrue(mdOut.contains("![image|w=40,wrap=left,x=28.5,y=92](asset://\(aid))"))
        XCTAssertTrue(mdOut.contains("正文围绕图片四周自然排布"))
        XCTAssertFalse(mdOut.contains("rn-wrap-strut"))
        XCTAssertEqual(NoteCodec.stripHtml("<p>正文<span class=\"rn-wrap-strut\"></span>围绕</p>"), "正文围绕")

        let desktopAroundHtml = "<p>前文</p><figure class=\"text-image-wrap is-free-wrap\" data-asset-id=\"\(aid)\" data-width=\"45\" data-wrap=\"around\" data-y=\"64\"><img data-asset-id=\"\(aid)\" alt=\"图例\" /></figure><p>四周环绕段落</p>"
        let mdFromAround = NoteCodec.htmlToMarkdown(desktopAroundHtml)
        XCTAssertTrue(mdFromAround.contains("![image|w=45,wrap=left,x=27.5,y=64](asset://\(aid))"))
    }

    func testV491Continuous2DWrapPlacementNoCenterDeadZoneAndEdgeExits() {
        // Simulate dragging a 40%-wide image (280pt on 700pt container) across a 400pt-tall host paragraph at y=120pt
        let xs: [Double] = [0, 6, 40, 120, 210, 300, 380, 415, 420]
        let placements = xs.map { gx in
            NoteCodec.computeContinuousWrapPlacement(
                proposedLeftPt: gx,
                proposedTopPt: 120.0,
                currentWidthPercent: 40,
                imageHeightPt: 160.0,
                containerWidthPt: 700.0,
                hostTextHeightPt: 400.0
            )
        }

        // Every single horizontal position overlapping text (including dead center gx=210 -> xPct=30.0, center=50%!)
        // stays wrapped in 4-sided mode — NEVER kicks out to "none"!
        for pl in placements {
            XCTAssertTrue(pl.isWrapped, "Expected continuous wrap across interior, got \(pl)")
            XCTAssertNotEqual(pl.wrapMode, "none")
            XCTAssertEqual(pl.wrapYOffsetPt, 120)
            XCTAssertEqual(pl.widthPercent, 40)
        }

        // Soft 10pt edge magnetism snaps cleanly to 0 and 420; interior positions track 1:1 continuously
        XCTAssertEqual(placements.map(\.leftPt), [0, 0, 40, 120, 210, 300, 380, 420, 420])
        XCTAssertEqual(placements[0].badgeLabel, "左环绕")
        XCTAssertEqual(placements[1].badgeLabel, "左环绕")
        XCTAssertEqual(placements[2].badgeLabel, "四周环绕")
        XCTAssertEqual(placements[4].badgeLabel, "四周环绕")
        XCTAssertEqual(placements[4].wrapXPct, 30.0)
        XCTAssertEqual(placements[6].badgeLabel, "四周环绕")
        XCTAssertEqual(placements[7].badgeLabel, "右环绕")
        XCTAssertEqual(placements[8].badgeLabel, "右环绕")

        // Auto-shrinks 100% standalone image to 45% when dragged into text, while preserving <=65% custom widths
        let autoShrunk = NoteCodec.computeContinuousWrapPlacement(
            proposedLeftPt: 100.0,
            proposedTopPt: 48.0,
            currentWidthPercent: 100,
            containerWidthPt: 360.0,
            hostTextHeightPt: 260.0
        )
        XCTAssertTrue(autoShrunk.isWrapped)
        XCTAssertEqual(autoShrunk.widthPercent, 45)
        XCTAssertEqual(autoShrunk.badgeLabel, "四周环绕")
        XCTAssertEqual(autoShrunk.wrapYOffsetPt, 48)

        // Smooth top & bottom exit back to standalone "none" ("上下包裹") only when dragged clearly outside host text
        let topExit = NoteCodec.computeContinuousWrapPlacement(
            proposedLeftPt: 100.0,
            proposedTopPt: -30.0,
            currentWidthPercent: 45,
            containerWidthPt: 360.0,
            hostTextHeightPt: 260.0
        )
        XCTAssertFalse(topExit.isWrapped)
        XCTAssertEqual(topExit.wrapMode, "none")
        XCTAssertEqual(topExit.exitEdge, "top")
        XCTAssertEqual(topExit.badgeLabel, "上下包裹")

        let bottomExit = NoteCodec.computeContinuousWrapPlacement(
            proposedLeftPt: 100.0,
            proposedTopPt: 290.0,
            currentWidthPercent: 45,
            containerWidthPt: 360.0,
            hostTextHeightPt: 260.0
        )
        XCTAssertFalse(bottomExit.isWrapped)
        XCTAssertEqual(bottomExit.wrapMode, "none")
        XCTAssertEqual(bottomExit.exitEdge, "bottom")
        XCTAssertEqual(bottomExit.badgeLabel, "上下包裹")
    }

    func testV491TextKitFourSidedExclusionAndVersionContracts() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let verStr = try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(verStr, "4.9.2")

        let projYml = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(projYml.contains("MARKETING_VERSION: \"4.9.2\""))
        XCTAssertTrue(projYml.contains("CURRENT_PROJECT_VERSION: \"40902\""))

        let representablesSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextEditorRepresentables.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            representablesSrc.contains("if rect.origin.x > 4 && refW > rect.width"),
            "Legacy right-wall clamp must be removed so interior 4-sided exclusion paths work continuously"
        )
        XCTAssertTrue(representablesSrc.contains("let minSideCol: CGFloat = 44"))
        XCTAssertTrue(representablesSrc.contains("exclBottom"))
        XCTAssertTrue(representablesSrc.contains("if rect.minY > 28"))

        let componentsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteComponents.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            componentsSrc.contains("if rect.origin.x > 4 && refW > rect.width"),
            "Preview exclusion view must also support continuous 4-sided exclusion rects"
        )
        XCTAssertTrue(componentsSrc.contains("computeContinuousWrapPlacement"))
        XCTAssertTrue(componentsSrc.contains("四周环绕"))

        let editorSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("RunNoteApp/Sources/TextNoteEditorView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(editorSrc.contains("applyContinuousImageDrag"))
        XCTAssertTrue(editorSrc.contains("CGRect(x: xOffsetPt, y: yOffsetPt, width: imgW, height: imgH)"))
    }
}
