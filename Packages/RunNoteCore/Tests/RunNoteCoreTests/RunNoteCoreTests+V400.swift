import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {
    func testV400WikiLinksRoundTripRelationsAndAutoCreation() throws {
        let tmpDir = try makeTempDir("v400-wikilinks")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "4.0.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")
        for seed in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seed.id, permanent: true)
        }

        let targetNote = try vault.createNote(
            type: "text",
            title: "核心网关配置",
            content: [
                "markdown": .string("主路由 VLAN 规划"),
                "html": .string("<p>主路由 VLAN 规划</p>"),
                "embeds": .array([]),
            ]
        )

        let secondTarget = try vault.createNote(
            type: "text",
            title: "灾备演练手册",
            content: [
                "markdown": .string("异地冷备校验"),
                "html": .string("<p>异地冷备校验</p>"),
                "embeds": .array([]),
            ]
        )

        // 1. HTML <-> Markdown round-trip & code-block exclusion
        let rawMd = """
        # 架构总览

        请结合 [[\(targetNote.id)|核心网关配置]] 与 [[灾备演练手册]] 评估，另见 [[待补充方案]]。
        行内代码 `[[不应解析的伪链接]]` 保持原样。

        ```markdown
        [[代码块内的伪链接]]
        ```

        | 阶段 | 关联文档 |
        | --- | --- |
        | 一期 | [[\(targetNote.id)|核心网关配置]] |
        """

        let tokens = NoteLinkGraphEngine.extractWikiLinks(fromMarkdown: rawMd)
        XCTAssertEqual(tokens.count, 3)
        XCTAssertEqual(tokens[0].targetNoteId, targetNote.id)
        XCTAssertEqual(tokens[0].targetTitle, "核心网关配置")
        XCTAssertEqual(tokens[1].targetNoteId, "")
        XCTAssertEqual(tokens[1].targetTitle, "灾备演练手册")
        XCTAssertEqual(tokens[2].targetTitle, "待补充方案")
        XCTAssertFalse(tokens.contains(where: { $0.targetTitle.contains("伪链接") }))

        let convertedHtml = NoteCodec.markdownToHtml(rawMd)
        XCTAssertTrue(
            convertedHtml.contains(
                "<a class=\"rn-wikilink\" data-note-id=\"\(targetNote.id)\" data-note-title=\"核心网关配置\">[[核心网关配置]]</a>"
            )
        )
        XCTAssertTrue(
            convertedHtml.contains(
                "<a class=\"rn-wikilink\" data-note-id=\"\" data-note-title=\"灾备演练手册\">[[灾备演练手册]]</a>"
            )
        )

        let roundTrippedMd = NoteCodec.htmlToMarkdown(convertedHtml)
        XCTAssertTrue(roundTrippedMd.contains("[[\(targetNote.id)|核心网关配置]]"))
        XCTAssertTrue(roundTrippedMd.contains("[[灾备演练手册]]"))
        XCTAssertTrue(roundTrippedMd.contains("`[[不应解析的伪链接]]`"))
        XCTAssertTrue(roundTrippedMd.contains("[[代码块内的伪链接]]"))

        let sourceNote = try vault.createNote(
            type: "text",
            title: "系统架构设计",
            content: [
                "markdown": .string(rawMd),
                "html": .string(convertedHtml),
                "embeds": .array([]),
            ]
        )

        // 2. Outgoing & Backlinks verification
        let srcRel = try NoteLinkGraphEngine.relations(for: sourceNote.id, in: vault)
        XCTAssertEqual(srcRel.outgoing.count, 3)
        XCTAssertTrue(srcRel.outgoing.contains(where: { $0.noteId == targetNote.id && $0.exists }))
        XCTAssertTrue(srcRel.outgoing.contains(where: { $0.noteId == secondTarget.id && $0.exists }))
        XCTAssertTrue(srcRel.outgoing.contains(where: { $0.noteTitle == "待补充方案" && !$0.exists }))

        let targetRel = try NoteLinkGraphEngine.relations(for: targetNote.id, in: vault)
        XCTAssertEqual(targetRel.backlinks.count, 1)
        XCTAssertEqual(targetRel.backlinks[0].noteId, sourceNote.id)
        XCTAssertEqual(targetRel.backlinks[0].noteTitle, "系统架构设计")
        XCTAssertNil(targetRel.backlinks[0].viaNodeId)
        XCTAssertNil(targetRel.backlinks[0].viaNodeLabel)

        let titleLinkedRel = try NoteLinkGraphEngine.relations(for: secondTarget.id, in: vault)
        XCTAssertEqual(titleLinkedRel.backlinks.count, 1)
        XCTAssertEqual(titleLinkedRel.backlinks[0].noteId, sourceNote.id)

        // 3. `resolveOrCreateWikiLink` existing lookup + auto-creation
        let existingByToken = try NoteLinkGraphEngine.resolveOrCreateWikiLink(
            vault: vault,
            idOrTitle: "[[\(targetNote.id)|核心网关配置]]"
        )
        XCTAssertFalse(existingByToken.created)
        XCTAssertEqual(existingByToken.note.id, targetNote.id)

        let existingByTitle = try NoteLinkGraphEngine.resolveOrCreateWikiLink(
            vault: vault,
            idOrTitle: "灾备演练手册"
        )
        XCTAssertFalse(existingByTitle.created)
        XCTAssertEqual(existingByTitle.note.id, secondTarget.id)

        let autoCreated = try NoteLinkGraphEngine.resolveOrCreateWikiLink(
            vault: vault,
            idOrTitle: "[[待补充方案]]"
        )
        XCTAssertTrue(autoCreated.created)
        XCTAssertEqual(autoCreated.note.title, "待补充方案")
        XCTAssertEqual(autoCreated.note.type, "text")

        // After auto-creation, sourceNote's previously unresolved link resolves to `autoCreated.note`
        // and `autoCreated.note` automatically gains `sourceNote` in its backlinks!
        let autoBacklinks = try NoteLinkGraphEngine.relations(for: autoCreated.note.id, in: vault).backlinks
        XCTAssertEqual(autoBacklinks.count, 1)
        XCTAssertEqual(autoBacklinks[0].noteId, sourceNote.id)
    }

    func testV400DiagramNodeMountAndUnmountOnTopologyAndMindmap() throws {
        let tmpDir = try makeTempDir("v400-node-mounts")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "4.0.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")
        for seed in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seed.id, permanent: true)
        }

        let runbookNote = try vault.createNote(
            type: "text",
            title: "NAS 维护记录",
            content: [
                "markdown": .string("RAID 阵列巡检"),
                "html": .string("<p>RAID 阵列巡检</p>"),
                "embeds": .array([]),
            ]
        )

        // 1. Topology note with `nodes` array
        let topoNote = try vault.createNote(
            type: "topology",
            title: "机房核心拓扑",
            content: [
                "gridSnap": .bool(true),
                "showGrid": .bool(true),
                "nodes": .array([
                    .object([
                        "id": .string("dev-core-sw"),
                        "deviceType": .string("switch"),
                        "name": .string("万兆核心交换机"),
                        "ip": .string("10.0.0.2"),
                        "role": .string("汇聚层"),
                    ]),
                    .object([
                        "id": .string("dev-nas-01"),
                        "deviceType": .string("nas"),
                        "name": .string("存储阵列柜"),
                        "ip": .string("10.0.0.10"),
                        "role": .string("备份池"),
                    ]),
                ]),
                "links": .array([]),
            ]
        )

        let topoAfterMount = try NoteLinkGraphEngine.mountNoteOnNode(
            vault: vault,
            diagramNoteId: topoNote.id,
            nodeId: "dev-nas-01",
            targetNoteId: runbookNote.id
        )
        let parsedTopoMounts = NoteLinkGraphEngine.parseNodeLinks(from: topoAfterMount.content)
        XCTAssertEqual(parsedTopoMounts["dev-nas-01"]?.map(\.noteId), [runbookNote.id])

        // Verify WebCanvas save-back preservation when JS emits canvas content without `nodeLinks`
        var incomingCanvasUpdate = NoteLinkGraphEngine.strippingNodeLinks(topoAfterMount.content)
        incomingCanvasUpdate["showGrid"] = .bool(false)
        let preserved = NoteLinkGraphEngine.mergePreservingNodeLinks(
            existingContent: topoAfterMount.content,
            incomingCanvasContent: incomingCanvasUpdate,
            noteType: "topology"
        )
        XCTAssertEqual(NoteLinkGraphEngine.parseNodeLinks(from: preserved)["dev-nas-01"]?.first?.noteId, runbookNote.id)

        // 2. Mindmap note with nested `root` tree (and also verify flat `nodes` map extraction)
        let mindmapTreeNote = try vault.createNote(
            type: "mindmap",
            title: "季度研发路线图",
            content: [
                "layout": .string("balanced"),
                "root": .object([
                    "id": .string("mm-root"),
                    "text": .string("年度目标"),
                    "children": .array([
                        .object([
                            "id": .string("mm-storage"),
                            "text": .string("分布式存储升级"),
                            "children": .array([]),
                        ]),
                    ]),
                ]),
            ]
        )

        let mindmapAfterMount = try NoteLinkGraphEngine.mountNoteOnNode(
            vault: vault,
            diagramNoteId: mindmapTreeNote.id,
            nodeId: "mm-storage",
            targetNoteId: runbookNote.id
        )
        XCTAssertEqual(
            NoteLinkGraphEngine.parseNodeLinks(from: mindmapAfterMount.content)["mm-storage"]?.first?.noteId,
            runbookNote.id
        )

        // Also test `createTitle` auto-creation mount on Mindmap default flat `nodes` format
        let flatMindmap = try vault.createNote(
            type: "mindmap",
            title: "默认结构导图",
            content: NoteCodec.defaultContent(forType: "mindmap")
        )
        let flatAfterCreateMount = try NoteLinkGraphEngine.mountNoteOnNode(
            vault: vault,
            diagramNoteId: flatMindmap.id,
            nodeId: "n1",
            createTitle: "分支专项笔记"
        )
        let createdRef = try XCTUnwrap(
            NoteLinkGraphEngine.parseNodeLinks(from: flatAfterCreateMount.content)["n1"]?.first
        )
        XCTAssertEqual(createdRef.noteTitle, "分支专项笔记")
        let createdBacklinks = try NoteLinkGraphEngine.relations(for: createdRef.noteId, in: vault).backlinks
        XCTAssertEqual(createdBacklinks.count, 1)
        XCTAssertEqual(createdBacklinks[0].viaNodeId, "n1")
        XCTAssertEqual(createdBacklinks[0].viaNodeLabel, "分支想法一")

        // Verify `runbookNote` backlinks include BOTH Topology (`存储阵列柜`) and Mindmap (`分布式存储升级`)
        let runbookRel = try NoteLinkGraphEngine.relations(for: runbookNote.id, in: vault)
        XCTAssertEqual(runbookRel.backlinks.count, 2)
        let topoBacklink = try XCTUnwrap(runbookRel.backlinks.first(where: { $0.noteId == topoNote.id }))
        XCTAssertEqual(topoBacklink.viaNodeId, "dev-nas-01")
        XCTAssertEqual(topoBacklink.viaNodeLabel, "存储阵列柜")

        let mmBacklink = try XCTUnwrap(runbookRel.backlinks.first(where: { $0.noteId == mindmapTreeNote.id }))
        XCTAssertEqual(mmBacklink.viaNodeId, "mm-storage")
        XCTAssertEqual(mmBacklink.viaNodeLabel, "分布式存储升级")

        // 3. Unmount from Topology & Mindmap and verify backlinks clean up
        _ = try NoteLinkGraphEngine.unmountNoteFromNode(
            vault: vault,
            diagramNoteId: topoNote.id,
            nodeId: "dev-nas-01",
            targetNoteId: runbookNote.id
        )
        let afterFirstUnmount = try NoteLinkGraphEngine.relations(for: runbookNote.id, in: vault)
        XCTAssertEqual(afterFirstUnmount.backlinks.map(\.noteId), [mindmapTreeNote.id])

        _ = try NoteLinkGraphEngine.unmountNoteFromNode(
            vault: vault,
            diagramNoteId: mindmapTreeNote.id,
            nodeId: "mm-storage",
            targetNoteId: runbookNote.id
        )
        let afterBothUnmount = try NoteLinkGraphEngine.relations(for: runbookNote.id, in: vault)
        XCTAssertTrue(afterBothUnmount.backlinks.isEmpty)
    }

    func testV400BuildKnowledgeGraphNodesEdgesAndDeterministicLayout() throws {
        let tmpDir = try makeTempDir("v400-knowledge-graph")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "4.0.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")
        for seed in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seed.id, permanent: true)
        }

        let nA = try vault.createNote(type: "text", title: "节点甲")
        let nB = try vault.createNote(type: "text", title: "节点乙")
        let nOrphan = try vault.createNote(type: "voice", title: "独立录音")
        let nTopo = try vault.createNote(
            type: "topology",
            title: "园区网",
            content: [
                "nodes": .array([
                    .object(["id": .string("gw-1"), "name": .string("出口防火墙")]),
                ]),
                "links": .array([]),
            ]
        )
        let trashed = try vault.createNote(
            type: "text",
            title: "已删除草稿",
            content: [
                "markdown": .string("[[\(nA.id)|节点甲]]"),
                "html": .string(NoteCodec.markdownToHtml("[[\(nA.id)|节点甲]]")),
                "embeds": .array([]),
            ]
        )
        try vault.deleteNote(noteId: trashed.id, permanent: false)

        var updatedA = try vault.getNote(noteId: nA.id)
        let linkMd = "关联到 [[\(nB.id)|节点乙]]"
        updatedA.content["markdown"] = .string(linkMd)
        updatedA.content["html"] = .string(NoteCodec.markdownToHtml(linkMd))
        _ = try vault.saveNote(updatedA)

        _ = try NoteLinkGraphEngine.mountNoteOnNode(
            vault: vault,
            diagramNoteId: nTopo.id,
            nodeId: "gw-1",
            targetNoteId: nB.id
        )

        let graph1 = try NoteLinkGraphEngine.buildKnowledgeGraph(in: vault)
        let graph2 = try NoteLinkGraphEngine.buildKnowledgeGraph(in: vault)

        // Trashed note excluded; 4 active nodes present
        XCTAssertEqual(graph1.nodes.count, 4)
        XCTAssertFalse(graph1.nodes.contains(where: { $0.id == trashed.id }))
        XCTAssertEqual(graph1.edges.count, 2)
        XCTAssertTrue(graph1.edges.contains(where: {
            $0.sourceNoteId == nA.id && $0.targetNoteId == nB.id && $0.kind == "wikilink"
        }))
        XCTAssertTrue(graph1.edges.contains(where: {
            $0.sourceNoteId == nTopo.id && $0.targetNoteId == nB.id && $0.kind == "nodeMount" && $0.viaNodeLabel == "出口防火墙"
        }))

        let nodeBEntry = try XCTUnwrap(graph1.nodes.first(where: { $0.id == nB.id }))
        XCTAssertEqual(nodeBEntry.degree, 2)
        let orphanEntry = try XCTUnwrap(graph1.nodes.first(where: { $0.id == nOrphan.id }))
        XCTAssertEqual(orphanEntry.degree, 0)

        // Deterministic & non-NaN layout coordinates check
        XCTAssertEqual(graph1.layoutPositions, graph2.layoutPositions)
        XCTAssertEqual(graph1.layoutPositions.count, 4)
        for node in graph1.nodes {
            let pt = try XCTUnwrap(graph1.layoutPositions[node.id])
            XCTAssertFalse(pt.x.isNaN)
            XCTAssertFalse(pt.y.isNaN)
            XCTAssertTrue(pt.x.isFinite)
            XCTAssertTrue(pt.y.isFinite)
        }

        // Distinct nodes do not collapse to identical coordinates
        let pA = try XCTUnwrap(graph1.layoutPositions[nA.id])
        let pB = try XCTUnwrap(graph1.layoutPositions[nB.id])
        XCTAssertGreaterThan(hypot(pA.x - pB.x, pA.y - pB.y), 1.0)
    }
}
