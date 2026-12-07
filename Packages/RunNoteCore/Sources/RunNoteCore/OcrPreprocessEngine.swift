import CoreGraphics
import Foundation
import ImageIO
import PDFKit
#if canImport(Vision)
import Vision
#endif

// MARK: - Preprocessed Image, Padded Slice & Seam Candidate Models (`v4.5.0`)

public struct OcrPreprocessedImage: Sendable {
    public let cgImage: CGImage
    public let originalWidth: Int
    public let originalHeight: Int
    public let didInvertTransparentLightInk: Bool
    public let didInvertDarkMode: Bool
    public let didEnhanceLowContrast: Bool

    public init(
        cgImage: CGImage,
        originalWidth: Int,
        originalHeight: Int,
        didInvertTransparentLightInk: Bool = false,
        didInvertDarkMode: Bool = false,
        didEnhanceLowContrast: Bool = false
    ) {
        self.cgImage = cgImage
        self.originalWidth = originalWidth
        self.originalHeight = originalHeight
        self.didInvertTransparentLightInk = didInvertTransparentLightInk
        self.didInvertDarkMode = didInvertDarkMode
        self.didEnhanceLowContrast = didEnhanceLowContrast
    }
}

public struct OcrPreparedSlice: Sendable {
    public let cgImage: CGImage
    public let paddedWidth: Int
    public let paddedHeight: Int
    public let uprightWidth: Int
    public let uprightHeight: Int
    public let cropX: Int
    public let cropY: Int
    public let cropWidth: Int
    public let cropHeight: Int
    public let scaleX: Double
    public let scaleY: Double
    public let padLeft: Int
    public let padTop: Int

    public init(
        cgImage: CGImage,
        paddedWidth: Int,
        paddedHeight: Int,
        uprightWidth: Int,
        uprightHeight: Int,
        cropX: Int,
        cropY: Int,
        cropWidth: Int,
        cropHeight: Int,
        scaleX: Double,
        scaleY: Double,
        padLeft: Int,
        padTop: Int
    ) {
        self.cgImage = cgImage
        self.paddedWidth = paddedWidth
        self.paddedHeight = paddedHeight
        self.uprightWidth = max(1, uprightWidth)
        self.uprightHeight = max(1, uprightHeight)
        self.cropX = cropX
        self.cropY = cropY
        self.cropWidth = max(1, cropWidth)
        self.cropHeight = max(1, cropHeight)
        self.scaleX = max(1e-6, scaleX)
        self.scaleY = max(1e-6, scaleY)
        self.padLeft = padLeft
        self.padTop = padTop
    }

    /// Maps an Apple `Vision` normalized bottom-left `[0..1]` point in padded-slice space
    /// back to upright whole-image top-left pixel coordinates `[0..uprightWidth] x [0..uprightHeight]`.
    public func mapVisionPointToUprightPixels(_ visionPoint: CGPoint) -> CGPoint {
        let pxX = Double(visionPoint.x) * Double(paddedWidth)
        let pxY = (1.0 - Double(visionPoint.y)) * Double(paddedHeight)

        let cx = min(max(0.0, (pxX - Double(padLeft)) / scaleX), Double(cropWidth))
        let cy = min(max(0.0, (pxY - Double(padTop)) / scaleY), Double(cropHeight))

        let ox = min(max(0.0, cx + Double(cropX)), Double(uprightWidth))
        let oy = min(max(0.0, cy + Double(cropY)), Double(uprightHeight))
        return CGPoint(x: ox, y: oy)
    }

    /// Maps an Apple `Vision` 4-corner quadrilateral (normalized bottom-left Y-up) to upright top-left pixel corners `[TL, TR, BR, BL]`.
    public func mapVisionQuadToUprightPixels(
        topLeft: CGPoint,
        topRight: CGPoint,
        bottomRight: CGPoint,
        bottomLeft: CGPoint
    ) -> [CGPoint] {
        [
            mapVisionPointToUprightPixels(topLeft),
            mapVisionPointToUprightPixels(topRight),
            mapVisionPointToUprightPixels(bottomRight),
            mapVisionPointToUprightPixels(bottomLeft),
        ]
    }

    /// Maps an Apple `Vision` bottom-left normalized `boundingBox` in padded-slice space
    /// back to pixel-accurate normalized top-left `[0..1]` coordinates in original upright image space.
    public func mapVisionBoxToOriginalNormalized(text: String, visionBoundingBox: CGRect) -> OcrLayoutBox {
        let tl = mapVisionPointToUprightPixels(CGPoint(x: visionBoundingBox.minX, y: visionBoundingBox.maxY))
        let br = mapVisionPointToUprightPixels(CGPoint(x: visionBoundingBox.maxX, y: visionBoundingBox.minY))

        let minX = min(Double(tl.x), Double(br.x))
        let maxX = max(Double(tl.x), Double(br.x))
        let minY = min(Double(tl.y), Double(br.y))
        let maxY = max(Double(tl.y), Double(br.y))

        let invW = 1.0 / Double(max(1, uprightWidth))
        let invH = 1.0 / Double(max(1, uprightHeight))
        return OcrLayoutBox(
            text: text,
            x: minX * invW,
            y: minY * invH,
            width: max(0.002, (maxX - minX) * invW),
            height: max(0.002, (maxY - minY) * invH)
        )
    }
}

public struct OcrSliceCandidate: Sendable, Equatable {
    public var x1: Double
    public var y1: Double
    public var x2: Double
    public var y2: Double
    public var corners: [CGPoint]
    public var text: String
    public var score: Double
    public var edgeDist: Double
    public var sliceIndex: Int

    public init(
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        corners: [CGPoint]? = nil,
        text: String,
        score: Double,
        edgeDist: Double,
        sliceIndex: Int
    ) {
        let minX = min(x1, x2)
        let maxX = max(x1, x2)
        let minY = min(y1, y2)
        let maxY = max(y1, y2)
        self.x1 = minX
        self.y1 = minY
        self.x2 = maxX
        self.y2 = maxY
        if let corners, corners.count == 4 {
            self.corners = corners
        } else {
            self.corners = [
                CGPoint(x: minX, y: minY),
                CGPoint(x: maxX, y: minY),
                CGPoint(x: maxX, y: maxY),
                CGPoint(x: minX, y: maxY),
            ]
        }
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.score = score
        self.edgeDist = edgeDist
        self.sliceIndex = sliceIndex
    }
}

public struct OcrRecognizedLine: Sendable, Equatable {
    public var text: String
    public var score: Double
    public var layoutBox: OcrLayoutBox
    public var corners: [CGPoint]

    public init(text: String, score: Double, layoutBox: OcrLayoutBox, corners: [CGPoint] = []) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.score = score
        self.layoutBox = layoutBox
        if corners.count == 4 {
            self.corners = corners
        } else {
            self.corners = [
                CGPoint(x: layoutBox.x, y: layoutBox.y),
                CGPoint(x: layoutBox.maxX, y: layoutBox.y),
                CGPoint(x: layoutBox.maxX, y: layoutBox.maxY),
                CGPoint(x: layoutBox.x, y: layoutBox.maxY),
            ]
        }
    }
}

public struct OcrExtractionOutput: Sendable {
    public let uprightCGImage: CGImage
    public let lines: [OcrRecognizedLine]
    public let boxes: [OcrLayoutBox]
    public let orderedText: String
    public let appliedCoarseRotationDegrees: Int
    public let appliedDeskewDegrees: Double

    public init(
        uprightCGImage: CGImage,
        lines: [OcrRecognizedLine],
        boxes: [OcrLayoutBox],
        orderedText: String,
        appliedCoarseRotationDegrees: Int = 0,
        appliedDeskewDegrees: Double = 0.0
    ) {
        self.uprightCGImage = uprightCGImage
        self.lines = lines
        self.boxes = boxes
        self.orderedText = orderedText
        self.appliedCoarseRotationDegrees = appliedCoarseRotationDegrees
        self.appliedDeskewDegrees = appliedDeskewDegrees
    }
}

// MARK: - High-Precision Pure-CoreGraphics + Vision Preprocessing, Slicing & XY-Cut Engine (`v4.5.0`)

public enum OcrPreprocessEngine {
    public static let defaultPaddingPx: Int = 16
    public static let smallCropTargetHeightPx: Int = 64
    public static let maxSmallCropUpscaleFactor: Double = 2.5
    public static let standardMaxLongEdge: Int = 4096
    public static let ultraLongMaxShortEdge: Int = 2048
    public static let ultraLongMaxLongEdge: Int = 24576
    public static let maxDecodedPixels: Int = 40_000_000

    public static let sliceWindowPx: Int = 2048
    public static let sliceOverlapPx: Int = 256
    public static let sliceStepPx: Int = sliceWindowPx - sliceOverlapPx // 1792
    public static let sliceTriggerMinLongEdge: Int = 2560
    public static let sliceTriggerMinAspectRatio: Double = 2.2

