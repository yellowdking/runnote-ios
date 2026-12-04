import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - Normalized Quad & Aspect Presets (Contract 3)

/// Normalized `[0..1]` quadrilateral in upright visual top-left coordinates (`X` right, `Y` down),
/// ordered clockwise `[topLeft, topRight, bottomRight, bottomLeft]`.
public struct NormalizedQuad: Sendable, Equatable, Codable {
    public var topLeft: CGPoint
    public var topRight: CGPoint
    public var bottomRight: CGPoint
    public var bottomLeft: CGPoint

    public init(topLeft: CGPoint, topRight: CGPoint, bottomRight: CGPoint, bottomLeft: CGPoint) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    public static let defaultInset = NormalizedQuad(
        topLeft: CGPoint(x: 0.06, y: 0.06),
        topRight: CGPoint(x: 0.94, y: 0.06),
        bottomRight: CGPoint(x: 0.94, y: 0.94),
        bottomLeft: CGPoint(x: 0.06, y: 0.94)
    )

    public static let fullFrame = NormalizedQuad(
        topLeft: CGPoint(x: 0.0, y: 0.0),
        topRight: CGPoint(x: 1.0, y: 0.0),
        bottomRight: CGPoint(x: 1.0, y: 1.0),
        bottomLeft: CGPoint(x: 0.0, y: 1.0)
    )

    public var points: [CGPoint] {
        [topLeft, topRight, bottomRight, bottomLeft]
    }

    public func clamped() -> NormalizedQuad {
        func clampPt(_ p: CGPoint) -> CGPoint {
            let cx = p.x.isFinite ? min(1.0, max(0.0, p.x)) : 0.0
            let cy = p.y.isFinite ? min(1.0, max(0.0, p.y)) : 0.0
            return CGPoint(x: cx, y: cy)
        }
        return NormalizedQuad(
            topLeft: clampPt(topLeft),
            topRight: clampPt(topRight),
            bottomRight: clampPt(bottomRight),
            bottomLeft: clampPt(bottomLeft)
        )
    }

    /// Shoelace polygon area in normalized `[0..1]` space.
    public var normalizedArea: Double {
        let pts = points
        var sum: Double = 0.0
        for i in 0..<4 {
            let a = pts[i]
            let b = pts[(i + 1) % 4]
            sum += Double(a.x * b.y - b.x * a.y)
        }
        return 0.5 * abs(sum)
    }

    /// True iff the 4 vertices form a strictly convex, clockwise-ordered quad in top-left Y-down space
    /// with non-degenerate edges and interior angles within `[20°, 165°]`.
    public var isConvex: Bool {
        let pts = points
        for p in pts {
            if !p.x.isFinite || !p.y.isFinite || p.x < -0.02 || p.x > 1.02 || p.y < -0.02 || p.y > 1.02 {
                return false
            }
        }
        guard normalizedArea >= 0.002 else { return false }

        let minCos = cos(165.0 * .pi / 180.0) // ~ -0.9659
        let maxCos = cos(20.0 * .pi / 180.0)  // ~  0.9397

        for i in 0..<4 {
            let p0 = pts[i]
            let p1 = pts[(i + 1) % 4]
            let p2 = pts[(i + 2) % 4]

            let e1x = Double(p1.x - p0.x)
            let e1y = Double(p1.y - p0.y)
            let e2x = Double(p2.x - p1.x)
            let e2y = Double(p2.y - p1.y)

            let len1 = hypot(e1x, e1y)
            let len2 = hypot(e2x, e2y)
            if len1 < 0.015 || len2 < 0.015 {
                return false
            }

            // Clockwise turn in Y-down coordinates requires strictly positive 2D cross product
            let cross = e1x * e2y - e1y * e2x
            if cross <= 1e-5 {
                return false
            }

            // Interior angle between (-e1) and (e2)
            let cosInterior = (-e1x * e2x - e1y * e2y) / (len1 * len2)
            if cosInterior < minCos || cosInterior > maxCos {
                return false
            }
        }
        return true
    }

    /// Orders 4 arbitrary points clockwise around their centroid and rotates cyclic order so `topLeft` minimizes `x + y`.
    public static func canonicalized(from rawPoints: [CGPoint]) -> NormalizedQuad? {
        guard rawPoints.count == 4 else { return nil }
        let cx = rawPoints.reduce(0.0) { $0 + Double($1.x) } / 4.0
        let cy = rawPoints.reduce(0.0) { $0 + Double($1.y) } / 4.0

        // In Y-down space, increasing atan2(y - cy, x - cx) sweeps clockwise!
        let sorted = rawPoints.sorted { a, b in
            let angA = atan2(Double(a.y) - cy, Double(a.x) - cx)
            let angB = atan2(Double(b.y) - cy, Double(b.x) - cx)
            return angA < angB
        }

        var bestIdx = 0
        var bestSum = Double.greatestFiniteMagnitude
        for (idx, pt) in sorted.enumerated() {
            let s = Double(pt.x + pt.y)
            if s < bestSum {
                bestSum = s
                bestIdx = idx
            }
        }

        let candidate = NormalizedQuad(
            topLeft: sorted[bestIdx],
            topRight: sorted[(bestIdx + 1) % 4],
            bottomRight: sorted[(bestIdx + 2) % 4],
            bottomLeft: sorted[(bestIdx + 3) % 4]
        ).clamped()

        return candidate.isConvex ? candidate : nil
    }
}

