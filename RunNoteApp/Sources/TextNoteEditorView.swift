import AVFoundation
import PhotosUI
import RunNoteCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct PickedVideoTransferable: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mp4" : received.file.pathExtension
            let dst = FileManager.default.temporaryDirectory
                .appendingPathComponent("rn_vid_\(UUID().uuidString.lowercased()).\(ext)")
            if FileManager.default.fileExists(atPath: dst.path) {
                try? FileManager.default.removeItem(at: dst)
            }
            try FileManager.default.copyItem(at: received.file, to: dst)
            return Self(url: dst)
        }
    }
}

public struct TextNoteEditorView: View {
    public let showBackButton: Bool
    public let onToggleSidebar: (() -> Void)?
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette

    private enum EditableSegmentItem: Identifiable, Equatable {
        case text(id: UUID, content: String)
        case image(
            id: UUID,
            assetId: String,
            alt: String,
            widthPercent: Int = 100,
            wrapMode: String = "none",
            wrapXPct: Double? = nil,
            wrapYOffsetPt: Int? = nil
        )
        case voice(id: UUID, voiceId: String)
        case doc(id: UUID, docId: String)
        case video(id: UUID, videoId: String)

        var id: UUID {
            switch self {
            case .text(let id, _): return id
            case .image(let id, _, _, _, _, _, _): return id
            case .voice(let id, _): return id
            case .doc(let id, _): return id
            case .video(let id, _): return id
            }
        }
    }

    private static let inlinePasteAssetRegex = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\((asset|voice|doc|video)://([A-Za-z0-9_-]+)\\)")

    private static func makeEditableSegments(
        markdown: String,
        embeds: [TextEmbedItem],
        voiceClips: [VoiceClipData] = [],
        docAttachments: [DocAttachmentData] = [],
        videoAttachments: [VideoAttachmentItem] = []
    ) -> [EditableSegmentItem] {
        let blocks = NoteCodec.parseBodyBlocks(
            markdown: markdown,
            knownAssetIds: embeds.map(\.assetId),
            knownVoiceIds: voiceClips.map(\.id),
            knownDocIds: docAttachments.map(\.id),
            knownVideoIds: videoAttachments.map(\.id)
        )
        return blocks.map { block in
            switch block {
            case .text(let t):
                return .text(id: UUID(), content: t)
            case .image(let aid, let alt, let w, let wr, let xPct, let yOff):
                return .image(
                    id: UUID(),
                    assetId: aid,
                    alt: alt,
                    widthPercent: w,
                    wrapMode: wr,
                    wrapXPct: xPct,
                    wrapYOffsetPt: yOff
                )
            case .voice(let vid):
                return .voice(id: UUID(), voiceId: vid)
            case .doc(let did):
                return .doc(id: UUID(), docId: did)
            case .video(let videoId):
                return .video(id: UUID(), videoId: videoId)
            }
        }
    }

    private static func blocksFromSegments(_ segments: [EditableSegmentItem]) -> [NoteBodyBlock] {
        segments.map { seg in
            switch seg {
            case .text(_, let t):
                return .text(t)
            case .image(_, let aid, let alt, let w, let wr, let xPct, let yOff):
                return .image(
                    assetId: aid,
                    alt: alt,
                    widthPercent: w,
                    wrapMode: wr,
                    wrapXPct: xPct,
                    wrapYOffsetPt: yOff
                )
            case .voice(_, let vid):
                return .voice(voiceId: vid)
            case .doc(_, let did):
                return .doc(docId: did)
            case .video(_, let videoId):
                return .video(videoId: videoId)
            }
        }
    }

    @State private var currentNote: Note
    @State private var title: String
    @State private var markdownBody: String
    @State private var editSegments: [EditableSegmentItem]
    @State private var focusedSegmentId: UUID?
    @State private var focusedCursorOffset: Int = 0
    @State private var embeds: [TextEmbedItem]
    @State private var voiceClips: [VoiceClipData]
    @State private var docAttachments: [DocAttachmentData]
    @State private var videoAttachments: [VideoAttachmentItem]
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
    @State private var gifConvertTask: Task<Void, Never>?
    @State private var showOcrPicker: Bool = false
    @State private var activeFileImportKind: ActiveFileImportKind?
    @State private var showUnifiedFileImporter: Bool = false
    @State private var ocrBusy: Bool = false
    @State private var ocrBusyAssetIds: Set<String> = []
    @State private var livePinchPctBySegmentId: [UUID: Double] = [:]
    @State private var wrappedImageHeightById: [UUID: CGFloat] = [:]
    @State private var segmentTextHeightById: [UUID: CGFloat] = [:]
    @State private var selectedImageSegmentId: UUID? = nil
    @State private var ocrDraft: OcrDraftPayload?
    @State private var activeDraftAssetIds: [String] = []
    @State private var alreadyAutoIndexedDraftText: String = ""
    @State private var perspectiveCropReq: PerspectiveCropRequest?
    @State private var scopedPdfDoc: ScopedPdfDocument?
    @State private var previewAssetId: String?
    @State private var showTableSheet: Bool = false
    @State private var showWikiLinkPicker: Bool = false
    @State private var backlinks: [NoteRelationItem] = []
    @State private var relatedNotes: [NoteSummary] = []
    @State private var showAlbumVideoPicker: Bool = false
    @State private var showVoicePickerSheet: Bool = false
    @State private var showTranslateSheet: Bool = false
    @State private var autoRecordVoiceId: String?
    @State private var autoOpenDocId: String?
    @State private var showPresenter: Bool = false
    @State private var debounceTask: Task<Void, Never>?
    @State private var recorderRegistry = VoiceRecorderFlushRegistry()
    @State private var editorContentWidth: CGFloat = 0

    // Deferred post-dismiss transitions (zero `Task.sleep` modal races)
    @State private var pendingCropAfterCamera: PerspectiveCropRequest?
    @State private var pendingDraftAfterPdf: OcrDraftPayload?
    @State private var pendingDraftAfterCrop: OcrDraftPayload?
    @State private var pendingRectifyAssetAfterPreview: String?
    @State private var pendingOcrPickerAction: PendingOcrPickerAction?

    private enum ActiveFileImportKind {
        case ocrFile
        case inlineAudio
        case inlineDoc
        case inlineVideo

        var allowedTypes: [UTType] {
            switch self {
            case .ocrFile: return [.pdf, .image]
            case .inlineAudio: return [.audio]
            case .inlineDoc: return [.pdf, .item]
            case .inlineVideo: return [.movie, .mpeg4Movie, .quickTimeMovie]
            }
        }
    }

    private enum PendingOcrPickerAction {
        case cameraRectify
        case importFile
        case rectifyAsset(String)
    }

    private func presentFileImporter(_ kind: ActiveFileImportKind) {
        activeFileImportKind = kind
        showUnifiedFileImporter = true
    }

    public init(note: Note, showBackButton: Bool = true, onToggleSidebar: (() -> Void)? = nil) {
        self.showBackButton = showBackButton
        self.onToggleSidebar = onToggleSidebar
        let mdRaw = note.content["markdown"]?.stringValue
        let htmlRaw = note.content["html"]?.stringValue ?? ""
        let resolvedMd = NoteCodec.stripLegacyDiagramFooterMarkdown(
            (mdRaw?.isEmpty == false) ? mdRaw! : NoteCodec.htmlToMarkdown(htmlRaw)
        )
        let initialEmbeds = NoteCodec.extractTextEmbeds(content: note.content, markdown: resolvedMd)
        let initialVoice = parseTextVoiceClips(note.content)
        let initialDocs = parseTextDocAttachments(note.content)
        let initialVideos = parseTextVideoAttachments(note.content)
        let initialSegments = Self.makeEditableSegments(
            markdown: resolvedMd,
            embeds: initialEmbeds,
            voiceClips: initialVoice,
            docAttachments: initialDocs,
            videoAttachments: initialVideos
        )
        let canonicalMd = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(initialSegments))
        self._currentNote = State(initialValue: note)
        self._title = State(initialValue: note.title)
        self._markdownBody = State(initialValue: canonicalMd)
        self._editSegments = State(initialValue: initialSegments)
        self._focusedSegmentId = State(initialValue: initialSegments.last(where: {
            if case .text = $0 { return true }
            return false
        })?.id)
        self._embeds = State(initialValue: initialEmbeds)
        self._voiceClips = State(initialValue: initialVoice)
        self._docAttachments = State(initialValue: initialDocs)
        self._videoAttachments = State(initialValue: initialVideos)
        self._linkedDiagrams = State(initialValue: NoteCodec.extractLinkedDiagrams(content: note.content))
    }

    public var body: some View {
        applyEditorPresentations(to: applyEditorLifecycle(to: editorMainLayout))
    }

