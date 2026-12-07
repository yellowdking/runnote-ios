import AVFoundation
import RunNoteCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
#if canImport(Translation) && compiler(>=6.0)
import Translation
#endif

private let maxRecordSegmentSec: TimeInterval = 600.0 // 10 minutes per encrypted .m4a segment
private let playbackRates: [Float] = [1.0, 1.25, 1.5, 2.0]

private struct OfflineTranslationJob: Equatable {
    let id: UUID
    let sourceText: String
    let sourceLangCode: String
    let targetLangCode: String
    let startedNs: UInt64
}

private struct OfflineTranslationRunnerBridge: View {
    @Binding var job: OfflineTranslationJob?
    let onComplete: (_ job: OfflineTranslationJob, _ result: Result<String, Error>) -> Void

    var body: some View {
        #if canImport(Translation) && compiler(>=6.0)
        if #available(iOS 18.0, macOS 15.0, *) {
            OfflineTranslationTaskHost(job: $job, onComplete: onComplete)
        } else {
            Color.clear.frame(width: 0, height: 0)
        }
        #else
        Color.clear.frame(width: 0, height: 0)
        #endif
    }
}

#if canImport(Translation) && compiler(>=6.0)
@available(iOS 18.0, macOS 15.0, *)
private struct OfflineTranslationTaskHost: View {
    @Binding var job: OfflineTranslationJob?
    let onComplete: (_ job: OfflineTranslationJob, _ result: Result<String, Error>) -> Void
    @State private var configuration: TranslationSession.Configuration?

    private func triggerSession(for nextJob: OfflineTranslationJob) {
        let srcLocale = Locale.Language(
            identifier: OfflineAiEngine.appleTranslationLanguageIdentifier(for: nextJob.sourceLangCode)
        )
        let tgtLocale = Locale.Language(
            identifier: OfflineAiEngine.appleTranslationLanguageIdentifier(for: nextJob.targetLangCode)
        )
        if var existing = configuration,
           existing.source == srcLocale,
           existing.target == tgtLocale {
            existing.invalidate()
            configuration = existing
        } else {
            configuration = TranslationSession.Configuration(source: srcLocale, target: tgtLocale)
        }
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                if let initial = job {
                    triggerSession(for: initial)
                }
            }
            .onChange(of: job) { _, nextJob in
                guard let nextJob else { return }
                triggerSession(for: nextJob)
            }
            .translationTask(configuration) { session in
                guard let activeJob = await MainActor.run(body: { self.job }) else { return }
                do {
                    let lines = activeJob.sourceText.components(separatedBy: "\n")
                    var translatedLines: [String] = []
                    translatedLines.reserveCapacity(lines.count)
                    for line in lines {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            translatedLines.append("")
                        } else {
                            let response = try await session.translate(trimmed)
                            translatedLines.append(response.targetText)
                        }
                    }
                    let output = translatedLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    await MainActor.run {
                        if self.job?.id == activeJob.id {
                            self.job = nil
                        }
                        onComplete(activeJob, .success(output))
                    }
                } catch {
                    await MainActor.run {
                        if self.job?.id == activeJob.id {
                            self.job = nil
                        }
                        onComplete(activeJob, .failure(error))
                    }
                }
            }
    }
}
#endif

private func voiceRelayBlockedMessage(config: VoiceConfig, customUnsetMessage: String) -> String? {
    guard !config.configured else { return nil }
    let mode = RelayGate.normalizeMode(config.mode)
    if mode == RelayGate.modeOffline {
        return nil
    }
    if RelayGate.isDefaultBlocked(mode) {
        return "连接失败"
    }
    if mode == RelayGate.modeCustom {
        return customUnsetMessage
    }
    return "连接失败"
}

internal func probeAudioDurationMs(data: Data, fileExtension: String = "m4a") -> Int64 {
    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("probe_\(UUID().uuidString.prefix(8)).\(fileExtension)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    do {
        try data.write(to: tmp, options: .atomic)
        let player = try AVAudioPlayer(contentsOf: tmp)
        let ms = Int64((player.duration * 1000.0).rounded())
        return max(500, ms)
    } catch {
        return 1000
    }
}

internal func requestMicrophoneAccess(_ completion: @escaping @MainActor (Bool) -> Void) {
    if #available(iOS 17.0, *) {
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in completion(granted) }
        }
    } else {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            Task { @MainActor in completion(granted) }
        }
    }
}

@MainActor
private final class AudioSessionCoordinator {
    static let shared = AudioSessionCoordinator()
    private var activeSessionOwners = Set<ObjectIdentifier>()

