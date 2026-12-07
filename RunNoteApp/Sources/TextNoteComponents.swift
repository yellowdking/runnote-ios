import Foundation
import ImageIO
import Photos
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

struct DecodedVaultImagePayload: @unchecked Sendable {
    let frames: [UIImage]
    let delaysNs: [UInt64]
    let isAnimatedGif: Bool
    let rawData: Data
}

func decodeVaultImagePayload(from data: Data, maxPixelSize: Int) -> DecodedVaultImagePayload? {
    guard !data.isEmpty, maxPixelSize > 0 else { return nil }
    let sourceOptions: [CFString: Any] = [
        kCGImageSourceShouldCache: false,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
        return nil
    }
    let totalCount = CGImageSourceGetCount(source)
    guard totalCount > 0 else { return nil }
    if totalCount == 1 || !ImageTranscoder.isGifBytes(data) {
        guard let single = downsampledUIImage(from: data, maxPixelSize: maxPixelSize) else { return nil }
        return DecodedVaultImagePayload(frames: [single], delaysNs: [100_000_000], isAnimatedGif: false, rawData: data)
    }

    let strideStep = max(1, (totalCount + 119) / 120)
    let animCap = min(maxPixelSize, 720)
    let thumbOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: animCap,
    ]
    var frames: [UIImage] = []
    var delaysNs: [UInt64] = []
    var idx = 0
    while idx < totalCount {
        var stepSec = 0.0
        for sub in idx..<min(totalCount, idx + strideStep) {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, sub, nil) as? [CFString: Any],
               let gifDict = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                let d = (gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                    ?? (gifDict[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue
                    ?? 0.08
                stepSec += (d >= 0.02 ? d : 0.08)
            } else {
                stepSec += 0.08
            }
        }
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, idx, thumbOptions as CFDictionary) {
            frames.append(UIImage(cgImage: cg))
            delaysNs.append(UInt64(max(20_000_000.0, stepSec * 1_000_000_000.0)))
        }
        idx += strideStep
    }
    guard !frames.isEmpty else { return nil }
    return DecodedVaultImagePayload(
        frames: frames,
        delaysNs: delaysNs,
        isAnimatedGif: frames.count > 1,
        rawData: data
    )
}

// MARK: - GFM Pipe-Table Separator Detection & OCR Session Models

func containsGfmTableSeparator(_ markdown: String) -> Bool {
    guard markdown.contains("|"),
          let cellRegex = try? NSRegularExpression(pattern: "^:?-{3,}:?$") else {
        return false
    }
    for rawLine in markdown.components(separatedBy: "\n") {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("|") else { continue }
        var body = trimmed
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") { body.removeLast() }
        let cells = body.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !cells.isEmpty else { continue }
        let allMatch = cells.allSatisfy { cell in
            guard !cell.isEmpty else { return false }
            let r = NSRange(cell.startIndex..<cell.endIndex, in: cell)
            return cellRegex.firstMatch(in: cell, range: r) != nil
        }
        if allMatch { return true }
    }
    return false
}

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
    var multiZone: MultiZoneRecognizeResult? = nil
    var enabledZoneKeys: [String] = []
    var allowRectify: Bool = false
}

struct OcrResultEditorSheet: View {
    let draft: OcrDraftPayload
    let ocrConfig: OcrConfig
    var voiceConfig: VoiceConfig = VoiceConfig()
    var primaryActionTitle: String = "插入正文"
    var onReplaceAsset: ((_ oldAssetId: String, _ newBytes: Data, _ mime: String) -> String?)? = nil
    var onAutoIndexReplaced: ((_ text: String, _ assetIds: [String]) -> Void)? = nil
    let onCopy: (String) -> Void
    let onIndexOnly: (String) -> Void
    let onPrimaryAction: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var selectedFormat: String
    @State private var activeFormat: String
    @State private var activeZone: String
    @State private var text: String
    @State private var cache: [String: String]
    @State private var currentSources: [OcrSourceItem]
    @State private var currentPerItemTexts: [String]
    @State private var currentInitFormat: String
    @State private var currentAssetIds: [String]
    @State private var inlineRectifyReq: PerspectiveCropRequest?
    @State private var showTranslateSheet: Bool = false
    @State private var loadingFormat: Bool = false
    @State private var errorHint: String = ""