public enum AspectPreset: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case auto
    case ratio16x9
    case ratio4x3
    case a4

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return "自动"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        case .a4: return "A4"
        }
    }
}

// MARK: - Perspective Auto-Detection, Zhang–He 2-VP Aspect Recovery & CoreImage Warp

public enum PerspectiveRectifier {
    private struct Vec3 {
        var x: Double
        var y: Double
        var z: Double

        static func - (lhs: Vec3, rhs: Vec3) -> Vec3 {
            Vec3(x: lhs.x - rhs.x, y: lhs.y - rhs.y, z: lhs.z - rhs.z)
        }

        func scaled(_ s: Double) -> Vec3 {
            Vec3(x: x * s, y: y * s, z: z * s)
        }

        func dot(_ other: Vec3) -> Double {
            x * other.x + y * other.y + z * other.z
        }

        func cross(_ other: Vec3) -> Vec3 {
            Vec3(
                x: y * other.z - z * other.y,
                y: z * other.x - x * other.z,
                z: x * other.y - y * other.x
            )
        }
    }

    /// Recovers the true physical `width / height` aspect ratio of a planar rectangle from its projected 2D quad
    /// using Zhang & He (2007) 2-vanishing-point orthogonality with automatic focal-length fallback.
    public static func estimatePhysicalAspectRatio(
        quad: NormalizedQuad,
        imageWidth: Double,
        imageHeight: Double,
        focalLength35mm: Double? = nil
    ) -> Double {
        let W = max(1.0, imageWidth)
        let H = max(1.0, imageHeight)
        let cx = W * 0.5
        let cy = H * 0.5

        let tl = CGPoint(x: Double(quad.topLeft.x) * W, y: Double(quad.topLeft.y) * H)
        let tr = CGPoint(x: Double(quad.topRight.x) * W, y: Double(quad.topRight.y) * H)
        let br = CGPoint(x: Double(quad.bottomRight.x) * W, y: Double(quad.bottomRight.y) * H)
        let bl = CGPoint(x: Double(quad.bottomLeft.x) * W, y: Double(quad.bottomLeft.y) * H)

        let wTop = hypot(Double(tr.x - tl.x), Double(tr.y - tl.y))
        let wBot = hypot(Double(br.x - bl.x), Double(br.y - bl.y))
        let hLeft = hypot(Double(bl.x - tl.x), Double(bl.y - tl.y))
        let hRight = hypot(Double(br.x - tr.x), Double(br.y - tr.y))
        let euclidRatio = min(5.0, max(0.2, max(wTop, wBot) / max(1e-6, max(hLeft, hRight))))

        // Zhang & He vertex convention: m1 = TL, m2 = TR, m3 = BL, m4 = BR
        let m1 = Vec3(x: Double(tl.x) - cx, y: Double(tl.y) - cy, z: 1.0)
        let m2 = Vec3(x: Double(tr.x) - cx, y: Double(tr.y) - cy, z: 1.0)
        let m3 = Vec3(x: Double(bl.x) - cx, y: Double(bl.y) - cy, z: 1.0)
        let m4 = Vec3(x: Double(br.x) - cx, y: Double(br.y) - cy, z: 1.0)

        let denom2 = m2.cross(m4).dot(m3)
        let denom3 = m3.cross(m4).dot(m2)
        guard abs(denom2) > 1e-9, abs(denom3) > 1e-9 else {
            return euclidRatio
        }

        let k2 = m1.cross(m4).dot(m3) / denom2
        let k3 = m1.cross(m4).dot(m2) / denom3
        guard k2.isFinite, k3.isFinite, k2 > 0.05, k3 > 0.05 else {
            return euclidRatio
        }
        let n2 = m2.scaled(k2) - m1
        let n3 = m3.scaled(k3) - m1

        let diag = hypot(W, H)
        let sensorRatio = max(W, H) / max(1.0, min(W, H))
        let looksUncroppedSensor = abs(sensorRatio - (4.0 / 3.0)) <= 0.05 || abs(sensorRatio - (16.0 / 9.0)) <= 0.06
        let f0: Double
        if looksUncroppedSensor, let f35 = focalLength35mm, f35 >= 12.0, f35 <= 200.0 {
            f0 = (f35 / 43.266615) * diag
        } else {
            f0 = 0.78 * max(W, H)
        }

        var fSq = f0 * f0
        let nzProd = n2.z * n3.z
        if abs(nzProd) > 1e-6 {
            let fCandSq = -(n2.x * n3.x + n2.y * n3.y) / nzProd
            if fCandSq > 0 {
                let fCand = fCandSq.squareRoot()
                if fCand >= 0.45 * diag && fCand <= 2.8 * diag {
                    fSq = fCandSq
                }
            }
        }

        let num = n2.x * n2.x + n2.y * n2.y + fSq * n2.z * n2.z
        let den = n3.x * n3.x + n3.y * n3.y + fSq * n3.z * n3.z
        guard den > 1e-9, num > 0 else {
            return euclidRatio
        }
        let ratio = (num / den).squareRoot()
        guard ratio.isFinite else { return euclidRatio }
        return min(5.0, max(0.2, ratio))
    }