    func acquireForRecording(owner: AnyObject) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try session.setActive(true)
        activeSessionOwners.insert(ObjectIdentifier(owner))
    }

    func acquireForPlayback(owner: AnyObject) {
        let session = AVAudioSession.sharedInstance()
        if activeSessionOwners.isEmpty {
            try? session.setCategory(.playback, mode: .default)
        }
        try? session.setActive(true)
        activeSessionOwners.insert(ObjectIdentifier(owner))
    }

    func release(owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        guard activeSessionOwners.remove(id) != nil else { return }
        if activeSessionOwners.isEmpty {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

@MainActor
final class VoiceRecorderFlushRegistry {
    private var finalizeHandlers: [UUID: () -> Void] = [:]
    private var cancelHandlers: [UUID: () -> Void] = [:]

    func register(id: UUID, onFinalize: @escaping () -> Void, onCancel: @escaping () -> Void) {
        finalizeHandlers[id] = onFinalize
        cancelHandlers[id] = onCancel
    }

    func unregister(id: UUID) {
        finalizeHandlers.removeValue(forKey: id)
        cancelHandlers.removeValue(forKey: id)
    }

    func finalizeAllActiveRecordings() {
        for fn in Array(finalizeHandlers.values) {
            fn()
        }
    }

    func cancelAllActiveRecordings() {
        for fn in Array(cancelHandlers.values) {
            fn()
        }
    }
}

@MainActor
private final class VoiceMediaEngine: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isRecording: Bool = false
    @Published var isRecordPaused: Bool = false
    @Published var currentChunkElapsedMs: Int64 = 0

    @Published var isPlaying: Bool = false
    @Published var globalPositionMs: Int64 = 0
    @Published var rateIndex: Int = 0

    var onSegmentAutoRotated: ((Data, Int64) -> Void)?
    var latestClip: VoiceClipData = VoiceClipData()
    var onUpdateClipCallback: ((VoiceClipData, Bool) -> Void)?
    var onToastCallback: ((String) -> Void)?
    private var segmentsSnapshot: [VoiceSegment] = []
    private var segOffsets: [Int64] = [0]
    private var vaultRef: VaultManager?

    private var recorder: AVAudioRecorder?
    private var recordTempURL: URL?
    private var player: AVAudioPlayer?
    private var loadedSegIndex: Int = -1
    private var tickTimer: Timer?
    private var interruptionObserver: NSObjectProtocol?

    override init() {
        super.init()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(typeRaw: typeRaw)
            }
        }
    }

    deinit {
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func handleAudioInterruption(typeRaw: UInt?) {
        guard let typeRaw,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }
        if type == .began {
            if isRecording && !isRecordPaused {
                pauseRecording()
            }
            if isPlaying {
                player?.pause()
                isPlaying = false
                stopTickerIfIdle()
                releaseSessionIfIdle()
            }
        }
    }

    private func releaseSessionIfIdle() {
        if !isRecording && !isPlaying {
            AudioSessionCoordinator.shared.release(owner: self)
        }
    }

    func bind(segments: [VoiceSegment], vault: VaultManager) {
        self.segmentsSnapshot = segments
        self.vaultRef = vault
        var offs: [Int64] = []
        offs.reserveCapacity(segments.count + 1)
        var acc: Int64 = 0
        for s in segments {
            offs.append(acc)
            acc += max(0, s.durationMs)
        }
        offs.append(acc)
        self.segOffsets = offs
    }

    var totalStoredDurationMs: Int64 {
        segOffsets.last ?? 0
    }

    func startRecordingChunk() -> Bool {
        stopPlayback()
        cleanupRecorderOnly()

        do {
            try AudioSessionCoordinator.shared.acquireForRecording(owner: self)
        } catch {
            return false
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rec_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(6)).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        do {
            let rec = try AVAudioRecorder(url: url, settings: settings)
            guard rec.prepareToRecord(), rec.record() else {
                try? FileManager.default.removeItem(at: url)
                releaseSessionIfIdle()
                return false
            }
            recorder = rec
            recordTempURL = url
            isRecording = true
            isRecordPaused = false
            currentChunkElapsedMs = 0
            ensureTickerRunning()
            return true
        } catch {
            try? FileManager.default.removeItem(at: url)
            releaseSessionIfIdle()
            return false
        }
    }

    func pauseRecording() {
        guard let rec = recorder, isRecording, !isRecordPaused else { return }
        rec.pause()
        currentChunkElapsedMs = Int64((rec.currentTime * 1000.0).rounded())
        isRecordPaused = true
    }

    func resumeRecording() {
        guard let rec = recorder, isRecording, isRecordPaused else { return }
        try? AudioSessionCoordinator.shared.acquireForRecording(owner: self)
        if rec.record() {
            isRecordPaused = false
        }
    }

    func stopRecordingAndCollect() -> (Data, Int64)? {
        guard let rec = recorder, let url = recordTempURL else {
            cleanupRecorderOnly()
            return nil
        }
        let elapsedSec = rec.currentTime
        rec.stop()
        recorder = nil
        recordTempURL = nil
        isRecording = false
        isRecordPaused = false
        currentChunkElapsedMs = 0
        stopTickerIfIdle()
        releaseSessionIfIdle()

        defer { try? FileManager.default.removeItem(at: url) }
        guard let bytes = try? Data(contentsOf: url), !bytes.isEmpty else {
            return nil
        }
        let probed = (try? AVAudioPlayer(contentsOf: url))?.duration ?? elapsedSec
        let durMs = max(500, Int64((probed * 1000.0).rounded()))
        return (bytes, durMs)
    }

    @discardableResult
    func finalizeActiveRecordingToVault() -> Bool {
        guard isRecording, let vault = vaultRef, vault.isUnlocked else {
            return false
        }
        guard let (data, durationMs) = stopRecordingAndCollect(), !data.isEmpty else {
            return false
        }
        guard let saved = try? vault.saveAsset(rawBytes: data, mime: "audio/mp4", transcodeIfNeeded: false) else {
            onToastCallback?("保存录音失败")
            return false
        }
        var updated = latestClip
        updated.segments.append(
            VoiceSegment(
                assetId: saved.assetId,
                mime: saved.mime,
                durationMs: max(500, durationMs),
                createdAt: NoteCodec.utcNowIso()
            )
        )
        updated.durationMs = updated.segments.reduce(Int64(0)) { $0 + $1.durationMs }
        latestClip = updated
        bind(segments: updated.segments, vault: vault)
        onUpdateClipCallback?(updated, true)
        return true
    }

    func togglePlayback() {
        guard !isRecording, !segmentsSnapshot.isEmpty else { return }
        if isPlaying, let p = player {
            p.pause()
            isPlaying = false
            stopTickerIfIdle()
            releaseSessionIfIdle()
            return
        }
        let total = totalStoredDurationMs
        if let p = player, loadedSegIndex >= 0 && loadedSegIndex < segmentsSnapshot.count {
            if total > 0 && globalPositionMs >= total - 150 {
                seekToGlobal(ms: 0, autoPlay: true)
            } else {
                configurePlaybackSession()
                p.enableRate = true
                p.rate = playbackRates[rateIndex]
                p.play()
                isPlaying = true
                ensureTickerRunning()
            }
        } else {
            let startAt = (total > 0 && globalPositionMs >= total - 150) ? 0 : globalPositionMs
            seekToGlobal(ms: startAt, autoPlay: true)
        }
    }

    func cycleRate() {
        rateIndex = (rateIndex + 1) % playbackRates.count
        if let p = player {
            p.enableRate = true
            p.rate = playbackRates[rateIndex]
        }
    }

    func seekToGlobal(ms: Int64, autoPlay: Bool) {
        guard !segmentsSnapshot.isEmpty else { return }
        let total = max(0, totalStoredDurationMs)
        let clamped = min(max(0, ms), total)
        globalPositionMs = clamped

        var targetIdx = segmentsSnapshot.count - 1
        var localMs: Int64 = 0
        for i in segmentsSnapshot.indices {
            let st = segOffsets[i]
            let ed = segOffsets[i + 1]
            if clamped < ed || i == segmentsSnapshot.count - 1 {
                targetIdx = i
                localMs = max(0, clamped - st)
                break
            }
        }

        if let p = player, loadedSegIndex == targetIdx {
            p.currentTime = min(max(0.0, Double(localMs) / 1000.0), max(0.0, p.duration))
            if autoPlay && !p.isPlaying {
                configurePlaybackSession()
                p.enableRate = true
                p.rate = playbackRates[rateIndex]
                p.play()
                isPlaying = true
                ensureTickerRunning()
            }
        } else {
            loadAndPlaySegment(index: targetIdx, localOffsetMs: localMs, autoPlay: autoPlay)
        }
    }

    private func configurePlaybackSession() {
        AudioSessionCoordinator.shared.acquireForPlayback(owner: self)
    }

    private func loadAndPlaySegment(index: Int, localOffsetMs: Int64, autoPlay: Bool) {
        guard index >= 0 && index < segmentsSnapshot.count,
              let vault = vaultRef else {
            stopPlayback()
            return
        }
        let seg = segmentsSnapshot[index]
        guard let (bytes, _) = try? vault.getAssetBytes(assetId: seg.assetId), !bytes.isEmpty else {
            stopPlayback()
            return
        }
        player?.stop()
        player = nil
        do {
            configurePlaybackSession()
            let p = try AVAudioPlayer(data: bytes)
            p.delegate = self
            p.enableRate = true
            p.prepareToPlay()
            if localOffsetMs > 0 {
                p.currentTime = min(max(0.0, Double(localOffsetMs) / 1000.0), max(0.0, p.duration))
            }
            p.rate = playbackRates[rateIndex]
            loadedSegIndex = index
            player = p
            let base = index < segOffsets.count ? segOffsets[index] : 0
            globalPositionMs = base + max(0, localOffsetMs)
            if autoPlay {
                p.play()
                isPlaying = true
                ensureTickerRunning()
            } else {
                isPlaying = false
            }
        } catch {
            stopPlayback()
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            let nextIdx = self.loadedSegIndex + 1
            if nextIdx < self.segmentsSnapshot.count {
                self.loadAndPlaySegment(index: nextIdx, localOffsetMs: 0, autoPlay: true)
            } else {
                self.isPlaying = false
                self.globalPositionMs = self.totalStoredDurationMs
                self.stopTickerIfIdle()
                self.releaseSessionIfIdle()
            }
        }
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        loadedSegIndex = -1
        isPlaying = false
        stopTickerIfIdle()
        releaseSessionIfIdle()
    }

    func cleanupAll() {
        stopPlayback()
        cleanupRecorderOnly()
        tickTimer?.invalidate()
        tickTimer = nil
        AudioSessionCoordinator.shared.release(owner: self)
    }

    func cancelRecorderAndDeleteTemp() {
        cleanupRecorderOnly()
    }

    private func cleanupRecorderOnly() {
        recorder?.stop()
        recorder = nil
        if let url = recordTempURL {
            try? FileManager.default.removeItem(at: url)
        }
        recordTempURL = nil
        isRecording = false
        isRecordPaused = false
        currentChunkElapsedMs = 0
        releaseSessionIfIdle()
    }

    private func ensureTickerRunning() {
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onTick()
            }
        }
    }

    private func stopTickerIfIdle() {
        if !isRecording && !isPlaying {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    private func onTick() {
        if isRecording, let rec = recorder {
            if !isRecordPaused {
                let sec = rec.currentTime
                currentChunkElapsedMs = Int64((sec * 1000.0).rounded())
                if sec >= maxRecordSegmentSec {
                    if let finished = stopRecordingAndCollect() {
                        _ = startRecordingChunk()
                        onSegmentAutoRotated?(finished.0, finished.1)
                    }
                }
            }
        } else if isPlaying, let p = player {
            let localMs = Int64((p.currentTime * 1000.0).rounded())
            let base = (loadedSegIndex >= 0 && loadedSegIndex < segOffsets.count) ? segOffsets[loadedSegIndex] : 0
            globalPositionMs = min(max(0, base + localMs), max(totalStoredDurationMs, base + localMs))
        } else {
            stopTickerIfIdle()
        }
    }
}

public struct VoiceNoteEditorView: View {
    public let showBackButton: Bool
    public let onToggleSidebar: (() -> Void)?
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette

    @State private var currentNote: Note
    @State private var title: String
    @State private var clipData: VoiceClipData
    @State private var saveStatus: String = "已保存"
    @State private var isDirty: Bool = false
    @State private var isDeleted: Bool = false
    @State private var suppressNextAutoSave: Bool = false
    @State private var flushToken = UUID()
    @State private var showMetaSheet: Bool = false
    @State private var showPresenter: Bool = false
    @State private var backlinks: [NoteRelationItem] = []
    @State private var debounceTask: Task<Void, Never>?
    @State private var recorderRegistry = VoiceRecorderFlushRegistry()

    public init(note: Note, showBackButton: Bool = true, onToggleSidebar: (() -> Void)? = nil) {
        self.showBackButton = showBackButton
        self.onToggleSidebar = onToggleSidebar
        self._currentNote = State(initialValue: note)
        self._title = State(initialValue: note.title)
        self._clipData = State(initialValue: parseVoiceNoteContent(note.content))
    }

    public var body: some View {
        VStack(spacing: 0) {
            editorTopBar
            Divider().overlay(palette.borderSubtle)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("标题", text: $title)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .textFieldStyle(.plain)
                        .onChange(of: title) { _ in scheduleAutoSave() }

                    Divider().overlay(palette.borderSubtle)

                    VoiceClipCardView(
                        clip: clipData,
                        voiceConfig: viewModel.config.voice,
                        vault: viewModel.vault,
                        compact: false,
                        readOnly: false,
                        autoStartRecord: false,
                        recorderRegistry: recorderRegistry,
                        onRemoveClip: nil,
                        onUpdateClip: { updated, immediate in
                            clipData = updated
                            if immediate {
                                isDirty = true
                                flushSaveImmediately(finalizeRecorders: false)
                            } else {
                                scheduleAutoSave()
                            }
                        },
                        onToast: { viewModel.showToast($0) }
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        Text("备注")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        TextEditor(text: Binding(
                            get: { clipData.summaryNote },
                            set: { nextVal in
                                if nextVal != clipData.summaryNote {
                                    clipData.summaryNote = nextVal
                                    scheduleAutoSave()
                                }
                            }
                        ))
                        .font(.system(size: 15))
                        .frame(minHeight: 96)
                        .padding(8)
                        .scrollContentBackground(.hidden)
                        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm))
                        .overlay(
                            RoundedRectangle(cornerRadius: RunNoteRadii.sm)
                                .strokeBorder(palette.borderSubtle, lineWidth: 1)
                        )
                    }
                    .padding(14)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )
                }
                .padding(18)
            }
            .scrollDismissesKeyboard(.interactively)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.bgApp)

            BacklinksFooterBar(backlinks: backlinks) { targetNoteId in
                flushSaveImmediately()
                Task { await viewModel.openNote(id: targetNoteId) }
            }
        }
        .background(palette.bgApp)
        .navigationBarHidden(true)
        .onAppear {
            let tok = flushToken
            viewModel.registerEditorFlushHandler(token: tok) { @MainActor in
                flushSaveImmediately()
            }
            refreshBacklinks()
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
                currentNote = nextNote
                if title != nextNote.title {
                    suppressNextAutoSave = true
                    title = nextNote.title
                }
                clipData = parseVoiceNoteContent(nextNote.content)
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
            refreshBacklinks()
        }
        .onChange(of: viewModel.notes) { _ in
            refreshBacklinks()
        }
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
        .fullScreenCover(isPresented: $showPresenter) {
            NotePresenterSheet(note: buildSnapshot())
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
        }
    }

    private func refreshBacklinks() {
        guard viewModel.vaultStatus.unlocked else {
            backlinks = []
            return
        }
        backlinks = (try? NoteLinkGraphEngine.relations(for: currentNote.id, in: viewModel.vault).backlinks) ?? []
    }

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

            NoteTypeBadgeView(type: "voice")

            Text(saveStatus)
                .font(.system(size: 11))
                .foregroundStyle(palette.textMuted)

            Spacer()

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
                if viewModel.saveNote(buildSnapshot(), skipAutoHistory: true) != nil {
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
                if viewModel.saveNote(buildSnapshot(), skipAutoHistory: true) != nil {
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
                if let summary = viewModel.saveNote(buildSnapshot(), skipAutoHistory: true) {
                    Task { await viewModel.openSyncSheet(forNote: summary) }
                }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 32, height: 32)
            }

            Menu {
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
                    let snap = buildSnapshot()
                    if !OfflineTtsPlayer.shared.startReading(note: snap) {
                        viewModel.showToast("暂无可朗读内容")
                    }
                } label: {
                    Label("朗读", systemImage: "speaker.wave.2")
                }
                Button {
                    flushSaveImmediately()
                    Task { await viewModel.openHistorySheet(forNoteId: currentNote.id) }
                } label: {
                    Label("历史版本", systemImage: "clock.arrow.circlepath")
                }
                Button {
                    flushSaveImmediately()
                    Task { await viewModel.presentPdfShare(for: buildSnapshot()) }
                } label: {
                    Label("导出 PDF", systemImage: "doc.richtext")
                }
                Button {
                    flushSaveImmediately()
                    Task { await viewModel.presentLongImageShare(for: buildSnapshot()) }
                } label: {
                    Label("导出长图", systemImage: "photo")
                }
                Button {
                    flushSaveImmediately()
                    Task { await viewModel.presentMarkdownShare(for: buildSnapshot()) }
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

    private func buildSnapshot() -> Note {
        var updated = currentNote
        updated.title = title
        updated.content = encodeVoiceNoteContent(clipData, includeClipMeta: false)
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
            try? await Task.sleep(nanoseconds: 550_000_000)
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
        let snap = buildSnapshot()
        if viewModel.saveNote(snap) != nil {
            isDirty = false
            currentNote = (try? viewModel.vault.getNote(noteId: snap.id)) ?? snap
            saveStatus = "已保存"
        }
    }
}

