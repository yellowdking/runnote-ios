import PDFKit
import RunNoteCore
import SwiftUI
import UIKit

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
        let (bg, fg): (Color, Color) = {
            switch kind {
            case "sheet":
                return (palette.accent.opacity(0.16), palette.accent)
            case "ppt":
                return (palette.amber.opacity(0.18), palette.amber)
            case "pdf":
                return (palette.danger.opacity(0.15), palette.danger)
            default:
                return (Color(red: 0.23, green: 0.49, blue: 0.85).opacity(0.16), Color(red: 0.23, green: 0.49, blue: 0.85))
            }
        }()
        Text(docKindLabel(kind))
            .font(.system(size: 11.5, weight: .bold))
            .foregroundStyle(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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

private func presentShareSheetForDoc(vault: VaultManager, assetId: String, fileName: String, onToast: ((String) -> Void)?) {
    guard let (raw, _) = try? vault.getAssetBytes(assetId: assetId), !raw.isEmpty else {
        onToast?("读取文档失败")
        return
    }
    let cleanBase = fileName.replacingOccurrences(of: #"[<>:"/\\|?*]"#, with: "_", options: .regularExpression)
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("runnote_doc_share", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    let outURL = tmpDir.appendingPathComponent(cleanBase.isEmpty ? "文档" : cleanBase)
    try? raw.write(to: outURL, options: .atomic)

    guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
          let rootVC = scene.keyWindow?.rootViewController else {
        return
    }
    var topVC = rootVC
    while let presented = topVC.presentedViewController {
        topVC = presented
    }
    let ac = UIActivityViewController(activityItems: [outURL], applicationActivities: nil)
    if let pop = ac.popoverPresentationController {
        pop.sourceView = topVC.view
        pop.sourceRect = CGRect(x: topVC.view.bounds.midX, y: topVC.view.bounds.midY, width: 1, height: 1)
        pop.permittedArrowDirections = []
    }
    topVC.present(ac, animated: true)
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

    @Environment(\.runPalette) private var palette
    @State private var showModal: Bool = false
    @State private var startInEdit: Bool = false

    var body: some View {
        let sizeTxt = OfficeCodec.formatDocSize(doc.sizeBytes)

        HStack(spacing: 10) {
            DocKindBadgeView(kind: doc.docKind)

            VStack(alignment: .leading, spacing: 2) {
                Text(doc.fileName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                if !sizeTxt.isEmpty {
                    Text(sizeTxt)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                presentShareSheetForDoc(vault: vault, assetId: doc.assetId, fileName: doc.fileName, onToast: onToast)
            } label: {
                Text("导出")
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
        .contentShape(Rectangle())
        .onTapGesture {
            startInEdit = false
            showModal = true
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
        .fullScreenCover(isPresented: $showModal) {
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
            .environment(\.runPalette, palette)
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

    @Environment(\.runPalette) private var palette
    @State private var activeDoc: DocAttachmentData
    @State private var loading: Bool = true
    @State private var loadError: String?
    @State private var parsed: ParsedOfficeDocument?
    @State private var pdfRawData: Data?
    @State private var isEditing: Bool = false
    @State private var saving: Bool = false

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
            // Top bar
            HStack(spacing: 10) {
                DocKindBadgeView(kind: parsed?.docKind ?? activeDoc.docKind)

                if isEditing {
                    TextField("文件名", text: $draftName)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Text(activeDoc.fileName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if isEditing {
                    Button {
                        saveEditedDocument()
                    } label: {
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
                            if let p = parsed { syncDraftFromParsed(p) }
                            isEditing = true
                        } label: {
                            Text("编辑")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.accent)
                        }
                    }

                    Button {
                        presentShareSheetForDoc(vault: vault, assetId: activeDoc.assetId, fileName: activeDoc.fileName, onToast: onToast)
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
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.bgSurface)

            Divider().overlay(palette.borderSubtle)

            // Body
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
        .task(id: activeDoc.assetId) {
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
    }

    @ViewBuilder
    private func contentBody(for p: ParsedOfficeDocument) -> some View {
        if p.externalOnly {
            VStack(spacing: 14) {
                Text(activeDoc.fileName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Button {
                    presentShareSheetForDoc(vault: vault, assetId: activeDoc.assetId, fileName: activeDoc.fileName, onToast: onToast)
                } label: {
                    Text("外部打开")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(palette.accent, in: Capsule())
                }
            }
        } else if p.docKind == "pdf" {
            if let pdfRawData {
                InlinePdfKitRepresentable(data: pdfRawData)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                Text("无法加载 PDF")
                    .foregroundStyle(palette.textMuted)
            }
        } else if p.docKind == "sheet" {
            sheetContent(for: p)
        } else if p.docKind == "ppt" {
            pptContent(for: p)
        } else {
            wordContent(for: p)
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
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if p.blocks.isEmpty {
                        Text("（空白文档）")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                    } else {
                        ForEach(Array(p.blocks.enumerated()), id: \.offset) { _, blk in
                            switch blk.type {
                            case "h1":
                                Text(blk.text)
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(palette.textPrimary)
                            case "h2":
                                Text(blk.text)
                                    .font(.system(size: 18.5, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                            case "h3":
                                Text(blk.text)
                                    .font(.system(size: 16.5, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                            case "table":
                                if !blk.rows.isEmpty {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        VStack(spacing: 0) {
                                            ForEach(Array(blk.rows.enumerated()), id: \.offset) { rIdx, r in
                                                HStack(spacing: 0) {
                                                    ForEach(Array(r.enumerated()), id: \.offset) { _, cell in
                                                        Text(cell)
                                                            .font(.system(size: 13, weight: rIdx == 0 ? .semibold : .regular))
                                                            .foregroundStyle(palette.textPrimary)
                                                            .frame(width: 124, alignment: .leading)
                                                            .padding(8)
                                                            .border(palette.borderSubtle, width: 0.5)
                                                    }
                                                }
                                                .background(rIdx == 0 ? palette.bgInset : palette.bgSurface)
                                            }
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                            default:
                                if !blk.text.isEmpty {
                                    Text(blk.text)
                                        .font(.system(size: 15.5))
                                        .foregroundStyle(palette.textPrimary)
                                } else {
                                    Spacer().frame(height: 4)
                                }
                            }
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
            }
        }
    }

    @ViewBuilder
    private func sheetContent(for p: ParsedOfficeDocument) -> some View {
        let sheets = isEditing ? draftSheets : p.sheets
        let safeShIdx = min(max(0, curSheetIdx), max(0, sheets.count - 1))
        let curSheet = sheets.indices.contains(safeShIdx) ? sheets[safeShIdx] : OfficeSheetData(name: "Sheet1", rows: [[""]])
        let rows = curSheet.rows.isEmpty ? [[""]] : curSheet.rows
        let colCount = max(1, rows.map(\.count).max() ?? 1)

        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(sheets.enumerated()), id: \.offset) { idx, sh in
                        let active = (idx == safeShIdx)
                        Button {
                            curSheetIdx = idx
                        } label: {
                            Text(sh.name)
                                .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? palette.onAccent : palette.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(active ? palette.accent : palette.bgSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(active ? palette.accent : palette.borderSubtle, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    if isEditing {
                        Button("+ 行") {
                            guard draftSheets.indices.contains(safeShIdx) else { return }
                            draftSheets[safeShIdx].rows.append(Array(repeating: "", count: colCount))
                        }
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.bgSurface, in: Capsule())

                        Button("+ 列") {
                            guard draftSheets.indices.contains(safeShIdx) else { return }
                            draftSheets[safeShIdx].rows = rows.map { r in
                                r + Array(repeating: "", count: max(0, colCount - r.count)) + [""]
                            }
                        }
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.bgSurface, in: Capsule())

                        if p.format == "xlsx" {
                            Button("+ 表") {
                                draftSheets.append(OfficeSheetData(name: "Sheet\(draftSheets.count + 1)", rows: [["", ""], ["", ""]]))
                                curSheetIdx = draftSheets.count - 1
                            }
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.bgSurface, in: Capsule())
                        }
                    }
                }
            }

            ScrollView([.vertical, .horizontal]) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Text("#")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.textMuted)
                            .frame(width: 42, height: 32)
                            .background(palette.bgInset)
                            .border(palette.borderSubtle, width: 0.5)

                        ForEach(0..<colCount, id: \.self) { c in
                            Text(OfficeCodec.colIndexToLetters(c))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.textMuted)
                                .frame(width: 116, height: 32)
                                .background(palette.bgInset)
                                .border(palette.borderSubtle, width: 0.5)
                        }
                    }

                    ForEach(0..<rows.count, id: \.self) { rIdx in
                        HStack(spacing: 0) {
                            Text("\(rIdx + 1)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.textMuted)
                                .frame(width: 42, minHeight: 36)
                                .background(palette.bgInset)
                                .border(palette.borderSubtle, width: 0.5)

                            ForEach(0..<colCount, id: \.self) { cIdx in
                                let val = (rIdx < rows.count && cIdx < rows[rIdx].count) ? rows[rIdx][cIdx] : ""
                                if isEditing {
                                    TextField("", text: Binding(
                                        get: {
                                            guard draftSheets.indices.contains(safeShIdx),
                                                  rIdx < draftSheets[safeShIdx].rows.count,
                                                  cIdx < draftSheets[safeShIdx].rows[rIdx].count else { return val }
                                            return draftSheets[safeShIdx].rows[rIdx][cIdx]
                                        },
                                        set: { nextVal in
                                            guard draftSheets.indices.contains(safeShIdx) else { return }
                                            while draftSheets[safeShIdx].rows.count <= rIdx {
                                                draftSheets[safeShIdx].rows.append(Array(repeating: "", count: colCount))
                                            }
                                            while draftSheets[safeShIdx].rows[rIdx].count <= cIdx {
                                                draftSheets[safeShIdx].rows[rIdx].append("")
                                            }
                                            draftSheets[safeShIdx].rows[rIdx][cIdx] = nextVal
                                        }
                                    ))
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.textPrimary)
                                    .padding(.horizontal, 8)
                                    .frame(width: 116, minHeight: 36)
                                    .border(palette.borderSubtle, width: 0.5)
                                } else {
                                    Text(val)
                                        .font(.system(size: 13))
                                        .foregroundStyle(palette.textPrimary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .frame(width: 116, minHeight: 36, alignment: .leading)
                                        .border(palette.borderSubtle, width: 0.5)
                                }
                            }
                        }
                    }
                }
                .background(palette.bgSurface)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    @ViewBuilder
    private func pptContent(for p: ParsedOfficeDocument) -> some View {
        let slides = isEditing ? draftSlides : p.slides
        let safeIdx = min(max(0, curSlideIdx), max(0, slides.count - 1))
        let curSlide = slides.indices.contains(safeIdx) ? slides[safeIdx] : OfficeSlideData(title: "", body: "")

        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(0..<slides.count, id: \.self) { i in
                        let active = (i == safeIdx)
                        Button {
                            curSlideIdx = i
                        } label: {
                            Text("第 \(i + 1) 页")
                                .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? palette.onAccent : palette.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(active ? palette.accent : palette.bgSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(active ? palette.accent : palette.borderSubtle, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    if isEditing {
                        Button("+ 页") {
                            let insertIdx = min(draftSlides.count, safeIdx + 1)
                            draftSlides.insert(OfficeSlideData(title: "", body: ""), at: insertIdx)
                            curSlideIdx = insertIdx
                        }
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.bgSurface, in: Capsule())

                        if draftSlides.count > 1 {
                            Button("删页") {
                                guard draftSlides.indices.contains(safeIdx) else { return }
                                draftSlides.remove(at: safeIdx)
                                curSlideIdx = max(0, safeIdx - 1)
                            }
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.danger)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.bgSurface, in: Capsule())
                        }
                    }
                }
            }

            if isEditing {
                TextField("页标题", text: Binding(
                    get: { draftSlides.indices.contains(safeIdx) ? draftSlides[safeIdx].title : "" },
                    set: { if draftSlides.indices.contains(safeIdx) { draftSlides[safeIdx].title = $0 } }
                ))
                .font(.system(size: 16, weight: .semibold))
                .padding(12)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.borderSubtle, lineWidth: 1))

                TextEditor(text: Binding(
                    get: { draftSlides.indices.contains(safeIdx) ? draftSlides[safeIdx].body : "" },
                    set: { if draftSlides.indices.contains(safeIdx) { draftSlides[safeIdx].body = $0 } }
                ))
                .font(.system(size: 15))
                .padding(10)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.borderSubtle, lineWidth: 1))
            } else {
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

                    Text("\(safeIdx + 1) / \(slides.count)")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textMuted)

                    Button("下一页") {
                        if curSlideIdx < slides.count - 1 { curSlideIdx += 1 }
                    }
                    .disabled(curSlideIdx >= slides.count - 1)
                }
                .padding(.bottom, 6)
            }
        }
    }

    private func saveEditedDocument() {
        guard let p = parsed else { return }
        saving = true
        let cleanName = draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? activeDoc.fileName : draftName.trimmingCharacters(in: .whitespacesAndNewlines)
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
