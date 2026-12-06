import Foundation
import XCTest
@testable import RunNoteCore

extension RunNoteCoreTests {
    func testV390TodoAggregationAcrossNotesAndTrashedExclusion() throws {
        let tmpDir = try makeTempDir("v390-todo-agg")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "3.9.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")

        // Clean initial seed notes so test assertions are isolated
        for seedSummary in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seedSummary.id, permanent: true)
        }

        let note1Md = """
        # 研发计划

        普通说明段落，以及行内代码 `- [ ] 伪待办 @2026-12-01` 不应被解析为截止时间。

        ```markdown
        - [ ] 代码块内的示例任务 @2026-12-02 08:00
        ```

        - [ ] 完成核心存储评审 @2026-12-06 09:30
        - [x] 整理跨端接口文档 @2026-12-05
        - [ ] 补充回归用例 @2026-12-08 14:00
        """
        let note1 = try vault.createNote(
            type: "text",
            title: "研发计划",
            content: [
                "markdown": .string(note1Md),
                "html": .string(NoteCodec.markdownToHtml(note1Md)),
                "embeds": .array([]),
            ]
        )

        // HTML-only note using `data-checked`, `data-due`, and `<input type="checkbox">`
        let note2Html = """
        <p>部门例会纪要</p>
        <ul>
          <li>普通无序列表项</li>
          <li data-checked="false" data-due="2026-12-06">确认发布排期</li>
          <li><input type="checkbox" checked> 归档旧版说明</li>
        </ul>
        """
        let note2 = try vault.createNote(
            type: "text",
            title: "例会纪要",
            content: [
                "markdown": .string(""),
                "html": .string(note2Html),
                "embeds": .array([]),
            ]
        )

        // Trashed note whose tasks MUST be excluded
        let trashedMd = "- [ ] 已废弃的旧待办 @2026-12-06 10:00\n- [x] 已删除已完成项"
        let trashedNote = try vault.createNote(
            type: "text",
            title: "废弃草稿",
            content: [
                "markdown": .string(trashedMd),
                "html": .string(NoteCodec.markdownToHtml(trashedMd)),
                "embeds": .array([]),
            ]
        )
        try vault.deleteNote(noteId: trashedNote.id, permanent: false)

        let cal = Calendar.current
        let refNow = try XCTUnwrap(
            cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12, minute: 0, second: 0))
        )

        let todos = try TodoAggregator.listTodos(in: vault, now: refNow)
        XCTAssertEqual(todos.count, 5)
        XCTAssertFalse(todos.contains(where: { $0.noteId == trashedNote.id }))
        XCTAssertFalse(todos.contains(where: { $0.text.contains("代码块内") }))

        let n1Items = todos.filter { $0.noteId == note1.id }
        XCTAssertEqual(n1Items.count, 3)
        XCTAssertEqual(n1Items[0].itemIndex, 0)
        XCTAssertEqual(n1Items[0].text, "完成核心存储评审")
        XCTAssertFalse(n1Items[0].checked)
        XCTAssertEqual(n1Items[0].dueAt, "2026-12-06 09:30")
        XCTAssertNotNil(n1Items[0].dueDate)
        XCTAssertTrue(n1Items[0].isDueToday(at: refNow, calendar: cal))
        XCTAssertTrue(n1Items[0].isOverdue(at: refNow, calendar: cal))

        XCTAssertEqual(n1Items[1].itemIndex, 1)
        XCTAssertEqual(n1Items[1].text, "整理跨端接口文档")
        XCTAssertTrue(n1Items[1].checked)
        XCTAssertEqual(n1Items[1].dueAt, "2026-12-05")
        XCTAssertFalse(n1Items[1].isOverdue(at: refNow, calendar: cal))

        XCTAssertEqual(n1Items[2].itemIndex, 2)
        XCTAssertEqual(n1Items[2].text, "补充回归用例")
        XCTAssertFalse(n1Items[2].checked)
        XCTAssertEqual(n1Items[2].dueAt, "2026-12-08 14:00")
        XCTAssertFalse(n1Items[2].isOverdue(at: refNow, calendar: cal))

        let n2Items = todos.filter { $0.noteId == note2.id }
        XCTAssertEqual(n2Items.count, 2)
        XCTAssertEqual(n2Items[0].itemIndex, 0)
        XCTAssertEqual(n2Items[0].text, "确认发布排期")
        XCTAssertFalse(n2Items[0].checked)
        XCTAssertEqual(n2Items[0].dueAt, "2026-12-06")
        XCTAssertTrue(n2Items[0].isDueToday(at: refNow, calendar: cal))
        XCTAssertFalse(n2Items[0].isOverdue(at: refNow, calendar: cal))

        XCTAssertEqual(n2Items[1].itemIndex, 1)
        XCTAssertEqual(n2Items[1].text, "归档旧版说明")
        XCTAssertTrue(n2Items[1].checked)
        XCTAssertEqual(n2Items[1].dueAt, "")
        XCTAssertNil(n2Items[1].dueDate)

        // Codable round-trip check
        let encoded = try JSONEncoder().encode(todos)
        let decoded = try JSONDecoder().decode([AggregatedTodoItem].self, from: encoded)
        XCTAssertEqual(decoded, todos)
    }

    func testV390TwoWayWriteBackPreservesSurroundingMarkdownAndHtml() throws {
        let tmpDir = try makeTempDir("v390-todo-writeback")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "3.9.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")

        let initialMd = """
        # 周度跟进

        前置背景段落保持原样不变。

        - [x] 第一项已完成任务
        - [ ] 第二项重点任务
        - [ ] 第三项收尾任务 @2026-12-10 18:00

        末尾总结备注段落保持原样不变。
        """
        let initialHtml = """
        <h1>周度跟进</h1><p class="intro-keep">前置背景段落保持原样不变。</p><ul class="checklist"><li data-checked="true">第一项已完成任务</li><li data-checked="false" class="keep-cls"><input type="checkbox"> 第二项重点任务</li><li data-checked="false" data-due="2026-12-10 18:00">第三项收尾任务 @2026-12-10 18:00</li></ul><p class="outro-keep">末尾总结备注段落保持原样不变。</p>
        """
        let created = try vault.createNote(
            type: "text",
            title: "周度跟进",
            content: [
                "markdown": .string(initialMd),
                "html": .string(initialHtml),
                "embeds": .array([]),
            ]
        )

        // 1. Set deadline on itemIndex == 1
        let afterSetDue = try TodoAggregator.setTodoDue(
            vault: vault,
            noteId: created.id,
            itemIndex: 1,
            dueAt: "2026-12-08 09:15"
        )
        let mdAfterDue = afterSetDue.content["markdown"]?.stringValue ?? ""
        let htmlAfterDue = afterSetDue.content["html"]?.stringValue ?? ""
        XCTAssertTrue(mdAfterDue.contains("前置背景段落保持原样不变。"))
        XCTAssertTrue(mdAfterDue.contains("末尾总结备注段落保持原样不变。"))
        XCTAssertTrue(mdAfterDue.contains("- [x] 第一项已完成任务"))
        XCTAssertTrue(mdAfterDue.contains("- [ ] 第二项重点任务 @2026-12-08 09:15"))
        XCTAssertTrue(mdAfterDue.contains("- [ ] 第三项收尾任务 @2026-12-10 18:00"))
        XCTAssertTrue(htmlAfterDue.contains("<p class=\"intro-keep\">前置背景段落保持原样不变。</p>"))
        XCTAssertTrue(htmlAfterDue.contains("<p class=\"outro-keep\">末尾总结备注段落保持原样不变。</p>"))
        XCTAssertTrue(htmlAfterDue.contains("data-due=\"2026-12-08 09:15\""))
        XCTAssertTrue(htmlAfterDue.contains("class=\"keep-cls\""))

        // 2. Toggle checked = true on itemIndex == 1
        let afterCheck = try TodoAggregator.setTodoChecked(
            vault: vault,
            noteId: created.id,
            itemIndex: 1,
            checked: true
        )
        let mdAfterCheck = afterCheck.content["markdown"]?.stringValue ?? ""
        let htmlAfterCheck = afterCheck.content["html"]?.stringValue ?? ""
        XCTAssertTrue(mdAfterCheck.contains("- [x] 第一项已完成任务"))
        XCTAssertTrue(mdAfterCheck.contains("- [x] 第二项重点任务 @2026-12-08 09:15"))
        XCTAssertTrue(mdAfterCheck.contains("- [ ] 第三项收尾任务 @2026-12-10 18:00"))
        XCTAssertTrue(htmlAfterCheck.contains("<li data-checked=\"true\" class=\"keep-cls\" data-due=\"2026-12-08 09:15\"><input type=\"checkbox\" checked> 第二项重点任务 @2026-12-08 09:15</li>"))
        XCTAssertTrue(htmlAfterCheck.contains("<li data-checked=\"false\" data-due=\"2026-12-10 18:00\">第三项收尾任务 @2026-12-10 18:00</li>"))

        // 3. Remove deadline on itemIndex == 2 without touching itemIndex 0 or 1
        let afterClearDue = try TodoAggregator.setTodoDue(
            vault: vault,
            noteId: created.id,
            itemIndex: 2,
            dueAt: ""
        )
        let mdAfterClear = afterClearDue.content["markdown"]?.stringValue ?? ""
        let htmlAfterClear = afterClearDue.content["html"]?.stringValue ?? ""
        XCTAssertTrue(mdAfterClear.contains("- [ ] 第三项收尾任务\n"))
        XCTAssertFalse(mdAfterClear.contains("2026-12-10"))
        XCTAssertFalse(htmlAfterClear.contains("2026-12-10"))
        XCTAssertTrue(htmlAfterClear.contains("<li data-checked=\"false\">第三项收尾任务</li>"))

        let reloadedItems = TodoAggregator.extractTodos(from: afterClearDue)
        XCTAssertEqual(reloadedItems.count, 3)
        XCTAssertEqual(reloadedItems[0].checked, true)
        XCTAssertEqual(reloadedItems[1].checked, true)
        XCTAssertEqual(reloadedItems[1].dueAt, "2026-12-08 09:15")
        XCTAssertEqual(reloadedItems[2].checked, false)
        XCTAssertEqual(reloadedItems[2].dueAt, "")
    }

    func testV390QuickAddTodoCreatesAndAppendsToDedicatedNote() throws {
        let tmpDir = try makeTempDir("v390-todo-quickadd")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vault = VaultManager(
            dataDir: tmpDir.appendingPathComponent("vault", isDirectory: true),
            appVersion: "3.9.0",
            argon2MemoryCost: 8192,
            argon2Iterations: 1,
            argon2Lanes: 1
        )
        _ = try vault.initVault(mode: "local")

        for seedSummary in try vault.listNotes(trashed: false) {
            try vault.deleteNote(noteId: seedSummary.id, permanent: true)
        }

        // First quickAddTodo creates `"待办清单"` note
        let firstSaved = try TodoAggregator.quickAddTodo(
            vault: vault,
            text: "购买移动硬盘",
            dueAt: "2026-12-09 10:30"
        )
        XCTAssertEqual(firstSaved.title, "待办清单")
        XCTAssertEqual(firstSaved.type, "text")
        XCTAssertEqual(firstSaved.content["markdown"]?.stringValue, "- [ ] 购买移动硬盘 @2026-12-09 10:30")
        XCTAssertTrue(firstSaved.content["html"]?.stringValue?.contains("data-due=\"2026-12-09 10:30\"") ?? false)

        // Second quickAddTodo appends to the same `"待办清单"` note
        let secondSaved = try TodoAggregator.quickAddTodo(
            vault: vault,
            text: "备份家庭相册 @2026-12-12"
        )
        XCTAssertEqual(secondSaved.id, firstSaved.id)
        XCTAssertEqual(
            secondSaved.content["markdown"]?.stringValue,
            "- [ ] 购买移动硬盘 @2026-12-09 10:30\n- [ ] 备份家庭相册 @2026-12-12"
        )

        let thirdSaved = try TodoAggregator.quickAddTodo(
            vault: vault,
            text: "整理书桌线材"
        )
        XCTAssertEqual(thirdSaved.id, firstSaved.id)

        let listed = try TodoAggregator.listTodos(in: vault)
        XCTAssertEqual(listed.count, 3)
        XCTAssertEqual(listed[0].text, "购买移动硬盘")
        XCTAssertEqual(listed[0].dueAt, "2026-12-09 10:30")
        XCTAssertFalse(listed[0].checked)
        XCTAssertEqual(listed[1].text, "备份家庭相册")
        XCTAssertEqual(listed[1].dueAt, "2026-12-12")
        XCTAssertFalse(listed[1].checked)
        XCTAssertEqual(listed[2].text, "整理书桌线材")
        XCTAssertEqual(listed[2].dueAt, "")
        XCTAssertFalse(listed[2].checked)
    }
}