struct VoiceNoteReadOnlyPreviewPane: View {
    let note: Note
    let vault: VaultManager
    @Environment(\.runPalette) private var palette

    var body: some View {
        let clip = parseVoiceNoteContent(note.content)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(note.title.isEmpty ? "无标题" : note.title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                VoiceClipCardView(
                    clip: clip,
                    voiceConfig: VoiceConfig(),
                    vault: vault,
                    compact: false,
                    readOnly: true,
                    autoStartRecord: false,
                    onRemoveClip: nil,
                    onUpdateClip: { _, _ in },
                    onToast: { _ in }
                )

                if !clip.summaryNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("备注")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        Text(clip.summaryNote)
                            .font(.system(size: 15))
                            .foregroundStyle(palette.textPrimary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )
                }
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.bgApp)
    }
}

struct VoiceClipCardView: View {
    let clip: VoiceClipData
    let voiceConfig: VoiceConfig
    let vault: VaultManager
    var compact: Bool = false
    var readOnly: Bool = false
    var autoStartRecord: Bool = false
    var recorderRegistry: VoiceRecorderFlushRegistry? = nil
    let onRemoveClip: (() -> Void)?
    let onUpdateClip: (VoiceClipData, Bool) -> Void
    let onToast: (String) -> Void

    @Environment(\.runPalette) private var palette
    @StateObject private var engine = VoiceMediaEngine()
    @State private var registryToken = UUID()