    public static let recognitionLanguages: [String] = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]

    private static let skewMinRadians: Double = 0.8 * .pi / 180.0
    private static let skewMaxRadians: Double = 18.0 * .pi / 180.0

    // MARK: - 1. Lossless Direct `CGImageSource` Decoding, Dark-Mode Inversion & Shadow Contrast Enhancement

    /// Computes a fast downsampled (`<= 256px`) grayscale gradient text-edge energy score (`mean(|dx| + |dy|)`)
    /// so multi-frame animated GIFs automatically select a sharp text-bearing frame instead of a blank/fade-in frame 0.
    public static func computeCGImageTextEdgeEnergy(_ cgImage: CGImage) -> Double {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW >= 2, srcH >= 2 else { return 0.0 }

        let maxDim = 256
        let scale = min(1.0, Double(maxDim) / Double(max(srcW, srcH)))
        let dstW = max(2, Int((Double(srcW) * scale).rounded()))
        let dstH = max(2, Int((Double(srcH) * scale).rounded()))

        let graySpace = CGColorSpaceCreateDeviceGray()
        var gray = [UInt8](repeating: 128, count: dstW * dstH)
        let drewOk: Bool = gray.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: dstW,
                      height: dstH,
                      bitsPerComponent: 8,
                      bytesPerRow: dstW,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.setFillColor(gray: 0.5, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            return true
        }
        guard drewOk else { return 0.0 }

        var totalGrad: Int64 = 0
        for y in 0..<(dstH - 1) {
            let rowOff = y * dstW
            let nextRowOff = (y + 1) * dstW
            for x in 0..<(dstW - 1) {
                let center = Int(gray[rowOff + x])
                let dx = abs(Int(gray[rowOff + x + 1]) - center)
                let dy = abs(Int(gray[nextRowOff + x]) - center)
                totalGrad += Int64(dx + dy)
            }
        }
        let pairCount = max(1, (dstW - 1) * (dstH - 1))
        return Double(totalGrad) / Double(pairCount)
    }

    /// Decodes raw image bytes directly into an EXIF-oriented `sRGB` `CGImage` without any intermediate JPEG re-encoding,
    /// selecting the sharpest sampled frame for multi-frame animated GIFs and applying transparent light-ink inversion,
    /// dark-mode UI auto-inversion, and shadowed document contrast normalization.
    public static func decodeAndNormalizeImage(
        _ imageData: Data,
        enhanceLowContrast: Bool = true
    ) throws -> OcrPreprocessedImage {
        guard !imageData.isEmpty else {
            throw VaultError.invalidArgument("图片数据无效")
        }
        return try autoreleasepool {
            let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(imageData as CFData, srcOpts as CFDictionary) else {
                throw VaultError.invalidArgument("图片数据无效")
            }
            let totalCount = CGImageSourceGetCount(source)
            guard totalCount > 0,
                  let firstCG = CGImageSourceCreateImageAtIndex(source, 0, srcOpts as CFDictionary),
                  firstCG.width > 0,
                  firstCG.height > 0 else {
                throw VaultError.invalidArgument("图片数据无效")
            }

            var selectedIndex = 0
            var selectedCG = firstCG
            if totalCount > 1 {
                let rawCandidates = [0, totalCount / 4, totalCount / 2, (3 * totalCount) / 4, totalCount - 1]
                var sampleIndices: [Int] = []
                for idx in rawCandidates where idx >= 0 && idx < totalCount && !sampleIndices.contains(idx) {
                    sampleIndices.append(idx)
                }
                let minPixels = max(1, (firstCG.width * firstCG.height) / 2)
                var bestEnergy = computeCGImageTextEdgeEnergy(firstCG)
                for idx in sampleIndices where idx != 0 {
                    if let candCG = CGImageSourceCreateImageAtIndex(source, idx, srcOpts as CFDictionary),
                       candCG.width > 0,
                       candCG.height > 0,
                       (candCG.width * candCG.height) >= minPixels {
                        let energy = computeCGImageTextEdgeEnergy(candCG)
                        if energy > bestEnergy + 1e-6 {
                            bestEnergy = energy
                            selectedIndex = idx
                            selectedCG = candCG
                        }
                    }
                }
            }

            let props = CGImageSourceCopyPropertiesAtIndex(source, selectedIndex, nil) as? [CFString: Any]
            let exifOrientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            return try normalizeCGImageForOcr(
                selectedCG,
                exifOrientation: exifOrientation,
                enhanceLowContrast: enhanceLowContrast
            )
        }
    }

    /// Applies EXIF upright orientation, transparent light-ink auto-inversion, dark-mode UI auto-inversion,
    /// and adaptive low-contrast shadowed document enhancement directly in an `sRGB` pixel buffer.
    public static func normalizeCGImageForOcr(
        _ rawCG: CGImage,
        exifOrientation: Int = 1,
        enhanceLowContrast: Bool = true
    ) throws -> OcrPreprocessedImage {
        guard rawCG.width > 0, rawCG.height > 0 else {
            throw VaultError.invalidArgument("图片尺寸无效")
        }
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw VaultError.corrupt("色彩空间初始化失败")
        }

        let swapDims = (5...8).contains(exifOrientation)
        let orientedW = swapDims ? rawCG.height : rawCG.width
        let orientedH = swapDims ? rawCG.width : rawCG.height
        let longSide = max(orientedW, orientedH)
        let shortSide = max(1, min(orientedW, orientedH))
        let isUltraLong = longSide > sliceTriggerMinLongEdge
            && (Double(longSide) / Double(shortSide)) >= sliceTriggerMinAspectRatio

        var scale = 1.0
        if isUltraLong {
            if shortSide > ultraLongMaxShortEdge {
                scale = min(scale, Double(ultraLongMaxShortEdge) / Double(shortSide))
            }
            if longSide > ultraLongMaxLongEdge {
                scale = min(scale, Double(ultraLongMaxLongEdge) / Double(longSide))
            }
        } else if longSide > standardMaxLongEdge {
            scale = min(scale, Double(standardMaxLongEdge) / Double(longSide))
        }
        let estPixels = Double(orientedW) * scale * Double(orientedH) * scale
        if estPixels > Double(maxDecodedPixels) {
            scale = min(scale, (Double(maxDecodedPixels) / Double(max(1, orientedW * orientedH))).squareRoot())
        }

        let dstW = max(1, Int((Double(orientedW) * scale).rounded()))
        let dstH = max(1, Int((Double(orientedH) * scale).rounded()))
        let totalPx = dstW * dstH
        let bytesPerRow = dstW * 4

        let hasAlpha: Bool = {
            switch rawCG.alphaInfo {
            case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
                return true
            default:
                return false
            }
        }()

        var rgba = [UInt8](repeating: hasAlpha ? 0 : 255, count: totalPx * 4)
        let drawBitmapInfo = hasAlpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue

        let drewOk: Bool = rgba.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: dstW,
                      height: dstH,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: sRGB,
                      bitmapInfo: drawBitmapInfo
                  ) else {
                return false
            }
            if !hasAlpha {
                ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
            }
            ctx.interpolationQuality = .high
            applyExifTransform(ctx: ctx, orientation: exifOrientation, dstW: CGFloat(dstW), dstH: CGFloat(dstH))
            let drawRect = swapDims
                ? CGRect(x: 0, y: 0, width: CGFloat(dstH), height: CGFloat(dstW))
                : CGRect(x: 0, y: 0, width: CGFloat(dstW), height: CGFloat(dstH))
            ctx.draw(rawCG, in: drawRect)
            return true
        }
        guard drewOk else {
            throw VaultError.corrupt("解码图像失败")
        }

        // 1a. Transparent canvas compositing & light-ink-on-transparent auto-inversion (`ocr-hub` `_composite_to_rgb`)
        var didInvertTransparentLightInk = false
        if hasAlpha {
            didInvertTransparentLightInk = compositePremultipliedAlphaToOpaqueInPlace(
                &rgba,
                totalPixels: totalPx
            )
        }

        // 1b. Dark-mode UI screenshot auto-inversion (`ocr-hub` `maybe_invert_dark_mode`)
        var didInvertDarkMode = false
        var didEnhanceLowContrast = false

        let stats = computeSampledImageStats(rgba: rgba, width: dstW, height: dstH)
        if !didInvertTransparentLightInk {
            if stats.medianLuma < 75.0
                && (stats.p98Luma - stats.medianLuma) > 65.0
                && stats.darkFractionUnder90 >= 0.55 {
                invertRgbInPlace(&rgba, totalPixels: totalPx)
                didInvertDarkMode = true
            }
        }

        // 1c. Adaptive low-contrast / uneven-shadow camera document photo enhancement
        if enhanceLowContrast && !didInvertTransparentLightInk && !didInvertDarkMode {
            didEnhanceLowContrast = maybeEnhanceLowContrastDocumentInPlace(
                &rgba,
                width: dstW,
                height: dstH,
                stats: stats
            )
        }

        guard let outCG = makeOpaqueSRGBImage(from: &rgba, width: dstW, height: dstH, colorSpace: sRGB) else {
            throw VaultError.corrupt("构建预处理图像失败")
        }

        return OcrPreprocessedImage(
            cgImage: outCG,
            originalWidth: orientedW,
            originalHeight: orientedH,
            didInvertTransparentLightInk: didInvertTransparentLightInk,
            didInvertDarkMode: didInvertDarkMode,
            didEnhanceLowContrast: didEnhanceLowContrast
        )
    }

    private static func compositePremultipliedAlphaToOpaqueInPlace(
        _ rgba: inout [UInt8],
        totalPixels: Int
    ) -> Bool {
        guard totalPixels > 0 else { return false }
        var opaqueCount = 0
        for i in 0..<totalPixels {
            if rgba[i * 4 + 3] >= 32 {
                opaqueCount += 1
            }
        }

        var shouldInvertLightStrokes = false
        if opaqueCount > 0 && opaqueCount < Int(Double(totalPixels) * 0.45) {
            let sampleStride = max(1, opaqueCount / 65536)
            var lums: [Float] = []
            lums.reserveCapacity(min(opaqueCount, 65536) + 16)
            var sumLum: Double = 0.0
            var darkUnder100 = 0
            var seenOpaque = 0

            for i in 0..<totalPixels {
                let off = i * 4
                let a = rgba[off + 3]
                guard a >= 32 else { continue }
                seenOpaque += 1
                if sampleStride > 1 && (seenOpaque % sampleStride) != 0 {
                    continue
                }
                let invA = 255.0 / Float(a)
                let r = min(255.0, Float(rgba[off]) * invA)
                let g = min(255.0, Float(rgba[off + 1]) * invA)
                let b = min(255.0, Float(rgba[off + 2]) * invA)
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                lums.append(lum)
                sumLum += Double(lum)
                if lum < 100.0 {
                    darkUnder100 += 1
                }
            }

            if !lums.isEmpty {
                lums.sort()
                let meanLum = sumLum / Double(lums.count)
                let p10 = Double(percentileFromSorted(lums, q: 0.10))
                let p02 = Double(percentileFromSorted(lums, q: 0.02))
                let darkRatio = Double(darkUnder100) / Double(lums.count)
                if meanLum > 215.0 && p10 > 190.0 && darkRatio < 0.002 && p02 > 150.0 {
                    shouldInvertLightStrokes = true
                }
            }
        }

        if shouldInvertLightStrokes {
            // Composite premultiplied RGBA onto black (0,0,0) -> (rPre, gPre, bPre), then invert (255 - cPre)
            for i in 0..<totalPixels {
                let off = i * 4
                rgba[off] = 255 &- rgba[off]
                rgba[off + 1] = 255 &- rgba[off + 1]
                rgba[off + 2] = 255 &- rgba[off + 2]
                rgba[off + 3] = 255
            }
            return true
        } else {
            // Composite premultiplied RGBA onto white (255,255,255): cOut = cPre + (255 - a)
            for i in 0..<totalPixels {
                let off = i * 4
                let addWhite = 255 - Int(rgba[off + 3])
                if addWhite > 0 {
                    rgba[off] = UInt8(min(255, Int(rgba[off]) + addWhite))
                    rgba[off + 1] = UInt8(min(255, Int(rgba[off + 1]) + addWhite))
                    rgba[off + 2] = UInt8(min(255, Int(rgba[off + 2]) + addWhite))
                }
                rgba[off + 3] = 255
            }
            return false
        }
    }

    private static func invertRgbInPlace(_ rgba: inout [UInt8], totalPixels: Int) {
        for i in 0..<totalPixels {
            let off = i * 4
            rgba[off] = 255 &- rgba[off]
            rgba[off + 1] = 255 &- rgba[off + 1]
            rgba[off + 2] = 255 &- rgba[off + 2]
            rgba[off + 3] = 255
        }
    }

    private struct SampledImageStats {
        var medianLuma: Double
        var p02Luma: Double
        var p05Luma: Double
        var p95Luma: Double
        var p98Luma: Double
        var darkFractionUnder90: Double
        var meanChroma: Double
        var tileBgSpread: Double
    }

    private static func computeSampledImageStats(rgba: [UInt8], width: Int, height: Int) -> SampledImageStats {
        guard width > 0, height > 0 else {
            return SampledImageStats(
                medianLuma: 255,
                p02Luma: 255,
                p05Luma: 255,
                p95Luma: 255,
                p98Luma: 255,
                darkFractionUnder90: 0,
                meanChroma: 0,
                tileBgSpread: 0
            )
        }

        let step = (width >= 32 && height >= 32) ? 4 : 1
        // 0.1-luma fixed-point histogram (2551 bins: 0.0 ... 255.0)
        let binCount = 2551
        var hist = [Int](repeating: 0, count: binCount)
        var sampleCount = 0
        var darkUnder90 = 0
        var chromaSum: Double = 0.0

        let tileSize = 64
        let tw = max(1, (width + tileSize - 1) / tileSize)
        let th = max(1, (height + tileSize - 1) / tileSize)
        var tileSum = [Double](repeating: 0.0, count: tw * th)
        var tileMax = [Double](repeating: 0.0, count: tw * th)
        var tileCnt = [Int](repeating: 0, count: tw * th)

        var y = 0
        while y < height {
            let rowOff = y * width * 4
            let ty = min(th - 1, y / tileSize)
            var x = 0
            while x < width {
                let off = rowOff + x * 4
                let r = Double(rgba[off])
                let g = Double(rgba[off + 1])
                let b = Double(rgba[off + 2])
                let luma = 0.299 * r + 0.587 * g + 0.114 * b
                let bin = min(binCount - 1, max(0, Int((luma * 10.0).rounded())))
                hist[bin] += 1
                sampleCount += 1
                if luma < 90.0 {
                    darkUnder90 += 1
                }
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                chromaSum += (maxC - minC)

                let tIdx = ty * tw + min(tw - 1, x / tileSize)
                tileSum[tIdx] += luma
                if luma > tileMax[tIdx] { tileMax[tIdx] = luma }
                tileCnt[tIdx] += 1

                x += step
            }
            y += step
        }

        func histPercentile(_ q: Double) -> Double {
            guard sampleCount > 0 else { return 255.0 }
            let target = max(1, min(sampleCount, Int((Double(sampleCount) * q).rounded(.up))))
            var acc = 0
            for idx in 0..<binCount {
                acc += hist[idx]
                if acc >= target {
                    return Double(idx) * 0.1
                }
            }
            return 255.0
        }

        var tileBgs: [Double] = []
        tileBgs.reserveCapacity(tw * th)
        for i in 0..<(tw * th) where tileCnt[i] >= 4 {
            let meanL = tileSum[i] / Double(tileCnt[i])
            tileBgs.append(0.55 * meanL + 0.45 * tileMax[i])
        }
        let tileSpread: Double
        if tileBgs.count >= 4 {
            tileBgs.sort()
            let lo = tileBgs[max(0, Int(Double(tileBgs.count - 1) * 0.10))]
            let hi = tileBgs[min(tileBgs.count - 1, Int(Double(tileBgs.count - 1) * 0.90))]
            tileSpread = max(0.0, hi - lo)
        } else {
            tileSpread = 0.0
        }

        return SampledImageStats(
            medianLuma: histPercentile(0.50),
            p02Luma: histPercentile(0.02),
            p05Luma: histPercentile(0.05),
            p95Luma: histPercentile(0.95),
            p98Luma: histPercentile(0.98),
            darkFractionUnder90: sampleCount > 0 ? (Double(darkUnder90) / Double(sampleCount)) : 0.0,
            meanChroma: sampleCount > 0 ? (chromaSum / Double(sampleCount)) : 0.0,
            tileBgSpread: tileSpread
        )
    }

    private static func maybeEnhanceLowContrastDocumentInPlace(
        _ rgba: inout [UInt8],
        width: Int,
        height: Int,
        stats: SampledImageStats
    ) -> Bool {
        guard width >= 16, height >= 16 else { return false }
        // Crisp digital white-background UI screenshots have medianLuma >= 235 and exit immediately untouched
        guard stats.medianLuma >= 85.0 && stats.medianLuma <= 222.0 else { return false }
        guard stats.meanChroma <= 28.0 else { return false }
        guard (stats.p95Luma - stats.p02Luma) >= 12.0 else { return false }

        let lowDynamicRange = (stats.p95Luma - stats.p05Luma) < 115.0
        let unevenShadow = stats.tileBgSpread >= 24.0
        guard lowDynamicRange || unevenShadow else { return false }

        // 1. Estimate 32x32 local background illumination field
        let step = 32
        let gw = max(2, (width + step - 1) / step)
        let gh = max(2, (height + step - 1) / step)
        var bgGrid = [Float](repeating: Float(stats.medianLuma), count: gw * gh)

        for gy in 0..<gh {
            let y0 = gy * step
            let y1 = min(height, y0 + step)
            for gx in 0..<gw {
                let x0 = gx * step
                let x1 = min(width, x0 + step)
                var sum: Float = 0
                var maxL: Float = 0
                var cnt: Int = 0
                var y = y0
                while y < y1 {
                    let rowOff = y * width * 4
                    var x = x0
                    while x < x1 {
                        let off = rowOff + x * 4
                        let lum = 0.299 * Float(rgba[off]) + 0.587 * Float(rgba[off + 1]) + 0.114 * Float(rgba[off + 2])
                        sum += lum
                        if lum > maxL { maxL = lum }
                        cnt += 1
                        x += 2
                    }
                    y += 2
                }
                if cnt > 0 {
                    let meanL = sum / Float(cnt)
                    bgGrid[gy * gw + gx] = 0.50 * meanL + 0.50 * maxL
                }
            }
        }

        // Smooth background field with 2-pass 3x3 box blur so text strokes never induce local halos
        for _ in 0..<2 {
            var next = bgGrid
            for gy in 0..<gh {
                for gx in 0..<gw {
                    var acc: Float = 0
                    var cnt: Float = 0
                    for dy in -1...1 {
                        let ny = min(gh - 1, max(0, gy + dy))
                        for dx in -1...1 {
                            let nx = min(gw - 1, max(0, gx + dx))
                            acc += bgGrid[ny * gw + nx]
                            cnt += 1
                        }
                    }
                    next[gy * gw + gx] = acc / cnt
                }
            }
            bgGrid = next
        }

        // 2. Illumination division + histogram collection for percentile stretch
        let totalPx = width * height
        var flatLuma = [Float](repeating: 245.0, count: totalPx)
        var hist256 = [Int](repeating: 0, count: 256)

        for y in 0..<height {
            let fy = min(Float(gh - 1), max(0.0, (Float(y) + 0.5) / Float(step) - 0.5))
            let gy0 = Int(fy)
            let gy1 = min(gh - 1, gy0 + 1)
            let wy = fy - Float(gy0)
            let rowPx = y * width

            for x in 0..<width {
                let fx = min(Float(gw - 1), max(0.0, (Float(x) + 0.5) / Float(step) - 0.5))
                let gx0 = Int(fx)
                let gx1 = min(gw - 1, gx0 + 1)
                let wx = fx - Float(gx0)

                let b00 = bgGrid[gy0 * gw + gx0]
                let b10 = bgGrid[gy0 * gw + gx1]
                let b01 = bgGrid[gy1 * gw + gx0]
                let b11 = bgGrid[gy1 * gw + gx1]
                let bg = (b00 * (1.0 - wx) + b10 * wx) * (1.0 - wy) + (b01 * (1.0 - wx) + b11 * wx) * wy

                let off = (rowPx + x) * 4
                let rawL = 0.299 * Float(rgba[off]) + 0.587 * Float(rgba[off + 1]) + 0.114 * Float(rgba[off + 2])
                let norm = min(255.0, max(0.0, (rawL / max(42.0, bg)) * 245.0))
                flatLuma[rowPx + x] = norm
                hist256[min(255, max(0, Int(norm.rounded())))] += 1
            }
        }

        func hist256Percentile(_ q: Double) -> Float {
            let target = max(1, min(totalPx, Int((Double(totalPx) * q).rounded(.up))))
            var acc = 0
            for i in 0..<256 {
                acc += hist256[i]
                if acc >= target {
                    return Float(i)
                }
            }
            return 255.0
        }

        let lowPt: Float = min(110.0, hist256Percentile(0.006))
        let highPt: Float = max(228.0, max(lowPt + 30.0, hist256Percentile(0.92)))
        let invSpan: Float = 1.0 / max(24.0, highPt - lowPt)

        var stretched = [Float](repeating: 252.0, count: totalPx)
        for i in 0..<totalPx {
            let t = min(1.0, max(0.0, (flatLuma[i] - lowPt) * invSpan))
            stretched[i] = 6.0 + t * 246.0
        }

        // 3. Subtle 3x3 unsharp micro-contrast boost (`amount = 0.28`)
        let amount: Float = 0.28
        for y in 0..<height {
            let ym1 = max(0, y - 1) * width
            let y0 = y * width
            let yp1 = min(height - 1, y + 1) * width
            for x in 0..<width {
                let xm1 = max(0, x - 1)
                let xp1 = min(width - 1, x + 1)
                let center = stretched[y0 + x]
                let sum9 = stretched[ym1 + xm1] + stretched[ym1 + x] + stretched[ym1 + xp1]
                    + stretched[y0 + xm1] + center + stretched[y0 + xp1]
                    + stretched[yp1 + xm1] + stretched[yp1 + x] + stretched[yp1 + xp1]
                let localMean = sum9 * (1.0 / 9.0)
                let boosted = min(255.0, max(0.0, center + amount * (center - localMean)))
                let outByte = UInt8(boosted.rounded())
                let off = (y0 + x) * 4
                rgba[off] = outByte
                rgba[off + 1] = outByte
                rgba[off + 2] = outByte
                rgba[off + 3] = 255
            }
        }
        return true
    }

    // MARK: - 2. Small-Crop Upscaling (`< 64px` -> up to `2.5x`) + `16px` White Border Padding

    public static func preparePaddedSlice(
        _ cropCG: CGImage,
        uprightWidth: Int? = nil,
        uprightHeight: Int? = nil,
        cropX: Int = 0,
        cropY: Int = 0,
        paddingPx: Int = defaultPaddingPx,
        maxSide: Int = standardMaxLongEdge
    ) throws -> OcrPreparedSlice {
        let cropW = cropCG.width
        let cropH = cropCG.height
        guard cropW > 0, cropH > 0 else {
            throw VaultError.invalidArgument("切片尺寸无效")
        }
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw VaultError.corrupt("色彩空间初始化失败")
        }

        let pad = max(0, paddingPx)
        let maxPaddedSide = max(96, maxSide)
        let maxContentSide = max(32, maxPaddedSide - 2 * pad)

        var scale = 1.0
        if cropH < smallCropTargetHeightPx {
            scale = min(maxSmallCropUpscaleFactor, Double(smallCropTargetHeightPx) / Double(cropH))
        }
        if Double(max(cropW, cropH)) * scale > Double(maxContentSide) {
            scale = Double(maxContentSide) / Double(max(cropW, cropH))
        }

        let scaledW: Int
        let scaledH: Int
        if abs(scale - 1.0) > 1e-6 {
            scaledW = min(maxContentSide, max(1, Int((Double(cropW) * scale).rounded())))
            scaledH = min(maxContentSide, max(1, Int((Double(cropH) * scale).rounded())))
        } else {
            scaledW = cropW
            scaledH = cropH
        }

        let scaleX = Double(scaledW) / Double(cropW)
        let scaleY = Double(scaledH) / Double(cropH)
        let paddedW = scaledW + 2 * pad
        let paddedH = scaledH + 2 * pad

        guard let ctx = CGContext(
            data: nil,
            width: paddedW,
            height: paddedH,
            bitsPerComponent: 8,
            bytesPerRow: paddedW * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw VaultError.corrupt("分配边框画布失败")
        }

        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: paddedW, height: paddedH))
        ctx.interpolationQuality = .high
        ctx.draw(cropCG, in: CGRect(x: pad, y: pad, width: scaledW, height: scaledH))

        guard let paddedCG = ctx.makeImage() else {
            throw VaultError.corrupt("生成边框图像失败")
        }

        return OcrPreparedSlice(
            cgImage: paddedCG,
            paddedWidth: paddedW,
            paddedHeight: paddedH,
            uprightWidth: uprightWidth ?? cropW,
            uprightHeight: uprightHeight ?? cropH,
            cropX: cropX,
            cropY: cropY,
            cropWidth: cropW,
            cropHeight: cropH,
            scaleX: scaleX,
            scaleY: scaleY,
            padLeft: pad,
            padTop: pad
        )
    }

    // MARK: - 3. `ocr-hub` Overlapped `2048px / 256px` Seam Deduplication

    /// Computes sliding-window intervals `(start, end)` along `axisLength` using `window = 2048` and `overlap = 256` (`step = 1792`).
    public static func computeSliceIntervals(
        axisLength: Int,
        window: Int = sliceWindowPx,
        overlap: Int = sliceOverlapPx
    ) -> (intervals: [(start: Int, end: Int)], cuts: [Double]) {
        guard axisLength > 0 else { return ([], []) }
        let safeWindow = max(256, window)
        let safeOverlap = max(0, min(safeWindow / 2, overlap))
        let step = max(128, safeWindow - safeOverlap)

        var intervals: [(start: Int, end: Int)] = []
        var pos = 0
        while pos < axisLength {
            let end = min(axisLength, pos + safeWindow)
            intervals.append((pos, end))
            if end >= axisLength {
                break
            }
            pos += step
        }

        var cuts: [Double] = []
        if intervals.count >= 2 {
            cuts.reserveCapacity(intervals.count - 1)
            for i in 0..<(intervals.count - 1) {
                cuts.append(0.5 * Double(intervals[i + 1].start + intervals[i].end))
            }
        }
        return (intervals, cuts)
    }

    /// Deduplicates overlapping OCR boxes across `[cut - 256, cut + 256]` slice seam bands,
    /// preferring boxes farther from interior slice edges, then higher Vision confidence, then longer text.
    public static func deduplicateSeamCandidates(
        _ candidates: [OcrSliceCandidate],
        cuts: [Double],
        vertical: Bool = true,
        seamOverlap: Double = Double(sliceOverlapPx)
    ) -> [OcrSliceCandidate] {
        guard candidates.count > 1, !cuts.isEmpty else {
            return candidates
        }

        func inSeam(_ c: OcrSliceCandidate) -> Bool {
            let cAxis = vertical ? 0.5 * (c.y1 + c.y2) : 0.5 * (c.x1 + c.x2)
            return cuts.contains { abs(cAxis - $0) <= seamOverlap }
        }

        let ordered = candidates.sorted { a, b in
            if abs(a.edgeDist - b.edgeDist) > 1e-6 {
                return a.edgeDist > b.edgeDist
            }
            if abs(a.score - b.score) > 1e-6 {
                return a.score > b.score
            }
            return a.text.count > b.text.count
        }

        var kept: [OcrSliceCandidate] = []
        kept.reserveCapacity(ordered.count)

        for cand in ordered {
            let areaA = max(1e-6, (cand.x2 - cand.x1) * (cand.y2 - cand.y1))
            let candInSeam = inSeam(cand)
            var isDuplicate = false

            for prev in kept {
                if prev.sliceIndex == cand.sliceIndex {
                    continue
                }
                if !(candInSeam || inSeam(prev)) {
                    continue
                }

                let ix1 = max(cand.x1, prev.x1)
                let iy1 = max(cand.y1, prev.y1)
                let ix2 = min(cand.x2, prev.x2)
                let iy2 = min(cand.y2, prev.y2)
                if ix2 <= ix1 || iy2 <= iy1 {
                    continue
                }

                let inter = (ix2 - ix1) * (iy2 - iy1)
                let areaB = max(1e-6, (prev.x2 - prev.x1) * (prev.y2 - prev.y1))
                let iou = inter / max(1e-6, areaA + areaB - inter)
                if iou > 0.45 {
                    isDuplicate = true
                    break
                }

                let containment = inter / max(1e-6, min(areaA, areaB))
                if containment > 0.65 {
                    let yOv = (iy2 - iy1) / max(1e-6, min(cand.y2 - cand.y1, prev.y2 - prev.y1))
                    let xOv = (ix2 - ix1) / max(1e-6, min(cand.x2 - cand.x1, prev.x2 - prev.x1))
                    let spanOv = vertical ? yOv : xOv
                    if spanOv > 0.50 || normalizedTextSimilarity(cand.text, prev.text) >= 0.60 {
                        isDuplicate = true
                        break
                    }
                }
            }

            if !isDuplicate {
                kept.append(cand)
            }
        }
        return kept
    }

    /// Normalized character edit/LCS similarity in `[0.0 ... 1.0]`.
    public static func normalizedTextSimilarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1.0 }
        let ca = Array(a)
        let cb = Array(b)
        guard !ca.isEmpty, !cb.isEmpty else { return 0.0 }

        let n = ca.count
        let m = cb.count
        var prev = [Int](repeating: 0, count: m + 1)
        var curr = [Int](repeating: 0, count: m + 1)

        for i in 1...n {
            curr[0] = 0
            let chA = ca[i - 1]
            for j in 1...m {
                if chA == cb[j - 1] {
                    curr[j] = prev[j - 1] + 1
                } else {
                    curr[j] = max(prev[j], curr[j - 1])
                }
            }
            swap(&prev, &curr)
        }
        let lcs = prev[m]
        return (2.0 * Double(lcs)) / Double(n + m)
    }

    // MARK: - 4. Unified Vision Box Extractor (Coarse `0/90/180/270` Auto-Orient + Fine Deskew + Sliced / Single Pass)

    public static func extractFromImageData(
        _ imageData: Data,
        enableAutoOrient: Bool = true,
        enableDeskew: Bool = true,
        enhanceLowContrast: Bool = true
    ) throws -> OcrExtractionOutput {
        let pre = try decodeAndNormalizeImage(imageData, enhanceLowContrast: enhanceLowContrast)
        return try extractFromPreprocessedCGImage(
            pre.cgImage,
            enableAutoOrient: enableAutoOrient,
            enableDeskew: enableDeskew
        )
    }

    public static func extractFromPreprocessedCGImage(
        _ inputCG: CGImage,
        enableAutoOrient: Bool = true,
        enableDeskew: Bool = true
    ) throws -> OcrExtractionOutput {
        #if canImport(Vision)
        var workCG = inputCG
        var appliedCoarseDeg = 0
        var appliedDeskewDeg = 0.0

        let initW = workCG.width
        let initH = workCG.height
        let initLong = max(initW, initH)
        let initShort = max(1, min(initW, initH))
        let initAspect = Double(initLong) / Double(initShort)
        let isSliced = initLong > sliceTriggerMinLongEdge && initAspect >= sliceTriggerMinAspectRatio

        if !isSliced {
            var prep = try preparePaddedSlice(workCG)
            var obs = try performVisionTextRecognition(on: prep.cgImage)

            // 4a. Coarse 90°/180°/270° auto-orientation recovery when `.up` yields empty, low-confidence, or sideways fragments
            if enableAutoOrient && initAspect <= 5.0 && initShort >= 64 && needsCoarseOrientationProbe(obs) {
                if let bestDeg = probeBestClockwiseRotation(on: workCG, baselineObservations: obs),
                   bestDeg != 0,
                   let rotatedCG = rotateCGImageClockwise(workCG, degrees: bestDeg) {
                    workCG = rotatedCG
                    appliedCoarseDeg = bestDeg
                    prep = try preparePaddedSlice(workCG)
                    obs = try performVisionTextRecognition(on: prep.cgImage)
                }
            }

            // 4b. Fine-angle deskew (`0.8° <= |angle| <= 18.0°`)
            if enableDeskew && min(workCG.width, workCG.height) >= 80 {
                var skewRad: Double = estimateVisionBaselineSkewRadians(
                    observations: obs,
                    imageWidth: Double(prep.paddedWidth),
                    imageHeight: Double(prep.paddedHeight)
                )
                if abs(skewRad) < skewMinRadians {
                    skewRad = detectHorizonSkewRadians(on: workCG)
                }
                let skewDeg = skewRad * 180.0 / .pi
                if abs(skewDeg) >= 0.8 && abs(skewDeg) <= 18.0,
                   let deskewedCG = rotateCGImageArbitraryRadians(workCG, radians: -skewRad) {
                    workCG = deskewedCG
                    appliedDeskewDeg = -skewDeg
                    prep = try preparePaddedSlice(workCG)
                    obs = try performVisionTextRecognition(on: prep.cgImage)
                }
            }

            let rawLines = mapVisionObservationsToLines(obs, prepared: prep)
            let ordered = sortRecognizedLinesReadingOrderXYCut(
                rawLines,
                imageWidth: Double(workCG.width),
                imageHeight: Double(workCG.height)
            )
            return OcrExtractionOutput(
                uprightCGImage: workCG,
                lines: ordered.lines,
                boxes: ordered.lines.map { $0.layoutBox },
                orderedText: ordered.text,
                appliedCoarseRotationDegrees: appliedCoarseDeg,
                appliedDeskewDegrees: appliedDeskewDeg
            )
        } else {
            // Ultra-long / wide capture (`long > 2560 && aspect >= 2.2`)
            if enableAutoOrient && initAspect <= 5.0 && initShort >= 64 {
                if let centerCrop = extractCenterProbeCGImage(workCG, maxSide: 1280),
                   let probePrep = try? preparePaddedSlice(centerCrop),
                   let probeObs = try? performVisionTextRecognition(on: probePrep.cgImage),
                   needsCoarseOrientationProbe(probeObs),
                   let bestDeg = probeBestClockwiseRotation(on: centerCrop, baselineObservations: probeObs),
                   bestDeg != 0,
                   let rotatedCG = rotateCGImageClockwise(workCG, degrees: bestDeg) {
                    workCG = rotatedCG
                    appliedCoarseDeg = bestDeg
                }
            }

            let fullW = workCG.width
            let fullH = workCG.height
            let vertical = fullH >= fullW
            let axisLen = vertical ? fullH : fullW
            let (intervals, cuts) = computeSliceIntervals(axisLength: axisLen)

            var candidates: [OcrSliceCandidate] = []
            for (sliceIdx, interval) in intervals.enumerated() {
                try autoreleasepool {
                    let sStart = interval.start
                    let sEnd = interval.end
                    let cropRect = vertical
                        ? CGRect(x: 0, y: sStart, width: fullW, height: sEnd - sStart)
                        : CGRect(x: sStart, y: 0, width: sEnd - sStart, height: fullH)
                    guard let sliceCG = workCG.cropping(to: cropRect) else { return }

                    let prepSlice = try preparePaddedSlice(
                        sliceCG,
                        uprightWidth: fullW,
                        uprightHeight: fullH,
                        cropX: vertical ? 0 : sStart,
                        cropY: vertical ? sStart : 0
                    )
                    let obsList = try performVisionTextRecognition(on: prepSlice.cgImage)
                    for obs in obsList {
                        guard let picked = pickBestVisionCandidate(from: obs) else { continue }
                        let trimmed = picked.text

                        let quad = prepSlice.mapVisionQuadToUprightPixels(
                            topLeft: obs.topLeft,
                            topRight: obs.topRight,
                            bottomRight: obs.bottomRight,
                            bottomLeft: obs.bottomLeft
                        )
                        let xs = quad.map { Double($0.x) }
                        let ys = quad.map { Double($0.y) }
                        let x1 = xs.min() ?? 0.0
                        let x2 = xs.max() ?? 0.0
                        let y1 = ys.min() ?? 0.0
                        let y2 = ys.max() ?? 0.0

                        let cAxis = vertical ? 0.5 * (y1 + y2) : 0.5 * (x1 + x2)
                        let dLeft = sliceIdx > 0 ? (cAxis - Double(sStart)) : Double.infinity
                        let dRight = (sliceIdx + 1) < intervals.count ? (Double(sEnd) - cAxis) : Double.infinity
                        let edgeDist = min(dLeft, dRight)

                        candidates.append(
                            OcrSliceCandidate(
                                x1: x1,
                                y1: y1,
                                x2: x2,
                                y2: y2,
                                corners: quad,
                                text: trimmed,
                                score: picked.confidence,
                                edgeDist: edgeDist,
                                sliceIndex: sliceIdx
                            )
                        )
                    }
                }
            }

            let deduped = deduplicateSeamCandidates(candidates, cuts: cuts, vertical: vertical)
            let invW = 1.0 / Double(max(1, fullW))
            let invH = 1.0 / Double(max(1, fullH))
            let rawLines: [OcrRecognizedLine] = deduped.map { cand in
                let box = OcrLayoutBox(
                    text: cand.text,
                    x: cand.x1 * invW,
                    y: cand.y1 * invH,
                    width: max(0.002, (cand.x2 - cand.x1) * invW),
                    height: max(0.002, (cand.y2 - cand.y1) * invH)
                )
                return OcrRecognizedLine(
                    text: cand.text,
                    score: cand.score,
                    layoutBox: box,
                    corners: cand.corners
                )
            }

            let ordered = sortRecognizedLinesReadingOrderXYCut(
                rawLines,
                imageWidth: Double(fullW),
                imageHeight: Double(fullH)
            )
            return OcrExtractionOutput(
                uprightCGImage: workCG,
                lines: ordered.lines,
                boxes: ordered.lines.map { $0.layoutBox },
                orderedText: ordered.text,
                appliedCoarseRotationDegrees: appliedCoarseDeg,
                appliedDeskewDegrees: 0.0
            )
        }
        #else
        throw VaultError.ioError("当前设备不支持")
        #endif
    }

    /// Inverse coordinate mapper from upright rotated space (`0/90/180/270` CW applied) back to original `(origWidth, origHeight)` pixel coordinates.
    public static func mapUprightPointToOriginal(
        _ pt: CGPoint,
        angleAppliedClockwise: Int,
        origWidth: Int,
        origHeight: Int
    ) -> CGPoint {
        let angle = ((angleAppliedClockwise % 360) + 360) % 360
        let xu = Double(pt.x)
        let yu = Double(pt.y)
        let xo: Double
        let yo: Double
        switch angle {
        case 90:
            xo = yu
            yo = Double(origHeight) - xu
        case 180:
            xo = Double(origWidth) - xu
            yo = Double(origHeight) - yu
        case 270:
            xo = Double(origWidth) - yu
            yo = xu
        default:
            xo = xu
            yo = yu
        }
        return CGPoint(
            x: min(max(0.0, xo), Double(origWidth)),
            y: min(max(0.0, yo), Double(origHeight))
        )
    }

    // MARK: - 5. Skew-Projected Row Grouping, CJK-Aware Gap Joining & Recursive XY-Cut Multi-Column Reading Order

    /// Orders normalized `[0..1]` `OcrLayoutBox` items into XY-cut leaf column blocks `[[[OcrLayoutBox]]]`
    /// (each leaf block is an ordered list of visual rows within a single column or spanning band).
    public static func orderLayoutColumnBlocksXYCut(
        _ rawBoxes: [OcrLayoutBox],
        ruledGrid: OcrRuledGrid = OcrRuledGrid()
    ) -> [[[OcrLayoutBox]]] {
        let nonEmpty = rawBoxes.filter { !$0.text.isEmpty }
        guard !nonEmpty.isEmpty else { return [] }
        return recursiveOrderLayoutColumnBlocksXYCut(nonEmpty, ruledGrid: ruledGrid, depth: 0)
    }

    /// Orders normalized `[0..1]` `OcrLayoutBox` items into reading-order visual rows using recursive vertical-gutter XY-cut
    /// while keeping ruled and borderless multi-column table spans intact.
    public static func orderLayoutRowsXYCut(
        _ rawBoxes: [OcrLayoutBox],
        ruledGrid: OcrRuledGrid = OcrRuledGrid()
    ) -> [[OcrLayoutBox]] {
        orderLayoutColumnBlocksXYCut(rawBoxes, ruledGrid: ruledGrid).flatMap { $0 }
    }

    /// Convenience reading-order sorter returning `(orderedBoxes, smartReflowedAndProofreadPlainText)`.
    public static func sortLayoutBoxesReadingOrder(
        _ rawBoxes: [OcrLayoutBox],
        ruledGrid: OcrRuledGrid = OcrRuledGrid()
    ) -> (boxes: [OcrLayoutBox], text: String) {
        let columnBlocks = orderLayoutColumnBlocksXYCut(rawBoxes, ruledGrid: ruledGrid)
        let flat = columnBlocks.flatMap { $0.flatMap { $0 } }
        var paragraphs: [String] = []
        for block in columnBlocks {
            var vRows: [OcrSmartFormatter.VisualRow] = []
            vRows.reserveCapacity(block.count)
            for row in block {
                let joined = joinLayoutRowSegments(row)
                if let vr = OcrSmartFormatter.VisualRow.fromLayoutRow(row, joinedText: joined) {
                    vRows.append(vr)
                }
            }
            let reflowed = OcrSmartFormatter.reflowVisualRows(vRows)
            for p in reflowed where !p.isEmpty {
                paragraphs.append(p)
            }
        }
        let formatted = OcrSmartFormatter.proofreadText(paragraphs.joined(separator: "\n"))
        return (flat, formatted)
    }

    public static func joinLayoutRowSegments(_ row: [OcrLayoutBox]) -> String {
        guard !row.isEmpty else { return "" }
        if row.count == 1 { return row[0].text }

        let heights = row.map(\.height).sorted()
        let medianH = max(1e-4, heights[heights.count / 2])

        var parts: [String] = [row[0].text]
        parts.reserveCapacity(row.count)

        for idx in 1..<row.count {
            let prevTxt = row[idx - 1].text
            let currTxt = row[idx].text
            if prevTxt.isEmpty || currTxt.isEmpty {
                parts.append(currTxt)
                continue
            }
            let gap = row[idx].x - row[idx - 1].maxX
            let sep: String
            if gap >= 1.8 * medianH {
                sep = "  "
            } else if let pLast = prevTxt.last, let cFirst = currTxt.first {
                if isCjkOrFullwidthCharacter(pLast) || isCjkOrFullwidthCharacter(cFirst) {
                    sep = gap < 1.1 * medianH ? "" : " "
                } else if ".,!?;:)]}%'".contains(cFirst) && gap < 0.35 * medianH {
                    sep = ""
                } else {
                    sep = gap < -0.15 * medianH ? "" : " "
                }
            } else {
                sep = " "
            }
            parts.append(sep + currTxt)
        }
        return parts.joined()
    }

    internal static func sortRecognizedLinesReadingOrderXYCut(
        _ lines: [OcrRecognizedLine],
        imageWidth: Double,
        imageHeight: Double
    ) -> (lines: [OcrRecognizedLine], text: String) {
        let valid = lines.filter { !$0.text.isEmpty }
        guard !valid.isEmpty else { return ([], "") }
        if valid.count == 1 {
            return (valid, OcrSmartFormatter.proofreadText(valid[0].text))
        }

        let theta = estimateSkewThetaFromCorners(valid.map(\.corners))
        let safeW = max(1.0, imageWidth)
        let safeH = max(1.0, imageHeight)

        let indexed: [(Int, OcrRecognizedLine, OcrLayoutBox)] = valid.enumerated().map { idx, ln in
            let span = projectedPixelSpan(corners: ln.corners, theta: theta)
            let pBox = OcrLayoutBox(
                text: ln.text,
                x: min(1.0, max(0.0, span.xLeft / safeW)),
                y: min(1.0, max(0.0, span.yTop / safeH)),
                width: max(0.002, (span.xRight - span.xLeft) / safeW),
                height: max(0.002, span.height / safeH)
            )
            return (idx, ln, pBox)
        }

        let columnBlocks = recursiveOrderIndexedColumnBlocksXYCut(indexed, depth: 0)

        var orderedLines: [OcrRecognizedLine] = []
        orderedLines.reserveCapacity(valid.count)
        var paragraphs: [String] = []

        for block in columnBlocks {
            var blockVisualRows: [OcrSmartFormatter.VisualRow] = []
            blockVisualRows.reserveCapacity(block.count)
            for rawRow in block {
                let row = rawRow.sorted { $0.2.x < $1.2.x }
                for item in row {
                    orderedLines.append(item.1)
                }
                let rowBoxes = row.map(\.2)
                let joined = joinLayoutRowSegments(rowBoxes)
                if let vr = OcrSmartFormatter.VisualRow.fromLayoutRow(rowBoxes, joinedText: joined) {
                    blockVisualRows.append(vr)
                }
            }
            let reflowed = OcrSmartFormatter.reflowVisualRows(blockVisualRows)
            for p in reflowed where !p.isEmpty {
                paragraphs.append(p)
            }
        }

        let formattedText = OcrSmartFormatter.proofreadText(paragraphs.joined(separator: "\n"))
        return (orderedLines, formattedText)
    }

    private static func recursiveOrderLayoutColumnBlocksXYCut(
        _ boxes: [OcrLayoutBox],
        ruledGrid: OcrRuledGrid,
        depth: Int
    ) -> [[[OcrLayoutBox]]] {
        let tagged: [(Int, OcrRecognizedLine, OcrLayoutBox)] = boxes.enumerated().map { idx, b in
            (idx, OcrRecognizedLine(text: b.text, score: 1.0, layoutBox: b), b)
        }
        let orderedBlocks = recursiveOrderIndexedColumnBlocksXYCut(tagged, ruledGrid: ruledGrid, depth: depth)
        return orderedBlocks.map { block in
            block.map { row in row.map(\.2) }
        }
    }

    private static func recursiveOrderIndexedColumnBlocksXYCut(
        _ items: [(Int, OcrRecognizedLine, OcrLayoutBox)],
        ruledGrid: OcrRuledGrid = OcrRuledGrid(),
        depth: Int
    ) -> [[[(Int, OcrRecognizedLine, OcrLayoutBox)]]] {
        guard items.count > 1 else {
            return items.isEmpty ? [] : [[items]]
        }
        let fullRows = groupIndexedVisualRows(items, horizontalLinesY: ruledGrid.horizontalLinesY)
        if depth >= 6 || fullRows.count <= 1 {
            return [fullRows]
        }

        let boxes = items.map(\.2)
        let minX = boxes.map(\.x).min() ?? 0.0
        let maxX = boxes.map(\.maxX).max() ?? 1.0
        let spanW = maxX - minX
        guard spanW >= 0.16 else { return [fullRows] }

        let sortedHeights = boxes.map(\.height).sorted()
        let medianH = max(0.004, sortedHeights[sortedHeights.count / 2])

        // Step A: Horizontal macro-gap cut when two vertical sections are separated by clear paragraph/section whitespace
        // and not bound together inside a ruled grid
        let rowYIntervals: [(minY: Double, maxY: Double)] = fullRows.map { r in
            (r.map { $0.2.y }.min() ?? 0.0, r.map { $0.2.maxY }.max() ?? 0.0)
        }
        var bestHorizSplitRow: Int?
        var bestHorizGap = 0.0
        let minMacroGap = max(0.042, medianH * 2.25)
        for rIdx in 0..<(fullRows.count - 1) {
            let prevBottom = rowYIntervals[0...rIdx].map(\.maxY).max() ?? 0.0
            let nextTop = rowYIntervals[(rIdx + 1)...].map(\.minY).min() ?? 1.0
            let gap = nextTop - prevBottom
            if gap >= minMacroGap && gap > bestHorizGap {
                bestHorizGap = gap
                bestHorizSplitRow = rIdx + 1
            }
        }
        if let splitRow = bestHorizSplitRow {
            let topItems = fullRows[0..<splitRow].flatMap { $0 }
            let bottomItems = fullRows[splitRow..<fullRows.count].flatMap { $0 }
            return recursiveOrderIndexedColumnBlocksXYCut(topItems, ruledGrid: ruledGrid, depth: depth + 1)
                + recursiveOrderIndexedColumnBlocksXYCut(bottomItems, ruledGrid: ruledGrid, depth: depth + 1)
        }

        // Step B: If a full-width spanning title/header/footer row bridges across a multi-column gutter used by other rows,
        // split around the spanning row(s) first!
        let narrowItems = items.filter { $0.2.width <= 0.54 * spanW }
        if narrowItems.count >= 4 && narrowItems.count < items.count {
            if let narrowGutter = findBestVerticalGutter(
                in: narrowItems.map(\.2),
                minX: minX,
                maxX: maxX,
                medianH: medianH
            ) {
                let rowSpansGutter: [Bool] = fullRows.map { row in
                    row.contains { item in
                        item.2.x < narrowGutter.left + 0.004 && item.2.maxX > narrowGutter.right - 0.004
                    }
                }
                if rowSpansGutter.contains(true) && rowSpansGutter.contains(false) {
                    var result: [[[(Int, OcrRecognizedLine, OcrLayoutBox)]]] = []
                    var runStart = 0
                    while runStart < fullRows.count {
                        let isSpanning = rowSpansGutter[runStart]
                        var runEnd = runStart + 1
                        while runEnd < fullRows.count && rowSpansGutter[runEnd] == isSpanning {
                            runEnd += 1
                        }
                        let bandItems = fullRows[runStart..<runEnd].flatMap { $0 }
                        if isSpanning {
                            result.append(Array(fullRows[runStart..<runEnd]))
                        } else {
                            result.append(contentsOf: recursiveOrderIndexedColumnBlocksXYCut(
                                bandItems,
                                ruledGrid: ruledGrid,
                                depth: depth + 1
                            ))
                        }
                        runStart = runEnd
                    }
                    return result
                }
            }
        }

        // Step C: Vertical gutter cut across all items in this band (protected by table-structure detector)
        if let gutter = findBestVerticalGutter(in: boxes, minX: minX, maxX: maxX, medianH: medianH) {
            let gutterMid = 0.5 * (gutter.left + gutter.right)
            let leftItems = items.filter { $0.2.midX < gutterMid }
            let rightItems = items.filter { $0.2.midX >= gutterMid }
            let leftRows = groupIndexedVisualRows(leftItems, horizontalLinesY: ruledGrid.horizontalLinesY)
            let rightRows = groupIndexedVisualRows(rightItems, horizontalLinesY: ruledGrid.horizontalLinesY)

            let enoughMultiLineProse = (leftRows.count >= 2 && rightRows.count >= 2)
                || (leftRows.count + rightRows.count >= 3 && max(leftRows.count, rightRows.count) >= 2)

            if enoughMultiLineProse && !isTableLikeRegion(
                boxes: boxes,
                fullRows: fullRows.map { $0.map(\.2) },
                gutterLeft: gutter.left,
                gutterRight: gutter.right,
                minX: minX,
                maxX: maxX,
                ruledGrid: ruledGrid
            ) {
                return recursiveOrderIndexedColumnBlocksXYCut(leftItems, ruledGrid: ruledGrid, depth: depth + 1)
                    + recursiveOrderIndexedColumnBlocksXYCut(rightItems, ruledGrid: ruledGrid, depth: depth + 1)
            }
        }

        return [fullRows]
    }

    private static func findBestVerticalGutter(
        in boxes: [OcrLayoutBox],
        minX: Double,
        maxX: Double,
        medianH: Double
    ) -> (left: Double, right: Double)? {
        let spanW = maxX - minX
        guard boxes.count >= 2, spanW >= 0.16 else { return nil }

        let sortedX = boxes.map { (minX: $0.x, maxX: $0.maxX) }.sorted { a, b in
            if abs(a.minX - b.minX) > 1e-6 { return a.minX < b.minX }
            return a.maxX < b.maxX
        }

        var merged: [(minX: Double, maxX: Double)] = [sortedX[0]]
        for seg in sortedX.dropFirst() {
            if seg.minX <= merged[merged.count - 1].maxX + 0.002 {
                merged[merged.count - 1].maxX = max(merged[merged.count - 1].maxX, seg.maxX)
            } else {
                merged.append(seg)
            }
        }
        guard merged.count >= 2 else { return nil }

        let minGutterWidth = max(0.030, medianH * 1.05)
        let leftEdgeGuard = minX + 0.12 * spanW
        let rightEdgeGuard = maxX - 0.12 * spanW

        var bestGutter: (left: Double, right: Double)?
        var bestScore = -1.0

        for i in 0..<(merged.count - 1) {
            let gLeft = merged[i].maxX
            let gRight = merged[i + 1].minX
            let gWidth = gRight - gLeft
            guard gWidth >= minGutterWidth else { continue }
            guard gRight > leftEdgeGuard && gLeft < rightEdgeGuard else { continue }

            let gMid = 0.5 * (gLeft + gRight)
            let leftCount = boxes.filter { $0.midX < gMid }.count
            let rightCount = boxes.filter { $0.midX >= gMid }.count
            guard leftCount >= 2 && rightCount >= 2 else { continue }

            // Favor wide gutters near central column divisions
            let centerBalance = 1.0 - min(0.65, abs((gMid - minX) / spanW - 0.5))
            let score = gWidth * (0.7 + 0.6 * centerBalance)
            if score > bestScore {
                bestScore = score
                bestGutter = (gLeft, gRight)
            }
        }
        return bestGutter
    }

    private static func isTableLikeRegion(
        boxes: [OcrLayoutBox],
        fullRows: [[OcrLayoutBox]],
        gutterLeft: Double,
        gutterRight: Double,
        minX: Double,
        maxX: Double,
        ruledGrid: OcrRuledGrid
    ) -> Bool {
        guard fullRows.count >= 2 else { return false }
        let minY = boxes.map(\.y).min() ?? 0.0
        let maxY = boxes.map(\.maxY).max() ?? 1.0

        // 1. Ruled table lines inside this block -> definitely a table!
        let localH = ruledGrid.horizontalLinesY.filter { $0 >= minY - 0.03 && $0 <= maxY + 0.03 }
        let localV = ruledGrid.verticalLinesX.filter { $0 >= minX - 0.03 && $0 <= maxX + 0.03 }
        if localH.count >= 2 || (localH.count >= 1 && localV.count >= 2) {
            return true
        }

        // Merge intra-cell word tokens on each row (without crossing the candidate gutter) so multi-word prose lines
        // are evaluated at their true column-line width rather than per-word width!
        let gutterMid = 0.5 * (gutterLeft + gutterRight)
        let coalescedRows: [[OcrLayoutBox]] = fullRows.map { row in
            guard row.count >= 2 else { return row }
            var out: [OcrLayoutBox] = [row[0]]
            for next in row.dropFirst() {
                let prev = out[out.count - 1]
                let crossesGutter = (prev.midX < gutterMid && next.midX >= gutterMid)
                let refH = max(0.012, 0.5 * (prev.height + next.height))
                if !crossesGutter && (next.x - prev.maxX) <= max(0.022, refH * 1.15) {
                    let combined = joinLayoutRowSegments([prev, next])
                    let x0 = min(prev.x, next.x)
                    let x1 = max(prev.maxX, next.maxX)
                    let y0 = min(prev.y, next.y)
                    let y1 = max(prev.maxY, next.maxY)
                    out[out.count - 1] = OcrLayoutBox(text: combined, x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                } else {
                    out.append(next)
                }
            }
            return out
        }

        var pairedRows = 0
        var threePlusColRows = 0
        var cellCharCounts: [Int] = []
        var cellAspects: [Double] = []
        var cellWidths: [Double] = []
        var leftNumericCount = 0
        var leftTotalCount = 0
        var rightNumericCount = 0
        var rightTotalCount = 0

        for row in coalescedRows {
            let hasLeft = row.contains { $0.midX < gutterMid }
            let hasRight = row.contains { $0.midX >= gutterMid }
            if hasLeft && hasRight {
                pairedRows += 1
            }
            if row.count >= 3 {
                threePlusColRows += 1
            }
            for cell in row {
                let nonSpaceChars = cell.text.filter { !$0.isWhitespace }.count
                cellCharCounts.append(nonSpaceChars)
                cellAspects.append(cell.width / max(1e-4, cell.height))
                cellWidths.append(cell.width)
                let isNum = looksLikeTabularValueCell(cell.text)
                if cell.midX < gutterMid {
                    leftTotalCount += 1
                    if isNum { leftNumericCount += 1 }
                } else {
                    rightTotalCount += 1
                    if isNum { rightNumericCount += 1 }
                }
            }
        }

        let pairedRatio = Double(pairedRows) / Double(coalescedRows.count)
        guard pairedRatio >= 0.55 else {
            return false
        }

        cellCharCounts.sort()
        cellAspects.sort()
        cellWidths.sort()
        let medianChars = cellCharCounts.isEmpty ? 0 : cellCharCounts[cellCharCounts.count / 2]
        let medianAspect = cellAspects.isEmpty ? 0.0 : cellAspects[cellAspects.count / 2]
        let medianWidth = cellWidths.isEmpty ? 0.0 : cellWidths[cellWidths.count / 2]
        let spanW = max(0.1, maxX - minX)

        // 3+ aligned narrow columns (e.g. `设备 | 规格 | 单价`)
        if threePlusColRows >= 2 && Double(threePlusColRows) / Double(coalescedRows.count) >= 0.55 && medianWidth < 0.30 * spanW {
            return true
        }

        // One side is predominantly numeric / currency / unit cells (e.g. `指标 | 数值`, `Item | $49.00`)
        let rightNumRatio = rightTotalCount > 0 ? Double(rightNumericCount) / Double(rightTotalCount) : 0.0
        let leftNumRatio = leftTotalCount > 0 ? Double(leftNumericCount) / Double(leftTotalCount) : 0.0
        if pairedRatio >= 0.60 && (rightNumRatio >= 0.50 || leftNumRatio >= 0.50) {
            return true
        }

        // Compact 2-column key-value table with tightly paired horizontal rows and short cell labels
        if pairedRatio >= 0.80 && medianChars <= 7 && medianAspect < 4.6 {
            return true
        }

        return false
    }

    private static func looksLikeTabularValueCell(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 18 else { return false }
        let allowedSymbols = Set<Character>("0123456789.,+-−%$¥€£/:()[]~")
        let unitLetters = Set<Character>("kKmMgGtTbBpPsShHdDwWyYxXvVaAwWHz")
        var digitCount = 0
        var otherLetterCount = 0
        for ch in trimmed where !ch.isWhitespace {
            if ch.isASCII && ch.isNumber {
                digitCount += 1
            } else if allowedSymbols.contains(ch) {
                continue
            } else if unitLetters.contains(ch) {
                otherLetterCount += 1
            } else {
                return false
            }
        }
        return digitCount >= 1 && otherLetterCount <= 3
    }

    private static func groupIndexedVisualRows(
        _ items: [(Int, OcrRecognizedLine, OcrLayoutBox)],
        horizontalLinesY: [Double]
    ) -> [[(Int, OcrRecognizedLine, OcrLayoutBox)]] {
        guard !items.isEmpty else { return [] }

        let sorted = items.sorted { a, b in
            let midA = a.2.midY
            let midB = b.2.midY
            if abs(midA - midB) > 1e-6 {
                return midA < midB
            }
            return a.2.x < b.2.x
        }

        func hasRuledLineBetween(_ y1: Double, _ y2: Double) -> Bool {
            guard !horizontalLinesY.isEmpty else { return false }
            let lo = min(y1, y2)
            let hi = max(y1, y2)
            guard hi - lo > 0.004 else { return false }
            return horizontalLinesY.contains { $0 > lo + 0.002 && $0 < hi - 0.002 }
        }

        struct VisualGroup {
            var yTop: Double
            var yBottom: Double
            var weightedTopSum: Double
            var weightedBottomSum: Double
            var weightSum: Double
            var members: [(Int, OcrRecognizedLine, OcrLayoutBox)]
        }

        var groups: [VisualGroup] = []
        for entry in sorted {
            let box = entry.2
            let yTop = box.y
            let yBottom = box.maxY
            let height = max(1e-6, yBottom - yTop)
            let entryWeight = max(1e-8, height * height)
            let entryIsSmallPunct = OcrSmartFormatter.isSmallPunctuationBoxText(box.text)

            var bestIdx = -1
            var bestRatio = 0.0
            for idx in groups.indices {
                let gTop = groups[idx].yTop
                let gBottom = groups[idx].yBottom
                let gHeight = max(1e-6, gBottom - gTop)
                let minH = min(gHeight, height)
                let majorH = max(gHeight, height)
                let gMid = 0.5 * (gTop + gBottom)
                if hasRuledLineBetween(gMid, box.midY) {
                    continue
                }

                if majorH <= 3.0 * minH {
                    let overlap = max(0.0, min(gBottom, yBottom) - max(gTop, yTop))
                    let ratio = overlap / minH
                    if ratio > 0.50 && ratio > bestRatio {
                        bestRatio = ratio
                        bestIdx = idx
                    }
                } else if minH >= 0.18 * majorH {
                    // Allow detached small inline punctuation boxes (`。`, `“`, `”`, `，`, etc.) to merge onto their host line
                    let groupIsSmallPunctOnly = groups[idx].members.count <= 2
                        && groups[idx].members.allSatisfy { OcrSmartFormatter.isSmallPunctuationBoxText($0.2.text) }
                    let eligiblePunctPair = (height < gHeight && entryIsSmallPunct)
                        || (gHeight < height && groupIsSmallPunctOnly)
                    if eligiblePunctPair {
                        let hostTop = (gHeight >= height) ? gTop : yTop
                        let hostBottom = (gHeight >= height) ? gBottom : yBottom
                        let hostH = max(gHeight, height)
                        let minorTop = (gHeight >= height) ? yTop : gTop
                        let minorBottom = (gHeight >= height) ? yBottom : gBottom
                        let overlap = max(
                            0.0,
                            min(hostBottom + 0.12 * hostH, minorBottom) - max(hostTop - 0.12 * hostH, minorTop)
                        )
                        let ratio = overlap / minH
                        if ratio >= 0.55 && ratio > bestRatio {
                            bestRatio = ratio
                            bestIdx = idx
                        }
                    }
                }
            }

            if bestIdx >= 0 {
                groups[bestIdx].members.append(entry)
                groups[bestIdx].weightedTopSum += yTop * entryWeight
                groups[bestIdx].weightedBottomSum += yBottom * entryWeight
                groups[bestIdx].weightSum += entryWeight
                let wSum = max(1e-12, groups[bestIdx].weightSum)
                groups[bestIdx].yTop = groups[bestIdx].weightedTopSum / wSum
                groups[bestIdx].yBottom = groups[bestIdx].weightedBottomSum / wSum
            } else {
                groups.append(
                    VisualGroup(
                        yTop: yTop,
                        yBottom: yBottom,
                        weightedTopSum: yTop * entryWeight,
                        weightedBottomSum: yBottom * entryWeight,
                        weightSum: entryWeight,
                        members: [entry]
                    )
                )
            }
        }

        groups.sort { $0.yTop < $1.yTop }
        return groups.map { grp in
            grp.members.sorted { $0.2.x < $1.2.x }
        }
    }

    // MARK: - 6. PDF Native Vector Text Fast-Path & Coordinate Mapping (`v4.5.0`)

    /// Converts an upright top-left normalized `[0..1]` `NormalizedRect` into `PDFPage` `.cropBox` point coordinates,
    /// accurately honoring `page.rotation` (`0`, `90`, `180`, `270`).
    public static func pdfBoundsForNormalizedZone(_ zone: NormalizedRect, on page: PDFPage) -> CGRect {
        let c = zone.clamped()
        var box = page.bounds(for: .cropBox)
        if box.isEmpty || box.width <= 0 || box.height <= 0 {
            box = page.bounds(for: .mediaBox)
        }
        let bw = Double(max(1.0, box.width))
        let bh = Double(max(1.0, box.height))
        let minX = Double(box.minX)
        let minY = Double(box.minY)
        let rot = ((page.rotation % 360) + 360) % 360

        func mapCorner(_ nx: Double, _ ny: Double) -> CGPoint {
            switch rot {
            case 90:
                return CGPoint(x: minX + ny * bw, y: minY + nx * bh)
            case 180:
                return CGPoint(x: minX + (1.0 - nx) * bw, y: minY + ny * bh)
            case 270:
                return CGPoint(x: minX + (1.0 - ny) * bw, y: minY + (1.0 - nx) * bh)
            default:
                return CGPoint(x: minX + nx * bw, y: minY + (1.0 - ny) * bh)
            }
        }

        let corners = [
            mapCorner(c.x, c.y),
            mapCorner(c.x + c.width, c.y),
            mapCorner(c.x + c.width, c.y + c.height),
            mapCorner(c.x, c.y + c.height),
        ]
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        let x0 = xs.min() ?? box.minX
        let x1 = xs.max() ?? box.maxX
        let y0 = ys.min() ?? box.minY
        let y1 = ys.max() ?? box.maxY
        return CGRect(x: x0, y: y0, width: max(1.0, x1 - x0), height: max(1.0, y1 - y0))
    }

    /// Validates whether `rawText` is clean embedded digital PDF text (`>= minNonWhitespaceChars`,
    /// zero PUA `\u{E000}..\u{F8FF}` / `\u{FFFD}` garbled font encoding, and meaningful readable script density).
    public static func isCleanEmbeddedPdfText(_ rawText: String, minNonWhitespaceChars: Int = 24) -> Bool {
        var nonWsCount = 0
        var readableCount = 0

        for scalar in rawText.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                continue
            }
            let v = scalar.value
            // Reject Unicode Replacement Character, Private Use Areas (Type3/CID unmapped glyphs), and raw control bytes
            if v == 0xFFFD
                || (0xE000...0xF8FF).contains(v)
                || (0xF0000...0xFFFFD).contains(v)
                || (0x100000...0x10FFFD).contains(v)
                || v < 0x20 {
                return false
            }
            nonWsCount += 1
            if CharacterSet.alphanumerics.contains(scalar)
                || isCjkOrFullwidthScalar(v)
                || (0x0021...0x007E).contains(v)
                || (0x2000...0x23FF).contains(v) {
                readableCount += 1
            }
        }

        guard nonWsCount >= max(1, minNonWhitespaceChars) else {
            return false
        }
        return Double(readableCount) / Double(nonWsCount) >= 0.72
    }

    /// Inspects `page` for a clean, non-scanned digital vector text layer (`>= 24` non-whitespace chars, zero PUA/`\u{FFFD}`).
    /// Returns `nil` on scanned pages, image-backed mixed pages with sparse watermarks, or garbled font encodings.
    public static func extractCleanNativePdfPageText(_ page: PDFPage, minNonWhitespaceChars: Int = 24) -> String? {
        guard let raw = page.string else { return nil }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isCleanEmbeddedPdfText(normalized, minNonWhitespaceChars: minNonWhitespaceChars) else {
            return nil
        }

        // Guard against scanned/mixed pages that contain an embedded raster image plus a small digital stamp/header
        if let cgPage = page.pageRef, cgPdfPageContainsRasterImageXObject(cgPage) {
            let nonWsCount = normalized.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
            if nonWsCount < 220 {
                return nil
            }
            var box = page.bounds(for: .cropBox)
            if box.isEmpty || box.width <= 0 || box.height <= 0 {
                box = page.bounds(for: .mediaBox)
            }
            if let sel = page.selection(for: box) {
                let selBounds = sel.bounds(for: page)
                let rot = ((page.rotation % 360) + 360) % 360
                let spanAxis = (rot == 90 || rot == 270) ? selBounds.width : selBounds.height
                let pageAxis = max(1.0, (rot == 90 || rot == 270) ? box.width : box.height)
                if spanAxis / pageAxis < 0.18 {
                    return nil
                }
            }
        }

        return normalized
    }

    /// Extracts clean native vector text strictly within `zone` on a verified pure-vector `PDFPage`.
    /// Returns `nil` whenever the page is scanned, image-backed, or has garbled font encoding so callers fall back to `2600px` Vision OCR.
    public static func extractCleanNativePdfZoneText(_ page: PDFPage, zone: NormalizedRect) -> String? {
        let clamped = zone.clamped()
        if clamped.x <= 0.02 && clamped.y <= 0.02 && clamped.width >= 0.96 && clamped.height >= 0.96 {
            return extractCleanNativePdfPageText(page, minNonWhitespaceChars: 24)
        }
        // Only use zone native selection when the page as a whole is verified pure vector (zero raster Image XObjects & clean page text)
        guard extractCleanNativePdfPageText(page, minNonWhitespaceChars: 24) != nil else {
            return nil
        }
        if let cgPage = page.pageRef, cgPdfPageContainsRasterImageXObject(cgPage) {
            return nil
        }

        let pdfRect = pdfBoundsForNormalizedZone(clamped, on: page)
        guard let selection = page.selection(for: pdfRect) else {
            return nil
        }
        let lineSelections = selection.selectionsByLine()
        var keptLines: [String] = []
        for lnSel in lineSelections {
            let b = lnSel.bounds(for: page)
            guard !b.isNull && !b.isEmpty else { continue }
            let center = CGPoint(x: b.midX, y: b.midY)
            guard pdfRect.contains(center) else { continue }
            if let s = lnSel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                if !isCleanEmbeddedPdfText(s, minNonWhitespaceChars: 1) {
                    return nil
                }
                keptLines.append(s)
            }
        }
        return keptLines.joined(separator: "\n")
    }

    private static func cgPdfPageContainsRasterImageXObject(_ cgPage: CGPDFPage) -> Bool {
        guard let pageDict = cgPage.dictionary else { return false }
        var resourcesDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(pageDict, "Resources", &resourcesDict),
              let res = resourcesDict else {
            return false
        }
        var xObjDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(res, "XObject", &xObjDict),
              let xObjects = xObjDict else {
            return false
        }

        var foundImage = false
        _ = CGPDFDictionaryApplyBlock(xObjects, { _, object, _ in
            if foundImage { return false }
            var streamRef: CGPDFStreamRef?
            if CGPDFObjectGetValue(object, .stream, &streamRef),
               let stream = streamRef,
               let dict = CGPDFStreamGetDictionary(stream) {
                var subtypePtr: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(dict, "Subtype", &subtypePtr),
                   let subtypePtr,
                   String(cString: subtypePtr) == "Image" {
                    foundImage = true
                    return false
                }
            }
            return true
        }, nil)

        return foundImage
    }

    // MARK: - Internal Vision, Orientation, Deskew & CoreGraphics Helpers

    #if canImport(Vision)
    private static func performVisionTextRecognition(
        on cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up
    ) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = 0.0
        request.recognitionLanguages = recognitionLanguages

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request])
        return request.results ?? []
    }

    private static func needsCoarseOrientationProbe(_ observations: [VNRecognizedTextObservation]) -> Bool {
        guard !observations.isEmpty else { return true }
        var confSum = 0.0
        var validCount = 0
        var ultraNarrowSingleCharCount = 0

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let txt = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { continue }
            validCount += 1
            confSum += Double(top.confidence)
            let bb = obs.boundingBox
            if txt.count <= 2 && bb.height > bb.width * 1.55 {
                ultraNarrowSingleCharCount += 1
            }
        }
        guard validCount > 0 else { return true }
        let avgConf = confSum / Double(validCount)
        if avgConf < 0.52 {
            return true
        }
        if validCount >= 2 && Double(ultraNarrowSingleCharCount) / Double(validCount) >= 0.58 {
            return true
        }
        return false
    }

    private static func scoreVisionObservations(_ observations: [VNRecognizedTextObservation]) -> (score: Double, avgConf: Double) {
        var totalScore = 0.0
        var confSum = 0.0
        var validCount = 0

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let txt = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { continue }
            let conf = Double(top.confidence)
            validCount += 1
            confSum += conf

            let charWeight = Double(min(32, txt.filter { !$0.isWhitespace }.count))
            let bb = obs.boundingBox
            let shapeFactor: Double
            if txt.count <= 2 && bb.height > bb.width * 1.55 {
                shapeFactor = 0.35
            } else if bb.width >= bb.height * 1.4 {
                shapeFactor = 1.15
            } else {
                shapeFactor = 1.0
            }
            totalScore += charWeight * conf * shapeFactor
        }
        let avgConf = validCount > 0 ? (confSum / Double(validCount)) : 0.0
        return (totalScore, avgConf)
    }

    private static func probeBestClockwiseRotation(
        on workCG: CGImage,
        baselineObservations: [VNRecognizedTextObservation]
    ) -> Int? {
        guard let probeBase = extractCenterProbeCGImage(workCG, maxSide: 1280) else {
            return nil
        }

        let upScore: Double
        if probeBase.width == workCG.width && probeBase.height == workCG.height {
            upScore = scoreVisionObservations(baselineObservations).score
        } else if let upPrep = try? preparePaddedSlice(probeBase),
                  let upObs = try? performVisionTextRecognition(on: upPrep.cgImage) {
            upScore = scoreVisionObservations(upObs).score
        } else {
            upScore = scoreVisionObservations(baselineObservations).score
        }

        var bestDeg = 0
        var bestScore = upScore
        var bestAvgConf = 0.0

        for deg in [90, 180, 270] {
            autoreleasepool {
                guard let rotCG = rotateCGImageClockwise(probeBase, degrees: deg),
                      let rotPrep = try? preparePaddedSlice(rotCG),
                      let rotObs = try? performVisionTextRecognition(on: rotPrep.cgImage) else {
                    return
                }
                let eval = scoreVisionObservations(rotObs)
                if eval.avgConf >= 0.45 && eval.score > bestScore {
                    bestScore = eval.score
                    bestAvgConf = eval.avgConf
                    bestDeg = deg
                }
            }
        }

        if bestDeg != 0 && bestAvgConf >= 0.45 && bestScore > upScore * 1.20 + 0.30 {
            return bestDeg
        }
        return nil
    }

    private static func estimateVisionBaselineSkewRadians(
        observations: [VNRecognizedTextObservation],
        imageWidth: Double,
        imageHeight: Double
    ) -> Double {
        var angles: [Double] = []
        for obs in observations {
            let p0x = Double(obs.topLeft.x) * imageWidth
            let p0y = (1.0 - Double(obs.topLeft.y)) * imageHeight
            let p1x = Double(obs.topRight.x) * imageWidth
            let p1y = (1.0 - Double(obs.topRight.y)) * imageHeight
            let p3x = Double(obs.bottomLeft.x) * imageWidth
            let p3y = (1.0 - Double(obs.bottomLeft.y)) * imageHeight

            let dx = p1x - p0x
            let dy = p1y - p0y
            let edgeW = hypot(dx, dy)
            let edgeH = max(1e-6, hypot(p3x - p0x, p3y - p0y))
            if edgeW < 2.2 * edgeH {
                continue
            }
            let theta = atan2(dy, dx)
            if abs(theta) <= skewMaxRadians {
                angles.append(theta)
            }
        }
        guard angles.count >= 2 else { return 0.0 }
        angles.sort()
        let med = angles[angles.count / 2]
        return abs(med) >= skewMinRadians ? med : 0.0
    }

    private static func detectHorizonSkewRadians(on cgImage: CGImage) -> Double {
        let req = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try? handler.perform([req])
        guard let obs = req.results?.first, obs.confidence >= 0.55 else {
            return 0.0
        }
        let angle = Double(obs.angle)
        if abs(angle) >= skewMinRadians && abs(angle) <= skewMaxRadians {
            return angle
        }
        return 0.0
    }

    private static func pickBestVisionCandidate(
        from obs: VNRecognizedTextObservation
    ) -> (text: String, confidence: Double)? {
        let candidates = obs.topCandidates(3)
        guard let primary = candidates.first else { return nil }
        let primaryText = primary.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryConf = Double(primary.confidence)
        if candidates.count == 1 {
            return primaryText.isEmpty ? nil : (primaryText, primaryConf)
        }

        var bestText = primaryText
        var bestConf = primaryConf
        var bestScore = primaryText.isEmpty
            ? -Double.infinity
            : OcrSmartFormatter.scoreVisionCandidate(text: primaryText, confidence: primaryConf)

        for cand in candidates.dropFirst() {
            let candConf = Double(cand.confidence)
            guard primaryConf - candConf <= 0.08 else { continue }
            let candText = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candText.isEmpty else { continue }
            let score = OcrSmartFormatter.scoreVisionCandidate(text: candText, confidence: candConf)
            if score > bestScore + 1e-6 {
                bestScore = score
                bestText = candText
                bestConf = candConf
            }
        }
        return bestText.isEmpty ? nil : (bestText, bestConf)
    }

    private static func mapVisionObservationsToLines(
        _ observations: [VNRecognizedTextObservation],
        prepared: OcrPreparedSlice
    ) -> [OcrRecognizedLine] {
        var out: [OcrRecognizedLine] = []
        out.reserveCapacity(observations.count)
        for obs in observations {
            guard let picked = pickBestVisionCandidate(from: obs) else { continue }
            let trimmed = picked.text
            let box = prepared.mapVisionBoxToOriginalNormalized(text: trimmed, visionBoundingBox: obs.boundingBox)
            let quad = prepared.mapVisionQuadToUprightPixels(
                topLeft: obs.topLeft,
                topRight: obs.topRight,
                bottomRight: obs.bottomRight,
                bottomLeft: obs.bottomLeft
            )
            out.append(OcrRecognizedLine(text: trimmed, score: picked.confidence, layoutBox: box, corners: quad))
        }
        return out
    }
    #endif

    private static func estimateSkewThetaFromCorners(_ quads: [[CGPoint]]) -> Double {
        var angles: [Double] = []
        for quad in quads where quad.count >= 4 {
            let p0 = quad[0]
            let p1 = quad[1]
            let p3 = quad[3]
            let dx = Double(p1.x - p0.x)
            let dy = Double(p1.y - p0.y)
            let edgeW = hypot(dx, dy)
            let edgeH = max(1e-6, hypot(Double(p3.x - p0.x), Double(p3.y - p0.y)))
            if edgeW < 2.0 * edgeH { continue }
            let theta = atan2(dy, dx)
            if abs(theta) <= skewMaxRadians {
                angles.append(theta)
            }
        }
        guard angles.count >= 2 else { return 0.0 }
        angles.sort()
        let med = angles[angles.count / 2]
        return abs(med) >= skewMinRadians ? med : 0.0
    }

    private static func projectedPixelSpan(
        corners: [CGPoint],
        theta: Double
    ) -> (xLeft: Double, xRight: Double, yTop: Double, yBottom: Double, height: Double) {
        let pts: [(Double, Double)]
        if abs(theta) >= skewMinRadians {
            let cosT = cos(-theta)
            let sinT = sin(-theta)
            pts = corners.map { p in
                let x = Double(p.x)
                let y = Double(p.y)
                return (x * cosT - y * sinT, x * sinT + y * cosT)
            }
        } else {
            pts = corners.map { (Double($0.x), Double($0.y)) }
        }
        let xs = pts.map(\.0)
        let ys = pts.map(\.1)
        let xLeft = xs.min() ?? 0.0
        let xRight = xs.max() ?? 0.0
        let yTop = ys.min() ?? 0.0
        let yBottom = ys.max() ?? 0.0
        return (xLeft, xRight, yTop, yBottom, max(1e-6, yBottom - yTop))
    }

    private static func extractCenterProbeCGImage(_ cgImage: CGImage, maxSide: Int) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        if max(w, h) <= maxSide {
            return cgImage
        }
        let cropW = min(w, maxSide)
        let cropH = min(h, maxSide)
        let x0 = max(0, (w - cropW) / 2)
        let y0 = max(0, (h - cropH) / 2)
        return cgImage.cropping(to: CGRect(x: x0, y: y0, width: cropW, height: cropH)) ?? cgImage
    }

    public static func rotateCGImageClockwise(_ cgImage: CGImage, degrees: Int) -> CGImage? {
        let normDeg = ((degrees % 360) + 360) % 360
        if normDeg == 0 { return cgImage }
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        let srcW = cgImage.width
        let srcH = cgImage.height
        let swap = (normDeg == 90 || normDeg == 270)
        let dstW = swap ? srcH : srcW
        let dstH = swap ? srcW : srcH

        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
        ctx.interpolationQuality = .high

        switch normDeg {
        case 90:
            ctx.translateBy(x: 0, y: CGFloat(dstH))
            ctx.rotate(by: -.pi / 2)
        case 180:
            ctx.translateBy(x: CGFloat(dstW), y: CGFloat(dstH))
            ctx.rotate(by: .pi)
        case 270:
            ctx.translateBy(x: CGFloat(dstW), y: 0)
            ctx.rotate(by: .pi / 2)
        default:
            break
        }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
        return ctx.makeImage()
    }

    /// Rotates `cgImage` by `radians` (positive = clockwise in top-left Y-down display space) onto a white background.
    public static func rotateCGImageArbitraryRadians(_ cgImage: CGImage, radians: Double) -> CGImage? {
        guard radians.isFinite, abs(radians) > 1e-4,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
            return cgImage
        }

        let srcW = Double(cgImage.width)
        let srcH = Double(cgImage.height)
        let cosA = abs(cos(radians))
        let sinA = abs(sin(radians))
        let dstW = max(1, Int(ceil(srcW * cosA + srcH * sinA)))
        let dstH = max(1, Int(ceil(srcH * cosA + srcW * sinA)))

        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
        ctx.interpolationQuality = .high

        // In bottom-left Y-up CGContext, clockwise top-left rotation `radians` corresponds to `-radians`
        ctx.translateBy(x: CGFloat(dstW) * 0.5, y: CGFloat(dstH) * 0.5)
        ctx.rotate(by: CGFloat(-radians))
        ctx.translateBy(x: -CGFloat(srcW) * 0.5, y: -CGFloat(srcH) * 0.5)
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
        return ctx.makeImage()
    }

    private static func makeOpaqueSRGBImage(
        from rgba: inout [UInt8],
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        rgba.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else {
                return nil
            }
            return ctx.makeImage()
        }
    }

    private static func percentileFromSorted(_ sorted: [Float], q: Double) -> Float {
        guard !sorted.isEmpty else { return 0.0 }
        let clampedQ = min(1.0, max(0.0, q))
        let pos = clampedQ * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down))
        let hi = min(sorted.count - 1, lo + 1)
        let frac = Float(pos - Double(lo))
        return sorted[lo] * (1.0 - frac) + sorted[hi] * frac
    }

    private static func isCjkOrFullwidthCharacter(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return isCjkOrFullwidthScalar(scalar.value)
    }

    private static func isCjkOrFullwidthScalar(_ v: UInt32) -> Bool {
        (0x3000...0x303F).contains(v)
            || (0x3040...0x30FF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x4E00...0x9FFF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFF00...0xFFEF).contains(v)
            || (0x20000...0x2EBEF).contains(v)
            || v == 0x2014
            || v == 0x2026
    }

    private static func applyExifTransform(ctx: CGContext, orientation: Int, dstW: CGFloat, dstH: CGFloat) {
        switch orientation {
        case 2:
            ctx.translateBy(x: dstW, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case 3:
            ctx.translateBy(x: dstW, y: dstH)
            ctx.rotate(by: .pi)
        case 4:
            ctx.translateBy(x: 0, y: dstH)
            ctx.scaleBy(x: 1, y: -1)
        case 5:
            ctx.translateBy(x: 0, y: dstH)
            ctx.rotate(by: -.pi / 2)
            ctx.translateBy(x: dstH, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case 6:
            ctx.translateBy(x: 0, y: dstH)
            ctx.rotate(by: -.pi / 2)
        case 7:
            ctx.translateBy(x: dstW, y: 0)
            ctx.rotate(by: .pi / 2)
            ctx.translateBy(x: dstH, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case 8:
            ctx.translateBy(x: dstW, y: 0)
            ctx.rotate(by: .pi / 2)
        default:
            break
        }
    }
}
