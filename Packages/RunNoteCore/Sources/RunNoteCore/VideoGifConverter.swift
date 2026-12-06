import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if canImport(AVFoundation)
import AVFoundation
import CoreMedia
#endif

public struct GifConvertPlan: Sendable, Equatable {
    public let outWidth: Int
    public let outHeight: Int
    public let frameCount: Int
    public let stepSec: Double
    public let delaySec: Double

    public init(outWidth: Int, outHeight: Int, frameCount: Int, stepSec: Double, delaySec: Double) {
        self.outWidth = outWidth
        self.outHeight = outHeight
        self.frameCount = frameCount
        self.stepSec = stepSec
        self.delaySec = delaySec
    }
}

public enum VideoGifConverter {
    public static let maxVideoGifDurationSec: Double = 60.0

    public static func computeAdaptivePlan(
        width: Int,
        height: Int,
        durationSec: Double,
        maxDurationSec: Double = maxVideoGifDurationSec
    ) throws -> GifConvertPlan {
        guard durationSec.isFinite && durationSec > 0 else {
            throw VaultError.invalidArgument("无法读取视频")
        }
        guard durationSec < maxDurationSec else {
            throw VaultError.invalidArgument("仅支持低于 60 秒的视频")
        }

        let maxEdge: Int
        let targetFps: Double
        if durationSec <= 10.0 {
            maxEdge = 480
            targetFps = 10.0
        } else if durationSec <= 25.0 {
            maxEdge = 420
            targetFps = 8.0
        } else {
            maxEdge = 360
            targetFps = 5.0
        }

        let srcW = max(2, width)
        let srcH = max(2, height)
        let scale = min(1.0, Double(maxEdge) / Double(max(srcW, srcH)))
        let outW = max(2, Int(((Double(srcW) * scale) / 2.0).rounded()) * 2)
        let outH = max(2, Int(((Double(srcH) * scale) / 2.0).rounded()) * 2)
        let frameCount = min(240, max(2, Int((durationSec * targetFps).rounded())))
        let stepSec = durationSec / Double(frameCount)
        let delaySec = max(0.02, (stepSec * 100.0).rounded() / 100.0)

        return GifConvertPlan(
            outWidth: outW,
            outHeight: outH,
            frameCount: frameCount,
            stepSec: stepSec,
            delaySec: delaySec
        )
    }

    #if canImport(AVFoundation)
    public static func convertVideoToGif(
        url: URL,
        maxDurationSec: Double = maxVideoGifDurationSec
    ) async throws -> Data {
        let asset = AVURLAsset(url: url)
        let cmDur: CMTime
        do {
            cmDur = try await asset.load(.duration)
        } catch {
            throw VaultError.invalidArgument("无法读取视频")
        }
        let durSec = CMTimeGetSeconds(cmDur)

        var srcW = 480
        var srcH = 360
        if let track = (try? await asset.loadTracks(withMediaType: .video))?.first {
            let natSize = (try? await track.load(.naturalSize)) ?? CGSize(width: 480, height: 360)
            let prefTransform = (try? await track.load(.preferredTransform)) ?? .identity
            let oriented = natSize.applying(prefTransform)
            let ow = Int(abs(oriented.width).rounded())
            let oh = Int(abs(oriented.height).rounded())
            if ow >= 2 && oh >= 2 {
                srcW = ow
                srcH = oh
            }
        }

        let plan = try computeAdaptivePlan(
            width: srcW,
            height: srcH,
            durationSec: durSec,
            maxDurationSec: maxDurationSec
        )

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let maxSide = CGFloat(max(plan.outWidth, plan.outHeight))
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        let tol = CMTime(seconds: max(0.02, plan.stepSec * 0.45), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol

        try Task.checkCancellation()
        guard let firstCG = try? await generator.image(at: .zero).image else {
            throw VaultError.invalidArgument("视频解码失败")
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            outData as CFMutableData,
            UTType.gif.identifier as CFString,
            plan.frameCount,
            nil
        ) else {
            throw VaultError.ioError("动图编码失败")
        }

        let fileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
            ],
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: plan.delaySec,
                kCGImagePropertyGIFUnclampedDelayTime: plan.delaySec,
            ],
        ]

        var lastValidCG: CGImage = firstCG
        CGImageDestinationAddImage(dest, firstCG, frameProps as CFDictionary)

        for i in 1..<plan.frameCount {
            try Task.checkCancellation()
            let tSec = min(max(0.0, durSec - 0.02), Double(i) * plan.stepSec)
            let cmTime = CMTime(seconds: tSec, preferredTimescale: 600)
            if let nextCG = try? await generator.image(at: cmTime).image {
                lastValidCG = nextCG
            }
            try Task.checkCancellation()
            CGImageDestinationAddImage(dest, lastValidCG, frameProps as CFDictionary)
        }

        guard CGImageDestinationFinalize(dest), outData.length > 0 else {
            throw VaultError.ioError("动图编码失败")
        }
        return outData as Data
    }
    #endif
}
