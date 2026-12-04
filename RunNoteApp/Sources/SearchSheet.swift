import RunNoteCore
import SwiftUI

public struct SearchSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var query: String = ""
    @State private var results: [SearchResult] = []
    @State private var searchTask: Task<Void, Never>?

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(palette.textMuted)
                    TextField("搜索标题、正文、标签或识图文字", text: $query)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(palette.textMuted)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(palette.bgSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.accent.opacity(0.45), lineWidth: 1))
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Spacer()
                    Text("输入关键词即时检索")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textMuted)
                    Spacer()
                } else if results.isEmpty {
                    Spacer()
                    Text("未找到匹配笔记")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textMuted)
                    Spacer()
                } else {
                    List(results) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                NoteTypeBadgeView(type: item.summary.type)
                                if item.matchSource == "ocr" {
                                    Text("识图")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(palette.accentSoft, in: Capsule())
                                }
                                Spacer()
                                Text(formatRelativeIso(item.summary.updatedAt))
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textMuted)
                            }
                            Text(item.summary.title.isEmpty ? "无标题" : item.summary.title)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            if !item.snippet.isEmpty {
                                Text(item.snippet)
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                        .overlay(
                            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                                .strokeBorder(palette.borderSubtle, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            let targetId = item.summary.id
                            dismiss()
                            Task { await viewModel.openNote(id: targetId) }
                        }
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: query) { next in
                searchTask?.cancel()
                let clean = next.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.isEmpty {
                    results = []
                    return
                }
                let vault = viewModel.vault
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled else { return }
                    let found = await Task.detached(priority: .userInitiated) {
                        (try? vault.searchNotes(query: clean)) ?? []
                    }.value
                    guard !Task.isCancelled else { return }
                    results = found
                }
            }
            .onDisappear {
                searchTask?.cancel()
                searchTask = nil
            }
        }
    }
}
