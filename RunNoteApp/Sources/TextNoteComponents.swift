import Foundation
import ImageIO
import Photos
import RunNoteCore
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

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
        draft.allowRectify
            && draft.multiZone == nil
            && currentSources.count == 1
            && !currentSources[0].isPdf
            && !ImageTranscoder.isGifBytes(currentSources[0].data)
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
            Button {
                saveVaultImageAssetToPhotos(assetId: assetId, vault: vault, fallbackImage: uiImage) { _ in }
            } label: {
                Label("保存图片", systemImage: "arrow.down.to.line")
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

struct MeasuredHeightPreferenceKey: PreferenceKey {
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

    func measureViewHeight(_ onHeight: @escaping (CGFloat) -> Void) -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(key: MeasuredHeightPreferenceKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(MeasuredHeightPreferenceKey.self) { next in
            if next > 0 {
                onHeight(next)
            }
        }
    }
}

private func wrapModeConciseLabel(_ wrapMode: String) -> String {
    switch wrapMode {
    case "left", "左环绕": return "左环绕"
    case "around", "四周环绕": return "四周环绕"
    case "right", "右环绕": return "右环绕"
    default: return "上下包裹"
    }
}

private final class AutoScrollDisplayLinkProxy: NSObject {
    weak var owner: InlineImageTouchOverlayView.TouchOverlayUIView?

    init(owner: InlineImageTouchOverlayView.TouchOverlayUIView) {
        self.owner = owner
    }

    @objc func tick() {
        owner?.handleAutoScrollTick()
    }
}

/// Transparent UIKit touch coordinator for inline note images & animated GIFs inside `ScrollView`:
/// - Unselected (`allow2DDrag == false`): 1-finger drags pass 100% natively to `UIScrollView` with zero delay or misfire; tap selects image
/// - Selected (`allow2DDrag == true`): 1-finger move `>= 12pt` in ANY 2D direction triggers live Word-style horizontal wrap reflow + vertical `±44pt` paragraph move + edge auto-scroll; second tap opens fullscreen preview
/// - Stationary 1-finger long-press (`0.50s`, `allowableMovement = 10`) triggers medium haptic + direct OCR (`识图`) anytime
/// - 2-finger `UIPinchGestureRecognizer` drives continuous linear 60fps resize anytime
private struct InlineImageTouchOverlayView: UIViewRepresentable {
    var referenceContainerWidth: CGFloat
    var currentWidthPercent: Int = 100
    var currentWrapMode: String = "none"
    var currentWrapXPct: Double? = nil
    var currentWrapYOffsetPt: Int? = nil
    var hostTextHeightPt: CGFloat = 0
    var precedingTextHeightPt: CGFloat = 0
    var trailingTextHeightPt: CGFloat = 0
    var allow2DDrag: Bool = false
    var dragActivationThresholdPt: CGFloat = 12.0
    var excludeTopTrailingCorner: Bool = false
    var onTap: () -> Void
    var onLongPress: (() -> Void)? = nil
    var onPinchBegan: (() -> Void)? = nil
    var onPinchChanged: ((Double) -> Void)? = nil
    var onPinchEnded: ((Double) -> Void)? = nil
    var onContinuousWrapDrag: ((ContinuousWrapPlacement, String?, Bool) -> Void)? = nil
    var onWrapDragChanged: ((String, CGSize) -> Void)? = nil
    var onLiveWrapCommit: ((String) -> Void)? = nil
    var onWrapDragEnded: ((String) -> Void)? = nil
    var onMoveVerticalStep: ((Int) -> Void)? = nil

    func makeUIView(context: Context) -> TouchOverlayUIView {
        let v = TouchOverlayUIView()
        v.backgroundColor = .clear
        v.isMultipleTouchEnabled = true
        applyCallbacks(to: v)
        return v
    }

    func updateUIView(_ uiView: TouchOverlayUIView, context: Context) {
        applyCallbacks(to: uiView)
    }

    private func applyCallbacks(to v: TouchOverlayUIView) {
        v.referenceContainerWidth = referenceContainerWidth
        v.currentWidthPercent = currentWidthPercent
        v.currentWrapMode = currentWrapMode
        v.currentWrapXPct = currentWrapXPct
        v.currentWrapYOffsetPt = currentWrapYOffsetPt
        v.hostTextHeightPt = hostTextHeightPt
        v.precedingTextHeightPt = precedingTextHeightPt
        v.trailingTextHeightPt = trailingTextHeightPt
        v.allow2DDrag = allow2DDrag
        v.dragActivationThresholdPt = max(6.0, dragActivationThresholdPt)
        v.excludeTopTrailingCorner = excludeTopTrailingCorner
        v.onTap = onTap
        v.onLongPress = onLongPress
        v.onPinchBegan = onPinchBegan
        v.onPinchChanged = onPinchChanged
        v.onPinchEnded = onPinchEnded
        v.onContinuousWrapDrag = onContinuousWrapDrag
        v.onWrapDragChanged = onWrapDragChanged
        v.onLiveWrapCommit = onLiveWrapCommit
        v.onWrapDragEnded = onWrapDragEnded
        v.onMoveVerticalStep = onMoveVerticalStep
    }

    final class TouchOverlayUIView: UIView, UIGestureRecognizerDelegate {
        var referenceContainerWidth: CGFloat = 320
        var currentWidthPercent: Int = 100
        var currentWrapMode: String = "none"
        var currentWrapXPct: Double? = nil
        var currentWrapYOffsetPt: Int? = nil
        var hostTextHeightPt: CGFloat = 0
        var precedingTextHeightPt: CGFloat = 0
        var trailingTextHeightPt: CGFloat = 0
        var allow2DDrag: Bool = false
        var dragActivationThresholdPt: CGFloat = 12.0
        var excludeTopTrailingCorner: Bool = false
        var onTap: (() -> Void)?
        var onLongPress: (() -> Void)?
        var onPinchBegan: (() -> Void)?
        var onPinchChanged: ((Double) -> Void)?
        var onPinchEnded: ((Double) -> Void)?
        var onContinuousWrapDrag: ((ContinuousWrapPlacement, String?, Bool) -> Void)?
        var onWrapDragChanged: ((String, CGSize) -> Void)?
        var onLiveWrapCommit: ((String) -> Void)?
        var onWrapDragEnded: ((String) -> Void)?
        var onMoveVerticalStep: ((Int) -> Void)?

        private var tapRecognizer: UITapGestureRecognizer!
        private var longPressRecognizer: UILongPressGestureRecognizer!
        private var pinchRecognizer: UIPinchGestureRecognizer!
        private var image2DPanRecognizer: UIPanGestureRecognizer!

        private var isPinching: Bool = false
        private var isDragging2D: Bool = false
        private var dragActivatedBeyondDeadzone: Bool = false
        private var dragMovedHorizontally: Bool = false
        private var activeDragWrapMode: String = "none"
        private var dragStartWinPt: CGPoint = .zero
        private var dragStartScrollY: CGFloat = 0
        private var dragStartRelX: Double = 0.5
        private var dragWasInitiallyWrapped: Bool = false
        private var dragEnteredWrapSource: String? = nil
        private var dragLockedWidthPct: Int = 45
        private var dragOriginLeftPt: Double = 0
        private var dragOriginTopPt: Double = 0
        private var dragLockedHostTextHeightPt: Double = 0
        private var lastContinuousPlacement: ContinuousWrapPlacement? = nil
        private var lastHapticBadge: String = ""
        private var anchorWinX: CGFloat = 0
        private var anchorWindowY: CGFloat = 0
        private var suppressTapUntil: CFTimeInterval = 0
        private var autoScrollLink: CADisplayLink?
        private var autoScrollVelocityPtsPerFrame: CGFloat = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            setupRecognizers()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            setupRecognizers()
        }

        deinit {
            autoScrollLink?.invalidate()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                stopAutoScroll()
            }
        }

        private var hasInteractive2DDrag: Bool {
            onContinuousWrapDrag != nil || onWrapDragChanged != nil || onLiveWrapCommit != nil || onMoveVerticalStep != nil
        }

        private func setupRecognizers() {
            image2DPanRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handleImage2DPan(_:)))
            image2DPanRecognizer.minimumNumberOfTouches = 1
            image2DPanRecognizer.maximumNumberOfTouches = 1
            image2DPanRecognizer.cancelsTouchesInView = true
            image2DPanRecognizer.delegate = self
            addGestureRecognizer(image2DPanRecognizer)

            longPressRecognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            longPressRecognizer.minimumPressDuration = 0.50
            longPressRecognizer.allowableMovement = 10
            longPressRecognizer.numberOfTouchesRequired = 1
            longPressRecognizer.cancelsTouchesInView = true
            longPressRecognizer.delegate = self
            addGestureRecognizer(longPressRecognizer)

            pinchRecognizer = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
            pinchRecognizer.cancelsTouchesInView = true
            pinchRecognizer.delegate = self
            addGestureRecognizer(pinchRecognizer)

            tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tapRecognizer.numberOfTapsRequired = 1
            tapRecognizer.numberOfTouchesRequired = 1
            tapRecognizer.cancelsTouchesInView = false
            tapRecognizer.delegate = self
            tapRecognizer.require(toFail: longPressRecognizer)
            tapRecognizer.require(toFail: image2DPanRecognizer)
            addGestureRecognizer(tapRecognizer)
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            guard bounds.contains(point) else { return false }
            if excludeTopTrailingCorner && point.x >= max(36, bounds.width - 38) && point.y <= 38 {
                return false
            }
            return true
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === image2DPanRecognizer {
                guard allow2DDrag,
                      hasInteractive2DDrag,
                      !isPinching,
                      longPressRecognizer.state != .began,
                      longPressRecognizer.state != .changed else {
                    return false
                }
                return true
            }
            if gestureRecognizer === longPressRecognizer {
                return onLongPress != nil && !isPinching && !isDragging2D
            }
            if gestureRecognizer === pinchRecognizer {
                return onPinchChanged != nil
            }
            if gestureRecognizer === tapRecognizer {
                return !isPinching && !isDragging2D && CACurrentMediaTime() >= suppressTapUntil
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer === image2DPanRecognizer,
               allow2DDrag,
               hasInteractive2DDrag,
               let svPan = enclosingVerticalScrollView()?.panGestureRecognizer,
               otherGestureRecognizer === svPan {
                return true
            }
            return false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if (gestureRecognizer === pinchRecognizer && otherGestureRecognizer === image2DPanRecognizer)
                || (gestureRecognizer === image2DPanRecognizer && otherGestureRecognizer === pinchRecognizer) {
                return true
            }
            return false
        }

        private func enclosingVerticalScrollView() -> UIScrollView? {
            var cur = superview
            while let v = cur {
                if let sv = v as? UIScrollView, (sv.alwaysBounceVertical || sv.bounds.height > 120) {
                    return sv
                }
                cur = v.superview
            }
            return nil
        }

        private func windowPoint(for recognizer: UIGestureRecognizer) -> CGPoint {
            if let win = window {
                return recognizer.location(in: win)
            }
            return recognizer.location(in: self)
        }

        private func computeCanvasRelativeX(windowPt: CGPoint) -> Double {
            let refW = max(160.0, referenceContainerWidth)
            if let sv = enclosingVerticalScrollView(), let win = window, sv.bounds.width > 0 {
                let svFrameInWin = sv.convert(sv.bounds, to: win)
                let effRefW = min(svFrameInWin.width, refW)
                let horizontalInset = max(0.0, (svFrameInWin.width - effRefW) * 0.5)
                let minX = svFrameInWin.minX + horizontalInset
                return min(1.0, max(0.0, Double((windowPt.x - minX) / max(1.0, effRefW))))
            }
            if let win = window, win.bounds.width > 0 {
                let effRefW = min(win.bounds.width, refW)
                let horizontalInset = max(0.0, (win.bounds.width - effRefW) * 0.5)
                return min(1.0, max(0.0, Double((windowPt.x - horizontalInset) / max(1.0, effRefW))))
            }
            let localX = image2DPanRecognizer.location(in: self).x
            return min(1.0, max(0.0, Double(localX / max(1.0, bounds.width))))
        }

        private func ensureAutoScrollDisplayLink() {
            guard autoScrollLink == nil else { return }
            let proxy = AutoScrollDisplayLinkProxy(owner: self)
            let link = CADisplayLink(target: proxy, selector: #selector(AutoScrollDisplayLinkProxy.tick))
            link.add(to: .main, forMode: .common)
            autoScrollLink = link
        }

        private func stopAutoScroll() {
            autoScrollVelocityPtsPerFrame = 0
            autoScrollLink?.invalidate()
            autoScrollLink = nil
        }

        private func updateEdgeAutoScroll(for recognizer: UIGestureRecognizer) {
            guard let sv = enclosingVerticalScrollView(), sv.bounds.height > 120 else {
                stopAutoScroll()
                return
            }
            let visibleY = recognizer.location(in: sv).y - sv.contentOffset.y
            let edgeZone: CGFloat = 54.0
            let maxSpeed: CGFloat = 7.5
            if visibleY < edgeZone {
                let ratio = max(0.15, min(1.0, (edgeZone - visibleY) / edgeZone))
                autoScrollVelocityPtsPerFrame = -maxSpeed * ratio
                ensureAutoScrollDisplayLink()
            } else if visibleY > sv.bounds.height - edgeZone {
                let ratio = max(0.15, min(1.0, (visibleY - (sv.bounds.height - edgeZone)) / edgeZone))
                autoScrollVelocityPtsPerFrame = maxSpeed * ratio
                ensureAutoScrollDisplayLink()
            } else {
                stopAutoScroll()
            }
        }

        fileprivate func handleAutoScrollTick() {
            guard isDragging2D, !isPinching,
                  abs(autoScrollVelocityPtsPerFrame) > 0.05,
                  let sv = enclosingVerticalScrollView() else {
                stopAutoScroll()
                return
            }
            let inset = sv.adjustedContentInset
            let minY = -inset.top
            let maxY = max(minY, sv.contentSize.height - sv.bounds.height + inset.bottom)
            let oldY = sv.contentOffset.y
            let nextY = min(maxY, max(minY, oldY + autoScrollVelocityPtsPerFrame))
            let delta = nextY - oldY
            guard abs(delta) > 0.1 else { return }
            sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: nextY), animated: false)
            anchorWindowY -= delta

            let curWinPt = windowPoint(for: image2DPanRecognizer)
            if handleContinuousDragFrameIfApplicable(winPt: curWinPt) {
                return
            }

            if let onMoveVerticalStep {
                let curWinY = curWinPt.y
                let dy = curWinY - anchorWindowY
                let stepThreshold: CGFloat = 44.0
                if dy <= -stepThreshold {
                    anchorWindowY = curWinY
                    UISelectionFeedbackGenerator().selectionChanged()
                    onMoveVerticalStep(-1)
                } else if dy >= stepThreshold {
                    anchorWindowY = curWinY
                    UISelectionFeedbackGenerator().selectionChanged()
                    onMoveVerticalStep(1)
                }
            }
        }

        private func handleContinuousDragFrameIfApplicable(winPt: CGPoint) -> Bool {
            guard let onContinuousWrapDrag, dragActivatedBeyondDeadzone else { return false }
            let safeW = max(180.0, Double(referenceContainerWidth))
            let curScrollY = enclosingVerticalScrollView()?.contentOffset.y ?? 0
            let totalDX = Double(winPt.x - dragStartWinPt.x)
            let totalDY = Double(winPt.y - dragStartWinPt.y) + Double(curScrollY - dragStartScrollY)

            var entrySourceToEmit: String? = nil
            if !dragWasInitiallyWrapped && dragEnteredWrapSource == nil {
                let hasPrev = precedingTextHeightPt > 4
                let hasNext = trailingTextHeightPt > 4
                if hasPrev && (totalDY < -10.0 || (!hasNext && abs(totalDX) >= Double(dragActivationThresholdPt))) {
                    let lockedW = currentWidthPercent > 65 ? 45 : min(65, max(20, currentWidthPercent))
                    dragLockedWidthPct = lockedW
                    let imgW = safeW * Double(lockedW) / 100.0
                    dragOriginLeftPt = dragStartRelX * max(0.0, safeW - imgW)
                    let shrinkRatio = currentWidthPercent > 65 ? (Double(lockedW) / Double(max(45, currentWidthPercent))) : 1.0
                    let estImgH = max(72.0, Double(bounds.height) * shrinkRatio)
                    dragOriginTopPt = (totalDY < -10.0)
                        ? max(0.0, Double(precedingTextHeightPt) - estImgH * 0.25)
                        : max(0.0, Double(precedingTextHeightPt) - estImgH)
                    let mergedH = Double(precedingTextHeightPt) + (hasNext ? Double(trailingTextHeightPt) : 0.0)
                    dragLockedHostTextHeightPt = max(48.0, mergedH)
                    dragEnteredWrapSource = "preceding"
                    entrySourceToEmit = "preceding"
                } else if hasNext && (totalDY > 10.0 || abs(totalDX) >= Double(dragActivationThresholdPt)) {
                    let lockedW = currentWidthPercent > 65 ? 45 : min(65, max(20, currentWidthPercent))
                    dragLockedWidthPct = lockedW
                    let imgW = safeW * Double(lockedW) / 100.0
                    dragOriginLeftPt = dragStartRelX * max(0.0, safeW - imgW)
                    dragOriginTopPt = 0.0
                    dragLockedHostTextHeightPt = max(48.0, Double(trailingTextHeightPt))
                    dragEnteredWrapSource = "trailing"
                    entrySourceToEmit = "trailing"
                }
            }

            guard dragWasInitiallyWrapped || dragEnteredWrapSource != nil else {
                return false
            }

            let propLeft = dragOriginLeftPt + totalDX
            let propTop = dragOriginTopPt + totalDY
            let placement = NoteCodec.computeContinuousWrapPlacement(
                proposedLeftPt: propLeft,
                proposedTopPt: propTop,
                currentWidthPercent: dragLockedWidthPct,
                imageHeightPt: max(72.0, Double(bounds.height)),
                containerWidthPt: safeW,
                hostTextHeightPt: dragLockedHostTextHeightPt
            )
            lastContinuousPlacement = placement
            if placement.badgeLabel != lastHapticBadge {
                if !lastHapticBadge.isEmpty {
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                lastHapticBadge = placement.badgeLabel
            }
            let visualOffset: CGSize
            if placement.isWrapped {
                visualOffset = .zero
            } else if placement.exitEdge == "top" {
                visualOffset = CGSize(width: 0, height: max(-18.0, propTop * 0.25))
            } else {
                visualOffset = CGSize(width: 0, height: min(18.0, (propTop - dragLockedHostTextHeightPt) * 0.25))
            }
            onWrapDragChanged?(placement.badgeLabel, visualOffset)
            onContinuousWrapDrag(placement, entrySourceToEmit, false)
            return true
        }

        @objc private func handleImage2DPan(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began:
                guard allow2DDrag, !isPinching else { return }
                isDragging2D = true
                dragActivatedBeyondDeadzone = false
                let winPt = windowPoint(for: recognizer)
                dragStartWinPt = winPt
                dragStartScrollY = enclosingVerticalScrollView()?.contentOffset.y ?? 0
                dragStartRelX = computeCanvasRelativeX(windowPt: winPt)
                anchorWinX = winPt.x
                anchorWindowY = winPt.y
                activeDragWrapMode = (currentWrapMode == "left" || currentWrapMode == "right") ? currentWrapMode : "none"
                dragMovedHorizontally = false
                lastContinuousPlacement = nil

                let safeW = max(180.0, Double(referenceContainerWidth))
                let isWrappedNow = (currentWrapMode == "left" || currentWrapMode == "right") && hostTextHeightPt > 4
                dragWasInitiallyWrapped = isWrappedNow
                dragEnteredWrapSource = nil
                if isWrappedNow {
                    let lockedW = currentWidthPercent > 65 ? 45 : min(65, max(20, currentWidthPercent))
                    dragLockedWidthPct = lockedW
                    let maxLeftPct = Double(max(0, 100 - lockedW))
                    let initXPct = min(maxLeftPct, max(0.0, currentWrapXPct ?? (currentWrapMode == "right" ? maxLeftPct : 0.0)))
                    dragOriginLeftPt = (initXPct / 100.0) * safeW
                    dragOriginTopPt = Double(max(0, currentWrapYOffsetPt ?? 0))
                    dragLockedHostTextHeightPt = max(48.0, Double(hostTextHeightPt))
                    lastHapticBadge = ""
                } else {
                    dragLockedWidthPct = currentWidthPercent
                    dragOriginLeftPt = 0
                    dragOriginTopPt = 0
                    dragLockedHostTextHeightPt = 0
                    lastHapticBadge = "上下包裹"
                }
            case .changed:
                guard isDragging2D, !isPinching else { return }
                let winPt = windowPoint(for: recognizer)
                if !dragActivatedBeyondDeadzone {
                    let dist = hypot(winPt.x - dragStartWinPt.x, winPt.y - dragStartWinPt.y)
                    guard dist >= dragActivationThresholdPt else { return }
                    dragActivatedBeyondDeadzone = true
                    suppressTapUntil = CACurrentMediaTime() + 0.25
                    anchorWinX = winPt.x
                    anchorWindowY = winPt.y
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }

                if handleContinuousDragFrameIfApplicable(winPt: winPt) {
                    updateEdgeAutoScroll(for: recognizer)
                    return
                }

                if !dragMovedHorizontally && abs(winPt.x - dragStartWinPt.x) >= dragActivationThresholdPt {
                    dragMovedHorizontally = true
                }
                if dragMovedHorizontally && (onWrapDragChanged != nil || onLiveWrapCommit != nil) {
                    let relX = computeCanvasRelativeX(windowPt: winPt)
                    let nextMode = NoteCodec.resolveImageDragWrapModeWithHysteresis(
                        relativeX: relX,
                        currentWrap: activeDragWrapMode
                    )
                    if nextMode != activeDragWrapMode {
                        activeDragWrapMode = nextMode
                        anchorWinX = winPt.x
                        UISelectionFeedbackGenerator().selectionChanged()
                        onLiveWrapCommit?(nextMode)
                    }
                }

                let stepThreshold: CGFloat = 44.0
                let dy = winPt.y - anchorWindowY
                if dy <= -stepThreshold {
                    anchorWindowY = winPt.y
                    if let onMoveVerticalStep {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onMoveVerticalStep(-1)
                    }
                } else if dy >= stepThreshold {
                    anchorWindowY = winPt.y
                    if let onMoveVerticalStep {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onMoveVerticalStep(1)
                    }
                }

                let dampedX = max(-14.0, min(14.0, (winPt.x - anchorWinX) * 0.22))
                let dampedY = max(-14.0, min(14.0, (winPt.y - anchorWindowY) * 0.22))
                onWrapDragChanged?(activeDragWrapMode, CGSize(width: dampedX, height: dampedY))
                updateEdgeAutoScroll(for: recognizer)
            case .ended:
                guard isDragging2D else { return }
                stopAutoScroll()
                let finalMode = activeDragWrapMode
                let didActivate = dragActivatedBeyondDeadzone
                let didDragHorizontally = dragMovedHorizontally
                let finalContinuous = lastContinuousPlacement
                isDragging2D = false
                dragActivatedBeyondDeadzone = false
                dragMovedHorizontally = false
                lastContinuousPlacement = nil
                if didActivate {
                    suppressTapUntil = CACurrentMediaTime() + 0.25
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if let onContinuousWrapDrag, let finalContinuous {
                        onWrapDragChanged?("", .zero)
                        onContinuousWrapDrag(finalContinuous, nil, true)
                    } else if didDragHorizontally {
                        onWrapDragEnded?(finalMode)
                    } else {
                        onWrapDragChanged?("", .zero)
                    }
                } else {
                    onWrapDragChanged?("", .zero)
                    onTap?()
                }
            case .cancelled, .failed:
                stopAutoScroll()
                let finalContinuous = lastContinuousPlacement
                isDragging2D = false
                dragActivatedBeyondDeadzone = false
                dragMovedHorizontally = false
                lastContinuousPlacement = nil
                suppressTapUntil = CACurrentMediaTime() + 0.25
                onWrapDragChanged?("", .zero)
                if let onContinuousWrapDrag, let finalContinuous {
                    let safeCommit: ContinuousWrapPlacement
                    if finalContinuous.isWrapped {
                        safeCommit = finalContinuous
                    } else {
                        safeCommit = NoteCodec.computeContinuousWrapPlacement(
                            proposedLeftPt: dragOriginLeftPt,
                            proposedTopPt: max(0.0, min(dragLockedHostTextHeightPt, dragOriginTopPt)),
                            currentWidthPercent: dragLockedWidthPct,
                            imageHeightPt: max(72.0, Double(bounds.height)),
                            containerWidthPt: max(180.0, Double(referenceContainerWidth)),
                            hostTextHeightPt: dragLockedHostTextHeightPt
                        )
                    }
                    onContinuousWrapDrag(safeCommit, nil, true)
                }
            default:
                break
            }
        }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, !isPinching, !isDragging2D, let onLongPress else {
                return
            }
            suppressTapUntil = CACurrentMediaTime() + 0.40
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onLongPress()
        }

        @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .began:
                guard onPinchChanged != nil else { return }
                if isDragging2D {
                    stopAutoScroll()
                    isDragging2D = false
                    dragMovedHorizontally = false
                    onWrapDragChanged?("", .zero)
                }
                isPinching = true
                suppressTapUntil = CACurrentMediaTime() + 0.30
                onPinchBegan?()
                onPinchChanged?(Double(recognizer.scale))
            case .changed:
                guard isPinching else { return }
                onPinchChanged?(Double(recognizer.scale))
            case .ended, .cancelled, .failed:
                guard isPinching else { return }
                let finalScale = Double(recognizer.scale)
                isPinching = false
                suppressTapUntil = CACurrentMediaTime() + 0.30
                onPinchEnded?(finalScale)
            default:
                break
            }
        }

        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  !isPinching,
                  !isDragging2D,
                  CACurrentMediaTime() >= suppressTapUntil else {
                return
            }
            onTap?()
        }
    }
}

