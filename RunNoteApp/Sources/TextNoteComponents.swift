import Foundation
import ImageIO
import RunNoteCore
import SwiftUI
import UIKit

// MARK: - Memory-Safe ImageIO Downsampler

/// Decodes a downsampled thumbnail via `ImageIO` without allocating the full-resolution bitmap
/// in memory, keeping 12000–16384px synced long screenshots safe within iOS UI memory limits.
func downsampledUIImage(from data: Data, maxPixelSize: Int) -> UIImage? {
    guard !data.isEmpty, maxPixelSize > 0 else { return nil }
    let sourceOptions: [CFString: Any] = [
        kCGImageSourceShouldCache: false,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
        return nil
    }
    let thumbOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
        return nil
    }
    return UIImage(cgImage: cgImage)
}

// MARK: - Shared OCR Session Models & Result Sheet (`文本` | `表格`)

struct OcrSourceItem: Sendable {
    let data: Data
    let mime: String
    let isLongScreenshot: Bool

    var isPdf: Bool {
        mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "application/pdf"
    }
}

struct OcrDraftPayload: Identifiable {
    let id = UUID()
    let assetIds: [String]
    let initialFormat: String // "text" | "markdown"
    let initialText: String
    let perItemInitialTexts: [String]
    let sources: [OcrSourceItem]
}

struct OcrResultEditorSheet: View {
    let draft: OcrDraftPayload
    let ocrConfig: OcrConfig
    var primaryActionTitle: String = "插入正文"
    let onCopy: (String) -> Void
    let onIndexOnly: (String) -> Void
    let onPrimaryAction: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var selectedFormat: String
    @State private var activeFormat: String
    @State private var text: String
    @State private var cache: [String: String]
    @State private var loadingFormat: Bool = false
    @State private var errorHint: String = ""

    init(
        draft: OcrDraftPayload,
        ocrConfig: OcrConfig,
        primaryActionTitle: String = "插入正文",
        onCopy: @escaping (String) -> Void,
        onIndexOnly: @escaping (String) -> Void,
        onPrimaryAction: @escaping (String) -> Void
    ) {
        let initFmt = draft.initialFormat == "markdown" ? "markdown" : "text"
        var initialCache: [String: String] = [initFmt: draft.initialText]
        // Long screenshots keep sliced `text` output cleanly without unsliced markdown crush
        if !draft.sources.isEmpty && draft.sources.allSatisfy({ !$0.isPdf && $0.isLongScreenshot }) {
            initialCache["text"] = draft.initialText
            initialCache["markdown"] = draft.initialText
        }
        self.draft = draft
        self.ocrConfig = ocrConfig
        self.primaryActionTitle = primaryActionTitle
        self.onCopy = onCopy
        self.onIndexOnly = onIndexOnly
        self.onPrimaryAction = onPrimaryAction
        self._selectedFormat = State(initialValue: initFmt)
        self._activeFormat = State(initialValue: initFmt)
        self._text = State(initialValue: draft.initialText)
        self._cache = State(initialValue: initialCache)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Picker("", selection: $selectedFormat) {
                        Text("文本").tag("text")
                        Text("表格").tag("markdown")
                    }
                    .pickerStyle(.segmented)
                    .disabled(loadingFormat)
                    .onChange(of: selectedFormat) { nextFmt in
                        switchFormat(to: nextFmt)
                    }

                    if loadingFormat {
                        ProgressView()
                            .scaleEffect(0.85)
                    }
                }

                if !errorHint.isEmpty {
                    Text(errorHint)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                TextEditor(text: $text)
                    .font(.system(size: 15))
                    .disabled(loadingFormat)
                    .opacity(loadingFormat ? 0.65 : 1.0)
                    .padding(10)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )

