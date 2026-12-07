import RunNoteCore
import SwiftUI

public struct EditorMetaSheetView: View {
    @Binding public var note: Note
    public let notebooks: [Notebook]
    public let onChanged: (Note) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var newTagInput: String = ""
    @State private var relatedSummaries: [NoteSummary] = []

    public init(
        note: Binding<Note>,
        notebooks: [Notebook],
        onChanged: @escaping (Note) -> Void
    ) {
        self._note = note
        self.notebooks = notebooks
        self.onChanged = onChanged
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Notebook Picker
                    VStack(alignment: .leading, spacing: 10) {
                        Text("所属笔记本")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                notebookChip(id: nil, label: "未分类")
                                ForEach(notebooks) { nb in
                                    notebookChip(id: nb.id, label: nb.name)
                                }
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )

                    // Tags Editor
                    VStack(alignment: .leading, spacing: 10) {
                        Text("标签")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)

                        if !note.tags.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(note.tags, id: \.self) { tag in
                                        HStack(spacing: 4) {
                                            Text("#\(tag)")
                                                .font(.system(size: 13))
                                                .foregroundStyle(palette.textPrimary)
                                            Button {
                                                var updated = note
                                                updated.tags.removeAll { $0 == tag }
                                                note = updated
                                                onChanged(updated)
                                                reloadRelatedNotes()
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(palette.textMuted)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(palette.bgInset, in: Capsule())
                                    }
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            TextField("输入标签名", text: $newTagInput)
                                .textFieldStyle(.plain)
                                .submitLabel(.done)
                                .onSubmit { appendDraftTag() }
                                .modifier(RunInputBoxModifier())

                            Button("添加") {
                                appendDraftTag()
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(palette.accent, in: Capsule())
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )

                    // Local Read-Aloud (`朗读`)
                    if !viewModel.isNoteLockedEffective(note.id) {
                        Button {
                            let targetNote = note
                            appendDraftTag()
                            dismiss()
                            if OfflineTtsPlayer.shared.isActive && OfflineTtsPlayer.shared.activeNoteId == targetNote.id {
                                OfflineTtsPlayer.shared.stop()
                            } else if !OfflineTtsPlayer.shared.startReading(note: targetNote) {
                                viewModel.showToast("暂无可朗读内容")
                            }
                        } label: {
                            let readingThis = OfflineTtsPlayer.shared.isActive && OfflineTtsPlayer.shared.activeNoteId == note.id
                            HStack(spacing: 8) {
                                Image(systemName: readingThis ? "stop.circle.fill" : "speaker.wave.2")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                Text(readingThis ? "停止朗读" : "朗读")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                            .overlay(
                                RoundedRectangle(cornerRadius: RunNoteRadii.card)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    // Semantic Related Notes (`相关推荐`)
                    if !viewModel.isNoteLockedEffective(note.id) && !relatedSummaries.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("相关推荐")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)

                            VStack(spacing: 8) {
                                ForEach(relatedSummaries) { item in
                                    Button {
                                        let targetId = item.id
                                        appendDraftTag()
                                        dismiss()
                                        Task { await viewModel.openNote(id: targetId) }
                                    } label: {
                                        HStack(spacing: 8) {
                                            NoteTypeBadgeView(type: item.type)
                                            Text(item.title.isEmpty ? "无标题" : item.title)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(palette.textPrimary)
                                                .lineLimit(1)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(palette.textMuted)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 10)
                                        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: 10))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                        .overlay(
                            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                                .strokeBorder(palette.borderSubtle, lineWidth: 1)
                        )
                    }

                    // Per-Note Privacy Lock
                    let hasLock = note.noteLock?.enabled == true
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: hasLock ? "lock.open" : "lock")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.accent)
                            Text(hasLock ? "已加锁" : "加锁")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                        }

                        HStack(spacing: 10) {
                            if hasLock {
                                Button {
                                    let targetId = note.id
                                    appendDraftTag()
                                    dismiss()
                                    Task { await viewModel.relockNoteNow(noteId: targetId) }
                                } label: {
                                    Text("立即锁定")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(palette.onAccent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(palette.accent, in: Capsule())
                                }

                                Button {
                                    let targetId = note.id
                                    appendDraftTag()
                                    dismiss()
                                    Task {
                                        try? await Task.sleep(nanoseconds: 220_000_000)
                                        await viewModel.openNoteLockSetup(forNoteId: targetId)
                                    }
                                } label: {
                                    Text("修改口令")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(palette.textPrimary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(palette.bgInset, in: Capsule())
                                }
                            } else {
                                Button {
                                    let targetId = note.id
                                    appendDraftTag()
                                    dismiss()
                                    Task {
                                        try? await Task.sleep(nanoseconds: 220_000_000)
                                        await viewModel.openNoteLockSetup(forNoteId: targetId)
                                    }
                                } label: {
                                    Text("加锁")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(palette.onAccent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(palette.accent, in: Capsule())
                                }
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )
                }
                .padding(16)
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("笔记本与标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        appendDraftTag()
                        dismiss()
                    }
                }
            }
            .task(id: note.id) {
                reloadRelatedNotes()
            }
        }
    }

    private func reloadRelatedNotes() {
        let targetId = note.id
        guard !viewModel.isNoteLockedEffective(targetId) else {
            relatedSummaries = []
            return
        }
        let vault = viewModel.vault
        Task.detached(priority: .utility) {
            let items = vault.relatedNotes(for: targetId, limit: 4)
            await MainActor.run {
                if note.id == targetId && !viewModel.isNoteLockedEffective(targetId) {
                    relatedSummaries = items
                }
            }
        }
    }

    @ViewBuilder
    private func notebookChip(id: String?, label: String) -> some View {
        let selected = note.notebookId == id
        Button {
            var updated = note
            updated.notebookId = id
            note = updated
            onChanged(updated)
        } label: {
            Text(label)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? palette.accent : palette.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? palette.accentSoft : palette.bgInset, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        selected ? palette.accent.opacity(0.4) : palette.borderSubtle,
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
    }

    private func appendDraftTag() {
        var clean = newTagInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("#") {
            clean.removeFirst()
        }
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        newTagInput = ""
        guard !clean.isEmpty, !note.tags.contains(clean) else { return }
        var updated = note
        updated.tags.append(clean)
        note = updated
        onChanged(updated)
        reloadRelatedNotes()
    }
}