struct InlineVaultImageView: View {
    let assetId: String
    let vault: VaultManager
    var widthPercent: Int = 100
    var wrapMode: String = "none"
    var wrapXPct: Double? = nil
    var wrapYOffsetPt: Int? = nil
    var hostTextHeightPt: CGFloat = 0
    var precedingTextHeightPt: CGFloat = 0
    var trailingTextHeightPt: CGFloat = 0
    var fillContainerWidth: Bool = false
    var availableWidth: CGFloat? = nil
    var ocrBusy: Bool = false
    var isSelected: Bool = false
    var readOnly: Bool = false
    var onSelect: (() -> Void)? = nil
    var onResizeChange: ((Int) -> Void)? = nil
    var onLivePinchPctChange: ((Double?) -> Void)? = nil
    var onContinuousWrapDrag: ((ContinuousWrapPlacement, String?, Bool) -> Void)? = nil
    var onWrapChange: ((String) -> Void)? = nil
    var onMoveVerticalStep: ((Int) -> Void)? = nil
    var onLongPressOcr: (() -> Void)? = nil
    let onTap: () -> Void
    @Environment(\.runPalette) private var palette
    @State private var uiImage: UIImage?
    @State private var localMeasuredWidth: CGFloat = 0
    @State private var isPinching: Bool = false
    @State private var pinchStartPct: Double = 100.0
    @State private var livePinchPct: Double = 100.0
    @State private var dragPreviewWrap: String? = nil
    @State private var dragVisualOffset: CGSize = .zero

