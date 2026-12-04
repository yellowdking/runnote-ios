import AVFoundation
import PhotosUI
import RunNoteCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

public struct TextNoteEditorView: View {
    public let showBackButton: Bool
    public let onToggleSidebar: (() -> Void)?
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette

    @State private var currentNote: Note
    @State private var title: String
    @State private var markdownBody: String
    @State private var embeds: [TextEmbedItem]
    @State private var linkedDiagrams: [LinkedDiagramEmbed]
    @State private var editorMode: String = "edit" // "edit" | "preview"
    @State private var saveStatus: String = "已保存"
    @State private var isDirty: Bool = false
    @State private var isDeleted: Bool = false
    @State private var suppressNextAutoSave: Bool = false
    @State private var flushToken = UUID()

    @State private var showMetaSheet: Bool = false
    @State private var showCameraSheet: Bool = false
    @State private var cameraForRectify: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showOcrPicker: Bool = false
    @State private var showOcrFileImporter: Bool = false
    @State private var ocrBusy: Bool = false
    @State private var ocrDraft: OcrDraftPayload?
    @State private var activeDraftAssetIds: [String] = []
    @State private var alreadyAutoIndexedDraftText: String = ""
    @State private var perspectiveCropReq: PerspectiveCropRequest?
    @State private var scopedPdfDoc: ScopedPdfDocument?
    @State private var previewAssetId: String?
    @State private var debounceTask: Task<Void, Never>?

    public init(note: Note, showBackButton: Bool = true, onToggleSidebar: (() -> Void)? = nil) {
        self.showBackButton = showBackButton
        self.onToggleSidebar = onToggleSidebar
        let mdRaw = note.content["markdown"]?.stringValue
        let htmlRaw = note.content["html"]?.stringValue ?? ""
        let resolvedMd = NoteCodec.stripLegacyDiagramFooterMarkdown(
            (mdRaw?.isEmpty == false) ? mdRaw! : NoteCodec.htmlToMarkdown(htmlRaw)
        )
        self._currentNote = State(initialValue: note)
        self._title = State(initialValue: note.title)
        self._markdownBody = State(initialValue: resolvedMd)
        self._embeds = State(initialValue: NoteCodec.extractTextEmbeds(content: note.content, markdown: resolvedMd))
        self._linkedDiagrams = State(initialValue: NoteCodec.extractLinkedDiagrams(content: note.content))
    }

