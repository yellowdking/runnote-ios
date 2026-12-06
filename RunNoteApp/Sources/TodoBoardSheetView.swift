import Foundation
import RunNoteCore
import SwiftUI
import UIKit
#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - Privacy-Aware Local Scheduled Notification Sync

public enum TodoNotificationScheduler {
    public static let requestPrefix = "runnote.todo."
    private static let maxScheduledNotifications = 60

    public static func sync(
        todos: [AggregatedTodoItem],
        isPasswordProtected: Bool,
        promptIfNeeded: Bool,
        now: Date = Date()
    ) async {
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()

        let authorized: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            authorized = true
        case .notDetermined:
            if promptIfNeeded {
                authorized = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            } else {
                authorized = false
            }
        case .denied:
            authorized = false
        @unknown default:
            authorized = false
        }

        let pending = await center.pendingNotificationRequests()
        let oldTodoIds = pending.map(\.identifier).filter { $0.hasPrefix(requestPrefix) }
        if !oldTodoIds.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: oldTodoIds)
        }

        guard authorized else { return }

        let cal = Calendar.current
        struct Candidate {
            let item: AggregatedTodoItem
            let comps: DateComponents
            let fireDate: Date
        }

        var candidates: [Candidate] = []
        for item in todos where !item.checked && !item.dueAt.isEmpty {
            guard let parsed = makeTriggerComponents(for: item.dueAt, calendar: cal),
                  parsed.fireDate > now else {
                continue
            }
            candidates.append(Candidate(item: item, comps: parsed.comps, fireDate: parsed.fireDate))
        }

        candidates.sort { $0.fireDate < $1.fireDate }

        for entry in candidates.prefix(maxScheduledNotifications) {
            let content = UNMutableNotificationContent()
            content.title = "待办"
            let cleanTask = entry.item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isPasswordProtected || cleanTask.isEmpty {
                content.body = "您有一项待办已到期"
            } else {
                content.body = cleanTask
                content.userInfo = ["noteId": entry.item.noteId]
            }
            content.sound = .default

            let trigger = UNCalendarNotificationTrigger(dateMatching: entry.comps, repeats: false)
            let rawKey = "\(entry.item.noteId)#\(entry.item.itemIndex)#\(entry.item.dueAt)"
            let reqId = "\(requestPrefix)\(VaultCrypto.sha256Hex(Data(rawKey.utf8)).prefix(24))"
            let req = UNNotificationRequest(identifier: reqId, content: content, trigger: trigger)
            try? await center.add(req)
        }
        #endif
    }

    private static func makeTriggerComponents(
        for rawDue: String,
        calendar: Calendar
    ) -> (comps: DateComponents, fireDate: Date)? {
        let norm = TodoAggregator.normalizeDueString(rawDue)
        guard !norm.isEmpty else { return nil }
        let parts = norm.split(separator: " ")
        let dateParts = parts[0].split(separator: "-")
        guard dateParts.count == 3,
              let year = Int(dateParts[0]),
              let month = Int(dateParts[1]),
              let day = Int(dateParts[2]) else {
            return nil
        }

        var hour = 9
        var minute = 0
        if parts.count == 2 {
            let timeParts = parts[1].split(separator: ":")
            guard timeParts.count == 2,
                  let h = Int(timeParts[0]),
                  let m = Int(timeParts[1]) else {
                return nil
            }
            hour = h
            minute = m
        }

        let comps = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
        guard let fireDate = calendar.date(from: comps) else { return nil }
        return (comps, fireDate)
    }
}

// MARK: - Global Todo Aggregation Board & Monthly Calendar View

public struct TodoBoardSheetView: View {
    private enum FilterMode: String, CaseIterable {
        case pending = "pending"
        case today = "today"
        case overdue = "overdue"
        case done = "done"
        case calendar = "calendar"

        var label: String {
            switch self {
            case .pending: return "待完成"
            case .today: return "今日"
            case .overdue: return "逾期"
            case .done: return "已完成"
            case .calendar: return "日历"
            }
        }
    }

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var mode: FilterMode = .pending
    @State private var allTodos: [AggregatedTodoItem] = []