                HStack(spacing: 8) {
                    Button {
                        onCopy(text)
                        dismiss()
                    } label: {
                        Text("复制")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(palette.bgSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                    }
                    .disabled(loadingFormat)

                    Button {
                        onIndexOnly(text)
                        dismiss()
                    } label: {
                        Text("仅存索引")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(palette.bgSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                    }
                    .disabled(loadingFormat)

                    Button {
                        onPrimaryAction(text)
                        dismiss()
                    } label: {
                        Text(primaryActionTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(palette.accent, in: Capsule())
                    }
                    .disabled(loadingFormat)
                }
            }
            .padding(16)
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("识图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func switchFormat(to nextFmt: String) {
        guard nextFmt != activeFormat else { return }
        let prevFmt = activeFormat
        cache[prevFmt] = text
        errorHint = ""

        if let hit = cache[nextFmt] {
            activeFormat = nextFmt
            text = hit
            return
        }

        guard !draft.sources.isEmpty else {
            selectedFormat = prevFmt
            return
        }

        activeFormat = nextFmt
        loadingFormat = true
        let cfg = ocrConfig
        let srcs = draft.sources
        let initFmt = draft.initialFormat == "markdown" ? "markdown" : "text"
        let initPerItem = draft.perItemInitialTexts

        Task {
            var collected: [String] = []
            var lastErr = ""
            for (idx, src) in srcs.enumerated() {
                let effFmt = (!src.isPdf && src.isLongScreenshot) ? "text" : nextFmt
                if effFmt == initFmt && idx < initPerItem.count && !initPerItem[idx].isEmpty {
                    collected.append(initPerItem[idx])
                    continue
                }
                let res = await OcrClient.recognize(
                    imageBytes: src.data,
                    mime: src.mime,
                    config: cfg,
                    format: effFmt
                )
                let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if res.ok && !clean.isEmpty {
                    collected.append(clean)
                } else if !res.error.isEmpty {
                    lastErr = res.error
                }
            }

            await MainActor.run {
                loadingFormat = false
                if !collected.isEmpty {
                    let joined = collected.joined(separator: "\n\n")
                    cache[nextFmt] = joined
                    if activeFormat == nextFmt {
                        text = joined
                    }
                } else {
                    errorHint = lastErr.isEmpty ? "未识别到文字" : lastErr
                    activeFormat = prevFmt
                    selectedFormat = prevFmt
                }
            }
        }
    }
}

// MARK: - Thumbnail, Inline & Fullscreen Vault Image Views

struct TextEmbedThumbCard: View {
    let assetId: String
    let vault: VaultManager
    let ocrBusy: Bool
    var badgeLabel: String = "识图"
    let onTapPreview: () -> Void
    let onTapOcr: () -> Void
    let onTapDelete: (() -> Void)?

    @Environment(\.runPalette) private var palette
    @State private var uiImage: UIImage?

    var body: some View {
        ZStack {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 138, height: 106)
                    .clipped()
            } else {
                Rectangle()
                    .fill(palette.bgInset)
                    .frame(width: 138, height: 106)
            }

            VStack {
                HStack {
                    Spacer()
                    if let onTapDelete {
                        Button(action: onTapDelete) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.textPrimary)
                                .frame(width: 22, height: 22)
                                .background(palette.bgSurface.opacity(0.88), in: Circle())
                        }
                        .padding(5)
                    }
                }
                Spacer()
                HStack {
                    Button(action: onTapOcr) {
                        Text(ocrBusy ? "识别中" : badgeLabel)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(palette.bgSurface.opacity(0.9), in: Capsule())
                    }
                    .disabled(ocrBusy)
                    .padding(6)
                    Spacer()
                }
            }
        }
        .frame(width: 138, height: 106)
        .clipShape(RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onTapPreview)
        .task(id: assetId) {
            let v = vault
            let loaded: UIImage? = await Task.detached(priority: .userInitiated) {
                guard let (data, _) = try? v.getAssetBytes(assetId: assetId) else { return nil }
                return downsampledUIImage(from: data, maxPixelSize: 600)
            }.value
            uiImage = loaded
        }
    }
}

struct InlineVaultImageView: View {
    let assetId: String
    let vault: VaultManager
    let onTap: () -> Void
    @Environment(\.runPalette) private var palette
    @State private var uiImage: UIImage?

    var body: some View {
        Group {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 340)
                    .clipShape(RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )
                    .onTapGesture(perform: onTap)
            } else {
                RoundedRectangle(cornerRadius: RunNoteRadii.card)
                    .fill(palette.bgInset)
                    .frame(height: 110)
            }
        }
        .task(id: assetId) {
            let v = vault
            uiImage = await Task.detached(priority: .userInitiated) {
                guard let (data, _) = try? v.getAssetBytes(assetId: assetId) else { return nil }
                return downsampledUIImage(from: data, maxPixelSize: 2400)
            }.value
        }
    }
}

