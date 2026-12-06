import CoreGraphics
import PDFKit
import RunNoteCore
import SwiftUI
import UIKit

private struct PdfExportShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

public struct PdfInlineAnnotatorSheet: View {
    public let doc: DocAttachmentData
    public let vault: VaultManager
    public let readOnly: Bool
    public let onSaved: (DocAttachmentData) -> Void
    public let onDismiss: () -> Void
    public let onToast: ((String) -> Void)?

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette

    @State private var activeDoc: DocAttachmentData
    @State private var pdfRawData: Data?
    @State private var pdfDocument: PDFDocument?
    @State private var pageCount: Int = 0
    @State private var currentPage: Int = 0
    @State private var renderedPageImage: UIImage?
    @State private var pagePointSize: CGSize = CGSize(width: 595.28, height: 841.89)
    @State private var loading: Bool = true
    @State private var loadError: String?

    @State private var activeTool: String = "read" // "read" | "pen" | "highlighter" | "eraser"
    @State private var penColorIdx: Int = 0
    @State private var highlighterColorIdx: Int = 0
    @State private var draftAnnotations: [Int: [PdfInkStroke]]
    @State private var livePoints: [[Double]] = []
    @State private var isDirty: Bool = false
    @State private var exportingPdf: Bool = false
    @State private var shareItem: PdfExportShareItem?

    @State private var zoomScale: CGFloat = 1.0
    @State private var baseZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var basePanOffset: CGSize = .zero

    private let penHexes: [String] = [
        "#D94B4B",
        "#E08A2E",
        "#4B8B78",
        "#3B7DD8",
        "#232B27",
    ]

    private let highlighterHexes: [String] = [
        "#F2C94C",
        "#6FCF97",
        "#F28B82",
        "#74B9FF",
    ]

    public init(
        doc: DocAttachmentData,
        vault: VaultManager,
        readOnly: Bool,
        onSaved: @escaping (DocAttachmentData) -> Void,
        onDismiss: @escaping () -> Void,
        onToast: ((String) -> Void)? = nil
    ) {
        self.doc = doc
        self.vault = vault
        self.readOnly = readOnly
        self.onSaved = onSaved
        self.onDismiss = onDismiss
        self.onToast = onToast
        self._activeDoc = State(initialValue: doc)
        self._draftAnnotations = State(initialValue: doc.annotationsByPage)
    }

    private var currentStrokes: [PdfInkStroke] {
        draftAnnotations[currentPage] ?? []
    }

    private var activeColorHex: String {
        if activeTool == "highlighter" {
            return highlighterHexes[highlighterColorIdx % highlighterHexes.count]
        }
        return penHexes[penColorIdx % penHexes.count]
    }

