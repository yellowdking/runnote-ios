import AVFoundation
import AVKit
import PhotosUI
import RunNoteCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

public enum VideoAttachmentHelper {
    public static let maxVideoBytes: Int = 150 * 1024 * 1024

    public static func normalizeVideoMimeAndExt(url: URL) -> (mime: String, ext: String, fileName: String) {
        let rawExt = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawName = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext: String
        let mime: String
        switch rawExt {
        case "mov":
            ext = "mov"
            mime = "video/quicktime"
        case "m4v":
            ext = "m4v"
            mime = "video/x-m4v"
        default:
            ext = "mp4"
            mime = "video/mp4"
        }
        let finalName: String
        if rawName.isEmpty {
            finalName = "视频.\(ext)"
        } else if rawExt.isEmpty {
            finalName = "\(rawName).\(ext)"
        } else {
            finalName = rawName
        }
        return (mime, ext, finalName)
    }

    public static func fileExtension(forMime mime: String, fileName: String) -> String {
        let fnExt = (fileName as NSString).pathExtension.lowercased()
        if fnExt == "mov" || fnExt == "m4v" || fnExt == "mp4" {
            return fnExt
        }
        let low = mime.lowercased()
        if low.contains("quicktime") { return "mov" }
        if low.contains("m4v") { return "m4v" }
        return "mp4"
    }

    public static func extractPosterAndDuration(from url: URL) async -> (posterJpeg: Data?, durationMs: Int64) {
        let asset = AVURLAsset(url: url)
        var durSec: Double = 0.0
        if let cmDur = try? await asset.load(.duration) {
            let s = CMTimeGetSeconds(cmDur)
            if s.isFinite && s > 0 { durSec = s }
        } else {
            let s = CMTimeGetSeconds(asset.duration)
            if s.isFinite && s > 0 { durSec = s }
        }
        let durationMs = Int64((durSec * 1000.0).rounded())

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        let probeSec = durSec > 1.0 ? min(0.5, durSec * 0.25) : 0.0
        let probeTimes = [
            CMTime(seconds: probeSec, preferredTimescale: 600),
            .zero,
        ]
        for t in probeTimes {
            if let cgImg = try? generator.copyCGImage(at: t, actualTime: nil) {
                let uiImg = UIImage(cgImage: cgImg)
                if let jpeg = uiImg.jpegData(compressionQuality: 0.82), !jpeg.isEmpty {
                    return (jpeg, durationMs)
                }
            }
        }
        return (nil, durationMs)
    }

    public static func extractSubtitles(
        videoData: Data,
        fileExtension: String
    ) async throws -> (transcript: String, segments: [TranscriptSegment]) {
        let res = try await OfflineAiEngine.shared.transcribeAudioData(
            videoData,
            fileExtension: fileExtension,
            language: "auto",
            diarize: true
        )
        let hasMultiSpeaker = Set(res.segments.map(\.speaker).filter { !$0.isEmpty }).count >= 2
        let formatted: String
        if hasMultiSpeaker {
            formatted = OfflineVoicePlusEngine.formatTranscriptWithSpeakers(res.segments)
        } else {
            formatted = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (formatted, res.segments)
    }
}

public struct InlineVideoAttachmentCard: View {
    public let video: VideoAttachmentItem
    public let vault: VaultManager
    public var readOnly: Bool = false
    public var onUpdateVideo: ((VideoAttachmentItem) -> Void)? = nil
    public var onRemoveVideo: (() -> Void)? = nil
    public var onToast: ((String) -> Void)? = nil