struct FullscreenAssetImageViewer: View {
    let assetId: String
    let vault: VaultManager
    let onToast: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var uiImage: UIImage?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var sharePayload: ActivityShareItem?

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { val in
                                scale = min(max(1.0, lastScale * val), 4.5)
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale <= 1.02 {
                                    offset = .zero
                                    lastOffset = .zero
                                }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                guard scale > 1.02 else { return }
                                offset = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height
                                )
                            }
                            .onEnded { _ in
                                lastOffset = offset
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if scale > 1.1 {
                                scale = 1.0
                                lastScale = 1.0
                                offset = .zero
                                lastOffset = .zero
                            } else {
                                scale = 2.4
                                lastScale = 2.4
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.18), in: Circle())
                }
                Spacer()
                if let uiImage {
                    Button {
                        UIImageWriteToSavedPhotosAlbum(uiImage, nil, nil, nil)
                        onToast("已保存到相册")
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                    Button {
                        sharePayload = ActivityShareItem(items: [uiImage])
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
        }
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(items: payload.items)
        }
        .task(id: assetId) {
            let v = vault
            uiImage = await Task.detached(priority: .userInitiated) {
                guard let (data, _) = try? v.getAssetBytes(assetId: assetId) else { return nil }
                return downsampledUIImage(from: data, maxPixelSize: 4096)
            }.value
        }
    }
}

// MARK: - Rich Markdown + GFM Pipe-Table Preview Pane

struct TextMarkdownPreviewPane: View {
    let markdown: String
    let embeds: [TextEmbedItem]
    let vault: VaultManager
    let onPreviewAsset: (String) -> Void
    let onToggleTodoLine: (Int) -> Void

    @Environment(\.runPalette) private var palette

