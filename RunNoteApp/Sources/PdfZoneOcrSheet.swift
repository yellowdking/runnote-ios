import Foundation
import PDFKit
import RunNoteCore
import SwiftUI
import UIKit

// MARK: - Book PDF Multi-Zone OCR Sheet (`PDF 识图`)

struct PdfZoneOcrSheet: View {
    let session: ScopedPdfDocument
    let ocrConfig: OcrConfig
    let onCompleted: (_ result: MultiZoneRecognizeResult, _ enabledZoneKeys: [String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    private enum ZoneKind: String, CaseIterable {
        case main = "main"
        case header = "header"
        case footer = "footer"

        var label: String {
            switch self {
            case .main: return "正文"
            case .header: return "页眉"
            case .footer: return "页脚"
            }
        }

        var color: Color {
            switch self {
            case .main: return Color(red: 0.294, green: 0.545, blue: 0.471) // #4B8B78
            case .header: return Color(red: 0.773, green: 0.545, blue: 0.263) // #C58B43
            case .footer: return Color(red: 0.357, green: 0.498, blue: 0.651) // #5B7FA6
            }
        }
    }

    private enum BoxHandle {
        case topLeft, topRight, bottomRight, bottomLeft
        case top, bottom, left, right
    }

    @State private var currentPage: Int = 1
    @State private var pageThumbCache: [Int: UIImage] = [:]
    @State private var pageAspectCache: [Int: CGSize] = [:]
    @State private var currentPageAspect: CGSize
    @State private var thumbTask: Task<Void, Never>?

    // Canonical odd-page [0..1] rects
    @State private var enableMain: Bool = true
    @State private var enableHeader: Bool = false
    @State private var enableFooter: Bool = false
    @State private var mainRect: NormalizedRect = .defaultMain
    @State private var headerRect: NormalizedRect = .defaultHeader
    @State private var footerRect: NormalizedRect = .defaultFooter
    @State private var focusedZone: ZoneKind = .main

    @State private var mirrorEven: Bool = false
    @State private var pageRangeSpec: String
    @State private var isRunning: Bool = false
    @State private var progressDone: Int = 0
    @State private var progressTotal: Int = 0
    @State private var errorHint: String = ""
    @State private var activeTask: Task<Void, Never>?

    @State private var dragHandle: (ZoneKind, BoxHandle)?
    @State private var dragInitialDisplayRect: NormalizedRect?

    init(
        session: ScopedPdfDocument,
        ocrConfig: OcrConfig = OcrConfig(),
        onCompleted: @escaping (_ result: MultiZoneRecognizeResult, _ enabledZoneKeys: [String]) -> Void
    ) {
        self.session = session
        self.ocrConfig = ocrConfig
        self.onCompleted = onCompleted
        let initialRange: String
        if session.totalPages <= 1 {
            initialRange = "1"
        } else {
            initialRange = "1-\(min(session.totalPages, 20))"
        }
        self._pageRangeSpec = State(initialValue: initialRange)
        self._currentPageAspect = State(initialValue: session.firstPageAspect)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                zoneToggleBar
                pagePreviewStage
                pageScrubberBar
                rangeAndMirrorBar

                if !errorHint.isEmpty {
                    Text(errorHint)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                bottomActionBar
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("PDF 识图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        thumbTask?.cancel()
                        activeTask?.cancel()
                        dismiss()
                    }
                }
            }
            .onAppear {
                requestThumbnail(forPage: currentPage, immediate: true)
            }
            .onChange(of: currentPage) { next in
                requestThumbnail(forPage: next, immediate: false)
            }
            .onDisappear {
                thumbTask?.cancel()
                activeTask?.cancel()
            }
        }
    }

    // MARK: - Subviews