    init(
        draft: OcrDraftPayload,
        ocrConfig: OcrConfig = OcrConfig(),
        voiceConfig: VoiceConfig = VoiceConfig(),
        primaryActionTitle: String = "插入正文",
        onReplaceAsset: ((_ oldAssetId: String, _ newBytes: Data, _ mime: String) -> String?)? = nil,
        onAutoIndexReplaced: ((_ text: String, _ assetIds: [String]) -> Void)? = nil,
        onCopy: @escaping (String) -> Void,
        onIndexOnly: @escaping (String) -> Void,
        onPrimaryAction: @escaping (String) -> Void
    ) {
        let initFmt = draft.initialFormat == "markdown" ? "markdown" : "text"
        let initZone: String
        var initialCache: [String: String] = [:]

        if let mz = draft.multiZone {
            initZone = draft.enabledZoneKeys.count >= 2 ? "merged" : (draft.enabledZoneKeys.first ?? "main")
            let pairs: [(String, ZoneTextPair)] = [
                ("merged", mz.merged),
                ("main", mz.main),
                ("header", mz.header),
                ("footer", mz.footer),
            ]
            for (zKey, pair) in pairs {
                let cleanTxt = pair.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanMd = pair.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
                initialCache["\(zKey):text"] = cleanTxt
                initialCache["\(zKey):markdown"] = cleanMd.isEmpty ? cleanTxt : cleanMd
            }
        } else {
            initZone = "single"
            initialCache["single:\(initFmt)"] = draft.initialText
            if !draft.sources.isEmpty && draft.sources.allSatisfy({ !$0.isPdf && $0.isLongScreenshot }) {
                initialCache["single:text"] = draft.initialText
                initialCache["single:markdown"] = draft.initialText
            }
        }

        let startKey = "\(initZone):\(initFmt)"
        let resolvedInitialText = initialCache[startKey] ?? draft.initialText

        self.draft = draft
        self.ocrConfig = ocrConfig
        self.voiceConfig = voiceConfig
        self.primaryActionTitle = primaryActionTitle
        self.onReplaceAsset = onReplaceAsset
        self.onAutoIndexReplaced = onAutoIndexReplaced
        self.onCopy = onCopy
        self.onIndexOnly = onIndexOnly
        self.onPrimaryAction = onPrimaryAction
        self._selectedFormat = State(initialValue: initFmt)
        self._activeFormat = State(initialValue: initFmt)
        self._activeZone = State(initialValue: initZone)
        self._text = State(initialValue: resolvedInitialText)
        self._cache = State(initialValue: initialCache)
        self._currentSources = State(initialValue: draft.sources)
        self._currentPerItemTexts = State(initialValue: draft.perItemInitialTexts)
        self._currentInitFormat = State(initialValue: initFmt)
        self._currentAssetIds = State(initialValue: draft.assetIds)
    }

    private var availableZoneTabs: [(String, String)] {
        guard draft.multiZone != nil, draft.enabledZoneKeys.count >= 2 else { return [] }
        var tabs: [(String, String)] = [("merged", "合并")]
        if draft.enabledZoneKeys.contains("main") { tabs.append(("main", "正文")) }
        if draft.enabledZoneKeys.contains("header") { tabs.append(("header", "页眉")) }
        if draft.enabledZoneKeys.contains("footer") { tabs.append(("footer", "页脚")) }
        return tabs
    }