    public var body: some View {
        VStack(spacing: 0) {
            editorTopBar
            Divider().overlay(palette.borderSubtle)

            // Sticky Title + Edit/Preview Toggle
            HStack(spacing: 10) {
                TextField("标题", text: $title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .textFieldStyle(.plain)
                    .onChange(of: title) { _ in scheduleAutoSave() }

                PillSegmentedControl(
                    options: [("edit", "编辑"), ("preview", "预览")],
                    selectedKey: editorMode
                ) { next in
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    editorMode = next
                }
                .frame(width: 118)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(palette.bgApp)

            if !embeds.isEmpty && editorMode == "edit" {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(embeds) { item in
                            TextEmbedThumbCard(
                                assetId: item.assetId,
                                vault: viewModel.vault,
                                ocrBusy: ocrBusy,
                                onTapPreview: { previewAssetId = item.assetId },
                                onTapOcr: { runOcr(assetIds: [item.assetId]) },
                                onTapRectify: { openRectifierForAsset(item.assetId) },
                                onTapDelete: { removeEmbed(item.assetId) }
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
            }

            // Main Body Editor or Rich Markdown Preview
            if editorMode == "edit" {
                VStack(spacing: 0) {
                    MarkdownAccessoryTextView(
                        text: $markdownBody,
                        isDark: palette.isDark,
                        onPasteImage: { image in
                            if let jpeg = image.jpegData(compressionQuality: 0.9) {
                                insertImageData(jpeg, mime: "image/jpeg")
                            }
                        }
                    )
                    .onChange(of: markdownBody) { _ in scheduleAutoSave() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.bgSurface)

                    if !linkedDiagrams.isEmpty {
                        Divider().overlay(palette.borderSubtle)
                        TextLinkedDiagramsSection(
                            diagrams: linkedDiagrams,
                            vault: viewModel.vault,
                            editable: true,
                            onOpenDiagram: { targetNoteId in
                                flushSaveImmediately()
                                Task { await viewModel.openNote(id: targetNoteId) }
                            },
                            onRemoveDiagram: { diag in
                                linkedDiagrams.removeAll { $0.id == diag.id }
                                isDirty = true
                                flushSaveImmediately()
                            }
                        )
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(palette.bgApp)
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TextMarkdownPreviewPane(
                            markdown: markdownBody,
                            embeds: embeds,
                            vault: viewModel.vault,
                            onPreviewAsset: { previewAssetId = $0 },
                            onToggleTodoLine: { lineIdx in toggleTodoAtLine(lineIdx) }
                        )

                        if !linkedDiagrams.isEmpty {
                            TextLinkedDiagramsSection(
                                diagrams: linkedDiagrams,
                                vault: viewModel.vault,
                                editable: false,
                                onOpenDiagram: { targetNoteId in
                                    flushSaveImmediately()
                                    Task { await viewModel.openNote(id: targetNoteId) }
                                },
                                onRemoveDiagram: { _ in }
                            )
                        }
                    }
                    .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.bgSurface)
            }

            Divider().overlay(palette.borderSubtle)
            bottomMediaBar
        }
        .background(palette.bgApp)
        .navigationBarHidden(true)
        .onAppear {
            let tok = flushToken
            viewModel.registerEditorFlushHandler(token: tok) { @MainActor in
                flushSaveImmediately()
            }
        }
        .onDisappear {
            debounceTask?.cancel()
            debounceTask = nil
            viewModel.unregisterEditorFlushHandler(token: flushToken)
            if !isDeleted {
                flushSaveImmediately()
            }
        }
        .onChange(of: viewModel.activeNote) { nextNote in
            guard let nextNote, nextNote.id == currentNote.id else { return }
            if nextNote.syncMeta.rev != currentNote.syncMeta.rev ||
                nextNote.content != currentNote.content ||
                nextNote.title != currentNote.title {
                debounceTask?.cancel()
                debounceTask = nil
                isDirty = false
                let mdRaw = nextNote.content["markdown"]?.stringValue
                let htmlRaw = nextNote.content["html"]?.stringValue ?? ""
                let resolvedMd = NoteCodec.stripLegacyDiagramFooterMarkdown(
                    (mdRaw?.isEmpty == false) ? mdRaw! : NoteCodec.htmlToMarkdown(htmlRaw)
                )
                currentNote = nextNote
                if title != nextNote.title {
                    suppressNextAutoSave = true
                    title = nextNote.title
                }
                if markdownBody != resolvedMd {
                    suppressNextAutoSave = true
                    markdownBody = resolvedMd
                }
                embeds = NoteCodec.extractTextEmbeds(content: nextNote.content, markdown: resolvedMd)
                linkedDiagrams = NoteCodec.extractLinkedDiagrams(content: nextNote.content)
                saveStatus = "已保存"
            }
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    insertImageData(data, mime: "image/jpeg")
                } else {
                    viewModel.showToast("读取图片失败")
                }
                selectedPhotoItem = nil
            }
        }
        .fileImporter(
            isPresented: $showOcrFileImporter,
            allowedContentTypes: [.pdf, .image],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let first = urls.first {
                    handleImportedOcrFile(url: first)
                }
            case .failure:
                viewModel.showToast("读取文件失败")
            }
        }
        .sheet(isPresented: $showMetaSheet) {
            EditorMetaSheetView(
                note: $currentNote,
                notebooks: viewModel.config.notebooks
            ) { updatedMeta in
                currentNote = updatedMeta
                flushSaveImmediately()
            }
            .environment(\.runPalette, palette)
        }
        .fullScreenCover(isPresented: $showCameraSheet) {
            let rectifyAfterCapture = cameraForRectify
            CameraCapturePickerView { image in
                if rectifyAfterCapture {
                    guard let jpeg = image.jpegData(compressionQuality: 0.92) else { return }
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        perspectiveCropReq = PerspectiveCropRequest(
                            imageData: jpeg,
                            mime: "image/jpeg",
                            mode: .cameraCapture
                        )
                    }
                } else if let jpeg = image.jpegData(compressionQuality: 0.9) {
                    insertImageData(jpeg, mime: "image/jpeg")
                }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $perspectiveCropReq) { req in
            PerspectiveCropSheet(request: req) { rectifiedJpeg, secondaryToggleOn in
                handlePerspectiveConfirmed(
                    request: req,
                    rectifiedJpeg: rectifiedJpeg,
                    secondaryToggleOn: secondaryToggleOn
                )
            }
        }
        .sheet(item: $scopedPdfDoc) { pdfSession in
            PdfZoneOcrSheet(
                session: pdfSession,
                ocrConfig: viewModel.config.ocr
            ) { mzResult, enabledZoneKeys in
                let initFmt: String = containsGfmTableSeparator(mzResult.main.markdown) ? "markdown" : "text"
                let initText = enabledZoneKeys.count >= 2
                    ? (initFmt == "markdown" && !mzResult.merged.markdown.isEmpty ? mzResult.merged.markdown : mzResult.merged.text)
                    : (initFmt == "markdown" && !mzResult.main.markdown.isEmpty ? mzResult.main.markdown : mzResult.main.text)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 320_000_000)
                    activeDraftAssetIds = []
                    alreadyAutoIndexedDraftText = ""
                    ocrDraft = OcrDraftPayload(
                        assetIds: [],
                        initialFormat: initFmt,
                        initialText: initText,
                        perItemInitialTexts: [],
                        sources: [],
                        multiZone: mzResult,
                        enabledZoneKeys: enabledZoneKeys,
                        allowRectify: false
                    )
                }
            }
            .environment(\.runPalette, palette)
        }
        .sheet(isPresented: $showOcrPicker) {
            ocrMultiImagePickerSheet
        }
        .sheet(item: $ocrDraft) { draft in
            OcrResultEditorSheet(
                draft: draft,
                ocrConfig: viewModel.config.ocr,
                primaryActionTitle: "插入正文",
                onReplaceAsset: { oldAssetId, newBytes, mime in
                    replaceNoteAssetCleanly(oldAssetId: oldAssetId, newBytes: newBytes, mime: mime)
                },
                onAutoIndexReplaced: { txt, ids in
                    let clean = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    activeDraftAssetIds = ids
                    saveOcrToIndex(text: clean, assetIds: ids)
                    alreadyAutoIndexedDraftText = clean
                },
                onCopy: { txt in
                    UIPasteboard.general.string = txt
                    viewModel.showToast("已复制")
                },
                onIndexOnly: { txt in
                    let clean = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if clean != alreadyAutoIndexedDraftText {
                        saveOcrToIndex(text: clean, assetIds: activeDraftAssetIds)
                    }
                    viewModel.showToast("已存入检索索引")
                },
                onPrimaryAction: { txt in
                    let clean = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if clean != alreadyAutoIndexedDraftText {
                        saveOcrToIndex(text: clean, assetIds: activeDraftAssetIds)
                    }
                    markdownBody = markdownBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? txt
                        : "\(markdownBody)\n\n\(txt)"
                    flushSaveImmediately()
                    viewModel.showToast("已插入正文")
                }
            )
            .environment(\.runPalette, palette)
        }
        .fullScreenCover(item: Binding(
            get: { previewAssetId.map { IdentifiableAsset(id: $0) } },
            set: { previewAssetId = $0?.id }
        )) { item in
            FullscreenAssetImageViewer(
                assetId: item.id,
                vault: viewModel.vault,
                onRequestRectify: {
                    let targetId = item.id
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        openRectifierForAsset(targetId)
                    }
                },
                onToast: { msg in
                    viewModel.showToast(msg)
                }
            )
        }
    }

    // MARK: - Top & Bottom Bars

    private var editorTopBar: some View {
        HStack(spacing: 10) {
            if showBackButton {
                Button {
                    flushSaveImmediately()
                    Task { await viewModel.closeActiveNote() }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .frame(width: 34, height: 34)
                }
            } else if let onToggleSidebar {
                Button(action: onToggleSidebar) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(width: 34, height: 34)
                }
            }

            NoteTypeBadgeView(type: "text")

            Text(saveStatus)
                .font(.system(size: 11))
                .foregroundStyle(palette.textMuted)

            Spacer()

            Button {
                flushSaveImmediately()
                currentNote.pinned.toggle()
                if viewModel.saveNote(buildNoteSnapshot(), skipAutoHistory: true) != nil {
                    currentNote = (try? viewModel.vault.getNote(noteId: currentNote.id)) ?? currentNote
                    saveStatus = "已保存"
                }
            } label: {
                Image(systemName: currentNote.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 15))
                    .foregroundStyle(currentNote.pinned ? palette.accent : palette.textMuted)
                    .frame(width: 32, height: 32)
            }

            Button {
                flushSaveImmediately()
                currentNote.favorite.toggle()
                if viewModel.saveNote(buildNoteSnapshot(), skipAutoHistory: true) != nil {
                    currentNote = (try? viewModel.vault.getNote(noteId: currentNote.id)) ?? currentNote
                    saveStatus = "已保存"
                }
            } label: {
                Image(systemName: currentNote.favorite ? "star.fill" : "star")
                    .font(.system(size: 15))
                    .foregroundStyle(currentNote.favorite ? palette.amber : palette.textMuted)
                    .frame(width: 32, height: 32)
            }

            Button {
                flushSaveImmediately()
                if let summary = viewModel.saveNote(buildNoteSnapshot(), skipAutoHistory: true) {
                    Task { await viewModel.openSyncSheet(forNote: summary) }
                }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 32, height: 32)
            }

            Menu {
                Button {
                    showMetaSheet = true
                } label: {
                    Label("笔记本与标签", systemImage: "tag")
                }
                Button {
                    flushSaveImmediately()
                    Task { await viewModel.openHistorySheet(forNoteId: currentNote.id) }
                } label: {
                    Label("历史版本", systemImage: "clock.arrow.circlepath")
                }
                Button {
                    flushSaveImmediately()
                    Task { await viewModel.presentMarkdownShare(for: buildNoteSnapshot()) }
                } label: {
                    Label("导出 Markdown", systemImage: "square.and.arrow.up")
                }
                Divider()
                if currentNote.trashed {
                    Button {
                        _ = try? viewModel.vault.restoreNote(noteId: currentNote.id)
                        currentNote.trashed = false
                        viewModel.refreshNotes()
                        viewModel.showToast("已恢复笔记")
                    } label: {
                        Label("恢复笔记", systemImage: "arrow.uturn.backward")
                    }
                } else {
                    Button(role: .destructive) {
                        debounceTask?.cancel()
                        debounceTask = nil
                        isDirty = false
                        isDeleted = true
                        viewModel.clearEditorFlushHandler()
                        try? viewModel.vault.deleteNote(noteId: currentNote.id, permanent: false)
                        Task { await viewModel.closeActiveNote() }
                    } label: {
                        Label("移入废纸篓", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17))
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 34, height: 34)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.bgApp)
    }

    private var bottomMediaBar: some View {
        let charCount = markdownBody.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression).count
        return HStack(spacing: 14) {
            Button {
                requestCameraAndOpen(forRectify: false)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "camera")
                    Text("拍照")
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.textPrimary)
            }

            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                HStack(spacing: 4) {
                    Image(systemName: "photo")
                    Text("相册")
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.textPrimary)
            }

            if embeds.count > 1 {
                Button {
                    showOcrPicker = true
                } label: {
                    ocrButtonLabel
                }
                .disabled(ocrBusy)
            } else {
                Menu {
                    if embeds.count == 1 {
                        Button {
                            runOcr(assetIds: [embeds[0].assetId])
                        } label: {
                            Label("识图", systemImage: "photo")
                        }
                    }
                    Button {
                        requestCameraAndOpen(forRectify: true)
                    } label: {
                        Label("拍照矫正", systemImage: "camera.viewfinder")
                    }
                    Button {
                        showOcrFileImporter = true
                    } label: {
                        Label("选择文件", systemImage: "doc")
                    }
                } label: {
                    ocrButtonLabel
                }
                .disabled(ocrBusy)
            }

            Spacer()

            Text("\(charCount) 字")
                .font(.system(size: 12))
                .foregroundStyle(palette.textMuted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.bgSurface)
    }

    private var ocrButtonLabel: some View {
        HStack(spacing: 4) {
            if ocrBusy {
                ProgressView().scaleEffect(0.75)
            } else {
                Image(systemName: "text.viewfinder")
            }
            Text("识图")
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(palette.accent)
    }

    private var ocrMultiImagePickerSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Button {
                        showOcrPicker = false
                        runOcr(assetIds: embeds.map(\.assetId))
                    } label: {
                        Text("全部识图 (\(embeds.count))")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(palette.accent, in: Capsule())
                    }

                    Button {
                        Task { @MainActor in
                            showOcrPicker = false
                            try? await Task.sleep(nanoseconds: 320_000_000)
                            requestCameraAndOpen(forRectify: true)
                        }
                    } label: {
                        Text("拍照矫正")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(palette.bgSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                    }

                    Button {
                        Task { @MainActor in
                            showOcrPicker = false
                            try? await Task.sleep(nanoseconds: 320_000_000)
                            showOcrFileImporter = true
                        }
                    } label: {
                        Text("选择文件")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(palette.bgSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(embeds.enumerated()), id: \.element.id) { idx, item in
                            TextEmbedThumbCard(
                                assetId: item.assetId,
                                vault: viewModel.vault,
                                ocrBusy: false,
                                badgeLabel: "图 \(idx + 1)",
                                onTapPreview: {
                                    showOcrPicker = false
                                    runOcr(assetIds: [item.assetId])
                                },
                                onTapOcr: {
                                    showOcrPicker = false
                                    runOcr(assetIds: [item.assetId])
                                },
                                onTapRectify: {
                                    let aid = item.assetId
                                    Task { @MainActor in
                                        showOcrPicker = false
                                        try? await Task.sleep(nanoseconds: 320_000_000)
                                        openRectifierForAsset(aid)
                                    }
                                },
                                onTapDelete: nil
                            )
                        }
                    }
                }
                Spacer()
            }
            .padding(20)
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("识图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showOcrPicker = false }
                }
            }
            .presentationDetents([.height(270)])
        }
    }

    // MARK: - Persistence & Media Logic

    private func buildNoteSnapshot() -> Note {
        var updated = currentNote
        updated.title = title
        let bodyLc = markdownBody.lowercased()
        var finalMd = markdownBody
        for item in embeds {
            let aid = item.assetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !aid.isEmpty && !bodyLc.contains("asset://\(aid)") {
                finalMd = finalMd.isEmpty ? "![图片](asset://\(aid))" : "\(finalMd)\n![图片](asset://\(aid))\n"
            }
        }
        let diagramsArray: [JSONValue] = linkedDiagrams.map { diag in
            var obj: [String: JSONValue] = [
                "sourceNoteId": .string(diag.sourceNoteId),
                "type": .string(diag.type),
                "title": .string(diag.title),
                "assetId": .string(diag.assetId),
            ]
            if !diag.id.isEmpty { obj["id"] = .string(diag.id) }
            if !diag.updatedAt.isEmpty { obj["updatedAt"] = .string(diag.updatedAt) }
            return .object(obj)
        }
        updated.content = [
            "html": .string(NoteCodec.markdownToHtml(finalMd)),
            "markdown": .string(finalMd),
            "embeds": .array(diagramsArray),
        ]
        return updated
    }

    private func scheduleAutoSave() {
        if suppressNextAutoSave {
            suppressNextAutoSave = false
            return
        }
        isDirty = true
        saveStatus = "未保存"
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            flushSaveImmediately()
        }
    }

    private func flushSaveImmediately() {
        debounceTask?.cancel()
        debounceTask = nil
        guard !isDeleted, viewModel.vaultStatus.unlocked, isDirty else { return }
        let snap = buildNoteSnapshot()
        if viewModel.saveNote(snap) != nil {
            isDirty = false
            currentNote = (try? viewModel.vault.getNote(noteId: snap.id)) ?? snap
            saveStatus = "已保存"
        }
    }

    private func insertImageData(_ rawData: Data, mime: String) {
        guard UIImagePickerController.isSourceTypeAvailable(.photoLibrary) || !rawData.isEmpty else { return }
        do {
            let saved = try viewModel.vault.saveAsset(rawBytes: rawData, mime: mime, transcodeIfNeeded: true)
            let item = TextEmbedItem(assetId: saved.assetId, mime: saved.mime, name: "image")
            if !embeds.contains(where: { $0.assetId == item.assetId }) {
                embeds.append(item)
            }
            let tag = "![图片](asset://\(saved.assetId))"
            markdownBody = markdownBody.isEmpty ? tag : "\(markdownBody)\n\(tag)\n"
            isDirty = true
            flushSaveImmediately()

            let ocrCfg = viewModel.config.ocr
            if ocrCfg.autoIndex && ocrCfg.configured {
                let noteId = currentNote.id
                let vault = viewModel.vault
                Task.detached(priority: .utility) {
                    if let (transcoded, effMime) = try? vault.getAssetBytes(assetId: saved.assetId) {
                        let res = await OcrClient.enqueueAutoIndex(imageBytes: transcoded, mime: effMime, config: ocrCfg)
                        let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if res.ok && !clean.isEmpty {
                            _ = try? vault.updateNoteOcrText(noteId: noteId, ocrText: clean, append: true)
                            try? vault.recordNoteOcrAsset(noteId: noteId, assetId: saved.assetId)
                        }
                    }
                }
            }
        } catch {
            viewModel.showToast("添加图片失败")
        }
    }

    /// Inserts an already-rectified JPEG into the note without triggering a duplicate `enqueueAutoIndex` pass.
    private func insertRectifiedSlideWithoutAutoIndex(_ jpegData: Data) -> String? {
        guard let saved = try? viewModel.vault.saveAsset(rawBytes: jpegData, mime: "image/jpeg", transcodeIfNeeded: false) else {
            viewModel.showToast("添加图片失败")
            return nil
        }
        let item = TextEmbedItem(assetId: saved.assetId, mime: saved.mime, name: "image")
        if !embeds.contains(where: { $0.assetId == item.assetId }) {
            embeds.append(item)
        }
        let tag = "![图片](asset://\(saved.assetId))"
        markdownBody = markdownBody.isEmpty ? tag : "\(markdownBody)\n\(tag)\n"
        isDirty = true
        flushSaveImmediately()
        return saved.assetId
    }

    /// Atomically replaces an existing note image with rectified bytes via `VaultManager.replaceNoteAsset`,
    /// preserving the old `.rna` blob for version history and syncing editor state without extra `autoIndex`.
    @discardableResult
    private func replaceNoteAssetCleanly(oldAssetId: String, newBytes: Data, mime: String) -> String? {
        flushSaveImmediately()
        guard let (newAssetId, updatedNote) = try? viewModel.vault.replaceNoteAsset(
            noteId: currentNote.id,
            oldAssetId: oldAssetId,
            newRawBytes: newBytes,
            mime: mime,
            markOcrIndexed: true
        ) else {
            viewModel.showToast("替换原图失败")
            return nil
        }
        let nextMdRaw = updatedNote.content["markdown"]?.stringValue
        let nextHtmlRaw = updatedNote.content["html"]?.stringValue ?? ""
        let resolvedMd = NoteCodec.stripLegacyDiagramFooterMarkdown(
            (nextMdRaw?.isEmpty == false) ? nextMdRaw! : NoteCodec.htmlToMarkdown(nextHtmlRaw)
        )
        if resolvedMd != markdownBody {
            suppressNextAutoSave = true
            markdownBody = resolvedMd
        }
        currentNote = updatedNote
        embeds = NoteCodec.extractTextEmbeds(content: updatedNote.content, markdown: resolvedMd)
        linkedDiagrams = NoteCodec.extractLinkedDiagrams(content: updatedNote.content)
        isDirty = false
        saveStatus = "已保存"
        if activeDraftAssetIds == [oldAssetId] {
            activeDraftAssetIds = [newAssetId]
        }
        viewModel.refreshNotes()
        return newAssetId
    }

    private func openRectifierForAsset(_ assetId: String) {
        guard let (bytes, mime) = try? viewModel.vault.getAssetBytes(assetId: assetId), !bytes.isEmpty else {
            viewModel.showToast("读取图片失败")
            return
        }
        perspectiveCropReq = PerspectiveCropRequest(
            imageData: bytes,
            mime: mime,
            mode: .existingAsset(assetId: assetId)
        )
    }

    private func handlePerspectiveConfirmed(
        request: PerspectiveCropRequest,
        rectifiedJpeg: Data,
        secondaryToggleOn: Bool
    ) {
        var resolvedAssetIds: [String] = []
        var shouldAutoPersistOcr = false
        switch request.mode {
        case .existingAsset(let oldAssetId):
            if secondaryToggleOn,
               let newId = replaceNoteAssetCleanly(oldAssetId: oldAssetId, newBytes: rectifiedJpeg, mime: "image/jpeg") {
                resolvedAssetIds = [newId]
                shouldAutoPersistOcr = true
            } else {
                resolvedAssetIds = [oldAssetId]
            }
        case .cameraCapture:
            if secondaryToggleOn, let savedId = insertRectifiedSlideWithoutAutoIndex(rectifiedJpeg) {
                resolvedAssetIds = [savedId]
                shouldAutoPersistOcr = viewModel.config.ocr.autoIndex
            }
        case .externalOnly:
            resolvedAssetIds = []
        }

        let ocrCfg = viewModel.config.ocr
        guard ocrCfg.configured else {
            if case .cameraCapture = request.mode, secondaryToggleOn {
                viewModel.showToast("已插入矫正图片")
            } else {
                viewModel.showToast("请先在设置中填写识别服务地址")
            }
            return
        }

        ocrBusy = true
        Task {
            let isLong = OcrClient.isLongScreenshot(rectifiedJpeg)
            let src = OcrSourceItem(data: rectifiedJpeg, mime: "image/jpeg", isLongScreenshot: isLong)
            let res = await OcrClient.recognize(
                imageBytes: rectifiedJpeg,
                mime: "image/jpeg",
                config: ocrCfg,
                format: "text"
            )
            let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
            ocrBusy = false
            if res.ok && !clean.isEmpty {
                if shouldAutoPersistOcr {
                    saveOcrToIndex(text: clean, assetIds: resolvedAssetIds)
                    alreadyAutoIndexedDraftText = clean
                } else {
                    alreadyAutoIndexedDraftText = ""
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                activeDraftAssetIds = resolvedAssetIds
                ocrDraft = OcrDraftPayload(
                    assetIds: resolvedAssetIds,
                    initialFormat: "text",
                    initialText: clean,
                    perItemInitialTexts: [clean],
                    sources: [src],
                    allowRectify: true
                )
            } else {
                viewModel.showToast(res.error.isEmpty ? "未识别到文字" : res.error)
            }
        }
    }

    private func removeEmbed(_ assetId: String) {
        embeds.removeAll { $0.assetId == assetId }
        let pattern = "!\\[[^\\]]*\\]\\(asset://\(NSRegularExpression.escapedPattern(for: assetId))\\)\\n?"
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(markdownBody.startIndex..<markdownBody.endIndex, in: markdownBody)
            markdownBody = regex.stringByReplacingMatches(in: markdownBody, range: range, withTemplate: "")
        }
        isDirty = true
        flushSaveImmediately()
    }

    private func requestCameraAndOpen(forRectify: Bool) {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            viewModel.showToast("当前设备无可用相机")
            return
        }
        cameraForRectify = forRectify
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .authorized {
            showCameraSheet = true
        } else if status == .notDetermined {
            Task {
                let ok = await AVCaptureDevice.requestAccess(for: .video)
                if ok {
                    showCameraSheet = true
                } else {
                    viewModel.showToast("未授予相机权限")
                }
            }
        } else {
            viewModel.showToast("请在系统设置开启相机权限")
        }
    }

    private func runOcr(assetIds: [String]) {
        let ocrCfg = viewModel.config.ocr
        guard ocrCfg.configured else {
            viewModel.showToast("请先在设置中填写识别服务地址")
            return
        }
        guard !assetIds.isEmpty, !ocrBusy else { return }
        ocrBusy = true
        let vault = viewModel.vault
        Task {
            var collected: [String] = []
            var perItemTexts: [String] = []
            var sources: [OcrSourceItem] = []
            var lastErr = ""

            for aid in assetIds {
                guard let (bytes, mime) = try? vault.getAssetBytes(assetId: aid) else { continue }
                if bytes.count > 15 * 1024 * 1024 {
                    lastErr = "文件体积过大"
                    continue
                }
                let isLong = (mime.lowercased() != "application/pdf") && OcrClient.isLongScreenshot(bytes)
                sources.append(OcrSourceItem(data: bytes, mime: mime, isLongScreenshot: isLong))
                let res = await OcrClient.recognize(
                    imageBytes: bytes,
                    mime: mime,
                    config: ocrCfg,
                    format: "text"
                )
                let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                perItemTexts.append(clean)
                if res.ok && !clean.isEmpty {
                    collected.append(clean)
                } else if !res.error.isEmpty {
                    lastErr = res.error
                }
            }
            ocrBusy = false
            if !collected.isEmpty {
                activeDraftAssetIds = assetIds
                alreadyAutoIndexedDraftText = ""
                ocrDraft = OcrDraftPayload(
                    assetIds: assetIds,
                    initialFormat: "text",
                    initialText: collected.joined(separator: "\n\n"),
                    perItemInitialTexts: perItemTexts,
                    sources: sources,
                    allowRectify: assetIds.count == 1
                )
            } else {
                viewModel.showToast(lastErr.isEmpty ? "未识别到文字" : lastErr)
            }
        }
    }

    private func handleImportedOcrFile(url: URL) {
        let ocrCfg = viewModel.config.ocr
        guard ocrCfg.configured else {
            viewModel.showToast("请先在设置中填写识别服务地址")
            return
        }
        guard !ocrBusy else { return }

        // Route `.pdf` files directly into memory-mapped `ScopedPdfDocument` -> `PdfZoneOcrSheet`
        // without an upfront 15 MiB `Data(contentsOf:)` gate so 100+ MB books open seamlessly!
        if Self.isPdfFileUrl(url) {
            guard let doc = ScopedPdfDocument(url: url) else {
                viewModel.showToast("读取文件失败")
                return
            }
            scopedPdfDoc = doc
            return
        }

        let hasScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if let vals = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = vals.fileSize,
           fileSize > 15 * 1024 * 1024 {
            viewModel.showToast("文件体积过大")
            return
        }
        guard let rawData = try? Data(contentsOf: url), !rawData.isEmpty else {
            viewModel.showToast("读取文件失败")
            return
        }
        if rawData.count > 15 * 1024 * 1024 {
            viewModel.showToast("文件体积过大")
            return
        }

        let mime = Self.detectImageOcrMime(url: url, data: rawData)
        let isLong = OcrClient.isLongScreenshot(rawData)
        let sourceItem = OcrSourceItem(data: rawData, mime: mime, isLongScreenshot: isLong)

        ocrBusy = true
        Task {
            let res = await OcrClient.recognize(
                imageBytes: rawData,
                mime: mime,
                config: ocrCfg,
                format: "text"
            )
            let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
            ocrBusy = false
            if res.ok && !clean.isEmpty {
                activeDraftAssetIds = []
                alreadyAutoIndexedDraftText = ""
                ocrDraft = OcrDraftPayload(
                    assetIds: [],
                    initialFormat: "text",
                    initialText: clean,
                    perItemInitialTexts: [clean],
                    sources: [sourceItem],
                    allowRectify: true
                )
            } else {
                viewModel.showToast(res.error.isEmpty ? "未识别到文字" : res.error)
            }
        }
    }

    private static func isPdfFileUrl(_ url: URL) -> Bool {
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ext == "pdf" { return true }
        if let utType = UTType(filenameExtension: ext), utType.conforms(to: .pdf) {
            return true
        }
        let hasScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasScope { url.stopAccessingSecurityScopedResource() }
        }
        guard let fh = try? FileHandle(forReadingFrom: url),
              let header = try? fh.read(upToCount: 5) else {
            return false
        }
        try? fh.close()
        return header.starts(with: [0x25, 0x50, 0x44, 0x46, 0x2D])
    }

    private static func detectImageOcrMime(url: URL, data: Data) -> String {
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) || ext == "png" {
            return "image/png"
        }
        if ext == "webp" {
            return "image/webp"
        }
        if ext == "heic" || ext == "heif" {
            return "image/heic"
        }
        return "image/jpeg"
    }

    private func saveOcrToIndex(text: String, assetIds: [String]) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        _ = try? viewModel.vault.updateNoteOcrText(noteId: currentNote.id, ocrText: clean, append: true)
        for id in assetIds {
            try? viewModel.vault.recordNoteOcrAsset(noteId: currentNote.id, assetId: id)
        }
    }

    private func toggleTodoAtLine(_ index: Int) {
        var lines = markdownBody.components(separatedBy: "\n")
        guard lines.indices.contains(index) else { return }
        let line = lines[index]
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        if trimmed.hasPrefix("- [ ] ") {
            if let r = line.range(of: "- [ ] ") {
                lines[index].replaceSubrange(r, with: "- [x] ")
            }
        } else if trimmed.lowercased().hasPrefix("- [x] ") {
            if let r = line.range(of: "- \\[[xX]\\] ", options: .regularExpression) {
                lines[index].replaceSubrange(r, with: "- [ ] ")
            }
        }
        markdownBody = lines.joined(separator: "\n")
        isDirty = true
        flushSaveImmediately()
    }
}

private struct IdentifiableAsset: Identifiable {
    let id: String
}