    public static func resolveAspectRatio(
        preset: AspectPreset,
        quad: NormalizedQuad,
        imageWidth: Double,
        imageHeight: Double,
        focalLength35mm: Double? = nil
    ) -> Double {
        let autoRatio = estimatePhysicalAspectRatio(
            quad: quad,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            focalLength35mm: focalLength35mm
        )
        switch preset {
        case .auto:
            return autoRatio
        case .ratio16x9:
            return 16.0 / 9.0
        case .ratio4x3:
            return 4.0 / 3.0
        case .a4:
            return autoRatio < 1.0 ? (1.0 / 2.0.squareRoot()) : 2.0.squareRoot()
        }
    }

    /// Detects the primary rectangular document / screen / blackboard quad on an upright `<= 1600px`
    /// `ImageIO` thumbnail via `Vision.VNDetectRectanglesRequest`, falling back to `.defaultInset`.
    public static func detectQuad(imageData: Data, quarterTurnsClockwise: Int = 0) -> NormalizedQuad {
        guard !imageData.isEmpty else { return .defaultInset }
        guard var thumbCG = createUprightThumbnail(from: imageData, maxPixelSize: 1600) else {
            return .defaultInset
        }
        let turns = ((quarterTurnsClockwise % 4) + 4) % 4
        if turns != 0, let rotCG = rotateCGImageClockwise(thumbCG, quarterTurns: turns) {
            thumbCG = rotCG
        }

        func buildRequest(cpuOnly: Bool) -> VNDetectRectanglesRequest {
            let req = VNDetectRectanglesRequest()
            req.maximumObservations = 3
            req.minimumAspectRatio = 0.25
            req.maximumAspectRatio = 1.0
            req.quadratureTolerance = 42.0
            req.minimumSize = 0.15
            req.minimumConfidence = 0.55
            req.usesCPUOnly = cpuOnly
            return req
        }

        var observations: [VNRectangleObservation] = []
        let primaryReq = buildRequest(cpuOnly: false)
        do {
            let handler = VNImageRequestHandler(cgImage: thumbCG, orientation: .up, options: [:])
            try handler.perform([primaryReq])
            observations = primaryReq.results ?? []
        } catch {
            let fallbackReq = buildRequest(cpuOnly: true)
            let handler = VNImageRequestHandler(cgImage: thumbCG, orientation: .up, options: [:])
            try? handler.perform([fallbackReq])
            observations = fallbackReq.results ?? []
        }

        var bestQuad: NormalizedQuad?
        var bestScore: Double = -1.0

        for obs in observations {
            // Convert Vision bottom-left Y-up [0..1] -> upright top-left Y-down [0..1]
            let rawPts = [
                CGPoint(x: obs.topLeft.x, y: 1.0 - obs.topLeft.y),
                CGPoint(x: obs.topRight.x, y: 1.0 - obs.topRight.y),
                CGPoint(x: obs.bottomRight.x, y: 1.0 - obs.bottomRight.y),
                CGPoint(x: obs.bottomLeft.x, y: 1.0 - obs.bottomLeft.y),
            ]
            guard let candidate = NormalizedQuad.canonicalized(from: rawPts) else { continue }
            let area = candidate.normalizedArea
            guard area >= 0.08 && area <= 0.98 else { continue }
            let score = Double(obs.confidence) * area
            if score > bestScore {
                bestScore = score
                bestQuad = candidate
            }
        }

        return bestQuad ?? detectPixelFallbackQuad(cgImage: thumbCG) ?? .defaultInset
    }

