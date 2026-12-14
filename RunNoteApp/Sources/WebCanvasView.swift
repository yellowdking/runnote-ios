import Foundation
import RunNoteCore
import SwiftUI
import UIKit
import WebKit

// MARK: - Single-Origin Custom Scheme Handler (`runnote-app://local/...`)

public final class RunNoteURLSchemeHandler: NSObject, WKURLSchemeHandler {
    private let vault: VaultManager
    private let lock = NSLock()
    private var stoppedTasks = Set<ObjectIdentifier>()

    public init(vault: VaultManager) {
        self.vault = vault
        super.init()
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let taskId = ObjectIdentifier(urlSchemeTask)
        guard let url = urlSchemeTask.request.url else {
            failIfActive(urlSchemeTask, id: taskId, code: 400)
            return
        }

        let rawPath = url.path
        if rawPath.hasPrefix("/assets/") {
            let assetId = String(rawPath.dropFirst("/assets/".count)).removingPercentEncoding ?? ""
            do {
                let (data, mime) = try vault.getAssetBytes(assetId: assetId)
                respondIfActive(urlSchemeTask, id: taskId, url: url, data: data, mime: mime)
            } catch {
                failIfActive(urlSchemeTask, id: taskId, code: 404)
            }
            return
        }

        guard let baseDir = Bundle.main.resourceURL?.appendingPathComponent("WebCanvas", isDirectory: true) else {
            failIfActive(urlSchemeTask, id: taskId, code: 500)
            return
        }

        let relPath = (rawPath.isEmpty || rawPath == "/")
            ? "canvas-host.html"
            : String(rawPath.drop(while: { $0 == "/" }))
        let targetURL = baseDir.appendingPathComponent(relPath).standardizedFileURL
        let basePath = baseDir.standardizedFileURL.path
        let basePrefix = basePath.hasSuffix("/") ? basePath : (basePath + "/")

        guard (targetURL.path == basePath || targetURL.path.hasPrefix(basePrefix)),
              let data = try? Data(contentsOf: targetURL) else {
            failIfActive(urlSchemeTask, id: taskId, code: 404)
            return
        }

        let mime = Self.mimeType(forExtension: targetURL.pathExtension)
        respondIfActive(urlSchemeTask, id: taskId, url: url, data: data, mime: mime)
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let taskId = ObjectIdentifier(urlSchemeTask)
        lock.lock()
        stoppedTasks.insert(taskId)
        lock.unlock()
    }

    private func isStopped(_ id: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stoppedTasks.contains(id)
    }

    private func clearStopped(_ id: ObjectIdentifier) {
        lock.lock()
        stoppedTasks.remove(id)
        lock.unlock()
    }

    private func respondIfActive(_ task: WKURLSchemeTask, id: ObjectIdentifier, url: URL, data: Data, mime: String) {
        guard !isStopped(id) else {
            clearStopped(id)
            return
        }
        let headers: [String: String] = [
            "Content-Type": mime,
            "Content-Length": "\(data.count)",
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-store",
        ]
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        } else {
            task.didFailWithError(URLError(.cannotParseResponse))
        }
        clearStopped(id)
    }

    private func failIfActive(_ task: WKURLSchemeTask, id: ObjectIdentifier, code: Int) {
        guard !isStopped(id) else {
            clearStopped(id)
            return
        }
        if let url = task.request.url,
           let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Access-Control-Allow-Origin": "*"]) {
            task.didReceive(resp)
            task.didFinish()
        } else {
            task.didFailWithError(URLError(.fileDoesNotExist))
        }
        clearStopped(id)
    }

    private static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        default: return "application/octet-stream"
        }
    }
}

// MARK: - Weak Script Message Proxy (Prevents WKUserContentController Retain Cycle)

private final class WeakScriptReplyProxy: NSObject, WKScriptMessageHandlerWithReply {
    weak var target: WKScriptMessageHandlerWithReply?

    init(target: WKScriptMessageHandlerWithReply) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let target else {
            replyHandler(["ok": false], nil)
            return
        }
        target.userContentController(userContentController, didReceive: message, replyHandler: replyHandler)
    }
}

// MARK: - WebCanvas Bridge Controller

@MainActor
public final class WebCanvasBridgeController: NSObject, ObservableObject, WKScriptMessageHandlerWithReply, UIScrollViewDelegate {
    @Published public var saveStatus: String = "已保存"
    @Published public var currentNote: Note
    public let readOnly: Bool
    public var titleDraft: String
    public var titleDirty: Bool = false
    public var isDeleted: Bool = false
    public let flushToken = UUID()

