import PDFKit
import RunNoteCore
import SwiftUI
import UIKit

private extension View {
    func boxWidth(_ w: CGFloat, align: Alignment = .center) -> some View {
        frame(width: w, alignment: align)
    }

    func boxSize(_ w: CGFloat, _ h: CGFloat) -> some View {
        frame(width: w, height: h)
    }

    func gridCellBox(width: CGFloat, minHeight: CGFloat, alignment: Alignment = .center) -> some View {
        frame(width: width, alignment: alignment)
            .frame(minHeight: minHeight)
    }
}

private func docKindLabel(_ kind: String) -> String {
    switch kind {
    case "sheet": return "表格"
    case "ppt": return "演示"
    case "pdf": return "PDF"
    default: return "文档"
    }
}

private struct DocKindBadgeView: View {
    let kind: String
    @Environment(\.runPalette) private var palette

    var body: some View {
        let pair = badgeColors(for: kind)
        HStack(spacing: 4) {
            Image(systemName: badgeSymbol(for: kind))
                .font(.system(size: 11, weight: .semibold))
            Text(docKindLabel(kind))
                .font(.system(size: 11.5, weight: .bold))
        }
        .foregroundStyle(pair.fg)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(pair.bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func badgeSymbol(for kind: String) -> String {
        switch kind {
        case "sheet": return "tablecells"
        case "ppt": return "play.rectangle"
        case "pdf": return "doc.richtext.fill"
        default: return "doc.text"
        }
    }

    private func badgeColors(for kind: String) -> (bg: Color, fg: Color) {
        switch kind {
        case "sheet":
            return (palette.accent.opacity(0.16), palette.accent)
        case "ppt":
            return (palette.amber.opacity(0.18), palette.amber)
        case "pdf":
            let coralRed = Color(red: 0.89, green: 0.33, blue: 0.31)
            return (coralRed.opacity(0.16), coralRed)
        default:
            let docBlue = Color(red: 0.23, green: 0.49, blue: 0.85)
            return (docBlue.opacity(0.16), docBlue)
        }
    }
}

private struct InlinePdfKitRepresentable: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document == nil {
            uiView.document = PDFDocument(data: data)
        }
    }
}

private struct DocShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

