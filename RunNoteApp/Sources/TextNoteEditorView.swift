import AVFoundation
import PhotosUI
import RunNoteCore
import SwiftUI
import UIKit

private struct TextOcrDraft: Identifiable {
    let id = UUID()
    let assetIds: [String]
    var text: String
}

public struct TextNoteEditorView: View {
    public let showBackButton: Bool
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette

    @State private var currentNote: Note
    @State private var title: String
    @State private var markdownBody: String
    @State private var embeds: [TextEmbedItem]
    @State private var editorMode: String = "edit" // "edit" | "preview"
    @State private var saveStatus: String = "已保存"
    @State private var isDirty: Bool = false

    @State private var showMetaSheet: Bool = false
    @State private var showCameraSheet: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showOcrPicker: Bool = false
    @State private var ocrBusy: Bool = false
    @State private var ocrDraft: TextOcrDraft?
    @State private var previewAssetId: String?
    @State private var debounceTask: Task<Void, Never>?

    public init(note: Note, showBackButton: Bool = true) {
        self.showBackButton = showBackButton
        let mdRaw = note.content["markdown"]?.stringValue
        let htmlRaw = note.content["html"]?.stringValue ?? ""
        let resolvedMd = (mdRaw?.isEmpty == false) ? mdRaw! : NoteCodec.htmlToMarkdown(htmlRaw)
        self._currentNote = State(initialValue: note)
        self._title = State(initialValue: note.title)
        self._markdownBody = State(initialValue: resolvedMd)
        self._embeds = State(initialValue: NoteCodec.extractTextEmbeds(content: note.content, markdown: resolvedMd))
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
            } else {
                ScrollView {
                    TextMarkdownPreviewPane(
                        markdown: markdownBody,
                        embeds: embeds,
                        vault: viewModel.vault,
                        onPreviewAsset: { previewAssetId = $0 },
                        onToggleTodoLine: { lineIdx in toggleTodoAtLine(lineIdx) }
                    )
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
            viewModel.activeEditorFlushHandler = { @MainActor in
                flushSaveImmediately()
            }
        }
        .onDisappear {
            flushSaveImmediately()
            viewModel.activeEditorFlushHandler = nil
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
            CameraCapturePickerView { image in
                if let jpeg = image.jpegData(compressionQuality: 0.9) {
                    insertImageData(jpeg, mime: "image/jpeg")
                }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showOcrPicker) {
            ocrMultiImagePickerSheet
        }
        .sheet(item: $ocrDraft) { draft in
            OcrResultEditorSheet(
                initialText: draft.text,
                onCopy: { txt in
                    UIPasteboard.general.string = txt
                    viewModel.showToast("已复制")
                },
                onIndexOnly: { txt in
                    saveOcrToIndex(text: txt, assetIds: draft.assetIds)
                    viewModel.showToast("已存入检索索引")
                },
                onInsertToBody: { txt in
                    saveOcrToIndex(text: txt, assetIds: draft.assetIds)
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
            FullscreenAssetImageViewer(assetId: item.id, vault: viewModel.vault) { msg in
                viewModel.showToast(msg)
            }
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
            }

            NoteTypeBadgeView(type: "text")

            Text(saveStatus)
                .font(.system(size: 11))
                .foregroundStyle(palette.textMuted)

            Spacer()

            Button {
                currentNote.pinned.toggle()
                flushSaveImmediately()
            } label: {
                Image(systemName: currentNote.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 15))
                    .foregroundStyle(currentNote.pinned ? palette.accent : palette.textMuted)
                    .frame(width: 32, height: 32)
            }

            Button {
                currentNote.favorite.toggle()
                flushSaveImmediately()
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
                requestCameraAndOpen()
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

            if !embeds.isEmpty {
                Button {
                    if embeds.count == 1 {
                        runOcr(assetIds: [embeds[0].assetId])
                    } else {
                        showOcrPicker = true
                    }
                } label: {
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

    private var ocrMultiImagePickerSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Button {
                    showOcrPicker = false
                    runOcr(assetIds: embeds.map(\.assetId))
                } label: {
                    Text("全部识图 (\(embeds.count))")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(palette.accent, in: Capsule())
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
                                onTapDelete: nil
                            )
                        }
                    }
                }
                Spacer()
            }
            .padding(20)
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("选择图片识图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showOcrPicker = false }
                }
            }
            .presentationDetents([.height(260)])
        }
    }

    // MARK: - Persistence & Media Logic

    private func buildNoteSnapshot() -> Note {
        var updated = currentNote
        updated.title = title
        let embedsArray: [JSONValue] = embeds.map { item in
            .object([
                "assetId": .string(item.assetId),
                "mime": .string(item.mime),
                "name": .string(item.name),
            ])
        }
        updated.content = [
            "html": .string(NoteCodec.markdownToHtml(markdownBody)),
            "markdown": .string(markdownBody),
            "embeds": .array(embedsArray),
        ]
        return updated
    }

    private func scheduleAutoSave() {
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
        guard isDirty else { return }
        let snap = buildNoteSnapshot()
        isDirty = false
        if viewModel.saveNote(snap) != nil {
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
                        let res = await OcrClient.recognize(imageBytes: transcoded, mime: effMime, config: ocrCfg)
                        if res.ok && !res.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            _ = try? vault.updateNoteOcrText(noteId: noteId, ocrText: res.text.trimmingCharacters(in: .whitespacesAndNewlines), append: true)
                            try? vault.recordNoteOcrAsset(noteId: noteId, assetId: saved.assetId)
                        }
                    }
                }
            }
        } catch {
            viewModel.showToast("添加图片失败")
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

    private func requestCameraAndOpen() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            viewModel.showToast("当前设备无可用相机")
            return
        }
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
            var lastErr = ""
            for aid in assetIds {
                if let (bytes, mime) = try? vault.getAssetBytes(assetId: aid) {
                    let res = await OcrClient.recognize(imageBytes: bytes, mime: mime, config: ocrCfg)
                    if res.ok && !res.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        collected.append(res.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    } else if !res.error.isEmpty {
                        lastErr = res.error
                    }
                }
            }
            ocrBusy = false
            if !collected.isEmpty {
                ocrDraft = TextOcrDraft(assetIds: assetIds, text: collected.joined(separator: "\n\n"))
            } else {
                viewModel.showToast(lastErr.isEmpty ? "未识别到文字" : lastErr)
            }
        }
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

