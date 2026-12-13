import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Cross-Platform Image Transcoder (HEIC / Display P3 / EXIF -> sRGB JPEG or PNG)

public enum ImageTranscoder {
    public static let longScreenshotMinLongEdge: Int = 2560
    public static let longScreenshotMinAspectRatio: Double = 2.8
    public static let longScreenshotMaxShortEdge: Int = 1440
    public static let longScreenshotMaxLongEdge: Int = 16384

    private static let passthroughMimes: Set<String> = ["image/svg+xml", "image/gif", "application/pdf"]

    public static func isPdfBytes(_ data: Data, mimeHint: String? = nil) -> Bool {
        if let hint = mimeHint?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           hint == "application/pdf" {
            return true
        }
        guard data.count >= 5 else { return false }
        return data.starts(with: [0x25, 0x50, 0x44, 0x46, 0x2D]) // "%PDF-"
    }

    public static func isGifBytes(_ data: Data, mimeHint: String? = nil) -> Bool {
        if data.count >= 6 && data.starts(with: [0x47, 0x49, 0x46, 0x38]) { // "GIF8"
            return true
        }
        if let hint = mimeHint?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           hint == "image/gif" && !data.isEmpty {
            return true
        }
        return false
    }

    public static func sniffMimeAndExt(bytes: Data, declaredMime: String = "") -> (mime: String, ext: String) {
        if bytes.count >= 6 {
            let b = [UInt8](bytes.prefix(6))
            // GIF87a / GIF89a
            if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38
                && (b[4] == 0x37 || b[4] == 0x39) && b[5] == 0x61 {
                return ("image/gif", "gif")
            }
        }
        if bytes.count >= 4 {
            let b = [UInt8](bytes.prefix(4))
            // PNG: 89 50 4E 47
            if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 {
                return ("image/png", "png")
            }
            // JPEG: FF D8 FF
            if b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF {
                return ("image/jpeg", "jpg")
            }
        }
        if bytes.count >= 12 {
            let b = [UInt8](bytes.prefix(12))
            // RIFF....WEBP
            if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46
                && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 {
                return ("image/webp", "webp")
            }
        }
        let clean = declaredMime.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        if clean.contains("gif") { return ("image/gif", "gif") }
        if clean.contains("jpeg") || clean.contains("jpg") { return ("image/jpeg", "jpg") }
        if clean.contains("webp") { return ("image/webp", "webp") }
        return ("image/png", "png")
    }

    /// Reads oriented `(width, height)` from image header metadata without full pixel bitmap decoding.
    public static func orientedDimensions(of rawData: Data) -> (width: Int, height: Int)? {
        guard !rawData.isEmpty, !isPdfBytes(rawData) else { return nil }
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else { return nil }
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           pw > 0, ph > 0 {
            let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let swap = (5...8).contains(orientation)
            return swap ? (ph, pw) : (pw, ph)
        }
        guard let cg = CGImageSourceCreateImageAtIndex(source, 0, nil), cg.width > 0, cg.height > 0 else {
            return nil
        }
        return (cg.width, cg.height)
    }

    public static func isUltraLongDimensions(width: Int, height: Int) -> Bool {
        let longSide = max(width, height)
        let shortSide = min(width, height)
        guard shortSide > 0 else { return false }
        return longSide > longScreenshotMinLongEdge
            && (Double(longSide) / Double(shortSide)) >= longScreenshotMinAspectRatio
    }

    /// Vault encryption normalization:
    /// - Standard images: `maxLongEdge = 3840`, `maxBytes = 4 MiB`.
    /// - Ultra-long screenshots (`long > 2560 && long / short >= 2.8`): `shortEdge <= 1440`, `longEdge <= 16384`, `maxBytes = 6 MiB`.
    public static func normalizeForVault(
        _ rawData: Data,
        preferredMime: String? = nil,
        maxLongEdge: Int = 3840,
        maxBytes: Int = 4 * 1024 * 1024
    ) throws -> (data: Data, mime: String) {
        try normalizeInternal(
            rawData,
            preferredMime: preferredMime,
            standardMaxLongEdge: maxLongEdge,
            standardMaxBytes: maxBytes,
            enableLongScreenshotPolicy: maxLongEdge >= 3840,
            longScreenshotMaxBytes: max(maxBytes, 6 * 1024 * 1024),
            maxShortEdge: nil
        )
    }

