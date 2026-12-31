import RunNoteCore
import SwiftUI
import UIKit

public struct WebShareSheetView: View {
    public let note: NoteSummary?
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTtlKey: String = "86400"
    @State private var burnAfterRead: Bool = false
    @State private var records: [WebShareRecord] = []
    @State private var busy: Bool = false
    @State private var statusMessage: String = ""

    public init(note: NoteSummary? = nil) {
        self.note = note
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let target = note {
                        createCard(for: target)
                    }

                    if !statusMessage.isEmpty {
                        Text(statusMessage)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.accent)
                    }

                    HStack {
                        Text("已生成的链接")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        Button("刷新") {
                            Task { await loadRecords(syncRemote: true) }
                        }
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                        .disabled(busy)
                    }

                    if records.isEmpty {
                        Text("暂无有效链接")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textMuted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                    } else {
                        ForEach(records) { rec in
                            recordRow(rec)
                        }
                    }
                }
                .padding(16)
                .runAdaptiveColumn(maxWidth: RunNoteAdaptiveLayout.maxFormWidth, isRegular: horizontalSizeClass == .regular)
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("网页链接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                Task { await loadRecords(syncRemote: true) }
            }
        }
    }

    @ViewBuilder
    private func createCard(for target: NoteSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(target.title.isEmpty ? "无标题" : target.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)

            HStack {
                Text("有效期")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                PillSegmentedControl(
                    options: [("3600", "1 小时"), ("86400", "24 小时"), ("604800", "7 天")],
                    selectedKey: selectedTtlKey
                ) { selectedTtlKey = $0 }
                .frame(maxWidth: 230)
            }

            Toggle("阅后即焚", isOn: $burnAfterRead)
                .font(.system(size: 14))
                .foregroundStyle(palette.textPrimary)
                .tint(palette.accent)

            Button {
                Task { await createLink(for: target) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                    Text(busy ? "生成中…" : "生成链接")
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(palette.accent, in: Capsule())
            }
            .disabled(busy)
        }
        .padding(14)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func recordRow(_ rec: WebShareRecord) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if note == nil {
                    Text(rec.title.isEmpty ? "无标题" : rec.title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                }
                Text(rec.url)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(formatExpiryMeta(rec))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textMuted)
            }

            Spacer(minLength: 4)

            Button("复制") {
                UIPasteboard.general.string = rec.url
                statusMessage = "已复制链接"
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.textPrimary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(palette.bgInset, in: Capsule())
            .buttonStyle(.plain)

            Button("撤销") {
                Task { await revokeLink(rec) }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.danger)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(palette.danger.opacity(0.12), in: Capsule())
            .buttonStyle(.plain)
            .disabled(busy)
        }
        .padding(12)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    private func loadRecords(syncRemote: Bool) async {
        records = await viewModel.syncBridge.webShare.listWebShares(noteId: note?.id, syncRemote: syncRemote)
    }

    private func createLink(for target: NoteSummary) async {
        busy = true
        statusMessage = ""
        do {
            let ttl = Int(selectedTtlKey) ?? 86_400
            let rec = try await viewModel.syncBridge.webShare.createWebShare(
                noteId: target.id,
                ttlSec: ttl,
                burnAfterRead: burnAfterRead
            )
            UIPasteboard.general.string = rec.url
            statusMessage = "已生成并复制链接"
            await loadRecords(syncRemote: false)
        } catch {
            statusMessage = error.localizedDescription
        }
        busy = false
    }

    private func revokeLink(_ rec: WebShareRecord) async {
        busy = true
        do {
            try await viewModel.syncBridge.webShare.revokeWebShare(shareId: rec.id)
            statusMessage = "已撤销"
            await loadRecords(syncRemote: false)
        } catch {
            statusMessage = error.localizedDescription
        }
        busy = false
    }

    private func formatExpiryMeta(_ rec: WebShareRecord) -> String {
        let now = Int64(Date().timeIntervalSince1970)
        let rem = max(0, rec.expiresAt - now)
        let timeStr: String
        if rem >= 86_400 {
            timeStr = "\(rem / 86_400) 天后失效"
        } else if rem >= 3600 {
            timeStr = "\(rem / 3600) 小时后失效"
        } else if rem >= 60 {
            timeStr = "\(rem / 60) 分钟后失效"
        } else {
            timeStr = "即将失效"
        }
        return rec.burnAfterRead ? "\(timeStr) · 阅后即焚" : timeStr
    }
}