private func prepareDocShareItem(
    vault: VaultManager,
    assetId: String,
    fileName: String,
    docKind: String = "doc",
    annotationsByPage: [Int: [PdfInkStroke]] = [:],
    onToast: ((String) -> Void)?
) -> DocShareItem? {
    guard let (raw, _) = try? vault.getAssetBytes(assetId: assetId), !raw.isEmpty else {
        onToast?("读取文档失败")
        return nil
    }
    let payloadData: Data
    if docKind == "pdf", !annotationsByPage.isEmpty,
       let rendered = try? PdfAndImageExporter.renderAnnotatedPdf(
           originalPdfData: raw,
           annotationsByPage: annotationsByPage
       ) {
        payloadData = rendered
    } else {
        payloadData = raw
    }
    let ltStr = String(Unicode.Scalar(60 as UInt8))
    let gtStr = String(Unicode.Scalar(62 as UInt8))
    let badChars = CharacterSet(charactersIn: ltStr + gtStr + ":\"/\\|?*")
    let cleanBase = fileName.components(separatedBy: badChars).joined(separator: "_")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("runnote_doc_share", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    let fallbackBase = docKind == "pdf" ? "文档.pdf" : "文档"
    let safeName = (cleanBase.isEmpty || cleanBase == "." || cleanBase == "..") ? fallbackBase : cleanBase
    let outURL = tmpDir.appendingPathComponent(safeName)
    do {
        try payloadData.write(to: outURL, options: .atomic)
        return DocShareItem(url: outURL)
    } catch {
        onToast?("导出文档失败")
        return nil
    }
}

struct InlineDocAttachmentCard: View {
    let doc: DocAttachmentData
    let vault: VaultManager
    var readOnly: Bool = false
    var autoOpenEditor: Bool = false
    var onAutoOpenConsumed: (() -> Void)? = nil
    var onUpdateDoc: ((DocAttachmentData) -> Void)? = nil
    var onRemoveDoc: (() -> Void)? = nil
    var onToast: ((String) -> Void)? = nil

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showModal: Bool = false
    @State private var startInEdit: Bool = false
    @State private var shareItem: DocShareItem?
    @State private var lazyPdfPageCount: Int = 0

    var body: some View {
        cardRow
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.recordUserActivity()
                startInEdit = false
                showModal = true
            }
            .task(id: doc.assetId) {
                guard doc.docKind == "pdf", doc.pageCount <= 0 else { return }
                let v = vault
                let aid = doc.assetId
                let count = await Task.detached(priority: .utility) { () -> Int in
                    guard let (raw, _) = try? v.getAssetBytes(assetId: aid) else { return 0 }
                    return PdfAndImageExporter.inspectPdfMetadata(raw).pageCount
                }.value
                if count > 0 {
                    lazyPdfPageCount = count
                }
            }
            .onAppear {
                if autoOpenEditor && !readOnly {
                    startInEdit = true
                    showModal = true
                    onAutoOpenConsumed?()
                }
            }
            .onChange(of: autoOpenEditor) { next in
                if next && !readOnly {
                    startInEdit = true
                    showModal = true
                    onAutoOpenConsumed?()
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityShareSheet(items: [item.url])
            }
            .fullScreenCover(isPresented: $showModal) {
                if doc.docKind == "pdf" {
                    PdfInlineAnnotatorSheet(
                        doc: doc,
                        vault: vault,
                        readOnly: readOnly,
                        onSaved: { updated in
                            onUpdateDoc?(updated)
                        },
                        onDismiss: {
                            showModal = false
                        },
                        onToast: onToast
                    )
                    .environmentObject(viewModel)
                    .environment(\.runPalette, palette)
                } else {
                    DocPreviewAndEditSheet(
                        doc: doc,
                        vault: vault,
                        readOnly: readOnly,
                        startInEditMode: startInEdit,
                        onSaved: { updated in
                            onUpdateDoc?(updated)
                        },
                        onDismiss: {
                            showModal = false
                            startInEdit = false
                        },
                        onToast: onToast
                    )
                    .environmentObject(viewModel)
                    .environment(\.runPalette, palette)
                }
            }
    }

    private var cardRow: some View {
        let sizeTxt = OfficeCodec.formatDocSize(doc.sizeBytes)
        let effPages = doc.pageCount > 0 ? doc.pageCount : lazyPdfPageCount
        let metaTxt: String = {
            if doc.docKind == "pdf" {
                var parts: [String] = []
                if effPages > 0 { parts.append("\(effPages) 页") }
                if !sizeTxt.isEmpty { parts.append(sizeTxt) }
                return parts.joined(separator: " · ")
            }
            return sizeTxt
        }()
        return HStack(spacing: 10) {
            DocKindBadgeView(kind: doc.docKind)

            VStack(alignment: .leading, spacing: 2) {
                Text(doc.fileName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                if !metaTxt.isEmpty {
                    Text(metaTxt)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                shareItem = prepareDocShareItem(
                    vault: vault,
                    assetId: doc.assetId,
                    fileName: doc.fileName,
                    docKind: doc.docKind,
                    annotationsByPage: doc.annotationsByPage,
                    onToast: onToast
                )
            } label: {
                Text(doc.docKind == "pdf" ? "导出 PDF" : "导出")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)

            if !readOnly, let onRemoveDoc {
                Button(action: onRemoveDoc) {
                    Text("删除")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.danger)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }
}

private struct WordBlockItemView: View {
    let block: OfficeDocBlock
    @Environment(\.runPalette) private var palette

    var body: some View {
        switch block.type {
        case "h1":
            Text(block.text)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(palette.textPrimary)
        case "h2":
            Text(block.text)
                .font(.system(size: 18.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
        case "h3":
            Text(block.text)
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
        case "table":
            WordTableBlockView(rows: block.rows)
        default:
            if !block.text.isEmpty {
                Text(block.text)
                    .font(.system(size: 15.5))
                    .foregroundStyle(palette.textPrimary)
            } else {
                Spacer().frame(height: 4)
            }
        }
    }
}

private struct WordTableBlockView: View {
    let rows: [[String]]
    @Environment(\.runPalette) private var palette

    var body: some View {
        if !rows.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(0..<rows.count, id: \.self) { rIdx in
                        wordTableRow(rIdx: rIdx, cells: rows[rIdx])
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func wordTableRow(rIdx: Int, cells: [String]) -> some View {
        let rowBg: Color = (rIdx == 0) ? palette.bgInset : palette.bgSurface
        let weight: Font.Weight = (rIdx == 0) ? .semibold : .regular
        return HStack(spacing: 0) {
            ForEach(0..<cells.count, id: \.self) { cIdx in
                Text(cells[cIdx])
                    .font(.system(size: 13, weight: weight))
                    .foregroundStyle(palette.textPrimary)
                    .boxWidth(124, align: .leading)
                    .padding(8)
                    .border(palette.borderSubtle, width: 0.5)
            }
        }
        .background(rowBg)
    }
}

private struct SheetTabPillButton: View {
    let title: String
    let active: Bool
    let action: () -> Void
    @Environment(\.runPalette) private var palette

    var body: some View {
        let fg: Color = active ? palette.onAccent : palette.textPrimary
        let bg: Color = active ? palette.accent : palette.bgSurface
        let stroke: Color = active ? palette.accent : palette.borderSubtle
        let weight: Font.Weight = active ? .semibold : .regular
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: weight))
                .foregroundStyle(fg)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(bg, in: Capsule())
                .overlay(Capsule().strokeBorder(stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct SheetActionPillButton: View {
    let title: String
    var isDanger: Bool = false
    let action: () -> Void
    @Environment(\.runPalette) private var palette

    var body: some View {
        let fg: Color = isDanger ? palette.danger : palette.textPrimary
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(fg)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.bgSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct SheetHeaderRowView: View {
    let colCount: Int
    @Environment(\.runPalette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            Text("#")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.textMuted)
                .boxSize(42, 32)
                .background(palette.bgInset)
                .border(palette.borderSubtle, width: 0.5)

            ForEach(0..<colCount, id: \.self) { c in
                Text(OfficeCodec.colIndexToLetters(c))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.textMuted)
                    .boxSize(116, 32)
                    .background(palette.bgInset)
                    .border(palette.borderSubtle, width: 0.5)
            }
        }
    }
}

private struct SheetDataCellView: View {
    let isEditing: Bool
    let textValue: String
    let editBinding: Binding<String>
    @Environment(\.runPalette) private var palette

    var body: some View {
        if isEditing {
            TextField("", text: editBinding)
                .font(.system(size: 13))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 8)
                .gridCellBox(width: 116, minHeight: 36)
                .border(palette.borderSubtle, width: 0.5)
        } else {
            Text(textValue)
                .font(.system(size: 13))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .gridCellBox(width: 116, minHeight: 36, alignment: .leading)
                .border(palette.borderSubtle, width: 0.5)
        }
    }
}

struct DocPreviewAndEditSheet: View {
    let doc: DocAttachmentData
    let vault: VaultManager
    let readOnly: Bool
    let startInEditMode: Bool
    let onSaved: (DocAttachmentData) -> Void
    let onDismiss: () -> Void
    let onToast: ((String) -> Void)?

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var activeDoc: DocAttachmentData
    @State private var loading: Bool = true
    @State private var loadError: String?
    @State private var parsed: ParsedOfficeDocument?
    @State private var pdfRawData: Data?
    @State private var isEditing: Bool = false
    @State private var saving: Bool = false
    @State private var shareItem: DocShareItem?

    @State private var draftName: String
    @State private var draftText: String = ""
    @State private var draftSheets: [OfficeSheetData] = []
    @State private var draftSlides: [OfficeSlideData] = []
    @State private var curSheetIdx: Int = 0
    @State private var curSlideIdx: Int = 0

    init(
        doc: DocAttachmentData,
        vault: VaultManager,
        readOnly: Bool,
        startInEditMode: Bool,
        onSaved: @escaping (DocAttachmentData) -> Void,
        onDismiss: @escaping () -> Void,
        onToast: ((String) -> Void)?
    ) {
        self.doc = doc
        self.vault = vault
        self.readOnly = readOnly
        self.startInEditMode = startInEditMode
        self.onSaved = onSaved
        self.onDismiss = onDismiss
        self.onToast = onToast
        self._activeDoc = State(initialValue: doc)
        self._draftName = State(initialValue: doc.fileName)
    }

    private func syncDraftFromParsed(_ p: ParsedOfficeDocument) {
        draftName = activeDoc.fileName
        draftText = p.editableText
        draftSheets = p.sheets.isEmpty ? [OfficeSheetData(name: "Sheet1", rows: [[""]])] : p.sheets
        draftSlides = p.slides.isEmpty ? [OfficeSlideData(title: "", body: "")] : p.slides
        curSheetIdx = min(curSheetIdx, max(0, draftSheets.count - 1))
        curSlideIdx = min(curSlideIdx, max(0, draftSlides.count - 1))
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider().overlay(palette.borderSubtle)
            mainBodyArea
        }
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
            await loadDocumentTask()
        }
    }

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            DocKindBadgeView(kind: parsed?.docKind ?? activeDoc.docKind)
            titleFieldOrLabel
            headerActionButtons
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.bgSurface)
    }

    @ViewBuilder
    private var titleFieldOrLabel: some View {
        if isEditing {
            TextField("文件名", text: $draftName)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.bgInset, in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: draftName) { _ in viewModel.recordUserActivity() }
        } else {
            Text(activeDoc.fileName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var headerActionButtons: some View {
        if isEditing {
            Button(action: saveEditedDocument) {
                Text("保存")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.accent, in: Capsule())
            }
            .disabled(saving)

            Button {
                if let p = parsed { syncDraftFromParsed(p) }
                isEditing = false
            } label: {
                Text("取消")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.textSecondary)
            }
        } else {
            if parsed?.editable == true && !readOnly {
                Button {
                    viewModel.recordUserActivity()
                    if let p = parsed { syncDraftFromParsed(p) }
                    isEditing = true
                } label: {
                    Text("编辑")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }

            Button {
                shareItem = prepareDocShareItem(vault: vault, assetId: activeDoc.assetId, fileName: activeDoc.fileName, onToast: onToast)
            } label: {
                Text("导出")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.textSecondary)
            }

            Button(action: onDismiss) {
                Text("关闭")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.textSecondary)
            }
        }
    }

    private var mainBodyArea: some View {
        ZStack {
            palette.bgApp.ignoresSafeArea()

            if loading {
                ProgressView()
            } else if let loadError {
                Text(loadError)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.danger)
                    .padding()
            } else if let p = parsed {
                contentBody(for: p)
                    .padding(14)
            }
        }
    }

    private func loadDocumentTask() async {
        loading = true
        loadError = nil
        let v = vault
        let aid = activeDoc.assetId
        let fname = activeDoc.fileName
        let hintMime = activeDoc.mime
        let loaded: Result<(ParsedOfficeDocument, Data?), Error> = await Task.detached(priority: .userInitiated) {
            do {
                let (raw, storedMime) = try v.getAssetBytes(assetId: aid)
                let effMime = hintMime.isEmpty ? storedMime : hintMime
                let p = try OfficeCodec.parseBytes(raw, fileName: fname, mime: effMime)
                let pdfBytes: Data? = (p.docKind == "pdf") ? raw : nil
                return .success((p, pdfBytes))
            } catch {
                return .failure(error)
            }
        }.value
        loading = false
        switch loaded {
        case .success(let (p, pdfBytes)):
            parsed = p
            pdfRawData = pdfBytes
            syncDraftFromParsed(p)
            if startInEditMode && p.editable && !readOnly {
                isEditing = true
            }
        case .failure(let err):
            loadError = err.localizedDescription
        }
    }

    @ViewBuilder
    private func contentBody(for p: ParsedOfficeDocument) -> some View {
        if p.externalOnly {
            externalFallbackView
        } else if p.docKind == "pdf" {
            pdfPreviewBody
        } else if p.docKind == "sheet" {
            sheetContent(for: p)
        } else if p.docKind == "ppt" {
            pptContent(for: p)
        } else {
            wordContent(for: p)
        }
    }

    private var externalFallbackView: some View {
        VStack(spacing: 14) {
            Text(activeDoc.fileName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
            Button {
                shareItem = prepareDocShareItem(vault: vault, assetId: activeDoc.assetId, fileName: activeDoc.fileName, onToast: onToast)
            } label: {
                Text("外部打开")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.onAccent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(palette.accent, in: Capsule())
            }
        }
    }

    @ViewBuilder
    private var pdfPreviewBody: some View {
        if let pdfRawData {
            InlinePdfKitRepresentable(data: pdfRawData)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            Text("无法加载 PDF")
                .foregroundStyle(palette.textMuted)
        }
    }

    @ViewBuilder
    private func wordContent(for p: ParsedOfficeDocument) -> some View {
        if isEditing {
            TextEditor(text: $draftText)
                .font(.system(size: 15))
                .foregroundStyle(palette.textPrimary)
                .padding(10)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(palette.borderSubtle, lineWidth: 1)
                )
                .onChange(of: draftText) { _ in viewModel.recordUserActivity() }
                .runAdaptiveColumn(maxWidth: RunNoteAdaptiveLayout.maxReadingWidth, isRegular: horizontalSizeClass == .regular)
        } else {
            wordPreviewScroll(blocks: p.blocks)
        }
    }

    private func wordPreviewScroll(blocks: [OfficeDocBlock]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if blocks.isEmpty {
                    Text("（空白文档）")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textMuted)
                } else {
                    ForEach(0..<blocks.count, id: \.self) { idx in
                        WordBlockItemView(block: blocks[idx])
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.borderSubtle, lineWidth: 1)
            )
            .runAdaptiveColumn(maxWidth: RunNoteAdaptiveLayout.maxReadingWidth, isRegular: horizontalSizeClass == .regular)
        }
    }

    private func sheetCellBinding(sheetIdx: Int, rIdx: Int, cIdx: Int, colCount: Int, fallback: String) -> Binding<String> {
        Binding<String>(
            get: {
                guard draftSheets.indices.contains(sheetIdx),
                      rIdx < draftSheets[sheetIdx].rows.count,
                      cIdx < draftSheets[sheetIdx].rows[rIdx].count else {
                    return fallback
                }
                return draftSheets[sheetIdx].rows[rIdx][cIdx]
            },
            set: { nextVal in
                viewModel.recordUserActivity()
                guard draftSheets.indices.contains(sheetIdx) else { return }
                while draftSheets[sheetIdx].rows.count <= rIdx {
                    draftSheets[sheetIdx].rows.append(Array(repeating: "", count: colCount))
                }
                while draftSheets[sheetIdx].rows[rIdx].count <= cIdx {
                    draftSheets[sheetIdx].rows[rIdx].append("")
                }
                draftSheets[sheetIdx].rows[rIdx][cIdx] = nextVal
            }
        )
    }

    private func sheetContent(for p: ParsedOfficeDocument) -> some View {
        let sheets = isEditing ? draftSheets : p.sheets
        let safeShIdx = min(max(0, curSheetIdx), max(0, sheets.count - 1))
        let curSheet = sheets.indices.contains(safeShIdx) ? sheets[safeShIdx] : OfficeSheetData(name: "Sheet1", rows: [[""]])
        let rows = curSheet.rows.isEmpty ? [[""]] : curSheet.rows
        let colCount = max(1, rows.map(\.count).max() ?? 1)

        return VStack(spacing: 10) {
            sheetToolbar(sheets: sheets, safeShIdx: safeShIdx, rows: rows, colCount: colCount, format: p.format)
            sheetGrid(safeShIdx: safeShIdx, rows: rows, colCount: colCount)
        }
    }

    private func sheetToolbar(
        sheets: [OfficeSheetData],
        safeShIdx: Int,
        rows: [[String]],
        colCount: Int,
        format: String
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(0..<sheets.count, id: \.self) { idx in
                    SheetTabPillButton(title: sheets[idx].name, active: idx == safeShIdx) {
                        viewModel.recordUserActivity()
                        curSheetIdx = idx
                    }
                }

                if isEditing {
                    SheetActionPillButton(title: "+ 行") {
                        viewModel.recordUserActivity()
                        guard draftSheets.indices.contains(safeShIdx),
                              draftSheets[safeShIdx].rows.count < OfficeCodec.maxSheetRows else { return }
                        draftSheets[safeShIdx].rows.append(Array(repeating: "", count: colCount))
                    }

                    SheetActionPillButton(title: "+ 列") {
                        viewModel.recordUserActivity()
                        guard draftSheets.indices.contains(safeShIdx),
                              colCount < OfficeCodec.maxSheetCols else { return }
                        draftSheets[safeShIdx].rows = rows.map { r in
                            r + Array(repeating: "", count: max(0, colCount - r.count)) + [""]
                        }
                    }

                    if format == "xlsx" {
                        SheetActionPillButton(title: "+ 表") {
                            viewModel.recordUserActivity()
                            draftSheets.append(OfficeSheetData(name: "Sheet\(draftSheets.count + 1)", rows: [["", ""], ["", ""]]))
                            curSheetIdx = draftSheets.count - 1
                        }
                    }
                }
            }
        }
    }

    private func sheetGrid(safeShIdx: Int, rows: [[String]], colCount: Int) -> some View {
        let totalWidth = 42 + CGFloat(colCount) * 116
        return ScrollView([.vertical, .horizontal]) {
            LazyVStack(spacing: 0) {
                SheetHeaderRowView(colCount: colCount)
                ForEach(0..<rows.count, id: \.self) { rIdx in
                    sheetDataRow(safeShIdx: safeShIdx, rIdx: rIdx, row: rows[rIdx], colCount: colCount)
                }
            }
            .boxWidth(totalWidth)
            .background(palette.bgSurface)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private func sheetDataRow(safeShIdx: Int, rIdx: Int, row: [String], colCount: Int) -> some View {
        HStack(spacing: 0) {
            Text("\(rIdx + 1)")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textMuted)
                .gridCellBox(width: 42, minHeight: 36)
                .background(palette.bgInset)
                .border(palette.borderSubtle, width: 0.5)

            ForEach(0..<colCount, id: \.self) { cIdx in
                let val = (cIdx < row.count) ? row[cIdx] : ""
                let bnd = sheetCellBinding(sheetIdx: safeShIdx, rIdx: rIdx, cIdx: cIdx, colCount: colCount, fallback: val)
                SheetDataCellView(isEditing: isEditing, textValue: val, editBinding: bnd)
            }
        }
    }

    private func slideTitleBinding(safeIdx: Int) -> Binding<String> {
        Binding<String>(
            get: { draftSlides.indices.contains(safeIdx) ? draftSlides[safeIdx].title : "" },
            set: { next in
                viewModel.recordUserActivity()
                if draftSlides.indices.contains(safeIdx) {
                    draftSlides[safeIdx].title = next
                }
            }
        )
    }

    private func slideBodyBinding(safeIdx: Int) -> Binding<String> {
        Binding<String>(
            get: { draftSlides.indices.contains(safeIdx) ? draftSlides[safeIdx].body : "" },
            set: { next in
                viewModel.recordUserActivity()
                if draftSlides.indices.contains(safeIdx) {
                    draftSlides[safeIdx].body = next
                }
            }
        )
    }

    private func pptContent(for p: ParsedOfficeDocument) -> some View {
        let slides = isEditing ? draftSlides : p.slides
        let safeIdx = min(max(0, curSlideIdx), max(0, slides.count - 1))
        let curSlide = slides.indices.contains(safeIdx) ? slides[safeIdx] : OfficeSlideData(title: "", body: "")

        return VStack(spacing: 12) {
            pptToolbar(slidesCount: slides.count, safeIdx: safeIdx)
            if isEditing {
                pptEditorFields(safeIdx: safeIdx)
            } else {
                pptPreviewCard(curSlide: curSlide, safeIdx: safeIdx, totalCount: slides.count)
            }
        }
    }

    private func pptToolbar(slidesCount: Int, safeIdx: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(0..<slidesCount, id: \.self) { i in
                    SheetTabPillButton(title: "第 \(i + 1) 页", active: i == safeIdx) {
                        curSlideIdx = i
                    }
                }

                if isEditing {
                    SheetActionPillButton(title: "+ 页") {
                        viewModel.recordUserActivity()
                        let insertIdx = min(draftSlides.count, safeIdx + 1)
                        draftSlides.insert(OfficeSlideData(title: "", body: ""), at: insertIdx)
                        curSlideIdx = insertIdx
                    }

                    if draftSlides.count > 1 {
                        SheetActionPillButton(title: "删页", isDanger: true) {
                            viewModel.recordUserActivity()
                            guard draftSlides.indices.contains(safeIdx) else { return }
                            draftSlides.remove(at: safeIdx)
                            curSlideIdx = max(0, safeIdx - 1)
                        }
                    }
                }
            }
        }
    }

    private func pptEditorFields(safeIdx: Int) -> some View {
        VStack(spacing: 12) {
            TextField("页标题", text: slideTitleBinding(safeIdx: safeIdx))
                .font(.system(size: 16, weight: .semibold))
                .padding(12)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.borderSubtle, lineWidth: 1))

            TextEditor(text: slideBodyBinding(safeIdx: safeIdx))
                .font(.system(size: 15))
                .padding(10)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.borderSubtle, lineWidth: 1))
        }
    }

    private func pptPreviewCard(curSlide: OfficeSlideData, safeIdx: Int, totalCount: Int) -> some View {
        VStack(spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(curSlide.title.isEmpty ? "第 \(safeIdx + 1) 页" : curSlide.title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                    if !curSlide.body.isEmpty {
                        Text(curSlide.body)
                            .font(.system(size: 16))
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)
                .padding(24)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(palette.borderSubtle, lineWidth: 1))
            }

            HStack(spacing: 16) {
                Button("上一页") {
                    if curSlideIdx > 0 { curSlideIdx -= 1 }
                }
                .disabled(curSlideIdx <= 0)

                Text("\(safeIdx + 1) / \(totalCount)")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textMuted)

                Button("下一页") {
                    if curSlideIdx < totalCount - 1 { curSlideIdx += 1 }
                }
                .disabled(curSlideIdx >= totalCount - 1)
            }
            .padding(.bottom, 6)
        }
    }

    private func saveEditedDocument() {
        viewModel.recordUserActivity()
        guard let p = parsed else { return }
        saving = true
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = trimmed.isEmpty ? activeDoc.fileName : trimmed
        let docKind = p.docKind
        let origMime = activeDoc.mime
        let textSnap = draftText
        let sheetsSnap = draftSheets
        let slidesSnap = draftSlides
        let v = vault
        let curId = activeDoc.id

        Task {
            let savedRes: Result<(DocAttachmentData, ParsedOfficeDocument), Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let built = try OfficeCodec.buildEditedBytes(
                        docKind: docKind,
                        fileName: cleanName,
                        mime: origMime,
                        editableText: textSnap,
                        sheets: sheetsSnap,
                        slides: slidesSnap
                    )
                    let saved = try v.saveAsset(rawBytes: built.data, mime: built.mime, transcodeIfNeeded: false)
                    let reparsed = try OfficeCodec.parseBytes(built.data, fileName: built.fileName, mime: saved.mime)
                    let nextDoc = DocAttachmentData(
                        id: curId,
                        assetId: saved.assetId,
                        fileName: built.fileName,
                        mime: saved.mime,
                        docKind: OfficeCodec.classifyDocKind(fileName: built.fileName, mime: saved.mime),
                        sizeBytes: Int64(built.data.count),
                        updatedAt: NoteCodec.utcNowIso()
                    )
                    return .success((nextDoc, reparsed))
                } catch {
                    return .failure(error)
                }
            }.value

            saving = false
            switch savedRes {
            case .success(let (nextDoc, reparsed)):
                activeDoc = nextDoc
                parsed = reparsed
                syncDraftFromParsed(reparsed)
                isEditing = false
                onSaved(nextDoc)
                onToast?("已保存")
            case .failure(let err):
                onToast?(err.localizedDescription)
            }
        }
    }
}