    // Quick-add state
    @State private var quickAddText: String = ""
    @State private var quickAddHasDue: Bool = false
    @State private var quickAddIncludeTime: Bool = true
    @State private var quickAddDate: Date = TodoBoardSheetView.defaultReminderDate()
    @FocusState private var isQuickAddFocused: Bool

    // Reminder picker sheet state
    @State private var editingDueItem: AggregatedTodoItem?

    // Monthly calendar state
    @State private var displayedMonthStart: Date = TodoBoardSheetView.startOfMonth(for: Date())
    @State private var selectedCalendarDate: Date = Calendar.current.startOfDay(for: Date())

    private let weekdayHeaders = ["日", "一", "二", "三", "四", "五", "六"]

    public init() {}

    private var canSubmitQuickAdd: Bool {
        !quickAddText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var filteredListTodos: [AggregatedTodoItem] {
        let now = Date()
        let cal = Calendar.current
        switch mode {
        case .pending:
            return sortByUrgency(allTodos.filter { !$0.checked })
        case .today:
            return sortByUrgency(allTodos.filter { !$0.checked && $0.isDueToday(at: now, calendar: cal) })
        case .overdue:
            return sortByUrgency(allTodos.filter { !$0.checked && $0.isOverdue(at: now, calendar: cal) })
        case .done:
            return allTodos.filter { $0.checked }
        case .calendar:
            return []
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                quickAddCard
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                modeSegmentedBar
                    .padding(.horizontal, 16)

                if mode == .calendar {
                    calendarContentView
                } else {
                    todoListContentView(items: filteredListTodos)
                }
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("待办")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                reloadTodos()
            }
            .onChange(of: viewModel.notes) { _ in
                reloadTodos()
            }
            .sheet(item: $editingDueItem) { targetItem in
                TodoDuePickerSheet(
                    item: targetItem,
                    onSave: { nextDue in
                        Task {
                            _ = await viewModel.updateAggregatedTodoDue(
                                targetItem,
                                dueAt: nextDue,
                                requestNotificationAuth: !nextDue.isEmpty
                            )
                            reloadTodos()
                        }
                    },
                    onClear: {
                        Task {
                            _ = await viewModel.updateAggregatedTodoDue(
                                targetItem,
                                dueAt: "",
                                requestNotificationAuth: false
                            )
                            reloadTodos()
                        }
                    }
                )
                .environment(\.runPalette, palette)
                .presentationDetents([.height(310), .medium])
                .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: - Quick Add Card

    private var quickAddCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("新增待办…", text: $quickAddText)
                    .focused($isQuickAddFocused)
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textPrimary)
                    .textFieldStyle(.plain)
                    .submitLabel(.done)
                    .onSubmit {
                        submitQuickAdd()
                    }

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if !quickAddHasDue {
                            quickAddDate = Self.defaultReminderDate()
                        }
                        quickAddHasDue.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: quickAddHasDue ? "bell.fill" : "bell")
                            .font(.system(size: 12, weight: .medium))
                        Text(quickAddHasDue ? Self.compactDateBadge(TodoAggregator.formatDueString(from: quickAddDate, includeTime: quickAddIncludeTime)) : "设提醒")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(quickAddHasDue ? palette.accent : palette.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(quickAddHasDue ? palette.accentSoft : palette.bgInset, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    submitQuickAdd()
                } label: {
                    Text("添加")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(canSubmitQuickAdd ? palette.onAccent : palette.textMuted)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(canSubmitQuickAdd ? palette.accent : palette.bgInset, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canSubmitQuickAdd)
            }

            if quickAddHasDue {
                Divider().overlay(palette.borderSubtle)
                HStack(spacing: 8) {
                    DatePicker(
                        "",
                        selection: $quickAddDate,
                        displayedComponents: quickAddIncludeTime ? [.date, .hourAndMinute] : [.date]
                    )
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .environment(\.locale, Locale(identifier: "zh_CN"))

                    Spacer(minLength: 4)

                    Button {
                        quickAddIncludeTime.toggle()
                    } label: {
                        Text(quickAddIncludeTime ? "含时间" : "全天")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(quickAddIncludeTime ? palette.accent : palette.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(quickAddIncludeTime ? palette.accentSoft : palette.bgInset, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            quickAddHasDue = false
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(palette.textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    // MARK: - 5-Mode Segmented Bar

    private var modeSegmentedBar: some View {
        HStack(spacing: 3) {
            ForEach(FilterMode.allCases, id: \.rawValue) { item in
                let active = (mode == item)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        mode = item
                    }
                } label: {
                    Text(item.label)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 4)
                        .background(
                            Group {
                                if active {
                                    Capsule()
                                        .fill(palette.bgSurface)
                                        .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
                                } else {
                                    Capsule().fill(Color.clear)
                                }
                            }
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(palette.bgInset, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
    }

    // MARK: - List Content

    @ViewBuilder
    private func todoListContentView(items: [AggregatedTodoItem]) -> some View {
        if items.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "checklist")
                    .font(.system(size: 28))
                    .foregroundStyle(palette.textMuted.opacity(0.6))
                Text("暂无待办")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.textMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(items) { item in
                        todoRowCard(item)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
    }

    // MARK: - Monthly Calendar Content

    private var calendarContentView: some View {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let monthCells = buildMonthGridCells(for: displayedMonthStart, calendar: cal)
        let dayMap = groupTodosByDayKey(allTodos, calendar: cal)
        let selectedKey = Self.dayKey(for: selectedCalendarDate, calendar: cal)
        let selectedItems = sortCalendarDayTodos(dayMap[selectedKey] ?? [])

        return ScrollView {
            VStack(spacing: 12) {
                VStack(spacing: 10) {
                    HStack {
                        Button {
                            shiftDisplayedMonth(by: -1)
                        } label: {
                            Text("上月")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(palette.bgInset, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Text(Self.formatMonthTitle(displayedMonthStart, calendar: cal))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)

                        Spacer()

                        Button {
                            shiftDisplayedMonth(by: 1)
                        } label: {
                            Text("下月")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(palette.bgInset, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                        ForEach(weekdayHeaders, id: \.self) { wd in
                            Text(wd)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.textMuted)
                                .frame(maxWidth: .infinity)
                        }

                        ForEach(Array(monthCells.enumerated()), id: \.offset) { _, maybeDate in
                            if let cellDate = maybeDate {
                                let key = Self.dayKey(for: cellDate, calendar: cal)
                                let dayNum = cal.component(.day, from: cellDate)
                                let isSelected = cal.isDate(cellDate, inSameDayAs: selectedCalendarDate)
                                let isToday = cal.isDate(cellDate, inSameDayAs: now)
                                let cellTodos = dayMap[key] ?? []

                                Button {
                                    selectedCalendarDate = cellDate
                                } label: {
                                    VStack(spacing: 3) {
                                        Text("\(dayNum)")
                                            .font(.system(size: 14, weight: (isSelected || isToday) ? .semibold : .regular))
                                            .foregroundStyle(
                                                isSelected
                                                    ? palette.onAccent
                                                    : (isToday ? palette.accent : palette.textPrimary)
                                            )

                                        Circle()
                                            .fill(dotColor(for: cellTodos, isSelected: isSelected, now: now, calendar: cal))
                                            .frame(width: 5, height: 5)
                                            .opacity(cellTodos.isEmpty ? 0 : 1)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 38)
                                    .background(
                                        RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? palette.accent
                                                    : (isToday ? palette.accentSoft : Color.clear)
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                            } else {
                                Color.clear.frame(height: 38)
                            }
                        }
                    }
                }
                .padding(14)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                        .strokeBorder(palette.borderSubtle, lineWidth: 1)
                )

                if selectedItems.isEmpty {
                    Text("暂无待办")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textMuted)
                        .padding(.vertical, 24)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(selectedItems) { item in
                            todoRowCard(item)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Single Todo Row Card

    private func todoRowCard(_ item: AggregatedTodoItem) -> some View {
        let now = Date()
        let cal = Calendar.current
        let overdue = item.isOverdue(at: now, calendar: cal)
        let dueToday = item.isDueToday(at: now, calendar: cal)

        let dueTint: Color = {
            if item.checked { return palette.textMuted }
            if overdue { return palette.danger }
            if dueToday { return palette.amber }
            return palette.accent
        }()

        return HStack(alignment: .top, spacing: 10) {
            Button {
                Task { @MainActor in
                    if await viewModel.toggleAggregatedTodo(item) {
                        reloadTodos()
                    }
                }
            } label: {
                Image(systemName: item.checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(item.checked ? palette.accent : palette.textMuted)
                    .padding(.top, 1)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 7) {
                Text(item.text.isEmpty ? "待办" : item.text)
                    .font(.system(size: 15, weight: .regular))
                    .strikethrough(item.checked)
                    .foregroundStyle(item.checked ? palette.textMuted : palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    Button {
                        editingDueItem = item
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: item.dueAt.isEmpty ? "bell" : "bell.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text(item.dueAt.isEmpty ? "设提醒" : Self.compactDateBadge(item.dueAt))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(item.dueAt.isEmpty ? palette.textSecondary : dueTint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            item.dueAt.isEmpty ? palette.bgInset : dueTint.opacity(0.13),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        let targetNoteId = item.noteId
                        dismiss()
                        Task {
                            await viewModel.openNoteFromTodo(id: targetNoteId)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 10, weight: .medium))
                            Text(item.noteTitle)
                                .font(.system(size: 11))
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(palette.bgInset, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    // MARK: - Actions & Formatting Helpers

    private func reloadTodos() {
        allTodos = (try? TodoAggregator.listTodos(in: viewModel.vault)) ?? []
    }

    private func submitQuickAdd() {
        let trimmed = quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let dueStr = quickAddHasDue
            ? TodoAggregator.formatDueString(from: quickAddDate, includeTime: quickAddIncludeTime)
            : ""
        let shouldRequestNotif = !dueStr.isEmpty

        quickAddText = ""
        quickAddHasDue = false
        isQuickAddFocused = false

        Task { @MainActor in
            let ok = await viewModel.quickAddAggregatedTodo(
                text: trimmed,
                dueAt: dueStr,
                requestNotificationAuth: shouldRequestNotif
            )
            if ok {
                reloadTodos()
            }
        }
    }

    private func sortByUrgency(_ list: [AggregatedTodoItem]) -> [AggregatedTodoItem] {
        list.enumerated().sorted { lhs, rhs in
            switch (lhs.element.dueDate, rhs.element.dueDate) {
            case let (d1?, d2?):
                if d1 != d2 { return d1 < d2 }
                return lhs.offset < rhs.offset
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    private func sortCalendarDayTodos(_ list: [AggregatedTodoItem]) -> [AggregatedTodoItem] {
        list.enumerated().sorted { lhs, rhs in
            if lhs.element.checked != rhs.element.checked {
                return !lhs.element.checked && rhs.element.checked
            }
            if let d1 = lhs.element.dueDate, let d2 = rhs.element.dueDate, d1 != d2 {
                return d1 < d2
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func shiftDisplayedMonth(by deltaMonths: Int) {
        let cal = Calendar(identifier: .gregorian)
        guard let nextMonth = cal.date(byAdding: .month, value: deltaMonths, to: displayedMonthStart) else {
            return
        }
        let normalizedMonth = Self.startOfMonth(for: nextMonth, calendar: cal)
        displayedMonthStart = normalizedMonth
        let today = Date()
        if cal.isDate(normalizedMonth, equalTo: today, toGranularity: .month) {
            selectedCalendarDate = cal.startOfDay(for: today)
        } else {
            selectedCalendarDate = normalizedMonth
        }
    }

    private func buildMonthGridCells(for monthStart: Date, calendar: Calendar) -> [Date?] {
        guard let dayRange = calendar.range(of: .day, in: .month, for: monthStart) else {
            return []
        }
        let firstWeekday = calendar.component(.weekday, from: monthStart) // 1 = Sun ... 7 = Sat
        let leadingEmpty = max(0, firstWeekday - 1)
        var cells: [Date?] = Array(repeating: nil, count: leadingEmpty)
        let baseComps = calendar.dateComponents([.year, .month], from: monthStart)

        for day in dayRange {
            var c = baseComps
            c.day = day
            cells.append(calendar.date(from: c))
        }
        return cells
    }

    private func groupTodosByDayKey(
        _ items: [AggregatedTodoItem],
        calendar: Calendar
    ) -> [String: [AggregatedTodoItem]] {
        var map: [String: [AggregatedTodoItem]] = [:]
        for item in items {
            guard let d = item.dueDate else { continue }
            let key = Self.dayKey(for: d, calendar: calendar)
            map[key, default: []].append(item)
        }
        return map
    }

    private func dotColor(
        for items: [AggregatedTodoItem],
        isSelected: Bool,
        now: Date,
        calendar: Calendar
    ) -> Color {
        if isSelected { return palette.onAccent }
        if items.contains(where: { !$0.checked && $0.isOverdue(at: now, calendar: calendar) }) {
            return palette.danger
        }
        if items.contains(where: { !$0.checked }) {
            return palette.accent
        }
        return palette.textMuted
    }

    private static func startOfMonth(for date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: 1)) ?? date
    }

    private static func formatMonthTitle(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d年%02d月", Int32(comps.year ?? 2026), Int32(comps.month ?? 1))
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", Int32(comps.year ?? 2026), Int32(comps.month ?? 1), Int32(comps.day ?? 1))
    }

    private static func compactDateBadge(_ dueAt: String) -> String {
        if dueAt.count >= 10 {
            return String(dueAt.dropFirst(5))
        }
        return dueAt
    }

    private static func defaultReminderDate(now: Date = Date()) -> Date {
        let cal = Calendar.current
        let nextHour = cal.date(byAdding: .hour, value: 1, to: now) ?? now
        var comps = cal.dateComponents([.year, .month, .day, .hour], from: nextHour)
        comps.minute = 0
        comps.second = 0
        return cal.date(from: comps) ?? nextHour
    }
}

// MARK: - Compact Reminder DatePicker Sheet (`设提醒`)

private struct TodoDuePickerSheet: View {
    let item: AggregatedTodoItem
    let onSave: (String) -> Void
    let onClear: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var selectedDate: Date
    @State private var includeTime: Bool

    init(
        item: AggregatedTodoItem,
        onSave: @escaping (String) -> Void,
        onClear: @escaping () -> Void
    ) {
        self.item = item
        self.onSave = onSave
        self.onClear = onClear

        let cal = Calendar.current
        if let parsed = TodoAggregator.parseDueDate(item.dueAt, calendar: cal) {
            if item.hasExplicitTime {
                self._selectedDate = State(initialValue: parsed)
                self._includeTime = State(initialValue: true)
            } else {
                var comps = cal.dateComponents([.year, .month, .day], from: parsed)
                comps.hour = 9
                comps.minute = 0
                self._selectedDate = State(initialValue: cal.date(from: comps) ?? parsed)
                self._includeTime = State(initialValue: false)
            }
        } else {
            let nextHour = cal.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
            var comps = cal.dateComponents([.year, .month, .day, .hour], from: nextHour)
            comps.minute = 0
            self._selectedDate = State(initialValue: cal.date(from: comps) ?? nextHour)
            self._includeTime = State(initialValue: true)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack {
                    Text("指定时间")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Toggle("", isOn: $includeTime)
                        .labelsHidden()
                        .tint(palette.accent)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: RunNoteRadii.sm, style: .continuous)
                        .strokeBorder(palette.borderSubtle, lineWidth: 1)
                )

                HStack {
                    Spacer()
                    DatePicker(
                        "",
                        selection: $selectedDate,
                        displayedComponents: includeTime ? [.date, .hourAndMinute] : [.date]
                    )
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    Spacer()
                }
                .padding(.vertical, 12)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: RunNoteRadii.sm, style: .continuous)
                        .strokeBorder(palette.borderSubtle, lineWidth: 1)
                )

                if !item.dueAt.isEmpty {
                    Button(role: .destructive) {
                        onClear()
                        dismiss()
                    } label: {
                        Text("清除提醒")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.danger)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(palette.danger.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("设提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let formatted = TodoAggregator.formatDueString(from: selectedDate, includeTime: includeTime)
                        onSave(formatted)
                        dismiss()
                    } label: {
                        Text("保存")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
            }
        }
    }
}
