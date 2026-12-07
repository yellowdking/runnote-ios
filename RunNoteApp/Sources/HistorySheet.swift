import RunNoteCore
import SwiftUI

private struct IdentifiableVersionRecord: Identifiable {
    var id: String { record.versionId }
    let record: NoteVersion
}

private struct IdentifiableHistoryAsset: Identifiable {
    let id: String
}

private func displayHistoryTag(_ label: String, auto: Bool) -> String {
    let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
    if clean.isEmpty || clean == "自动保存" || clean == "自动" {
        return auto ? "" : "手动"
    }
    if clean == "手动快照" || clean == "手动版本" {
        return "手动"
    }
    return clean
}

public struct HistorySheet: View {
    public let noteId: String
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var versions: [NoteVersionSummary] = []
    @State private var previewItem: IdentifiableVersionRecord?

    public init(noteId: String) {
        self.noteId = noteId
    }

    public var body: some View {
        NavigationStack {
            Group {
                if versions.isEmpty {
                    VStack {
                        Spacer()
                        Text("暂无历史版本")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(versions) { ver in
                        Button {
                            openVersionPreview(versionId: ver.versionId)
                        } label: {
                            versionRowCard(ver)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("历史版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("保存快照") {
                        Task {
                            await viewModel.flushActiveEditorIfNeeded()
                            if (try? viewModel.vault.createNoteSnapshot(noteId: noteId, label: "手动")) != nil {
                                reloadHistory()
                                viewModel.showToast("已保存快照")
                            }
                        }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.accent)
                }
            }
            .onAppear {
                reloadHistory()
            }
            .onChange(of: viewModel.vaultStatus.unlocked) { unlocked in
                if !unlocked {
                    previewItem = nil
                    dismiss()
                }
            }
            .fullScreenCover(item: $previewItem) { item in
                HistoryVersionPreviewSheet(
                    noteId: noteId,
                    record: item.record,
                    onClose: { previewItem = nil },
                    onRestored: {
                        previewItem = nil
                        dismiss()
                    }
                )
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
            }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private func versionRowCard(_ ver: NoteVersionSummary) -> some View {
        let tag = displayHistoryTag(ver.label, auto: ver.auto)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(formatRelativeIso(ver.createdAt))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.textSecondary)

                if !tag.isEmpty {
                    Text(tag)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ver.auto ? palette.textSecondary : palette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(ver.auto ? palette.bgInset : palette.accentSoft, in: Capsule())
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textMuted)
            }

            if !ver.title.isEmpty {
                Text(ver.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
            }
            if !ver.excerpt.isEmpty {
                Text(ver.excerpt)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    private func openVersionPreview(versionId: String) {
        guard let rec = try? viewModel.vault.getNoteVersion(noteId: noteId, versionId: versionId) else {
            viewModel.showToast("无法读取该版本")
            return
        }
        previewItem = IdentifiableVersionRecord(record: rec)
    }

    private func reloadHistory() {
        versions = (try? viewModel.vault.listNoteHistory(noteId: noteId)) ?? []
    }
}

private struct HistoryVersionPreviewSheet: View {
    let noteId: String
    let record: NoteVersion
    let onClose: () -> Void
    let onRestored: () -> Void

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette
    @StateObject private var canvasController: WebCanvasBridgeController
    @State private var showRestoreConfirm: Bool = false
    @State private var previewAssetId: String?

    init(
        noteId: String,
        record: NoteVersion,
        onClose: @escaping () -> Void,
        onRestored: @escaping () -> Void
    ) {
        self.noteId = noteId
        self.record = record
        self.onClose = onClose
        self.onRestored = onRestored
        self._canvasController = StateObject(
            wrappedValue: WebCanvasBridgeController(note: record.note, readOnly: true)
        )
    }

    private var headerTitle: String {
        let timeText = formatRelativeIso(record.createdAt)
        let tag = displayHistoryTag(record.label, auto: record.auto)
        return tag.isEmpty ? timeText : "\(timeText) · \(tag)"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if record.note.type == "text" {
                    textPreviewContent
                } else if record.note.type == "voice" {
                    VoiceNoteReadOnlyPreviewPane(note: record.note, vault: viewModel.vault)
                } else {
                    canvasPreviewContent
                }
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle(headerTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { onClose() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("恢复") {
                        showRestoreConfirm = true
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.accent)
                }
            }
            .confirmationDialog("恢复此版本？", isPresented: $showRestoreConfirm, titleVisibility: .visible) {
                Button("恢复") {
                    Task {
                        let ok = await viewModel.restoreHistoryVersion(
                            noteId: noteId,
                            versionId: record.versionId
                        )
                        if ok {
                            onRestored()
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .onChange(of: viewModel.vaultStatus.unlocked) { unlocked in
                if !unlocked {
                    onClose()
                }
            }
            .fullScreenCover(item: Binding(
                get: { previewAssetId.map { IdentifiableHistoryAsset(id: $0) } },
                set: { previewAssetId = $0?.id }
            )) { item in
                FullscreenAssetImageViewer(
                    assetId: item.id,
                    vault: viewModel.vault,
                    onRequestRectify: nil,
                    onToast: { viewModel.showToast($0) }
                )
            }
        }
    }

    private var textPreviewContent: some View {
        let mdRaw = record.note.content["markdown"]?.stringValue
        let htmlRaw = record.note.content["html"]?.stringValue ?? ""
        let resolvedMd = NoteCodec.stripLegacyDiagramFooterMarkdown(
            (mdRaw?.isEmpty == false) ? mdRaw! : NoteCodec.htmlToMarkdown(htmlRaw)
        )
        let embeds = NoteCodec.extractTextEmbeds(content: record.note.content, markdown: resolvedMd)
        let diagrams = NoteCodec.extractLinkedDiagrams(content: record.note.content)

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(record.note.title.isEmpty ? "无标题" : record.note.title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                if !record.note.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(record.note.tags, id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(palette.accentSoft, in: Capsule())
                            }
                        }
                    }
                }

                Divider().overlay(palette.borderSubtle)

                TextMarkdownPreviewPane(
                    markdown: resolvedMd,
                    embeds: embeds,
                    voiceClips: parseTextVoiceClips(record.note.content),
                    docAttachments: parseTextDocAttachments(record.note.content),
                    videoAttachments: parseTextVideoAttachments(record.note.content),
                    readOnly: true,
                    vault: viewModel.vault,
                    onPreviewAsset: { previewAssetId = $0 },
                    onToggleTodoLine: { _ in }
                )

                if !diagrams.isEmpty {
                    TextLinkedDiagramsSection(
                        diagrams: diagrams,
                        vault: viewModel.vault,
                        editable: false,
                        onOpenDiagram: { _ in },
                        onRemoveDiagram: { _ in }
                    )
                }
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.bgSurface)
    }

    private var canvasPreviewContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                NoteTypeBadgeView(type: record.note.type)
                Text(record.note.title.isEmpty ? "无标题" : record.note.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer()
                Button("适配视图") {
                    canvasController.fitView()
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(palette.bgApp)

            Divider().overlay(palette.borderSubtle)

            WebCanvasView(
                controller: canvasController,
                vault: viewModel.vault,
                theme: viewModel.config.theme
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.bgSurface)
        }
        .onAppear {
            canvasController.viewModel = viewModel
        }
    }
}