    /// Performs EXIF-safe 4-point perspective rectification via `CIPerspectiveCorrection`,
    /// rotating `srcCI` by `quarterTurnsClockwise` FIRST in display space, applying Zhang–He 2-VP aspect-ratio
    /// recovery (or user preset), capping output to `<= maxOutputEdge` (`3808`), optionally running continuous-tone
    /// illumination/glare normalization (`enhance`), and encoding sRGB `image/jpeg` (`q = 0.90`).
    public static func rectify(
        imageData: Data,
        quad: NormalizedQuad,
        quarterTurnsClockwise: Int = 0,
        aspectPreset: AspectPreset = .auto,
        enhance: Bool = false,
        maxOutputEdge: Int = 3808
    ) throws -> Data {
        guard !imageData.isEmpty else {
            throw VaultError.invalidArgument("图片数据为空")
        }
        let workQuad = quad.clamped()
        guard workQuad.isConvex else {
            throw VaultError.invalidArgument("选区四角无效")
        }

        var encodedResult: Data?
        var capturedError: Error?

        autoreleasepool {
            do {
                var (srcCI, focal35) = try loadCappedUprightCIImage(from: imageData, maxInputEdge: 4096)

                // Rotate upright source image FIRST so quad + aspectPreset operate in rotated display space!
                let turns = ((quarterTurnsClockwise % 4) + 4) % 4
                for _ in 0..<turns {
                    let curW = srcCI.extent.width
                    let curH = srcCI.extent.height
                    // 90° clockwise in Y-up CIImage space: (x, y) -> (y, curW - x)
                    let cw = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: curW)
                    srcCI = srcCI
                        .transformed(by: cw)
                        .cropped(to: CGRect(x: 0, y: 0, width: curH, height: curW))
                }
                srcCI = srcCI.transformed(
                    by: CGAffineTransform(translationX: -srcCI.extent.origin.x, y: -srcCI.extent.origin.y)
                )

                let W = srcCI.extent.width
                let H = srcCI.extent.height
                guard W >= 4, H >= 4 else {
                    throw VaultError.invalidArgument("图片尺寸过小")
                }

                let filter = CIFilter.perspectiveCorrection()
                filter.inputImage = srcCI
                filter.topLeft = CGPoint(x: workQuad.topLeft.x * W, y: (1.0 - workQuad.topLeft.y) * H)
                filter.topRight = CGPoint(x: workQuad.topRight.x * W, y: (1.0 - workQuad.topRight.y) * H)
                filter.bottomRight = CGPoint(x: workQuad.bottomRight.x * W, y: (1.0 - workQuad.bottomRight.y) * H)
                filter.bottomLeft = CGPoint(x: workQuad.bottomLeft.x * W, y: (1.0 - workQuad.bottomLeft.y) * H)

                guard var outCI = filter.outputImage else {
                    throw VaultError.corrupt("透视变换失败")
                }

                // Translate CIPerspectiveCorrection output back to .zero BEFORE scaling!
                outCI = outCI.transformed(
                    by: CGAffineTransform(translationX: -outCI.extent.origin.x, y: -outCI.extent.origin.y)
                )
                let rawOutW = max(1.0, outCI.extent.width)
                let rawOutH = max(1.0, outCI.extent.height)

                // Compute target physical dimensions (capped at maxOutputEdge = 3808 so ocr-hub skips resize)
                let wTop = hypot(Double(workQuad.topRight.x - workQuad.topLeft.x) * Double(W), Double(workQuad.topRight.y - workQuad.topLeft.y) * Double(H))
                let wBot = hypot(Double(workQuad.bottomRight.x - workQuad.bottomLeft.x) * Double(W), Double(workQuad.bottomRight.y - workQuad.bottomLeft.y) * Double(H))
                let hLeft = hypot(Double(workQuad.bottomLeft.x - workQuad.topLeft.x) * Double(W), Double(workQuad.bottomLeft.y - workQuad.topLeft.y) * Double(H))
                let hRight = hypot(Double(workQuad.bottomRight.x - workQuad.topRight.x) * Double(W), Double(workQuad.bottomRight.y - workQuad.topRight.y) * Double(H))
                let maxQuadEdge = max(max(wTop, wBot), max(hLeft, hRight))

                let effCap = Double(max(256, min(maxOutputEdge, 4096)))
                let minFloor = min(effCap, 960.0)
                let targetLong = min(effCap, max(minFloor, maxQuadEdge.rounded()))

                let targetRatio = resolveAspectRatio(
                    preset: aspectPreset,
                    quad: workQuad,
                    imageWidth: Double(W),
                    imageHeight: Double(H),
                    focalLength35mm: focal35
                )

                let dstW: CGFloat
                let dstH: CGFloat
                if targetRatio >= 1.0 {
                    dstW = max(1.0, CGFloat(targetLong.rounded()))
                    dstH = max(1.0, CGFloat((targetLong / targetRatio).rounded()))
                } else {
                    dstH = max(1.0, CGFloat(targetLong.rounded()))
                    dstW = max(1.0, CGFloat((targetLong * targetRatio).rounded()))
                }

                let finalCI = outCI
                    .transformed(by: CGAffineTransform(scaleX: dstW / rawOutW, y: dstH / rawOutH))
                    .cropped(to: CGRect(x: 0, y: 0, width: dstW, height: dstH))

                guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
                    throw VaultError.corrupt("色彩空间初始化失败")
                }
                let ciCtx = CIContext(options: [
                    .workingColorSpace: sRGB,
                    .outputColorSpace: sRGB,
                    .cacheIntermediates: false,
                ])
                let renderBounds = CGRect(
                    x: 0,
                    y: 0,
                    width: max(1, Int(finalCI.extent.width.rounded())),
                    height: max(1, Int(finalCI.extent.height.rounded()))
                )
                guard var renderedCG = ciCtx.createCGImage(finalCI, from: renderBounds, format: .RGBA8, colorSpace: sRGB) else {
                    throw VaultError.corrupt("渲染矫正图像失败")
                }

                if enhance, let enhancedCG = applyContinuousToneEnhance(renderedCG, colorSpace: sRGB) {
                    renderedCG = enhancedCG
                }

                guard let jpegData = encodeJpeg(renderedCG, quality: 0.90, maxBytes: 8 * 1024 * 1024) else {
                    throw VaultError.corrupt("编码矫正图像失败")
                }
                encodedResult = jpegData
            } catch {
                capturedError = error
            }
        }

        if let err = capturedError {
            throw err
        }
        guard let out = encodedResult else {
            throw VaultError.corrupt("透视矫正失败")
        }
        return out
    }

    // MARK: - Private ImageIO & Continuous-Tone Illumination Helpers

    private static func rotateCGImageClockwise(_ cgImage: CGImage, quarterTurns: Int) -> CGImage? {
        let t = ((quarterTurns % 4) + 4) % 4
        guard t != 0, let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return cgImage }
        var ci = CIImage(cgImage: cgImage)
        for _ in 0..<t {
            let curW = ci.extent.width
            let curH = ci.extent.height
            let cw = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: curW)
            ci = ci.transformed(by: cw).cropped(to: CGRect(x: 0, y: 0, width: curH, height: curW))
        }
        let ctx = CIContext(options: [.workingColorSpace: sRGB, .outputColorSpace: sRGB, .cacheIntermediates: false])
        return ctx.createCGImage(ci, from: CGRect(x: 0, y: 0, width: ci.extent.width.rounded(), height: ci.extent.height.rounded()))
    }

    private static func createUprightThumbnail(from data: Data, maxPixelSize: Int) -> CGImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
    }

    private static func loadCappedUprightCIImage(from data: Data, maxInputEdge: Int) throws -> (CIImage, Double?) {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary) else {
            throw VaultError.invalidArgument("无法解析图片格式")
        }

        var focal35: Double?
        var pixelMaxEdge = 0
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            pixelMaxEdge = max(pw, ph)
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
               let fVal = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue {
                focal35 = fVal
            }
        }

        let rawCI: CIImage
        if pixelMaxEdge > maxInputEdge || pixelMaxEdge == 0 {
            guard let cappedCG = createUprightThumbnail(from: data, maxPixelSize: maxInputEdge) else {
                throw VaultError.invalidArgument("无法解码图片")
            }
            rawCI = CIImage(cgImage: cappedCG)
        } else if let directCI = CIImage(data: data, options: [.applyOrientationProperty: true]) {
            rawCI = directCI
        } else if let fallbackCG = createUprightThumbnail(from: data, maxPixelSize: maxInputEdge) {
            rawCI = CIImage(cgImage: fallbackCG)
        } else {
            throw VaultError.invalidArgument("无法解码图片")
        }

        let zeroOriginCI = rawCI.transformed(
            by: CGAffineTransform(translationX: -rawCI.extent.origin.x, y: -rawCI.extent.origin.y)
        )
        return (zeroOriginCI, focal35)
    }

    /// Continuous-tone classroom document / blackboard enhancer (never hard-binarizes!):
    /// - Estimates `1/16×` smoothed background illumination field `B(x, y)`.
    /// - Light surfaces (`median(B) >= 125`): local illumination division removing uneven shadows while preserving ink gradients.
    /// - Dark blackboards / dark slides (`median(B) < 125`): suppresses specular glare (`Y > 242`) and smoothly inverts to crisp dark-on-light text.
    private static func applyContinuousToneEnhance(_ cgImage: CGImage, colorSpace: CGColorSpace) -> CGImage? {
        let width = cgImage.width
        let height = cgImage.height
        guard width >= 8, height >= 8 else { return nil }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 255, count: height * bytesPerRow)
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue

        guard let ctx = pixels.withUnsafeMutableBytes({ rawBuf -> CGContext? in
            guard let base = rawBuf.baseAddress else { return nil }
            return CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        }) else {
            return nil
        }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let step = 16
        let gw = max(2, (width + step - 1) / step)
        let gh = max(2, (height + step - 1) / step)
        var grid = [Float](repeating: 200.0, count: gw * gh)

        // Compute 75th-percentile / local max-mean background luma per 16x16 tile
        for gy in 0..<gh {
            let y0 = gy * step
            let y1 = min(height, y0 + step)
            for gx in 0..<gw {
                let x0 = gx * step
                let x1 = min(width, x0 + step)
                var sum: Float = 0
                var maxLuma: Float = 0
                var count: Int = 0
                var y = y0
                while y < y1 {
                    let rowOff = y * bytesPerRow
                    var x = x0
                    while x < x1 {
                        let idx = rowOff + x * 4
                        let luma = 0.299 * Float(pixels[idx]) + 0.587 * Float(pixels[idx + 1]) + 0.114 * Float(pixels[idx + 2])
                        sum += luma
                        if luma > maxLuma { maxLuma = luma }
                        count += 1
                        x += 2
                    }
                    y += 2
                }
                let meanLuma = count > 0 ? (sum / Float(count)) : 200.0
                grid[gy * gw + gx] = 0.65 * meanLuma + 0.35 * maxLuma
            }
        }

        // 2-pass 3x3 box blur on the tiny grid to smooth over large headings/diagrams
        for _ in 0..<2 {
            var nextGrid = grid
            for gy in 0..<gh {
                for gx in 0..<gw {
                    var acc: Float = 0
                    var cnt: Float = 0
                    for dy in -1...1 {
                        let ny = min(gh - 1, max(0, gy + dy))
                        for dx in -1...1 {
                            let nx = min(gw - 1, max(0, gx + dx))
                            acc += grid[ny * gw + nx]
                            cnt += 1
                        }
                    }
                    nextGrid[gy * gw + gx] = acc / cnt
                }
            }
            grid = nextGrid
        }

        let sortedGrid = grid.sorted()
        let medianBg = sortedGrid[sortedGrid.count / 2]
        let isDarkBoard = medianBg < 125.0

        for y in 0..<height {
            let fy = min(Float(gh - 1), max(0.0, (Float(y) + 0.5) / Float(step) - 0.5))
            let gy0 = Int(fy)
            let gy1 = min(gh - 1, gy0 + 1)
            let wy = fy - Float(gy0)
            let rowOff = y * bytesPerRow

            for x in 0..<width {
                let fx = min(Float(gw - 1), max(0.0, (Float(x) + 0.5) / Float(step) - 0.5))
                let gx0 = Int(fx)
                let gx1 = min(gw - 1, gx0 + 1)
                let wx = fx - Float(gx0)

                let b00 = grid[gy0 * gw + gx0]
                let b10 = grid[gy0 * gw + gx1]
                let b01 = grid[gy1 * gw + gx0]
                let b11 = grid[gy1 * gw + gx1]
                let bg = (b00 * (1 - wx) + b10 * wx) * (1 - wy) + (b01 * (1 - wx) + b11 * wx) * wy

                let idx = rowOff + x * 4
                let r = Float(pixels[idx])
                let g = Float(pixels[idx + 1])
                let b = Float(pixels[idx + 2])

                if !isDarkBoard {
                    let denom = max(48.0, bg)
                    let mapChannel = { (c: Float) -> UInt8 in
                        let norm = min(1.0, max(0.0, c / denom))
                        // Gentle S-curve keeping anti-aliased gray transitions continuous
                        let contrasted = min(255.0, max(0.0, (norm - 0.08) / 0.88 * 250.0 + 3.0))
                        return UInt8(contrasted.rounded())
                    }
                    pixels[idx] = mapChannel(r)
                    pixels[idx + 1] = mapChannel(g)
                    pixels[idx + 2] = mapChannel(b)
                } else {
                    let luma = 0.299 * r + 0.587 * g + 0.114 * b
                    // Clamp harsh classroom projector/window glare (> 242) gently toward board foreground
                    let dampedLuma = luma > 242.0 ? (242.0 - (luma - 242.0) * 0.5) : luma
                    let diff = max(0.0, dampedLuma - min(bg, 140.0) * 0.82)
                    let span = max(45.0, 235.0 - min(bg, 140.0) * 0.82)
                    let inkStrength = min(1.0, diff / span)
                    let outVal = UInt8(min(255.0, max(12.0, 250.0 - inkStrength * 228.0)).rounded())
                    pixels[idx] = outVal
                    pixels[idx + 1] = outVal
                    pixels[idx + 2] = outVal
                }
            }
        }

        return pixels.withUnsafeMutableBytes { rawBuf -> CGImage? in
            guard let base = rawBuf.baseAddress,
                  let outCtx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return nil
            }
            return outCtx.makeImage()
        }
    }

    private static func detectPixelFallbackQuad(cgImage: CGImage) -> NormalizedQuad? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW >= 24, srcH >= 24 else { return nil }
        let scale = min(1.0, 320.0 / Double(max(srcW, srcH)))
        let lw = max(24, Int((Double(srcW) * scale).rounded()))
        let lh = max(24, Int((Double(srcH) * scale).rounded()))
        let total = lw * lh
        var rgba = [UInt8](repeating: 0, count: total * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &rgba,
                  width: lw,
                  height: lh,
                  bitsPerComponent: 8,
                  bytesPerRow: lw * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: lw, height: lh))

        var rawY = [Int](repeating: 0, count: total)
        for i in 0..<total {
            let off = i * 4
            rawY[i] = (77 * Int(rgba[off]) + 150 * Int(rgba[off + 1]) + 29 * Int(rgba[off + 2])) >> 8
        }

        let k = [1, 4, 6, 4, 1]
        var tmp = [Int](repeating: 0, count: total)
        var blurY = [Int](repeating: 0, count: total)
        for y in 0..<lh {
            let row = y * lw
            for x in 0..<lw {
                var s = 0
                for d in -2...2 {
                    let nx = min(lw - 1, max(0, x + d))
                    s += rawY[row + nx] * k[d + 2]
                }
                tmp[row + x] = s >> 4
            }
        }
        for y in 0..<lh {
            for x in 0..<lw {
                var s = 0
                for d in -2...2 {
                    let ny = min(lh - 1, max(0, y + d))
                    s += tmp[ny * lw + x] * k[d + 2]
                }
                blurY[y * lw + x] = s >> 4
            }
        }

        var magArr = [Double](repeating: 0, count: total)
        for y in 1..<(lh - 1) {
            for x in 1..<(lw - 1) {
                let idx = y * lw + x
                let tl = blurY[idx - lw - 1], tc = blurY[idx - lw], tr = blurY[idx - lw + 1]
                let ml = blurY[idx - 1],                            mr = blurY[idx + 1]
                let bl = blurY[idx + lw - 1], bc = blurY[idx + lw], br = blurY[idx + lw + 1]
                let gx = Double((tr + 2 * mr + br) - (tl + 2 * ml + bl))
                let gy = Double((bl + 2 * bc + br) - (tl + 2 * tc + tr))
                magArr[idx] = hypot(gx, gy)
            }
        }

        func scoreQuad(_ q: NormalizedQuad) -> Double {
            guard q.isConvex else { return -1.0 }
            let area = q.normalizedArea
            guard area >= 0.08 && area <= 0.96 else { return -1.0 }
            let pts = q.points
            let wDen = Double(max(1, lw - 1))
            let hDen = Double(max(1, lh - 1))
            var gradSum = 0.0
            var contrastSum = 0.0
            var samples = 0
            for e in 0..<4 {
                let p0 = pts[e]
                let p1 = pts[(e + 1) % 4]
                let ex = Double(p1.x - p0.x) * wDen
                let ey = Double(p1.y - p0.y) * hDen
                let len = hypot(ex, ey)
                guard len >= 8.0 else { return -1.0 }
                let nx = -ey / len
                let ny = ex / len
                let steps = max(12, Int(len / 2.0))
                for s in 1..<steps {
                    let t = Double(s) / Double(steps)
                    let px = Double(p0.x) * wDen + ex * t
                    let py = Double(p0.y) * hDen + ey * t
                    let ix = min(lw - 2, max(1, Int(px.rounded())))
                    let iy = min(lh - 2, max(1, Int(py.rounded())))
                    gradSum += magArr[iy * lw + ix]
                    let inX = min(lw - 1, max(0, Int((px + nx * 3.0).rounded())))
                    let inY = min(lh - 1, max(0, Int((py + ny * 3.0).rounded())))
                    let outX = min(lw - 1, max(0, Int((px - nx * 3.0).rounded())))
                    let outY = min(lh - 1, max(0, Int((py - ny * 3.0).rounded())))
                    contrastSum += Double(abs(blurY[inY * lw + inX] - blurY[outY * lw + outX]))
                    samples += 1
                }
            }
            guard samples > 0 else { return -1.0 }
            let meanGrad = gradSum / Double(samples)
            let meanContrast = contrastSum / Double(samples)
            return meanGrad * (1.0 + 0.4 * (meanContrast / 64.0))
        }

        func extractHullQuad(minV: Int, maxV: Int) -> NormalizedQuad? {
            var visited = [Bool](repeating: false, count: total)
            var queue = [Int](repeating: 0, count: total)
            var bestComp: [Int]?
            var bestCount = 0
            let perim = 2 * (lw + lh)

            for start in 0..<total {
                if visited[start] { continue }
                let v = blurY[start]
                if v < minV || v > maxV {
                    visited[start] = true
                    continue
                }
                var head = 0
                var tail = 0
                queue[tail] = start
                tail += 1
                visited[start] = true
                var borderTouches = 0
                while head < tail {
                    let cur = queue[head]
                    head += 1
                    let cy = cur / lw
                    let cx = cur - cy * lw
                    if cx == 0 || cx == lw - 1 || cy == 0 || cy == lh - 1 { borderTouches += 1 }
                    if cx + 1 < lw && !visited[cur + 1] && blurY[cur + 1] >= minV && blurY[cur + 1] <= maxV {
                        visited[cur + 1] = true; queue[tail] = cur + 1; tail += 1
                    }
                    if cx - 1 >= 0 && !visited[cur - 1] && blurY[cur - 1] >= minV && blurY[cur - 1] <= maxV {
                        visited[cur - 1] = true; queue[tail] = cur - 1; tail += 1
                    }
                    if cy + 1 < lh && !visited[cur + lw] && blurY[cur + lw] >= minV && blurY[cur + lw] <= maxV {
                        visited[cur + lw] = true; queue[tail] = cur + lw; tail += 1
                    }
                    if cy - 1 >= 0 && !visited[cur - lw] && blurY[cur - lw] >= minV && blurY[cur - lw] <= maxV {
                        visited[cur - lw] = true; queue[tail] = cur - lw; tail += 1
                    }
                }
                let frac = Double(tail) / Double(total)
                if frac >= 0.08 && frac <= 0.94 && Double(borderTouches) < Double(perim) * 0.68 && tail > bestCount {
                    bestCount = tail
                    bestComp = Array(queue[0..<tail])
                }
            }
            guard let comp = bestComp else { return nil }
            var inComp = [Bool](repeating: false, count: total)
            for idx in comp { inComp[idx] = true }
            let wDen = Double(max(1, lw - 1))
            let hDen = Double(max(1, lh - 1))
            var boundary: [CGPoint] = []
            for idx in comp {
                let cy = idx / lw
                let cx = idx - cy * lw
                let isBnd = cx == 0 || cx == lw - 1 || cy == 0 || cy == lh - 1 ||
                    !inComp[idx - 1] || !inComp[idx + 1] || !inComp[idx - lw] || !inComp[idx + lw]
                if isBnd {
                    boundary.append(CGPoint(x: Double(cx) / wDen, y: Double(cy) / hDen))
                }
            }
            guard boundary.count >= 12 else { return nil }
            let sorted = boundary.sorted { a, b in a.x != b.x ? a.x < b.x : a.y < b.y }
            func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
                (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
            }
            var lower: [CGPoint] = []
            for p in sorted {
                while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
                lower.append(p)
            }
            var upper: [CGPoint] = []
            for p in sorted.reversed() {
                while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
                upper.append(p)
            }
            lower.removeLast()
            upper.removeLast()
            let hull = lower + upper
            guard hull.count >= 4 else { return nil }
            let step = max(1, hull.count / 36)
            var sub: [CGPoint] = []
            var idx = 0
            while idx < hull.count { sub.append(hull[idx]); idx += step }
            guard sub.count >= 4 else { return nil }
            let m = sub.count
            var bestArea = -1.0
            var bestQ: NormalizedQuad?
            for i in 0..<(m - 3) {
                for j in (i + 1)..<(m - 2) {
                    for kIdx in (j + 1)..<(m - 1) {
                        var bestL = kIdx + 1
                        var maxTri: CGFloat = -1
                        for l in (kIdx + 1)..<m {
                            let tri = abs((sub[kIdx].x - sub[i].x) * (sub[l].y - sub[i].y) - (sub[kIdx].y - sub[i].y) * (sub[l].x - sub[i].x))
                            if tri > maxTri { maxTri = tri; bestL = l }
                        }
                        if let cand = NormalizedQuad.canonicalized(from: [sub[i], sub[j], sub[kIdx], sub[bestL]]) {
                            let a = cand.normalizedArea
                            if a > bestArea { bestArea = a; bestQ = cand }
                        }
                    }
                }
            }
            return bestQ
        }

        // Compute Otsu threshold
        var hist = [Int](repeating: 0, count: 256)
        for v in blurY { hist[min(255, max(0, v))] += 1 }
        var sumAll = 0.0
        for i in 0..<256 { sumAll += Double(i * hist[i]) }
        var sumB = 0.0
        var wB = 0.0
        var maxVar = -1.0
        var otsuT = 128
        for t in 0..<256 {
            wB += Double(hist[t])
            if wB <= 0 { continue }
            let wF = Double(total) - wB
            if wF <= 0 { break }
            sumB += Double(t * hist[t])
            let mB = sumB / wB
            let mF = (sumAll - sumB) / wF
            let between = wB * wF * (mB - mF) * (mB - mF)
            if between > maxVar { maxVar = between; otsuT = t }
        }

        var best: NormalizedQuad?
        var bestSc = 36.0
        for (lo, hi) in [(otsuT + 1, 255), (0, otsuT - 1)] {
            if let q = extractHullQuad(minV: lo, maxV: hi) {
                let sc = scoreQuad(q)
                if sc > bestSc { bestSc = sc; best = q }
            }
        }
        return best
    }

    private static func encodeJpeg(_ image: CGImage, quality: Double, maxBytes: Int) -> Data? {
        var q = quality
        while q >= 0.50 {
            let out = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) {
                let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: q]
                CGImageDestinationAddImage(dest, image, opts as CFDictionary)
                if CGImageDestinationFinalize(dest) {
                    let data = out as Data
                    if data.count <= maxBytes || q <= 0.52 {
                        return data
                    }
                }
            }
            q -= 0.12
        }
        return nil
    }
}