    var body: some View {
        let maxAllowed = (wrapMode == "left" || wrapMode == "right") ? 65 : 100
        let fallbackW = min(RunNoteAdaptiveLayout.maxReadingWidth, max(240, UIScreen.main.bounds.width - 36))
        let refWidth = max(240, availableWidth ?? (localMeasuredWidth > 0 ? localMeasuredWidth : fallbackW))
        let effectivePct: Double = isPinching
            ? livePinchPct
            : Double(min(maxAllowed, max(20, widthPercent)))
        let targetWidth: CGFloat? = fillContainerWidth
            ? nil
            : max(72, refWidth * CGFloat(effectivePct / 100.0))
        let rowAlignment: Alignment = fillContainerWidth
            ? .leading
            : (wrapMode == "left" ? .leading : (wrapMode == "right" ? .trailing : .center))
        let effectiveReadOnly = readOnly || (onSelect == nil && onContinuousWrapDrag == nil && onWrapChange == nil && onMoveVerticalStep == nil)
        let policy = NoteCodec.resolveInlineImageInteractionPolicy(isSelected: isSelected, readOnly: effectiveReadOnly)
        let isDragging = dragPreviewWrap != nil
        let isInteracting = isPinching || isDragging
        let showAccentRing = isSelected || isInteracting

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

            InlineImageTouchOverlayView(
                referenceContainerWidth: refWidth,
                currentWidthPercent: widthPercent,
                currentWrapMode: wrapMode,
                currentWrapXPct: wrapXPct,
                currentWrapYOffsetPt: wrapYOffsetPt,
                hostTextHeightPt: hostTextHeightPt,
                precedingTextHeightPt: precedingTextHeightPt,
                trailingTextHeightPt: trailingTextHeightPt,
                allow2DDrag: policy.allow2DDrag,
                dragActivationThresholdPt: CGFloat(policy.dragActivationThresholdPt),
                excludeTopTrailingCorner: false,
                onTap: {
                    if policy.tapAction == .select, let onSelect {
                        UISelectionFeedbackGenerator().selectionChanged()
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        onSelect()
                    } else {
                        onTap()
                    }
                },
                onLongPress: (onLongPressOcr != nil && !ocrBusy) ? {
                    onLongPressOcr?()
                } : nil,
                onPinchBegan: onResizeChange != nil ? {
                    let maxAllowedD: Double = (wrapMode == "left" || wrapMode == "right") ? 65.0 : 100.0
                    isPinching = true
                    pinchStartPct = min(maxAllowedD, max(20.0, Double(widthPercent)))
                    livePinchPct = pinchStartPct
                    onLivePinchPctChange?(pinchStartPct)
                } : nil,
                onPinchChanged: onResizeChange != nil ? { mag in
                    let nextDouble = NoteCodec.computePinchLinearImageResizeDouble(
                        startPct: pinchStartPct,
                        magnification: mag,
                        wrapMode: wrapMode
                    )
                    livePinchPct = nextDouble
                    onLivePinchPctChange?(nextDouble)
                } : nil,
                onPinchEnded: onResizeChange != nil ? { mag in
                    let finalPct = NoteCodec.computePinchLinearImageResizePercent(
                        startPct: pinchStartPct,
                        magnification: mag,
                        wrapMode: wrapMode
                    )
                    livePinchPct = Double(finalPct)
                    onResizeChange?(finalPct)
                    onLivePinchPctChange?(nil)
                    isPinching = false
                } : nil,
                onContinuousWrapDrag: onContinuousWrapDrag,
                onWrapDragChanged: (onContinuousWrapDrag != nil || onWrapChange != nil || onMoveVerticalStep != nil) ? { candidateMode, offset in
                    if candidateMode.isEmpty {
                        dragPreviewWrap = nil
                        dragVisualOffset = .zero
                    } else {
                        dragPreviewWrap = candidateMode
                        dragVisualOffset = offset
                    }
                } : nil,
                onLiveWrapCommit: onWrapChange != nil ? { liveMode in
                    onWrapChange?(liveMode)
                } : nil,
                onWrapDragEnded: (onWrapChange != nil || onMoveVerticalStep != nil) ? { finalMode in
                    dragPreviewWrap = nil
                    dragVisualOffset = .zero
                    onWrapChange?(finalMode)
                } : nil,
                onMoveVerticalStep: onMoveVerticalStep
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if ocrBusy {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.75)
                    Text("识别中")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(palette.bgSurface.opacity(0.94), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.accent.opacity(0.45), lineWidth: 1))
                .allowsHitTesting(false)
            } else if let previewWrap = dragPreviewWrap {
                Text(wrapModeConciseLabel(previewWrap))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(palette.bgSurface.opacity(0.94), in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.accent.opacity(0.55), lineWidth: 1))
                    .allowsHitTesting(false)
            } else if isPinching {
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
                .strokeBorder(showAccentRing ? palette.accent : palette.borderSubtle, lineWidth: isInteracting ? 2.0 : (isSelected ? 1.5 : 1.0))
        )
        .scaleEffect(isDragging ? 1.02 : 1.0)
        .offset(dragVisualOffset)
        .frame(width: targetWidth, alignment: rowAlignment)
        .frame(maxWidth: .infinity, alignment: rowAlignment)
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
    var wrapXPct: Double? = nil
    var wrapYOffsetPt: Int? = nil
    var hostTextHeightPt: CGFloat = 0
    var precedingTextHeightPt: CGFloat = 0
    var trailingTextHeightPt: CGFloat = 0
    var fillContainerWidth: Bool = false
    var availableWidth: CGFloat? = nil
    var isSelected: Bool = false
    var canMoveUp: Bool = false
    var canMoveDown: Bool = false
    var onSelect: (() -> Void)? = nil
    let onTapPreview: () -> Void
    let onTapOcr: () -> Void
    var onTapTableOcr: (() -> Void)? = nil
    var onTapRectify: (() -> Void)? = nil
    let onTapDelete: () -> Void
    var onResizeChange: ((Int) -> Void)? = nil
    var onLivePinchPctChange: ((Double?) -> Void)? = nil
    var onContinuousWrapDrag: ((ContinuousWrapPlacement, String?, Bool) -> Void)? = nil
    var onWrapChange: ((String) -> Void)? = nil
    var onMoveUp: (() -> Void)? = nil
    var onMoveDown: (() -> Void)? = nil

    @Environment(\.runPalette) private var palette
    @State private var uiImage: UIImage?
    @State private var isPinching: Bool = false
    @State private var pinchStartPct: Double = 100.0
    @State private var livePinchPct: Double = 100.0
    @State private var dragPreviewWrap: String? = nil
    @State private var dragVisualOffset: CGSize = .zero

    var body: some View {
        let maxAllowed = (wrapMode == "left" || wrapMode == "right") ? 65 : 100
        let fallbackW = min(RunNoteAdaptiveLayout.maxReadingWidth, max(240, UIScreen.main.bounds.width - 36))
        let fullRefWidth = max(240, availableWidth ?? fallbackW)
        let effectivePct: Double = isPinching
            ? livePinchPct
            : Double(min(maxAllowed, max(20, widthPercent)))
        let targetWidth: CGFloat? = fillContainerWidth
            ? nil
            : max(72, fullRefWidth * CGFloat(effectivePct / 100.0))
        let rowAlignment: Alignment = fillContainerWidth
            ? .leading
            : (wrapMode == "left" ? .leading : (wrapMode == "right" ? .trailing : .center))
        let policy = NoteCodec.resolveInlineImageInteractionPolicy(isSelected: isSelected, readOnly: false)
        let hasDragSupport = (onContinuousWrapDrag != nil || onWrapChange != nil || onMoveUp != nil || onMoveDown != nil)
        let isDragging = dragPreviewWrap != nil
        let isInteracting = isPinching || isDragging
        let showAccentRing = isSelected || isInteracting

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

            InlineImageTouchOverlayView(
                referenceContainerWidth: fullRefWidth,
                currentWidthPercent: widthPercent,
                currentWrapMode: wrapMode,
                currentWrapXPct: wrapXPct,
                currentWrapYOffsetPt: wrapYOffsetPt,
                hostTextHeightPt: hostTextHeightPt,
                precedingTextHeightPt: precedingTextHeightPt,
                trailingTextHeightPt: trailingTextHeightPt,
                allow2DDrag: policy.allow2DDrag && hasDragSupport,
                dragActivationThresholdPt: CGFloat(policy.dragActivationThresholdPt),
                excludeTopTrailingCorner: policy.showDeleteButton,
                onTap: {
                    if policy.tapAction == .select, let onSelect {
                        UISelectionFeedbackGenerator().selectionChanged()
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        onSelect()
                    } else {
                        onTapPreview()
                    }
                },
                onLongPress: !ocrBusy ? {
                    onTapOcr()
                } : nil,
                onPinchBegan: onResizeChange != nil ? {
                    let maxAllowedD: Double = (wrapMode == "left" || wrapMode == "right") ? 65.0 : 100.0
                    isPinching = true
                    pinchStartPct = min(maxAllowedD, max(20.0, Double(widthPercent)))
                    livePinchPct = pinchStartPct
                    onLivePinchPctChange?(pinchStartPct)
                } : nil,
                onPinchChanged: onResizeChange != nil ? { mag in
                    let nextDouble = NoteCodec.computePinchLinearImageResizeDouble(
                        startPct: pinchStartPct,
                        magnification: mag,
                        wrapMode: wrapMode
                    )
                    livePinchPct = nextDouble
                    onLivePinchPctChange?(nextDouble)
                } : nil,
                onPinchEnded: onResizeChange != nil ? { mag in
                    let finalPct = NoteCodec.computePinchLinearImageResizePercent(
                        startPct: pinchStartPct,
                        magnification: mag,
                        wrapMode: wrapMode
                    )
                    livePinchPct = Double(finalPct)
                    onResizeChange?(finalPct)
                    onLivePinchPctChange?(nil)
                    isPinching = false
                } : nil,
                onContinuousWrapDrag: onContinuousWrapDrag,
                onWrapDragChanged: hasDragSupport ? { candidateMode, offset in
                    if candidateMode.isEmpty {
                        dragPreviewWrap = nil
                        dragVisualOffset = .zero
                    } else {
                        dragPreviewWrap = candidateMode
                        dragVisualOffset = offset
                    }
                } : nil,
                onLiveWrapCommit: onWrapChange != nil ? { liveMode in
                    onWrapChange?(liveMode)
                } : nil,
                onWrapDragEnded: hasDragSupport ? { finalMode in
                    dragPreviewWrap = nil
                    dragVisualOffset = .zero
                    onWrapChange?(finalMode)
                } : nil,
                onMoveVerticalStep: (onMoveUp != nil || onMoveDown != nil) ? { dir in
                    if dir < 0 {
                        if canMoveUp { onMoveUp?() }
                    } else if dir > 0 {
                        if canMoveDown { onMoveDown?() }
                    }
                } : nil
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if policy.showDeleteButton {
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
            }

            if ocrBusy {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.75)
                    Text("识别中")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(palette.bgSurface.opacity(0.94), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.accent.opacity(0.45), lineWidth: 1))
                .allowsHitTesting(false)
            } else if let previewWrap = dragPreviewWrap {
                Text(wrapModeConciseLabel(previewWrap))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(palette.bgSurface.opacity(0.94), in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.accent.opacity(0.55), lineWidth: 1))
                    .allowsHitTesting(false)
            } else if isPinching {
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
                .strokeBorder(showAccentRing ? palette.accent : palette.borderSubtle, lineWidth: isInteracting ? 2.0 : (isSelected ? 1.5 : 1.0))
        )
        .scaleEffect(isDragging ? 1.02 : 1.0)
        .offset(dragVisualOffset)
        .frame(width: targetWidth, alignment: rowAlignment)
        .frame(maxWidth: .infinity, alignment: rowAlignment)
        .task(id: assetId) {
            let v = vault
            let loadedPayload: DecodedVaultImagePayload? = await Task.detached(priority: .userInitiated) {
                guard let (data, _) = try? v.getAssetBytes(assetId: assetId) else { return nil }
                return decodeVaultImagePayload(from: data, maxPixelSize: 2048)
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

private func saveVaultImageAssetToPhotos(
    assetId: String,
    vault: VaultManager,
    fallbackImage: UIImage?,
    onResult: @escaping (String) -> Void
) {
    Task { @MainActor in
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            onResult("请在系统设置开启相册权限")
            return
        }
        let fetched: (Data, String)? = await Task.detached(priority: .userInitiated) {
            try? vault.getAssetBytes(assetId: assetId)
        }.value
        do {
            try await PHPhotoLibrary.shared().performChanges {
                if let (rawBytes, declaredMime) = fetched, !rawBytes.isEmpty {
                    let (_, ext) = ImageTranscoder.sniffMimeAndExt(bytes: rawBytes, declaredMime: declaredMime)
                    let req = PHAssetCreationRequest.forAsset()
                    let opts = PHAssetResourceCreationOptions()
                    opts.originalFilename = "runnote_\(assetId.prefix(8)).\(ext)"
                    req.addResource(with: .photo, data: rawBytes, options: opts)
                } else if let fallbackImage {
                    PHAssetChangeRequest.creationRequestForAsset(from: fallbackImage)
                }
            }
            onResult("已保存到相册")
        } catch {
            onResult("保存失败")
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
    @State private var rawAssetBytes: Data?
    @State private var rawAssetMime: String = ""
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var stageSize: CGSize = .zero
    @State private var pendingSingleTapTask: Task<Void, Never>?
    @State private var sharePayload: ActivityShareItem?

    var body: some View {
        GeometryReader { geo in
            let currentStageSize = geo.size
            ZStack(alignment: .topTrailing) {
                Color(hex: 0x081418, alpha: 0.94)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        scheduleSingleTapDismiss()
                    }

                if let uiImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .offset(offset)
                        .frame(width: currentStageSize.width, height: currentStageSize.height)
                        .contentShape(Rectangle())
                        .gesture(
                            MagnificationGesture()
                                .onChanged { val in
                                    cancelPendingSingleTap()
                                    let next = min(max(0.5, lastScale * val), 5.0)
                                    scale = next
                                    let clamped = PreviewTransformMath.clampOffset(
                                        rawX: Double(lastOffset.width),
                                        rawY: Double(lastOffset.height),
                                        targetScale: Double(next),
                                        stageWidth: Double(currentStageSize.width),
                                        stageHeight: Double(currentStageSize.height)
                                    )
                                    offset = CGSize(width: clamped.x, height: clamped.y)
                                }
                                .onEnded { _ in
                                    if scale <= 1.02 {
                                        withAnimation(.easeOut(duration: 0.16)) {
                                            scale = 1.0
                                            offset = .zero
                                        }
                                        lastScale = 1.0
                                        lastOffset = .zero
                                    } else {
                                        let clamped = PreviewTransformMath.clampOffset(
                                            rawX: Double(offset.width),
                                            rawY: Double(offset.height),
                                            targetScale: Double(scale),
                                            stageWidth: Double(currentStageSize.width),
                                            stageHeight: Double(currentStageSize.height)
                                        )
                                        withAnimation(.easeOut(duration: 0.16)) {
                                            offset = CGSize(width: clamped.x, height: clamped.y)
                                        }
                                        lastScale = scale
                                        lastOffset = CGSize(width: clamped.x, height: clamped.y)
                                    }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture()
                                .onChanged { value in
                                    guard scale > 1.02 else { return }
                                    cancelPendingSingleTap()
                                    let clamped = PreviewTransformMath.clampOffset(
                                        rawX: Double(lastOffset.width + value.translation.width),
                                        rawY: Double(lastOffset.height + value.translation.height),
                                        targetScale: Double(scale),
                                        stageWidth: Double(currentStageSize.width),
                                        stageHeight: Double(currentStageSize.height)
                                    )
                                    offset = CGSize(width: clamped.x, height: clamped.y)
                                }
                                .onEnded { _ in
                                    lastOffset = offset
                                }
                        )
                        .simultaneousGesture(
                            TapGesture(count: 2)
                                .onEnded {
                                    cancelPendingSingleTap()
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        if scale > 1.08 {
                                            scale = 1.0
                                            lastScale = 1.0
                                            offset = .zero
                                            lastOffset = .zero
                                        } else {
                                            scale = 2.4
                                            lastScale = 2.4
                                            offset = .zero
                                            lastOffset = .zero
                                        }
                                    }
                                }
                        )
                        .simultaneousGesture(
                            TapGesture(count: 1)
                                .onEnded {
                                    scheduleSingleTapDismiss()
                                }
                        )
                }

                if let uiImage {
                    HStack(spacing: 6) {
                        if let onRequestRectify, !isAnimatedGif {
                            Button {
                                cancelPendingSingleTap()
                                dismiss()
                                onRequestRectify()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "crop")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("区域矫正")
                                        .font(.system(size: 13, weight: .medium))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .frame(height: 36)
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            cancelPendingSingleTap()
                            saveImageToPhotos(fallbackImage: uiImage)
                        } label: {
                            Image(systemName: "arrow.down.to.line")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("下载")

                        Button {
                            cancelPendingSingleTap()
                            shareCurrentMedia(fallbackImage: uiImage)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("分享")
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(hex: 0x10252A, alpha: 0.74), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color(hex: 0x9EE4E4, alpha: 0.24), lineWidth: 1)
                    )
                    .padding(.top, 14)
                    .padding(.trailing, 16)
                }
            }
            .onAppear { stageSize = currentStageSize }
            .onChange(of: currentStageSize) { nextSize in
                stageSize = nextSize
                if scale > 1.02 {
                    let clamped = PreviewTransformMath.clampOffset(
                        rawX: Double(offset.width),
                        rawY: Double(offset.height),
                        targetScale: Double(scale),
                        stageWidth: Double(nextSize.width),
                        stageHeight: Double(nextSize.height)
                    )
                    offset = CGSize(width: clamped.x, height: clamped.y)
                    lastOffset = offset
                }
            }
        }
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(items: payload.items)
        }
        .onDisappear {
            cancelPendingSingleTap()
        }
        .task(id: assetId) {
            let v = vault
            let loaded: (DecodedVaultImagePayload, String)? = await Task.detached(priority: .userInitiated) {
                guard let (data, mime) = try? v.getAssetBytes(assetId: assetId),
                      let payload = decodeVaultImagePayload(from: data, maxPixelSize: 4096) else {
                    return nil
                }
                return (payload, mime)
            }.value
            guard let (payload, mime) = loaded else {
                uiImage = nil
                isAnimatedGif = false
                rawAssetBytes = nil
                rawAssetMime = ""
                return
            }
            uiImage = payload.frames.first
            isAnimatedGif = payload.isAnimatedGif
            rawAssetBytes = payload.rawData
            rawAssetMime = mime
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

    private func cancelPendingSingleTap() {
        pendingSingleTapTask?.cancel()
        pendingSingleTapTask = nil
    }

    private func scheduleSingleTapDismiss() {
        cancelPendingSingleTap()
        pendingSingleTapTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 240_000_000)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    private func shareCurrentMedia(fallbackImage: UIImage) {
        if let rawBytes = rawAssetBytes, !rawBytes.isEmpty {
            let (_, ext) = ImageTranscoder.sniffMimeAndExt(bytes: rawBytes, declaredMime: rawAssetMime)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("runnote_\(assetId.prefix(8)).\(ext)")
            if (try? rawBytes.write(to: tmp, options: .atomic)) != nil {
                sharePayload = ActivityShareItem(items: [tmp])
                return
            }
        }
        sharePayload = ActivityShareItem(items: [fallbackImage])
    }

    private func saveImageToPhotos(fallbackImage: UIImage) {
        saveVaultImageAssetToPhotos(assetId: assetId, vault: vault, fallbackImage: fallbackImage, onResult: onToast)
    }
}

// MARK: - Rich Markdown + GFM Pipe-Table Preview Pane

struct WrappedMarkdownExclusionTextView: UIViewRepresentable {
    let markdown: String
    let minHeight: CGFloat
    let isDark: Bool
    let accentColor: UIColor
    var exclusionRect: CGRect? = nil
    var onNaturalTextHeightChange: ((CGFloat) -> Void)? = nil
    var onOpenWikiLink: ((String) -> Void)? = nil
    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ExclusionPreviewTextView {
        let tv = ExclusionPreviewTextView()
        tv.delegate = context.coordinator
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.dataDetectorTypes = []
        tv.backgroundColor = .clear
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainerInset = .zero
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.linkTextAttributes = [
            .foregroundColor: accentColor,
            .underlineStyle: 0,
        ]
        tv.updateMarkdown(markdown, isDark: isDark, accentColor: accentColor)
        tv.applyExclusionRect(exclusionRect, invalidateSize: false)
        return tv
    }

    func updateUIView(_ uiView: ExclusionPreviewTextView, context: Context) {
        context.coordinator.parent = self
        uiView.linkTextAttributes = [
            .foregroundColor: accentColor,
            .underlineStyle: 0,
        ]
        uiView.updateMarkdown(markdown, isDark: isDark, accentColor: accentColor)
        uiView.applyExclusionRect(exclusionRect, invalidateSize: true)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ExclusionPreviewTextView, context: Context) -> CGSize {
        let maxReading = RunNoteAdaptiveLayout.maxReadingWidth
        let screenFallback = min(maxReading, max(120, UIScreen.main.bounds.width - 36))
        let fallbackW = uiView.bounds.width > 40 ? uiView.bounds.width : screenFallback
        let targetW = max(80, proposal.width ?? fallbackW)
        uiView.applyExclusionRect(exclusionRect, referenceWidth: targetW, invalidateSize: false)
        let fitted = uiView.sizeThatFits(CGSize(width: targetW, height: .greatestFiniteMagnitude))
        let naturalH = ceil(fitted.height)
        if let onNaturalTextHeightChange, naturalH > 0 {
            DispatchQueue.main.async {
                onNaturalTextHeightChange(naturalH)
            }
        }
        let exclBottom = exclusionRect.map { ceil($0.maxY + 8) } ?? 0
        return CGSize(width: targetW, height: max(minHeight, naturalH, exclBottom))
    }

    final class ExclusionPreviewTextView: UITextView {
        private var lastRenderedMarkdown: String?
        private var lastRenderedIsDark: Bool?
        private var targetOuterExclusionRect: CGRect?
        private var appliedContainerExclusionRect: CGRect?
        private var lastLayoutWidth: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            if abs(bounds.width - lastLayoutWidth) > 0.5 {
                lastLayoutWidth = bounds.width
                if targetOuterExclusionRect != nil {
                    applyExclusionRect(targetOuterExclusionRect, referenceWidth: bounds.width, invalidateSize: true)
                }
            }
        }

        private static func rectsApproxEqual(_ a: CGRect?, _ b: CGRect, tolerance: CGFloat = 0.5) -> Bool {
            guard let a else { return false }
            return abs(a.origin.x - b.origin.x) <= tolerance
                && abs(a.origin.y - b.origin.y) <= tolerance
                && abs(a.size.width - b.size.width) <= tolerance
                && abs(a.size.height - b.size.height) <= tolerance
        }

        func updateMarkdown(_ markdown: String, isDark: Bool, accentColor: UIColor) {
            guard lastRenderedMarkdown != markdown || lastRenderedIsDark != isDark else {
                return
            }
            lastRenderedMarkdown = markdown
            lastRenderedIsDark = isDark
            attributedText = Self.buildAttributedMarkdown(markdown, isDark: isDark, accentColor: accentColor)
            invalidateIntrinsicContentSize()
        }

        func applyExclusionRect(
            _ outerRect: CGRect?,
            referenceWidth: CGFloat? = nil,
            invalidateSize: Bool = true
        ) {
            targetOuterExclusionRect = outerRect
            guard let rect = outerRect, rect.width > 0, rect.height > 0 else {
                let hadExclusion = appliedContainerExclusionRect != nil || !textContainer.exclusionPaths.isEmpty
                appliedContainerExclusionRect = nil
                if !textContainer.exclusionPaths.isEmpty {
                    textContainer.exclusionPaths = []
                }
                if hadExclusion && invalidateSize {
                    invalidateIntrinsicContentSize()
                    setNeedsLayout()
                }
                return
            }

            let inset = textContainerInset
            let refW = referenceWidth ?? (bounds.width > 20 ? bounds.width : 0)
            let containerW = max(0, refW - inset.left - inset.right)
            let resolvedOuterX: CGFloat = (refW > rect.width)
                ? min(max(0, rect.origin.x), refW - rect.width)
                : max(0, rect.origin.x)
            let cx = max(0, resolvedOuterX - inset.left)
            let cy = max(0, rect.origin.y - inset.top)
            let rawMaxX = cx + rect.width
            let rawMaxY = max(cy + 1, rect.maxY - inset.top)

            let padX: CGFloat = 10
            let padY: CGFloat = 4
            let minSideCol: CGFloat = 44

            var exMinX: CGFloat = (cx > 4) ? max(0, cx - padX) : 0
            if cx < minSideCol || exMinX < minSideCol {
                exMinX = 0
            }

            let exMaxX: CGFloat
            if containerW > 0 {
                var candidateMaxX: CGFloat = (rawMaxX < containerW - 4) ? min(containerW, rawMaxX + padX) : containerW
                if (containerW - rawMaxX) < minSideCol || (containerW - candidateMaxX) < minSideCol {
                    candidateMaxX = containerW
                }
                exMaxX = max(exMinX + 1, candidateMaxX)
            } else {
                exMaxX = max(exMinX + 1, rawMaxX + padX)
            }

            let exMinY: CGFloat = (cy > 4) ? max(0, cy - padY) : 0
            let exMaxY: CGFloat = max(exMinY + 1, rawMaxY + padY)
            let containerRect = CGRect(
                x: exMinX,
                y: exMinY,
                width: max(1, exMaxX - exMinX),
                height: max(1, exMaxY - exMinY)
            )

            guard !Self.rectsApproxEqual(appliedContainerExclusionRect, containerRect) else {
                return
            }
            appliedContainerExclusionRect = containerRect
            textContainer.exclusionPaths = [UIBezierPath(rect: containerRect)]
            if invalidateSize {
                invalidateIntrinsicContentSize()
                setNeedsLayout()
            }
        }

        private static func buildAttributedMarkdown(
            _ rawMarkdown: String,
            isDark: Bool,
            accentColor: UIColor
        ) -> NSAttributedString {
            let primaryColor = UIColor(red: 0.086, green: 0.165, blue: 0.180, alpha: 1) // #162A2E
            let secondaryColor = UIColor(red: 0.255, green: 0.357, blue: 0.376, alpha: 1) // #415B60
            let codeBgColor = UIColor(red: 0.086, green: 0.212, blue: 0.227, alpha: 0.08)
            let highlightBgColor = UIColor(red: 0.769, green: 0.533, blue: 0.306, alpha: 0.28) // #C4884E 28%

            let result = NSMutableAttributedString()
            let lines = rawMarkdown.components(separatedBy: "\n")
            let codeRegex = try? NSRegularExpression(pattern: #"`([^`]+)`"#)
            let wikiRegex = try? NSRegularExpression(pattern: #"\[\[([^\[\]\r\n]+?)\]\]"#)
            let markRegex = try? NSRegularExpression(pattern: #"==([^=\r\n]+)=="#)

            for (lineIdx, rawLine) in lines.enumerated() {
                if lineIdx > 0 {
                    let nlStyle = NSMutableParagraphStyle()
                    nlStyle.lineSpacing = 4
                    result.append(NSAttributedString(string: "\n", attributes: [
                        .font: UIFont.systemFont(ofSize: 16),
                        .foregroundColor: primaryColor,
                        .paragraphStyle: nlStyle,
                    ]))
                }
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    continue
                }

                var lineBody = trimmed
                var baseSize: CGFloat = 16
                var baseWeight: UIFont.Weight = .regular
                var lineColor: UIColor = primaryColor

                if lineBody.hasPrefix("# ") {
                    lineBody = String(lineBody.dropFirst(2))
                    baseSize = 21
                    baseWeight = .semibold
                } else if lineBody.hasPrefix("## ") {
                    lineBody = String(lineBody.dropFirst(3))
                    baseSize = 18.5
                    baseWeight = .semibold
                } else if lineBody.hasPrefix("### ") {
                    lineBody = String(lineBody.dropFirst(4))
                    baseSize = 17
                    baseWeight = .semibold
                } else if lineBody.hasPrefix("> ") {
                    lineBody = "▎ " + String(lineBody.dropFirst(2))
                    baseSize = 15
                    lineColor = secondaryColor
                } else if lineBody.hasPrefix("- ") || lineBody.hasPrefix("* ") {
                    lineBody = "• " + String(lineBody.dropFirst(2))
                }

                let paraStyle = NSMutableParagraphStyle()
                paraStyle.lineSpacing = 4

                var working = lineBody
                var codeSpans: [String] = []
                if let codeRegex {
                    let matches = codeRegex.matches(
                        in: working,
                        range: NSRange(working.startIndex..<working.endIndex, in: working)
                    )
                    for m in matches.reversed() where m.numberOfRanges >= 1 {
                        guard let fullRange = Range(m.range(at: 0), in: working) else { continue }
                        let idx = codeSpans.count
                        codeSpans.append(String(working[fullRange]))
                        working.replaceSubrange(fullRange, with: "RNCODESPAN\(idx)END")
                    }
                }
                if let wikiRegex {
                    let matches = wikiRegex.matches(
                        in: working,
                        range: NSRange(working.startIndex..<working.endIndex, in: working)
                    )
                    for m in matches.reversed() where m.numberOfRanges >= 2 {
                        guard let fullRange = Range(m.range(at: 0), in: working),
                              let innerRange = Range(m.range(at: 1), in: working) else { continue }
                        let rawInner = String(working[innerRange])
                        guard let parsed = NoteCodec.parseWikiLinkInner(rawInner) else { continue }
                        var allowed = CharacterSet.alphanumerics
                        allowed.insert(charactersIn: "-._~")
                        let encodedTarget = rawInner.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                        let safeDisplay = parsed.noteTitle
                            .replacingOccurrences(of: "[", with: "")
                            .replacingOccurrences(of: "]", with: "")
                        let mdLink = "[⌈\(safeDisplay)⌋](runnote://wikilink?target=\(encodedTarget))"
                        working.replaceSubrange(fullRange, with: mdLink)
                    }
                }
                var highlightedSpans: [String] = []
                if let markRegex {
                    let matches = markRegex.matches(
                        in: working,
                        range: NSRange(working.startIndex..<working.endIndex, in: working)
                    )
                    for m in matches.reversed() where m.numberOfRanges >= 2 {
                        guard let fullRange = Range(m.range(at: 0), in: working),
                              let innerRange = Range(m.range(at: 1), in: working) else { continue }
                        let idx = highlightedSpans.count
                        highlightedSpans.append(String(working[innerRange]))
                        working.replaceSubrange(fullRange, with: "[RNHIGHLIGHT\(idx)END](runnote-highlight://\(idx))")
                    }
                }
                for (idx, span) in codeSpans.enumerated() {
                    working = working.replacingOccurrences(of: "RNCODESPAN\(idx)END", with: span)
                }

                let baseFont = UIFont.systemFont(ofSize: baseSize, weight: baseWeight)
                let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                if let parsedAttr = try? AttributedString(markdown: working, options: options) {
                    for run in parsedAttr.runs {
                        var runText = String(parsedAttr[run.range].characters)
                        var attrs: [NSAttributedString.Key: Any] = [
                            .foregroundColor: lineColor,
                            .paragraphStyle: paraStyle,
                        ]
                        var font = baseFont
                        if let intent = run.inlinePresentationIntent {
                            if intent.contains(.code) {
                                font = UIFont.monospacedSystemFont(ofSize: max(12, baseSize - 1), weight: .regular)
                                attrs[.backgroundColor] = codeBgColor
                            } else {
                                var traits: UIFontDescriptor.SymbolicTraits = []
                                if intent.contains(.stronglyEmphasized) || baseWeight == .semibold {
                                    traits.insert(.traitBold)
                                }
                                if intent.contains(.emphasized) {
                                    traits.insert(.traitItalic)
                                }
                                if !traits.isEmpty, let desc = baseFont.fontDescriptor.withSymbolicTraits(traits) {
                                    font = UIFont(descriptor: desc, size: baseSize)
                                }
                            }
                            if intent.contains(.strikethrough) {
                                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                            }
                        }
                        attrs[.font] = font

                        if let url = run.link {
                            if url.scheme == "runnote-highlight",
                               let hostStr = url.host,
                               let hIdx = Int(hostStr),
                               highlightedSpans.indices.contains(hIdx) {
                                runText = highlightedSpans[hIdx]
                                attrs[.backgroundColor] = highlightBgColor
                            } else {
                                attrs[.link] = url
                                attrs[.foregroundColor] = accentColor
                            }
                        }
                        result.append(NSAttributedString(string: runText, attributes: attrs))
                    }
                } else {
                    result.append(NSAttributedString(string: lineBody, attributes: [
                        .font: baseFont,
                        .foregroundColor: lineColor,
                        .paragraphStyle: paraStyle,
                    ]))
                }
            }
            return result
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: WrappedMarkdownExclusionTextView

        init(parent: WrappedMarkdownExclusionTextView) {
            self.parent = parent
        }

        func textView(
            _ textView: UITextView,
            shouldInteractWith URL: URL,
            in characterRange: NSRange,
            interaction: UITextItemInteraction
        ) -> Bool {
            if let target = extractWikiLinkTargetFromURL(URL) {
                parent.onOpenWikiLink?(target)
                return false
            }
            if URL.scheme?.lowercased() == "runnote-wiki" {
                let raw = (URL.host ?? "") + URL.path
                let decoded = raw.removingPercentEncoding?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) ?? ""
                if !decoded.isEmpty {
                    parent.onOpenWikiLink?(decoded)
                    return false
                }
            }
            parent.openURL(URL)
            return false
        }
    }
}

struct TextMarkdownPreviewPane: View {
    let markdown: String
    let embeds: [TextEmbedItem]
    var voiceClips: [VoiceClipData] = []
    var docAttachments: [DocAttachmentData] = []
    var videoAttachments: [VideoAttachmentItem] = []
    var readOnly: Bool = false
    var ocrBusyAssetIds: Set<String> = []
    var onUpdateDoc: ((DocAttachmentData) -> Void)? = nil
    var onUpdateVideo: ((VideoAttachmentItem) -> Void)? = nil
    var onOpenWikiLink: ((String) -> Void)? = nil
    var onResizeAsset: ((String, Int) -> Void)? = nil
    var onWrapAsset: ((String, String) -> Void)? = nil
    var onLayoutAsset: ((String, Int, String, Double?, Int?) -> Void)? = nil
    var onMoveAsset: ((String, Int) -> Void)? = nil
    var onLongPressOcrAsset: ((String) -> Void)? = nil
    let vault: VaultManager
    let onPreviewAsset: (String) -> Void
    let onToggleTodoLine: (Int) -> Void

    @Environment(\.runPalette) private var palette
    @State private var previewWidth: CGFloat = 0
    @State private var livePinchPctByKey: [String: Double] = [:]
    @State private var livePreviewPlacementByKey: [String: ContinuousWrapPlacement] = [:]
    @State private var wrappedPreviewImageHeightByKey: [String: CGFloat] = [:]
    @State private var wrappedPreviewTextHeightByKey: [String: CGFloat] = [:]
    @State private var selectedPreviewImageKey: String? = nil

    private static let inlineAssetRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(asset://([A-Za-z0-9_-]+)\\)")
    private static let inlineVoiceRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(voice://([A-Za-z0-9_-]+)\\)")
    private static let inlineDocRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(doc://([A-Za-z0-9_-]+)\\)")
    private static let inlineVideoRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(video://([A-Za-z0-9_-]+)\\)")
    private static let tableDelimiterCellRegex = try? NSRegularExpression(pattern: "^:?-+:?$")

    private enum PreviewBlock: Identifiable {
        case singleLine(index: Int, raw: String)
        case imageBlock(
            key: String,
            assetId: String,
            widthPercent: Int,
            wrapMode: String,
            wrapXPct: Double?,
            wrapYOffsetPt: Int?,
            wrappedText: String?
        )
        case table(startIndex: Int, headers: [String], alignments: [TextAlignment], rows: [[String]])

        var id: String {
            switch self {
            case .singleLine(let index, _): return "L-\(index)"
            case .imageBlock(let key, _, _, _, _, _, _): return key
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
                    case .imageBlock(let blockKey, let aid, let wPct, let wrapMode, let wrapXPct, let wrapYOffsetPt, let wrappedText):
                        let livePl = livePreviewPlacementByKey[blockKey]
                        let effWrapMode = (livePl?.isWrapped == true) ? (livePl?.wrapMode ?? wrapMode) : wrapMode
                        let isWrappedSide = (effWrapMode == "left" || effWrapMode == "right")
                        let hasWrappedText = isWrappedSide && (wrappedText?.isEmpty == false)
                        let maxAllowed = isWrappedSide ? 65 : 100
                        let basePct = (livePl?.isWrapped == true) ? (livePl?.widthPercent ?? wPct) : wPct
                        let activePct = livePinchPctByKey[blockKey] ?? Double(min(maxAllowed, max(20, basePct)))
                        let frac = CGFloat(min(Double(maxAllowed), max(20.0, activePct)) / 100.0)
                        let fullW = max(240, previewWidth > 0 ? previewWidth : min(RunNoteAdaptiveLayout.maxReadingWidth, UIScreen.main.bounds.width - 36))
                        let imgW = max(72, fullW * frac)
                        let imgH = max(84, wrappedPreviewImageHeightByKey[blockKey] ?? 136)
                        let effXPct: Double? = (livePl?.isWrapped == true) ? livePl?.wrapXPct : wrapXPct
                        let effYOffPt: Int? = (livePl?.isWrapped == true) ? livePl?.wrapYOffsetPt : wrapYOffsetPt
                        let maxLeftPct = max(0.0, 100.0 - Double(frac * 100.0))
                        let xOffsetPt: CGFloat = {
                            guard hasWrappedText else { return 0 }
                            if let livePl, livePl.isWrapped {
                                return min(max(0, fullW - imgW), max(0, CGFloat(livePl.leftPt)))
                            }
                            if let sx = effXPct {
                                let clamped = min(maxLeftPct, max(0.0, sx))
                                return min(max(0, fullW - imgW), max(0, fullW * CGFloat(clamped / 100.0)))
                            }
                            return effWrapMode == "right" ? max(0, fullW - imgW) : 0
                        }()
                        let yOffsetPt: CGFloat = hasWrappedText
                            ? CGFloat(max(0, livePl?.isWrapped == true ? Int(livePl!.topPt.rounded()) : (effYOffPt ?? 0)))
                            : 0
                        let zAlign: Alignment = hasWrappedText ? .topLeading : .top
                        let excl = CGRect(x: xOffsetPt, y: yOffsetPt, width: imgW, height: imgH)
                        let hostTextH = wrappedPreviewTextHeightByKey[blockKey] ?? max(96, imgH + 8)

                        let resizeHook: ((Int) -> Void)? = (!readOnly && onResizeAsset != nil)
                            ? { nextW in onResizeAsset?(aid, nextW) }
                            : nil
                        let livePinchHook: ((Double?) -> Void)? = (!readOnly && onResizeAsset != nil)
                            ? { livePct in
                                if let livePct {
                                    livePinchPctByKey[blockKey] = livePct
                                } else {
                                    livePinchPctByKey.removeValue(forKey: blockKey)
                                }
                            }
                            : nil
                        let continuousHook: ((ContinuousWrapPlacement, String?, Bool) -> Void)? = (!readOnly && onLayoutAsset != nil && hasWrappedText)
                            ? { pl, _, isFinal in
                                if isFinal {
                                    livePreviewPlacementByKey.removeValue(forKey: blockKey)
                                    onLayoutAsset?(aid, pl.widthPercent, pl.wrapMode, pl.wrapXPct, pl.wrapYOffsetPt)
                                } else if pl.isWrapped {
                                    livePreviewPlacementByKey[blockKey] = pl
                                }
                            }
                            : nil
                        let wrapHook: ((String) -> Void)? = (!readOnly && onWrapAsset != nil)
                            ? { nextWrap in onWrapAsset?(aid, nextWrap) }
                            : nil
                        let moveHook: ((Int) -> Void)? = (!readOnly && onMoveAsset != nil)
                            ? { dir in onMoveAsset?(aid, dir) }
                            : nil
                        let ocrHook: (() -> Void)? = (!readOnly && onLongPressOcrAsset != nil)
                            ? { onLongPressOcrAsset?(aid) }
                            : nil

                        ZStack(alignment: zAlign) {
                            if hasWrappedText, let text = wrappedText {
                                WrappedMarkdownExclusionTextView(
                                    markdown: text,
                                    minHeight: max(88, imgH + 4),
                                    isDark: palette.isDark,
                                    accentColor: UIColor(palette.accent),
                                    exclusionRect: excl,
                                    onNaturalTextHeightChange: { h in
                                        if abs((wrappedPreviewTextHeightByKey[blockKey] ?? 0) - h) > 0.5 {
                                            wrappedPreviewTextHeightByKey[blockKey] = h
                                        }
                                    },
                                    onOpenWikiLink: onOpenWikiLink
                                )
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .onTapGesture {
                                    selectedPreviewImageKey = nil
                                }
                            } else {
                                Color.clear
                                    .frame(maxWidth: .infinity, minHeight: max(72, imgH))
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        selectedPreviewImageKey = nil
                                    }
                            }

                            InlineVaultImageView(
                                assetId: aid,
                                vault: vault,
                                widthPercent: basePct,
                                wrapMode: effWrapMode,
                                wrapXPct: effXPct,
                                wrapYOffsetPt: effYOffPt,
                                hostTextHeightPt: hasWrappedText ? hostTextH : 0,
                                fillContainerWidth: true,
                                availableWidth: fullW,
                                ocrBusy: ocrBusyAssetIds.contains(aid),
                                isSelected: !readOnly && selectedPreviewImageKey == blockKey,
                                readOnly: readOnly,
                                onSelect: !readOnly ? { selectedPreviewImageKey = blockKey } : nil,
                                onResizeChange: resizeHook,
                                onLivePinchPctChange: livePinchHook,
                                onContinuousWrapDrag: continuousHook,
                                onWrapChange: wrapHook,
                                onMoveVerticalStep: moveHook,
                                onLongPressOcr: ocrHook
                            ) {
                                onPreviewAsset(aid)
                            }
                            .frame(width: imgW)
                            .measureViewHeight { h in
                                if abs((wrappedPreviewImageHeightByKey[blockKey] ?? 0) - h) > 0.5 {
                                    wrappedPreviewImageHeightByKey[blockKey] = h
                                }
                            }
                            .padding(.leading, hasWrappedText ? xOffsetPt : 0)
                            .padding(.top, hasWrappedText ? yOffsetPt : 0)
                        }
                        .frame(maxWidth: .infinity, alignment: zAlign)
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
                    let resizeHook: ((Int) -> Void)? = (!readOnly && onResizeAsset != nil)
                        ? { nextW in onResizeAsset?(item.assetId, nextW) }
                        : nil
                    let wrapHook: ((String) -> Void)? = (!readOnly && onWrapAsset != nil)
                        ? { nextWrap in onWrapAsset?(item.assetId, nextWrap) }
                        : nil
                    let moveHook: ((Int) -> Void)? = (!readOnly && onMoveAsset != nil)
                        ? { dir in onMoveAsset?(item.assetId, dir) }
                        : nil
                    let ocrHook: (() -> Void)? = (!readOnly && onLongPressOcrAsset != nil)
                        ? { onLongPressOcrAsset?(item.assetId) }
                        : nil
                    let extraKey = "EXTRA-\(item.assetId.lowercased())"
                    InlineVaultImageView(
                        assetId: item.assetId,
                        vault: vault,
                        availableWidth: previewWidth > 0 ? previewWidth : nil,
                        ocrBusy: ocrBusyAssetIds.contains(item.assetId),
                        isSelected: !readOnly && selectedPreviewImageKey == extraKey,
                        readOnly: readOnly,
                        onSelect: !readOnly ? { selectedPreviewImageKey = extraKey } : nil,
                        onResizeChange: resizeHook,
                        onWrapChange: wrapHook,
                        onMoveVerticalStep: moveHook,
                        onLongPressOcr: ocrHook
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

    private func isWrappablePreviewLine(_ lines: [String], at idx: Int) -> Bool {
        guard lines.indices.contains(idx) else { return false }
        let candTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
        if candTrimmed.isEmpty
            || candTrimmed.hasPrefix("```")
            || candTrimmed.hasPrefix("- [ ] ")
            || candTrimmed.lowercased().hasPrefix("- [x] ")
            || isThematicBreak(candTrimmed)
            || !extractAssetIds(in: candTrimmed).isEmpty
            || !extractVoiceIds(in: candTrimmed).isEmpty
            || !extractDocIds(in: candTrimmed).isEmpty
            || !extractVideoIds(in: candTrimmed).isEmpty {
            return false
        }
        if idx + 1 < lines.count,
           candTrimmed.contains("|"),
           parseDelimiterAlignments(lines[idx + 1]) != nil {
            return false
        }
        return true
    }

    private func parsePreviewBlocks(_ source: String) -> [PreviewBlock] {
        let lines = source.components(separatedBy: "\n")
        var result: [PreviewBlock] = []
        var assetOccurrenceCount: [String: Int] = [:]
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

            if let imgObjs = extractImageMetas(in: trimmed),
               imgObjs.count == 1,
               stripInlineImages(from: trimmed).isEmpty {
                let only = imgObjs[0]
                let cleanKeyId = only.assetId.lowercased()
                let occ = assetOccurrenceCount[cleanKeyId, default: 0]
                assetOccurrenceCount[cleanKeyId] = occ + 1
                let blockKey = "IMG-\(cleanKeyId)-\(occ)"

                if only.wrapMode == "left" || only.wrapMode == "right" {
                    var seekIdx = i + 1
                    while seekIdx < lines.count && lines[seekIdx].trimmingCharacters(in: .whitespaces).isEmpty {
                        seekIdx += 1
                    }
                    var wrappedLines: [String] = []
                    while seekIdx < lines.count {
                        let candTrimmed = lines[seekIdx].trimmingCharacters(in: .whitespaces)
                        if candTrimmed.isEmpty {
                            var peek = seekIdx + 1
                            while peek < lines.count && lines[peek].trimmingCharacters(in: .whitespaces).isEmpty {
                                peek += 1
                            }
                            if !wrappedLines.isEmpty && peek < lines.count && isWrappablePreviewLine(lines, at: peek) {
                                wrappedLines.append("")
                                seekIdx = peek
                                continue
                            }
                            break
                        }
                        if !isWrappablePreviewLine(lines, at: seekIdx) {
                            break
                        }
                        wrappedLines.append(candTrimmed)
                        seekIdx += 1
                    }
                    result.append(
                        .imageBlock(
                            key: blockKey,
                            assetId: only.assetId,
                            widthPercent: only.widthPercent,
                            wrapMode: only.wrapMode,
                            wrapXPct: only.wrapXPct,
                            wrapYOffsetPt: only.wrapYOffsetPt,
                            wrappedText: wrappedLines.isEmpty ? nil : wrappedLines.joined(separator: "\n")
                        )
                    )
                    i = wrappedLines.isEmpty ? (i + 1) : seekIdx
                    continue
                } else {
                    result.append(
                        .imageBlock(
                            key: blockKey,
                            assetId: only.assetId,
                            widthPercent: only.widthPercent,
                            wrapMode: "none",
                            wrapXPct: nil,
                            wrapYOffsetPt: nil,
                            wrappedText: nil
                        )
                    )
                    i += 1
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

            ForEach(Array( (extractImageMetas(in: trimmed) ?? []).enumerated() ), id: \.offset) { metaOffset, meta in
                let lineImgKey = "LINE-\(index)-\(metaOffset)-\(meta.assetId.lowercased())"
                let resizeHook: ((Int) -> Void)? = (!readOnly && onResizeAsset != nil)
                    ? { nextW in onResizeAsset?(meta.assetId, nextW) }
                    : nil
                let wrapHook: ((String) -> Void)? = (!readOnly && onWrapAsset != nil)
                    ? { nextWrap in onWrapAsset?(meta.assetId, nextWrap) }
                    : nil
                let moveHook: ((Int) -> Void)? = (!readOnly && onMoveAsset != nil)
                    ? { dir in onMoveAsset?(meta.assetId, dir) }
                    : nil
                let ocrHook: (() -> Void)? = (!readOnly && onLongPressOcrAsset != nil)
                    ? { onLongPressOcrAsset?(meta.assetId) }
                    : nil
                InlineVaultImageView(
                    assetId: meta.assetId,
                    vault: vault,
                    widthPercent: meta.widthPercent,
                    wrapMode: meta.wrapMode,
                    availableWidth: previewWidth > 0 ? previewWidth : nil,
                    ocrBusy: ocrBusyAssetIds.contains(meta.assetId),
                    isSelected: !readOnly && selectedPreviewImageKey == lineImgKey,
                    readOnly: readOnly,
                    onSelect: !readOnly ? { selectedPreviewImageKey = lineImgKey } : nil,
                    onResizeChange: resizeHook,
                    onWrapChange: wrapHook,
                    onMoveVerticalStep: moveHook,
                    onLongPressOcr: ocrHook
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

    private func extractImageMetas(in line: String) -> [(assetId: String, widthPercent: Int, wrapMode: String, wrapXPct: Double?, wrapYOffsetPt: Int?)]? {
        guard let regex = Self.inlineAssetRegex else { return nil }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges >= 3 else { return nil }
            let rawAlt = ns.substring(with: m.range(at: 1))
            let aid = ns.substring(with: m.range(at: 2))
            let parsed = NoteCodec.parseImageAltMetaFull(rawAlt)
            return (aid, parsed.widthPercent, parsed.wrapMode, parsed.wrapXPct, parsed.wrapYOffsetPt)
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
