import AVFoundation
import Foundation
import RunNoteCore
import SwiftUI

@MainActor
public final class OfflineTtsPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    public static let shared = OfflineTtsPlayer()
    public static let speedOptions: [Float] = [0.8, 1.0, 1.25, 1.5]

    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var activeNoteId: String = ""
    @Published public private(set) var activeNoteTitle: String = ""
    @Published public private(set) var currentSentence: String = ""
    @Published public private(set) var currentIndex: Int = 0
    @Published public private(set) var totalCount: Int = 0
    @Published public private(set) var speedIndex: Int = 1 // 1.0x default

    public var isActive: Bool {
        isPlaying || isPaused
    }

    public var currentSpeedLabel: String {
        let val = Self.speedOptions[speedIndex % Self.speedOptions.count]
        if abs(val - 1.0) < 0.01 { return "1.0x" }
        if abs(val - 0.8) < 0.01 { return "0.8x" }
        if abs(val - 1.25) < 0.01 { return "1.25x" }
        return "1.5x"
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var queue: [OfflineAiEngine.ReadAloudUtteranceItem] = []
    private var activeUtterance: AVSpeechUtterance?
    private var voiceCache: [String: AVSpeechSynthesisVoice] = [:]

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    @discardableResult
    public func startReading(note: Note) -> Bool {
        let items = OfflineAiEngine.shared.buildReadAloudUtterances(for: note)
        guard !items.isEmpty else {
            return false
        }

        stop()
        queue = items
        activeNoteId = note.id
        let cleanTitle = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        activeNoteTitle = cleanTitle.isEmpty ? "朗读" : cleanTitle
        currentIndex = 0
        totalCount = items.count
        currentSentence = items[0].text

        configureAudioSession()
        enqueueCurrentUtterance()
        isPlaying = true
        isPaused = false
        return true
    }

    public func togglePlayPause() {
        guard isActive else { return }
        if isPlaying {
            if synthesizer.pauseSpeaking(at: .word) {
                isPlaying = false
                isPaused = true
            }
        } else if isPaused {
            configureAudioSession()
            if synthesizer.continueSpeaking() {
                isPlaying = true
                isPaused = false
            } else {
                enqueueCurrentUtterance()
                isPlaying = true
                isPaused = false
            }
        }
    }

    public func cycleSpeed() {
        speedIndex = (speedIndex + 1) % Self.speedOptions.count
        guard isActive, currentIndex < queue.count else { return }
        let wasPlaying = isPlaying
        activeUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        if wasPlaying {
            configureAudioSession()
            enqueueCurrentUtterance()
            isPlaying = true
            isPaused = false
        } else {
            isPlaying = false
            isPaused = true
        }
    }

    public func stop() {
        activeUtterance = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        queue.removeAll()
        isPlaying = false
        isPaused = false
        activeNoteId = ""
        activeNoteTitle = ""
        currentSentence = ""
        currentIndex = 0
        totalCount = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
    }

    private func enqueueCurrentUtterance() {
        guard currentIndex >= 0 && currentIndex < queue.count else {
            stop()
            return
        }
        let item = queue[currentIndex]
        currentSentence = item.text
        let utterance = AVSpeechUtterance(string: item.text)
        utterance.voice = bestOnDeviceVoice(for: item.bcp47Language)
        utterance.rate = mappedSpeechRate(multiplier: Self.speedOptions[speedIndex % Self.speedOptions.count])
        utterance.pitchMultiplier = 1.0
        utterance.postUtteranceDelay = 0.08
        activeUtterance = utterance
        synthesizer.speak(utterance)
    }

    private func mappedSpeechRate(multiplier: Float) -> Float {
        let base = AVSpeechUtteranceDefaultSpeechRate // ~0.5
        if multiplier < 1.0 {
            return max(AVSpeechUtteranceMinimumSpeechRate + 0.05, base * multiplier)
        }
        let span = AVSpeechUtteranceMaximumSpeechRate - base
        let scaled = base + (multiplier - 1.0) * span * 0.48
        return min(AVSpeechUtteranceMaximumSpeechRate - 0.06, max(AVSpeechUtteranceMinimumSpeechRate, scaled))
    }

    private func bestOnDeviceVoice(for bcp47: String) -> AVSpeechSynthesisVoice? {
        if let cached = voiceCache[bcp47] {
            return cached
        }
        let allVoices = AVSpeechSynthesisVoice.speechVoices()
        let prefix = String(bcp47.prefix(2)).lowercased()
        let exactMatches = allVoices.filter { $0.language.lowercased() == bcp47.lowercased() }
        let familyMatches = allVoices.filter { $0.language.lowercased().hasPrefix(prefix) }
        let candidates = exactMatches.isEmpty ? familyMatches : exactMatches
        let chosen = candidates.max { a, b in
            a.quality.rawValue < b.quality.rawValue
        } ?? AVSpeechSynthesisVoice(language: bcp47)
        if let chosen {
            voiceCache[bcp47] = chosen
        }
        return chosen
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance === utterance, self.isActive else { return }
            let nextIdx = self.currentIndex + 1
            if nextIdx < self.queue.count {
                self.currentIndex = nextIdx
                self.enqueueCurrentUtterance()
            } else {
                self.stop()
            }
        }
    }

    nonisolated public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        // Intentional cancellations during speed switch or stop() are guarded via `generation`
    }
}

public struct FloatingReadAloudBar: View {
    @ObservedObject var player: OfflineTtsPlayer
    @Environment(\.runPalette) private var palette

    public init(player: OfflineTtsPlayer = .shared) {
        self.player = player
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 28, height: 28)
                .background(palette.accentSoft, in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(player.activeNoteTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text(player.currentSentence)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                player.cycleSpeed()
            } label: {
                Text(player.currentSpeedLabel)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(palette.bgInset, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(palette.onAccent)
                    .frame(width: 30, height: 30)
                    .background(palette.accent, in: Circle())
            }
            .buttonStyle(.plain)

            Button {
                player.stop()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.textMuted)
                    .frame(width: 26, height: 26)
                    .background(palette.bgInset, in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule()
                .fill(palette.bgSurface)
                .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
        )
        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
        .padding(.horizontal, 16)
    }
}
