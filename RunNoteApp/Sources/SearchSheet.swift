import RunNoteCore
import SwiftUI

public struct SearchSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var query: String = ""
    @State private var scope: String = "all"
    @State private var results: [SearchResult] = []
    @State private var searchTask: Task<Void, Never>?

    private static let scopeOptions: [(key: String, label: String)] = [
        ("all", "全部"),
        ("text", "图文"),
        ("voice", "语音"),
        ("attachment", "附件"),
        ("ocr", "图片"),
        ("image_semantic", "搜图"),
    ]

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(palette.textMuted)
                    TextField("搜索笔记", text: $query)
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

                PillSegmentedControl(
                    options: Self.scopeOptions,
                    selectedKey: scope
                ) { nextScope in
                    scope = nextScope
                }
                .padding(.horizontal, 16)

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
                                if let badgeLabel = sourceBadgeLabel(for: item.matchSource) {
                                    Text(badgeLabel)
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
                            HStack(spacing: 6) {
                                if item.summary.noteLocked {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                }
                                Text(item.summary.title.isEmpty ? "无标题" : item.summary.title)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                    .lineLimit(1)
                            }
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
            .onChange(of: query) { _ in
                scheduleSearch(debounced: true)
            }
            .onChange(of: scope) { _ in
                scheduleSearch(debounced: false)
            }
            .onDisappear {
                searchTask?.cancel()
                searchTask = nil
            }
        }
    }

    private func sourceBadgeLabel(for matchSource: String) -> String? {
        switch matchSource {
        case "attachment":
            return "附件"
        case "ocr":
            return "图片"
        case "image_semantic":
            return "画面"
        case "voice":
            return "语音"
        default:
            return nil
        }
    }

    private func scheduleSearch(debounced: Bool) {
        searchTask?.cancel()
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            results = []
            return
        }
        let currentScope = scope
        let vault = viewModel.vault
        searchTask = Task {
            if debounced {
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) {
                (try? vault.searchNotes(query: clean, scope: currentScope)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            results = found
        }
    }
}
