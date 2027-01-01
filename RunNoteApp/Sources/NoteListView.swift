import RunNoteCore
import SwiftUI

public struct NoteListView: View {
    public let isSplitSidebar: Bool
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette

    @State private var showNewNotebookAlert: Bool = false
    @State private var newNotebookName: String = ""
    @State private var renamingNotebook: Notebook?
    @State private var renameNotebookText: String = ""
    @State private var showEmptyTrashConfirm: Bool = false

    public init(isSplitSidebar: Bool = false) {
        self.isSplitSidebar = isSplitSidebar
    }

    public var body: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                // Search trigger bar
                Button {
                    viewModel.showSearchSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                        Text("搜索笔记、标签或识图文字")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(palette.bgSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 8)

                // Type filter pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        typeFilterPill(key: nil, label: "全部")
                        typeFilterPill(key: "text", label: "图文")
                        typeFilterPill(key: "voice", label: "语音")
                        typeFilterPill(key: "sketch", label: "涂鸦")
                        typeFilterPill(key: "mindmap", label: "导图")
                        typeFilterPill(key: "topology", label: "拓扑")
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 8)

                // Notebook / Star / Trash chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterChip(
                            selected: !viewModel.favoriteOnly && !viewModel.trashedOnly && viewModel.selectedNotebookId == nil,
                            label: "全部笔记本",
                            icon: nil,
                            tint: palette.textPrimary
                        ) {
                            viewModel.trashedOnly = false
                            viewModel.favoriteOnly = false
                            viewModel.selectedNotebookId = nil
                            viewModel.refreshNotes()
                        }

                        filterChip(
                            selected: viewModel.favoriteOnly && !viewModel.trashedOnly,
                            label: "星标",
                            icon: "star.fill",
                            tint: palette.amber
                        ) {
                            viewModel.trashedOnly = false
                            viewModel.favoriteOnly.toggle()
                            viewModel.refreshNotes()
                        }

                        Button {
                            Task { await viewModel.openTodoBoard() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checklist")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                Text("待办")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.textSecondary)
                                if viewModel.pendingTodoCount > 0 {
                                    Text(viewModel.pendingTodoCount > 99 ? "99+" : "\(viewModel.pendingTodoCount)")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(palette.onAccent)
                                        .padding(.horizontal, 5)
                                        .frame(minWidth: 15, minHeight: 15)
                                        .background(palette.accent, in: Capsule())
                                }
                            }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(palette.bgInset, in: Capsule())
                    }
                    .buttonStyle(.plain)

                        ForEach(viewModel.localNotebooks) { nb in
                            let selected = !viewModel.trashedOnly && viewModel.selectedNotebookId == nb.id
                            filterChip(
                                selected: selected,
                                label: nb.name,
                                icon: nil,
                                tint: palette.accent
                            ) {
                                viewModel.trashedOnly = false
                                viewModel.selectedNotebookId = selected ? nil : nb.id
                                viewModel.refreshNotes()
                            }
                            .contextMenu {
                                Button {
                                    renamingNotebook = nb
                                    renameNotebookText = nb.name
                                } label: {
                                    Label("重命名", systemImage: "pencil")
                                }
                                if viewModel.localNotebooks.count > 1 {
                                    Button(role: .destructive) {
                                        viewModel.deleteNotebook(id: nb.id)
                                    } label: {
                                        Label("删除笔记本", systemImage: "trash")
                                    }
                                }
                            }
                        }

                        if !viewModel.spaceNotebooks.isEmpty {
                            Rectangle()
                                .fill(palette.borderSubtle)
                                .frame(width: 1, height: 16)

                            ForEach(viewModel.spaceNotebooks) { sp in
                                let selected = !viewModel.trashedOnly && viewModel.selectedNotebookId == sp.id
                                Button {
                                    viewModel.trashedOnly = false
                                    viewModel.favoriteOnly = false
                                    viewModel.selectedNotebookId = selected ? nil : sp.id
                                    viewModel.refreshNotes()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "person.2.fill")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(selected ? palette.onAccent : palette.accent)
                                        Text(sp.name)
                                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                            .foregroundStyle(selected ? palette.onAccent : palette.accent)
                                    }
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(selected ? palette.accent : palette.accentSoft, in: Capsule())
                                    .overlay(
                                        Capsule().strokeBorder(
                                            selected ? palette.accent : palette.accent.opacity(0.28),
                                            lineWidth: 1
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Button {
                            newNotebookName = ""
                            showNewNotebookAlert = true
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("笔记本")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.bgInset, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        filterChip(
                            selected: viewModel.trashedOnly,
                            label: "废纸篓",
                            icon: "trash",
                            tint: palette.danger
                        ) {
                            viewModel.trashedOnly.toggle()
                            if viewModel.trashedOnly {
                                viewModel.purgeExpiredTrashIfNeeded(force: true)
                            }
                            viewModel.refreshNotes()
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 8)

                if viewModel.trashedOnly {
                    HStack {
                        Text("30 天后自动清除")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textMuted)
                        Spacer()
                        if !viewModel.notes.isEmpty {
                            Button("清空废纸篓") {
                                showEmptyTrashConfirm = true
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.danger)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
                }

                if let activeSpace = viewModel.activeSpaceNotebook {
                    HStack(spacing: 8) {
                        Image(systemName: "person.2.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.accent)
                        Text(activeSpace.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Button {
                            viewModel.batchAddSpaceTarget = activeSpace
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("共享笔记")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(palette.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
                }

                // Notes List
                if viewModel.notes.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        if let activeSpace = viewModel.activeSpaceNotebook {
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(palette.accent.opacity(0.7))
                            Text("暂无笔记")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.textMuted)
                            HStack(spacing: 10) {
                                Button {
                                    Task { await viewModel.createNewNote(type: "text") }
                                } label: {
                                    Text("新建")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(palette.onAccent)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .background(palette.accent, in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    viewModel.batchAddSpaceTarget = activeSpace
                                } label: {
                                    Text("共享笔记")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .background(palette.accentSoft, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            Image(systemName: viewModel.trashedOnly ? "trash" : "note.text")
                                .font(.system(size: 30))
                                .foregroundStyle(palette.textMuted.opacity(0.6))
                            Text(viewModel.trashedOnly ? "废纸篓为空" : "点击右下角 + 新建笔记")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.textMuted)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(viewModel.notes) { summary in
                            let inSpace = !summary.trashed && VaultManager.isSpaceId(summary.notebookId)
                            let readOnly = viewModel.isReadOnlySpaceNote(summary)
                            NoteSummaryRow(
                                summary: summary,
                                isSelected: isSplitSidebar && viewModel.selectedNoteId == summary.id,
                                inSpace: inSpace,
                                spaceBadge: viewModel.spaceOwnerBadge(for: summary)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
                            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
                            .onTapGesture {
                                Task { await viewModel.openNote(id: summary.id) }
                            }
                            .contextMenu {
                                noteContextMenu(for: summary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 5)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                if inSpace {
                                    Button {
                                        Task { await viewModel.copySpaceNoteToLocal(noteId: summary.id) }
                                    } label: {
                                        Label("复制到笔记本", systemImage: "doc.on.doc")
                                    }
                                    .tint(palette.accent)
                                } else if !summary.trashed {
                                    Button {
                                        Task { await viewModel.openSyncSheet(forNote: summary) }
                                    } label: {
                                        Label("分享", systemImage: "arrow.triangle.2.circlepath")
                                    }
                                    .tint(palette.accent)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if inSpace {
                                    if !readOnly {
                                        Button(role: .destructive) {
                                            Task { await viewModel.unshareSpaceNote(noteId: summary.id) }
                                        } label: {
                                            Label("取消共享", systemImage: "person.2.slash")
                                        }
                                    }
                                } else if summary.trashed {
                                    Button(role: .destructive) {
                                        viewModel.deleteNote(summary, permanent: true)
                                    } label: {
                                        Label("彻底删除", systemImage: "trash.slash")
                                    }
                                    Button {
                                        viewModel.restoreNoteFromTrash(summary)
                                    } label: {
                                        Label("恢复", systemImage: "arrow.uturn.backward")
                                    }
                                    .tint(palette.accent)
                                } else {
                                    Button(role: .destructive) {
                                        viewModel.deleteNote(summary, permanent: false)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    Button {
                                        viewModel.togglePin(summary)
                                    } label: {
                                        Label(summary.pinned ? "取消置顶" : "置顶", systemImage: "pin")
                                    }
                                    .tint(palette.amber)
                                }
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(isSplitSidebar ? palette.bgSidebar : palette.bgApp)

            // Floating New Note Menu
            if !viewModel.trashedOnly {
                Menu {
                    Button {
                        Task { await viewModel.createNewNote(type: "text") }
                    } label: {
                        Label("图文", systemImage: "doc.text")
                    }
                    Button {
                        Task { await viewModel.createNewNote(type: "voice") }
                    } label: {
                        Label("语音", systemImage: "waveform")
                    }
                    Button {
                        Task { await viewModel.createNewNote(type: "sketch") }
                    } label: {
                        Label("涂鸦", systemImage: "scribble.variable")
                    }
                    Button {
                        Task { await viewModel.createNewNote(type: "mindmap") }
                    } label: {
                        Label("导图", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    Button {
                        Task { await viewModel.createNewNote(type: "topology") }
                    } label: {
                        Label("拓扑", systemImage: "network")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(width: 54, height: 54)
                        .background(
                            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                                .fill(palette.accent)
                                .shadow(color: palette.accent.opacity(0.32), radius: 8, y: 4)
                        )
                }
                .padding(.trailing, 20)
                .padding(.bottom, 20)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 7) {
                    RunNoteBrandMark()
                        .frame(width: 20, height: 20)
                    Text("润记")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !isSplitSidebar {
                    Button {
                        Task { await viewModel.openTodoBoard() }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "checklist")
                                .font(.system(size: 15, weight: .medium))
                            if viewModel.pendingTodoCount > 0 {
                                Text(viewModel.pendingTodoCount > 99 ? "99+" : "\(viewModel.pendingTodoCount)")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(palette.onAccent)
                                    .padding(.horizontal, 4)
                                    .frame(minWidth: 15, minHeight: 15)
                                    .background(palette.accent, in: Capsule())
                                    .offset(x: 7, y: -6)
                            }
                        }
                    }
                    .accessibilityLabel("待办")
                }

                Button {
                    viewModel.presentQuickCapture(mode: .text)
                } label: {
                    Image(systemName: "bolt.horizontal.circle")
                        .font(.system(size: 16, weight: .medium))
                }
                .accessibilityLabel("速记")

                Button {
                    Task { await viewModel.openSyncSheet(forNote: nil) }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 16, weight: .medium))
                        if viewModel.pendingSyncBadgeCount > 0 {
                            Text(viewModel.pendingSyncBadgeCount > 9 ? "9+" : "\(viewModel.pendingSyncBadgeCount)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.onAccent)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 15, minHeight: 15)
                                .background(palette.accent, in: Capsule())
                                .offset(x: 7, y: -6)
                        }
                    }
                }

                if viewModel.vaultStatus.authMode == "password" {
                    Button {
                        Task { await viewModel.lockVaultNow() }
                    } label: {
                        Image(systemName: "lock")
                            .font(.system(size: 15))
                    }
                }

                Button {
                    viewModel.showSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 16))
                }
            }
        }
        .alert("新建笔记本", isPresented: $showNewNotebookAlert) {
            TextField("名称", text: $newNotebookName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                viewModel.addNotebook(name: newNotebookName)
            }
        }
        .alert("重命名笔记本", isPresented: Binding(
            get: { renamingNotebook != nil },
            set: { if !$0 { renamingNotebook = nil } }
        )) {
            TextField("名称", text: $renameNotebookText)
            Button("取消", role: .cancel) { renamingNotebook = nil }
            Button("保存") {
                if let nb = renamingNotebook {
                    viewModel.renameNotebook(id: nb.id, name: renameNotebookText, color: nb.color)
                }
                renamingNotebook = nil
            }
        }
        .confirmationDialog("清空废纸篓？", isPresented: $showEmptyTrashConfirm, titleVisibility: .visible) {
            Button("彻底删除全部", role: .destructive) {
                viewModel.emptyTrash()
            }
            Button("取消", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func typeFilterPill(key: String?, label: String) -> some View {
        let active = viewModel.filterType == key
        Button {
            viewModel.filterType = key
            viewModel.refreshNotes()
        } label: {
            Text(label)
                .font(.system(size: 13, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? palette.accent : palette.textSecondary)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(active ? palette.accentSoft : palette.bgSurface, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        active ? palette.accent.opacity(0.35) : palette.borderSubtle,
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func filterChip(
        selected: Bool,
        label: String,
        icon: String?,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundStyle(selected ? tint : palette.textMuted)
                }
                Text(label)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? tint : palette.textSecondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(selected ? tint.opacity(0.13) : palette.bgInset, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func noteContextMenu(for summary: NoteSummary) -> some View {
        let inSpace = !summary.trashed && VaultManager.isSpaceId(summary.notebookId)
        let readOnly = viewModel.isReadOnlySpaceNote(summary)
        if inSpace {
            Button {
                Task { await viewModel.copySpaceNoteToLocal(noteId: summary.id) }
            } label: {
                Label("复制到笔记本", systemImage: "doc.on.doc")
            }
            if !summary.noteLocked {
                Button {
                    Task { await viewModel.openWebShareSheet(forNote: summary) }
                } label: {
                    Label("网页链接", systemImage: "link")
                }
            }
            if !readOnly {
                Divider()
                Button(role: .destructive) {
                    Task { await viewModel.unshareSpaceNote(noteId: summary.id) }
                } label: {
                    Label("取消共享", systemImage: "person.2.slash")
                }
            }
        } else if !summary.trashed {
            let lockedEffective = viewModel.isNoteLockedEffective(summary.id)
            if !summary.noteLocked {
                Button {
                    if viewModel.spaceNotebooks.isEmpty {
                        Task { await viewModel.openSpacesTab(autoCreate: true) }
                    } else {
                        viewModel.spacePickerNote = summary
                    }
                } label: {
                    Label("共享到空间", systemImage: "person.2.fill")
                }
                Button {
                    Task { await viewModel.openWebShareSheet(forNote: summary) }
                } label: {
                    Label("网页链接", systemImage: "link")
                }
            }
            if lockedEffective {
                Button {
                    Task { await viewModel.openNote(id: summary.id) }
                } label: {
                    Label("解锁", systemImage: "lock.open")
                }
            } else if summary.noteLocked {
                Button {
                    Task { await viewModel.relockNoteNow(noteId: summary.id) }
                } label: {
                    Label("立即锁定", systemImage: "lock.fill")
                }
                Button {
                    Task { await viewModel.openNoteLockSetup(forNoteId: summary.id) }
                } label: {
                    Label("修改口令", systemImage: "lock")
                }
            } else {
                Button {
                    Task { await viewModel.openNoteLockSetup(forNoteId: summary.id) }
                } label: {
                    Label("加锁", systemImage: "lock")
                }
            }
            Button {
                Task { await viewModel.openSyncSheet(forNote: summary) }
            } label: {
                Label("分享与同步", systemImage: "arrow.triangle.2.circlepath")
            }
            if !lockedEffective {
                Button {
                    Task { await viewModel.presentPdfShare(forSummary: summary) }
                } label: {
                    Label("导出 PDF", systemImage: "doc.richtext")
                }
                Button {
                    Task { await viewModel.presentLongImageShare(forSummary: summary) }
                } label: {
                    Label("导出长图", systemImage: "photo")
                }
            }
            Button {
                viewModel.togglePin(summary)
            } label: {
                Label(summary.pinned ? "取消置顶" : "置顶", systemImage: "pin")
            }
            Button {
                viewModel.toggleFavorite(summary)
            } label: {
                Label(summary.favorite ? "取消星标" : "加星标", systemImage: summary.favorite ? "star.slash" : "star")
            }
            if !lockedEffective {
                Button {
                    viewModel.duplicateNote(summary)
                } label: {
                    Label("创建副本", systemImage: "doc.on.doc")
                }
            }
            Button {
                viewModel.moveNoteOrder(summary, direction: -1)
            } label: {
                Label("上移", systemImage: "arrow.up")
            }
            Button {
                viewModel.moveNoteOrder(summary, direction: 1)
            } label: {
                Label("下移", systemImage: "arrow.down")
            }
            Divider()
            Button(role: .destructive) {
                viewModel.deleteNote(summary, permanent: false)
            } label: {
                Label("移入废纸篓", systemImage: "trash")
            }
        } else {
            Button {
                viewModel.restoreNoteFromTrash(summary)
            } label: {
                Label("恢复笔记", systemImage: "arrow.uturn.backward")
            }
            Button(role: .destructive) {
                viewModel.deleteNote(summary, permanent: true)
            } label: {
                Label("彻底删除", systemImage: "trash.slash")
            }
        }
    }
}

private struct NoteSummaryRow: View {
    let summary: NoteSummary
    let isSelected: Bool
    var inSpace: Bool = false
    var spaceBadge: String? = nil
    @Environment(\.runPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                NoteTypeBadgeView(type: summary.type)
                if inSpace, let badge = spaceBadge, !badge.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "person.2.fill")
                            .font(.system(size: 10))
                        Text(badge)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(palette.accentSoft, in: Capsule())
                }
                if !inSpace && summary.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.accent)
                }
                if !inSpace && summary.favorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.amber)
                }
                Spacer()
                Text(formatRelativeIso(summary.updatedAt))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textMuted)
            }

            HStack(spacing: 6) {
                if summary.noteLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
                Text(summary.title.isEmpty ? "无标题" : summary.title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
            }

            if !summary.excerpt.isEmpty {
                Text(summary.excerpt)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }

            if !summary.tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(summary.tags.prefix(4)), id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(palette.bgInset, in: Capsule())
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .fill(isSelected ? palette.accentSoft : palette.bgSurface)
        )
        .overlay(alignment: .leading) {
            if inSpace {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(palette.accent)
                    .frame(width: 3)
                    .padding(.vertical, 10)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(
                    isSelected ? palette.accent.opacity(0.45) : (inSpace ? palette.accent.opacity(0.28) : palette.borderSubtle),
                    lineWidth: 1
                )
        )
    }
}