// MARK: - Supporting Subviews & UITextView Wrapper

private struct IdentifiableAsset: Identifiable {
    let id: String
}

private struct MarkdownAccessoryTextView: UIViewRepresentable {
    @Binding var text: String
    let isDark: Bool
    let onPasteImage: (UIImage) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PasteAwareTextView {
        let tv = PasteAwareTextView()
        tv.delegate = context.coordinator
        tv.onPasteImage = onPasteImage
        tv.font = UIFont.systemFont(ofSize: 16)
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 14, left: 14, bottom: 36, right: 14)
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.inputAccessoryView = context.coordinator.buildFormattingAccessory(for: tv)
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: PasteAwareTextView, context: Context) {
        context.coordinator.parent = self
        uiView.onPasteImage = onPasteImage
        uiView.textColor = isDark ? UIColor(red: 0.906, green: 0.937, blue: 0.918, alpha: 1) : UIColor(red: 0.137, green: 0.169, blue: 0.153, alpha: 1)
        uiView.tintColor = isDark ? UIColor(red: 0.420, green: 0.702, blue: 0.608, alpha: 1) : UIColor(red: 0.294, green: 0.545, blue: 0.471, alpha: 1)
        if uiView.text != text {
            let sel = uiView.selectedRange
            uiView.text = text
            if sel.location <= (text as NSString).length {
                uiView.selectedRange = NSRange(location: sel.location, length: 0)
            }
        }
    }

    final class PasteAwareTextView: UITextView {
        var onPasteImage: ((UIImage) -> Void)?

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)) && UIPasteboard.general.hasImages {
                return true
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if UIPasteboard.general.hasImages, let img = UIPasteboard.general.image {
                onPasteImage?(img)
                return
            }
            super.paste(sender)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MarkdownAccessoryTextView
        weak var textView: UITextView?

        init(parent: MarkdownAccessoryTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text ?? ""
        }

        func buildFormattingAccessory(for tv: UITextView) -> UIView {
            self.textView = tv
            let bar = UIScrollView(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 44))
            bar.showsHorizontalScrollIndicator = false
            bar.backgroundColor = UIColor.secondarySystemBackground

            let stack = UIStackView()
            stack.axis = .horizontal
            stack.spacing = 6
            stack.alignment = .center
            stack.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: bar.contentLayoutGuide.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: bar.contentLayoutGuide.trailingAnchor, constant: -10),
                stack.centerYAnchor.constraint(equalTo: bar.frameLayoutGuide.centerYAnchor),
                stack.heightAnchor.constraint(equalToConstant: 32),
            ])

            let actions: [(String, () -> Void)] = [
                ("撤销", { [weak tv] in tv?.undoManager?.undo() }),
                ("重做", { [weak tv] in tv?.undoManager?.redo() }),
                ("H1", { [weak self] in self?.toggleLinePrefix("# ") }),
                ("H2", { [weak self] in self?.toggleLinePrefix("## ") }),
                ("粗体", { [weak self] in self?.wrapSelection("**", "**", placeholder: "粗体") }),
                ("斜体", { [weak self] in self?.wrapSelection("*", "*", placeholder: "斜体") }),
                ("高亮", { [weak self] in self?.wrapSelection("==", "==", placeholder: "重点") }),
                ("待办", { [weak self] in self?.toggleLinePrefix("- [ ] ") }),
                ("列表", { [weak self] in self?.toggleLinePrefix("- ") }),
                ("引用", { [weak self] in self?.toggleLinePrefix("> ") }),
                ("代码", { [weak self] in self?.wrapSelection("`", "`", placeholder: "代码") }),
                ("分割线", { [weak self] in self?.insertSnippet("\n---\n") }),
                ("收起", { [weak tv] in tv?.resignFirstResponder() }),
            ]

            for (label, handler) in actions {
                let btn = UIActionButton(title: label, onTap: handler)
                stack.addArrangedSubview(btn)
            }
            return bar
        }

        private func toggleLinePrefix(_ prefix: String) {
            guard let tv = textView else { return }
            let ns = (tv.text ?? "") as NSString
            let sel = tv.selectedRange
            let lineRange = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
            let line = ns.substring(with: lineRange)
            let hasNewline = line.hasSuffix("\n")
            let core = hasNewline ? String(line.dropLast()) : line
            let replacedCore: String
            if prefix == "- [ ] " {
                if core.hasPrefix("- [ ] ") {
                    replacedCore = "- [x] " + String(core.dropFirst(6))
                } else if core.lowercased().hasPrefix("- [x] ") {
                    replacedCore = String(core.dropFirst(6))
                } else {
                    replacedCore = "- [ ] " + core
                }
            } else {
                replacedCore = core.hasPrefix(prefix) ? String(core.dropFirst(prefix.count)) : (prefix + core)
            }
            let replacement = replacedCore + (hasNewline ? "\n" : "")
            if let textRange = tv.textRange(from: lineRange) {
                tv.replace(textRange, withText: replacement)
            }
        }

        private func wrapSelection(_ left: String, _ right: String, placeholder: String) {
            guard let tv = textView else { return }
            let ns = (tv.text ?? "") as NSString
            let sel = tv.selectedRange
            let selected = sel.length > 0 ? ns.substring(with: sel) : placeholder
            let snippet = "\(left)\(selected)\(right)"
            if let textRange = tv.textRange(from: sel) {
                tv.replace(textRange, withText: snippet)
                let cursor = sel.location + (left as NSString).length + (selected as NSString).length
                tv.selectedRange = NSRange(location: cursor, length: 0)
            }
        }

        private func insertSnippet(_ snippet: String) {
            guard let tv = textView else { return }
            let sel = tv.selectedRange
            if let textRange = tv.textRange(from: sel) {
                tv.replace(textRange, withText: snippet)
            }
        }
    }
}

