import Accelerate
import Foundation
#if canImport(AVFoundation)
import AVFoundation
import CoreMedia
#endif

public struct DiarizedTurn: Sendable, Equatable {
    public var startMs: Int64
    public var endMs: Int64
    public var speaker: String

    public init(startMs: Int64, endMs: Int64, speaker: String) {
        self.startMs = max(0, startMs)
        self.endMs = max(self.startMs, endMs)
        self.speaker = speaker
    }
}

/// On-device acoustic speaker diarization (`Accelerate` pitch + spectral centroid + 13-D log-Mel cosine clustering)
/// and spectral Wiener / voice-band speech denoising (`v4.3.0`).
public enum OfflineVoicePlusEngine {
    public static let targetSampleRate: Int = 16_000
    private static let fftSize: Int = 512
    private static let hopSize: Int = 256
    private static let melBandCount: Int = 13

    // MARK: - 1. Audio Decoding (WAV Fast-Path + AVAudioFile / AVAssetReader) & WAV Encoding

    public static func decodeAudioDataToMono16k(
        _ audioData: Data,
        fileExtension: String = "m4a"
    ) throws -> [Float] {
        guard !audioData.isEmpty else {
            throw VaultError.invalidArgument("音频数据为空")
        }
        if let wavParsed = parseRiffWavToMonoFloat(audioData) {
            return resampleLinear(wavParsed.samples, fromRate: wavParsed.sampleRate, toRate: targetSampleRate)
        }

        #if canImport(AVFoundation)
        let safeExt = sanitizeExt(fileExtension)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rn_vplus_\(UUID().uuidString.lowercased()).\(safeExt)")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }
        try audioData.write(to: tempURL, options: .atomic)
        return try decodeAudioURLToMono16k(tempURL)
        #else
        throw VaultError.ioError("当前设备不支持音频解码")
        #endif
    }

    #if canImport(AVFoundation)
    public static func decodeAudioURLToMono16k(_ url: URL) throws -> [Float] {
        if let fileSamples = try? decodeViaAVAudioFile(url), !fileSamples.isEmpty {
            return fileSamples
        }
        if let assetSamples = try? decodeViaAVAssetReader(url), !assetSamples.isEmpty {
            return assetSamples
        }
        throw VaultError.invalidArgument("无法读取音频")
    }

    private static func decodeViaAVAudioFile(_ url: URL) throws -> [Float] {
        let audioFile = try AVAudioFile(forReading: url)
        let procFormat = audioFile.processingFormat
        let srcRate = Int(procFormat.sampleRate.rounded())
        let totalFrames = Int(min(Int64(targetSampleRate * 3600), audioFile.length))
        guard totalFrames > 0, srcRate > 0 else { return [] }

        let chunkFrames: AVAudioFrameCount = 32_768
        guard let buf = AVAudioPCMBuffer(pcmFormat: procFormat, frameCapacity: chunkFrames) else {
            return []
        }

        var mono: [Float] = []
        mono.reserveCapacity(min(totalFrames, srcRate * 600))
        let chCount = max(1, Int(procFormat.channelCount))

        while audioFile.framePosition < audioFile.length {
            try audioFile.read(into: buf, frameCount: chunkFrames)
            let n = Int(buf.frameLength)
            if n <= 0 { break }

            if let floatCh = buf.floatChannelData {
                if chCount == 1 {
                    let ptr = floatCh[0]
                    mono.append(contentsOf: UnsafeBufferPointer(start: ptr, count: n))
                } else {
                    var mix = [Float](repeating: 0, count: n)
                    let scale = 1.0 / Float(chCount)
                    for ch in 0..<chCount {
                        let ptr = floatCh[ch]
                        vDSP_vadd(mix, 1, ptr, 1, &mix, 1, vDSP_Length(n))
                    }
                    var s = scale
                    vDSP_vsmul(mix, 1, &s, &mix, 1, vDSP_Length(n))
                    mono.append(contentsOf: mix)
                }
            } else if let int16Ch = buf.int16ChannelData {
                let ptr = int16Ch[0]
                let inv: Float = 1.0 / 32768.0
                for i in 0..<n {
                    mono.append(Float(ptr[i]) * inv)
                }
            } else {
                break
            }
        }
        return resampleLinear(mono, fromRate: srcRate, toRate: targetSampleRate)
    }

    private static func decodeViaAVAssetReader(_ url: URL) throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first else {
            throw VaultError.invalidArgument("未找到音轨")
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VaultError.invalidArgument("无法读取音轨")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw VaultError.invalidArgument("音轨解码失败")
        }

