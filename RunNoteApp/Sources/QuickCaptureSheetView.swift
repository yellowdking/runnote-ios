import AVFoundation
import RunNoteCore
import SwiftUI
import UIKit

public enum QuickCaptureLaunchMode: String, Sendable, Equatable {
    case text = "text"
    case clipboard = "clipboard"
    case voice = "voice"

    public static let shortcutTypeText = "com.yellowdking.runnote.quick.text"
    public static let shortcutTypeClipboard = "com.yellowdking.runnote.quick.clipboard"
    public static let shortcutTypeVoice = "com.yellowdking.runnote.quick.voice"

    public static func fromShortcutType(_ rawType: String) -> QuickCaptureLaunchMode? {
        switch rawType.trimmingCharacters(in: .whitespacesAndNewlines) {
        case shortcutTypeText:
            return .text
        case shortcutTypeClipboard:
            return .clipboard
        case shortcutTypeVoice:
            return .voice
        default:
            return nil
        }
    }

    public static func fromURL(_ url: URL) -> QuickCaptureLaunchMode? {
        guard url.scheme?.lowercased() == "runnote" else { return nil }
        let host = url.host?.lowercased() ?? ""
        let pathParts = url.pathComponents
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() }
            .filter { !$0.isEmpty }

        let isQuickTarget = (host == "quick") || (host.isEmpty && pathParts.first == "quick")
        guard isQuickTarget else { return nil }

        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryMode = comps?.queryItems?
            .first(where: { $0.name.lowercased() == "mode" })?
            .value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let pathMode = (host == "quick") ? pathParts.first : pathParts.dropFirst().first
        let rawMode = (queryMode?.isEmpty == false) ? queryMode : pathMode

        switch rawMode {
        case "clipboard":
            return .clipboard
        case "voice":
            return .voice
        default:
            return .text
        }
    }
}

public struct QuickCaptureRequestToken: Equatable {
    public let id: UUID
    public let mode: QuickCaptureLaunchMode

    public init(id: UUID = UUID(), mode: QuickCaptureLaunchMode) {
        self.id = id
        self.mode = mode
    }
}

@MainActor
public final class QuickActionBridge: ObservableObject {
    public static let shared = QuickActionBridge()

    @Published public var pendingRequest: QuickCaptureRequestToken?

    private init() {}

    @discardableResult
    public func handleShortcutItem(_ item: UIApplicationShortcutItem) -> Bool {
        guard let mode = QuickCaptureLaunchMode.fromShortcutType(item.type) else {
            return false
        }
        pendingRequest = QuickCaptureRequestToken(mode: mode)
        return true
    }
}

@MainActor
public final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    public func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let shortcutItem = connectionOptions.shortcutItem {
            _ = QuickActionBridge.shared.handleShortcutItem(shortcutItem)
        }
    }

    public func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let handled = QuickActionBridge.shared.handleShortcutItem(shortcutItem)
        completionHandler(handled)
    }
}

@MainActor
public final class RunNoteAppDelegate: NSObject, UIApplicationDelegate {
    public func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let shortcutItem = options.shortcutItem {
            _ = QuickActionBridge.shared.handleShortcutItem(shortcutItem)
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = QuickActionSceneDelegate.self
        return configuration
    }

    public func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let handled = QuickActionBridge.shared.handleShortcutItem(shortcutItem)
        completionHandler(handled)
    }
}

private struct PastedQuickImage: Identifiable {
    let id: UUID
    let sha256: String
    let preview: UIImage
    let data: Data
    let mime: String
}

@MainActor
private final class QuickVoiceRecorder: NSObject, ObservableObject {
    @Published var isRecording: Bool = false
    @Published var elapsedMs: Int64 = 0
    @Published var recordedAudio: (data: Data, mime: String, durationMs: Int)?

    private var recorder: AVAudioRecorder?
    private var tempFileURL: URL?
    private var tickTimer: Timer?
    private var sessionActive: Bool = false

    func startRecording(
        onPermissionDenied: @escaping () -> Void,
        onError: @escaping () -> Void
    ) {
        guard !isRecording else { return }
        requestMicrophoneAccess { [weak self] granted in
            guard let self else { return }
            guard granted else {
                onPermissionDenied()
                return
            }
            self.beginRecorderSession(onError: onError)
        }
    }

    private func beginRecorderSession(onError: @escaping () -> Void) {
        cleanupActiveRecorder(keepRecordedPayload: false)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
            sessionActive = true
        } catch {
            onError()
            return
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rec_qc_\(UUID().uuidString.lowercased()).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        do {
            let avRecorder = try AVAudioRecorder(url: url, settings: settings)
            guard avRecorder.prepareToRecord(), avRecorder.record() else {
                try? FileManager.default.removeItem(at: url)
                deactivateAudioSessionIfNeeded()
                onError()
                return
            }
            recorder = avRecorder
            tempFileURL = url
            recordedAudio = nil
            elapsedMs = 0
            isRecording = true
            startTicker()
        } catch {
            try? FileManager.default.removeItem(at: url)
            deactivateAudioSessionIfNeeded()
            onError()
        }
    }