    private var canRectifySingleImage: Bool {
        draft.allowRectify && draft.multiZone == nil && currentSources.count == 1 && !currentSources[0].isPdf
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Picker("", selection: $selectedFormat) {
                        Text("文本").tag("text")
                        Text("表格").tag("markdown")
                    }
                    .pickerStyle(.segmented)
                    .disabled(loadingFormat)
                    .onChange(of: selectedFormat) { nextFmt in
                        switchFormat(to: nextFmt)
                    }

                    if !currentSources.isEmpty {
                        Button {
                            runLocalTableLayoutOcr()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "tablecells")
                                Text("识表")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.accentSoft, in: Capsule())
                        }
                        .disabled(loadingFormat)
                    }

                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            showTranslateSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "character.bubble")
                                Text("翻译")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.accentSoft, in: Capsule())
                        }
                        .disabled(loadingFormat)
                    }

                    if canRectifySingleImage {
                        Button {
                            openInlineRectifier()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "crop")
                                Text("区域矫正")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.accentSoft, in: Capsule())
                        }
                        .disabled(loadingFormat)
                    }

                    if loadingFormat {
                        ProgressView()
                            .scaleEffect(0.85)
                    }
                }

                if !availableZoneTabs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(availableZoneTabs, id: \.0) { zKey, zLabel in
                                let selected = (activeZone == zKey)
                                Button {
                                    switchZone(to: zKey)
                                } label: {
                                    Text(zLabel)
                                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? palette.onAccent : palette.textSecondary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5)
                                        .background(selected ? palette.accent : palette.bgSurface, in: Capsule())
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(selected ? Color.clear : palette.border, lineWidth: 1)
                                        )
                                }
                                .disabled(loadingFormat)
                            }
                        }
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
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 6)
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
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 6)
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
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 8)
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
            .fullScreenCover(item: $inlineRectifyReq) { req in
                PerspectiveCropSheet(request: req) { rectifiedJpeg, shouldReplace in
                    handleRectifiedResult(rectifiedJpeg: rectifiedJpeg, shouldReplace: shouldReplace)
                }
            }
            .sheet(isPresented: $showTranslateSheet) {
                TranslateTextSheetView(
                    initialText: text,
                    voiceConfig: voiceConfig,
                    primaryActionTitle: "替换结果"
                ) { translated in
                    text = translated
                }
                .environment(\.runPalette, palette)
            }
        }
    }

    private func runLocalTableLayoutOcr() {
        guard !currentSources.isEmpty, !loadingFormat else { return }
        cache["\(activeZone):\(activeFormat)"] = text
        errorHint = ""
        loadingFormat = true
        let srcs = currentSources
        let zoneSnapshot = activeZone
        Task {
            let outcome = await OcrLayoutStudioHelper.recognizeTablesAndFormulas(sources: srcs)
            await MainActor.run {
                loadingFormat = false
                if outcome.ok && !outcome.markdown.isEmpty {
                    cache["\(zoneSnapshot):markdown"] = outcome.markdown
                    activeFormat = "markdown"
                    selectedFormat = "markdown"
                    text = outcome.markdown
                } else {
                    errorHint = outcome.error.isEmpty ? "未识别到表格或文字" : outcome.error
                }
            }
        }
    }

    private func switchZone(to nextZone: String) {
        guard nextZone != activeZone, !loadingFormat else { return }
        cache["\(activeZone):\(activeFormat)"] = text
        activeZone = nextZone
        errorHint = ""
        text = cache["\(nextZone):\(activeFormat)"] ?? ""
    }

    private func switchFormat(to nextFmt: String) {
        guard nextFmt != activeFormat else { return }
        let prevFmt = activeFormat
        cache["\(activeZone):\(prevFmt)"] = text
        errorHint = ""

        let targetKey = "\(activeZone):\(nextFmt)"
        if let hit = cache[targetKey] {
            activeFormat = nextFmt
            text = hit
            return
        }

        guard !currentSources.isEmpty else {
            selectedFormat = prevFmt
            return
        }

        activeFormat = nextFmt
        loadingFormat = true
        let cfg = ocrConfig
        let srcs = currentSources
        let initFmt = currentInitFormat
        let initPerItem = currentPerItemTexts
        let zoneSnapshot = activeZone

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
                    cache["\(zoneSnapshot):\(nextFmt)"] = joined
                    if activeZone == zoneSnapshot && activeFormat == nextFmt {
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

    private func openInlineRectifier() {
        guard let src = currentSources.first else { return }
        let mode: PerspectiveCropRequest.SourceMode = (currentAssetIds.count == 1)
            ? .existingAsset(assetId: currentAssetIds[0])
            : .externalOnly
        inlineRectifyReq = PerspectiveCropRequest(
            imageData: src.data,
            mime: src.mime,
            mode: mode
        )
    }

    private func handleRectifiedResult(rectifiedJpeg: Data, shouldReplace: Bool) {
        var didReplace = false
        if shouldReplace,
           currentAssetIds.count == 1,
           let newId = onReplaceAsset?(currentAssetIds[0], rectifiedJpeg, "image/jpeg") {
            currentAssetIds = [newId]
            didReplace = true
        }

        let newSrc = OcrSourceItem(
            data: rectifiedJpeg,
            mime: "image/jpeg",
            isLongScreenshot: OcrClient.isLongScreenshot(rectifiedJpeg)
        )
        currentSources = [newSrc]
        cache.removeAll()
        errorHint = ""
        loadingFormat = true

        let fmt = activeFormat
        let cfg = ocrConfig
        Task {
            let res = await OcrClient.recognize(
                imageBytes: rectifiedJpeg,
                mime: "image/jpeg",
                config: cfg,
                format: newSrc.isLongScreenshot ? "text" : fmt
            )
            let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
            await MainActor.run {
                loadingFormat = false
                if res.ok && !clean.isEmpty {
                    currentInitFormat = fmt
                    currentPerItemTexts = [clean]
                    cache["single:\(fmt)"] = clean
                    if newSrc.isLongScreenshot {
                        cache["single:text"] = clean
                        cache["single:markdown"] = clean
                    }
                    text = clean
                    if didReplace {
                        onAutoIndexReplaced?(clean, currentAssetIds)
                    }
                } else {
                    errorHint = res.error.isEmpty ? "未识别到文字" : res.error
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
    var onTapRectify: (() -> Void)? = nil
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
        .contextMenu {
            Button(action: onTapPreview) {
                Label("预览", systemImage: "eye")
            }
            Button(action: onTapOcr) {
                Label("识图", systemImage: "text.viewfinder")
            }
            if let onTapRectify {
                Button(action: onTapRectify) {
                    Label("区域矫正", systemImage: "crop")
                }
            }
            if let onTapDelete {
                Divider()
                Button(role: .destructive, action: onTapDelete) {
                    Label("移除", systemImage: "trash")
                }
            }
        }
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

struct MeasuredWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

extension View {
    func measureContainerWidth(into binding: Binding<CGFloat>) -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(key: MeasuredWidthPreferenceKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(MeasuredWidthPreferenceKey.self) { next in
            if next > 0 && abs(next - binding.wrappedValue) > 0.5 {
                binding.wrappedValue = next
            }
        }
    }
}

struct InlineVaultImageView: View {
    let assetId: String
    let vault: VaultManager
    var widthPercent: Int = 100
    var wrapMode: String = "none"
    var fillContainerWidth: Bool = false
    var availableWidth: CGFloat? = nil
    var onResizeChange: ((Int) -> Void)? = nil
    let onTap: () -> Void
    @Environment(\.runPalette) private var palette
    @State private var uiImage: UIImage?
    @State private var localMeasuredWidth: CGFloat = 0
    @GestureState private var activePinchScale: CGFloat? = nil
    @State private var isPinching: Bool = false
    @State private var pinchStartPct: Double = 100.0
    @State private var livePinchPct: Double = 100.0
    @State private var suppressTapUntil: Date = .distantPast

    var body: some View {
        let maxAllowed = (wrapMode == "left" || wrapMode == "right") ? 65 : 100
        let refWidth = max(240, availableWidth ?? (localMeasuredWidth > 0 ? localMeasuredWidth : (UIScreen.main.bounds.width - 36)))
        let effectivePct: Double = isPinching
            ? livePinchPct
            : Double(min(maxAllowed, max(20, widthPercent)))
        let targetWidth: CGFloat? = fillContainerWidth
            ? nil
            : max(72, refWidth * CGFloat(effectivePct / 100.0))

        ZStack {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            } else {
                RoundedRectangle(cornerRadius: RunNoteRadii.card)
                    .fill(palette.bgInset)
                    .frame(height: 110)
            }

            if isPinching {
                Text("\(Int(livePinchPct.rounded()))%")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(palette.bgSurface.opacity(0.92), in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.accent.opacity(0.45), lineWidth: 1))
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(isPinching ? palette.accent : palette.borderSubtle, lineWidth: isPinching ? 1.5 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isPinching && Date() >= suppressTapUntil else { return }
            onTap()
        }
        .simultaneousGesture(
            MagnificationGesture(minimumScaleDelta: 0.01)
                .updating($activePinchScale) { val, state, _ in
                    guard onResizeChange != nil else { return }
                    state = val
                }
                .onChanged { val in
                    guard let onResizeChange else { return }
                    if !isPinching {
                        let maxAllowedD: Double = (wrapMode == "left" || wrapMode == "right") ? 65.0 : 100.0
                        isPinching = true
                        pinchStartPct = min(maxAllowedD, max(20.0, Double(widthPercent)))
                        livePinchPct = pinchStartPct
                    }
                    let nextDouble = NoteCodec.computePinchLinearImageResizeDouble(
                        startPct: pinchStartPct,
                        magnification: Double(val),
                        wrapMode: wrapMode
                    )
                    livePinchPct = nextDouble
                    let nextRounded = Int(nextDouble.rounded())
                    if nextRounded != widthPercent {
                        onResizeChange(nextRounded)
                    }
                }
                .onEnded { val in
                    guard let onResizeChange else { return }
                    let finalPct = NoteCodec.computePinchLinearImageResizePercent(
                        startPct: pinchStartPct,
                        magnification: Double(val),
                        wrapMode: wrapMode
                    )
                    livePinchPct = Double(finalPct)
                    isPinching = false
                    suppressTapUntil = Date().addingTimeInterval(0.25)
                    onResizeChange(finalPct)
                },
            including: onResizeChange != nil ? .all : .subviews
        )
        .onChange(of: activePinchScale == nil) { isIdle in
            if isIdle && isPinching {
                isPinching = false
                suppressTapUntil = Date().addingTimeInterval(0.25)
                onResizeChange?(Int(livePinchPct.rounded()))
            }
        }
        .frame(width: targetWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .measureContainerWidth(into: $localMeasuredWidth)
        .task(id: assetId) {
            let v = vault
            let loadedPayload: DecodedVaultImagePayload? = await Task.detached(priority: .userInitiated) {
                guard let (data, _) = try? v.getAssetBytes(assetId: assetId) else { return nil }
                return decodeVaultImagePayload(from: data, maxPixelSize: 2400)
            }.value
            guard let payload = loadedPayload else {
                uiImage = nil
                return
            }
            uiImage = payload.frames.first
            guard payload.isAnimatedGif else { return }
            var fIdx = 0
            while !Task.isCancelled {
                let waitNs = payload.delaysNs[fIdx % payload.delaysNs.count]
                try? await Task.sleep(nanoseconds: waitNs)
                guard !Task.isCancelled else { break }
                fIdx = (fIdx + 1) % payload.frames.count
                uiImage = payload.frames[fIdx]
            }
        }
    }
}

struct InlineEditableImageCard: View {
    let assetId: String
    let vault: VaultManager
    let ocrBusy: Bool
    var widthPercent: Int = 100
    var wrapMode: String = "none"
    var fillContainerWidth: Bool = false
    var availableWidth: CGFloat? = nil
    var canMoveUp: Bool = false
    var canMoveDown: Bool = false
    let onTapPreview: () -> Void
    let onTapOcr: () -> Void
    var onTapTableOcr: (() -> Void)? = nil
    let onTapRectify: () -> Void
    let onTapDelete: () -> Void
    var onResizeChange: ((Int) -> Void)? = nil
    var onWrapChange: ((String) -> Void)? = nil
    var onMoveUp: (() -> Void)? = nil
    var onMoveDown: (() -> Void)? = nil

    @Environment(\.runPalette) private var palette
    @State private var uiImage: UIImage?
    @State private var isAnimatedGif: Bool = false
    @GestureState private var activePinchScale: CGFloat? = nil
    @State private var isPinching: Bool = false
    @State private var pinchStartPct: Double = 100.0
    @State private var livePinchPct: Double = 100.0
    @State private var suppressTapUntil: Date = .distantPast

    var body: some View {
        let maxAllowed = (wrapMode == "left" || wrapMode == "right") ? 65 : 100
        let fullRefWidth = max(240, availableWidth ?? (UIScreen.main.bounds.width - 36))
        let effectivePct: Double = isPinching
            ? livePinchPct
            : Double(min(maxAllowed, max(20, widthPercent)))
        let targetWidth: CGFloat? = fillContainerWidth
            ? nil
            : max(72, fullRefWidth * CGFloat(effectivePct / 100.0))

        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                if let uiImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                } else {
                    RoundedRectangle(cornerRadius: RunNoteRadii.card)
                        .fill(palette.bgInset)
                        .frame(height: 112)
                        .overlay {
                            Text("图片")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textMuted)
                        }
                }

                VStack {
                    HStack {
                        Spacer()
                        Button(action: onTapDelete) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(palette.textPrimary)
                                .frame(width: 26, height: 26)
                                .background(palette.bgSurface.opacity(0.90), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                    }
                    Spacer()
                }

                if isPinching {
                    Text("\(Int(livePinchPct.rounded()))%")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(palette.bgSurface.opacity(0.92), in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.accent.opacity(0.45), lineWidth: 1))
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(palette.bgInset)
            .clipShape(RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                    .strokeBorder(isPinching ? palette.accent : palette.borderSubtle, lineWidth: isPinching ? 1.5 : 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                guard !isPinching && Date() >= suppressTapUntil else { return }
                onTapPreview()
            }
            .simultaneousGesture(
                MagnificationGesture(minimumScaleDelta: 0.01)
                    .updating($activePinchScale) { val, state, _ in
                        guard onResizeChange != nil else { return }
                        state = val
                    }
                    .onChanged { val in
                        guard let onResizeChange else { return }
                        if !isPinching {
                            let maxAllowedD: Double = (wrapMode == "left" || wrapMode == "right") ? 65.0 : 100.0
                            isPinching = true
                            pinchStartPct = min(maxAllowedD, max(20.0, Double(widthPercent)))
                            livePinchPct = pinchStartPct
                        }
                        let nextDouble = NoteCodec.computePinchLinearImageResizeDouble(
                            startPct: pinchStartPct,
                            magnification: Double(val),
                            wrapMode: wrapMode
                        )
                        livePinchPct = nextDouble
                        let nextRounded = Int(nextDouble.rounded())
                        if nextRounded != widthPercent {
                            onResizeChange(nextRounded)
                        }
                    }
                    .onEnded { val in
                        guard let onResizeChange else { return }
                        let finalPct = NoteCodec.computePinchLinearImageResizePercent(
                            startPct: pinchStartPct,
                            magnification: Double(val),
                            wrapMode: wrapMode
                        )
                        livePinchPct = Double(finalPct)
                        isPinching = false
                        suppressTapUntil = Date().addingTimeInterval(0.25)
                        onResizeChange(finalPct)
                    },
                including: onResizeChange != nil ? .all : .subviews
            )
            .onChange(of: activePinchScale == nil) { isIdle in
                if isIdle && isPinching {
                    isPinching = false
                    suppressTapUntil = Date().addingTimeInterval(0.25)
                    onResizeChange?(Int(livePinchPct.rounded()))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    if let onWrapChange {
                        ForEach([("none", "不环绕"), ("left", "左环绕"), ("right", "右环绕")], id: \.0) { key, lbl in
                            let active = (wrapMode == key)
                            Button {
                                onWrapChange(key)
                            } label: {
                                Text(lbl)
                                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                                    .foregroundStyle(active ? palette.accent : palette.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(active ? palette.accentSoft : palette.bgSurface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(active ? palette.accent : palette.borderSubtle, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let onMoveUp, canMoveUp {
                        Button(action: onMoveUp) {
                            Text("上移")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(palette.bgSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    if let onMoveDown, canMoveDown {
                        Button(action: onMoveDown) {
                            Text("下移")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(palette.bgSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    Button(action: onTapOcr) {
                        Text(ocrBusy ? "识别中" : "识图")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(palette.bgSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(ocrBusy)

                    if let onTapTableOcr, !isAnimatedGif {
                        Button(action: onTapTableOcr) {
                            Text("识表")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(palette.bgSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(ocrBusy)
                    }

                    if !isAnimatedGif {
                        Button(action: onTapRectify) {
                            Text("区域矫正")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(palette.bgSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(ocrBusy)
                    }
                }
            }
        }
        .frame(width: targetWidth, alignment: .leading)
        .frame(maxWidth: fillContainerWidth ? .infinity : nil, alignment: .leading)
        .task(id: assetId) {
            let v = vault
            let loadedPayload: DecodedVaultImagePayload? = await Task.detached(priority: .userInitiated) {
                guard let (data, _) = try? v.getAssetBytes(assetId: assetId) else { return nil }
                return decodeVaultImagePayload(from: data, maxPixelSize: 2048)
            }.value
            guard let payload = loadedPayload else {
                uiImage = nil
                isAnimatedGif = false
                return
            }
            uiImage = payload.frames.first
            isAnimatedGif = payload.isAnimatedGif
            guard payload.isAnimatedGif else { return }
            var fIdx = 0
            while !Task.isCancelled {
                let waitNs = payload.delaysNs[fIdx % payload.delaysNs.count]
                try? await Task.sleep(nanoseconds: waitNs)
                guard !Task.isCancelled else { break }
                fIdx = (fIdx + 1) % payload.frames.count
                uiImage = payload.frames[fIdx]
            }
        }
    }
}

struct InteractiveTableEditorSheet: View {
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @State private var colCount: Int = 3
    @State private var grid: [[String]] = [
        ["列 1", "列 2", "列 3"],
        ["", "", ""],
        ["", "", ""],
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Button("+行") {
                        grid.append(Array(repeating: "", count: colCount))
                    }
                    .font(.system(size: 13, weight: .medium))
                    Button("−行") {
                        if grid.count > 2 { grid.removeLast() }
                    }
                    .font(.system(size: 13))
                    .disabled(grid.count <= 2)
                    Button("+列") {
                        guard colCount < 8 else { return }
                        colCount += 1
                        for r in grid.indices {
                            grid[r].append(r == 0 ? "列 \(colCount)" : "")
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .disabled(colCount >= 8)
                    Button("−列") {
                        guard colCount > 1 else { return }
                        colCount -= 1
                        for r in grid.indices {
                            grid[r].removeLast()
                        }
                    }
                    .font(.system(size: 13))
                    .disabled(colCount <= 1)
                    Spacer()
                }
                .foregroundStyle(palette.accent)

                ScrollView([.horizontal, .vertical]) {
                    VStack(spacing: 6) {
                        ForEach(grid.indices, id: \.self) { r in
                            HStack(spacing: 6) {
                                ForEach(0..<colCount, id: \.self) { c in
                                    TextField(r == 0 ? "表头" : "", text: Binding(
                                        get: { c < grid[r].count ? grid[r][c] : "" },
                                        set: { val in
                                            if c < grid[r].count { grid[r][c] = val }
                                        }
                                    ))
                                    .textFieldStyle(.plain)
                                    .modifier(RunInputBoxModifier())
                                    .frame(width: 108)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("表格")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") {
                        let esc: (String) -> String = {
                            $0.replacingOccurrences(of: "\n", with: " ")
                                .trimmingCharacters(in: .whitespaces)
                                .replacingOccurrences(of: "|", with: "\\|")
                        }
                        let hdr = "| " + grid[0].map(esc).joined(separator: " | ") + " |"
                        let sep = "| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |"
                        let body = grid.dropFirst().map { "| " + $0.map(esc).joined(separator: " | ") + " |" }
                        onConfirm(([hdr, sep] + body).joined(separator: "\n"))
                        dismiss()
                    }
                }
            }
        }
    }
}

struct FullscreenAssetImageViewer: View {
    let assetId: String
    let vault: VaultManager
    var onRequestRectify: (() -> Void)? = nil
    let onToast: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var uiImage: UIImage?
    @State private var isAnimatedGif: Bool = false
    @State private var rawGifData: Data?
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
                                scale = min(max(0.5, lastScale * val), 4.5)
                            }
                            .onEnded { _ in
                                if scale < 1.0 {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        scale = 1.0
                                        offset = .zero
                                    }
                                    lastScale = 1.0
                                    lastOffset = .zero
                                } else {
                                    lastScale = scale
                                    if scale <= 1.02 {
                                        withAnimation(.easeOut(duration: 0.16)) {
                                            offset = .zero
                                        }
                                        lastOffset = .zero
                                    }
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

            HStack(spacing: 10) {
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
                    if let onRequestRectify, !isAnimatedGif {
                        Button {
                            dismiss()
                            onRequestRectify()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "crop")
                                Text("区域矫正")
                            }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(.white.opacity(0.18), in: Capsule())
                        }
                    }
                    Button {
                        saveImageToPhotos(fallbackImage: uiImage)
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                    Button {
                        if isAnimatedGif, let gifBytes = rawGifData {
                            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("runnote_\(assetId.prefix(8)).gif")
                            try? gifBytes.write(to: tmp, options: .atomic)
                            sharePayload = ActivityShareItem(items: [tmp])
                        } else {
                            sharePayload = ActivityShareItem(items: [uiImage])
                        }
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
            let loadedPayload: DecodedVaultImagePayload? = await Task.detached(priority: .userInitiated) {
                guard let (data, _) = try? v.getAssetBytes(assetId: assetId) else { return nil }
                return decodeVaultImagePayload(from: data, maxPixelSize: 4096)
            }.value
            guard let payload = loadedPayload else {
                uiImage = nil
                isAnimatedGif = false
                rawGifData = nil
                return
            }
            uiImage = payload.frames.first
            isAnimatedGif = payload.isAnimatedGif
            rawGifData = payload.isAnimatedGif ? payload.rawData : nil
            guard payload.isAnimatedGif else { return }
            var fIdx = 0
            while !Task.isCancelled {
                let waitNs = payload.delaysNs[fIdx % payload.delaysNs.count]
                try? await Task.sleep(nanoseconds: waitNs)
                guard !Task.isCancelled else { break }
                fIdx = (fIdx + 1) % payload.frames.count
                uiImage = payload.frames[fIdx]
            }
        }
    }

    private func saveImageToPhotos(fallbackImage: UIImage) {
        let aid = assetId
        let v = vault
        Task { @MainActor in
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                onToast("请在系统设置开启相册权限")
                return
            }
            let rawBytes: Data? = await Task.detached(priority: .userInitiated) {
                try? v.getAssetBytes(assetId: aid).0
            }.value
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    if let rawBytes, !rawBytes.isEmpty {
                        let req = PHAssetCreationRequest.forAsset()
                        req.addResource(with: .photo, data: rawBytes, options: nil)
                    } else {
                        PHAssetChangeRequest.creationRequestForAsset(from: fallbackImage)
                    }
                }
                onToast("已保存到相册")
            } catch {
                onToast("保存失败")
            }
        }
    }
}

// MARK: - Rich Markdown + GFM Pipe-Table Preview Pane

struct TextMarkdownPreviewPane: View {
    let markdown: String
    let embeds: [TextEmbedItem]
    var voiceClips: [VoiceClipData] = []
    var docAttachments: [DocAttachmentData] = []
    var videoAttachments: [VideoAttachmentItem] = []
    var readOnly: Bool = false
    var onUpdateDoc: ((DocAttachmentData) -> Void)? = nil
    var onUpdateVideo: ((VideoAttachmentItem) -> Void)? = nil
    var onOpenWikiLink: ((String) -> Void)? = nil
    var onResizeAsset: ((String, Int) -> Void)? = nil
    let vault: VaultManager
    let onPreviewAsset: (String) -> Void
    let onToggleTodoLine: (Int) -> Void

    @Environment(\.runPalette) private var palette
    @State private var previewWidth: CGFloat = 0

    private static let inlineAssetRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(asset://([A-Za-z0-9_-]+)\\)")
    private static let inlineVoiceRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(voice://([A-Za-z0-9_-]+)\\)")
    private static let inlineDocRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(doc://([A-Za-z0-9_-]+)\\)")
    private static let inlineVideoRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(video://([A-Za-z0-9_-]+)\\)")
    private static let tableDelimiterCellRegex = try? NSRegularExpression(pattern: "^:?-+:?$")

    private enum PreviewBlock: Identifiable {
        case singleLine(index: Int, raw: String)
        case wrappedImage(index: Int, assetId: String, widthPercent: Int, wrapMode: String, text: String)
        case table(startIndex: Int, headers: [String], alignments: [TextAlignment], rows: [[String]])

        var id: String {
            switch self {
            case .singleLine(let index, _): return "L-\(index)"
            case .wrappedImage(let index, _, _, _, _): return "W-\(index)"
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
                    case .wrappedImage(_, let aid, let wPct, let wrapMode, let text):
                        let frac = CGFloat(min(65, max(20, wPct))) / 100.0
                        let fullW = max(240, previewWidth > 0 ? previewWidth : (UIScreen.main.bounds.width - 36))
                        let resizeHook: ((Int) -> Void)? = (!readOnly && onResizeAsset != nil)
                            ? { nextW in onResizeAsset?(aid, nextW) }
                            : nil
                        HStack(alignment: .top, spacing: 12) {
                            if wrapMode == "left" {
                                InlineVaultImageView(
                                    assetId: aid,
                                    vault: vault,
                                    widthPercent: wPct,
                                    wrapMode: wrapMode,
                                    fillContainerWidth: true,
                                    availableWidth: fullW,
                                    onResizeChange: resizeHook
                                ) {
                                    onPreviewAsset(aid)
                                }
                                .frame(width: fullW * frac)
                                Text(renderMarkdownWithWikiLinks(text, accent: palette.accent))
                                    .font(.system(size: 16))
                                    .foregroundStyle(palette.textPrimary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Text(renderMarkdownWithWikiLinks(text, accent: palette.accent))
                                    .font(.system(size: 16))
                                    .foregroundStyle(palette.textPrimary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                InlineVaultImageView(
                                    assetId: aid,
                                    vault: vault,
                                    widthPercent: wPct,
                                    wrapMode: wrapMode,
                                    fillContainerWidth: true,
                                    availableWidth: fullW,
                                    onResizeChange: resizeHook
                                ) {
                                    onPreviewAsset(aid)
                                }
                                .frame(width: fullW * frac)
                            }
                        }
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
                    InlineVaultImageView(
                        assetId: item.assetId,
                        vault: vault,
                        availableWidth: previewWidth > 0 ? previewWidth : nil
                    ) {
                        onPreviewAsset(item.assetId)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .measureContainerWidth(into: $previewWidth)
        .environment(\.openURL, OpenURLAction { url in
            if let target = extractWikiLinkTargetFromURL(url), let onOpenWikiLink {
                onOpenWikiLink(target)
                return .handled
            }
            return .systemAction
        })
    }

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

            if i + 1 < lines.count, let imgObjs = extractImageMetas(in: trimmed), imgObjs.count == 1, stripInlineImages(from: trimmed).isEmpty {
                let only = imgObjs[0]
                let nextLine = lines[i + 1].trimmingCharacters(in: .whitespaces)
                if (only.wrapMode == "left" || only.wrapMode == "right"),
                   !nextLine.isEmpty,
                   !nextLine.hasPrefix("```"),
                   !isThematicBreak(nextLine),
                   extractImageMetas(in: nextLine)?.isEmpty != false {
                    result.append(.wrappedImage(index: i, assetId: only.assetId, widthPercent: only.widthPercent, wrapMode: only.wrapMode, text: nextLine))
                    i += 2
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
        let chars = Array(working)
        var i = 0
        var wikiDepth = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "|" {
                    current.append("|")
                } else {
                    current.append("\\")
                    current.append(next)
                }
                i += 2
                continue
            }
            if ch == "[" && i + 1 < chars.count && chars[i + 1] == "[" {
                wikiDepth += 1
                current.append("[[")
                i += 2
                continue
            }
            if ch == "]" && i + 1 < chars.count && chars[i + 1] == "]" && wikiDepth > 0 {
                wikiDepth -= 1
                current.append("]]")
                i += 2
                continue
            }
            if ch == "|" && wikiDepth == 0 {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                i += 1
                continue
            }
            current.append(ch)
            i += 1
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
                    Text(renderMarkdownWithWikiLinks(String(stripped.dropFirst(2)), accent: palette.accent))
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                } else if stripped.hasPrefix("## ") {
                    Text(renderMarkdownWithWikiLinks(String(stripped.dropFirst(3)), accent: palette.accent))
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                } else if stripped.hasPrefix("### ") {
                    Text(renderMarkdownWithWikiLinks(String(stripped.dropFirst(4)), accent: palette.accent))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                } else if stripped.hasPrefix("> ") {
                    HStack(spacing: 10) {
                        Capsule()
                            .fill(palette.accent)
                            .frame(width: 3)
                        Text(renderMarkdownWithWikiLinks(String(stripped.dropFirst(2)), accent: palette.accent))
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
                        Text(renderMarkdownWithWikiLinks(String(stripped.dropFirst(2)), accent: palette.accent))
                            .font(.system(size: 16))
                            .foregroundStyle(palette.textPrimary)
                    }
                } else {
                    Text(renderMarkdownWithWikiLinks(stripped, accent: palette.accent))
                        .font(.system(size: 16))
                        .foregroundStyle(palette.textPrimary)
                }
            }

            ForEach(Array( (extractImageMetas(in: trimmed) ?? []).enumerated() ), id: \.offset) { _, meta in
                let resizeHook: ((Int) -> Void)? = (!readOnly && onResizeAsset != nil)
                    ? { nextW in onResizeAsset?(meta.assetId, nextW) }
                    : nil
                InlineVaultImageView(
                    assetId: meta.assetId,
                    vault: vault,
                    widthPercent: meta.widthPercent,
                    wrapMode: meta.wrapMode,
                    availableWidth: previewWidth > 0 ? previewWidth : nil,
                    onResizeChange: resizeHook
                ) {
                    onPreviewAsset(meta.assetId)
                }
            }

            ForEach(extractVoiceIds(in: trimmed), id: \.self) { vid in
                if let vc = voiceClips.first(where: { $0.id == vid }) {
                    VoiceClipCardView(
                        clip: vc,
                        voiceConfig: VoiceConfig(),
                        vault: vault,
                        compact: true,
                        readOnly: true,
                        autoStartRecord: false,
                        onRemoveClip: nil,
                        onUpdateClip: { _, _ in },
                        onToast: { _ in }
                    )
                }
            }

            ForEach(extractDocIds(in: trimmed), id: \.self) { did in
                if let docItem = docAttachments.first(where: { $0.id == did }) {
                    InlineDocAttachmentCard(
                        doc: docItem,
                        vault: vault,
                        readOnly: readOnly || onUpdateDoc == nil,
                        onUpdateDoc: onUpdateDoc
                    )
                }
            }

            ForEach(extractVideoIds(in: trimmed), id: \.self) { vidId in
                if let videoItem = videoAttachments.first(where: { $0.id == vidId }) {
                    InlineVideoAttachmentCard(
                        video: videoItem,
                        vault: vault,
                        readOnly: readOnly || onUpdateVideo == nil,
                        onUpdateVideo: onUpdateVideo
                    )
                }
            }
        }
    }

    private func extractImageMetas(in line: String) -> [(assetId: String, widthPercent: Int, wrapMode: String)]? {
        guard let regex = Self.inlineAssetRegex else { return nil }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges >= 3 else { return nil }
            let rawAlt = ns.substring(with: m.range(at: 1))
            let aid = ns.substring(with: m.range(at: 2))
            let parsed = NoteCodec.parseImageAltMeta(rawAlt)
            return (aid, parsed.widthPercent, parsed.wrapMode)
        }
    }

    private func extractAssetIds(in line: String) -> [String] {
        guard let regex = Self.inlineAssetRegex else { return [] }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            m.numberOfRanges >= 3 ? ns.substring(with: m.range(at: 2)) : nil
        }
    }

    private func extractVoiceIds(in line: String) -> [String] {
        guard let regex = Self.inlineVoiceRegex else { return [] }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            m.numberOfRanges >= 3 ? ns.substring(with: m.range(at: 2)) : nil
        }
    }

    private func extractDocIds(in line: String) -> [String] {
        guard let regex = Self.inlineDocRegex else { return [] }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            m.numberOfRanges >= 3 ? ns.substring(with: m.range(at: 2)) : nil
        }
    }

    private func extractVideoIds(in line: String) -> [String] {
        guard let regex = Self.inlineVideoRegex else { return [] }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            m.numberOfRanges >= 3 ? ns.substring(with: m.range(at: 2)) : nil
        }
    }

    private func stripInlineImages(from line: String) -> String {
        var working = line
        if let regex = Self.inlineAssetRegex {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = regex.stringByReplacingMatches(in: working, range: range, withTemplate: "")
        }
        if let vRegex = Self.inlineVoiceRegex {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = vRegex.stringByReplacingMatches(in: working, range: range, withTemplate: "")
        }
        if let dRegex = Self.inlineDocRegex {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = dRegex.stringByReplacingMatches(in: working, range: range, withTemplate: "")
        }
        if let vidRegex = Self.inlineVideoRegex {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = vidRegex.stringByReplacingMatches(in: working, range: range, withTemplate: "")
        }
        return working.trimmingCharacters(in: .whitespaces)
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

                Text(renderMarkdownWithWikiLinks(rawText, accent: palette.accent))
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

// MARK: - Linked Diagrams Section (`关联图示 (N)`)

struct TextLinkedDiagramsSection: View {
    let diagrams: [LinkedDiagramEmbed]
    let vault: VaultManager
    let editable: Bool
    let onOpenDiagram: (String) -> Void
    let onRemoveDiagram: (LinkedDiagramEmbed) -> Void

    @Environment(\.runPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("关联图示 (\(diagrams.count))")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.textSecondary)

            ForEach(diagrams) { diag in
                LinkedDiagramCardRow(
                    diagram: diag,
                    vault: vault,
                    editable: editable,
                    onTap: { onOpenDiagram(diag.sourceNoteId) },
                    onRemove: { onRemoveDiagram(diag) }
                )
            }
        }
    }
}

private struct LinkedDiagramCardRow: View {
    let diagram: LinkedDiagramEmbed
    let vault: VaultManager
    let editable: Bool
    let onTap: () -> Void
    let onRemove: () -> Void

    @Environment(\.runPalette) private var palette
    @State private var thumb: UIImage?

    private var typeLabel: String {
        switch diagram.type {
        case "topology": return "网络拓扑"
        case "mindmap": return "思维导图"
        default: return "涂鸦画板"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onTap) {
                HStack(spacing: 10) {
                    Group {
                        if let thumb {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            ZStack {
                                palette.bgInset
                                Text(typeLabel)
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.textMuted)
                            }
                        }
                    }
                    .frame(width: 64, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(diagram.title.isEmpty ? typeLabel : diagram.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Text(typeLabel)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if editable {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textMuted)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
        .task(id: diagram.assetId) {
            guard !diagram.assetId.isEmpty else {
                thumb = nil
                return
            }
            let v = vault
            let aid = diagram.assetId
            thumb = await Task.detached(priority: .utility) {
                guard let (bytes, _) = try? v.getAssetBytes(assetId: aid) else { return nil }
                return downsampledUIImage(from: bytes, maxPixelSize: 480)
            }.value
        }
    }
}