    private var zoneToggleBar: some View {
        HStack(spacing: 8) {
            ForEach(ZoneKind.allCases, id: \.rawValue) { kind in
                let enabled = isZoneEnabled(kind)
                Button {
                    toggleZone(kind)
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(kind.color)
                            .frame(width: 8, height: 8)
                        Text(kind.label)
                            .font(.system(size: 13, weight: enabled ? .semibold : .regular))
                        if enabled {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                        }
                    }
                    .foregroundStyle(enabled ? palette.textPrimary : palette.textMuted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        enabled ? kind.color.opacity(0.16) : palette.bgSurface,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(enabled ? kind.color : palette.border, lineWidth: 1)
                    )
                }
                .disabled(isRunning)
            }
            Spacer()
        }
    }

    private var pagePreviewStage: some View {
        GeometryReader { geo in
            let pageRect = PerspectiveCropSheet.aspectFitRect(
                imageSize: currentPageAspect,
                in: geo.size,
                inset: 8
            )
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white)
                    .frame(width: pageRect.width, height: pageRect.height)
                    .shadow(color: .black.opacity(0.10), radius: 5, x: 0, y: 2)
                    .position(x: pageRect.midX, y: pageRect.midY)

                if let thumb = pageThumbCache[currentPage] {
                    Image(uiImage: thumb)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: pageRect.width, height: pageRect.height)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .position(x: pageRect.midX, y: pageRect.midY)
                } else {
                    ProgressView()
                        .position(x: pageRect.midX, y: pageRect.midY)
                }

                ForEach(ZoneKind.allCases, id: \.rawValue) { kind in
                    if isZoneEnabled(kind) {
                        let disp = displayRect(for: kind)
                        let box = Self.denormRect(disp, in: pageRect)
                        let isFocused = (focusedZone == kind)

                        ZStack(alignment: .topLeading) {
                            Rectangle()
                                .fill(kind.color.opacity(isFocused ? 0.14 : 0.08))
                                .overlay(
                                    Rectangle()
                                        .strokeBorder(kind.color, lineWidth: isFocused ? 2.0 : 1.2)
                                )
                            Text(kind.label)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(kind.color, in: RoundedRectangle(cornerRadius: 3))
                                .padding(3)
                        }
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                        .allowsHitTesting(false)

                        if isFocused {
                            ForEach(0..<4, id: \.self) { idx in
                                let cornerPt: CGPoint = {
                                    switch idx {
                                    case 0: return CGPoint(x: box.minX, y: box.minY)
                                    case 1: return CGPoint(x: box.maxX, y: box.minY)
                                    case 2: return CGPoint(x: box.maxX, y: box.maxY)
                                    default: return CGPoint(x: box.minX, y: box.maxY)
                                    }
                                }()
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 12, height: 12)
                                    .overlay(Circle().strokeBorder(kind.color, lineWidth: 2.2))
                                    .position(cornerPt)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                }

                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { val in
                                guard !isRunning else { return }
                                handleZoneGestureChanged(value: val, pageRect: pageRect)
                            }
                            .onEnded { _ in
                                dragHandle = nil
                                dragInitialDisplayRect = nil
                            }
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pageScrubberBar: some View {
        HStack(spacing: 10) {
            Button {
                if currentPage > 1 { currentPage -= 1 }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(currentPage > 1 ? palette.textPrimary : palette.textMuted)
                    .frame(width: 28, height: 28)
                    .background(palette.bgSurface, in: Circle())
            }
            .disabled(currentPage <= 1 || isRunning)

            Text("第 \(currentPage)/\(session.totalPages) 页")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .monospacedDigit()

            Button {
                if currentPage < session.totalPages { currentPage += 1 }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(currentPage < session.totalPages ? palette.textPrimary : palette.textMuted)
                    .frame(width: 28, height: 28)
                    .background(palette.bgSurface, in: Circle())
            }
            .disabled(currentPage >= session.totalPages || isRunning)

            if session.totalPages > 1 {
                Slider(
                    value: Binding(
                        get: { Double(currentPage) },
                        set: { currentPage = max(1, min(session.totalPages, Int($0.rounded()))) }
                    ),
                    in: 1...Double(session.totalPages),
                    step: 1
                )
                .tint(palette.accent)
                .disabled(isRunning)
            } else {
                Spacer()
            }
        }
    }

    private var rangeAndMirrorBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("页码")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.textSecondary)

                TextField("1-15", text: $pageRangeSpec)
                    .font(.system(size: 13))
                    .textFieldStyle(.plain)
                    .keyboardType(.numbersAndPunctuation)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.xs)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )
                    .disabled(isRunning)

                Button("当前页") {
                    pageRangeSpec = "\(currentPage)"
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(palette.bgSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                .disabled(isRunning)

                Button("全部") {
                    pageRangeSpec = session.totalPages <= 1 ? "1" : "1-\(session.totalPages)"
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(palette.bgSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                .disabled(isRunning)
            }

            HStack {
                Text("奇偶镜像")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                Toggle("", isOn: $mirrorEven)
                    .labelsHidden()
                    .tint(palette.accent)
                    .disabled(isRunning)
            }
        }
    }

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            Button {
                enableMain = true
                enableHeader = false
                enableFooter = false
                mainRect = .defaultMain
                headerRect = .defaultHeader
                footerRect = .defaultFooter
                focusedZone = .main
                mirrorEven = false
                errorHint = ""
            } label: {
                Text("重置")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(palette.bgSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
            }
            .disabled(isRunning)

            Button {
                if isRunning {
                    activeTask?.cancel()
                    activeTask = nil
                    isRunning = false
                } else {
                    startPdfRecognition()
                }
            } label: {
                HStack(spacing: 6) {
                    if isRunning {
                        ProgressView()
                            .tint(palette.onAccent)
                            .scaleEffect(0.8)
                        Text("识别中 \(progressDone)/\(max(1, progressTotal)) · 取消")
                            .font(.system(size: 14, weight: .semibold))
                    } else {
                        Text("开始识图")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
                .foregroundStyle(palette.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(palette.accent, in: Capsule())
            }
        }
    }

    // MARK: - Odd-Page Canonical Mirror & Box Drag Logic

    private var shouldMirrorCurrentPage: Bool {
        guard mirrorEven, currentPage % 2 == 0 else { return false }
        let isLandscapeFoldout = session.firstPageIsPortrait && (currentPageAspect.width > currentPageAspect.height * 1.05)
        return !isLandscapeFoldout
    }

    private func isZoneEnabled(_ kind: ZoneKind) -> Bool {
        switch kind {
        case .main: return enableMain
        case .header: return enableHeader
        case .footer: return enableFooter
        }
    }

    private func toggleZone(_ kind: ZoneKind) {
        switch kind {
        case .main:
            enableMain.toggle()
            if enableMain { focusedZone = .main }
        case .header:
            enableHeader.toggle()
            if enableHeader { focusedZone = .header }
        case .footer:
            enableFooter.toggle()
            if enableFooter { focusedZone = .footer }
        }
        if !isZoneEnabled(focusedZone) {
            if enableMain { focusedZone = .main }
            else if enableHeader { focusedZone = .header }
            else if enableFooter { focusedZone = .footer }
        }
    }

    private func canonicalRect(for kind: ZoneKind) -> NormalizedRect {
        switch kind {
        case .main: return mainRect
        case .header: return headerRect
        case .footer: return footerRect
        }
    }

    private func setCanonicalRect(_ rect: NormalizedRect, for kind: ZoneKind) {
        switch kind {
        case .main: mainRect = rect
        case .header: headerRect = rect
        case .footer: footerRect = rect
        }
    }

    private func displayRect(for kind: ZoneKind) -> NormalizedRect {
        let canon = canonicalRect(for: kind)
        return shouldMirrorCurrentPage ? canon.mirroredHorizontally() : canon
    }

    private func updateFromDisplayRect(_ disp: NormalizedRect, for kind: ZoneKind) {
        let canon = shouldMirrorCurrentPage ? disp.mirroredHorizontally() : disp
        setCanonicalRect(canon, for: kind)
    }

    private func handleZoneGestureChanged(value: DragGesture.Value, pageRect: CGRect) {
        guard pageRect.width > 10, pageRect.height > 10 else { return }

        if dragHandle == nil {
            let pt = value.startLocation
            let enabledKinds = ZoneKind.allCases.filter { isZoneEnabled($0) }
            let ordered = [focusedZone].filter { isZoneEnabled($0) } + enabledKinds.filter { $0 != focusedZone }
            for kind in ordered {
                let dRect = displayRect(for: kind)
                let box = Self.denormRect(dRect, in: pageRect)
                if let h = Self.hitTestBoxHandle(at: pt, box: box) {
                    focusedZone = kind
                    dragHandle = (kind, h)
                    dragInitialDisplayRect = dRect
                    return
                }
            }
            for kind in ordered {
                let box = Self.denormRect(displayRect(for: kind), in: pageRect)
                if box.contains(pt) {
                    focusedZone = kind
                    return
                }
            }
            return
        }

        guard let (kind, handle) = dragHandle, let initR = dragInitialDisplayRect else { return }
        let dx = Double((value.location.x - value.startLocation.x) / pageRect.width)
        let dy = Double((value.location.y - value.startLocation.y) / pageRect.height)

        var x0 = initR.x
        var y0 = initR.y
        var x1 = initR.x + initR.width
        var y1 = initR.y + initR.height
        let minSpan = 0.03

        switch handle {
        case .topLeft:
            x0 = min(x1 - minSpan, max(0.0, x0 + dx))
            y0 = min(y1 - minSpan, max(0.0, y0 + dy))
        case .topRight:
            x1 = max(x0 + minSpan, min(1.0, x1 + dx))
            y0 = min(y1 - minSpan, max(0.0, y0 + dy))
        case .bottomRight:
            x1 = max(x0 + minSpan, min(1.0, x1 + dx))
            y1 = max(y0 + minSpan, min(1.0, y1 + dy))
        case .bottomLeft:
            x0 = min(x1 - minSpan, max(0.0, x0 + dx))
            y1 = max(y0 + minSpan, min(1.0, y1 + dy))
        case .top:
            y0 = min(y1 - minSpan, max(0.0, y0 + dy))
        case .bottom:
            y1 = max(y0 + minSpan, min(1.0, y1 + dy))
        case .left:
            x0 = min(x1 - minSpan, max(0.0, x0 + dx))
        case .right:
            x1 = max(x0 + minSpan, min(1.0, x1 + dx))
        }

        let updated = NormalizedRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        updateFromDisplayRect(updated, for: kind)
    }

    private static func hitTestBoxHandle(at pt: CGPoint, box: CGRect) -> BoxHandle? {
        let r: CGFloat = 24
        let corners: [(BoxHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: box.minX, y: box.minY)),
            (.topRight, CGPoint(x: box.maxX, y: box.minY)),
            (.bottomRight, CGPoint(x: box.maxX, y: box.maxY)),
            (.bottomLeft, CGPoint(x: box.minX, y: box.maxY)),
        ]
        for (h, c) in corners where hypot(pt.x - c.x, pt.y - c.y) <= r {
            return h
        }
        let edgeTol: CGFloat = 18
        if pt.x >= box.minX - edgeTol && pt.x <= box.maxX + edgeTol {
            if abs(pt.y - box.minY) <= edgeTol { return .top }
            if abs(pt.y - box.maxY) <= edgeTol { return .bottom }
        }
        if pt.y >= box.minY - edgeTol && pt.y <= box.maxY + edgeTol {
            if abs(pt.x - box.minX) <= edgeTol { return .left }
            if abs(pt.x - box.maxX) <= edgeTol { return .right }
        }
        return nil
    }

    private static func denormRect(_ r: NormalizedRect, in container: CGRect) -> CGRect {
        CGRect(
            x: container.minX + CGFloat(r.x) * container.width,
            y: container.minY + CGFloat(r.y) * container.height,
            width: CGFloat(r.width) * container.width,
            height: CGFloat(r.height) * container.height
        )
    }

    // MARK: - Debounced Serialized Thumbnail Loading & Recognition Execution

    private func requestThumbnail(forPage pageNum: Int, immediate: Bool) {
        thumbTask?.cancel()

        if let cachedAspect = pageAspectCache[pageNum] {
            currentPageAspect = cachedAspect
        }
        if pageThumbCache[pageNum] != nil {
            return
        }

        let scopedRef = session
        thumbTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 35_000_000)
            }
            guard !Task.isCancelled else { return }
            guard let out = await scopedRef.renderActor.renderPage(in: scopedRef, oneBasedPage: pageNum),
                  !Task.isCancelled else {
                return
            }
            pageAspectCache[pageNum] = out.aspect
            if currentPage == pageNum {
                currentPageAspect = out.aspect
            }
            if let rendered = out.thumb {
                if pageThumbCache.count >= 5,
                   let evictKey = pageThumbCache.keys.max(by: { abs($0 - pageNum) < abs($1 - pageNum) }) {
                    pageThumbCache.removeValue(forKey: evictKey)
                }
                pageThumbCache[pageNum] = rendered
            }
        }
    }

    private func startPdfRecognition() {
        errorHint = ""
        guard enableMain || enableHeader || enableFooter else {
            errorHint = "请至少开启一个区域"
            return
        }
        let spec = pageRangeSpec.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedPages: [Int]
        do {
            selectedPages = try PdfZoneProcessor.parsePageSelection(spec, totalPages: session.totalPages)
            guard !selectedPages.isEmpty else {
                errorHint = "页码范围无效"
                return
            }
        } catch {
            errorHint = "页码范围无效"
            return
        }

        // Cancel any in-flight preview thumbnail task before starting multi-page recognition
        thumbTask?.cancel()
        thumbTask = nil

        let zonesCfg = PdfZonesConfig(
            main: enableMain ? mainRect : nil,
            header: enableHeader ? headerRect : nil,
            footer: enableFooter ? footerRect : nil,
            mirrorEven: mirrorEven,
            pageRangeSpec: spec
        )
        let enabledKeys: [String] = [
            enableMain ? "main" : nil,
            enableHeader ? "header" : nil,
            enableFooter ? "footer" : nil,
        ].compactMap { $0 }

        isRunning = true
        progressDone = 0
        progressTotal = selectedPages.count
        let scopedRef = session
        let cfg = ocrConfig
        let progressStateDone = _progressDone
        let progressStateTotal = _progressTotal

        activeTask = Task {
            let res = await PdfZoneProcessor.recognizePdfFile(
                url: scopedRef.url,
                zones: zonesCfg,
                ocrConfig: cfg,
                onProgress: { done, total in
                    Task { @MainActor in
                        progressStateDone.wrappedValue = done
                        progressStateTotal.wrappedValue = max(1, total)
                    }
                }
            )
            // Keep `scopedRef` retained across the entire async recognition call so security scope stays open
            _ = scopedRef.id
            guard !Task.isCancelled else { return }
            isRunning = false
            if res.ok {
                dismiss()
                onCompleted(res, enabledKeys)
            } else {
                errorHint = res.error.isEmpty ? "未识别到文字" : res.error
            }
        }
    }
}