    @discardableResult
    func stopAndFinalize() -> (data: Data, mime: String, durationMs: Int)? {
        guard isRecording, let avRecorder = recorder, let url = tempFileURL else {
            return recordedAudio
        }
        let capturedSec = avRecorder.currentTime
        avRecorder.stop()
        stopTicker()
        recorder = nil
        tempFileURL = nil
        isRecording = false
        deactivateAudioSessionIfNeeded()

        defer { try? FileManager.default.removeItem(at: url) }
        guard let rawBytes = try? Data(contentsOf: url), !rawBytes.isEmpty else {
            return nil
        }
        let timerMs = Int((capturedSec * 1000.0).rounded())
        let probedMs = Int(probeAudioDurationMs(data: rawBytes, fileExtension: "m4a"))
        let finalDurationMs = max(500, timerMs > 0 ? timerMs : probedMs)
        elapsedMs = Int64(finalDurationMs)
        let payload = (data: rawBytes, mime: "audio/mp4", durationMs: finalDurationMs)
        recordedAudio = payload
        return payload
    }

    func discardAll() {
        cleanupActiveRecorder(keepRecordedPayload: false)
    }

    private func cleanupActiveRecorder(keepRecordedPayload: Bool) {
        stopTicker()
        if let avRecorder = recorder {
            avRecorder.stop()
            recorder = nil
        }
        if let url = tempFileURL {
            try? FileManager.default.removeItem(at: url)
            tempFileURL = nil
        }
        isRecording = false
        deactivateAudioSessionIfNeeded()
        if !keepRecordedPayload {
            recordedAudio = nil
            elapsedMs = 0
        }
    }

    private func deactivateAudioSessionIfNeeded() {
        guard sessionActive else { return }
        sessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, let rec = self.recorder else { return }
                self.elapsedMs = max(0, Int64((rec.currentTime * 1000.0).rounded()))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTicker() {
        tickTimer?.invalidate()
        tickTimer = nil
    }
}

public struct QuickCaptureSheetView: View {
    public let initialMode: QuickCaptureLaunchMode
    public let launchToken: UUID

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @AppStorage("runnote.quickCapture.appendToDaily") private var appendToDaily: Bool = false

    @State private var draftText: String = ""
    @State private var pastedImages: [PastedQuickImage] = []
    @State private var isSaving: Bool = false
    @State private var handledLaunchToken: UUID?
    @StateObject private var recorder = QuickVoiceRecorder()
    @FocusState private var isEditorFocused: Bool

    public init(initialMode: QuickCaptureLaunchMode = .text, launchToken: UUID = UUID()) {
        self.initialMode = initialMode
        self.launchToken = launchToken
    }

    private var canSubmit: Bool {
        if isSaving { return false }
        if !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if !pastedImages.isEmpty { return true }
        if recorder.isRecording || recorder.recordedAudio != nil { return true }
        return false
    }