    private var editorMainLayout: some View {
        VStack(spacing: 0) {
            editorTopBar
            Divider().overlay(palette.borderSubtle)

            // Sticky Title + Edit/Preview Toggle
            HStack(spacing: 10) {
                TextField("标题", text: $title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .textFieldStyle(.plain)
                    .onChange(of: title) { _ in
                        selectedImageSegmentId = nil
                        scheduleAutoSave()
                    }

                PillSegmentedControl(
                    options: [("edit", "编辑"), ("preview", "预览")],
                    selectedKey: editorMode
                ) { next in
                    selectedImageSegmentId = nil
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    if next != "edit" {
                        flushSaveImmediately()
                    }
                    editorMode = next
                }
                .frame(width: 118)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(palette.bgApp)

            // Main Body Editor (Interleaved Inline Visual Blocks) or Rich Markdown Preview
            if editorMode == "edit" {
                let hasAnyMedia = editSegments.contains {
                    if case .text = $0 { return false }
                    return true
                }
                let allTextEmpty = editSegments.allSatisfy { seg in
                    if case .text(_, let t) = seg { return t.isEmpty }
                    return true
                }
                let refW: CGFloat? = editorContentWidth > 0 ? editorContentWidth : nil

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(buildEditDisplayRows(), id: \.id) { row in
                            switch row {
                            case .singleText(let segIdx, let segId):
                                let isLast = (segIdx == editSegments.count - 1)
                                let minH: CGFloat = !hasAnyMedia ? 300 : (isLast ? 180 : 28)
                                let placeholderText: String = (isLast && allTextEmpty)
                                    ? (hasAnyMedia ? "输入内容…" : "开始记录…")
                                    : ""
                                InlineSegmentTextView(
                                    text: segmentTextBinding(for: segId),
                                    placeholder: placeholderText,
                                    minHeight: minH,
                                    isDark: palette.isDark,
                                    onNaturalTextHeightChange: { h in
                                        if abs((segmentTextHeightById[segId] ?? 0) - h) > 0.5 {
                                            segmentTextHeightById[segId] = h
                                        }
                                    },
                                    onFocus: {
                                        selectedImageSegmentId = nil
                                        focusedSegmentId = segId
                                    },
                                    onSelectionChange: { offset in
                                        selectedImageSegmentId = nil
                                        focusedSegmentId = segId
                                        focusedCursorOffset = offset
                                    },
                                    onPasteImage: { image in
                                        selectedImageSegmentId = nil
                                        focusedSegmentId = segId
                                        if let jpeg = image.jpegData(compressionQuality: 0.9) {
                                            insertImageData(jpeg, mime: "image/jpeg")
                                        }
                                    }
                                )
                            case .imageRow(let imgIdx, let imgId, let aid, let wPct, let wrapMode, let wrapXPct, let wrapYOffsetPt, let wrappedTxtId):
                                let isWrapped = (wrapMode == "left" || wrapMode == "right") && wrappedTxtId != nil
                                let maxAllowed = isWrapped ? 65 : 100
                                let activePct = livePinchPctBySegmentId[imgId] ?? Double(min(maxAllowed, max(20, wPct)))
                                let frac = CGFloat(min(Double(maxAllowed), max(20.0, activePct)) / 100.0)
                                let fullW = max(240, refW ?? (UIScreen.main.bounds.width - 36))
                                let imgW = max(72, fullW * frac)
                                let imgH = max(84, wrappedImageHeightById[imgId] ?? 136)
                                let maxLeftPct = max(0.0, 100.0 - Double(frac * 100.0))
                                let xOffsetPt: CGFloat = {
                                    guard isWrapped else { return 0 }
                                    if let sx = wrapXPct {
                                        let clamped = min(maxLeftPct, max(0.0, sx))
                                        return min(max(0, fullW - imgW), max(0, fullW * CGFloat(clamped / 100.0)))
                                    }
                                    return wrapMode == "right" ? max(0, fullW - imgW) : 0
                                }()
                                let yOffsetPt: CGFloat = isWrapped ? CGFloat(max(0, wrapYOffsetPt ?? 0)) : 0
                                let zAlign: Alignment = isWrapped ? .topLeading : .top
                                let excl = CGRect(x: xOffsetPt, y: yOffsetPt, width: imgW, height: imgH)
                                let hostTextH: CGFloat = {
                                    guard isWrapped, let txtId = wrappedTxtId else { return 0 }
                                    return segmentTextHeightById[txtId] ?? max(96, imgH + 8)
                                }()
                                let precedingTextH: CGFloat = {
                                    guard !isWrapped, imgIdx - 1 >= 0,
                                          case .text(let prevId, let prevTxt) = editSegments[imgIdx - 1],
                                          !prevTxt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                        return 0
                                    }
                                    return segmentTextHeightById[prevId] ?? 96
                                }()
                                let trailingTextH: CGFloat = {
                                    guard !isWrapped, imgIdx + 1 < editSegments.count,
                                          case .text(let nextId, let nextTxt) = editSegments[imgIdx + 1],
                                          !nextTxt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                        return 0
                                    }
                                    return segmentTextHeightById[nextId] ?? 96
                                }()
                                let isAssetOcrBusy = ocrBusy && (ocrBusyAssetIds.isEmpty || ocrBusyAssetIds.contains(aid))
                                let livePinchHook: (Double?) -> Void = { livePct in
                                    if let livePct {
                                        livePinchPctBySegmentId[imgId] = livePct
                                    } else {
                                        livePinchPctBySegmentId.removeValue(forKey: imgId)
                                    }
                                }

                                ZStack(alignment: zAlign) {
                                    if isWrapped, let txtId = wrappedTxtId {
                                        InlineSegmentTextView(
                                            text: segmentTextBinding(for: txtId),
                                            placeholder: "输入环绕文字…",
                                            minHeight: max(96, imgH + 8),
                                            isDark: palette.isDark,
                                            exclusionRect: excl,
                                            onNaturalTextHeightChange: { h in
                                                if abs((segmentTextHeightById[txtId] ?? 0) - h) > 0.5 {
                                                    segmentTextHeightById[txtId] = h
                                                }
                                            },
                                            onFocus: {
                                                selectedImageSegmentId = nil
                                                focusedSegmentId = txtId
                                            },
                                            onSelectionChange: { offset in
                                                selectedImageSegmentId = nil
                                                focusedSegmentId = txtId
                                                focusedCursorOffset = offset
                                            },
                                            onPasteImage: { image in
                                                selectedImageSegmentId = nil
                                                focusedSegmentId = txtId
                                                if let jpeg = image.jpegData(compressionQuality: 0.9) {
                                                    insertImageData(jpeg, mime: "image/jpeg")
                                                }
                                            }
                                        )
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                    } else {
                                        Color.clear
                                            .frame(maxWidth: .infinity, minHeight: max(72, imgH))
                                            .contentShape(Rectangle())
                                            .onTapGesture {
                                                selectedImageSegmentId = nil
                                            }
                                    }

                                    InlineEditableImageCard(
                                        assetId: aid,
                                        vault: viewModel.vault,
                                        ocrBusy: isAssetOcrBusy,
                                        widthPercent: wPct,
                                        wrapMode: wrapMode,
                                        wrapXPct: wrapXPct,
                                        wrapYOffsetPt: wrapYOffsetPt,
                                        hostTextHeightPt: hostTextH,
                                        precedingTextHeightPt: precedingTextH,
                                        trailingTextHeightPt: trailingTextH,
                                        fillContainerWidth: true,
                                        availableWidth: fullW,
                                        isSelected: selectedImageSegmentId == imgId,
                                        canMoveUp: canMoveImage(at: imgIdx, direction: -1),
                                        canMoveDown: canMoveImage(at: imgIdx, direction: 1),
                                        onSelect: { selectedImageSegmentId = imgId },
                                        onTapPreview: { previewAssetId = aid },
                                        onTapOcr: { runOcr(assetIds: [aid]) },
                                        onTapTableOcr: { runTableOcr(assetIds: [aid]) },
                                        onTapRectify: { openRectifierForAsset(aid) },
                                        onTapDelete: {
                                            if selectedImageSegmentId == imgId {
                                                selectedImageSegmentId = nil
                                            }
                                            removeImageSegment(segmentId: imgId)
                                        },
                                        onResizeChange: { w in updateImageSegmentLayout(segmentId: imgId, nextWidth: w) },
                                        onLivePinchPctChange: livePinchHook,
                                        onContinuousWrapDrag: { placement, entrySource, isFinal in
                                            applyContinuousImageDrag(
                                                segmentId: imgId,
                                                placement: placement,
                                                entrySource: entrySource,
                                                isFinalCommit: isFinal
                                            )
                                        },
                                        onWrapChange: { wr in updateImageSegmentLayout(segmentId: imgId, nextWrap: wr) },
                                        onMoveUp: { moveImageSegment(segmentId: imgId, direction: -1, immediateSave: false) },
                                        onMoveDown: { moveImageSegment(segmentId: imgId, direction: 1, immediateSave: false) }
                                    )
                                    .frame(width: imgW)
                                    .measureViewHeight { h in
                                        if abs((wrappedImageHeightById[imgId] ?? 0) - h) > 0.5 {
                                            wrappedImageHeightById[imgId] = h
                                        }
                                    }
                                    .padding(.leading, isWrapped ? xOffsetPt : 0)
                                    .padding(.top, isWrapped ? yOffsetPt : 0)
                                }
                                .frame(maxWidth: .infinity, alignment: zAlign)
                            case .singleVoice(_, let segId, let vid):
                                let clip = voiceClips.first(where: { $0.id == vid }) ?? VoiceClipData(id: vid, title: "语音片段")
                                VoiceClipCardView(
                                    clip: clip,
                                    voiceConfig: viewModel.config.voice,
                                    vault: viewModel.vault,
                                    compact: true,
                                    readOnly: false,
                                    autoStartRecord: autoRecordVoiceId == vid,
                                    recorderRegistry: recorderRegistry,
                                    onRemoveClip: { removeVoiceSegment(segmentId: segId) },
                                    onUpdateClip: { updatedClip, immediate in
                                        if autoRecordVoiceId == vid { autoRecordVoiceId = nil }
                                        var fixed = updatedClip
                                        fixed.id = vid
                                        if let idx = voiceClips.firstIndex(where: { $0.id == vid }) {
                                            voiceClips[idx] = fixed
                                        } else {
                                            voiceClips.append(fixed)
                                        }
                                        if immediate {
                                            isDirty = true
                                            flushSaveImmediately(finalizeRecorders: false)
                                        } else {
                                            scheduleAutoSave()
                                        }
                                    },
                                    onToast: { viewModel.showToast($0) }
                                )
                            case .singleDoc(_, let segId, let did):
                                if let docItem = docAttachments.first(where: { $0.id == did }) {
                                    InlineDocAttachmentCard(
                                        doc: docItem,
                                        vault: viewModel.vault,
                                        readOnly: false,
                                        autoOpenEditor: autoOpenDocId == did,
                                        onAutoOpenConsumed: {
                                            if autoOpenDocId == did { autoOpenDocId = nil }
                                        },
                                        onUpdateDoc: { updated in
                                            var fixed = updated
                                            fixed.id = did
                                            if let idx = docAttachments.firstIndex(where: { $0.id == did }) {
                                                docAttachments[idx] = fixed
                                            } else {
                                                docAttachments.append(fixed)
                                            }
                                            isDirty = true
                                            flushSaveImmediately()
                                        },
                                        onRemoveDoc: { removeDocSegment(segmentId: segId) },
                                        onToast: { viewModel.showToast($0) }
                                    )
                                }
                            case .singleVideo(_, let segId, let videoId):
                                if let videoItem = videoAttachments.first(where: { $0.id == videoId }) {
                                    InlineVideoAttachmentCard(
                                        video: videoItem,
                                        vault: viewModel.vault,
                                        readOnly: false,
                                        onUpdateVideo: { updated in
                                            var fixed = updated
                                            fixed.id = videoId
                                            if let idx = videoAttachments.firstIndex(where: { $0.id == videoId }) {
                                                videoAttachments[idx] = fixed
                                            } else {
                                                videoAttachments.append(fixed)
                                            }
                                            isDirty = true
                                            flushSaveImmediately()
                                        },
                                        onRemoveVideo: { removeVideoSegment(segmentId: segId) },
                                        onToast: { viewModel.showToast($0) }
                                    )
                                }
                            }
                        }

                        let outgoingTokens = NoteLinkGraphEngine.extractWikiLinks(fromMarkdown: markdownBody)
                        if !outgoingTokens.isEmpty {
                            OutgoingWikiLinksStrip(tokens: outgoingTokens) { tok in
                                flushSaveImmediately()
                                Task { await viewModel.openOrCreateWikiLink(tok.raw) }
                            }
                            .padding(.top, 4)
                        }

                        if !linkedDiagrams.isEmpty {
                            Divider().overlay(palette.borderSubtle).padding(.top, 6)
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
                        }

                        if !relatedNotes.isEmpty && !viewModel.isNoteLockedEffective(currentNote.id) {
                            relatedNotesStrip
                                .padding(.top, 6)
                        }
                    }
                    .measureContainerWidth(into: $editorContentWidth)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.bgSurface)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TextMarkdownPreviewPane(
                            markdown: markdownBody,
                            embeds: embeds,
                            voiceClips: voiceClips,
                            docAttachments: docAttachments,
                            videoAttachments: videoAttachments,
                            readOnly: false,
                            ocrBusyAssetIds: ocrBusy ? (ocrBusyAssetIds.isEmpty ? Set(embeds.map(\.assetId)) : ocrBusyAssetIds) : [],
                            onUpdateDoc: { updated in
                                if let idx = docAttachments.firstIndex(where: { $0.id == updated.id }) {
                                    docAttachments[idx] = updated
                                } else {
                                    docAttachments.append(updated)
                                }
                                isDirty = true
                                flushSaveImmediately()
                            },
                            onUpdateVideo: { updated in
                                if let idx = videoAttachments.firstIndex(where: { $0.id == updated.id }) {
                                    videoAttachments[idx] = updated
                                } else {
                                    videoAttachments.append(updated)
                                }
                                isDirty = true
                                flushSaveImmediately()
                            },
                            onOpenWikiLink: { target in
                                flushSaveImmediately()
                                Task { await viewModel.openOrCreateWikiLink(target) }
                            },
                            onResizeAsset: { aid, nextW in
                                updateImageWidthByAssetId(aid, nextWidth: nextW)
                            },
                            onWrapAsset: { aid, nextWrap in
                                updateImageWrapByAssetId(aid, nextWrap: nextWrap)
                            },
                            onLayoutAsset: { aid, nextW, nextWrap, nextX, nextY in
                                updateImageFullLayoutByAssetId(
                                    aid,
                                    nextWidth: nextW,
                                    nextWrap: nextWrap,
                                    nextXPct: nextX,
                                    nextYOffsetPt: nextY
                                )
                            },
                            onMoveAsset: { aid, direction in
                                moveImageLineByAssetId(aid, direction: direction)
                            },
                            onLongPressOcrAsset: { aid in
                                runOcr(assetIds: [aid])
                            },
                            vault: viewModel.vault,
                            onPreviewAsset: { previewAssetId = $0 },
                            onToggleTodoLine: { lineIdx in toggleTodoAtLine(lineIdx) }
                        )

                        let outgoingTokens = NoteLinkGraphEngine.extractWikiLinks(fromMarkdown: markdownBody)
                        if !outgoingTokens.isEmpty {
                            OutgoingWikiLinksStrip(tokens: outgoingTokens) { tok in
                                flushSaveImmediately()
                                Task { await viewModel.openOrCreateWikiLink(tok.raw) }
                            }
                            .padding(.top, 4)
                        }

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

                        if !relatedNotes.isEmpty && !viewModel.isNoteLockedEffective(currentNote.id) {
                            relatedNotesStrip
                        }
                    }
                    .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.bgSurface)
            }

            BacklinksFooterBar(backlinks: backlinks) { targetNoteId in
                flushSaveImmediately()
                Task { await viewModel.openNote(id: targetNoteId) }
            }

            Divider().overlay(palette.borderSubtle)
            bottomMediaBar
        }
        .background(palette.bgApp)
        .navigationBarHidden(true)
    }

    private func applyEditorLifecycle<Content: View>(to view: Content) -> some View {
        view
            .onAppear {
                let tok = flushToken
                viewModel.registerEditorFlushHandler(token: tok) { @MainActor in
                    flushSaveImmediately()
                }
                refreshBacklinks()
            }
            .onDisappear {
                gifConvertTask?.cancel()
                gifConvertTask = nil
                debounceTask?.cancel()
                debounceTask = nil
                viewModel.unregisterEditorFlushHandler(token: flushToken)
                if !isDeleted {
                    flushSaveImmediately()
                }
            }
            .onChange(of: viewModel.activeNote) { nextNote in
                handleActiveNoteChanged(nextNote)
                refreshBacklinks()
            }
            .onChange(of: viewModel.notes) { _ in
                refreshBacklinks()
            }
            .onChange(of: selectedPhotoItem) { newItem in
                handlePickedPhotoOrVideo(newItem)
            }
            .fileImporter(
                isPresented: $showUnifiedFileImporter,
                allowedContentTypes: activeFileImportKind?.allowedTypes ?? [.item],
                allowsMultipleSelection: false
            ) { result in
                handleUnifiedFileImportResult(result)
            }
    }

    private func applyEditorPresentations<Content: View>(to view: Content) -> some View {
        applyEditorCovers(to: applyEditorSheets(to: view))
    }

    private func applyEditorSheets<Content: View>(to view: Content) -> some View {
        view
            .sheet(isPresented: $showMetaSheet) {
                EditorMetaSheetView(
                    note: $currentNote,
                    notebooks: viewModel.config.notebooks
                ) { updatedMeta in
                    currentNote = updatedMeta
                    isDirty = true
                    flushSaveImmediately()
                }
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
            }
            .sheet(isPresented: $showTableSheet) {
                InteractiveTableEditorSheet { tableMd in
                    appendOcrTextIntoFocusedSegment(tableMd)
                    flushSaveImmediately()
                }
                .environment(\.runPalette, palette)
            }
            .sheet(isPresented: $showWikiLinkPicker) {
                WikiLinkPickerSheet(
                    vault: viewModel.vault,
                    excludingNoteId: currentNote.id,
                    onSelectNote: { summary in
                        insertWikiLinkInline(noteId: summary.id, noteTitle: summary.title)
                    },
                    onCreateAndLink: { newTitle in
                        createAndInsertWikiLink(title: newTitle)
                    }
                )
                .environment(\.runPalette, palette)
            }
            .sheet(isPresented: $showVoicePickerSheet) {
                VoiceNotePickerSheetView(vault: viewModel.vault) { pickedClip in
                    insertVoiceClipInline(pickedClip, autoStart: false)
                }
                .environment(\.runPalette, palette)
            }
            .sheet(isPresented: $showAlbumVideoPicker) {
                AlbumVideoPickerView { tempVideoURL in
                    guard let tempVideoURL else { return }
                    importInlineVideoFile(url: tempVideoURL, deleteAfterImport: true)
                }
            }
            .sheet(isPresented: $showTranslateSheet) {
                let fullSrc = editSegments.compactMap { seg -> String? in
                    if case .text(_, let t) = seg, !t.isEmpty { return t }
                    return nil
                }.joined(separator: "\n")
                TranslateTextSheetView(
                    initialText: fullSrc,
                    voiceConfig: viewModel.config.voice,
                    primaryActionTitle: "插入下方"
                ) { translated in
                    if !translated.isEmpty {
                        appendOcrTextIntoFocusedSegment(translated)
                        flushSaveImmediately()
                    }
                }
                .environment(\.runPalette, palette)
            }
            .sheet(item: $scopedPdfDoc, onDismiss: {
                if let draft = pendingDraftAfterPdf {
                    pendingDraftAfterPdf = nil
                    ocrDraft = draft
                }
            }) { pdfSession in
                PdfZoneOcrSheet(
                    session: pdfSession,
                    ocrConfig: viewModel.config.ocr
                ) { mzResult, enabledZoneKeys in
                    let initFmt: String = containsGfmTableSeparator(mzResult.main.markdown) ? "markdown" : "text"
                    let initText = enabledZoneKeys.count >= 2
                        ? (initFmt == "markdown" && !mzResult.merged.markdown.isEmpty ? mzResult.merged.markdown : mzResult.merged.text)
                        : (initFmt == "markdown" && !mzResult.main.markdown.isEmpty ? mzResult.main.markdown : mzResult.main.text)
                    activeDraftAssetIds = []
                    alreadyAutoIndexedDraftText = ""
                    pendingDraftAfterPdf = OcrDraftPayload(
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
                .environment(\.runPalette, palette)
            }
            .sheet(isPresented: $showOcrPicker, onDismiss: {
                guard let action = pendingOcrPickerAction else { return }
                pendingOcrPickerAction = nil
                switch action {
                case .cameraRectify:
                    requestCameraAndOpen(forRectify: true)
                case .importFile:
                    presentFileImporter(.ocrFile)
                case .rectifyAsset(let aid):
                    openRectifierForAsset(aid)
                }
            }) {
                ocrMultiImagePickerSheet
            }
            .sheet(item: $ocrDraft) { draft in
                ocrResultEditorContent(for: draft)
            }
    }

    private func applyEditorCovers<Content: View>(to view: Content) -> some View {
        view
            .fullScreenCover(isPresented: $showPresenter) {
                NotePresenterSheet(note: buildNoteSnapshot())
                    .environmentObject(viewModel)
                    .environment(\.runPalette, palette)
            }
            .fullScreenCover(isPresented: $showCameraSheet, onDismiss: {
                if let req = pendingCropAfterCamera {
                    pendingCropAfterCamera = nil
                    perspectiveCropReq = req
                }
            }) {
                let rectifyAfterCapture = cameraForRectify
                CameraCapturePickerView { image in
                    if rectifyAfterCapture {
                        guard let jpeg = image.jpegData(compressionQuality: 0.92) else { return }
                        pendingCropAfterCamera = PerspectiveCropRequest(
                            imageData: jpeg,
                            mime: "image/jpeg",
                            mode: .cameraCapture
                        )
                    } else if let jpeg = image.jpegData(compressionQuality: 0.9) {
                        insertImageData(jpeg, mime: "image/jpeg")
                    }
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(item: $perspectiveCropReq, onDismiss: {
                if let draft = pendingDraftAfterCrop {
                    pendingDraftAfterCrop = nil
                    ocrDraft = draft
                }
            }) { req in
                PerspectiveCropSheet(request: req) { rectifiedJpeg, secondaryToggleOn in
                    handlePerspectiveConfirmed(
                        request: req,
                        rectifiedJpeg: rectifiedJpeg,
                        secondaryToggleOn: secondaryToggleOn
                    )
                }
            }
            .fullScreenCover(item: Binding(
                get: { previewAssetId.map { IdentifiableAsset(id: $0) } },
                set: { previewAssetId = $0?.id }
            ), onDismiss: {
                if let aid = pendingRectifyAssetAfterPreview {
                    pendingRectifyAssetAfterPreview = nil
                    openRectifierForAsset(aid)
                }
            }) { item in
                FullscreenAssetImageViewer(
                    assetId: item.id,
                    vault: viewModel.vault,
                    onRequestRectify: {
                        pendingRectifyAssetAfterPreview = item.id
                    },
                    onToast: { msg in
                        viewModel.showToast(msg)
                    }
                )
            }
    }

    private func ocrResultEditorContent(for draft: OcrDraftPayload) -> some View {
        OcrResultEditorSheet(
            draft: draft,
            ocrConfig: viewModel.config.ocr,
            voiceConfig: viewModel.config.voice,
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
                appendOcrTextIntoFocusedSegment(txt)
                flushSaveImmediately()
                viewModel.showToast("已插入正文")
            }
        )
        .environment(\.runPalette, palette)
    }

    private func handleActiveNoteChanged(_ nextNote: Note?) {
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
            let nextEmbeds = NoteCodec.extractTextEmbeds(content: nextNote.content, markdown: resolvedMd)
            let nextVoice = parseTextVoiceClips(nextNote.content)
            let nextDocs = parseTextDocAttachments(nextNote.content)
            let nextVideos = parseTextVideoAttachments(nextNote.content)
            let rebuiltSegs = Self.makeEditableSegments(
                markdown: resolvedMd,
                embeds: nextEmbeds,
                voiceClips: nextVoice,
                docAttachments: nextDocs,
                videoAttachments: nextVideos
            )
            let canonicalMd = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(rebuiltSegs))
            currentNote = nextNote
            if title != nextNote.title {
                suppressNextAutoSave = true
                title = nextNote.title
            }
            markdownBody = canonicalMd
            editSegments = rebuiltSegs
            focusedSegmentId = rebuiltSegs.last(where: {
                if case .text = $0 { return true }
                return false
            })?.id
            embeds = nextEmbeds
            voiceClips = nextVoice
            docAttachments = nextDocs
            videoAttachments = nextVideos
            linkedDiagrams = NoteCodec.extractLinkedDiagrams(content: nextNote.content)
            saveStatus = "已保存"
        } else {
            currentNote.pinned = nextNote.pinned
            currentNote.favorite = nextNote.favorite
            currentNote.notebookId = nextNote.notebookId
            currentNote.tags = nextNote.tags
            currentNote.trashed = nextNote.trashed
            currentNote.trashedAt = nextNote.trashedAt
            currentNote.syncMeta = nextNote.syncMeta
            currentNote.noteLock = nextNote.noteLock
        }
    }

    private func handlePickedPhotoOrVideo(_ newItem: PhotosPickerItem?) {
        guard let newItem else { return }
        gifConvertTask?.cancel()
        gifConvertTask = Task { @MainActor in
            defer {
                gifConvertTask = nil
                selectedPhotoItem = nil
            }
            let isVideo = newItem.supportedContentTypes.contains {
                $0.conforms(to: .movie) || $0.conforms(to: .video)
            }
            if isVideo {
                saveStatus = "正在转换动图…"
                do {
                    guard let picked = try await newItem.loadTransferable(type: PickedVideoTransferable.self) else {
                        saveStatus = isDirty ? "未保存" : "已保存"
                        viewModel.showToast("读取视频失败")
                        return
                    }
                    defer { try? FileManager.default.removeItem(at: picked.url) }
                    try Task.checkCancellation()
                    let gifData = try await VideoGifConverter.convertVideoToGif(url: picked.url)
                    try Task.checkCancellation()
                    insertImageData(gifData, mime: "image/gif", toastOnSuccess: "已插入动图")
                } catch is CancellationError {
                    saveStatus = isDirty ? "未保存" : "已保存"
                } catch let vErr as VaultError {
                    saveStatus = isDirty ? "未保存" : "已保存"
                    viewModel.showToast(vErr.localizedDescription)
                } catch {
                    saveStatus = isDirty ? "未保存" : "已保存"
                    if !Task.isCancelled && (error as NSError).code != NSUserCancelledError {
                        viewModel.showToast("动图转换失败")
                    }
                }
            } else if let data = try? await newItem.loadTransferable(type: Data.self) {
                guard !Task.isCancelled else { return }
                let effMime = ImageTranscoder.isGifBytes(data) ? "image/gif" : "image/jpeg"
                insertImageData(data, mime: effMime)
            } else if !Task.isCancelled {
                viewModel.showToast("读取图片失败")
            }
        }
    }

    private func handleUnifiedFileImportResult(_ result: Result<[URL], Error>) {
        let kind = activeFileImportKind
        activeFileImportKind = nil
        switch result {
        case .success(let urls):
            guard let first = urls.first, let kind else { return }
            switch kind {
            case .ocrFile:
                handleImportedOcrFile(url: first)
            case .inlineAudio:
                importInlineAudioFile(url: first)
            case .inlineDoc:
                importInlineDocFile(url: first)
            case .inlineVideo:
                importInlineVideoFile(url: first, deleteAfterImport: false)
            }
        case .failure(let err):
            if (err as NSError).code != NSUserCancelledError {
                viewModel.showToast("读取文件失败")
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

            if gifConvertTask != nil {
                Button("取消") {
                    gifConvertTask?.cancel()
                    gifConvertTask = nil
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.danger)
            }

            Spacer()

            Button {
                flushSaveImmediately()
                viewModel.presentQuickCapture(mode: .text)
            } label: {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("速记")

            Button {
                flushSaveImmediately()
                showPresenter = true
            } label: {
                Image(systemName: "play.rectangle")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 32, height: 32)
            }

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
                Task { await viewModel.openNoteLockSetup(forNoteId: currentNote.id) }
            } label: {
                let lockedConfigured = currentNote.noteLock?.enabled == true
                Image(systemName: lockedConfigured ? "lock.open" : "lock")
                    .font(.system(size: 15))
                    .foregroundStyle(lockedConfigured ? palette.accent : palette.textMuted)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel(currentNote.noteLock?.enabled == true ? "已加锁" : "加锁")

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
                if !viewModel.isNoteLockedEffective(currentNote.id) {
                    let readingThis = OfflineTtsPlayer.shared.isActive && OfflineTtsPlayer.shared.activeNoteId == currentNote.id
                    Button {
                        flushSaveImmediately()
                        let snap = buildNoteSnapshot()
                        if readingThis {
                            OfflineTtsPlayer.shared.stop()
                        } else if !OfflineTtsPlayer.shared.startReading(note: snap) {
                            viewModel.showToast("暂无可朗读内容")
                        }
                    } label: {
                        Label(readingThis ? "停止朗读" : "朗读", systemImage: readingThis ? "stop.circle" : "speaker.wave.2")
                    }
                }
                if currentNote.noteLock?.enabled == true {
                    Button {
                        flushSaveImmediately()
                        Task { await viewModel.relockNoteNow(noteId: currentNote.id) }
                    } label: {
                        Label("立即锁定", systemImage: "lock.fill")
                    }
                    Button {
                        flushSaveImmediately()
                        Task { await viewModel.openNoteLockSetup(forNoteId: currentNote.id) }
                    } label: {
                        Label("修改口令", systemImage: "lock")
                    }
                } else {
                    Button {
                        flushSaveImmediately()
                        Task { await viewModel.openNoteLockSetup(forNoteId: currentNote.id) }
                    } label: {
                        Label("加锁", systemImage: "lock")
                    }
                }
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
                    Task { await viewModel.presentPdfShare(for: buildNoteSnapshot()) }
                } label: {
                    Label("导出 PDF", systemImage: "doc.richtext")
                }
                Button {
                    flushSaveImmediately()
                    Task { await viewModel.presentLongImageShare(for: buildNoteSnapshot()) }
                } label: {
                    Label("导出长图", systemImage: "photo")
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
                        gifConvertTask?.cancel()
                        gifConvertTask = nil
                        isDirty = false
                        isDeleted = true
                        recorderRegistry.cancelAllActiveRecordings()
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
        let charCount = NoteCodec.countVisibleBodyChars(Self.blocksFromSegments(editSegments))
        return HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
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

                    PhotosPicker(selection: $selectedPhotoItem, matching: .any(of: [.images, .videos])) {
                        HStack(spacing: 4) {
                            Image(systemName: "photo")
                            Text("相册")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    }

                    Menu {
                        Button {
                            showAlbumVideoPicker = true
                        } label: {
                            Label("相册视频", systemImage: "video")
                        }
                        Button {
                            presentFileImporter(.inlineVideo)
                        } label: {
                            Label("导入视频", systemImage: "video.badge.plus")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "video")
                            Text("视频")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    }

                    Button {
                        showWikiLinkPicker = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "link")
                            Text("关联")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    }

                    Button {
                        showTableSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "tablecells")
                            Text("表格")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    }

                    Menu {
                        Button {
                            presentFileImporter(.inlineDoc)
                        } label: {
                            Label("导入文件", systemImage: "doc.badge.plus")
                        }
                        Button {
                            createBlankInlineDoc(kind: "doc")
                        } label: {
                            Label("新建文档", systemImage: "doc.text")
                        }
                        Button {
                            createBlankInlineDoc(kind: "sheet")
                        } label: {
                            Label("新建表格", systemImage: "tablecells")
                        }
                        Button {
                            createBlankInlineDoc(kind: "ppt")
                        } label: {
                            Label("新建演示", systemImage: "rectangle.on.rectangle")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.text")
                            Text("文档")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    }

                    Menu {
                        Button {
                            let clipId = "vc-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10))"
                            insertVoiceClipInline(VoiceClipData(id: clipId, title: "语音片段"), autoStart: true)
                        } label: {
                            Label("立即录音", systemImage: "mic.fill")
                        }
                        Button {
                            showVoicePickerSheet = true
                        } label: {
                            Label("插入语音笔记", systemImage: "waveform")
                        }
                        Button {
                            presentFileImporter(.inlineAudio)
                        } label: {
                            Label("导入音频", systemImage: "waveform.badge.plus")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "mic")
                            Text("语音")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    }

                    Button {
                        showTranslateSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "character.bubble")
                            Text("翻译")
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
                                Button {
                                    runTableOcr(assetIds: [embeds[0].assetId])
                                } label: {
                                    Label("识表", systemImage: "tablecells.badge.ellipsis")
                                }
                            }
                            Button {
                                requestCameraAndOpen(forRectify: true)
                            } label: {
                                Label("拍照矫正", systemImage: "camera.viewfinder")
                            }
                            Button {
                                presentFileImporter(.ocrFile)
                            } label: {
                                Label("选择文件", systemImage: "doc")
                            }
                        } label: {
                            ocrButtonLabel
                        }
                        .disabled(ocrBusy)
                    }
                }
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
                        pendingOcrPickerAction = .cameraRectify
                        showOcrPicker = false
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
                        pendingOcrPickerAction = .importFile
                        showOcrPicker = false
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
                                    pendingOcrPickerAction = .rectifyAsset(item.assetId)
                                    showOcrPicker = false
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
        var nextContent: [String: JSONValue] = [
            "html": .string(NoteCodec.markdownToHtml(finalMd)),
            "markdown": .string(finalMd),
            "embeds": .array(diagramsArray),
        ]
        if !voiceClips.isEmpty {
            nextContent["voiceClips"] = .array(voiceClips.map { .object(encodeVoiceNoteContent($0, includeClipMeta: true)) })
        }
        if !docAttachments.isEmpty {
            nextContent["docAttachments"] = .array(docAttachments.map { .object(encodeDocAttachmentJson($0)) })
        }
        if !videoAttachments.isEmpty {
            nextContent["videoAttachments"] = .array(videoAttachments.map { .object(encodeVideoAttachmentJson($0)) })
        }
        updated.content = nextContent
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

    private func flushSaveImmediately(finalizeRecorders: Bool = true) {
        if finalizeRecorders && !isDeleted {
            recorderRegistry.finalizeAllActiveRecordings()
        }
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

    private func isKnownValidAssetId(_ rawAid: String) -> Bool {
        let aid = rawAid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard NoteCodec.isValidAssetId(aid) else { return false }
        if embeds.contains(where: { $0.assetId.caseInsensitiveCompare(aid) == .orderedSame }) {
            return true
        }
        return (try? viewModel.vault.getAssetBytes(assetId: aid)) != nil
    }

    private func segmentTextBinding(for segId: UUID) -> Binding<String> {
        Binding(
            get: {
                guard let idx = editSegments.firstIndex(where: { $0.id == segId }),
                      case .text(_, let t) = editSegments[idx] else {
                    return ""
                }
                return t
            },
            set: { nextVal in
                guard let idx = editSegments.firstIndex(where: { $0.id == segId }),
                      case .text(_, let prevVal) = editSegments[idx],
                      nextVal != prevVal else {
                    return
                }
                if selectedImageSegmentId != nil {
                    selectedImageSegmentId = nil
                }
                if let regex = Self.inlinePasteAssetRegex {
                    let ns = nextVal as NSString
                    if regex.firstMatch(in: nextVal, range: NSRange(location: 0, length: ns.length)) != nil {
                        let expandedBlocks = NoteCodec.parseBodyBlocks(markdown: nextVal)
                        var expandedItems: [EditableSegmentItem] = []
                        var didExpandAnyMedia = false

                        func appendOrMergeText(_ textPiece: String) {
                            if let lastIdx = expandedItems.indices.last,
                               case .text(let prevId, let prevStr) = expandedItems[lastIdx] {
                                expandedItems[lastIdx] = .text(id: prevId, content: "\(prevStr)\n\(textPiece)")
                            } else {
                                expandedItems.append(.text(id: UUID(), content: textPiece))
                            }
                        }

                        for b in expandedBlocks {
                            switch b {
                            case .text(let s):
                                appendOrMergeText(s)
                            case .image(let aid, let alt, let w, let wr, let xPct, let yOff):
                                if isKnownValidAssetId(aid) {
                                    let cleanAid = aid.lowercased()
                                    if !embeds.contains(where: { $0.assetId.caseInsensitiveCompare(cleanAid) == .orderedSame }) {
                                        embeds.append(TextEmbedItem(assetId: cleanAid, mime: "image/jpeg", name: "image"))
                                    }
                                    expandedItems.append(
                                        .image(
                                            id: UUID(),
                                            assetId: cleanAid,
                                            alt: alt,
                                            widthPercent: w,
                                            wrapMode: wr,
                                            wrapXPct: xPct,
                                            wrapYOffsetPt: yOff
                                        )
                                    )
                                    didExpandAnyMedia = true
                                } else {
                                    let formattedAlt = NoteCodec.formatImageAltMeta(
                                        alt,
                                        widthPercent: w,
                                        wrapMode: wr,
                                        wrapXPct: xPct,
                                        wrapYOffsetPt: yOff
                                    )
                                    appendOrMergeText("![\(formattedAlt)](asset://\(aid))")
                                }
                            case .voice(let vid):
                                if voiceClips.contains(where: { $0.id == vid }) {
                                    expandedItems.append(.voice(id: UUID(), voiceId: vid))
                                    didExpandAnyMedia = true
                                } else {
                                    appendOrMergeText("![语音](voice://\(vid))")
                                }
                            case .doc(let did):
                                if docAttachments.contains(where: { $0.id == did }) {
                                    expandedItems.append(.doc(id: UUID(), docId: did))
                                    didExpandAnyMedia = true
                                } else {
                                    appendOrMergeText("![文档](doc://\(did))")
                                }
                            case .video(let videoId):
                                if videoAttachments.contains(where: { $0.id == videoId }) {
                                    expandedItems.append(.video(id: UUID(), videoId: videoId))
                                    didExpandAnyMedia = true
                                } else {
                                    appendOrMergeText("![视频](video://\(videoId))")
                                }
                            }
                        }

                        if didExpandAnyMedia {
                            editSegments.replaceSubrange(idx...idx, with: expandedItems)
                            focusedSegmentId = expandedItems.last(where: {
                                if case .text = $0 { return true }
                                return false
                            })?.id ?? focusedSegmentId
                            markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
                            scheduleAutoSave()
                            return
                        }
                    }
                }
                editSegments[idx] = .text(id: segId, content: nextVal)
                markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
                scheduleAutoSave()
            }
        )
    }

    private func insertImageSegmentInline(item: TextEmbedItem) {
        if !embeds.contains(where: { $0.assetId.caseInsensitiveCompare(item.assetId) == .orderedSame }) {
            embeds.append(item)
        }
        let targetIdx: Int? = {
            if let fid = focusedSegmentId,
               let exact = editSegments.firstIndex(where: { $0.id == fid }),
               case .text = editSegments[exact] {
                return exact
            }
            return editSegments.lastIndex(where: {
                if case .text = $0 { return true }
                return false
            })
        }()

        let afterId = UUID()
        if let idx = targetIdx, case .text(let segId, let rawText) = editSegments[idx] {
            let ns = rawText as NSString
            let clampedOffset = min(max(0, focusedCursorOffset), ns.length)
            var before = ns.substring(to: clampedOffset)
            if before.hasSuffix("\n") { before.removeLast() }
            var after = ns.substring(from: clampedOffset)
            if after.hasPrefix("\n") { after.removeFirst() }
            editSegments[idx] = .text(id: segId, content: before)
            editSegments.insert(.image(id: UUID(), assetId: item.assetId, alt: "图片"), at: idx + 1)
            editSegments.insert(.text(id: afterId, content: after), at: idx + 2)
        } else {
            editSegments.append(.image(id: UUID(), assetId: item.assetId, alt: "图片"))
            editSegments.append(.text(id: afterId, content: ""))
        }
        focusedSegmentId = afterId
        focusedCursorOffset = 0
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
        flushSaveImmediately()
    }

    private func appendOcrTextIntoFocusedSegment(_ txt: String) {
        let targetIdx: Int? = {
            if let fid = focusedSegmentId,
               let exact = editSegments.firstIndex(where: { $0.id == fid }),
               case .text = editSegments[exact] {
                return exact
            }
            return editSegments.lastIndex(where: {
                if case .text = $0 { return true }
                return false
            })
        }()
        if let idx = targetIdx, case .text(let segId, let curText) = editSegments[idx] {
            let nextText = curText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? txt
                : "\(curText)\n\n\(txt)"
            editSegments[idx] = .text(id: segId, content: nextText)
            focusedSegmentId = segId
            focusedCursorOffset = (nextText as NSString).length
        } else {
            let newId = UUID()
            editSegments.append(.text(id: newId, content: txt))
            focusedSegmentId = newId
            focusedCursorOffset = (txt as NSString).length
        }
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
    }

    private func refreshBacklinks() {
        guard viewModel.vaultStatus.unlocked else {
            backlinks = []
            relatedNotes = []
            return
        }
        let targetId = currentNote.id
        backlinks = (try? NoteLinkGraphEngine.relations(for: targetId, in: viewModel.vault).backlinks) ?? []
        if viewModel.isNoteLockedEffective(targetId) {
            relatedNotes = []
        } else {
            let vault = viewModel.vault
            Task.detached(priority: .utility) {
                let items = vault.relatedNotes(for: targetId, limit: 4)
                await MainActor.run {
                    if currentNote.id == targetId && !viewModel.isNoteLockedEffective(targetId) {
                        relatedNotes = items
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var relatedNotesStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("相关推荐")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.textSecondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(relatedNotes) { item in
                        Button {
                            let targetId = item.id
                            flushSaveImmediately()
                            Task { await viewModel.openNote(id: targetId) }
                        } label: {
                            HStack(spacing: 5) {
                                NoteTypeBadgeView(type: item.type)
                                Text(item.title.isEmpty ? "无标题" : item.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.bgInset, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func insertWikiLinkInline(noteId: String, noteTitle: String) {
        let token = NoteCodec.formatWikiLinkMarkdown(noteId: noteId, noteTitle: noteTitle)
        let targetIdx: Int? = {
            if let fid = focusedSegmentId,
               let exact = editSegments.firstIndex(where: { $0.id == fid }),
               case .text = editSegments[exact] {
                return exact
            }
            return editSegments.lastIndex(where: {
                if case .text = $0 { return true }
                return false
            })
        }()
        if let idx = targetIdx, case .text(let segId, let rawText) = editSegments[idx] {
            let ns = rawText as NSString
            let clamped = min(max(0, focusedCursorOffset), ns.length)
            let before = ns.substring(to: clamped)
            let after = ns.substring(from: clamped)
            let nextText = "\(before)\(token)\(after)"
            editSegments[idx] = .text(id: segId, content: nextText)
            focusedSegmentId = segId
            focusedCursorOffset = (before as NSString).length + (token as NSString).length
        } else {
            let newId = UUID()
            editSegments.append(.text(id: newId, content: token))
            focusedSegmentId = newId
            focusedCursorOffset = (token as NSString).length
        }
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
        flushSaveImmediately()
    }

    private func createAndInsertWikiLink(title: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let effTitle = cleanTitle.isEmpty ? "未命名图文笔记" : cleanTitle
        guard let created = try? viewModel.vault.createNote(
            type: "text",
            title: effTitle,
            notebookId: currentNote.notebookId
        ) else {
            viewModel.showToast("新建失败")
            return
        }
        viewModel.refreshNotes()
        insertWikiLinkInline(noteId: created.id, noteTitle: created.title)
    }

    private enum EditDisplayRow {
        case singleText(segIdx: Int, segId: UUID)
        case imageRow(
            imgIdx: Int,
            imgId: UUID,
            assetId: String,
            widthPercent: Int,
            wrapMode: String,
            wrapXPct: Double?,
            wrapYOffsetPt: Int?,
            wrappedTxtId: UUID?
        )
        case singleVoice(segIdx: Int, segId: UUID, voiceId: String)
        case singleDoc(segIdx: Int, segId: UUID, docId: String)
        case singleVideo(segIdx: Int, segId: UUID, videoId: String)

        var id: UUID {
            switch self {
            case .singleText(_, let id): return id
            case .imageRow(_, let id, _, _, _, _, _, _): return id
            case .singleVoice(_, let id, _): return id
            case .singleDoc(_, let id, _): return id
            case .singleVideo(_, let id, _): return id
            }
        }
    }

    private func buildEditDisplayRows() -> [EditDisplayRow] {
        var rows: [EditDisplayRow] = []
        var i = 0
        while i < editSegments.count {
            switch editSegments[i] {
            case .image(let imgId, let aid, _, let wPct, let wrapMode, let wrapXPct, let wrapYOffsetPt):
                if (wrapMode == "left" || wrapMode == "right"),
                   i + 1 < editSegments.count,
                   case .text(let txtId, _) = editSegments[i + 1] {
                    rows.append(
                        .imageRow(
                            imgIdx: i,
                            imgId: imgId,
                            assetId: aid,
                            widthPercent: wPct,
                            wrapMode: wrapMode,
                            wrapXPct: wrapXPct,
                            wrapYOffsetPt: wrapYOffsetPt,
                            wrappedTxtId: txtId
                        )
                    )
                    i += 2
                    continue
                }
                rows.append(
                    .imageRow(
                        imgIdx: i,
                        imgId: imgId,
                        assetId: aid,
                        widthPercent: wPct,
                        wrapMode: wrapMode,
                        wrapXPct: wrapXPct,
                        wrapYOffsetPt: wrapYOffsetPt,
                        wrappedTxtId: nil
                    )
                )
                i += 1
            case .voice(let vId, let voiceId):
                rows.append(.singleVoice(segIdx: i, segId: vId, voiceId: voiceId))
                i += 1
            case .doc(let dId, let docId):
                rows.append(.singleDoc(segIdx: i, segId: dId, docId: docId))
                i += 1
            case .video(let vidSegId, let videoId):
                rows.append(.singleVideo(segIdx: i, segId: vidSegId, videoId: videoId))
                i += 1
            case .text(let txtId, let content):
                if content.isEmpty,
                   i + 1 < editSegments.count,
                   case .image(_, _, _, _, let nextWrap, _, _) = editSegments[i + 1],
                   (nextWrap == "left" || nextWrap == "right") {
                    i += 1
                    continue
                }
                rows.append(.singleText(segIdx: i, segId: txtId))
                i += 1
            }
        }
        return rows
    }

    private func canMoveImage(at idx: Int, direction: Int) -> Bool {
        if direction < 0 {
            if idx <= 0 { return false }
            if case .text(_, let t) = editSegments[idx - 1], !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            return idx >= 2
        } else {
            if idx >= editSegments.count - 1 { return false }
            if case .text(_, let t) = editSegments[idx + 1], !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            return idx + 2 < editSegments.count
        }
    }

    private func applyContinuousImageDrag(
        segmentId: UUID,
        placement: ContinuousWrapPlacement,
        entrySource: String?,
        isFinalCommit: Bool
    ) {
        guard var idx = editSegments.firstIndex(where: { $0.id == segmentId }),
              case .image(let id, let aid, let alt, let curW, let curWrap, let curX, let curY) = editSegments[idx] else {
            return
        }

        if let entrySource {
            if entrySource == "preceding",
               idx - 1 >= 0,
               case .text(let prevId, let prevStr) = editSegments[idx - 1] {
                let cleanPrev = prevStr.trimmingCharacters(in: .newlines)
                editSegments[idx - 1] = .text(id: prevId, content: "")
                if idx + 1 < editSegments.count,
                   case .text(let nextId, let nextStr) = editSegments[idx + 1] {
                    let cleanNext = String(nextStr.drop(while: { $0 == "\n" }))
                    let merged = cleanNext.isEmpty ? cleanPrev : (cleanPrev.isEmpty ? cleanNext : "\(cleanPrev)\n\(cleanNext)")
                    editSegments[idx + 1] = .text(id: nextId, content: merged)
                } else {
                    editSegments.insert(.text(id: UUID(), content: cleanPrev), at: idx + 1)
                }
            } else if entrySource == "trailing" {
                if idx + 1 >= editSegments.count {
                    editSegments.append(.text(id: UUID(), content: ""))
                } else if case .text(let nextId, let nextStr) = editSegments[idx + 1] {
                    if nextStr.hasPrefix("\n") {
                        editSegments[idx + 1] = .text(id: nextId, content: String(nextStr.drop(while: { $0 == "\n" })))
                    }
                } else {
                    editSegments.insert(.text(id: UUID(), content: ""), at: idx + 1)
                }
            }
        }

        if placement.isWrapped {
            if idx + 1 >= editSegments.count {
                editSegments.append(.text(id: UUID(), content: ""))
            } else if case .text = editSegments[idx + 1] {
                // Host text segment already paired
            } else {
                editSegments.insert(.text(id: UUID(), content: ""), at: idx + 1)
            }
            let nextItem: EditableSegmentItem = .image(
                id: id,
                assetId: aid,
                alt: alt,
                widthPercent: placement.widthPercent,
                wrapMode: placement.wrapMode,
                wrapXPct: placement.wrapXPct,
                wrapYOffsetPt: placement.wrapYOffsetPt
            )
            if editSegments[idx] != nextItem {
                editSegments[idx] = nextItem
            }
            if isFinalCommit {
                markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
                scheduleAutoSave()
            }
            return
        }

        // Hovering in top/bottom exit zone (`!placement.isWrapped`)
        guard isFinalCommit else {
            if (curWrap == "left" || curWrap == "right") && placement.exitEdge == "top" && (curY ?? 0) != 0 {
                editSegments[idx] = .image(
                    id: id,
                    assetId: aid,
                    alt: alt,
                    widthPercent: curW,
                    wrapMode: curWrap,
                    wrapXPct: curX,
                    wrapYOffsetPt: 0
                )
            }
            return
        }

        // Final commit of top/bottom exit back to standalone `"none"`
        let standaloneW = min(100, max(20, curW))
        if placement.exitEdge == "bottom",
           idx + 1 < editSegments.count,
           case .text(let hostId, let hostStr) = editSegments[idx + 1] {
            if idx - 1 >= 0, case .text(let prevId, let prevStr) = editSegments[idx - 1] {
                let mergedAbove: String
                if prevStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    mergedAbove = hostStr
                } else if hostStr.isEmpty {
                    mergedAbove = prevStr
                } else {
                    mergedAbove = "\(prevStr)\n\(hostStr)"
                }
                editSegments[idx - 1] = .text(id: prevId, content: mergedAbove)
                editSegments[idx + 1] = .text(id: hostId, content: "")
            } else {
                editSegments.remove(at: idx + 1)
                editSegments.insert(.text(id: hostId, content: hostStr), at: idx)
                idx += 1
                if idx + 1 >= editSegments.count {
                    editSegments.append(.text(id: UUID(), content: ""))
                } else if case .text = editSegments[idx + 1] {
                    // Existing trailing text
                } else {
                    editSegments.insert(.text(id: UUID(), content: ""), at: idx + 1)
                }
            }
        } else {
            if idx == 0 {
                editSegments.insert(.text(id: UUID(), content: ""), at: 0)
                idx += 1
            }
            if idx + 1 >= editSegments.count {
                editSegments.append(.text(id: UUID(), content: ""))
            } else if case .text = editSegments[idx + 1] {
                // Keep host text right below standalone image
            } else {
                editSegments.insert(.text(id: UUID(), content: ""), at: idx + 1)
            }
        }
        editSegments[idx] = .image(
            id: id,
            assetId: aid,
            alt: alt,
            widthPercent: standaloneW,
            wrapMode: "none",
            wrapXPct: nil,
            wrapYOffsetPt: nil
        )
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        scheduleAutoSave()
    }

    private func updateImageSegmentLayout(
        segmentId: UUID,
        nextWidth: Int? = nil,
        nextWrap: String? = nil,
        nextXPct: Double?? = nil,
        nextYOffsetPt: Int?? = nil
    ) {
        guard var idx = editSegments.firstIndex(where: { $0.id == segmentId }),
              case .image(let id, let aid, let alt, let curW, let curWrap, let curX, let curY) = editSegments[idx] else {
            return
        }
        let rawWrap = (nextWrap ?? curWrap).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedWrap = (rawWrap == "around") ? "left" : ((rawWrap == "left" || rawWrap == "right") ? rawWrap : "none")
        let maxAllowed = (resolvedWrap == "left" || resolvedWrap == "right") ? 65 : 100
        let resolvedWidth: Int
        if let nw = nextWidth {
            resolvedWidth = min(maxAllowed, max(20, nw))
        } else if (resolvedWrap == "left" || resolvedWrap == "right") && curW > 65 {
            resolvedWidth = 45
        } else {
            resolvedWidth = min(maxAllowed, max(20, curW))
        }

        var structureChanged = false
        if resolvedWrap == "left" || resolvedWrap == "right" {
            if idx + 1 >= editSegments.count {
                editSegments.append(.text(id: UUID(), content: ""))
                structureChanged = true
            } else if case .text(let nextTxtId, let nextTxtContent) = editSegments[idx + 1] {
                if resolvedWrap != curWrap && nextTxtContent.hasPrefix("\n") {
                    let trimmedLead = String(nextTxtContent.drop(while: { $0 == "\n" }))
                    editSegments[idx + 1] = .text(id: nextTxtId, content: trimmedLead)
                    structureChanged = true
                }
            } else {
                editSegments.insert(.text(id: UUID(), content: ""), at: idx + 1)
                structureChanged = true
            }

            if curWrap == "none",
               idx + 1 < editSegments.count,
               case .text(let nextTxtId, let nextTxtContent) = editSegments[idx + 1],
               nextTxtContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               idx - 1 >= 0,
               case .text(let prevTxtId, let prevTxtContent) = editSegments[idx - 1],
               let split = NoteCodec.splitLastNonEmptyParagraph(from: prevTxtContent) {
                editSegments[idx - 1] = .text(id: prevTxtId, content: split.remainingPreceding)
                editSegments[idx + 1] = .text(id: nextTxtId, content: split.extractedParagraph)
                structureChanged = true
            }
        } else if nextWrap != nil {
            if idx == 0 {
                editSegments.insert(.text(id: UUID(), content: ""), at: 0)
                idx += 1
                structureChanged = true
            }
            if idx + 1 >= editSegments.count {
                editSegments.append(.text(id: UUID(), content: ""))
                structureChanged = true
            } else if case .text = editSegments[idx + 1] {
                // Clean block separation already present
            } else {
                editSegments.insert(.text(id: UUID(), content: ""), at: idx + 1)
                structureChanged = true
            }
        }

        var resolvedX: Double? = nil
        var resolvedY: Int? = nil
        if resolvedWrap == "left" || resolvedWrap == "right" {
            let maxLeft = min(85.0, Double(max(0, 100 - resolvedWidth)))
            let candidateX: Double?
            if let explicitX = nextXPct {
                candidateX = explicitX
            } else if rawWrap == "around" {
                candidateX = Double(max(0, 100 - resolvedWidth)) * 0.5
            } else if nextWrap != nil && nextWrap != curWrap {
                candidateX = nil
            } else {
                candidateX = curX
            }
            if let xv = candidateX, xv.isFinite {
                resolvedX = min(maxLeft, max(0.0, (xv * 10.0).rounded() / 10.0))
            }

            let candidateY: Int? = (nextYOffsetPt != nil) ? nextYOffsetPt! : ((nextWrap != nil && curWrap == "none") ? nil : curY)
            if let yv = candidateY, yv > 0 {
                resolvedY = min(4000, yv)
            }
            if resolvedY == nil, let xv = resolvedX {
                if (resolvedWrap == "left" && xv <= 0.5) || (resolvedWrap == "right" && abs(xv - Double(100 - resolvedWidth)) <= 0.5) {
                    resolvedX = nil
                }
            }
        }

        guard structureChanged || resolvedWidth != curW || resolvedWrap != curWrap || resolvedX != curX || resolvedY != curY else {
            return
        }
        editSegments[idx] = .image(
            id: id,
            assetId: aid,
            alt: alt,
            widthPercent: resolvedWidth,
            wrapMode: resolvedWrap,
            wrapXPct: resolvedX,
            wrapYOffsetPt: resolvedY
        )
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        scheduleAutoSave()
    }

    private func updateImageFullLayoutByAssetId(
        _ assetId: String,
        nextWidth: Int,
        nextWrap: String,
        nextXPct: Double?,
        nextYOffsetPt: Int?
    ) {
        let matchingIds: [UUID] = editSegments.compactMap { seg in
            if case .image(let id, let aid, _, _, _, _, _) = seg,
               aid.caseInsensitiveCompare(assetId) == .orderedSame {
                return id
            }
            return nil
        }
        for segId in matchingIds {
            updateImageSegmentLayout(
                segmentId: segId,
                nextWidth: nextWidth,
                nextWrap: nextWrap,
                nextXPct: .some(nextXPct),
                nextYOffsetPt: .some(nextYOffsetPt)
            )
        }
    }

    private func updateImageWrapByAssetId(_ assetId: String, nextWrap: String) {
        let matchingIds: [UUID] = editSegments.compactMap { seg in
            if case .image(let id, let aid, _, _, _, _, _) = seg,
               aid.caseInsensitiveCompare(assetId) == .orderedSame {
                return id
            }
            return nil
        }
        for segId in matchingIds {
            updateImageSegmentLayout(segmentId: segId, nextWrap: nextWrap)
        }
    }

    private func moveImageLineByAssetId(_ assetId: String, direction: Int) {
        guard let segId = editSegments.first(where: { seg in
            if case .image(_, let aid, _, _, _, _, _) = seg {
                return aid.caseInsensitiveCompare(assetId) == .orderedSame
            }
            return false
        })?.id else {
            return
        }
        moveImageSegment(segmentId: segId, direction: direction, immediateSave: false)
    }

    private func updateImageWidthByAssetId(_ assetId: String, nextWidth: Int) {
        var changed = false
        for idx in editSegments.indices {
            if case .image(let id, let aid, let alt, let curW, let curWrap, let curX, let curY) = editSegments[idx],
               aid.caseInsensitiveCompare(assetId) == .orderedSame {
                let maxAllowed = (curWrap == "left" || curWrap == "right") ? 65 : 100
                let clamped = min(maxAllowed, max(20, nextWidth))
                let clampedX = curX.map { min(Double(max(0, 100 - clamped)), max(0.0, $0)) }
                if clamped != curW || clampedX != curX {
                    editSegments[idx] = .image(
                        id: id,
                        assetId: aid,
                        alt: alt,
                        widthPercent: clamped,
                        wrapMode: curWrap,
                        wrapXPct: clampedX,
                        wrapYOffsetPt: curY
                    )
                    changed = true
                }
            }
        }
        if changed {
            markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
            scheduleAutoSave()
        }
    }

    private func moveImageSegment(segmentId: UUID, direction: Int, immediateSave: Bool = true) {
        guard let idx = editSegments.firstIndex(where: { $0.id == segmentId }),
              case .image = editSegments[idx] else {
            return
        }
        var didMove = false
        if direction < 0 && idx - 1 >= 0 {
            if case .text(let prevId, let prevText) = editSegments[idx - 1],
               let split = NoteCodec.splitLastNonEmptyParagraph(from: prevText) {
                let movedLine = split.extractedParagraph
                editSegments[idx - 1] = .text(id: prevId, content: split.remainingPreceding)
                if idx + 1 < editSegments.count, case .text(let nextId, let nextText) = editSegments[idx + 1] {
                    let cleanNext = String(nextText.drop(while: { $0 == "\n" }))
                    let joined = cleanNext.isEmpty ? movedLine : "\(movedLine)\n\(cleanNext)"
                    editSegments[idx + 1] = .text(id: nextId, content: joined)
                } else {
                    editSegments.insert(.text(id: UUID(), content: movedLine), at: idx + 1)
                }
                didMove = true
            } else if idx >= 2 {
                if case .text(_, let sepText) = editSegments[idx - 1], sepText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let imgItem = editSegments.remove(at: idx)
                    let sepItem = editSegments.remove(at: idx - 1)
                    let targetPos = max(0, idx - 2)
                    editSegments.insert(sepItem, at: targetPos)
                    editSegments.insert(imgItem, at: targetPos)
                } else {
                    let item = editSegments.remove(at: idx)
                    editSegments.insert(item, at: idx - 2)
                }
                didMove = true
            }
        } else if direction > 0 && idx + 1 < editSegments.count {
            if case .text(let nextId, let nextText) = editSegments[idx + 1],
               !nextText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let lines = nextText.components(separatedBy: "\n")
                if let firstIdx = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    let movedLine = lines[firstIdx]
                    var tailLines = Array(lines[(firstIdx + 1)...])
                    while let head = tailLines.first, head.trimmingCharacters(in: .whitespaces).isEmpty {
                        tailLines.removeFirst()
                    }
                    editSegments[idx + 1] = .text(id: nextId, content: tailLines.joined(separator: "\n"))
                    if idx - 1 >= 0, case .text(let prevId, let prevText) = editSegments[idx - 1] {
                        let cleanPrev = prevText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : prevText
                        let joined = cleanPrev.isEmpty ? movedLine : "\(cleanPrev)\n\(movedLine)"
                        editSegments[idx - 1] = .text(id: prevId, content: joined)
                    } else {
                        editSegments.insert(.text(id: UUID(), content: movedLine), at: idx)
                    }
                    didMove = true
                }
            } else if idx + 2 < editSegments.count {
                if case .text(_, let sepText) = editSegments[idx + 1], sepText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let sepItem = editSegments.remove(at: idx + 1)
                    let imgItem = editSegments.remove(at: idx)
                    let targetPos = min(editSegments.count, idx + 1)
                    editSegments.insert(imgItem, at: targetPos)
                    editSegments.insert(sepItem, at: targetPos)
                } else {
                    let item = editSegments.remove(at: idx)
                    editSegments.insert(item, at: min(editSegments.count, idx + 2))
                }
                didMove = true
            }
        }
        guard didMove else { return }
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        if immediateSave {
            isDirty = true
            flushSaveImmediately()
        } else {
            scheduleAutoSave()
        }
    }

    private func removeImageSegment(segmentId: UUID) {
        guard let idx = editSegments.firstIndex(where: { $0.id == segmentId }),
              case .image(_, let removedAssetId, _, _, _, _, _) = editSegments[idx] else {
            return
        }
        wrappedImageHeightById.removeValue(forKey: segmentId)
        livePinchPctBySegmentId.removeValue(forKey: segmentId)
        editSegments.remove(at: idx)
        if idx > 0 && idx < editSegments.count,
           case .text(let prevId, let prevStr) = editSegments[idx - 1],
           case .text(let removedTxtId, let nextStr) = editSegments[idx] {
            let merged: String
            if prevStr.isEmpty {
                merged = nextStr
            } else if nextStr.isEmpty {
                merged = prevStr
            } else {
                merged = "\(prevStr)\n\(nextStr)"
            }
            editSegments[idx - 1] = .text(id: prevId, content: merged)
            segmentTextHeightById.removeValue(forKey: removedTxtId)
            editSegments.remove(at: idx)
            focusedSegmentId = prevId
        }
        if !editSegments.contains(where: {
            if case .text = $0 { return true }
            return false
        }) {
            let fallbackId = UUID()
            editSegments.append(.text(id: fallbackId, content: ""))
            focusedSegmentId = fallbackId
        }
        let stillUsed = editSegments.contains {
            if case .image(_, let aid, _, _, _, _, _) = $0 {
                return aid.caseInsensitiveCompare(removedAssetId) == .orderedSame
            }
            return false
        }
        if !stillUsed {
            embeds.removeAll { $0.assetId.caseInsensitiveCompare(removedAssetId) == .orderedSame }
        }
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
        flushSaveImmediately()
    }

    private func insertVoiceClipInline(_ clip: VoiceClipData, autoStart: Bool) {
        if let idx = voiceClips.firstIndex(where: { $0.id == clip.id }) {
            voiceClips[idx] = clip
        } else {
            voiceClips.append(clip)
        }
        if autoStart {
            autoRecordVoiceId = clip.id
        }
        let targetIdx: Int? = {
            if let fid = focusedSegmentId,
               let exact = editSegments.firstIndex(where: { $0.id == fid }),
               case .text = editSegments[exact] {
                return exact
            }
            return editSegments.lastIndex(where: {
                if case .text = $0 { return true }
                return false
            })
        }()

        let afterId = UUID()
        if let idx = targetIdx, case .text(let segId, let rawText) = editSegments[idx] {
            let ns = rawText as NSString
            let clampedOffset = min(max(0, focusedCursorOffset), ns.length)
            var before = ns.substring(to: clampedOffset)
            if before.hasSuffix("\n") { before.removeLast() }
            var after = ns.substring(from: clampedOffset)
            if after.hasPrefix("\n") { after.removeFirst() }
            editSegments[idx] = .text(id: segId, content: before)
            editSegments.insert(.voice(id: UUID(), voiceId: clip.id), at: idx + 1)
            editSegments.insert(.text(id: afterId, content: after), at: idx + 2)
        } else {
            editSegments.append(.voice(id: UUID(), voiceId: clip.id))
            editSegments.append(.text(id: afterId, content: ""))
        }
        focusedSegmentId = afterId
        focusedCursorOffset = 0
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
        flushSaveImmediately()
    }

    private func removeVoiceSegment(segmentId: UUID) {
        guard let idx = editSegments.firstIndex(where: { $0.id == segmentId }),
              case .voice(_, let removedVoiceId) = editSegments[idx] else {
            return
        }
        editSegments.remove(at: idx)
        if idx > 0 && idx < editSegments.count,
           case .text(let prevId, let prevStr) = editSegments[idx - 1],
           case .text(_, let nextStr) = editSegments[idx] {
            let merged = prevStr.isEmpty ? nextStr : (nextStr.isEmpty ? prevStr : "\(prevStr)\n\(nextStr)")
            editSegments[idx - 1] = .text(id: prevId, content: merged)
            editSegments.remove(at: idx)
            focusedSegmentId = prevId
        }
        if !editSegments.contains(where: {
            if case .text = $0 { return true }
            return false
        }) {
            let fallbackId = UUID()
            editSegments.append(.text(id: fallbackId, content: ""))
            focusedSegmentId = fallbackId
        }
        let stillUsed = editSegments.contains {
            if case .voice(_, let vid) = $0 { return vid == removedVoiceId }
            return false
        }
        if !stillUsed {
            voiceClips.removeAll { $0.id == removedVoiceId }
        }
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
        flushSaveImmediately()
    }

    private func importInlineAudioFile(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let bytes = try? Data(contentsOf: url), !bytes.isEmpty else {
            viewModel.showToast("读取音频失败")
            return
        }
        guard bytes.count <= VoiceClient.maxAudioUploadBytes else {
            viewModel.showToast("音频过大")
            return
        }
        let ext = url.pathExtension.lowercased().isEmpty ? "m4a" : url.pathExtension.lowercased()
        let mime: String
        switch ext {
        case "mp3": mime = "audio/mpeg"
        case "wav": mime = "audio/wav"
        case "aac": mime = "audio/aac"
        case "ogg": mime = "audio/ogg"
        default: mime = "audio/mp4"
        }
        let durMs = probeAudioDurationMs(data: bytes, fileExtension: ext)
        guard let saved = try? viewModel.vault.saveAsset(rawBytes: bytes, mime: mime, transcodeIfNeeded: false) else {
            viewModel.showToast("导入音频失败")
            return
        }
        let clipId = "vc-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10))"
        let newClip = VoiceClipData(
            id: clipId,
            title: "语音片段",
            segments: [VoiceSegment(assetId: saved.assetId, mime: saved.mime, durationMs: durMs, createdAt: NoteCodec.utcNowIso())],
            durationMs: durMs
        )
        insertVoiceClipInline(newClip, autoStart: false)
    }

    private func insertDocAttachmentInline(_ doc: DocAttachmentData, openEditorNow: Bool) {
        if let idx = docAttachments.firstIndex(where: { $0.id == doc.id }) {
            docAttachments[idx] = doc
        } else {
            docAttachments.append(doc)
        }
        if openEditorNow {
            autoOpenDocId = doc.id
        }
        let targetIdx: Int? = {
            if let fid = focusedSegmentId,
               let exact = editSegments.firstIndex(where: { $0.id == fid }),
               case .text = editSegments[exact] {
                return exact
            }
            return editSegments.lastIndex(where: {
                if case .text = $0 { return true }
                return false
            })
        }()

        let afterId = UUID()
        if let idx = targetIdx, case .text(let segId, let rawText) = editSegments[idx] {
            let ns = rawText as NSString
            let clampedOffset = min(max(0, focusedCursorOffset), ns.length)
            var before = ns.substring(to: clampedOffset)
            if before.hasSuffix("\n") { before.removeLast() }
            var after = ns.substring(from: clampedOffset)
            if after.hasPrefix("\n") { after.removeFirst() }
            editSegments[idx] = .text(id: segId, content: before)
            editSegments.insert(.doc(id: UUID(), docId: doc.id), at: idx + 1)
            editSegments.insert(.text(id: afterId, content: after), at: idx + 2)
        } else {
            editSegments.append(.doc(id: UUID(), docId: doc.id))
            editSegments.append(.text(id: afterId, content: ""))
        }
        focusedSegmentId = afterId
        focusedCursorOffset = 0
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
        flushSaveImmediately()
    }

    private func removeDocSegment(segmentId: UUID) {
        guard let idx = editSegments.firstIndex(where: { $0.id == segmentId }),
              case .doc(_, let removedDocId) = editSegments[idx] else {
            return
        }
        editSegments.remove(at: idx)
        if idx > 0 && idx < editSegments.count,
           case .text(let prevId, let prevStr) = editSegments[idx - 1],
           case .text(_, let nextStr) = editSegments[idx] {
            let merged = prevStr.isEmpty ? nextStr : (nextStr.isEmpty ? prevStr : "\(prevStr)\n\(nextStr)")
            editSegments[idx - 1] = .text(id: prevId, content: merged)
            editSegments.remove(at: idx)
            focusedSegmentId = prevId
        }
        if !editSegments.contains(where: {
            if case .text = $0 { return true }
            return false
        }) {
            let fallbackId = UUID()
            editSegments.append(.text(id: fallbackId, content: ""))
            focusedSegmentId = fallbackId
        }
        let stillUsed = editSegments.contains {
            if case .doc(_, let did) = $0 { return did == removedDocId }
            return false
        }
        if !stillUsed {
            docAttachments.removeAll { $0.id == removedDocId }
        }
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
        flushSaveImmediately()
    }

    private func importInlineDocFile(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let bytes = try? Data(contentsOf: url), !bytes.isEmpty else {
            viewModel.showToast("读取文档失败")
            return
        }
        guard bytes.count <= OfficeCodec.maxOfficeRawBytes else {
            viewModel.showToast("文档体积超出上限")
            return
        }
        let rawName = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPdfHeader = bytes.starts(with: [0x25, 0x50, 0x44, 0x46, 0x2D])
        let (detectedMime, detectedExt) = OfficeCodec.normalizeMimeAndExt(
            fileName: rawName,
            mime: isPdfHeader ? "application/pdf" : ""
        )
        let normMime = isPdfHeader ? "application/pdf" : detectedMime
        let ext = isPdfHeader && detectedExt != ".pdf" ? ".pdf" : detectedExt
        let finalName: String = {
            if rawName.isEmpty {
                return "文档\(ext)"
            }
            if isPdfHeader && !rawName.lowercased().hasSuffix(".pdf") {
                return "\(rawName).pdf"
            }
            return rawName
        }()
        let docKind = isPdfHeader ? "pdf" : OfficeCodec.classifyDocKind(fileName: finalName, mime: normMime)
        let pdfMeta: (pageCount: Int, extractedText: String) = (docKind == "pdf")
            ? PdfAndImageExporter.inspectPdfMetadata(bytes)
            : (0, "")

        guard let saved = try? viewModel.vault.saveAsset(rawBytes: bytes, mime: normMime, transcodeIfNeeded: false) else {
            viewModel.showToast("保存文档失败")
            return
        }
        let docId = "doc-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10))"
        let newDoc = DocAttachmentData(
            id: docId,
            assetId: saved.assetId,
            fileName: finalName,
            mime: saved.mime,
            docKind: docKind,
            sizeBytes: Int64(bytes.count),
            updatedAt: NoteCodec.utcNowIso(),
            pageCount: pdfMeta.pageCount
        )
        insertDocAttachmentInline(newDoc, openEditorNow: false)

        if docKind == "pdf", !pdfMeta.extractedText.isEmpty {
            _ = try? viewModel.vault.indexPdfAttachment(
                noteId: currentNote.id,
                assetId: saved.assetId,
                pdfData: bytes
            )
            if let latest = try? viewModel.vault.getNote(noteId: currentNote.id) {
                currentNote.syncMeta = latest.syncMeta
            }
            viewModel.refreshNotes()
        }
        viewModel.showToast("已插入文档")
    }

    private func insertVideoAttachmentInline(_ vid: VideoAttachmentItem) {
        if let idx = videoAttachments.firstIndex(where: { $0.id == vid.id }) {
            videoAttachments[idx] = vid
        } else {
            videoAttachments.append(vid)
        }
        let targetIdx: Int? = {
            if let fid = focusedSegmentId,
               let exact = editSegments.firstIndex(where: { $0.id == fid }),
               case .text = editSegments[exact] {
                return exact
            }
            return editSegments.lastIndex(where: {
                if case .text = $0 { return true }
                return false
            })
        }()

        let afterId = UUID()
        if let idx = targetIdx, case .text(let segId, let rawText) = editSegments[idx] {
            let ns = rawText as NSString
            let clampedOffset = min(max(0, focusedCursorOffset), ns.length)
            var before = ns.substring(to: clampedOffset)
            if before.hasSuffix("\n") { before.removeLast() }
            var after = ns.substring(from: clampedOffset)
            if after.hasPrefix("\n") { after.removeFirst() }
            editSegments[idx] = .text(id: segId, content: before)
            editSegments.insert(.video(id: UUID(), videoId: vid.id), at: idx + 1)
            editSegments.insert(.text(id: afterId, content: after), at: idx + 2)
        } else {
            editSegments.append(.video(id: UUID(), videoId: vid.id))
            editSegments.append(.text(id: afterId, content: ""))
        }
        focusedSegmentId = afterId
        focusedCursorOffset = 0
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
        flushSaveImmediately()
    }

    private func removeVideoSegment(segmentId: UUID) {
        guard let idx = editSegments.firstIndex(where: { $0.id == segmentId }),
              case .video(_, let removedVideoId) = editSegments[idx] else {
            return
        }
        editSegments.remove(at: idx)
        if idx > 0 && idx < editSegments.count,
           case .text(let prevId, let prevStr) = editSegments[idx - 1],
           case .text(_, let nextStr) = editSegments[idx] {
            let merged = prevStr.isEmpty ? nextStr : (nextStr.isEmpty ? prevStr : "\(prevStr)\n\(nextStr)")
            editSegments[idx - 1] = .text(id: prevId, content: merged)
            editSegments.remove(at: idx)
            focusedSegmentId = prevId
        }
        if !editSegments.contains(where: {
            if case .text = $0 { return true }
            return false
        }) {
            let fallbackId = UUID()
            editSegments.append(.text(id: fallbackId, content: ""))
            focusedSegmentId = fallbackId
        }
        let stillUsed = editSegments.contains {
            if case .video(_, let vidId) = $0 { return vidId == removedVideoId }
            return false
        }
        if !stillUsed {
            videoAttachments.removeAll { $0.id == removedVideoId }
        }
        markdownBody = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(editSegments))
        isDirty = true
        flushSaveImmediately()
    }

    private func importInlineVideoFile(url: URL, deleteAfterImport: Bool) {
        Task { @MainActor in
            let accessed = !deleteAfterImport && url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
                if deleteAfterImport { try? FileManager.default.removeItem(at: url) }
            }
            guard let bytes = try? Data(contentsOf: url), !bytes.isEmpty else {
                viewModel.showToast("读取视频失败")
                return
            }
            guard bytes.count <= VideoAttachmentHelper.maxVideoBytes else {
                viewModel.showToast("视频体积过大")
                return
            }
            let (mime, _, fileName) = VideoAttachmentHelper.normalizeVideoMimeAndExt(url: url)
            let (posterJpeg, durationMs) = await VideoAttachmentHelper.extractPosterAndDuration(from: url)

            guard let savedVideo = try? viewModel.vault.saveAsset(rawBytes: bytes, mime: mime, transcodeIfNeeded: false) else {
                viewModel.showToast("保存视频失败")
                return
            }
            var posterAid = ""
            if let posterJpeg, !posterJpeg.isEmpty,
               let savedPoster = try? viewModel.vault.saveAsset(rawBytes: posterJpeg, mime: "image/jpeg", transcodeIfNeeded: false) {
                posterAid = savedPoster.assetId
            }

            let vidId = "vid-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10))"
            let newItem = VideoAttachmentItem(
                id: vidId,
                assetId: savedVideo.assetId,
                posterAssetId: posterAid,
                fileName: fileName,
                mime: savedVideo.mime,
                durationMs: durationMs,
                sizeBytes: Int64(bytes.count)
            )
            insertVideoAttachmentInline(newItem)
            viewModel.showToast("已插入视频")
        }
    }

    private func createBlankInlineDoc(kind: String) {
        guard let blank = try? OfficeCodec.createBlank(kind: kind),
              let saved = try? viewModel.vault.saveAsset(rawBytes: blank.data, mime: blank.mime, transcodeIfNeeded: false) else {
            viewModel.showToast("创建失败")
            return
        }
        let docId = "doc-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10))"
        let newDoc = DocAttachmentData(
            id: docId,
            assetId: saved.assetId,
            fileName: blank.fileName,
            mime: saved.mime,
            docKind: kind,
            sizeBytes: Int64(blank.data.count),
            updatedAt: NoteCodec.utcNowIso()
        )
        insertDocAttachmentInline(newDoc, openEditorNow: true)
    }

    private func insertImageData(_ rawData: Data, mime: String, toastOnSuccess: String? = nil) {
        guard UIImagePickerController.isSourceTypeAvailable(.photoLibrary) || !rawData.isEmpty else { return }
        do {
            let saved = try viewModel.vault.saveAsset(rawBytes: rawData, mime: mime, transcodeIfNeeded: true)
            let item = TextEmbedItem(assetId: saved.assetId, mime: saved.mime, name: "image")
            insertImageSegmentInline(item: item)
            if let toastOnSuccess, !toastOnSuccess.isEmpty {
                viewModel.showToast(toastOnSuccess)
            }

            let ocrCfg = viewModel.config.ocr
            if saved.mime.lowercased() != "image/gif" && ocrCfg.autoIndex {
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
        insertImageSegmentInline(item: item)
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
        let nextEmbeds = NoteCodec.extractTextEmbeds(content: updatedNote.content, markdown: resolvedMd)
        let nextVoice = parseTextVoiceClips(updatedNote.content)
        let nextDocs = parseTextDocAttachments(updatedNote.content)
        let nextVideos = parseTextVideoAttachments(updatedNote.content)
        let rebuiltSegs = Self.makeEditableSegments(
            markdown: resolvedMd,
            embeds: nextEmbeds,
            voiceClips: nextVoice,
            docAttachments: nextDocs,
            videoAttachments: nextVideos
        )
        let canonicalMd = NoteCodec.serializeBodyBlocks(Self.blocksFromSegments(rebuiltSegs))
        markdownBody = canonicalMd
        editSegments = rebuiltSegs
        currentNote = updatedNote
        embeds = nextEmbeds
        voiceClips = nextVoice
        docAttachments = nextDocs
        videoAttachments = nextVideos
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
        ocrBusyAssetIds = Set(resolvedAssetIds)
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
            ocrBusyAssetIds.removeAll()
            if res.ok && !clean.isEmpty {
                if shouldAutoPersistOcr {
                    saveOcrToIndex(text: clean, assetIds: resolvedAssetIds)
                    alreadyAutoIndexedDraftText = clean
                } else {
                    alreadyAutoIndexedDraftText = ""
                }
                activeDraftAssetIds = resolvedAssetIds
                let nextDraft = OcrDraftPayload(
                    assetIds: resolvedAssetIds,
                    initialFormat: "text",
                    initialText: clean,
                    perItemInitialTexts: [clean],
                    sources: [src],
                    allowRectify: true
                )
                if perspectiveCropReq == nil {
                    ocrDraft = nextDraft
                } else {
                    pendingDraftAfterCrop = nextDraft
                }
            } else {
                viewModel.showToast(res.error.isEmpty ? "未识别到文字" : res.error)
            }
        }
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
        guard !assetIds.isEmpty, !ocrBusy else { return }
        ocrBusyAssetIds = Set(assetIds)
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
            ocrBusyAssetIds.removeAll()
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

    private func runTableOcr(assetIds: [String]) {
        guard !assetIds.isEmpty, !ocrBusy else { return }
        ocrBusyAssetIds = Set(assetIds)
        ocrBusy = true
        let vault = viewModel.vault
        Task {
            var sources: [OcrSourceItem] = []
            for aid in assetIds {
                guard let (bytes, mime) = try? vault.getAssetBytes(assetId: aid),
                      bytes.count <= 15 * 1024 * 1024 else { continue }
                let isLong = (mime.lowercased() != "application/pdf") && OcrClient.isLongScreenshot(bytes)
                sources.append(OcrSourceItem(data: bytes, mime: mime, isLongScreenshot: isLong))
            }
            let outcome = await OcrLayoutStudioHelper.recognizeTablesAndFormulas(sources: sources)
            await MainActor.run {
                ocrBusy = false
                ocrBusyAssetIds.removeAll()
                if outcome.ok && !outcome.markdown.isEmpty {
                    activeDraftAssetIds = assetIds
                    alreadyAutoIndexedDraftText = ""
                    ocrDraft = OcrDraftPayload(
                        assetIds: assetIds,
                        initialFormat: "markdown",
                        initialText: outcome.markdown,
                        perItemInitialTexts: sources.count == 1 ? [outcome.markdown] : [],
                        sources: sources,
                        allowRectify: assetIds.count == 1
                    )
                } else {
                    viewModel.showToast(outcome.error.isEmpty ? "未识别到表格或文字" : outcome.error)
                }
            }
        }
    }

    private func handleImportedOcrFile(url: URL) {
        let ocrCfg = viewModel.config.ocr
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
        let nextMd = lines.joined(separator: "\n")
        markdownBody = nextMd
        editSegments = Self.makeEditableSegments(
            markdown: nextMd,
            embeds: embeds,
            voiceClips: voiceClips,
            docAttachments: docAttachments
        )
        isDirty = true
        flushSaveImmediately()
    }
}

private struct IdentifiableAsset: Identifiable {
    let id: String
}

