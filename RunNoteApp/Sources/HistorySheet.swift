import RunNoteCore
import SwiftUI

public struct HistorySheet: View {
    public let noteId: String
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var versions: [NoteVersionSummary] = []

    public init(noteId: String) {
        self.noteId = noteId
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Button {
                    if (try? viewModel.vault.createNoteSnapshot(noteId: noteId, label: "手动快照")) != nil {
                        reloadHistory()
                        viewModel.showToast("已保存版本快照")
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                        Text("保存当前快照")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(palette.accent, in: Capsule())
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if versions.isEmpty {
                    Spacer()
                    Text("暂无历史版本")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textMuted)
                    Spacer()
                } else {
                    List(versions) { ver in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(ver.label.isEmpty ? (ver.auto ? "自动保存" : "手动快照") : ver.label)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(ver.auto ? palette.textSecondary : palette.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(ver.auto ? palette.bgInset : palette.accentSoft, in: Capsule())

                                Spacer()

                                Text(formatRelativeIso(ver.createdAt))
                                    .font(.system(size: 12))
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

                            HStack {
                                Spacer()
                                Button("恢复此版本") {
                                    if let restored = try? viewModel.vault.restoreNoteVersion(
                                        noteId: noteId,
                                        versionId: ver.versionId
                                    ) {
                                        viewModel.activeNote = restored
                                        viewModel.refreshNotes()
                                        viewModel.showToast("已恢复历史版本")
                                        dismiss()
                                    }
                                }
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.accent)
                            }
                        }
                        .padding(14)
                        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                        .overlay(
                            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                                .strokeBorder(palette.borderSubtle, lineWidth: 1)
                        )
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
            }
            .onAppear {
                reloadHistory()
            }
        }
    }

    private func reloadHistory() {
        versions = (try? viewModel.vault.listNoteHistory(noteId: noteId)) ?? []
    }
}