    public var body: some View {
        VStack(spacing: 12) {
            headerBar

            editorArea

            if !pastedImages.isEmpty {
                thumbnailStrip
            }

            if recorder.isRecording || recorder.recordedAudio != nil {
                audioStatusStrip
            }

            bottomActionRow
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .background(palette.bgApp.ignoresSafeArea())
        .onAppear {
            applyLaunchModeIfNeeded()
        }
        .onChange(of: launchToken) { _ in
            applyLaunchModeIfNeeded()
        }
        .onDisappear {
            recorder.discardAll()
        }
    }

    // MARK: - Subviews

    private var headerBar: some View {
        HStack {
            Button {
                recorder.discardAll()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(palette.bgInset, in: Circle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text("速记")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.textPrimary)

            Spacer()

            Button {
                submitCapture()
            } label: {
                Text("保存")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(canSubmit ? palette.onAccent : palette.textMuted)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(canSubmit ? palette.accent : palette.bgInset, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        }
    }

    private var editorArea: some View {
        ZStack(alignment: .topLeading) {
            if draftText.isEmpty {
                Text("随手记…")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textMuted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 14)
                    .allowsHitTesting(false)
            }

            TextEditor(text: $draftText)
                .focused($isEditorFocused)
                .font(.system(size: 15))
                .foregroundStyle(palette.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
        }
        .frame(minHeight: 110, maxHeight: .infinity)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    private var thumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(pastedImages) { item in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: item.preview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: RunNoteRadii.sm, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: RunNoteRadii.sm, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 1)
                            )

                        Button {
                            pastedImages.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color.white, Color.black.opacity(0.65))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 5, y: -5)
                    }
                    .padding(.top, 5)
                    .padding(.trailing, 5)
                }
            }
        }
    }

    private var audioStatusStrip: some View {
        HStack(spacing: 8) {
            if recorder.isRecording {
                Circle()
                    .fill(palette.danger)
                    .frame(width: 8, height: 8)
                Text(formatAudioDurationMs(recorder.elapsedMs))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.danger)
                Spacer()
                Button {
                    _ = recorder.stopAndFinalize()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(palette.danger)
                }
                .buttonStyle(.plain)
            } else if let recorded = recorder.recordedAudio {
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text(formatAudioDurationMs(Int64(recorded.durationMs)))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button {
                    recorder.discardAll()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(palette.textMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.bgSurface, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
    }

    private var bottomActionRow: some View {
        HStack(spacing: 8) {
            Button {
                pasteFromClipboard(silentIfEmpty: false)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 13, weight: .medium))
                    Text("剪贴板")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.bgSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                toggleRecording()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: recorder.isRecording ? "stop.fill" : "mic")
                        .font(.system(size: 13, weight: .medium))
                    Text(recorder.isRecording ? formatAudioDurationMs(recorder.elapsedMs) : "录音")
                        .font(.system(size: 13, weight: .medium, design: recorder.isRecording ? .monospaced : .default))
                }
                .foregroundStyle(recorder.isRecording ? palette.danger : palette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    recorder.isRecording ? palette.danger.opacity(0.14) : palette.bgSurface,
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        recorder.isRecording ? palette.danger.opacity(0.4) : palette.borderSubtle,
                        lineWidth: 1
                    )
                )
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            Button {
                appendToDaily.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: appendToDaily ? "checkmark.circle.fill" : "calendar")
                        .font(.system(size: 13, weight: .medium))
                    Text("今日汇总")
                        .font(.system(size: 13, weight: appendToDaily ? .semibold : .medium))
                }
                .foregroundStyle(appendToDaily ? palette.accent : palette.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(appendToDaily ? palette.accentSoft : palette.bgSurface, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        appendToDaily ? palette.accent.opacity(0.4) : palette.borderSubtle,
                        lineWidth: 1
                    )
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Actions

    private func applyLaunchModeIfNeeded() {
        guard handledLaunchToken != launchToken else { return }
        handledLaunchToken = launchToken

        switch initialMode {
        case .text:
            Task { @MainActor in
                isEditorFocused = true
            }
        case .clipboard:
            pasteFromClipboard(silentIfEmpty: false)
            Task { @MainActor in
                isEditorFocused = true
            }
        case .voice:
            isEditorFocused = false
            startVoiceCapture()
        }
    }

    private func pasteFromClipboard(silentIfEmpty: Bool) {
        let pasteboard = UIPasteboard.general
        var didPasteAnything = false

        if let images = pasteboard.images, !images.isEmpty {
            for img in images {
                if appendUIImage(img) {
                    didPasteAnything = true
                }
            }
        } else if let singleImg = pasteboard.image {
            if appendUIImage(singleImg) {
                didPasteAnything = true
            }
        }

        if let rawStr = pasteboard.string {
            let trimmed = rawStr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    draftText = trimmed
                } else if !draftText.hasSuffix(trimmed) {
                    draftText += (draftText.hasSuffix("\n") ? "" : "\n") + trimmed
                }
                didPasteAnything = true
            }
        }

        if !didPasteAnything && !silentIfEmpty {
            viewModel.showToast("剪贴板为空")
        }
    }

    @discardableResult
    private func appendUIImage(_ image: UIImage) -> Bool {
        let encoded: (data: Data, mime: String)? = {
            if let jpeg = image.jpegData(compressionQuality: 0.9), !jpeg.isEmpty {
                return (jpeg, "image/jpeg")
            }
            if let png = image.pngData(), !png.isEmpty {
                return (png, "image/png")
            }
            return nil
        }()
        guard let encoded else { return false }
        let digest = VaultCrypto.sha256Hex(encoded.data)
        if pastedImages.contains(where: { $0.sha256 == digest }) {
            return true
        }
        pastedImages.append(
            PastedQuickImage(
                id: UUID(),
                sha256: digest,
                preview: image,
                data: encoded.data,
                mime: encoded.mime
            )
        )
        return true
    }

    private func toggleRecording() {
        if recorder.isRecording {
            _ = recorder.stopAndFinalize()
        } else {
            startVoiceCapture()
        }
    }

    private func startVoiceCapture() {
        recorder.startRecording(
            onPermissionDenied: {
                viewModel.showToast("请允许麦克风权限")
            },
            onError: {
                viewModel.showToast("录音启动失败")
            }
        )
    }

    private func submitCapture() {
        guard !isSaving else { return }
        let finalizedAudio = recorder.isRecording ? recorder.stopAndFinalize() : recorder.recordedAudio
        let imagePayloads = pastedImages.map { (data: $0.data, mime: $0.mime) }
        let textSnapshot = draftText
        let dailySnapshot = appendToDaily

        if textSnapshot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && imagePayloads.isEmpty
            && finalizedAudio == nil {
            return
        }

        isSaving = true
        Task { @MainActor in
            do {
                _ = try await viewModel.submitQuickCapture(
                    text: textSnapshot,
                    imagePayloads: imagePayloads,
                    audioPayload: finalizedAudio,
                    appendToDaily: dailySnapshot
                )
                recorder.discardAll()
                dismiss()
            } catch {
                isSaving = false
                viewModel.showToast(error.localizedDescription)
            }
        }
    }
}