    private static let inlineAssetRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(asset://([A-Za-z0-9_-]+)\\)")
    private static let tableDelimiterCellRegex = try? NSRegularExpression(pattern: "^:?-+:?$")

    private enum PreviewBlock: Identifiable {
        case singleLine(index: Int, raw: String)
        case table(startIndex: Int, headers: [String], alignments: [TextAlignment], rows: [[String]])

        var id: String {
            switch self {
            case .singleLine(let index, _): return "L-\(index)"
            case .table(let startIndex, _, _, _): return "T-\(startIndex)"
            }
        }
    }

    var body: some View {
        let blocks = parsePreviewBlocks(markdown)
        let inlineIds = collectInlineIds()
        let extraEmbeds = embeds.filter { !inlineIds.contains($0.assetId) }

        VStack(alignment: .leading, spacing: 10) {
            if markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && extraEmbeds.isEmpty {
                Text("暂无正文")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textMuted)
            } else {
                ForEach(blocks) { block in
                    switch block {
                    case .singleLine(let idx, let rawLine):
                        renderLine(rawLine, index: idx)
                    case .table(_, let headers, let alignments, let rows):
                        PreviewPipeTableView(
                            headers: headers,
                            alignments: alignments,
                            rows: rows
                        )
                        .padding(.vertical, 4)
                    }
                }

                ForEach(extraEmbeds) { item in
                    InlineVaultImageView(assetId: item.assetId, vault: vault) {
                        onPreviewAsset(item.assetId)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Contiguous GFM Pipe-Table Block Parser

    private func parsePreviewBlocks(_ source: String) -> [PreviewBlock] {
        let lines = source.components(separatedBy: "\n")
        var result: [PreviewBlock] = []
        var i = 0

        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if i + 1 < lines.count,
               trimmed.contains("|"),
               let delimAlignments = parseDelimiterAlignments(lines[i + 1]) {
                let rawHeaderCells = splitPipeCells(lines[i])
                let bothBounded = trimmed.hasPrefix("|") && lines[i + 1].trimmingCharacters(in: .whitespaces).hasPrefix("|")
                if !rawHeaderCells.isEmpty && (rawHeaderCells.count == delimAlignments.count || bothBounded) {
                    var bodyRows: [[String]] = []
                    var maxCols = max(rawHeaderCells.count, delimAlignments.count)
                    var j = i + 2
                    while j < lines.count {
                        let rowTrimmed = lines[j].trimmingCharacters(in: .whitespaces)
                        if rowTrimmed.isEmpty || !rowTrimmed.contains("|") || isThematicBreak(rowTrimmed) {
                            break
                        }
                        let cells = splitPipeCells(lines[j])
                        if cells.isEmpty { break }
                        maxCols = max(maxCols, cells.count)
                        bodyRows.append(cells)
                        j += 1
                    }

                    let normHeaders = padCells(rawHeaderCells, to: maxCols)
                    let normAligns = padAlignments(delimAlignments, to: maxCols)
                    let normRows = bodyRows.map { padCells($0, to: maxCols) }
                    result.append(.table(
                        startIndex: i,
                        headers: normHeaders,
                        alignments: normAligns,
                        rows: normRows
                    ))
                    i = j
                    continue
                }
            }

            result.append(.singleLine(index: i, raw: lines[i]))
            i += 1
        }
        return result
    }

    private func isThematicBreak(_ trimmed: String) -> Bool {
        trimmed == "---" || trimmed == "***" || trimmed == "___"
    }

    private func parseDelimiterAlignments(_ rawLine: String) -> [TextAlignment]? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), !isThematicBreak(trimmed) else { return nil }
        let cells = splitPipeCells(trimmed)
        guard !cells.isEmpty, let regex = Self.tableDelimiterCellRegex else { return nil }

        var alignments: [TextAlignment] = []
        for cell in cells {
            let token = cell.trimmingCharacters(in: .whitespaces)
            let range = NSRange(token.startIndex..<token.endIndex, in: token)
            guard !token.isEmpty, regex.firstMatch(in: token, range: range) != nil else {
                return nil
            }
            if token.hasPrefix(":") && token.hasSuffix(":") {
                alignments.append(.center)
            } else if token.hasSuffix(":") {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    private func splitPipeCells(_ rawLine: String) -> [String] {
        var working = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return [] }
        if working.hasPrefix("|") {
            working.removeFirst()
        }
        if working.hasSuffix("|") && !hasOddTrailingBackslashes(beforeLastCharIn: working) {
            working.removeLast()
        }

        var cells: [String] = []
        var current = ""
        var escaped = false

        for ch in working {
            if escaped {
                if ch == "|" {
                    current.append("|")
                } else {
                    current.append("\\")
                    current.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped {
            current.append("\\")
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private func hasOddTrailingBackslashes(beforeLastCharIn text: String) -> Bool {
        guard text.count >= 2 else { return false }
        var count = 0
        var idx = text.index(before: text.endIndex)
        while idx > text.startIndex {
            idx = text.index(before: idx)
            if text[idx] == "\\" {
                count += 1
            } else {
                break
            }
        }
        return count % 2 == 1
    }

    private func padCells(_ cells: [String], to count: Int) -> [String] {
        if cells.count >= count { return Array(cells.prefix(count)) }
        return cells + Array(repeating: "", count: count - cells.count)
    }

    private func padAlignments(_ aligns: [TextAlignment], to count: Int) -> [TextAlignment] {
        if aligns.count >= count { return Array(aligns.prefix(count)) }
        return aligns + Array(repeating: .leading, count: count - aligns.count)
    }

    private func collectInlineIds() -> Set<String> {
        guard let regex = Self.inlineAssetRegex else { return [] }
        let ns = markdown as NSString
        let matches = regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        var set = Set<String>()
        for m in matches where m.numberOfRanges >= 3 {
            set.insert(ns.substring(with: m.range(at: 2)))
        }
        return set
    }

    // MARK: - Single-Line Markdown Renderer

    @ViewBuilder
    private func renderLine(_ rawLine: String, index: Int) -> some View {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        let assetIds = extractAssetIds(in: trimmed)
        let stripped = stripInlineImages(from: trimmed)

        if isThematicBreak(trimmed) {
            Divider().overlay(palette.border).padding(.vertical, 4)
        } else {
            if !stripped.isEmpty {
                if stripped.hasPrefix("- [ ] ") || stripped.lowercased().hasPrefix("- [x] ") {
                    let checked = stripped.lowercased().hasPrefix("- [x] ")
                    let label = String(stripped.dropFirst(6))
                    Button {
                        onToggleTodoLine(index)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .foregroundStyle(checked ? palette.accent : palette.textMuted)
                                .font(.system(size: 17))
                            Text(label)
                                .font(.system(size: 16))
                                .strikethrough(checked)
                                .foregroundStyle(checked ? palette.textMuted : palette.textPrimary)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                } else if stripped.hasPrefix("# ") {
                    Text(String(stripped.dropFirst(2)))
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                } else if stripped.hasPrefix("## ") {
                    Text(String(stripped.dropFirst(3)))
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                } else if stripped.hasPrefix("### ") {
                    Text(String(stripped.dropFirst(4)))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                } else if stripped.hasPrefix("> ") {
                    HStack(spacing: 10) {
                        Capsule()
                            .fill(palette.accent)
                            .frame(width: 3)
                        Text(String(stripped.dropFirst(2)))
                            .font(.system(size: 15))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs))
                } else if stripped.hasPrefix("- ") || stripped.hasPrefix("* ") {
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .foregroundStyle(palette.accent)
                        Text(String(stripped.dropFirst(2)))
                            .font(.system(size: 16))
                            .foregroundStyle(palette.textPrimary)
                    }
                } else {
                    Text((try? AttributedString(markdown: stripped)) ?? AttributedString(stripped))
                        .font(.system(size: 16))
                        .foregroundStyle(palette.textPrimary)
                }
            }

            ForEach(assetIds, id: \.self) { aid in
                InlineVaultImageView(assetId: aid, vault: vault) {
                    onPreviewAsset(aid)
                }
            }
        }
    }

    private func extractAssetIds(in line: String) -> [String] {
        guard let regex = Self.inlineAssetRegex else { return [] }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            m.numberOfRanges >= 3 ? ns.substring(with: m.range(at: 2)) : nil
        }
    }

    private func stripInlineImages(from line: String) -> String {
        guard let regex = Self.inlineAssetRegex else { return line }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        return regex.stringByReplacingMatches(in: line, range: range, withTemplate: "").trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Horizontally Scrollable Bordered GFM Table Grid

private struct PreviewPipeTableView: View {
    let headers: [String]
    let alignments: [TextAlignment]
    let rows: [[String]]

    @Environment(\.runPalette) private var palette

    var body: some View {
        let colWidths = computeColumnWidths()
        let totalWidth = colWidths.reduce(0, +)

        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                renderRow(cells: headers, colWidths: colWidths, isHeader: true, rowIndex: -1)

                ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                    Rectangle()
                        .fill(palette.border)
                        .frame(width: totalWidth, height: 1)

                    renderRow(cells: row, colWidths: colWidths, isHeader: false, rowIndex: rIdx)
                }
            }
            .background(palette.bgSurface)
            .clipShape(RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
        }
    }

    private func renderRow(cells: [String], colWidths: [CGFloat], isHeader: Bool, rowIndex: Int) -> some View {
        let rowBg: Color = isHeader
            ? palette.bgInset
            : (rowIndex % 2 == 1 ? palette.bgApp.opacity(0.55) : palette.bgSurface)

        return HStack(alignment: .top, spacing: 0) {
            ForEach(0..<colWidths.count, id: \.self) { cIdx in
                let rawText = cIdx < cells.count ? cells[cIdx] : ""
                let txtAlign = cIdx < alignments.count ? alignments[cIdx] : .leading

                Text((try? AttributedString(markdown: rawText)) ?? AttributedString(rawText))
                    .font(.system(size: 14, weight: isHeader ? .semibold : .regular))
                    .foregroundStyle(palette.textPrimary)
                    .multilineTextAlignment(txtAlign)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .frame(width: colWidths[cIdx], alignment: frameAlignment(for: txtAlign))
            }
        }
        .background(rowBg)
        .overlay(alignment: .topLeading) {
            // Full-height vertical column borders matching tallest wrapped cell in row
            HStack(spacing: 0) {
                ForEach(0..<max(0, colWidths.count - 1), id: \.self) { cIdx in
                    Color.clear.frame(width: colWidths[cIdx] - 1)
                    Rectangle()
                        .fill(palette.border)
                        .frame(width: 1)
                }
            }
        }
    }

    private func frameAlignment(for textAlignment: TextAlignment) -> Alignment {
        switch textAlignment {
        case .center: return .top
        case .trailing: return .topTrailing
        default: return .topLeading
        }
    }

    private func computeColumnWidths() -> [CGFloat] {
        let count = max(1, headers.count)
        var widths = Array(repeating: CGFloat(78), count: count)
        for cIdx in 0..<count {
            var best = estimateVisualWidth(headers[cIdx], isHeader: true)
            for row in rows where cIdx < row.count {
                best = max(best, estimateVisualWidth(row[cIdx], isHeader: false))
            }
            widths[cIdx] = min(260, max(78, ceil(best + 24)))
        }
        return widths
    }

    private func estimateVisualWidth(_ text: String, isHeader: Bool) -> CGFloat {
        let stripped = text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "~~", with: "")
        var pts: CGFloat = 0
        for scalar in stripped.unicodeScalars {
            pts += (scalar.value > 0x2E7F) ? 14.8 : 8.4
        }
        return isHeader ? pts * 1.05 : pts
    }
}