    public weak var webView: WKWebView?
    public weak var viewModel: AppViewModel?
    private var currentTheme: String = "light"
    private var bridgeReady: Bool = false
    private var kbHideObserver: NSObjectProtocol?
    public private(set) var isSelfSaving: Bool = false
    public private(set) var lastSelfSavedContentHash: String = ""

    public func isSelfOriginatedNoteUpdate(_ nextNote: Note) -> Bool {
        if isSelfSaving { return true }
        if !lastSelfSavedContentHash.isEmpty {
            return NoteCodec.computeNoteContentHash(nextNote) == lastSelfSavedContentHash
        }
        return false
    }

    public init(note: Note, readOnly: Bool = false) {
        self.currentNote = note
        self.readOnly = readOnly
        self.titleDraft = note.title
        super.init()
        kbHideObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.webView?.scrollView.contentOffset = .zero
            }
        }
    }

    deinit {
        if let obs = kbHideObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // Lock UIScrollView contentOffset to zero even when <input>/<textarea> focuses
    nonisolated public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        MainActor.assumeIsolated {
            if scrollView.contentOffset != .zero {
                scrollView.contentOffset = .zero
            }
        }
    }

    nonisolated public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        nil
    }

    public func updateTheme(_ theme: String) {
        let next = theme == "dark" ? "dark" : "light"
        guard next != currentTheme else { return }
        currentTheme = next
        guard bridgeReady else { return }
        webView?.evaluateJavaScript("window.__runnoteSetTheme && window.__runnoteSetTheme('\(next)')", completionHandler: nil)
    }

    public func mountNoteIfReady() {
        guard bridgeReady, let webView else { return }
        guard let encoded = try? JSONEncoder().encode(currentNote),
              let jsonStr = String(data: encoded, encoding: .utf8) else {
            return
        }
        let safeTheme = currentTheme == "dark" ? "dark" : "light"
        let optsJson = readOnly ? "{ readOnly: true }" : "{ readOnly: false }"
        webView.evaluateJavaScript("window.__runnoteMountNote(\(jsonStr), '\(safeTheme)', \(optsJson))", completionHandler: nil)
    }

    public func fitView() {
        webView?.evaluateJavaScript("window.__runnoteFitView && window.__runnoteFitView()", completionHandler: nil)
    }

    public func undo() {
        guard !readOnly else { return }
        webView?.evaluateJavaScript("window.__runnoteUndo && window.__runnoteUndo()", completionHandler: nil)
    }

    public func redo() {
        guard !readOnly else { return }
        webView?.evaluateJavaScript("window.__runnoteRedo && window.__runnoteRedo()", completionHandler: nil)
    }

    public func exportCanvas(format: String) {
        let safeFmt = format.replacingOccurrences(of: "'", with: "")
        webView?.evaluateJavaScript("window.__runnoteExport && window.__runnoteExport('\(safeFmt)')", completionHandler: nil)
    }

    public func captureCanvasPngData() async -> Data? {
        guard bridgeReady, let webView else { return nil }
        guard let payload = try? await webView.callAsyncJavaScript(
            "return await (window.__runnoteCapturePng ? window.__runnoteCapturePng() : null);",
            arguments: [:],
            in: nil,
            in: .page
        ) as? String,
              let comma = payload.firstIndex(of: ","),
              let pngData = Data(base64Encoded: String(payload[payload.index(after: comma)...])) else {
            return nil
        }
        return pngData
    }

    @discardableResult
    public func createTextNoteFromOcr(title: String, text: String) async -> String? {
        guard let vm = viewModel else { return nil }
        await flushNow()
        let content: [String: JSONValue] = [
            "markdown": .string(text),
            "html": .string(NoteCodec.markdownToHtml(text)),
            "embeds": .array([]),
        ]
        if let created = try? vm.vault.createNote(
            type: "text",
            title: title,
            notebookId: currentNote.notebookId,
            content: content
        ) {
            vm.refreshNotes()
            vm.activeNote = created
            vm.selectedNoteId = created.id
            vm.showToast("已新建图文")
            return created.id
        }
        return nil
    }

    public func saveMetadataUpdate(_ updated: Note) {
        var toSave = updated
        if titleDirty && titleDraft != toSave.title {
            toSave.title = titleDraft
            titleDirty = false
        }
        currentNote = toSave
        guard !readOnly, !isDeleted, let vm = viewModel, vm.vaultStatus.unlocked else { return }
        isSelfSaving = true
        lastSelfSavedContentHash = NoteCodec.computeNoteContentHash(toSave)
        defer { isSelfSaving = false }
        if vm.saveNote(toSave, skipAutoHistory: true) != nil {
            if let latest = try? vm.vault.getNote(noteId: toSave.id) {
                currentNote = latest
                lastSelfSavedContentHash = NoteCodec.computeNoteContentHash(latest)
            }
            saveStatus = "已保存"
        }
    }

    public func flushNow() async {
        guard !readOnly, !isDeleted, let vm = viewModel, vm.vaultStatus.unlocked else { return }
        var noteToSave = currentNote
        var shouldSave = false

        if titleDirty && titleDraft != noteToSave.title {
            noteToSave.title = titleDraft
            titleDirty = false
            shouldSave = true
        }

        if bridgeReady, let webView {
            if let raw = try? await webView.callAsyncJavaScript(
                "return await (window.__runnoteFlushNow ? window.__runnoteFlushNow() : null);",
                arguments: [:],
                in: nil,
                in: .page
            ) as? String,
               let parsed = try? JSONValue.parseJSONString(raw),
               let contentObj = parsed["content"]?.objectValue {
                let mergedContent = NoteLinkGraphEngine.mergePreservingNodeLinks(
                    existingContent: noteToSave.content,
                    incomingCanvasContent: contentObj,
                    noteType: noteToSave.type
                )
                if mergedContent != noteToSave.content {
                    noteToSave.content = mergedContent
                    shouldSave = true
                }
            }
        }

        guard !isDeleted, vm.vaultStatus.unlocked else { return }

        if shouldSave {
            isSelfSaving = true
            lastSelfSavedContentHash = NoteCodec.computeNoteContentHash(noteToSave)
            defer { isSelfSaving = false }
            currentNote = noteToSave
            if vm.saveNote(noteToSave) != nil {
                if let latest = try? vm.vault.getNote(noteId: noteToSave.id) {
                    currentNote = latest
                    lastSelfSavedContentHash = NoteCodec.computeNoteContentHash(latest)
                }
                saveStatus = "已保存"
            }
        }
    }

    // MARK: - WKScriptMessageHandlerWithReply

    nonisolated public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        Task { @MainActor in
            let response = await self.handleBridgeMessage(message.body)
            replyHandler(response, nil)
        }
    }

    private func handleBridgeMessage(_ body: Any) async -> [String: Any] {
        guard let dict = body as? [String: Any],
              let action = dict["action"] as? String else {
            return ["ok": false, "error": "无效请求"]
        }

        switch action {
        case "bridgeReady":
            bridgeReady = true
            currentTheme = "light"
            mountNoteIfReady()
            return ["ok": true]

        case "onChange":
            guard !readOnly,
                  !isDeleted,
                  let vm = viewModel,
                  vm.vaultStatus.unlocked,
                  let contentAny = dict["content"],
                  let contentVal = try? JSONValue.fromFoundationObject(contentAny),
                  let contentObj = contentVal.objectValue else {
                return ["ok": false]
            }
            vm.recordUserActivity()
            currentNote.title = titleDraft
            currentNote.content = NoteLinkGraphEngine.mergePreservingNodeLinks(
                existingContent: currentNote.content,
                incomingCanvasContent: contentObj,
                noteType: currentNote.type
            )
            titleDirty = false
            isSelfSaving = true
            lastSelfSavedContentHash = NoteCodec.computeNoteContentHash(currentNote)
            defer { isSelfSaving = false }
            if vm.saveNote(currentNote) != nil {
                if let latest = try? vm.vault.getNote(noteId: currentNote.id) {
                    currentNote = latest
                    lastSelfSavedContentHash = NoteCodec.computeNoteContentHash(latest)
                }
                saveStatus = "已保存"
            }
            return ["ok": true]

        case "onNotify":
            if let msg = dict["message"] as? String {
                viewModel?.showToast(msg)
            }
            return ["ok": true]

        case "copyText":
            if let txt = dict["text"] as? String {
                UIPasteboard.general.string = txt
                viewModel?.showToast("已复制")
            }
            return ["ok": true]

        case "saveAsset":
            guard !readOnly,
                  let vm = viewModel,
                  let dataUrl = dict["dataUrl"] as? String else {
                return ["ok": false, "error": "无效资源"]
            }
            let mime = (dict["mime"] as? String) ?? "image/png"
            do {
                let saved = try vm.vault.saveAssetDataURL(dataUrl, defaultMime: mime)
                return ["ok": true, "assetId": saved.assetId, "mime": saved.mime]
            } catch {
                return ["ok": false, "error": "保存图片失败"]
            }

        case "ocrDataUrl":
            guard !readOnly,
                  let vm = viewModel,
                  let dataUrl = dict["dataUrl"] as? String else {
                return ["ok": false, "error": "无效图片"]
            }
            guard let commaIdx = dataUrl.firstIndex(of: ","),
                  let imgData = Data(base64Encoded: String(dataUrl[dataUrl.index(after: commaIdx)...])) else {
                return ["ok": false, "error": "图片解码失败"]
            }
            if imgData.count > 15 * 1024 * 1024 {
                return ["ok": false, "error": "文件体积过大", "code": "PAYLOAD_TOO_LARGE"]
            }
            let rawFmt = ((dict["format"] as? String) ?? (dict["fmt"] as? String) ?? "text")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let effFmt: String
            if (rawFmt == "markdown" || rawFmt == "md") && !OcrClient.isLongScreenshot(imgData) {
                effFmt = "markdown"
            } else {
                effFmt = "text"
            }
            let res = await OcrClient.recognize(
                imageBytes: imgData,
                mime: "image/png",
                config: vm.config.ocr,
                format: effFmt
            )
            if res.ok {
                let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let updateIdx = (dict["updateIndex"] as? Bool) ?? true
                if updateIdx && !clean.isEmpty {
                    _ = try? vm.vault.updateNoteOcrText(noteId: currentNote.id, ocrText: clean, append: true)
                }
                return ["ok": true, "text": clean]
            } else {
                return ["ok": false, "error": res.error.isEmpty ? "识别失败" : res.error]
            }

        case "createTextFromOcr":
            guard !readOnly else { return ["ok": false] }
            let newTitle = (dict["title"] as? String) ?? "识字笔记"
            let rawText = (dict["text"] as? String) ?? ""
            if let noteId = await createTextNoteFromOcr(title: newTitle, text: rawText) {
                return ["ok": true, "noteId": noteId]
            }
            return ["ok": false, "error": "创建失败"]

        case "scanLanTopology":
            guard !readOnly else { return ["ok": false] }
            let rawCidr = (dict["cidr"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let manual = (rawCidr?.isEmpty == false) ? rawCidr : nil
            let outcome = await LanScanner.scanSubnet(manualCidr: manual)
            let topoObj = JSONValue.object(outcome.topologyContent).toFoundationObject()
            return [
                "ok": outcome.ok,
                "topology": topoObj,
                "deviceCount": outcome.devices.count,
                "cidr": outcome.subnet?.cidr ?? "",
                "warning": outcome.warning,
                "error": outcome.error,
            ]

        case "shareExport":
            guard let vm = viewModel,
                  let fmt = dict["format"] as? String,
                  let payload = dict["data"] as? String else {
                return ["ok": false]
            }
            presentExportShare(format: fmt, dataString: payload, viewModel: vm)
            return ["ok": true]

        default:
            return ["ok": false, "error": "不支持的操作"]
        }
    }

    private func presentExportShare(format: String, dataString: String, viewModel: AppViewModel) {
        let prefix = AppViewModel.sanitizeExportFilename(currentNote.title, fallback: "润记图示")
        AppViewModel.cleanupTemporaryExports()
        let tmpDir = AppViewModel.exportsTempDir
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        if format == "png" {
            guard let comma = dataString.firstIndex(of: ","),
                  let pngData = Data(base64Encoded: String(dataString[dataString.index(after: comma)...])) else {
                viewModel.showToast("导出失败")
                return
            }
            let url = tmpDir.appendingPathComponent("\(prefix).png")
            try? pngData.write(to: url, options: .atomic)
            viewModel.shareSheetPayload = ActivityShareItem(items: [url])
        } else if format == "svg" {
            let url = tmpDir.appendingPathComponent("\(prefix).svg")
            try? dataString.data(using: .utf8)?.write(to: url, options: .atomic)
            viewModel.shareSheetPayload = ActivityShareItem(items: [url])
        } else if format == "md" {
            let url = tmpDir.appendingPathComponent("\(prefix).md")
            try? dataString.data(using: .utf8)?.write(to: url, options: .atomic)
            viewModel.shareSheetPayload = ActivityShareItem(items: [url])
        }
    }
}

// MARK: - UIViewRepresentable WKWebView Stage

public struct WebCanvasView: UIViewRepresentable {
    @ObservedObject public var controller: WebCanvasBridgeController
    public let vault: VaultManager
    public let theme: String

    public init(controller: WebCanvasBridgeController, vault: VaultManager, theme: String) {
        self.controller = controller
        self.vault = vault
        self.theme = theme
    }

    public func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let schemeHandler = RunNoteURLSchemeHandler(vault: vault)
        config.setURLSchemeHandler(schemeHandler, forURLScheme: "runnote-app")
        config.userContentController.addScriptMessageHandler(
            WeakScriptReplyProxy(target: controller),
            contentWorld: .page,
            name: "runnoteBridge"
        )
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false

        // Hard-lock UIScrollView so soft keyboard never displaces the canvas viewport
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.bouncesZoom = false
        webView.scrollView.minimumZoomScale = 1.0
        webView.scrollView.maximumZoomScale = 1.0
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.delegate = controller

        controller.webView = webView
        if let hostURL = URL(string: "runnote-app://local/canvas-host.html") {
            webView.load(URLRequest(url: hostURL))
        }
        return webView
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {
        controller.updateTheme(theme)
    }

    public static func dismantleUIView(_ uiView: WKWebView, coordinator: ()) {
        uiView.stopLoading()
        uiView.scrollView.delegate = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "runnoteBridge", contentWorld: .page)
    }
}