        var samples: [Float] = []
        let maxSamples = targetSampleRate * 3600 // cap 60 min
        while reader.status == .reading, let sbuf = output.copyNextSampleBuffer() {
            if let block = CMSampleBufferGetDataBuffer(sbuf) {
                let len = CMBlockBufferGetDataLength(block)
                if len >= 4 {
                    var raw = Data(count: len)
                    _ = raw.withUnsafeMutableBytes { dst in
                        if let base = dst.baseAddress {
                            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: base)
                        }
                    }
                    let count = len / 4
                    raw.withUnsafeBytes { rawBuf in
                        if let fPtr = rawBuf.bindMemory(to: Float.self).baseAddress {
                            let take = min(count, max(0, maxSamples - samples.count))
                            if take > 0 {
                                samples.append(contentsOf: UnsafeBufferPointer(start: fPtr, count: take))
                            }
                        }
                    }
                }
            }
            CMSampleBufferInvalidate(sbuf)
            if samples.count >= maxSamples { break }
        }
        return samples
    }
    #endif

    public static func encodePcm16Wav(samples: [Float], sampleRate: Int = targetSampleRate) -> Data {
        let safeRate = UInt32(max(8_000, min(96_000, sampleRate)))
        let numSamples = samples.count
        let dataByteSize = UInt32(numSamples * 2)
        let riffChunkSize = 36 &+ dataByteSize

        var out = Data(capacity: 44 + Int(dataByteSize))
        out.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE32(&out, riffChunkSize)
        out.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        out.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE32(&out, 16) // PCM fmt chunk size
        appendLE16(&out, 1)  // audioFormat = 1 (PCM)
        appendLE16(&out, 1)  // numChannels = 1 (mono)
        appendLE32(&out, safeRate)
        appendLE32(&out, safeRate * 2) // byteRate
        appendLE16(&out, 2)  // blockAlign
        appendLE16(&out, 16) // bitsPerSample
        out.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE32(&out, dataByteSize)

        var pcm16 = [Int16](repeating: 0, count: numSamples)
        for i in 0..<numSamples {
            let v = samples[i].isFinite ? max(-1.0, min(1.0, samples[i])) : 0.0
            let scaled = Int32((v * 32767.0).rounded())
            pcm16[i] = Int16(clamping: scaled)
        }
        pcm16.withUnsafeBufferPointer { buf in
            out.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: numSamples * 2
            ))
        }
        return out
    }

    internal static func parseRiffWavToMonoFloat(_ data: Data) -> (samples: [Float], sampleRate: Int)? {
        guard data.count >= 44 else { return nil }
        return data.withUnsafeBytes { rawBuf -> (samples: [Float], sampleRate: Int)? in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            guard base[0] == 0x52, base[1] == 0x49, base[2] == 0x46, base[3] == 0x46,
                  base[8] == 0x57, base[9] == 0x41, base[10] == 0x56, base[11] == 0x45 else {
                return nil
            }
            var audioFormat: UInt16 = 0
            var channels: UInt16 = 0
            var sampleRate: UInt32 = 0
            var bitsPerSample: UInt16 = 0
            var dataOffset: Int?
            var dataLength: Int = 0

            var offset = 12
            while offset + 8 <= data.count {
                let c0 = base[offset]
                let c1 = base[offset + 1]
                let c2 = base[offset + 2]
                let c3 = base[offset + 3]
                let chunkSize = Int(readLE32(base, offset + 4))
                let bodyStart = offset + 8
                guard chunkSize >= 0, bodyStart <= data.count else { break }
                let safeBodyLen = min(chunkSize, data.count - bodyStart)

                if c0 == 0x66 && c1 == 0x6D && c2 == 0x74 && c3 == 0x20 && safeBodyLen >= 16 {
                    audioFormat = readLE16(base, bodyStart)
                    channels = readLE16(base, bodyStart + 2)
                    sampleRate = readLE32(base, bodyStart + 4)
                    bitsPerSample = readLE16(base, bodyStart + 14)
                } else if c0 == 0x64 && c1 == 0x61 && c2 == 0x74 && c3 == 0x61 {
                    dataOffset = bodyStart
                    dataLength = safeBodyLen
                    break
                }
                let padded = chunkSize + (chunkSize & 1)
                if bodyStart > data.count - padded { break }
                offset = bodyStart + padded
            }

            guard let pcmStart = dataOffset,
                  dataLength > 0,
                  channels >= 1 && channels <= 8,
                  sampleRate >= 4_000 && sampleRate <= 192_000 else {
                return nil
            }
            let chCount = Int(channels)
            let bytesPerSample = Int(bitsPerSample) / 8
            guard bytesPerSample >= 1 && bytesPerSample <= 4 else { return nil }
            let frameStride = chCount * bytesPerSample
            let frameCount = dataLength / frameStride
            guard frameCount > 0 else { return ([], Int(sampleRate)) }

            var out = [Float](repeating: 0, count: frameCount)
            let invCh = 1.0 / Float(chCount)

            for f in 0..<frameCount {
                let frameBase = pcmStart + f * frameStride
                var acc: Float = 0
                for ch in 0..<chCount {
                    let sPos = frameBase + ch * bytesPerSample
                    if audioFormat == 1 && bitsPerSample == 16 {
                        let v = Int16(bitPattern: readLE16(base, sPos))
                        acc += Float(v) / 32768.0
                    } else if audioFormat == 3 && bitsPerSample == 32 {
                        let bits = readLE32(base, sPos)
                        let fv = Float(bitPattern: bits)
                        acc += fv.isFinite ? fv : 0
                    } else if audioFormat == 1 && bitsPerSample == 8 {
                        let u = base[sPos]
                        acc += (Float(Int(u) - 128)) / 128.0
                    } else if audioFormat == 1 && bitsPerSample == 24 {
                        let b0 = Int32(base[sPos])
                        let b1 = Int32(base[sPos + 1]) << 8
                        let b2 = Int32(Int8(bitPattern: base[sPos + 2])) << 16
                        let s24 = b0 | b1 | b2
                        acc += Float(s24) / 8_388_608.0
                    } else if audioFormat == 1 && bitsPerSample == 32 {
                        let v = Int32(bitPattern: readLE32(base, sPos))
                        acc += Float(v) / 2_147_483_648.0
                    }
                }
                out[f] = acc * invCh
            }
            return (out, Int(sampleRate))
        }
    }

    internal static func resampleLinear(_ input: [Float], fromRate: Int, toRate: Int) -> [Float] {
        guard !input.isEmpty, fromRate > 0, toRate > 0 else { return [] }
        if fromRate == toRate { return input }
        let ratio = Double(fromRate) / Double(toRate)
        let outCount = max(1, Int((Double(input.count) / ratio).rounded()))
        var output = [Float](repeating: 0, count: outCount)
        let lastIdx = input.count - 1
        for i in 0..<outCount {
            let srcPos = Double(i) * ratio
            let idx0 = min(lastIdx, max(0, Int(srcPos)))
            let idx1 = min(lastIdx, idx0 + 1)
            let frac = Float(srcPos - Double(idx0))
            output[i] = input[idx0] * (1.0 - frac) + input[idx1] * frac
        }
        return output
    }

    // MARK: - 2. Acoustic Speaker Diarization (F0 Pitch + Spectral Centroid + 13-D Log-Mel Cosine Clustering)

    public static func diarizeAudioSamples(
        _ samples: [Float],
        sampleRate: Int = targetSampleRate,
        maxSpeakers: Int = 6
    ) -> [DiarizedTurn] {
        guard !samples.isEmpty, sampleRate > 0 else { return [] }
        let mono16k = resampleLinear(samples, fromRate: sampleRate, toRate: targetSampleRate)
        let vadSpans = detectSpeechTurnSpans(in: mono16k, sampleRate: targetSampleRate)
        guard !vadSpans.isEmpty else { return [] }

        let pseudoSegs = vadSpans.enumerated().map { idx, span in
            TranscriptSegment(startMs: span.startMs, endMs: span.endMs, text: "turn-\(idx)")
        }
        let labeled = assignSpeakersToSegments(
            segments: pseudoSegs,
            samples: mono16k,
            sampleRate: targetSampleRate,
            maxSpeakers: maxSpeakers
        )
        return labeled.map { DiarizedTurn(startMs: $0.startMs, endMs: $0.endMs, speaker: $0.speaker) }
    }

    public static func assignSpeakersToAudioData(
        _ audioData: Data,
        fileExtension: String = "m4a",
        segments: [TranscriptSegment],
        maxSpeakers: Int = 6
    ) -> [TranscriptSegment] {
        guard !segments.isEmpty else { return [] }
        guard let samples = try? decodeAudioDataToMono16k(audioData, fileExtension: fileExtension),
              !samples.isEmpty else {
            return segments.map { seg in
                var copy = seg
                if copy.speaker.isEmpty { copy.speaker = "说话人 1" }
                return copy
            }
        }
        return assignSpeakersToSegments(
            segments: segments,
            samples: samples,
            sampleRate: targetSampleRate,
            maxSpeakers: maxSpeakers
        )
    }

    public static func assignSpeakersToSegments(
        segments: [TranscriptSegment],
        samples: [Float],
        sampleRate: Int = targetSampleRate,
        maxSpeakers: Int = 6
    ) -> [TranscriptSegment] {
        guard !segments.isEmpty else { return [] }
        let mono16k = resampleLinear(samples, fromRate: sampleRate, toRate: targetSampleRate)
        guard mono16k.count >= fftSize else {
            return segments.map { seg in
                var copy = seg
                if copy.speaker.isEmpty { copy.speaker = "说话人 1" }
                return copy
            }
        }

        if segments.count == 1 {
            var single = segments[0]
            if single.speaker.isEmpty { single.speaker = "说话人 1" }
            return [single]
        }

        let melFilterbank = buildMelFilterbank(
            sampleRate: targetSampleRate,
            fftBins: fftSize / 2,
            bandCount: melBandCount
        )
        let dft = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(fftSize), .FORWARD)
        defer {
            if let dft { vDSP_DFT_DestroySetup(dft) }
        }
        var hann = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&hann, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let totalSamples = mono16k.count
        var features: [AcousticTurnFeature?] = []
        features.reserveCapacity(segments.count)

        for seg in segments {
            let startIdx = min(totalSamples, max(0, Int((Double(seg.startMs) / 1000.0) * Double(targetSampleRate))))
            var endIdx = min(totalSamples, max(startIdx, Int((Double(seg.endMs) / 1000.0) * Double(targetSampleRate))))
            if endIdx - startIdx < fftSize {
                endIdx = min(totalSamples, startIdx + fftSize * 4)
            }
            if endIdx - startIdx >= fftSize {
                let slice = Array(mono16k[startIdx..<endIdx])
                features.append(
                    extractTurnFeature(
                        slice: slice,
                        sampleRate: targetSampleRate,
                        hann: hann,
                        melBank: melFilterbank,
                        dftSetup: dft
                    )
                )
            } else {
                features.append(nil)
            }
        }

        let validIndices = features.indices.filter { features[$0] != nil }
        guard validIndices.count >= 2 else {
            return segments.map { seg in
                var copy = seg
                if copy.speaker.isEmpty { copy.speaker = "说话人 1" }
                return copy
            }
        }

        // Agglomerative average-linkage clustering using combined acoustic distance (pitch + spectral centroid + 13-D log-Mel)
        let clampedMaxSpeakers = max(1, min(8, maxSpeakers))
        var clusters: [[Int]] = validIndices.map { [$0] }
        let mergeDistanceThreshold: Float = 0.24

        while clusters.count > 1 {
            var bestPair: (Int, Int)?
            var bestDist: Float = .greatestFiniteMagnitude

            for i in 0..<clusters.count {
                for j in (i + 1)..<clusters.count {
                    let d = averageClusterDistance(clusters[i], clusters[j], features: features)
                    if d < bestDist {
                        bestDist = d
                        bestPair = (i, j)
                    }
                }
            }

            guard let (ci, cj) = bestPair else { break }
            if bestDist <= mergeDistanceThreshold || clusters.count > clampedMaxSpeakers {
                clusters[ci].append(contentsOf: clusters[cj])
                clusters.remove(at: cj)
            } else {
                break
            }
        }

        // Map cluster IDs chronologically so first speaker heard is always `说话人 1`
        var rawClusterBySegIdx: [Int: Int] = [:]
        for (cIdx, members) in clusters.enumerated() {
            for sIdx in members {
                rawClusterBySegIdx[sIdx] = cIdx
            }
        }

        var canonicalSpeakerByCluster: [Int: String] = [:]
        var nextSpeakerNum = 1
        var out: [TranscriptSegment] = []
        out.reserveCapacity(segments.count)
        var lastAssignedSpeaker = "说话人 1"

        for idx in segments.indices {
            var updated = segments[idx]
            if let cId = rawClusterBySegIdx[idx] {
                if let existingLabel = canonicalSpeakerByCluster[cId] {
                    updated.speaker = existingLabel
                } else {
                    let label = "说话人 \(nextSpeakerNum)"
                    nextSpeakerNum += 1
                    canonicalSpeakerByCluster[cId] = label
                    updated.speaker = label
                }
                lastAssignedSpeaker = updated.speaker
            } else {
                updated.speaker = updated.speaker.isEmpty ? lastAssignedSpeaker : updated.speaker
            }
            out.append(updated)
        }
        return out
    }

    public static func formatTranscriptWithSpeakers(_ segments: [TranscriptSegment], fallbackText: String = "") -> String {
        guard !segments.isEmpty else { return fallbackText }
        let distinctSpeakers = Set(segments.map(\.speaker).filter { !$0.isEmpty })
        if distinctSpeakers.count <= 1 {
            return fallbackText.isEmpty ? segments.map(\.text).joined(separator: " ") : fallbackText
        }
        var lines: [String] = []
        var curSpeaker = ""
        var curLine = ""

        func flushLine() {
            let trimmed = curLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if curSpeaker.isEmpty {
                lines.append(trimmed)
            } else {
                lines.append("\(curSpeaker)：\(trimmed)")
            }
            curLine = ""
        }

        for seg in segments {
            let txt = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { continue }
            let spk = seg.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            if spk != curSpeaker {
                flushLine()
                curSpeaker = spk
                curLine = txt
            } else if curLine.isEmpty {
                curLine = txt
            } else {
                curLine += " \(txt)"
            }
        }
        flushLine()
        return lines.joined(separator: "\n")
    }

    // MARK: - 3. Spectral Noise-Floor & Voice-Band Speech Denoising (`denoiseAudioData`)

    public static func denoiseAudioData(
        _ audioData: Data,
        fileExtension: String = "m4a"
    ) throws -> Data {
        let samples = try decodeAudioDataToMono16k(audioData, fileExtension: fileExtension)
        guard !samples.isEmpty else {
            throw VaultError.invalidArgument("音频数据为空")
        }
        let cleaned = denoiseSamples(samples, sampleRate: targetSampleRate)
        return encodePcm16Wav(samples: cleaned, sampleRate: targetSampleRate)
    }

    public static func denoiseSamples(
        _ samples: [Float],
        sampleRate: Int = targetSampleRate
    ) -> [Float] {
        guard samples.count >= fftSize else { return samples }
        let mono = resampleLinear(samples, fromRate: sampleRate, toRate: targetSampleRate)
        let n = mono.count

        // Remove DC offset first
        var meanVal: Float = 0
        vDSP_meanv(mono, 1, &meanVal, vDSP_Length(n))
        var dcRemoved = [Float](repeating: 0, count: n)
        var negMean = -meanVal
        vDSP_vsadd(mono, 1, &negMean, &dcRemoved, 1, vDSP_Length(n))

        guard let fwdSetup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(fftSize), .FORWARD),
              let invSetup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(fftSize), .INVERSE) else {
            return dcRemoved
        }
        defer {
            vDSP_DFT_DestroySetup(fwdSetup)
            vDSP_DFT_DestroySetup(invSetup)
        }

        var hann = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&hann, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let paddedLen = n + fftSize
        var padded = [Float](repeating: 0, count: paddedLen)
        for i in 0..<n { padded[i + hopSize] = dcRemoved[i] }

        let frameCount = max(1, (paddedLen - fftSize) / hopSize + 1)
        let halfBins = fftSize / 2 + 1
        var framePowers: [[Float]] = []
        var frameEnergies: [(idx: Int, energy: Float)] = []
        framePowers.reserveCapacity(frameCount)
        frameEnergies.reserveCapacity(frameCount)

        let zeroImag = [Float](repeating: 0, count: fftSize)
        var realIn = [Float](repeating: 0, count: fftSize)
        var realOut = [Float](repeating: 0, count: fftSize)
        var imagOut = [Float](repeating: 0, count: fftSize)

        // Pass 1: Analyze frame power spectra to estimate stationary background noise floor
        for fIdx in 0..<frameCount {
            let start = fIdx * hopSize
            padded.withUnsafeBufferPointer { pBuf in
                vDSP_vmul(pBuf.baseAddress! + start, 1, hann, 1, &realIn, 1, vDSP_Length(fftSize))
            }
            realIn.withUnsafeBufferPointer { rIn in
                zeroImag.withUnsafeBufferPointer { iIn in
                    realOut.withUnsafeMutableBufferPointer { rOut in
                        imagOut.withUnsafeMutableBufferPointer { iOut in
                            vDSP_DFT_Execute(fwdSetup, rIn.baseAddress!, iIn.baseAddress!, rOut.baseAddress!, iOut.baseAddress!)
                        }
                    }
                }
            }
            var power = [Float](repeating: 0, count: halfBins)
            var totalE: Float = 0
            for k in 0..<halfBins {
                let p = realOut[k] * realOut[k] + imagOut[k] * imagOut[k]
                power[k] = p
                totalE += p
            }
            framePowers.append(power)
            frameEnergies.append((fIdx, totalE))
        }

        let sortedByEnergy = frameEnergies.sorted { $0.energy < $1.energy }
        let quietCount = max(1, min(sortedByEnergy.count, max(2, sortedByEnergy.count * 18 / 100)))
        var noiseFloor = [Float](repeating: 0, count: halfBins)
        for item in sortedByEnergy.prefix(quietCount) {
            let p = framePowers[item.idx]
            for k in 0..<halfBins {
                noiseFloor[k] += p[k]
            }
        }
        let invQuiet = 1.0 / Float(quietCount)
        for k in 0..<halfBins {
            noiseFloor[k] *= invQuiet
        }

        // Precompute voice-band frequency weighting (attenuate < 80 Hz hum/rumble and > 7300 Hz hiss)
        let hzPerBin = Float(targetSampleRate) / Float(fftSize)
        var bandWeight = [Float](repeating: 1.0, count: halfBins)
        for k in 0..<halfBins {
            let hz = Float(k) * hzPerBin
            if hz < 80.0 {
                bandWeight[k] = max(0.03, (hz / 80.0) * (hz / 80.0) * 0.25)
            } else if hz > 7_300.0 {
                let t = min(1.0, (hz - 7_300.0) / 700.0)
                bandWeight[k] = max(0.12, 1.0 - 0.85 * t)
            }
        }

        // Pass 2: Spectral Wiener enhancement + synthesis overlap-add
        var outAccum = [Float](repeating: 0, count: paddedLen)
        var winNorm = [Float](repeating: 0, count: paddedLen)
        var prevGain = [Float](repeating: 1.0, count: halfBins)
        var filtReal = [Float](repeating: 0, count: fftSize)
        var filtImag = [Float](repeating: 0, count: fftSize)
        var invReal = [Float](repeating: 0, count: fftSize)
        var invImag = [Float](repeating: 0, count: fftSize)
        let invScale = 1.0 / Float(fftSize)
        let overSub: Float = 1.65
        let spectralFloor: Float = 0.06

        for fIdx in 0..<frameCount {
            let start = fIdx * hopSize
            padded.withUnsafeBufferPointer { pBuf in
                vDSP_vmul(pBuf.baseAddress! + start, 1, hann, 1, &realIn, 1, vDSP_Length(fftSize))
            }
            realIn.withUnsafeBufferPointer { rIn in
                zeroImag.withUnsafeBufferPointer { iIn in
                    realOut.withUnsafeMutableBufferPointer { rOut in
                        imagOut.withUnsafeMutableBufferPointer { iOut in
                            vDSP_DFT_Execute(fwdSetup, rIn.baseAddress!, iIn.baseAddress!, rOut.baseAddress!, iOut.baseAddress!)
                        }
                    }
                }
            }

            let power = framePowers[fIdx]
            for k in 0..<halfBins {
                let cleanP = max(0.0, power[k] - overSub * noiseFloor[k])
                let rawGain = max(spectralFloor, cleanP / (power[k] + 1e-9))
                let smoothed = 0.68 * rawGain + 0.32 * prevGain[k]
                prevGain[k] = smoothed
                let g = smoothed * bandWeight[k]
                filtReal[k] = realOut[k] * g
                filtImag[k] = imagOut[k] * g
            }
            // Restore Hermitian symmetry for real inverse DFT
            for k in 1..<(fftSize / 2) {
                let mirror = fftSize - k
                filtReal[mirror] = filtReal[k]
                filtImag[mirror] = -filtImag[k]
            }
            filtImag[0] = 0
            filtImag[fftSize / 2] = 0

            filtReal.withUnsafeBufferPointer { rIn in
                filtImag.withUnsafeBufferPointer { iIn in
                    invReal.withUnsafeMutableBufferPointer { rOut in
                        invImag.withUnsafeMutableBufferPointer { iOut in
                            vDSP_DFT_Execute(invSetup, rIn.baseAddress!, iIn.baseAddress!, rOut.baseAddress!, iOut.baseAddress!)
                        }
                    }
                }
            }

            for i in 0..<fftSize {
                let w = hann[i]
                outAccum[start + i] += invReal[i] * invScale * w
                winNorm[start + i] += w * w
            }
        }

        var restored = [Float](repeating: 0, count: n)
        var peak: Float = 0
        for i in 0..<n {
            let idx = i + hopSize
            let denom = winNorm[idx] > 1e-5 ? winNorm[idx] : 1.0
            let s = outAccum[idx] / denom
            restored[i] = s
            let a = abs(s)
            if a > peak { peak = a }
        }

        if peak > 0.95 {
            var gain = 0.92 / peak
            vDSP_vsmul(restored, 1, &gain, &restored, 1, vDSP_Length(n))
        } else if peak > 0.01 && peak < 0.25 {
            var gain = min(2.0, 0.45 / peak)
            vDSP_vsmul(restored, 1, &gain, &restored, 1, vDSP_Length(n))
        }
        return restored
    }

    // MARK: - Internal Acoustic Feature & VAD Helpers

    private struct AcousticTurnFeature {
        let f0Hz: Float
        let hasVoicedPitch: Bool
        let centroidNorm: Float
        let melUnit: [Float]
    }

    private static func detectSpeechTurnSpans(
        in samples: [Float],
        sampleRate: Int
    ) -> [(startMs: Int64, endMs: Int64)] {
        let winLen = max(160, sampleRate / 50) // 20ms
        let frameCount = samples.count / winLen
        guard frameCount >= 4 else { return [] }

        var rmsValues = [Float](repeating: 0, count: frameCount)
        samples.withUnsafeBufferPointer { buf in
            for i in 0..<frameCount {
                var r: Float = 0
                vDSP_rmsqv(buf.baseAddress! + i * winLen, 1, &r, vDSP_Length(winLen))
                rmsValues[i] = r
            }
        }
        let sortedRms = rmsValues.sorted()
        let floorRms = sortedRms[min(sortedRms.count - 1, sortedRms.count / 5)]
        let peakRms = sortedRms.last ?? 0
        guard peakRms > 1e-4 else { return [] }
        let threshold = max(1.5e-3, max(floorRms * 2.2, peakRms * 0.12))

        var rawSpans: [(Int, Int)] = []
        var curStart: Int?
        for i in 0..<frameCount {
            if rmsValues[i] >= threshold {
                if curStart == nil { curStart = i }
            } else if let st = curStart {
                rawSpans.append((st, i))
                curStart = nil
            }
        }
        if let st = curStart {
            rawSpans.append((st, frameCount))
        }

        // Merge brief intra-turn pauses (< 240ms = 12 frames) and keep turns >= 180ms (9 frames)
        var merged: [(Int, Int)] = []
        for sp in rawSpans {
            if let last = merged.last, sp.0 - last.1 <= 12 {
                merged[merged.count - 1] = (last.0, sp.1)
            } else {
                merged.append(sp)
            }
        }
        return merged.compactMap { st, ed in
            guard ed - st >= 9 else { return nil }
            let stMs = Int64(st) * 20
            let edMs = Int64(ed) * 20
            return (stMs, edMs)
        }
    }

    private static func extractTurnFeature(
        slice: [Float],
        sampleRate: Int,
        hann: [Float],
        melBank: [[Float]],
        dftSetup: vDSP_DFT_Setup?
    ) -> AcousticTurnFeature? {
        guard slice.count >= fftSize else { return nil }
        let totalFrames = (slice.count - fftSize) / hopSize + 1
        let strideStep = max(1, totalFrames / 64) // cap at ~64 representative frames per turn for speed

        var frameRmsList: [(offset: Int, rms: Float)] = []
        slice.withUnsafeBufferPointer { buf in
            var f = 0
            while f < totalFrames {
                let off = f * hopSize
                var rms: Float = 0
                vDSP_rmsqv(buf.baseAddress! + off, 1, &rms, vDSP_Length(fftSize))
                frameRmsList.append((off, rms))
                f += strideStep
            }
        }
        let maxRms = frameRmsList.map(\.rms).max() ?? 0
        guard maxRms > 5e-4 else { return nil }
        let activeCutoff = max(5e-4, maxRms * 0.18)
        let activeOffsets = frameRmsList.filter { $0.rms >= activeCutoff }.map(\.offset)
        guard !activeOffsets.isEmpty else { return nil }

        let minLag = max(24, sampleRate / 420) // ~420 Hz max pitch
        let maxLag = min(fftSize - 16, sampleRate / 72) // ~72 Hz min pitch
        let halfBins = fftSize / 2
        let zeroImag = [Float](repeating: 0, count: fftSize)
        var winFrame = [Float](repeating: 0, count: fftSize)
        var rOut = [Float](repeating: 0, count: fftSize)
        var iOut = [Float](repeating: 0, count: fftSize)

        var pitches: [Float] = []
        var centroidAcc: Float = 0
        var centroidCount: Int = 0
        var melAccum = [Float](repeating: 0, count: melBandCount)

        slice.withUnsafeBufferPointer { sBuf in
            for off in activeOffsets {
                let framePtr = sBuf.baseAddress! + off

                // 1. Normalized Autocorrelation Pitch (F0)
                var e0: Float = 0
                vDSP_dotpr(framePtr, 1, framePtr, 1, &e0, vDSP_Length(fftSize - maxLag))
                if e0 > 1e-6 {
                    var bestCorr: Float = 0
                    var bestLag = 0
                    for lag in minLag...maxLag {
                        let overlapLen = vDSP_Length(fftSize - lag)
                        var dot: Float = 0
                        var eLag: Float = 0
                        vDSP_dotpr(framePtr, 1, framePtr + lag, 1, &dot, overlapLen)
                        vDSP_dotpr(framePtr + lag, 1, framePtr + lag, 1, &eLag, overlapLen)
                        let denom = sqrt(max(1e-12, e0 * eLag))
                        let normCorr = dot / denom
                        if normCorr > bestCorr {
                            bestCorr = normCorr
                            bestLag = lag
                        }
                    }
                    if bestCorr >= 0.38 && bestLag > 0 {
                        pitches.append(Float(sampleRate) / Float(bestLag))
                    }
                }

                // 2. Spectral Centroid & 13-D Log-Mel Filterbank
                if let dftSetup {
                    vDSP_vmul(framePtr, 1, hann, 1, &winFrame, 1, vDSP_Length(fftSize))
                    winFrame.withUnsafeBufferPointer { rIn in
                        zeroImag.withUnsafeBufferPointer { iIn in
                            rOut.withUnsafeMutableBufferPointer { ro in
                                iOut.withUnsafeMutableBufferPointer { io in
                                    vDSP_DFT_Execute(dftSetup, rIn.baseAddress!, iIn.baseAddress!, ro.baseAddress!, io.baseAddress!)
                                }
                            }
                        }
                    }
                    var powerBins = [Float](repeating: 0, count: halfBins)
                    var weightedBinSum: Float = 0
                    var totalPower: Float = 0
                    for k in 1..<halfBins {
                        let p = rOut[k] * rOut[k] + iOut[k] * iOut[k]
                        powerBins[k] = p
                        weightedBinSum += Float(k) * p
                        totalPower += p
                    }
                    if totalPower > 1e-9 {
                        centroidAcc += (weightedBinSum / totalPower) / Float(halfBins)
                        centroidCount += 1
                    }
                    for m in 0..<melBandCount {
                        var bandE: Float = 0
                        vDSP_dotpr(powerBins, 1, melBank[m], 1, &bandE, vDSP_Length(halfBins))
                        melAccum[m] += logf(max(1e-8, bandE))
                    }
                }
            }
        }

        let medianF0: Float
        let hasPitch: Bool
        if !pitches.isEmpty {
            let sorted = pitches.sorted()
            medianF0 = sorted[sorted.count / 2]
            hasPitch = true
        } else {
            medianF0 = 165.0
            hasPitch = false
        }

        let avgCentroid = centroidCount > 0 ? (centroidAcc / Float(centroidCount)) : 0.25
        let invFrames = 1.0 / Float(max(1, activeOffsets.count))
        for m in 0..<melBandCount { melAccum[m] *= invFrames }

        // Mean-normalize log-Mel across bands (channel/gain invariance) and L2-normalize
        var melMean: Float = 0
        vDSP_meanv(melAccum, 1, &melMean, vDSP_Length(melBandCount))
        var negMelMean = -melMean
        vDSP_vsadd(melAccum, 1, &negMelMean, &melAccum, 1, vDSP_Length(melBandCount))
        var melNormSq: Float = 0
        vDSP_dotpr(melAccum, 1, melAccum, 1, &melNormSq, vDSP_Length(melBandCount))
        let melNorm = sqrt(max(1e-8, melNormSq))
        var invMelNorm = 1.0 / melNorm
        vDSP_vsmul(melAccum, 1, &invMelNorm, &melAccum, 1, vDSP_Length(melBandCount))

        return AcousticTurnFeature(
            f0Hz: medianF0,
            hasVoicedPitch: hasPitch,
            centroidNorm: avgCentroid,
            melUnit: melAccum
        )
    }

    private static func acousticDistance(_ a: AcousticTurnFeature, _ b: AcousticTurnFeature) -> Float {
        var melCos: Float = 0
        vDSP_dotpr(a.melUnit, 1, b.melUnit, 1, &melCos, vDSP_Length(melBandCount))
        let melDist = max(0.0, 1.0 - min(1.0, max(-1.0, melCos))) // 0 ... 2

        let pitchDist: Float
        if a.hasVoicedPitch && b.hasVoicedPitch {
            // Semitone/octave log-ratio distance: 1 octave (2x Hz) -> log2(2)=1.0
            let octaveDiff = abs(log2f(max(60.0, a.f0Hz) / max(60.0, b.f0Hz)))
            pitchDist = min(1.5, octaveDiff * 0.65)
        } else {
            pitchDist = 0.12
        }

        let centroidDist = abs(a.centroidNorm - b.centroidNorm) * 1.1
        return 0.48 * pitchDist + 0.37 * melDist + 0.15 * centroidDist
    }

    private static func averageClusterDistance(
        _ c1: [Int],
        _ c2: [Int],
        features: [AcousticTurnFeature?]
    ) -> Float {
        var sum: Float = 0
        var count: Int = 0
        for i in c1 {
            guard let f1 = features[i] else { continue }
            for j in c2 {
                guard let f2 = features[j] else { continue }
                sum += acousticDistance(f1, f2)
                count += 1
            }
        }
        return count > 0 ? (sum / Float(count)) : 1.0
    }

    private static func buildMelFilterbank(sampleRate: Int, fftBins: Int, bandCount: Int) -> [[Float]] {
        func hzToMel(_ hz: Float) -> Float { 2595.0 * log10f(1.0 + hz / 700.0) }
        func melToHz(_ mel: Float) -> Float { 700.0 * (powf(10.0, mel / 2595.0) - 1.0) }

        let lowMel = hzToMel(80.0)
        let highMel = hzToMel(min(7_600.0, Float(sampleRate) * 0.48))
        let totalPts = bandCount + 2
        var binPoints = [Float](repeating: 0, count: totalPts)
        let fftFull = Float(fftBins * 2)
        for i in 0..<totalPts {
            let m = lowMel + (highMel - lowMel) * Float(i) / Float(totalPts - 1)
            let hz = melToHz(m)
            binPoints[i] = (fftFull * hz) / Float(sampleRate)
        }

        var bank: [[Float]] = []
        bank.reserveCapacity(bandCount)
        for m in 0..<bandCount {
            var weights = [Float](repeating: 0, count: fftBins)
            let left = binPoints[m]
            let center = max(left + 0.5, binPoints[m + 1])
            let right = max(center + 0.5, binPoints[m + 2])
            for k in 0..<fftBins {
                let fk = Float(k)
                if fk >= left && fk <= center {
                    weights[k] = (fk - left) / max(1e-4, center - left)
                } else if fk > center && fk <= right {
                    weights[k] = (right - fk) / max(1e-4, right - center)
                }
            }
            bank.append(weights)
        }
        return bank
    }

    // MARK: - Byte Helpers

    private static func sanitizeExt(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        let allowed = cleaned.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return allowed.isEmpty ? "m4a" : allowed
    }

    private static func readLE16(_ ptr: UnsafePointer<UInt8>, _ offset: Int) -> UInt16 {
        UInt16(ptr[offset]) | (UInt16(ptr[offset + 1]) << 8)
    }

    private static func readLE32(_ ptr: UnsafePointer<UInt8>, _ offset: Int) -> UInt32 {
        UInt32(ptr[offset])
            | (UInt32(ptr[offset + 1]) << 8)
            | (UInt32(ptr[offset + 2]) << 16)
            | (UInt32(ptr[offset + 3]) << 24)
    }

    private static func appendLE16(_ data: inout Data, _ val: UInt16) {
        data.append(UInt8(val & 0xFF))
        data.append(UInt8((val >> 8) & 0xFF))
    }

    private static func appendLE32(_ data: inout Data, _ val: UInt32) {
        data.append(UInt8(val & 0xFF))
        data.append(UInt8((val >> 8) & 0xFF))
        data.append(UInt8((val >> 16) & 0xFF))
        data.append(UInt8((val >> 24) & 0xFF))
    }
}