    private var activeStrokeWidthPt: Double {
        activeTool == "highlighter" ? 16.0 : 2.8
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider().overlay(palette.borderSubtle)
            if !readOnly && !loading && loadError == nil && pageCount > 0 {
                inkToolBar
                Divider().overlay(palette.borderSubtle)
            }
            pageStageArea
            if !loading && loadError == nil && pageCount > 0 {
                Divider().overlay(palette.borderSubtle)
                bottomPagerBar
            }
        }
        .background(palette.bgApp.ignoresSafeArea())
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(items: [item.url])
        }
        .onChange(of: viewModel.vaultStatus.unlocked) { unlocked in
            if !unlocked {
                shareItem = nil
                onDismiss()
            }
        }
        .task(id: activeDoc.assetId) {
            await loadPdfDocument()
        }
        .task(id: "\(activeDoc.assetId)-\(currentPage)-\(pageCount)") {
            await renderCurrentPageBitmap()
        }
    }

    // MARK: - Top Header & Tool Bars

    private var topHeaderBar: some View {
        let coralRed = Color(red: 0.89, green: 0.33, blue: 0.31)
        return HStack(spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: "doc.richtext.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text("PDF")
                    .font(.system(size: 11.5, weight: .bold))
            }
            .foregroundStyle(coralRed)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(coralRed.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text(activeDoc.fileName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                exportAnnotatedPdfAction()
            } label: {
                Text("导出 PDF")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(exportingPdf || pdfRawData == nil)

            if !readOnly {
                Button {
                    saveAnnotationsAction()
                } label: {
                    Text("保存")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .opacity(isDirty ? 1.0 : 0.78)
            }

            Button(action: onDismiss) {
                Text("关闭")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.bgSurface)
    }

    private var inkToolBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                toolPill(key: "read", label: "阅读", icon: "hand.draw")
                toolPill(key: "pen", label: "画笔", icon: "pencil.tip")
                toolPill(key: "highlighter", label: "荧光笔", icon: "highlighter")
                toolPill(key: "eraser", label: "橡皮", icon: "eraser")

                if activeTool == "pen" {
                    Divider().frame(height: 18).padding(.horizontal, 2)
                    HStack(spacing: 7) {
                        ForEach(0..<penHexes.count, id: \.self) { idx in
                            colorDot(hex: penHexes[idx], selected: penColorIdx == idx) {
                                viewModel.recordUserActivity()
                                penColorIdx = idx
                            }
                        }
                    }
                } else if activeTool == "highlighter" {
                    Divider().frame(height: 18).padding(.horizontal, 2)
                    HStack(spacing: 7) {
                        ForEach(0..<highlighterHexes.count, id: \.self) { idx in
                            colorDot(hex: highlighterHexes[idx], selected: highlighterColorIdx == idx) {
                                viewModel.recordUserActivity()
                                highlighterColorIdx = idx
                            }
                        }
                    }
                }

                if !currentStrokes.isEmpty {
                    Divider().frame(height: 18).padding(.horizontal, 2)
                    Button {
                        viewModel.recordUserActivity()
                        undoLastStrokeOnCurrentPage()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 28, height: 28)
                            .background(palette.bgInset, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(palette.bgSurface)
    }

    private func toolPill(key: String, label: String, icon: String) -> some View {
        let active = activeTool == key
        return Button {
            viewModel.recordUserActivity()
            livePoints.removeAll()
            activeTool = key
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(label)
                    .font(.system(size: 12.5, weight: active ? .semibold : .regular))
            }
            .foregroundStyle(active ? palette.onAccent : palette.textPrimary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(active ? palette.accent : palette.bgInset, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func colorDot(hex: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(Color(hexString: hex))
                .frame(width: 20, height: 20)
                .overlay(
                    Circle()
                        .strokeBorder(selected ? palette.textPrimary : Color.black.opacity(0.12), lineWidth: selected ? 2.2 : 1)
                )
                .scaleEffect(selected ? 1.1 : 1.0)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Paginated PDF Stage & Ink Overlay

    private var pageStageArea: some View {
        GeometryReader { geo in
            ZStack {
                palette.bgApp

                if loading {
                    ProgressView()
                } else if let loadError {
                    Text(loadError)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.danger)
                        .padding()
                } else if let img = renderedPageImage {
                    let fitted = computeFittedSize(in: geo.size, pagePts: pagePointSize)
                    pageCanvasCard(image: img, fittedSize: fitted)
                        .scaleEffect(zoomScale)
                        .offset(panOffset)
                        .gesture(readModeGestures)
                        .onTapGesture(count: 2) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if zoomScale > 1.05 {
                                    resetViewport()
                                } else {
                                    zoomScale = 2.0
                                    baseZoomScale = 2.0
                                }
                            }
                        }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
    }

    private func pageCanvasCard(image: UIImage, fittedSize: CGSize) -> some View {
        let ptScale = fittedSize.width / max(1.0, pagePointSize.width)
        return ZStack {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: fittedSize.width, height: fittedSize.height)

            Canvas { context, size in
                for stroke in currentStrokes {
                    drawCanvasStroke(in: &context, canvasSize: size, stroke: stroke, ptScale: ptScale)
                }
                if !livePoints.isEmpty && (activeTool == "pen" || activeTool == "highlighter") {
                    let preview = PdfInkStroke(
                        tool: activeTool,
                        colorHex: activeColorHex,
                        lineWidth: activeStrokeWidthPt,
                        points: livePoints
                    )
                    drawCanvasStroke(in: &context, canvasSize: size, stroke: preview, ptScale: ptScale)
                }
            }
            .frame(width: fittedSize.width, height: fittedSize.height)
            .allowsHitTesting(!readOnly && activeTool != "read")
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { val in
                        guard !readOnly && activeTool != "read" else { return }
                        viewModel.recordUserActivity()
                        let nx = Double(min(1.0, max(0.0, val.location.x / max(1.0, fittedSize.width))))
                        let ny = Double(min(1.0, max(0.0, val.location.y / max(1.0, fittedSize.height))))
                        if activeTool == "eraser" {
                            eraseStrokesNear(nx: nx, ny: ny)
                        } else if activeTool == "pen" || activeTool == "highlighter" {
                            if let last = livePoints.last, last.count >= 2 {
                                let dx = (nx - last[0]) * Double(fittedSize.width)
                                let dy = (ny - last[1]) * Double(fittedSize.height)
                                if (dx * dx + dy * dy) < 1.2 {
                                    return
                                }
                            }
                            livePoints.append([nx, ny])
                        }
                    }
                    .onEnded { _ in
                        guard !readOnly && (activeTool == "pen" || activeTool == "highlighter") else { return }
                        if !livePoints.isEmpty {
                            let newStroke = PdfInkStroke(
                                tool: activeTool,
                                colorHex: activeColorHex,
                                lineWidth: activeStrokeWidthPt,
                                points: livePoints
                            )
                            var arr = draftAnnotations[currentPage] ?? []
                            arr.append(newStroke)
                            draftAnnotations[currentPage] = arr
                            livePoints.removeAll()
                            isDirty = true
                        }
                    }
            )
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: Color.black.opacity(0.1), radius: 8, y: 3)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    private var readModeGestures: some Gesture {
        SimultaneousGesture(
            MagnificationGesture()
                .onChanged { mag in
                    guard activeTool == "read" || readOnly else { return }
                    zoomScale = min(3.5, max(1.0, baseZoomScale * mag))
                    if zoomScale <= 1.01 {
                        panOffset = .zero
                        basePanOffset = .zero
                    }
                }
                .onEnded { _ in
                    guard activeTool == "read" || readOnly else { return }
                    baseZoomScale = zoomScale
                    if zoomScale <= 1.01 {
                        resetViewport()
                    }
                },
            DragGesture(minimumDistance: 12)
                .onChanged { val in
                    guard activeTool == "read" || readOnly else { return }
                    if zoomScale > 1.02 {
                        panOffset = CGSize(
                            width: basePanOffset.width + val.translation.width,
                            height: basePanOffset.height + val.translation.height
                        )
                    }
                }
                .onEnded { val in
                    guard activeTool == "read" || readOnly else { return }
                    if zoomScale > 1.02 {
                        basePanOffset = panOffset
                    } else if abs(val.translation.width) > 54 && abs(val.translation.height) < 60 {
                        if val.translation.width < 0 && currentPage < pageCount - 1 {
                            goToPage(currentPage + 1)
                        } else if val.translation.width > 0 && currentPage > 0 {
                            goToPage(currentPage - 1)
                        }
                    }
                }
        )
    }

    private var bottomPagerBar: some View {
        HStack(spacing: 20) {
            Button {
                goToPage(currentPage - 1)
            } label: {
                Text("上一页")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(currentPage > 0 ? palette.accent : palette.textMuted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(palette.bgInset, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(currentPage <= 0)

            Text("\(currentPage + 1) / \(max(1, pageCount))")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .monospacedDigit()

            Button {
                goToPage(currentPage + 1)
            } label: {
                Text("下一页")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(currentPage < pageCount - 1 ? palette.accent : palette.textMuted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(palette.bgInset, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(currentPage >= pageCount - 1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(palette.bgSurface)
    }

    // MARK: - Drawing, Hit-Testing & Persistence Helpers

    private func computeFittedSize(in container: CGSize, pagePts: CGSize) -> CGSize {
        let availW = max(80.0, container.width - 24.0)
        let availH = max(80.0, container.height - 24.0)
        let safePageW = max(1.0, pagePts.width)
        let safePageH = max(1.0, pagePts.height)
        let scale = min(availW / safePageW, availH / safePageH)
        return CGSize(width: safePageW * scale, height: safePageH * scale)
    }

    private func drawCanvasStroke(
        in context: inout GraphicsContext,
        canvasSize: CGSize,
        stroke: PdfInkStroke,
        ptScale: CGFloat
    ) {
        let screenPts: [CGPoint] = stroke.points.compactMap { pair in
            guard pair.count >= 2, pair[0].isFinite, pair[1].isFinite else { return nil }
            let x = CGFloat(min(1.0, max(0.0, pair[0]))) * canvasSize.width
            let y = CGFloat(min(1.0, max(0.0, pair[1]))) * canvasSize.height
            return CGPoint(x: x, y: y)
        }
        guard !screenPts.isEmpty else { return }

        let isHighlighter = stroke.tool == "highlighter"
        let alpha = isHighlighter ? 0.36 : 0.96
        let color = Color(hexString: stroke.colorHex).opacity(alpha)
        let lineW = max(1.2, CGFloat(stroke.lineWidth) * ptScale)

        var subCtx = context
        subCtx.blendMode = isHighlighter ? .multiply : .normal

        if screenPts.count == 1 {
            let p = screenPts[0]
            let r = lineW * 0.5
            let dotRect = CGRect(x: p.x - r, y: p.y - r, width: r * 2.0, height: r * 2.0)
            subCtx.fill(Path(ellipseIn: dotRect), with: .color(color))
        } else {
            var path = Path()
            path.move(to: screenPts[0])
            if screenPts.count == 2 {
                path.addLine(to: screenPts[1])
            } else {
                for i in 1..<(screenPts.count - 1) {
                    let mid = CGPoint(
                        x: (screenPts[i].x + screenPts[i + 1].x) * 0.5,
                        y: (screenPts[i].y + screenPts[i + 1].y) * 0.5
                    )
                    path.addQuadCurve(to: mid, control: screenPts[i])
                }
                if let last = screenPts.last {
                    path.addLine(to: last)
                }
            }
            subCtx.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: lineW, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func eraseStrokesNear(nx: Double, ny: Double) {
        guard var strokes = draftAnnotations[currentPage], !strokes.isEmpty else { return }
        let pw = Double(max(1.0, pagePointSize.width))
        let ph = Double(max(1.0, pagePointSize.height))
        let tx = nx * pw
        let ty = ny * ph

        let beforeCount = strokes.count
        strokes.removeAll { stroke in
            let threshold = max(12.0, stroke.lineWidth * 0.85)
            let threshSq = threshold * threshold
            if stroke.points.count == 1, stroke.points[0].count >= 2 {
                let dx = stroke.points[0][0] * pw - tx
                let dy = stroke.points[0][1] * ph - ty
                return (dx * dx + dy * dy) <= threshSq
            }
            guard stroke.points.count >= 2 else { return false }
            for i in 1..<stroke.points.count {
                let a = stroke.points[i - 1]
                let b = stroke.points[i]
                guard a.count >= 2 && b.count >= 2 else { continue }
                let distSq = pointToSegmentDistSq(
                    px: tx,
                    py: ty,
                    ax: a[0] * pw,
                    ay: a[1] * ph,
                    bx: b[0] * pw,
                    by: b[1] * ph
                )
                if distSq <= threshSq {
                    return true
                }
            }
            return false
        }

        if strokes.count != beforeCount {
            if strokes.isEmpty {
                draftAnnotations.removeValue(forKey: currentPage)
            } else {
                draftAnnotations[currentPage] = strokes
            }
            isDirty = true
        }
    }

    private func pointToSegmentDistSq(
        px: Double,
        py: Double,
        ax: Double,
        ay: Double,
        bx: Double,
        by: Double
    ) -> Double {
        let abx = bx - ax
        let aby = by - ay
        let lenSq = abx * abx + aby * aby
        if lenSq <= 1e-9 {
            let dx = px - ax
            let dy = py - ay
            return dx * dx + dy * dy
        }
        let t = min(1.0, max(0.0, ((px - ax) * abx + (py - ay) * aby) / lenSq))
        let cx = ax + t * abx
        let cy = ay + t * aby
        let dx = px - cx
        let dy = py - cy
        return dx * dx + dy * dy
    }

    private func undoLastStrokeOnCurrentPage() {
        guard var arr = draftAnnotations[currentPage], !arr.isEmpty else { return }
        _ = arr.popLast()
        if arr.isEmpty {
            draftAnnotations.removeValue(forKey: currentPage)
        } else {
            draftAnnotations[currentPage] = arr
        }
        isDirty = true
    }

    private func goToPage(_ nextIdx: Int) {
        let clamped = min(max(0, nextIdx), max(0, pageCount - 1))
        guard clamped != currentPage else { return }
        viewModel.recordUserActivity()
        livePoints.removeAll()
        resetViewport()
        currentPage = clamped
    }

    private func resetViewport() {
        zoomScale = 1.0
        baseZoomScale = 1.0
        panOffset = .zero
        basePanOffset = .zero
    }

    private func cleanedAnnotationsMap() -> [Int: [PdfInkStroke]] {
        var cleaned: [Int: [PdfInkStroke]] = [:]
        for (idx, strokes) in draftAnnotations where idx >= 0 && !strokes.isEmpty {
            cleaned[idx] = strokes
        }
        return cleaned
    }

    private func saveAnnotationsAction() {
        guard !readOnly else { return }
        viewModel.recordUserActivity()
        var updated = activeDoc
        updated.pageCount = max(updated.pageCount, pageCount)
        updated.annotationsByPage = cleanedAnnotationsMap()
        updated.updatedAt = NoteCodec.utcNowIso()
        activeDoc = updated
        isDirty = false
        onSaved(updated)
        onToast?("已保存")
    }

    private func exportAnnotatedPdfAction() {
        guard let rawPdf = pdfRawData, !exportingPdf else { return }
        viewModel.recordUserActivity()
        exportingPdf = true
        let annsSnapshot = cleanedAnnotationsMap()
        let baseFileName = activeDoc.fileName

        Task {
            let exportedURL: URL? = await Task.detached(priority: .userInitiated) {
                guard let outBytes = try? PdfAndImageExporter.renderAnnotatedPdf(
                    originalPdfData: rawPdf,
                    annotationsByPage: annsSnapshot
                ), !outBytes.isEmpty else {
                    return nil
                }
                let safeStem = AppViewModel.sanitizeExportFilename(
                    (baseFileName as NSString).deletingPathExtension,
                    fallback: "文档"
                )
                let tmpDir = AppViewModel.exportsTempDir
                try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                let url = tmpDir.appendingPathComponent("\(safeStem).pdf")
                do {
                    try outBytes.write(to: url, options: .atomic)
                    return url
                } catch {
                    return nil
                }
            }.value

            exportingPdf = false
            if let exportedURL {
                shareItem = PdfExportShareItem(url: exportedURL)
            } else {
                onToast?("导出失败")
            }
        }
    }

    // MARK: - Async PDF Document & Page Bitmap Loading

    private func loadPdfDocument() async {
        loading = true
        loadError = nil
        let v = vault
        let aid = activeDoc.assetId

        let loaded: Result<Data, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let (raw, _) = try v.getAssetBytes(assetId: aid)
                guard !raw.isEmpty else {
                    throw VaultError.notFound("读取文档失败")
                }
                return .success(raw)
            } catch {
                return .failure(error)
            }
        }.value

        switch loaded {
        case .success(let raw):
            guard let docObj = PDFDocument(data: raw) else {
                loading = false
                loadError = "无法解析 PDF"
                return
            }
            if docObj.isLocked {
                loading = false
                loadError = "文件已加密"
                return
            }
            let total = docObj.pageCount
            guard total > 0 else {
                loading = false
                loadError = "文件无有效页面"
                return
            }
            pdfRawData = raw
            pdfDocument = docObj
            pageCount = total
            currentPage = min(currentPage, max(0, total - 1))
            loading = false
        case .failure(let err):
            loading = false
            loadError = err.localizedDescription
        }
    }

    private func renderCurrentPageBitmap() async {
        guard let docObj = pdfDocument,
              currentPage >= 0,
              currentPage < docObj.pageCount,
              let pdfPage = docObj.page(at: currentPage) else {
            return
        }
        let pts = PdfZoneProcessor.uprightPageSize(for: pdfPage)
        pagePointSize = pts

        let rendered: UIImage? = await Task.detached(priority: .userInitiated) {
            Self.renderUprightPageUIImage(pdfPage, maxEdge: 2000)
        }.value

        if let rendered {
            renderedPageImage = rendered
        }
    }

    private nonisolated static func renderUprightPageUIImage(_ page: PDFPage, maxEdge: CGFloat) -> UIImage? {
        guard let cgPage = page.pageRef,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let pts = PdfZoneProcessor.uprightPageSize(for: page)
        let scale = maxEdge / max(1.0, max(pts.width, pts.height))
        let pxW = max(1, Int((pts.width * scale).rounded()))
        let pxH = max(1, Int((pts.height * scale).rounded()))

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.interpolationQuality = .high
        ctx.saveGState()
        ctx.scaleBy(x: CGFloat(pxW) / pts.width, y: CGFloat(pxH) / pts.height)
        ctx.concatenate(page.transform(for: .cropBox))
        ctx.drawPDFPage(cgPage)
        ctx.restoreGState()
        guard let cgImage = ctx.makeImage() else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