    /// OCR upload normalization:
    /// - Preserves `application/pdf` untouched.
    /// - Standard images / canvas exports: `maxLongEdge = 3840`, `maxBytes = 8 MiB`.
    /// - Ultra-long screenshots (`long > 2560 && long / short >= 2.8`): `shortEdge <= 1440`, `longEdge <= 16384`, `maxBytes = 8 MiB`.
    public static func normalizeForOcr(
        _ rawData: Data,
        preferredMime: String? = nil
    ) throws -> (data: Data, mime: String) {
        try normalizeInternal(
            rawData,
            preferredMime: preferredMime,
            standardMaxLongEdge: 3840,
            standardMaxBytes: 8 * 1024 * 1024,
            enableLongScreenshotPolicy: true,
            longScreenshotMaxBytes: 8 * 1024 * 1024,
            maxShortEdge: nil,
            preserveGif: false
        )
    }

    internal static func normalizeInternal(
        _ rawData: Data,
        preferredMime: String? = nil,
        standardMaxLongEdge: Int = 3840,
        standardMaxBytes: Int = 4 * 1024 * 1024,
        enableLongScreenshotPolicy: Bool = true,
        longScreenshotMaxBytes: Int = 6 * 1024 * 1024,
        maxShortEdge: Int? = nil,
        preserveGif: Bool = true
    ) throws -> (data: Data, mime: String) {
        guard !rawData.isEmpty else {
            throw VaultError.invalidArgument("图片数据为空")
        }
        let hintMime = (preferredMime ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isPdfBytes(rawData, mimeHint: hintMime) {
            return (rawData, "application/pdf")
        }
        if preserveGif && isGifBytes(rawData, mimeHint: hintMime) {
            return (rawData, "image/gif")
        }
        if hintMime == "image/svg+xml" {
            return (rawData, hintMime)
        }

        return autoreleasepool {
            guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                let fallback = hintMime.isEmpty ? "image/png" : hintMime
                return (rawData, fallback)
            }

            let uti = (CGImageSourceGetType(source) as String?)?.lowercased() ?? ""
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1

            let srcW = cgImage.width
            let srcH = cgImage.height
            let orientedSwap = (5...8).contains(orientation)
            let orientedW = orientedSwap ? srcH : srcW
            let orientedH = orientedSwap ? srcW : srcH
            let curLong = max(orientedW, orientedH)
            let curShort = max(1, min(orientedW, orientedH))

            let isLongShot = enableLongScreenshotPolicy && isUltraLongDimensions(width: orientedW, height: orientedH)
            let effMaxLong = isLongShot ? longScreenshotMaxLongEdge : max(1, standardMaxLongEdge)
            let effMaxShort: Int? = isLongShot ? (maxShortEdge ?? longScreenshotMaxShortEdge) : maxShortEdge
            let effMaxBytes = isLongShot ? longScreenshotMaxBytes : max(1024, standardMaxBytes)

            var scale = 1.0
            if curLong > effMaxLong {
                scale = min(scale, Double(effMaxLong) / Double(curLong))
            }
            if let capShort = effMaxShort, curShort > capShort {
                scale = min(scale, Double(capShort) / Double(curShort))
            }

            let isStandardJpegOrPng = (uti == UTType.jpeg.identifier.lowercased() || uti == UTType.png.identifier.lowercased())
                && !hintMime.contains("heic") && !hintMime.contains("heif")

            if isStandardJpegOrPng && orientation == 1 && scale >= 0.999999 && rawData.count <= effMaxBytes {
                let cleanMime = uti == UTType.png.identifier.lowercased() ? "image/png" : "image/jpeg"
                return (rawData, cleanMime)
            }

            let dstW = max(1, Int((Double(orientedW) * scale).rounded()))
            let dstH = max(1, Int((Double(orientedH) * scale).rounded()))

            let hasAlpha: Bool = {
                switch cgImage.alphaInfo {
                case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
                    return true
                default:
                    return false
                }
            }()

            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
                return (rawData, hintMime.isEmpty ? "image/jpeg" : hintMime)
            }
            let bitmapInfo: UInt32 = hasAlpha
                ? CGImageAlphaInfo.premultipliedLast.rawValue
                : CGImageAlphaInfo.noneSkipLast.rawValue

            guard let ctx = CGContext(
                data: nil,
                width: dstW,
                height: dstH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return (rawData, hintMime.isEmpty ? "image/jpeg" : hintMime)
            }

            if !hasAlpha {
                ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
            }
            ctx.interpolationQuality = .high
            applyExifTransform(ctx: ctx, orientation: orientation, dstW: CGFloat(dstW), dstH: CGFloat(dstH))

            let drawRect = orientedSwap
                ? CGRect(x: 0, y: 0, width: CGFloat(dstH), height: CGFloat(dstW))
                : CGRect(x: 0, y: 0, width: CGFloat(dstW), height: CGFloat(dstH))
            ctx.draw(cgImage, in: drawRect)

            guard let rendered = ctx.makeImage() else {
                return (rawData, hintMime.isEmpty ? "image/jpeg" : hintMime)
            }

            if hasAlpha && (hintMime.contains("png") || uti == UTType.png.identifier.lowercased()) {
                if let pngData = autoreleasepool(invoking: { encodeCGImage(rendered, type: UTType.png.identifier as CFString, quality: nil) }),
                   pngData.count <= effMaxBytes {
                    return (pngData, "image/png")
                }
            }

            var quality: Double = 0.88
            while quality >= 0.48 {
                if let jpgData = autoreleasepool(invoking: { encodeCGImage(rendered, type: UTType.jpeg.identifier as CFString, quality: quality) }) {
                    if jpgData.count <= effMaxBytes || quality <= 0.50 {
                        return (jpgData, "image/jpeg")
                    }
                }
                quality -= 0.12
            }
            return (rawData, hintMime.isEmpty ? "image/jpeg" : hintMime)
        }
    }

    private static func encodeCGImage(_ image: CGImage, type: CFString, quality: Double?) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type, 1, nil) else { return nil }
        var opts: [CFString: Any] = [:]
        if let q = quality {
            opts[kCGImageDestinationLossyCompressionQuality] = q
        }
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static func applyExifTransform(ctx: CGContext, orientation: Int, dstW: CGFloat, dstH: CGFloat) {
        switch orientation {
        case 2: // Flip horizontal
            ctx.translateBy(x: dstW, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case 3: // Rotate 180
            ctx.translateBy(x: dstW, y: dstH)
            ctx.rotate(by: .pi)
        case 4: // Flip vertical
            ctx.translateBy(x: 0, y: dstH)
            ctx.scaleBy(x: 1, y: -1)
        case 5: // Transpose
            ctx.translateBy(x: 0, y: dstH)
            ctx.rotate(by: -.pi / 2)
            ctx.translateBy(x: dstH, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case 6: // Rotate 90 CW
            ctx.translateBy(x: 0, y: dstH)
            ctx.rotate(by: -.pi / 2)
        case 7: // Transverse
            ctx.translateBy(x: dstW, y: 0)
            ctx.rotate(by: .pi / 2)
            ctx.translateBy(x: dstH, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case 8: // Rotate 90 CCW
            ctx.translateBy(x: dstW, y: 0)
            ctx.rotate(by: .pi / 2)
        default:
            break
        }
    }
}

// MARK: - Fullscreen Image Preview Transform Math

public enum PreviewTransformMath {
    public struct TransformState: Sendable, Equatable {
        public var scale: Double
        public var offsetX: Double
        public var offsetY: Double

        public init(scale: Double, offsetX: Double, offsetY: Double) {
            self.scale = scale
            self.offsetX = offsetX
            self.offsetY = offsetY
        }
    }

    public static func clampOffset(
        rawX: Double,
        rawY: Double,
        targetScale: Double,
        stageWidth: Double,
        stageHeight: Double
    ) -> (x: Double, y: Double) {
        if targetScale <= 1.0 || stageWidth <= 0.0 || stageHeight <= 0.0 {
            return (0.0, 0.0)
        }
        let maxX = stageWidth * (targetScale - 1.0) * 0.5
        let maxY = stageHeight * (targetScale - 1.0) * 0.5
        let cx = min(max(rawX, -maxX), maxX)
        let cy = min(max(rawY, -maxY), maxY)
        return (cx, cy)
    }

    public static func computePinchTransform(
        currentScale: Double,
        currentOffsetX: Double,
        currentOffsetY: Double,
        centroidX: Double,
        centroidY: Double,
        panX: Double,
        panY: Double,
        zoom: Double,
        stageWidth: Double,
        stageHeight: Double,
        minScale: Double = 1.0,
        maxScale: Double = 5.0
    ) -> TransformState {
        let safePrev = min(max(currentScale, minScale), maxScale)
        let safeZoom = (zoom.isFinite && zoom > 0.0) ? zoom : 1.0
        let nextScale = min(max(safePrev * safeZoom, minScale), maxScale)
        if nextScale <= 1.01 || stageWidth <= 0.0 || stageHeight <= 0.0 {
            return TransformState(scale: nextScale, offsetX: 0.0, offsetY: 0.0)
        }
        let actualZoom = nextScale / safePrev
        let centerX = stageWidth * 0.5
        let centerY = stageHeight * 0.5
        let relX = centroidX - centerX - currentOffsetX
        let relY = centroidY - centerY - currentOffsetY
        let rawX = currentOffsetX + panX - relX * (actualZoom - 1.0)
        let rawY = currentOffsetY + panY - relY * (actualZoom - 1.0)
        let clamped = clampOffset(
            rawX: rawX,
            rawY: rawY,
            targetScale: nextScale,
            stageWidth: stageWidth,
            stageHeight: stageHeight
        )
        return TransformState(scale: nextScale, offsetX: clamped.x, offsetY: clamped.y)
    }
}