// MARK: - Full Canvas Editor Screen (Sketch / MindMap / Topology)

public struct WebCanvasEditorScreen: View {
    public let showBackButton: Bool
    public let onToggleSidebar: (() -> Void)?
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @StateObject private var controller: WebCanvasBridgeController
    @State private var title: String
    @State private var showMetaSheet: Bool = false
    @State private var showNodeMountSheet: Bool = false
    @State private var showPresenter: Bool = false
    @State private var backlinks: [NoteRelationItem] = []
    @State private var canvasOcrBusy: Bool = false
    @State private var canvasOcrDraft: OcrDraftPayload?
    @State private var sketchUndoSnapshot: [String: JSONValue]?
    @State private var sketchBeautifyBusy: Bool = false
    @State private var titleDebounceTask: Task<Void, Never>?

    public init(note: Note, showBackButton: Bool = true, onToggleSidebar: (() -> Void)? = nil) {
        self.showBackButton = showBackButton
        self.onToggleSidebar = onToggleSidebar
        self._controller = StateObject(wrappedValue: WebCanvasBridgeController(note: note))
        self._title = State(initialValue: note.title)
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider().overlay(palette.borderSubtle)

            WebCanvasView(
                controller: controller,
                vault: viewModel.vault,
                theme: "light"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.bgSurface)
            .overlay(alignment: .topTrailing) {
                if controller.currentNote.type == "sketch" && !controller.readOnly {
                    sketchSmartFloatingPills
                        .padding(.top, 10)
                        .padding(.trailing, 12)
                }
            }

            BacklinksFooterBar(backlinks: backlinks) { targetNoteId in
                Task {
                    await controller.flushNow()
                    await viewModel.openNote(id: targetNoteId)
                }
            }
        }
        .background(palette.bgApp)
        .background(InteractivePopDisabler())
        .navigationBarHidden(true)
        .onAppear {
            controller.viewModel = viewModel
            viewModel.registerEditorFlushHandler(token: controller.flushToken) { [weak controller] in
                await controller?.flushNow()
            }
            refreshBacklinks()
        }
        .onDisappear {
            titleDebounceTask?.cancel()
            titleDebounceTask = nil
            viewModel.unregisterEditorFlushHandler(token: controller.flushToken)
            let ctrl = controller
            if !ctrl.isDeleted {
                Task { @MainActor in
                    await ctrl.flushNow()
                }
            }
        }
        .onChange(of: viewModel.activeNote) { nextNote in
            guard let nextNote, nextNote.id == controller.currentNote.id else { return }
            let isSelfOriginated = controller.isSelfOriginatedNoteUpdate(nextNote)
            let curCanvasOnly = NoteLinkGraphEngine.strippingNodeLinks(controller.currentNote.content)
            let nextCanvasOnly = NoteLinkGraphEngine.strippingNodeLinks(nextNote.content)
            // Only remount WebCanvas on external updates (e.g. HistorySheet restore or remote sync pull)
            if !isSelfOriginated && nextCanvasOnly != curCanvasOnly {
                controller.currentNote = nextNote
                title = nextNote.title
                controller.titleDraft = nextNote.title
                controller.titleDirty = false
                controller.mountNoteIfReady()
            } else {
                // Sync in-place metadata & nodeLinks without remounting WKWebView
                controller.currentNote.pinned = nextNote.pinned
                controller.currentNote.favorite = nextNote.favorite
                controller.currentNote.notebookId = nextNote.notebookId
                controller.currentNote.tags = nextNote.tags
                controller.currentNote.trashed = nextNote.trashed
                controller.currentNote.trashedAt = nextNote.trashedAt
                controller.currentNote.syncMeta = nextNote.syncMeta
                controller.currentNote.noteLock = nextNote.noteLock
                controller.currentNote.content = nextNote.content
                if !controller.titleDirty && title != nextNote.title {
                    title = nextNote.title
                    controller.titleDraft = nextNote.title
                }
            }
            refreshBacklinks()
        }
        .onChange(of: viewModel.notes) { _ in
            refreshBacklinks()
        }
        .sheet(isPresented: $showNodeMountSheet) {
            DiagramNodeMountSheet(
                diagramNote: $controller.currentNote,
                vault: viewModel.vault,
                onDiagramUpdated: { updated in
                    controller.currentNote = updated
                    if viewModel.activeNote?.id == updated.id {
                        viewModel.activeNote = updated
                    }
                    viewModel.refreshNotes()
                    viewModel.autoPushNoteIfConfigured(noteId: updated.id)
                    refreshBacklinks()
                },
                onJumpToNote: { targetId in
                    Task {
                        await controller.flushNow()
                        await viewModel.openNote(id: targetId)
                    }
                }
            )
            .environment(\.runPalette, palette)
        }
        .sheet(isPresented: $showMetaSheet) {
            EditorMetaSheetView(
                note: $controller.currentNote,
                notebooks: viewModel.config.notebooks
            ) { updated in
                controller.saveMetadataUpdate(updated)
            }
            .environmentObject(viewModel)
            .environment(\.runPalette, palette)
        }
        .sheet(item: $canvasOcrDraft) { draft in
            OcrResultEditorSheet(
                draft: draft,
                ocrConfig: viewModel.config.ocr,
                voiceConfig: viewModel.config.voice,
                primaryActionTitle: "新建图文",
                onCopy: { txt in
                    UIPasteboard.general.string = txt
                    viewModel.showToast("已复制")
                },
                onIndexOnly: { txt in
                    let clean = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        _ = try? viewModel.vault.updateNoteOcrText(noteId: controller.currentNote.id, ocrText: clean, append: true)
                    }
                    viewModel.showToast("已存入检索索引")
                },
                onPrimaryAction: { txt in
                    let clean = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    _ = try? viewModel.vault.updateNoteOcrText(noteId: controller.currentNote.id, ocrText: clean, append: true)
                    let baseTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "手写" : title
                    Task {
                        _ = await controller.createTextNoteFromOcr(title: "\(baseTitle) · 识字", text: clean)
                    }
                }
            )
            .environment(\.runPalette, palette)
        }
        .fullScreenCover(isPresented: $showPresenter) {
            NotePresenterSheet(note: controller.currentNote)
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
        }
    }

    private var topHeaderBar: some View {
        HStack(spacing: 8) {
            if showBackButton {
                Button {
                    titleDebounceTask?.cancel()
                    titleDebounceTask = nil
                    Task {
                        await controller.flushNow()
                        await viewModel.closeActiveNote()
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .frame(width: 32, height: 32)
                }
            } else if let onToggleSidebar {
                Button(action: onToggleSidebar) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(width: 32, height: 32)
                }
            }

            NoteTypeBadgeView(type: controller.currentNote.type)

            TextField("无标题", text: $title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .textFieldStyle(.plain)
                .lineLimit(1)
                .onChange(of: title) { next in
                    controller.titleDraft = next
                    controller.titleDirty = true
                    controller.saveStatus = "未保存"
                    titleDebounceTask?.cancel()
                    titleDebounceTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        guard !Task.isCancelled else { return }
                        await controller.flushNow()
                    }
                }

            Spacer(minLength: 4)

            if controller.currentNote.type == "topology" || controller.currentNote.type == "mindmap" {
                Button {
                    Task {
                        await controller.flushNow()
                        showNodeMountSheet = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "link.badge.plus")
                            .font(.system(size: 12, weight: .semibold))
                        Text("挂载笔记")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(palette.accentSoft, in: Capsule())
                    .fixedSize()
                }
                .buttonStyle(.plain)
            }

            if controller.currentNote.type == "sketch" {
                Button {
                    runCanvasOcr()
                } label: {
                    if canvasOcrBusy {
                        ProgressView()
                            .scaleEffect(0.75)
                            .frame(width: 28, height: 28)
                    } else {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.accent)
                            .frame(width: 28, height: 28)
                    }
                }
                .disabled(canvasOcrBusy)
            }

            Button {
                controller.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 28, height: 28)
            }

            Button {
                controller.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 28, height: 28)
            }

            if horizontalSizeClass == .regular || controller.currentNote.type == "sketch" {
                Button {
                    Task {
                        await controller.flushNow()
                        showPresenter = true
                    }
                } label: {
                    Image(systemName: "play.rectangle")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textPrimary)
                        .frame(width: 28, height: 28)
                }
            }

            Button {
                Task {
                    await controller.flushNow()
                    await viewModel.openNoteLockSetup(forNoteId: controller.currentNote.id)
                }
            } label: {
                let lockedConfigured = controller.currentNote.noteLock?.enabled == true
                Image(systemName: lockedConfigured ? "lock.open" : "lock")
                    .font(.system(size: 14))
                    .foregroundStyle(lockedConfigured ? palette.accent : palette.textSecondary)
                    .frame(width: 28, height: 28)
            }
            .accessibilityLabel(controller.currentNote.noteLock?.enabled == true ? "已加锁" : "加锁")

            Button {
                Task {
                    await controller.flushNow()
                    if let summary = viewModel.saveNote(controller.currentNote, skipAutoHistory: true) {
                        await viewModel.openSyncSheet(forNote: summary)
                    }
                }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 30, height: 30)
            }

            Menu {
                if controller.currentNote.type == "topology" || controller.currentNote.type == "mindmap" {
                    Button {
                        Task {
                            await controller.flushNow()
                            showNodeMountSheet = true
                        }
                    } label: {
                        Label("挂载笔记", systemImage: "link.badge.plus")
                    }
                }

                Button {
                    Task {
                        await controller.flushNow()
                        showPresenter = true
                    }
                } label: {
                    Label("演示模式", systemImage: "play.rectangle")
                }

                Button {
                    runCanvasOcr()
                } label: {
                    Label("识图", systemImage: "text.viewfinder")
                }
                .disabled(canvasOcrBusy)

                Button {
                    var updated = controller.currentNote
                    updated.pinned.toggle()
                    controller.saveMetadataUpdate(updated)
                } label: {
                    Label(controller.currentNote.pinned ? "取消置顶" : "置顶", systemImage: "pin")
                }

                Button {
                    var updated = controller.currentNote
                    updated.favorite.toggle()
                    controller.saveMetadataUpdate(updated)
                } label: {
                    Label(controller.currentNote.favorite ? "取消星标" : "加星标", systemImage: "star")
                }

                if controller.currentNote.noteLock?.enabled == true {
                    Button {
                        Task {
                            await controller.flushNow()
                            await viewModel.relockNoteNow(noteId: controller.currentNote.id)
                        }
                    } label: {
                        Label("立即锁定", systemImage: "lock.fill")
                    }
                    Button {
                        Task {
                            await controller.flushNow()
                            await viewModel.openNoteLockSetup(forNoteId: controller.currentNote.id)
                        }
                    } label: {
                        Label("修改口令", systemImage: "lock")
                    }
                } else {
                    Button {
                        Task {
                            await controller.flushNow()
                            await viewModel.openNoteLockSetup(forNoteId: controller.currentNote.id)
                        }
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
                    Task {
                        await controller.flushNow()
                        await viewModel.openHistorySheet(forNoteId: controller.currentNote.id)
                    }
                } label: {
                    Label("历史版本", systemImage: "clock.arrow.circlepath")
                }

                Divider()

                Button {
                    Task {
                        await controller.flushNow()
                        await viewModel.presentPdfShare(for: controller.currentNote)
                    }
                } label: {
                    Label("导出 PDF", systemImage: "doc.richtext")
                }

                Button {
                    Task {
                        await controller.flushNow()
                        await viewModel.presentLongImageShare(for: controller.currentNote)
                    }
                } label: {
                    Label("导出长图", systemImage: "photo.on.rectangle")
                }

                Button {
                    controller.exportCanvas(format: "png")
                } label: {
                    Label("导出 PNG 图片", systemImage: "photo")
                }

                Button {
                    controller.exportCanvas(format: "svg")
                } label: {
                    Label("导出 SVG 矢量图", systemImage: "square.on.circle")
                }

                if controller.currentNote.type != "sketch" {
                    Button {
                        controller.exportCanvas(format: "md")
                    } label: {
                        Label("导出 Markdown", systemImage: "doc.plaintext")
                    }
                }

                Divider()

                if controller.currentNote.trashed {
                    Button {
                        _ = try? viewModel.vault.restoreNote(noteId: controller.currentNote.id)
                        controller.currentNote.trashed = false
                        viewModel.refreshNotes()
                        viewModel.showToast("已恢复笔记")
                    } label: {
                        Label("恢复笔记", systemImage: "arrow.uturn.backward")
                    }
                } else {
                    Button(role: .destructive) {
                        titleDebounceTask?.cancel()
                        titleDebounceTask = nil
                        controller.isDeleted = true
                        controller.titleDirty = false
                        viewModel.clearEditorFlushHandler()
                        try? viewModel.vault.deleteNote(noteId: controller.currentNote.id, permanent: false)
                        Task { await viewModel.closeActiveNote() }
                    } label: {
                        Label("移入废纸篓", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17))
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 32, height: 32)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.bgApp)
    }

    @ViewBuilder
    private var sketchSmartFloatingPills: some View {
        HStack(spacing: 6) {
            if sketchUndoSnapshot != nil {
                Button {
                    undoSketchBeautify()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(palette.bgInset, in: Circle())
                }
                .buttonStyle(.plain)
            }

            Button {
                runSketchBeautify()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.on.circle")
                        .font(.system(size: 12, weight: .semibold))
                    Text("图形规整")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(sketchBeautifyBusy)

            Button {
                runSketchHandwritingOcr()
            } label: {
                HStack(spacing: 4) {
                    if canvasOcrBusy {
                        ProgressView()
                            .scaleEffect(0.7)
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "character.textbox")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text("手写转文字")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.bgInset, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(canvasOcrBusy)
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 3)
    }

    private func runSketchBeautify() {
        guard !sketchBeautifyBusy else { return }
        sketchBeautifyBusy = true
        Task { @MainActor in
            await controller.flushNow()
            let original = controller.currentNote.content
            let result = SketchSmartEngine.beautifySketchContent(original)
            sketchBeautifyBusy = false
            guard result.convertedCount > 0 else {
                viewModel.showToast("无需规整")
                return
            }
            sketchUndoSnapshot = original
            var updated = controller.currentNote
            updated.content = result.content
            controller.currentNote = updated
            if viewModel.saveNote(updated) != nil {
                if let latest = try? viewModel.vault.getNote(noteId: updated.id) {
                    controller.currentNote = latest
                }
                controller.saveStatus = "已保存"
            }
            controller.mountNoteIfReady()
            viewModel.showToast("已规整 \(result.convertedCount) 处")
        }
    }

    private func undoSketchBeautify() {
        guard let prev = sketchUndoSnapshot else { return }
        sketchUndoSnapshot = nil
        var updated = controller.currentNote
        updated.content = prev
        controller.currentNote = updated
        if viewModel.saveNote(updated, skipAutoHistory: true) != nil {
            if let latest = try? viewModel.vault.getNote(noteId: updated.id) {
                controller.currentNote = latest
            }
            controller.saveStatus = "已保存"
        }
        controller.mountNoteIfReady()
        viewModel.showToast("已撤回")
    }

    private func runSketchHandwritingOcr() {
        guard !canvasOcrBusy else { return }
        canvasOcrBusy = true
        Task { @MainActor in
            await controller.flushNow()
            let contentSnapshot = controller.currentNote.content
            let renderedPng = SketchSmartEngine.renderSketchToPngData(contentSnapshot)
            let directText = await Task.detached(priority: .userInitiated) {
                (try? SketchSmartEngine.recognizeSketchHandwriting(contentSnapshot)) ?? ""
            }.value
            let cleanDirect = directText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanDirect.isEmpty {
                let pngForSheet = renderedPng ?? Data()
                let src = OcrSourceItem(data: pngForSheet, mime: "image/png", isLongScreenshot: false)
                canvasOcrBusy = false
                canvasOcrDraft = OcrDraftPayload(
                    assetIds: [],
                    initialFormat: "text",
                    initialText: cleanDirect,
                    perItemInitialTexts: [cleanDirect],
                    sources: pngForSheet.isEmpty ? [] : [src]
                )
                return
            }
            canvasOcrBusy = false
            runCanvasOcr()
        }
    }

    private func refreshBacklinks() {
        guard viewModel.vaultStatus.unlocked else {
            backlinks = []
            return
        }
        backlinks = (try? NoteLinkGraphEngine.relations(
            for: controller.currentNote.id,
            in: viewModel.vault
        ).backlinks) ?? []
    }

    private func runCanvasOcr() {
        let ocrCfg = viewModel.config.ocr
        guard !canvasOcrBusy else { return }
        canvasOcrBusy = true
        Task {
            guard let pngData = await controller.captureCanvasPngData(), !pngData.isEmpty else {
                canvasOcrBusy = false
                viewModel.showToast("画布为空")
                return
            }
            if pngData.count > 15 * 1024 * 1024 {
                canvasOcrBusy = false
                viewModel.showToast("文件体积过大")
                return
            }
            let isLong = OcrClient.isLongScreenshot(pngData)
            let src = OcrSourceItem(data: pngData, mime: "image/png", isLongScreenshot: isLong)
            let res = await OcrClient.recognize(
                imageBytes: pngData,
                mime: "image/png",
                config: ocrCfg,
                format: "text"
            )
            let clean = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
            canvasOcrBusy = false
            if res.ok && !clean.isEmpty {
                canvasOcrDraft = OcrDraftPayload(
                    assetIds: [],
                    initialFormat: "text",
                    initialText: clean,
                    perItemInitialTexts: [clean],
                    sources: [src]
                )
            } else {
                viewModel.showToast(res.error.isEmpty ? "未识别到文字" : res.error)
            }
        }
    }
}