private extension UITextView {
    func textRange(from nsRange: NSRange) -> UITextRange? {
        guard let start = position(from: beginningOfDocument, offset: nsRange.location),
              let end = position(from: start, offset: nsRange.length) else {
            return nil
        }
        return textRange(from: start, to: end)
    }
}

private final class UIActionButton: UIButton {
    private let onTap: () -> Void

    init(title: String, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        var cfg = UIButton.Configuration.gray()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 13, weight: .medium)
            return out
        }
        self.configuration = cfg
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func handleTap() {
        onTap()
    }
}

private struct TextEmbedThumbCard: View {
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
                return UIImage(data: data)
            }.value
            uiImage = loaded
        }
    }
}

private struct TextMarkdownPreviewPane: View {
    let markdown: String
    let embeds: [TextEmbedItem]
    let vault: VaultManager
    let onPreviewAsset: (String) -> Void
    let onToggleTodoLine: (Int) -> Void

    @Environment(\.runPalette) private var palette

    private static let inlineAssetRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(asset://([A-Za-z0-9_-]+)\\)")

    var body: some View {
        let lines = markdown.components(separatedBy: "\n")
        let inlineIds = collectInlineIds()
        let extraEmbeds = embeds.filter { !inlineIds.contains($0.assetId) }

        VStack(alignment: .leading, spacing: 10) {
            if markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && extraEmbeds.isEmpty {
                Text("暂无正文")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textMuted)
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { idx, rawLine in
                    renderLine(rawLine, index: idx)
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

        if trimmed == "---" || trimmed == "***" || trimmed == "___" {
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

private struct InlineVaultImageView: View {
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
                return UIImage(data: data)
            }.value
        }
    }
}

private struct OcrResultEditorSheet: View {
    @State var text: String
    let onCopy: (String) -> Void
    let onIndexOnly: (String) -> Void
    let onInsertToBody: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    init(
        initialText: String,
        onCopy: @escaping (String) -> Void,
        onIndexOnly: @escaping (String) -> Void,
        onInsertToBody: @escaping (String) -> Void
    ) {
        self._text = State(initialValue: initialText)
        self.onCopy = onCopy
        self.onIndexOnly = onIndexOnly
        self.onInsertToBody = onInsertToBody
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                TextEditor(text: $text)
                    .font(.system(size: 15))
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

                    Button {
                        onInsertToBody(text)
                        dismiss()
                    } label: {
                        Text("插入正文")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(palette.accent, in: Capsule())
                    }
                }
            }
            .padding(16)
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("识图结果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct FullscreenAssetImageViewer: View {
    let assetId: String
    let vault: VaultManager
    let onToast: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var uiImage: UIImage?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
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
                                if scale <= 1.02 { offset = .zero }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                guard scale > 1.02 else { return }
                                offset = value.translation
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if scale > 1.1 {
                                scale = 1.0; lastScale = 1.0; offset = .zero
                            } else {
                                scale = 2.4; lastScale = 2.4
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
                return UIImage(data: data)
            }.value
        }
    }
}

private struct CameraCapturePickerView: UIViewControllerRepresentable {
    let onCaptured: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraCapturePickerView
        init(parent: CameraCapturePickerView) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let img = info[.originalImage] as? UIImage {
                parent.onCaptured(img)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