    @Environment(\.runPalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var posterImage: UIImage?
    @State private var showPlayerSheet: Bool = false
    @State private var initialSeekMs: Int64?
    @State private var subtitleBusy: Bool = false
    @State private var shareVideoItem: ActivityShareItem?

    public init(
        video: VideoAttachmentItem,
        vault: VaultManager,
        readOnly: Bool = false,
        onUpdateVideo: ((VideoAttachmentItem) -> Void)? = nil,
        onRemoveVideo: (() -> Void)? = nil,
        onToast: ((String) -> Void)? = nil
    ) {
        self.video = video
        self.vault = vault
        self.readOnly = readOnly
        self.onUpdateVideo = onUpdateVideo
        self.onRemoveVideo = onRemoveVideo
        self.onToast = onToast
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Keyframe Poster Stage
            Button {
                initialSeekMs = nil
                showPlayerSheet = true
            } label: {
                ZStack {
                    let isRegular = horizontalSizeClass == .regular
                    if let posterImage {
                        Image(uiImage: posterImage)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity)
                            .frame(height: isRegular ? 280 : 186)
                            .clipped()
                    } else {
                        Rectangle()
                            .fill(palette.bgInset)
                            .frame(maxWidth: .infinity)
                            .frame(height: isRegular ? 220 : 156)
                    }

                    Color.black.opacity(0.18)

                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.white.opacity(0.94))
                        .shadow(color: .black.opacity(0.28), radius: 6, y: 2)

                    VStack {
                        HStack {
                            Text("视频")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.52), in: Capsule())
                            Spacer()
                            if video.durationMs > 0 {
                                Text(formatAudioDurationMs(video.durationMs))
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.black.opacity(0.52), in: Capsule())
                            }
                        }
                        Spacer()
                    }
                    .padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            // File Info + Minimalist Actions
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(video.fileName.isEmpty ? "视频" : video.fileName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    let sz = OfficeCodec.formatDocSize(video.sizeBytes)
                    if !sz.isEmpty {
                        Text(sz)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                    }
                }

                Spacer(minLength: 4)