    @State private var autoStartedOnce: Bool = false
    @State private var showAudioImporter: Bool = false
    @State private var showAnnotationPrompt: Bool = false
    @State private var editingAnnotation: VoiceAnnotation?
    @State private var annotationTsMs: Int64 = 0
    @State private var annotationText: String = ""

    @State private var sliderDragging: Bool = false
    @State private var dragMs: Double = 0.0

    @State private var asrBusy: Bool = false
    @State private var asrProgressText: String = ""
    @State private var asrLang: String = "auto"
    @State private var denoiseBusy: Bool = false
    @State private var selectedSpeakerFilter: String = "all"
    @State private var translateBusy: Bool = false
    @State private var targetLang: String = "en"
    @State private var offlineTranslationJob: OfflineTranslationJob?

    private var distinctSpeakers: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for ts in clip.transcriptSegments {
            let spk = ts.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            if !spk.isEmpty && seen.insert(spk).inserted {
                out.append(spk)
            }
        }
        return out
    }

    private var filteredTranscriptSegments: [TranscriptSegment] {
        if selectedSpeakerFilter == "all" {
            return clip.transcriptSegments
        }
        return clip.transcriptSegments.filter {
            $0.speaker.trimmingCharacters(in: .whitespacesAndNewlines) == selectedSpeakerFilter
        }
    }

    private var storedTotalMs: Int64 {
        let sum = clip.segments.reduce(Int64(0)) { $0 + max(0, $1.durationMs) }
        return sum > 0 ? sum : max(0, clip.durationMs)
    }

    private var displayTotalMs: Int64 {
        engine.isRecording ? (storedTotalMs + engine.currentChunkElapsedMs) : storedTotalMs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(engine.isRecording ? palette.danger.opacity(0.14) : palette.accentSoft)
                        .frame(width: 28, height: 28)
                    Image(systemName: engine.isRecording ? "mic.fill" : "waveform")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(engine.isRecording ? palette.danger : palette.accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(engine.isRecording ? palette.danger : palette.textPrimary)
                        .lineLimit(1)
                    if !clip.segments.isEmpty || engine.isRecording {
                        Text("\(formatAudioDurationMs(displayTotalMs)) · \(clip.segments.count + (engine.isRecording ? 1 : 0)) 段")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                    }
                }

                Spacer()

                if !readOnly && (!clip.segments.isEmpty || engine.isRecording) {
                    Button {
                        openAddAnnotation()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                            Text("批注")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if !readOnly, let onRemoveClip, !engine.isRecording {
                    Button(action: onRemoveClip) {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textMuted)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Record / Import / ASR Controls
            if !readOnly {
                if engine.isRecording {
                    HStack(spacing: 10) {
                        Button {
                            if engine.isRecordPaused {
                                engine.resumeRecording()
                            } else {
                                engine.pauseRecording()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: engine.isRecordPaused ? "play.fill" : "pause.fill")
                                Text(engine.isRecordPaused ? "继续" : "暂停")
                            }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(palette.bgInset, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            _ = engine.finalizeActiveRecordingToVault()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "stop.fill")
                                Text("完成")
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(palette.danger, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Button {
                                requestAndStartRecording()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "mic.fill")
                                        .font(.system(size: 12))
                                    Text(clip.segments.isEmpty ? "开始录音" : "继续录")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundStyle(palette.onAccent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(palette.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                showAudioImporter = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "waveform.badge.plus")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.accent)
                                    Text("导入音频")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(palette.textPrimary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(palette.bgInset, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            if !clip.segments.isEmpty {
                                Menu {
                                    ForEach(OfflineAiEngine.supportedAsrLanguages, id: \.key) { item in
                                        Button {
                                            asrLang = item.key
                                        } label: {
                                            HStack {
                                                Text(item.label)
                                                if asrLang == item.key {
                                                    Image(systemName: "checkmark")
                                                }
                                            }
                                        }
                                    }
                                } label: {
                                    let langLabel = OfflineAiEngine.supportedAsrLanguages.first(where: { $0.key == asrLang })?.label ?? "自动"
                                    HStack(spacing: 3) {
                                        Text(langLabel)
                                            .font(.system(size: 12, weight: .medium))
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    .foregroundStyle(palette.textSecondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(palette.bgInset, in: Capsule())
                                }
                                .disabled(asrBusy || denoiseBusy)

                                Button {
                                    runTranscribeAll()
                                } label: {
                                    HStack(spacing: 5) {
                                        if asrBusy {
                                            ProgressView().scaleEffect(0.72)
                                            Text(asrProgressText.isEmpty ? "转写中…" : asrProgressText)
                                                .font(.system(size: 13, weight: .medium))
                                        } else {
                                            Text("转文字")
                                                .font(.system(size: 13, weight: .medium))
                                        }
                                    }
                                    .foregroundStyle(palette.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(palette.bgInset, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(asrBusy || denoiseBusy)

                                Button {
                                    runDenoiseAll()
                                } label: {
                                    HStack(spacing: 4) {
                                        if denoiseBusy {
                                            ProgressView().scaleEffect(0.72)
                                        } else {
                                            Image(systemName: "waveform.badge.magnifyingglass")
                                                .font(.system(size: 12))
                                                .foregroundStyle(palette.accent)
                                        }
                                        Text("降噪")
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(palette.textPrimary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(palette.bgInset, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(denoiseBusy || asrBusy)
                            }
                        }
                    }
                }
            }

            // Playback Timeline + Annotation Dots
            if !clip.segments.isEmpty && !engine.isRecording {
                let safeMax = Double(max(1000, storedTotalMs))
                VStack(spacing: 4) {
                    HStack(spacing: 10) {
                        Button {
                            engine.togglePlayback()
                        } label: {
                            Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(palette.onAccent)
                                .frame(width: 34, height: 34)
                                .background(palette.accent, in: Circle())
                        }
                        .buttonStyle(.plain)

                        ZStack {
                            Slider(
                                value: Binding(
                                    get: {
                                        sliderDragging ? dragMs : min(max(0.0, Double(engine.globalPositionMs)), safeMax)
                                    },
                                    set: { nextVal in
                                        sliderDragging = true
                                        dragMs = nextVal
                                    }
                                ),
                                in: 0.0...safeMax,
                                onEditingChanged: { editing in
                                    if !editing {
                                        let target = Int64(dragMs.rounded())
                                        sliderDragging = false
                                        engine.seekToGlobal(ms: target, autoPlay: engine.isPlaying)
                                    }
                                }
                            )

                            if !clip.annotations.isEmpty {
                                GeometryReader { geo in
                                    let w = max(1, geo.size.width - 16)
                                    ForEach(clip.annotations) { ann in
                                        let frac = min(1.0, max(0.0, Double(ann.timestampMs) / safeMax))
                                        Circle()
                                            .fill(palette.amber)
                                            .frame(width: 6, height: 6)
                                            .position(x: 8 + CGFloat(frac) * w, y: geo.size.height * 0.5)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .frame(height: 16)
                            }
                        }

                        Button {
                            engine.cycleRate()
                        } label: {
                            Text(String(format: "%gx", playbackRates[engine.rateIndex]))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.textPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(palette.bgSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    HStack {
                        Text(formatAudioDurationMs(sliderDragging ? Int64(dragMs) : engine.globalPositionMs))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        Text(formatAudioDurationMs(storedTotalMs))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.textMuted)
                    }
                    .padding(.leading, 44)
                }
                .padding(10)
                .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm))
            }

            // Timestamped Annotations
            if !clip.annotations.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("时间点批注 (\(clip.annotations.count))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.textSecondary)

                    ForEach(clip.annotations) { ann in
                        HStack(spacing: 8) {
                            Button {
                                if !engine.isRecording && !clip.segments.isEmpty {
                                    engine.seekToGlobal(ms: ann.timestampMs, autoPlay: true)
                                }
                            } label: {
                                Text(formatAudioDurationMs(ann.timestampMs))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(palette.amber)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(palette.amber.opacity(0.15), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Text(ann.text)
                                .font(.system(size: 14))
                                .foregroundStyle(palette.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if !engine.isRecording && !clip.segments.isEmpty {
                                        engine.seekToGlobal(ms: ann.timestampMs, autoPlay: true)
                                    }
                                }

                            if !readOnly {
                                Button {
                                    editingAnnotation = ann
                                    annotationTsMs = ann.timestampMs
                                    annotationText = ann.text
                                    showAnnotationPrompt = true
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.textMuted)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    var updated = clip
                                    updated.annotations.removeAll { $0.id == ann.id }
                                    onUpdateClip(updated, true)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.textMuted)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs))
                    }
                }
            }

            // Transcript & Translation
            if !clip.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("转写内容")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        Button("复制") {
                            UIPasteboard.general.string = clip.transcript
                            onToast("已复制")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.accent)
                    }

                    if readOnly {
                        Text(clip.transcript)
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textPrimary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs))
                    } else {
                        TextEditor(text: Binding(
                            get: { clip.transcript },
                            set: { nextTx in
                                if nextTx != clip.transcript {
                                    var updated = clip
                                    updated.transcript = nextTx
                                    onUpdateClip(updated, false)
                                }
                            }
                        ))
                        .font(.system(size: 14))
                        .frame(minHeight: compact ? 64 : 92, maxHeight: compact ? 140 : 220)
                        .padding(6)
                        .scrollContentBackground(.hidden)
                        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs))
                    }

                    if !distinctSpeakers.isEmpty && !compact {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                let speakerTabs: [(String, String)] = [("all", "全部")] + distinctSpeakers.map { ($0, $0) }
                                ForEach(speakerTabs, id: \.0) { key, label in
                                    let active = (selectedSpeakerFilter == key)
                                    Button {
                                        selectedSpeakerFilter = key
                                    } label: {
                                        Text(label)
                                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                                            .foregroundStyle(active ? palette.onAccent : palette.textSecondary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(active ? palette.accent : palette.bgInset, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if (!filteredTranscriptSegments.isEmpty && (clip.transcriptSegments.count > 1 || !distinctSpeakers.isEmpty)) && !compact {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(Array(filteredTranscriptSegments.prefix(32))) { ts in
                                    Button {
                                        if !engine.isRecording {
                                            engine.seekToGlobal(ms: ts.startMs, autoPlay: true)
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            if !ts.speaker.isEmpty {
                                                Text(ts.speaker)
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(palette.accent)
                                            }
                                            Text("\(formatAudioDurationMs(ts.startMs)) \(String(ts.text.prefix(12)))")
                                                .font(.system(size: 11))
                                                .foregroundStyle(palette.textSecondary)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(palette.bgInset, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if !readOnly {
                        HStack(spacing: 8) {
                            PillSegmentedControl(
                                options: supportedTranslateLangs,
                                selectedKey: targetLang
                            ) { nextLang in
                                targetLang = nextLang
                            }

                            Button {
                                runTranslateTranscript(lang: targetLang)
                            } label: {
                                if translateBusy {
                                    ProgressView().scaleEffect(0.75)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                } else {
                                    Text("翻译")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(palette.accentSoft, in: Capsule())
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(translateBusy)
                        }
                    }

                    if let tr = clip.translation, !tr.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let langLabel = supportedTranslateLangs.first(where: { $0.key == tr.targetLang })?.label ?? tr.targetLang
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("译文 · \(langLabel)")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                Spacer()
                                Button("复制") {
                                    UIPasteboard.general.string = tr.text
                                    onToast("已复制译文")
                                }
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.accent)
                            }
                            Text(tr.text)
                                .font(.system(size: 14))
                                .foregroundStyle(palette.textPrimary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs))
                    }
                }
            }
        }
        .padding(compact ? 12 : 16)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(engine.isRecording ? palette.danger.opacity(0.5) : palette.border, lineWidth: 1)
        )
        .onAppear {
            engine.latestClip = clip
            engine.onUpdateClipCallback = onUpdateClip
            engine.onToastCallback = onToast
            engine.bind(segments: clip.segments, vault: vault)
            engine.onSegmentAutoRotated = { data, durMs in
                persistRecordedChunk(data: data, durationMs: durMs)
            }
            if !readOnly, let recorderRegistry {
                let eng = engine
                let tok = registryToken
                recorderRegistry.register(
                    id: tok,
                    onFinalize: { _ = eng.finalizeActiveRecordingToVault() },
                    onCancel: { eng.cancelRecorderAndDeleteTemp() }
                )
            }
            if let tr = clip.translation, !tr.targetLang.isEmpty {
                targetLang = tr.targetLang
            }
            if autoStartRecord && !autoStartedOnce && !readOnly && clip.segments.isEmpty {
                autoStartedOnce = true
                requestAndStartRecording()
            }
        }
        .onChange(of: clip) { nextClip in
            engine.latestClip = nextClip
            engine.onUpdateClipCallback = onUpdateClip
            engine.onToastCallback = onToast
            engine.bind(segments: nextClip.segments, vault: vault)
        }
        .onDisappear {
            recorderRegistry?.unregister(id: registryToken)
            if !readOnly && engine.isRecording {
                _ = engine.finalizeActiveRecordingToVault()
            }
            engine.cleanupAll()
        }
        .fileImporter(
            isPresented: $showAudioImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { res in
            if case .success(let urls) = res, let first = urls.first {
                importAudioFile(url: first)
            }
        }
        .alert("批注 · \(formatAudioDurationMs(annotationTsMs))", isPresented: $showAnnotationPrompt) {
            TextField("输入时间点批注…", text: $annotationText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                saveAnnotationDraft()
            }
        }
        .background(
            OfflineTranslationRunnerBridge(job: $offlineTranslationJob) { finishedJob, outcome in
                let elapsedMs = max(0, Int((DispatchTime.now().uptimeNanoseconds - finishedJob.startedNs) / 1_000_000))
                translateBusy = false
                switch outcome {
                case .success(let translated):
                    DiagLogger.shared.record(domain: "voice", code: "OK_OFFLINE", stage: "translate", ok: !translated.isEmpty, durationMs: elapsedMs)
                    if !translated.isEmpty {
                        var updated = clip
                        updated.translation = VoiceTranslation(targetLang: finishedJob.targetLangCode, text: translated)
                        onUpdateClip(updated, true)
                    } else {
                        onToast("翻译失败")
                    }
                case .failure:
                    DiagLogger.shared.record(domain: "voice", code: "OFFLINE_TRANSLATE_ERR", stage: "translate", ok: false, durationMs: elapsedMs)
                    onToast("翻译失败")
                }
            }
        )
    }

    private var headerTitle: String {
        if engine.isRecording {
            return engine.isRecordPaused
                ? "录音已暂停 · \(formatAudioDurationMs(displayTotalMs))"
                : "录音中 · \(formatAudioDurationMs(displayTotalMs))"
        }
        if compact && !clip.title.isEmpty {
            return clip.title
        }
        return "语音记录"
    }

    private func requestAndStartRecording() {
        requestMicrophoneAccess { granted in
            if granted {
                if !engine.startRecordingChunk() {
                    onToast("无法启动录音")
                }
            } else {
                onToast("请在系统设置开启麦克风权限")
            }
        }
    }

    private func persistRecordedChunk(data: Data, durationMs: Int64) {
        guard !data.isEmpty,
              let saved = try? vault.saveAsset(rawBytes: data, mime: "audio/mp4", transcodeIfNeeded: false) else {
            onToast("保存录音失败")
            return
        }
        var updated = engine.latestClip
        updated.segments.append(
            VoiceSegment(
                assetId: saved.assetId,
                mime: saved.mime,
                durationMs: max(500, durationMs),
                createdAt: NoteCodec.utcNowIso()
            )
        )
        updated.durationMs = updated.segments.reduce(Int64(0)) { $0 + $1.durationMs }
        engine.latestClip = updated
        onUpdateClip(updated, true)
    }

    private func importAudioFile(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let bytes = try? Data(contentsOf: url), !bytes.isEmpty else {
            onToast("读取音频失败")
            return
        }
        guard bytes.count <= VoiceClient.maxAudioUploadBytes else {
            onToast("音频过大")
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
        guard let saved = try? vault.saveAsset(rawBytes: bytes, mime: mime, transcodeIfNeeded: false) else {
            onToast("导入音频失败")
            return
        }
        var updated = clip
        updated.segments.append(
            VoiceSegment(
                assetId: saved.assetId,
                mime: saved.mime,
                durationMs: durMs,
                createdAt: NoteCodec.utcNowIso()
            )
        )
        updated.durationMs = updated.segments.reduce(Int64(0)) { $0 + $1.durationMs }
        onUpdateClip(updated, true)
        onToast("已导入音频")
    }

    private func openAddAnnotation() {
        editingAnnotation = nil
        annotationTsMs = engine.isRecording
            ? (storedTotalMs + engine.currentChunkElapsedMs)
            : engine.globalPositionMs
        annotationText = ""
        showAnnotationPrompt = true
    }

    private func saveAnnotationDraft() {
        let clean = annotationText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var updated = clip
        if let existing = editingAnnotation,
           let idx = updated.annotations.firstIndex(where: { $0.id == existing.id }) {
            updated.annotations[idx].text = clean
        } else {
            updated.annotations.append(
                VoiceAnnotation(
                    id: "ann-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10))",
                    timestampMs: annotationTsMs,
                    text: clean,
                    createdAt: NoteCodec.utcNowIso()
                )
            )
        }
        updated.annotations.sort { $0.timestampMs < $1.timestampMs }
        onUpdateClip(updated, true)
    }

    private func runDenoiseAll() {
        guard !clip.segments.isEmpty, !denoiseBusy, !asrBusy else { return }
        engine.stopPlayback()
        denoiseBusy = true
        let segsSnapshot = clip.segments
        let v = vault
        Task {
            var newSegments: [VoiceSegment] = []
            var denoisedAny = false

            for seg in segsSnapshot {
                guard let (rawBytes, storedMime) = try? v.getAssetBytes(assetId: seg.assetId), !rawBytes.isEmpty else {
                    newSegments.append(seg)
                    continue
                }
                let lowMime = (storedMime.isEmpty ? seg.mime : storedMime).lowercased()
                let ext: String = {
                    if lowMime.contains("wav") { return "wav" }
                    if lowMime.contains("mpeg") || lowMime.contains("mp3") { return "mp3" }
                    if lowMime.contains("aac") { return "aac" }
                    if lowMime.contains("ogg") { return "ogg" }
                    return "m4a"
                }()
                if let cleanWav = try? OfflineVoicePlusEngine.denoiseAudioData(rawBytes, fileExtension: ext),
                   !cleanWav.isEmpty,
                   let saved = try? v.saveAsset(rawBytes: cleanWav, mime: "audio/wav", transcodeIfNeeded: false) {
                    newSegments.append(
                        VoiceSegment(
                            assetId: saved.assetId,
                            mime: "audio/wav",
                            durationMs: seg.durationMs,
                            createdAt: seg.createdAt
                        )
                    )
                    denoisedAny = true
                } else {
                    newSegments.append(seg)
                }
            }

            await MainActor.run {
                denoiseBusy = false
                if denoisedAny {
                    var updated = clip
                    updated.segments = newSegments
                    updated.durationMs = newSegments.reduce(Int64(0)) { $0 + $1.durationMs }
                    onUpdateClip(updated, true)
                    onToast("已降噪")
                } else {
                    onToast("降噪失败")
                }
            }
        }
    }

    private func runTranscribeAll() {
        guard !clip.segments.isEmpty, !asrBusy else { return }
        if let blockedMsg = voiceRelayBlockedMessage(config: voiceConfig, customUnsetMessage: "请先在设置中配置语音服务") {
            DiagLogger.shared.record(domain: "voice", code: "RELAY_GATE", stage: "transcribe", ok: false, detail: blockedMsg)
            onToast(blockedMsg)
            return
        }
        asrBusy = true
        let segsSnapshot = clip.segments
        let cfg = voiceConfig
        let chosenLang = asrLang
        let v = vault
        let startNs = DispatchTime.now().uptimeNanoseconds
        Task {
            var texts: [String] = []
            var timed: [TranscriptSegment] = []
            var allMonoSamples: [Float] = []
            var cumMs: Int64 = 0
            var lastErr = ""

            for (idx, seg) in segsSnapshot.enumerated() {
                await MainActor.run {
                    asrProgressText = segsSnapshot.count > 1 ? "转写中 (\(idx + 1)/\(segsSnapshot.count))…" : "转写中…"
                }
                guard let (bytes, mime) = try? v.getAssetBytes(assetId: seg.assetId) else {
                    lastErr = "读取录音失败"
                    cumMs += seg.durationMs
                    continue
                }
                let effMime = mime.isEmpty ? seg.mime : mime
                let ext: String = {
                    let low = effMime.lowercased()
                    if low.contains("wav") { return "wav" }
                    if low.contains("mpeg") || low.contains("mp3") { return "mp3" }
                    if low.contains("aac") { return "aac" }
                    return "m4a"
                }()
                if segsSnapshot.count > 1,
                   let segSamples = try? OfflineVoicePlusEngine.decodeAudioDataToMono16k(bytes, fileExtension: ext) {
                    allMonoSamples.append(contentsOf: segSamples)
                }
                let res = await VoiceClient.transcribeBytes(
                    audioBytes: bytes,
                    mime: effMime,
                    config: cfg,
                    lang: chosenLang,
                    diarize: segsSnapshot.count == 1
                )
                if res.ok {
                    if !res.text.isEmpty { texts.append(res.text) }
                    for ts in res.segments {
                        timed.append(
                            TranscriptSegment(
                                startMs: cumMs + ts.startMs,
                                endMs: cumMs + ts.endMs,
                                text: ts.text,
                                speaker: ts.speaker
                            )
                        )
                    }
                } else if !res.error.isEmpty {
                    lastErr = res.error
                }
                let step = seg.durationMs > 0 ? seg.durationMs : Int64((res.durationSec * 1000.0).rounded())
                cumMs += max(0, step)
            }

            if segsSnapshot.count > 1 && !timed.isEmpty && !allMonoSamples.isEmpty {
                timed = OfflineVoicePlusEngine.assignSpeakersToSegments(
                    segments: timed,
                    samples: allMonoSamples,
                    sampleRate: OfflineVoicePlusEngine.targetSampleRate
                )
                texts = [OfflineVoicePlusEngine.formatTranscriptWithSpeakers(timed, fallbackText: texts.joined(separator: "\n"))]
            }

            let elapsedMs = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(
                domain: "voice",
                code: texts.isEmpty ? "EMPTY_OR_ERR" : "OK",
                stage: "transcribe",
                ok: !texts.isEmpty,
                durationMs: elapsedMs,
                detail: texts.isEmpty ? lastErr : ""
            )

            await MainActor.run {
                asrBusy = false
                asrProgressText = ""
                selectedSpeakerFilter = "all"
                if !texts.isEmpty {
                    var updated = clip
                    updated.transcript = texts.joined(separator: "\n")
                    updated.transcriptSegments = timed
                    onUpdateClip(updated, true)
                    onToast("已完成语音转文字")
                } else {
                    onToast(lastErr.isEmpty ? "未识别到语音内容" : lastErr)
                }
            }
        }
    }

    private func runTranslateTranscript(lang: String) {
        let src = clip.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty, !translateBusy else { return }
        if RelayGate.normalizeMode(voiceConfig.mode) == RelayGate.modeOffline {
            #if canImport(Translation) && compiler(>=6.0)
            if #available(iOS 18.0, macOS 15.0, *) {
                guard let pair = OfflineAiEngine.shared.resolveTranslationLanguages(for: src, targetLang: lang) else {
                    var updated = clip
                    updated.translation = VoiceTranslation(targetLang: lang, text: src)
                    onUpdateClip(updated, true)
                    return
                }
                translateBusy = true
                offlineTranslationJob = OfflineTranslationJob(
                    id: UUID(),
                    sourceText: src,
                    sourceLangCode: pair.source,
                    targetLangCode: pair.target,
                    startedNs: DispatchTime.now().uptimeNanoseconds
                )
                return
            }
            #endif
            DiagLogger.shared.record(domain: "voice", code: "OS_UNSUPPORTED", stage: "translate", ok: false)
            onToast("当前系统版本暂不支持离线翻译")
            return
        }
        if let blockedMsg = voiceRelayBlockedMessage(config: voiceConfig, customUnsetMessage: "请先在设置中配置翻译服务") {
            DiagLogger.shared.record(domain: "voice", code: "RELAY_GATE", stage: "translate", ok: false, detail: blockedMsg)
            onToast(blockedMsg)
            return
        }
        translateBusy = true
        let cfg = voiceConfig
        let startNs = DispatchTime.now().uptimeNanoseconds
        Task {
            let res = await VoiceClient.translateText(text: src, targetLang: lang, sourceLang: "auto", config: cfg)
            let elapsedMs = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(
                domain: "voice",
                code: res.ok ? "OK" : (res.code.isEmpty ? "ERR" : res.code),
                stage: "translate",
                ok: res.ok,
                durationMs: elapsedMs,
                detail: res.ok ? "" : res.error
            )
            await MainActor.run {
                translateBusy = false
                if res.ok && !res.text.isEmpty {
                    var updated = clip
                    updated.translation = VoiceTranslation(targetLang: lang, text: res.text)
                    onUpdateClip(updated, true)
                } else {
                    onToast(res.error.isEmpty ? "翻译失败" : res.error)
                }
            }
        }
    }
}

struct VoiceNotePickerSheetView: View {
    let vault: VaultManager
    let onPickClip: (VoiceClipData) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @State private var summaries: [NoteSummary] = []

    var body: some View {
        NavigationStack {
            Group {
                if summaries.isEmpty {
                    VStack {
                        Spacer()
                        Text("暂无语音笔记")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                        Spacer()
                    }
                } else {
                    List(summaries) { item in
                        Button {
                            if let full = try? vault.getNote(noteId: item.id) {
                                var parsed = parseVoiceNoteContent(full.content)
                                parsed.id = "vc-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10))"
                                parsed.title = full.title.isEmpty ? "语音片段" : full.title
                                onPickClip(parsed)
                                dismiss()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title.isEmpty ? "未命名语音笔记" : item.title)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                if !item.excerpt.isEmpty {
                                    Text(item.excerpt)
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("插入语音笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                summaries = (try? vault.listNotes(trashed: false, type: "voice")) ?? []
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct TranslateTextSheetView: View {
    let initialText: String
    let voiceConfig: VoiceConfig
    var primaryActionTitle: String? = nil
    var onPrimaryAction: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var sourceText: String
    @State private var targetLang: String = "en"
    @State private var translatedText: String = ""
    @State private var busy: Bool = false
    @State private var errorText: String = ""
    @State private var offlineTranslationJob: OfflineTranslationJob?

    init(
        initialText: String,
        voiceConfig: VoiceConfig,
        primaryActionTitle: String? = nil,
        onPrimaryAction: ((String) -> Void)? = nil
    ) {
        self.initialText = initialText
        self.voiceConfig = voiceConfig
        self.primaryActionTitle = primaryActionTitle
        self.onPrimaryAction = onPrimaryAction
        self._sourceText = State(initialValue: initialText)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        PillSegmentedControl(
                            options: supportedTranslateLangs,
                            selectedKey: targetLang
                        ) { nextLang in
                            targetLang = nextLang
                            if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                runTranslate(lang: nextLang)
                            }
                        }

                        Button {
                            runTranslate(lang: targetLang)
                        } label: {
                            if busy {
                                ProgressView().scaleEffect(0.8)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                            } else {
                                Text("翻译")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.onAccent)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(palette.accent, in: Capsule())
                            }
                        }
                        .disabled(busy || sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    TextEditor(text: $sourceText)
                        .font(.system(size: 15))
                        .frame(minHeight: 110, maxHeight: 180)
                        .padding(8)
                        .scrollContentBackground(.hidden)
                        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                        .overlay(
                            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                                .strokeBorder(palette.border, lineWidth: 1)
                        )

                    if !errorText.isEmpty {
                        Text(errorText)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.danger)
                    }

                    if !translatedText.isEmpty {
                        TextEditor(text: $translatedText)
                            .font(.system(size: 15))
                            .frame(minHeight: 110, maxHeight: 200)
                            .padding(8)
                            .scrollContentBackground(.hidden)
                            .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                            .overlay(
                                RoundedRectangle(cornerRadius: RunNoteRadii.card)
                                    .strokeBorder(palette.accent.opacity(0.45), lineWidth: 1)
                            )

                        HStack(spacing: 10) {
                            Button {
                                UIPasteboard.general.string = translatedText
                                dismiss()
                            } label: {
                                Text("复制")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(palette.bgSurface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                            }

                            if let primaryActionTitle, let onPrimaryAction {
                                Button {
                                    onPrimaryAction(translatedText.trimmingCharacters(in: .whitespacesAndNewlines))
                                    dismiss()
                                } label: {
                                    Text(primaryActionTitle)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(palette.onAccent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(palette.accent, in: Capsule())
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("翻译")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .background(
                OfflineTranslationRunnerBridge(job: $offlineTranslationJob) { finishedJob, outcome in
                    let elapsedMs = max(0, Int((DispatchTime.now().uptimeNanoseconds - finishedJob.startedNs) / 1_000_000))
                    busy = false
                    switch outcome {
                    case .success(let translated):
                        DiagLogger.shared.record(domain: "voice", code: "OK_OFFLINE", stage: "translate_sheet", ok: !translated.isEmpty, durationMs: elapsedMs)
                        if !translated.isEmpty {
                            translatedText = translated
                        } else {
                            errorText = "翻译失败"
                        }
                    case .failure:
                        DiagLogger.shared.record(domain: "voice", code: "OFFLINE_TRANSLATE_ERR", stage: "translate_sheet", ok: false, durationMs: elapsedMs)
                        errorText = "翻译失败"
                    }
                }
            )
        }
        .presentationDetents([.medium, .large])
    }

    private func runTranslate(lang: String) {
        let clean = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !busy else { return }
        if RelayGate.normalizeMode(voiceConfig.mode) == RelayGate.modeOffline {
            errorText = ""
            #if canImport(Translation) && compiler(>=6.0)
            if #available(iOS 18.0, macOS 15.0, *) {
                guard let pair = OfflineAiEngine.shared.resolveTranslationLanguages(for: clean, targetLang: lang) else {
                    translatedText = clean
                    return
                }
                busy = true
                offlineTranslationJob = OfflineTranslationJob(
                    id: UUID(),
                    sourceText: clean,
                    sourceLangCode: pair.source,
                    targetLangCode: pair.target,
                    startedNs: DispatchTime.now().uptimeNanoseconds
                )
                return
            }
            #endif
            DiagLogger.shared.record(domain: "voice", code: "OS_UNSUPPORTED", stage: "translate_sheet", ok: false)
            errorText = "当前系统版本暂不支持离线翻译"
            return
        }
        if let blockedMsg = voiceRelayBlockedMessage(config: voiceConfig, customUnsetMessage: "请先在设置中配置翻译服务") {
            DiagLogger.shared.record(domain: "voice", code: "RELAY_GATE", stage: "translate_sheet", ok: false, detail: blockedMsg)
            errorText = blockedMsg
            return
        }
        busy = true
        errorText = ""
        let cfg = voiceConfig
        let startNs = DispatchTime.now().uptimeNanoseconds
        Task {
            let res = await VoiceClient.translateText(text: clean, targetLang: lang, sourceLang: "auto", config: cfg)
            let elapsedMs = max(0, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            DiagLogger.shared.record(
                domain: "voice",
                code: res.ok ? "OK" : (res.code.isEmpty ? "ERR" : res.code),
                stage: "translate_sheet",
                ok: res.ok,
                durationMs: elapsedMs,
                detail: res.ok ? "" : res.error
            )
            await MainActor.run {
                busy = false
                if res.ok && !res.text.isEmpty {
                    translatedText = res.text
                } else {
                    errorText = res.error.isEmpty ? "翻译失败" : res.error
                }
            }
        }
    }
}
