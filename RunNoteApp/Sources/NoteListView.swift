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
    @State private var showTypePicker: Bool = false
    @State private var typeAnchorFrame: CGRect = .zero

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

                // Row 1: Compact controls (All, Type dropdown, Star, iPad Todo, Trash)
                HStack(spacing: 6) {
                    let isAllActive = !viewModel.favoriteOnly && !viewModel.trashedOnly && viewModel.selectedNotebookId == nil
                    filterChip(
                        selected: isAllActive,
                        label: "全部",
                        icon: nil,
                        tint: palette.accent
                    ) {
                        if showTypePicker {
                            withAnimation(.snappy(duration: 0.2)) { showTypePicker = false }
                        }
                        if isAllActive && viewModel.filterType != nil {
                            viewModel.filterType = nil
                        }
                        viewModel.trashedOnly = false
                        viewModel.favoriteOnly = false
                        viewModel.selectedNotebookId = nil
                        viewModel.refreshNotes()
                    }

                    typeFilterMenuChip

                    filterChip(
                        selected: viewModel.favoriteOnly && !viewModel.trashedOnly,
                        label: "星标",
                        icon: "star.fill",
                        tint: palette.amber
                    ) {
                        if showTypePicker {
                            withAnimation(.snappy(duration: 0.2)) { showTypePicker = false }
                        }
                        viewModel.trashedOnly = false
                        viewModel.favoriteOnly.toggle()
                        if viewModel.favoriteOnly && VaultManager.isSpaceId(viewModel.selectedNotebookId) {
                            viewModel.selectedNotebookId = nil
                        }
                        viewModel.refreshNotes()
                    }

                    Spacer(minLength: 0)

                    Button {
                        if showTypePicker {
                            withAnimation(.snappy(duration: 0.2)) { showTypePicker = false }
                        }
                        viewModel.trashedOnly.toggle()
                        if viewModel.trashedOnly {
                            viewModel.purgeExpiredTrashIfNeeded(force: true)
                        }
                        viewModel.refreshNotes()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(viewModel.trashedOnly ? palette.danger : palette.textMuted)
                            .frame(width: 32, height: 30)
                            .background(
                                viewModel.trashedOnly ? palette.danger.opacity(0.14) : palette.bgInset,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("废纸篓")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)

                // Row 2: Destinations (Shared Spaces FIRST, then local notebooks + add)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if !viewModel.spaceNotebooks.isEmpty {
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
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 11)
                                    .frame(height: 30)
                                    .background(selected ? palette.accent : palette.accentSoft, in: Capsule())
                                    .overlay(
                                        Capsule().strokeBorder(
                                            selected ? palette.accent : palette.accent.opacity(0.32),
                                            lineWidth: 1
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            if !viewModel.localNotebooks.isEmpty {
                                Rectangle()
                                    .fill(palette.borderSubtle)
                                    .frame(width: 1, height: 14)
                                    .padding(.horizontal, 2)
                            }
                        }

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

                        Button {
                            newNotebookName = ""
                            showNewNotebookAlert = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 30, height: 30)
                                .background(palette.bgInset, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("新建笔记本")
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
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if isSplitSidebar && viewModel.activeNote != nil {
                            Task { await viewModel.closeActiveNote() }
                        }
                    }
                } else {
                    GeometryReader { listGeo in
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
                                    if isSplitSidebar && viewModel.activeNote?.id == summary.id {
                                        Task { await viewModel.closeActiveNote() }
                                    } else {
                                        Task { await viewModel.openNote(id: summary.id) }
                                    }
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

                            Color.clear
                                .frame(
                                    maxWidth: .infinity,
                                    minHeight: isSplitSidebar
                                        ? max(92, listGeo.size.height - CGFloat(viewModel.notes.count) * 84)
                                        : 84
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if isSplitSidebar && viewModel.activeNote != nil {
                                        Task { await viewModel.closeActiveNote() }
                                    }
                                }
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                    }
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

            if showTypePicker {
                GeometryReader { rootGeo in
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.snappy(duration: 0.18)) {
                                    showTypePicker = false
                                }
                            }

                        let menuWidth: CGFloat = 172
                        let anchorMinX = typeAnchorFrame.width > 0 ? typeAnchorFrame.minX : 64
                        let anchorMaxY = typeAnchorFrame.height > 0 ? typeAnchorFrame.maxY : 88
                        let clampedX = max(12, min(anchorMinX, max(12, rootGeo.size.width - menuWidth - 12)))
                        typeFilterDropdownCard
                            .frame(width: menuWidth)
                            .padding(.leading, clampedX)
                            .padding(.top, anchorMaxY + 6)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                }
                .zIndex(50)
            }
        }
        .coordinateSpace(name: "noteListRoot")
        .onPreferenceChange(TypeFilterAnchorKey.self) { frame in
            typeAnchorFrame = frame
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 6) {
                    RunNoteBrandMark()
                        .frame(width: 18, height: 18)
                    Text("润记")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 8)
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 4) {
                    Button {
                        viewModel.presentQuickCapture(mode: .text)
                    } label: {
                        toolbarSymbol("bolt.horizontal.circle")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("速记")

                    Button {
                        Task { await viewModel.openSyncSheet(forNote: nil) }
                    } label: {
                        toolbarSymbol("arrow.triangle.2.circlepath", badge: viewModel.pendingSyncBadgeCount, maxBadge: 9)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("多端同步")

                    if viewModel.vaultStatus.authMode == "password" {
                        Button {
                            Task { await viewModel.lockVaultNow() }
                        } label: {
                            toolbarSymbol("lock")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("立即锁定")
                    }

                    Button {
                        viewModel.showSettingsSheet = true
                    } label: {
                        toolbarSymbol("gearshape")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("设置")
                }
                .foregroundStyle(palette.textPrimary)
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

    private func toolbarSymbol(_ name: String, badge: Int = 0, maxBadge: Int = 99) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .medium))
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
            .overlay(alignment: .topTrailing) {
                if badge > 0 {
                    Text(badge > maxBadge ? "\(maxBadge)+" : "\(badge)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.onAccent)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(palette.accent, in: Capsule())
                        .offset(x: 3, y: -2)
                        .allowsHitTesting(false)
                }
            }
    }

    private static let typeFilterOptions: [(key: String?, label: String, icon: String)] = [
        (nil, "全部", "square.grid.2x2"),
        ("text", "图文", "doc.text"),
        ("voice", "语音", "waveform"),
        ("sketch", "涂鸦", "scribble.variable"),
        ("mindmap", "导图", "point.3.connected.trianglepath.dotted"),
        ("topology", "拓扑", "network"),
    ]

    private var typeFilterMenuChip: some View {
        let activeOpt = Self.typeFilterOptions.first { $0.key == viewModel.filterType }
        let isFiltered = viewModel.filterType != nil
        let isHighlighted = isFiltered || showTypePicker
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                showTypePicker.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                if isFiltered, let icon = activeOpt?.icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
                Text(isFiltered ? (activeOpt?.label ?? "类型") : "类型")
                    .font(.system(size: 12, weight: isHighlighted ? .semibold : .medium))
                    .foregroundStyle(isHighlighted ? palette.accent : palette.textSecondary)
                    .lineLimit(1)
                Image(systemName: showTypePicker ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isHighlighted ? palette.accent : palette.textMuted)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(isFiltered ? palette.accentSoft : palette.bgSurface, in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    isHighlighted ? palette.accent.opacity(0.4) : palette.borderSubtle,
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.plain)
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: TypeFilterAnchorKey.self,
                    value: geo.frame(in: .named("noteListRoot"))
                )
            }
        )
    }

    private var typeFilterDropdownCard: some View {
        VStack(spacing: 2) {
            ForEach(Self.typeFilterOptions, id: \.label) { opt in
                let active = viewModel.filterType == opt.key
                Button {
                    viewModel.filterType = opt.key
                    withAnimation(.snappy(duration: 0.18)) {
                        showTypePicker = false
                    }
                    viewModel.refreshNotes()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: active ? "checkmark" : opt.icon)
                            .font(.system(size: 13, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? palette.accent : palette.textSecondary)
                            .frame(width: 18)
                        Text(opt.label)
                            .font(.system(size: 14, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? palette.accent : palette.textPrimary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(
                        active ? palette.accentSoft : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.border.opacity(0.85), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 16, x: 0, y: 8)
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
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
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

private struct TypeFilterAnchorKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}