                if !readOnly, onUpdateVideo != nil {
                    Button {
                        initialSeekMs = nil
                        showPlayerSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bookmark")
                                .font(.system(size: 11, weight: .semibold))
                            Text("打点")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.bgInset, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        runExtractSubtitles()
                    } label: {
                        HStack(spacing: 4) {
                            if subtitleBusy {
                                ProgressView()
                                    .scaleEffect(0.68)
                                    .frame(width: 12, height: 12)
                            } else {
                                Image(systemName: "captions.bubble")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text("提取字幕")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(subtitleBusy)
                }

                Button {
                    exportVideoAsset()
                } label: {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .frame(width: 28, height: 28)
                        .background(palette.bgInset, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("导出视频")

                if !readOnly, let onRemoveVideo {
                    Button(action: onRemoveVideo) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.textMuted)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Seekable Timestamp Markers
            if !video.markers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(video.markers) { marker in
                            Button {
                                initialSeekMs = marker.timeMs
                                showPlayerSheet = true
                            } label: {
                                HStack(spacing: 4) {
                                    Text(formatAudioDurationMs(marker.timeMs))
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(palette.accent)
                                    if !marker.text.isEmpty {
                                        Text(marker.text)
                                            .font(.system(size: 12))
                                            .foregroundStyle(palette.textPrimary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(palette.bgInset, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // Extracted Subtitles Preview
            let cleanTx = video.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTx.isEmpty {
                Text(cleanTx)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(4)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.bgInset, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(12)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
        .task(id: video.posterAssetId) {
            guard !video.posterAssetId.isEmpty else {
                posterImage = nil
                return
            }
            let v = vault
            let pid = video.posterAssetId
            posterImage = await Task.detached(priority: .utility) {
                guard let (bytes, _) = try? v.getAssetBytes(assetId: pid) else { return nil }
                return downsampledUIImage(from: bytes, maxPixelSize: 960)
            }.value
        }
        .sheet(item: $shareVideoItem) { item in
            ActivityShareSheet(items: item.items)
        }
        .sheet(isPresented: $showPlayerSheet) {
            VideoAttachmentPlayerSheet(
                video: video,
                vault: vault,
                readOnly: readOnly || onUpdateVideo == nil,
                initialSeekMs: initialSeekMs,
                onUpdateVideo: { updated in
                    onUpdateVideo?(updated)
                },
                onToast: onToast
            )
            .environment(\.runPalette, palette)
        }
    }

    private func exportVideoAsset() {
        let v = vault
        let curVideo = video
        Task {
            guard let (rawBytes, storedMime) = try? v.getAssetBytes(assetId: curVideo.assetId), !rawBytes.isEmpty else {
                await MainActor.run { onToast?("读取视频失败") }
                return
            }
            let ext = VideoAttachmentHelper.fileExtension(
                forMime: curVideo.mime.isEmpty ? storedMime : curVideo.mime,
                fileName: curVideo.fileName
            )
            let base = AppViewModel.sanitizeExportFilename(curVideo.fileName, fallback: "视频.\(ext)")
            let hasExt = (base as NSString).pathExtension.lowercased() == ext.lowercased()
            let finalName = hasExt ? base : "\(base).\(ext)"
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("runnote_doc_share", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            let outURL = tmpDir.appendingPathComponent(finalName)
            do {
                try rawBytes.write(to: outURL, options: .atomic)
                await MainActor.run {
                    shareVideoItem = ActivityShareItem(items: [outURL])
                }
            } catch {
                await MainActor.run { onToast?("导出视频失败") }
            }
        }
    }

    private func runExtractSubtitles() {
        guard !subtitleBusy else { return }
        subtitleBusy = true
        let v = vault
        let curVideo = video
        Task {
            guard let (rawBytes, storedMime) = try? v.getAssetBytes(assetId: curVideo.assetId), !rawBytes.isEmpty else {
                await MainActor.run {
                    subtitleBusy = false
                    onToast?("读取视频失败")
                }
                return
            }
            let ext = VideoAttachmentHelper.fileExtension(
                forMime: curVideo.mime.isEmpty ? storedMime : curVideo.mime,
                fileName: curVideo.fileName
            )
            do {
                let extracted = try await VideoAttachmentHelper.extractSubtitles(videoData: rawBytes, fileExtension: ext)
                await MainActor.run {
                    subtitleBusy = false
                    var updated = curVideo
                    updated.transcript = extracted.transcript
                    updated.segments = extracted.segments
                    onUpdateVideo?(updated)
                    onToast?(extracted.transcript.isEmpty ? "未识别到字幕" : "已提取字幕")
                }
            } catch {
                await MainActor.run {
                    subtitleBusy = false
                    onToast?("提取字幕失败")
                }
            }
        }
    }
}

private struct VideoAttachmentPlayerSheet: View {
    @State var video: VideoAttachmentItem
    let vault: VaultManager
    let readOnly: Bool
    let initialSeekMs: Int64?
    let onUpdateVideo: (VideoAttachmentItem) -> Void
    let onToast: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var player: AVPlayer?
    @State private var tempVideoURL: URL?
    @State private var markerDraft: String = ""
    @State private var subtitleBusy: Bool = false
    @State private var loadError: String = ""
    @State private var shareVideoItem: ActivityShareItem?

    var body: some View {
        let isRegular = horizontalSizeClass == .regular
        NavigationStack {
            VStack(spacing: 12) {
                if let player {
                    VideoPlayer(player: player)
                        .frame(height: isRegular ? 380 : 236)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal, 16)
                } else if !loadError.isEmpty {
                    VStack {
                        Spacer()
                        Text(loadError)
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                        Spacer()
                    }
                    .frame(height: 200)
                } else {
                    ProgressView()
                        .frame(height: 200)
                }

                if !readOnly {
                    HStack(spacing: 8) {
                        TextField("输入打点备注", text: $markerDraft)
                            .textFieldStyle(.plain)
                            .submitLabel(.done)
                            .onSubmit { addMarkerAtCurrentTime() }
                            .modifier(RunInputBoxModifier())

                        Button {
                            addMarkerAtCurrentTime()
                        } label: {
                            Text("+ 打点")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.onAccent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(palette.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            extractSubtitlesInSheet()
                        } label: {
                            HStack(spacing: 4) {
                                if subtitleBusy {
                                    ProgressView().scaleEffect(0.7)
                                }
                                Text("提取字幕")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(palette.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(subtitleBusy)
                    }
                    .padding(.horizontal, 16)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !video.markers.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("打点")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)

                                ForEach(video.markers) { m in
                                    HStack(spacing: 8) {
                                        Button {
                                            seekPlayer(toMs: m.timeMs)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Text(formatAudioDurationMs(m.timeMs))
                                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                                    .foregroundStyle(palette.accent)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .background(palette.accentSoft, in: Capsule())
                                                Text(m.text.isEmpty ? "打点" : m.text)
                                                    .font(.system(size: 14))
                                                    .foregroundStyle(palette.textPrimary)
                                                Spacer()
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        if !readOnly {
                                            Button {
                                                removeMarker(id: m.id)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.system(size: 14))
                                                    .foregroundStyle(palette.textMuted)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(10)
                                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 10))
                                }
                            }
                        }

                        if !video.segments.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("字幕")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)

                                ForEach(Array(video.segments.enumerated()), id: \.offset) { _, seg in
                                    Button {
                                        seekPlayer(toMs: seg.startMs)
                                    } label: {
                                        HStack(alignment: .top, spacing: 8) {
                                            Text(formatAudioDurationMs(seg.startMs))
                                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                                .foregroundStyle(palette.textMuted)
                                                .padding(.top, 2)
                                            if !seg.speaker.isEmpty {
                                                Text(seg.speaker)
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(palette.accent)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(palette.accentSoft, in: Capsule())
                                            }
                                            Text(seg.text)
                                                .font(.system(size: 14))
                                                .foregroundStyle(palette.textPrimary)
                                                .multilineTextAlignment(.leading)
                                            Spacer(minLength: 0)
                                        }
                                        .padding(10)
                                        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 10))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        } else if !video.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("字幕")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                                Text(video.transcript)
                                    .font(.system(size: 14))
                                    .foregroundStyle(palette.textPrimary)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
            .runAdaptiveColumn(maxWidth: 760, isRegular: isRegular)
            .padding(.top, 8)
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle(video.fileName.isEmpty ? "视频" : video.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        exportVideoFromSheet()
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                    }
                    .accessibilityLabel("导出视频")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $shareVideoItem) { item in
                ActivityShareSheet(items: item.items)
            }
            .onAppear {
                loadAndPreparePlayer()
            }
            .onDisappear {
                cleanupTempPlayer()
            }
        }
    }

    private func exportVideoFromSheet() {
        let v = vault
        let cur = video
        Task {
            guard let (rawBytes, storedMime) = try? v.getAssetBytes(assetId: cur.assetId), !rawBytes.isEmpty else {
                await MainActor.run { onToast?("读取视频失败") }
                return
            }
            let ext = VideoAttachmentHelper.fileExtension(
                forMime: cur.mime.isEmpty ? storedMime : cur.mime,
                fileName: cur.fileName
            )
            let base = AppViewModel.sanitizeExportFilename(cur.fileName, fallback: "视频.\(ext)")
            let hasExt = (base as NSString).pathExtension.lowercased() == ext.lowercased()
            let finalName = hasExt ? base : "\(base).\(ext)"
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("runnote_doc_share", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            let outURL = tmpDir.appendingPathComponent(finalName)
            do {
                try rawBytes.write(to: outURL, options: .atomic)
                await MainActor.run {
                    shareVideoItem = ActivityShareItem(items: [outURL])
                }
            } catch {
                await MainActor.run { onToast?("导出视频失败") }
            }
        }
    }

    private func loadAndPreparePlayer() {
        guard player == nil else { return }
        let v = vault
        let cur = video
        let seekMs = initialSeekMs
        Task {
            guard let (rawBytes, storedMime) = try? v.getAssetBytes(assetId: cur.assetId), !rawBytes.isEmpty else {
                await MainActor.run { loadError = "无法读取视频" }
                return
            }
            let ext = VideoAttachmentHelper.fileExtension(
                forMime: cur.mime.isEmpty ? storedMime : cur.mime,
                fileName: cur.fileName
            )
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("rn_vplay_\(UUID().uuidString.lowercased()).\(ext)")
            do {
                try rawBytes.write(to: tmpURL, options: .atomic)
                VaultCrypto.excludeFromCloudBackup(tmpURL)
                await MainActor.run {
                    tempVideoURL = tmpURL
                    let avPlayer = AVPlayer(url: tmpURL)
                    player = avPlayer
                    if let seekMs, seekMs > 0 {
                        let target = CMTime(value: seekMs, timescale: 1000)
                        avPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                    avPlayer.play()
                }
            } catch {
                await MainActor.run { loadError = "无法加载视频" }
            }
        }
    }

    private func cleanupTempPlayer() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let u = tempVideoURL {
            tempVideoURL = nil
            try? FileManager.default.removeItem(at: u)
        }
    }

    private func seekPlayer(toMs ms: Int64) {
        guard let player else { return }
        let t = CMTime(value: max(0, ms), timescale: 1000)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    private func addMarkerAtCurrentTime() {
        let curSec = player?.currentTime().seconds ?? 0
        let curMs = curSec.isFinite ? Int64(max(0.0, (curSec * 1000.0).rounded())) : 0
        let cleanText = markerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        markerDraft = ""
        let label = cleanText.isEmpty ? "打点" : cleanText
        var updated = video
        updated.markers.append(VideoMarker(timeMs: curMs, text: label))
        updated.markers.sort { $0.timeMs < $1.timeMs }
        video = updated
        onUpdateVideo(updated)
    }

    private func removeMarker(id: String) {
        var updated = video
        updated.markers.removeAll { $0.id == id }
        video = updated
        onUpdateVideo(updated)
    }

    private func extractSubtitlesInSheet() {
        guard !subtitleBusy else { return }
        subtitleBusy = true
        let v = vault
        let cur = video
        Task {
            guard let (rawBytes, storedMime) = try? v.getAssetBytes(assetId: cur.assetId), !rawBytes.isEmpty else {
                await MainActor.run {
                    subtitleBusy = false
                    onToast?("读取视频失败")
                }
                return
            }
            let ext = VideoAttachmentHelper.fileExtension(
                forMime: cur.mime.isEmpty ? storedMime : cur.mime,
                fileName: cur.fileName
            )
            do {
                let extracted = try await VideoAttachmentHelper.extractSubtitles(videoData: rawBytes, fileExtension: ext)
                await MainActor.run {
                    subtitleBusy = false
                    var updated = video
                    updated.transcript = extracted.transcript
                    updated.segments = extracted.segments
                    video = updated
                    onUpdateVideo(updated)
                    onToast?(extracted.transcript.isEmpty ? "未识别到字幕" : "已提取字幕")
                }
            } catch {
                await MainActor.run {
                    subtitleBusy = false
                    onToast?("提取字幕失败")
                }
            }
        }
    }
}

public struct AlbumVideoPickerView: UIViewControllerRepresentable {
    public let onPickVideoURL: (URL?) -> Void

    public init(onPickVideoURL: @escaping (URL?) -> Void) {
        self.onPickVideoURL = onPickVideoURL
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPickVideoURL: onPickVideoURL)
    }

    public func makeUIViewController(context: Context) -> PHPickerViewController {
        var cfg = PHPickerConfiguration()
        cfg.filter = .videos
        cfg.selectionLimit = 1
        cfg.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: cfg)
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPickVideoURL: (URL?) -> Void

        init(onPickVideoURL: @escaping (URL?) -> Void) {
            self.onPickVideoURL = onPickVideoURL
        }

        public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider,
                  provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) else {
                onPickVideoURL(nil)
                return
            }
            provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { tempURL, _ in
                guard let tempURL else {
                    Task { @MainActor in self.onPickVideoURL(nil) }
                    return
                }
                let ext = tempURL.pathExtension.isEmpty ? "mp4" : tempURL.pathExtension
                let copied = FileManager.default.temporaryDirectory
                    .appendingPathComponent("rn_vpick_\(UUID().uuidString.lowercased()).\(ext)")
                try? FileManager.default.removeItem(at: copied)
                if (try? FileManager.default.copyItem(at: tempURL, to: copied)) != nil {
                    VaultCrypto.excludeFromCloudBackup(copied)
                    Task { @MainActor in self.onPickVideoURL(copied) }
                } else {
                    Task { @MainActor in self.onPickVideoURL(nil) }
                }
            }
        }
    }
}
