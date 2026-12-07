import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pure-Swift freehand geometric shape recognizer & sketch handwriting rasterizer (`v4.3.0`).
/// Operates directly on `note.content["strokes"]` & `note.content["shapes"]` without touching WebCanvas JS files.
public enum SketchSmartEngine {

    public struct Point2D: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var pressure: Double

        public init(x: Double, y: Double, pressure: Double = 1.0) {
            self.x = x
            self.y = y
            self.pressure = pressure
        }
    }

    public enum RecognizedShapeKind: String, Sendable, Equatable {
        case line
        case arrow
        case rectangle
        case triangle
        case circle
        case ellipse
    }

    // MARK: - 1. Freehand Shape Beautification (`图形规整`)

    public static func beautifySketchContent(
        _ content: [String: JSONValue]
    ) -> (content: [String: JSONValue], convertedCount: Int) {
        guard let rawStrokes = content["strokes"]?.arrayValue, !rawStrokes.isEmpty else {
            return (content, 0)
        }

        var updatedStrokes = rawStrokes
        var convertedCount = 0

        for idx in updatedStrokes.indices {
            guard var strokeObj = updatedStrokes[idx].objectValue else { continue }
            let tool = (strokeObj["tool"]?.stringValue ?? "pen").lowercased()
            if tool == "eraser" { continue }

            let pts = parseStrokePoints(strokeObj["points"])
            guard pts.count >= 3 else { continue }

            if let snapped = recognizeAndSnapStroke(pts) {
                strokeObj["points"] = encodeStrokePoints(snapped.points)
                updatedStrokes[idx] = .object(strokeObj)
                convertedCount += 1
            }
        }

        guard convertedCount > 0 else {
            return (content, 0)
        }

        var nextContent = content
        nextContent["strokes"] = .array(updatedStrokes)
        return (nextContent, convertedCount)
    }

    public static func classifyStrokeShape(_ points: [Point2D]) -> RecognizedShapeKind? {
        recognizeAndSnapStroke(points)?.kind
    }

    internal static func recognizeAndSnapStroke(
        _ rawPoints: [Point2D]
    ) -> (kind: RecognizedShapeKind, points: [Point2D])? {
        let pts = deduplicateSequentialPoints(rawPoints, minDist: 0.5)
        guard pts.count >= 3 else { return nil }

        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var pathLen = 0.0

        for i in pts.indices {
            let p = pts[i]
            if p.x < minX { minX = p.x }
            if p.y < minY { minY = p.y }
            if p.x > maxX { maxX = p.x }
            if p.y > maxY { maxY = p.y }
            if i > 0 {
                pathLen += hypot(p.x - pts[i - 1].x, p.y - pts[i - 1].y)
            }
        }

        let w = maxX - minX
        let h = maxY - minY
        let diag = hypot(w, h)
        guard diag >= 16.0, pathLen >= 16.0 else { return nil }

        let first = pts[0]
        let last = pts[pts.count - 1]
        let chord = hypot(last.x - first.x, last.y - first.y)

        // 1. Straight Line Check
        if chord >= 16.0 && pathLen <= chord * 1.24 {
            var maxDev = 0.0
            for p in pts {
                let d = distanceFromPoint(p, toSegmentA: first, b: last)
                if d > maxDev { maxDev = d }
            }
            if maxDev <= max(6.0, chord * 0.085) {
                // Skip if already an exact 2-point or zero-deviation snapped segment
                if maxDev < 0.08 && pts.count <= 2 {
                    return nil
                }
                var pEnd = last
                let angleDeg = abs(atan2(pEnd.y - first.y, pEnd.x - first.x) * 180.0 / .pi)
                if angleDeg <= 4.0 || angleDeg >= 176.0 {
                    let midY = (first.y + pEnd.y) * 0.5
                    return (.line, [Point2D(x: first.x, y: midY), Point2D(x: pEnd.x, y: midY)])
                } else if abs(angleDeg - 90.0) <= 4.0 {
                    let midX = (first.x + pEnd.x) * 0.5
                    return (.line, [Point2D(x: midX, y: first.y), Point2D(x: midX, y: pEnd.y)])
                }
                return (.line, [Point2D(x: first.x, y: first.y), Point2D(x: pEnd.x, y: pEnd.y)])
            }
        }

        // 2. Single-Stroke Barbed Arrow Check (straight shaft + sharp hook at tail)
        if chord >= 24.0, let arrowPts = detectSingleStrokeArrow(pts, pathLen: pathLen) {
            return (.arrow, arrowPts)
        }

        // 3. Closed Geometric Shapes (Circle / Ellipse / Rectangle / Triangle)
        let closeThreshold = max(28.0, diag * 0.38)
        guard chord <= closeThreshold, w >= 12.0, h >= 12.0, pathLen >= diag * 1.55 else {
            return nil
        }

        var closedLoop = pts
        if chord > 1.0 {
            closedLoop.append(first)
        }

        // Skip if already snapped by a previous beautify pass
        if isAlreadyCrispClosedShape(pts, minX: minX, minY: minY, maxX: maxX, maxY: maxY) {
            return nil
        }

        // Compute ellipse radial fit error around bounding-box center
        let cx = (minX + maxX) * 0.5
        let cy = (minY + maxY) * 0.5
        let rx = max(6.0, w * 0.5)
        let ry = max(6.0, h * 0.5)
        var radialErrSqSum = 0.0
        var maxRadialErr = 0.0
        for p in pts {
            let normR = hypot((p.x - cx) / rx, (p.y - cy) / ry)
            let err = abs(normR - 1.0)
            radialErrSqSum += err * err
            if err > maxRadialErr { maxRadialErr = err }
        }
        let ellipseRmsErr = sqrt(radialErrSqSum / Double(pts.count))

        // Compute axis-aligned rectangle perimeter fit error
        var rectDistSqSum = 0.0
        for p in pts {
            let dLeft = abs(p.x - minX)
            let dRight = abs(maxX - p.x)
            let dTop = abs(p.y - minY)
            let dBottom = abs(maxY - p.y)
            let dEdge = min(min(dLeft, dRight), min(dTop, dBottom))
            rectDistSqSum += dEdge * dEdge
        }
        let rectRmsNorm = sqrt(rectDistSqSum / Double(pts.count)) / diag

        // Simplify open polyline via Ramer-Douglas-Peucker to count sharp corners
        let rdpEps = max(3.5, diag * 0.068)
        let simplified = ramerDouglasPeucker(closedLoop, epsilon: rdpEps)
        let corners = extractDistinctPolygonCorners(simplified, minCornerDist: diag * 0.11)
        let polyArea = abs(shoelaceArea(closedLoop))
        let bboxFillRatio = polyArea / max(1.0, w * h)

        // Triangle check: 3 sharp corners and good edge fit
        if corners.count == 3 && bboxFillRatio >= 0.25 && bboxFillRatio <= 0.68 {
            let triRmsNorm = rmsDistanceToPolygon(pts, vertices: corners) / diag
            if triRmsNorm <= 0.085 {
                let leveled = levelNearHorizontalTriangleEdge(corners)
                return (.triangle, buildCrispPolygonStrokePoints(vertices: leveled))
            }
        }

        // Rectangle vs Circle/Ellipse disambiguation
        let aspectRatio = max(rx, ry) / max(1.0, min(rx, ry))
        let looksLikeRect = (corners.count == 4 && rectRmsNorm <= 0.078 && bboxFillRatio >= 0.76)
            || (rectRmsNorm <= 0.048 && bboxFillRatio >= 0.83 && rectRmsNorm * 1.45 < ellipseRmsErr)

        if looksLikeRect {
            let rectVerts = [
                Point2D(x: minX, y: minY),
                Point2D(x: maxX, y: minY),
                Point2D(x: maxX, y: maxY),
                Point2D(x: minX, y: maxY),
            ]
            return (.rectangle, buildCrispPolygonStrokePoints(vertices: rectVerts))
        }

        if ellipseRmsErr <= 0.145 && maxRadialErr <= 0.34 && bboxFillRatio >= 0.56 && bboxFillRatio <= 0.90 && aspectRatio <= 3.5 {
            let isCircle = abs(rx - ry) / max(rx, ry) <= 0.22
            let snapRx = isCircle ? (rx + ry) * 0.5 : rx
            let snapRy = isCircle ? (rx + ry) * 0.5 : ry
            let sampleCount = 36
            var ring: [Point2D] = []
            ring.reserveCapacity(sampleCount + 1)
            for i in 0...sampleCount {
                let theta = (2.0 * Double.pi * Double(i)) / Double(sampleCount)
                ring.append(Point2D(x: cx + snapRx * cos(theta), y: cy + snapRy * sin(theta)))
            }
            return (isCircle ? .circle : .ellipse, ring)
        }

        // Fallback triangle if 3-4 RDP vertices form a clear 3-corner shape
        if corners.count == 3 {
            let triRmsNorm = rmsDistanceToPolygon(pts, vertices: corners) / diag
            if triRmsNorm <= 0.095 {
                let leveled = levelNearHorizontalTriangleEdge(corners)
                return (.triangle, buildCrispPolygonStrokePoints(vertices: leveled))
            }
        }

        return nil
    }

    // MARK: - 2. Sketch Handwriting OCR (`手写转文字`)

    public static func renderSketchToPngData(
        _ content: [String: JSONValue],
        maxCanvasSide: Int = 2048
    ) -> Data? {
        let rawStrokes = content["strokes"]?.arrayValue ?? []
        let rawShapes = content["shapes"]?.arrayValue ?? []

        struct ParsedStroke {
            var points: [Point2D]
            var width: Double
            var isHighlighter: Bool
        }

        var strokes: [ParsedStroke] = []
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude

        func expandBounds(x: Double, y: Double, pad: Double) {
            if x - pad < minX { minX = x - pad }
            if y - pad < minY { minY = y - pad }
            if x + pad > maxX { maxX = x + pad }
            if y + pad > maxY { maxY = y + pad }
        }

        for item in rawStrokes {
            guard let obj = item.objectValue else { continue }
            let tool = (obj["tool"]?.stringValue ?? "pen").lowercased()
            if tool == "eraser" { continue }
            let pts = parseStrokePoints(obj["points"])
            guard !pts.isEmpty else { continue }
            let w = max(1.5, obj["width"]?.doubleValue ?? 4.0)
            for p in pts {
                expandBounds(x: p.x, y: p.y, pad: w + 4.0)
            }
            strokes.append(ParsedStroke(points: pts, width: w, isHighlighter: tool == "highlighter"))
        }

        for item in rawShapes {
            guard let obj = item.objectValue else { continue }
            let kind = (obj["kind"]?.stringValue ?? obj["type"]?.stringValue ?? "rect").lowercased()
            let w = max(1.5, obj["width"]?.doubleValue ?? 3.0)
            if kind == "line" || kind == "arrow" {
                let x1 = obj["x1"]?.doubleValue ?? 0
                let y1 = obj["y1"]?.doubleValue ?? 0
                let x2 = obj["x2"]?.doubleValue ?? 0
                let y2 = obj["y2"]?.doubleValue ?? 0
                expandBounds(x: x1, y: y1, pad: w + 8)
                expandBounds(x: x2, y: y2, pad: w + 8)
            } else {
                let x = obj["x"]?.doubleValue ?? 0
                let y = obj["y"]?.doubleValue ?? 0
                let sw = abs(obj["w"]?.doubleValue ?? 120)
                let sh = abs(obj["h"]?.doubleValue ?? 60)
                expandBounds(x: x, y: y, pad: w + 6)
                expandBounds(x: x + sw, y: y + sh, pad: w + 6)
            }
        }

        guard minX.isFinite, minY.isFinite, maxX > minX, maxY > minY else {
            return nil
        }

        let margin = 44.0
        let worldW = max(64.0, (maxX - minX) + margin * 2.0)
        let worldH = max(64.0, (maxY - minY) + margin * 2.0)
        let desiredScale = 2.0
        let maxSide = Double(max(256, maxCanvasSide))
        let scale = min(desiredScale, maxSide / max(worldW, worldH))
        let pixelW = max(64, Int(ceil(worldW * scale)))
        let pixelH = max(64, Int(ceil(worldH * scale)))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: pixelW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Pure white paper background for high-contrast Vision OCR
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        // Flip to top-left canvas coordinate system matching WebCanvas `(x, y)`
        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        ctx.translateBy(x: CGFloat(-minX + margin), y: CGFloat(-minY + margin))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for stroke in strokes {
            if stroke.isHighlighter {
                ctx.setStrokeColor(red: 0.75, green: 0.75, blue: 0.75, alpha: 0.35)
                ctx.setLineWidth(CGFloat(max(6.0, stroke.width)))
            } else {
                ctx.setStrokeColor(red: 0.06, green: 0.08, blue: 0.07, alpha: 1.0)
                ctx.setLineWidth(CGFloat(max(2.2, stroke.width)))
            }

            if stroke.points.count == 1 {
                let p = stroke.points[0]
                let r = max(1.5, stroke.width * 0.5)
                ctx.setFillColor(red: 0.06, green: 0.08, blue: 0.07, alpha: 1.0)
                ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            } else {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: stroke.points[0].x, y: stroke.points[0].y))
                for i in 1..<stroke.points.count {
                    ctx.addLine(to: CGPoint(x: stroke.points[i].x, y: stroke.points[i].y))
                }
                ctx.strokePath()
            }
        }

        for item in rawShapes {
            guard let obj = item.objectValue else { continue }
            let kind = (obj["kind"]?.stringValue ?? obj["type"]?.stringValue ?? "rect").lowercased()
            let lw = CGFloat(max(2.0, obj["width"]?.doubleValue ?? 3.0))
            ctx.setStrokeColor(red: 0.08, green: 0.10, blue: 0.09, alpha: 1.0)
            ctx.setLineWidth(lw)
            if kind == "line" || kind == "arrow" {
                let x1 = obj["x1"]?.doubleValue ?? 0
                let y1 = obj["y1"]?.doubleValue ?? 0
                let x2 = obj["x2"]?.doubleValue ?? 0
                let y2 = obj["y2"]?.doubleValue ?? 0
                ctx.beginPath()
                ctx.move(to: CGPoint(x: x1, y: y1))
                ctx.addLine(to: CGPoint(x: x2, y: y2))
                ctx.strokePath()
            } else if kind == "ellipse" || kind == "circle" {
                let x = obj["x"]?.doubleValue ?? 0
                let y = obj["y"]?.doubleValue ?? 0
                let w = obj["w"]?.doubleValue ?? 120
                let h = obj["h"]?.doubleValue ?? 80
                let rect = CGRect(x: min(x, x + w), y: min(y, y + h), width: abs(w), height: abs(h))
                ctx.strokeEllipse(in: rect)
            } else if kind == "rect" {
                let x = obj["x"]?.doubleValue ?? 0
                let y = obj["y"]?.doubleValue ?? 0
                let w = obj["w"]?.doubleValue ?? 120
                let h = obj["h"]?.doubleValue ?? 80
                let rect = CGRect(x: min(x, x + w), y: min(y, y + h), width: abs(w), height: abs(h))
                ctx.stroke(rect)
            }
        }

        guard let cgImage = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    public static func recognizeSketchHandwriting(_ content: [String: JSONValue]) throws -> String {
        var collectedTextShapes: [String] = []
        if let shapes = content["shapes"]?.arrayValue {
            for item in shapes {
                guard let obj = item.objectValue else { continue }
                let kind = (obj["kind"]?.stringValue ?? obj["type"]?.stringValue ?? "").lowercased()
                if kind == "text" {
                    let txt = (obj["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !txt.isEmpty {
                        collectedTextShapes.append(txt)
                    }
                }
            }
        }

        var ocrText = ""
        if let pngData = renderSketchToPngData(content) {
            ocrText = (try? OfflineAiEngine.shared.recognizeImageData(pngData))?
                .text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        if !collectedTextShapes.isEmpty {
            var combined = ocrText
            for txt in collectedTextShapes where !combined.contains(txt) {
                combined = combined.isEmpty ? txt : "\(combined)\n\(txt)"
            }
            return combined.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ocrText
    }

    // MARK: - Internal Geometry Helpers

    public static func parseStrokePoints(_ raw: JSONValue?) -> [Point2D] {
        guard let arr = raw?.arrayValue else { return [] }
        var out: [Point2D] = []
        out.reserveCapacity(arr.count)
        for item in arr {
            if let tuple = item.arrayValue, tuple.count >= 2 {
                if let x = tuple[0].doubleValue, let y = tuple[1].doubleValue, x.isFinite, y.isFinite {
                    let p = tuple.count >= 3 ? (tuple[2].doubleValue ?? 1.0) : 1.0
                    out.append(Point2D(x: x, y: y, pressure: min(1.5, max(0.35, p))))
                }
            } else if let obj = item.objectValue {
                if let x = obj["x"]?.doubleValue, let y = obj["y"]?.doubleValue, x.isFinite, y.isFinite {
                    let p = obj["p"]?.doubleValue ?? obj["pressure"]?.doubleValue ?? 1.0
                    out.append(Point2D(x: x, y: y, pressure: min(1.5, max(0.35, p))))
                }
            }
        }
        return out
    }

    public static func encodeStrokePoints(_ points: [Point2D]) -> JSONValue {
        .array(
            points.map { pt in
                .array([
                    .double((pt.x * 10.0).rounded() / 10.0),
                    .double((pt.y * 10.0).rounded() / 10.0),
                    .double(1.0),
                ])
            }
        )
    }

    private static func deduplicateSequentialPoints(_ pts: [Point2D], minDist: Double) -> [Point2D] {
        guard let first = pts.first else { return [] }
        var out: [Point2D] = [first]
        out.reserveCapacity(pts.count)
        for p in pts.dropFirst() {
            let prev = out[out.count - 1]
            if hypot(p.x - prev.x, p.y - prev.y) >= minDist {
                out.append(p)
            }
        }
        if out.count == 1, let last = pts.last, hypot(last.x - first.x, last.y - first.y) > 0 {
            out.append(last)
        }
        return out
    }

    private static func distanceFromPoint(_ p: Point2D, toSegmentA a: Point2D, b: Point2D) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 1e-9 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = min(1.0, max(0.0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let projX = a.x + t * dx
        let projY = a.y + t * dy
        return hypot(p.x - projX, p.y - projY)
    }

    private static func ramerDouglasPeucker(_ points: [Point2D], epsilon: Double) -> [Point2D] {
        guard points.count > 2 else { return points }
        var maxDist = 0.0
        var splitIdx = 0
        let first = points[0]
        let last = points[points.count - 1]

        for i in 1..<(points.count - 1) {
            let d = distanceFromPoint(points[i], toSegmentA: first, b: last)
            if d > maxDist {
                maxDist = d
                splitIdx = i
            }
        }

        if maxDist > epsilon {
            let left = ramerDouglasPeucker(Array(points[0...splitIdx]), epsilon: epsilon)
            let right = ramerDouglasPeucker(Array(points[splitIdx..<points.count]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        }
        return [first, last]
    }

    private static func extractDistinctPolygonCorners(
        _ simplifiedClosed: [Point2D],
        minCornerDist: Double
    ) -> [Point2D] {
        guard simplifiedClosed.count >= 4 else { return [] }
        // Drop closing duplicate vertex
        var verts = Array(simplifiedClosed.dropLast())
        // Merge vertices that are very close together (including seam between last and first)
        var merged: [Point2D] = []
        for v in verts {
            if let prev = merged.last, hypot(v.x - prev.x, v.y - prev.y) < minCornerDist {
                continue
            }
            merged.append(v)
        }
        if merged.count >= 2,
           let first = merged.first,
           let last = merged.last,
           hypot(first.x - last.x, first.y - last.y) < minCornerDist {
            merged.removeLast()
        }
        guard merged.count >= 3 else { return merged }

        // Prune nearly-collinear vertices (interior angle > 156 deg)
        var filtered: [Point2D] = []
        let n = merged.count
        for i in 0..<n {
            let prev = merged[(i - 1 + n) % n]
            let curr = merged[i]
            let next = merged[(i + 1) % n]
            let v1x = prev.x - curr.x
            let v1y = prev.y - curr.y
            let v2x = next.x - curr.x
            let v2y = next.y - curr.y
            let l1 = hypot(v1x, v1y)
            let l2 = hypot(v2x, v2y)
            guard l1 > 1e-6, l2 > 1e-6 else { continue }
            let cosAngle = min(1.0, max(-1.0, (v1x * v2x + v1y * v2y) / (l1 * l2)))
            let interiorDeg = acos(cosAngle) * 180.0 / .pi
            if interiorDeg <= 156.0 {
                filtered.append(curr)
            }
        }
        return filtered
    }

    private static func shoelaceArea(_ closedPoints: [Point2D]) -> Double {
        guard closedPoints.count >= 3 else { return 0.0 }
        var sum = 0.0
        for i in 0..<(closedPoints.count - 1) {
            sum += closedPoints[i].x * closedPoints[i + 1].y - closedPoints[i + 1].x * closedPoints[i].y
        }
        return sum * 0.5
    }

    private static func rmsDistanceToPolygon(_ points: [Point2D], vertices: [Point2D]) -> Double {
        guard !points.isEmpty, vertices.count >= 3 else { return .greatestFiniteMagnitude }
        var sumSq = 0.0
        let m = vertices.count
        for p in points {
            var best = Double.greatestFiniteMagnitude
            for i in 0..<m {
                let d = distanceFromPoint(p, toSegmentA: vertices[i], b: vertices[(i + 1) % m])
                if d < best { best = d }
            }
            sumSq += best * best
        }
        return sqrt(sumSq / Double(points.count))
    }

    /// Emits corner-anchored straight edge samples so `sketch-editor.js`'s quadratic midpoint spline
    /// renders razor-sharp polygon corners while every point lies strictly on the polygon perimeter.
    private static func buildCrispPolygonStrokePoints(vertices: [Point2D]) -> [Point2D] {
        guard vertices.count >= 3 else { return vertices }
        var out: [Point2D] = []
        let m = vertices.count
        for i in 0..<m {
            let a = vertices[i]
            let b = vertices[(i + 1) % m]
            let edgeLen = hypot(b.x - a.x, b.y - a.y)
            let anchorT = min(0.06, max(0.01, 1.8 / max(10.0, edgeLen)))
            let steps: [Double] = [0.0, anchorT, 0.5, 1.0 - anchorT]
            for t in steps {
                out.append(Point2D(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        out.append(vertices[0])
        return out
    }

    private static func levelNearHorizontalTriangleEdge(_ vertices: [Point2D]) -> [Point2D] {
        guard vertices.count == 3 else { return vertices }
        var out = vertices
        for i in 0..<3 {
            let j = (i + 1) % 3
            let dx = out[j].x - out[i].x
            let dy = out[j].y - out[i].y
            let deg = abs(atan2(dy, dx) * 180.0 / .pi)
            if deg <= 5.0 || deg >= 175.0 {
                let midY = (out[i].y + out[j].y) * 0.5
                out[i].y = midY
                out[j].y = midY
                break
            }
        }
        return out
    }

    private static func detectSingleStrokeArrow(_ pts: [Point2D], pathLen: Double) -> [Point2D]? {
        guard pts.count >= 5, pathLen >= 36.0 else { return nil }
        let start = pts[0]
        // Find the point farthest from `start` as candidate arrow tip
        var tipIdx = 0
        var maxShaftLen = 0.0
        for i in 1..<pts.count {
            let d = hypot(pts[i].x - start.x, pts[i].y - start.y)
            if d > maxShaftLen {
                maxShaftLen = d
                tipIdx = i
            }
        }
        guard tipIdx >= 2, tipIdx < pts.count - 1, maxShaftLen >= 28.0 else { return nil }
        let tip = pts[tipIdx]
        let tail = pts[pts.count - 1]
        let barbLen = hypot(tail.x - tip.x, tail.y - tip.y)
        guard barbLen >= 7.0, barbLen <= maxShaftLen * 0.48 else { return nil }

        // Shaft from `start` to `tip` must be straight
        var maxShaftDev = 0.0
        for i in 0...tipIdx {
            let d = distanceFromPoint(pts[i], toSegmentA: start, b: tip)
            if d > maxShaftDev { maxShaftDev = d }
        }
        guard maxShaftDev <= max(5.5, maxShaftLen * 0.075) else { return nil }

        // Angle between `start -> tip` and `tip -> tail` must turn back sharply (hook > 118 deg)
        let sx = tip.x - start.x
        let sy = tip.y - start.y
        let bx = tail.x - tip.x
        let by = tail.y - tip.y
        let cosTurn = min(1.0, max(-1.0, (sx * bx + sy * by) / max(1e-6, maxShaftLen * barbLen)))
        let turnDeg = acos(cosTurn) * 180.0 / .pi
        guard turnDeg >= 118.0 && turnDeg <= 168.0 else { return nil }

        let shaftAngle = atan2(sy, sx)
        let headLen = min(max(12.0, maxShaftLen * 0.18), 26.0)
        let spread = Double.pi / 6.0
        let leftBarb = Point2D(
            x: tip.x - headLen * cos(shaftAngle - spread),
            y: tip.y - headLen * sin(shaftAngle - spread)
        )
        let rightBarb = Point2D(
            x: tip.x - headLen * cos(shaftAngle + spread),
            y: tip.y - headLen * sin(shaftAngle + spread)
        )
        return [
            start,
            Point2D(x: start.x + sx * 0.96, y: start.y + sy * 0.96),
            tip,
            leftBarb,
            tip,
            rightBarb,
        ]
    }

    private static func isAlreadyCrispClosedShape(
        _ pts: [Point2D],
        minX: Double,
        minY: Double,
        maxX: Double,
        maxY: Double
    ) -> Bool {
        guard let first = pts.first, let last = pts.last,
              hypot(first.x - last.x, first.y - last.y) <= 0.2 else {
            return false
        }
        if pts.count == 37 {
            let cx = (minX + maxX) * 0.5
            let cy = (minY + maxY) * 0.5
            let rx = max(1.0, (maxX - minX) * 0.5)
            let ry = max(1.0, (maxY - minY) * 0.5)
            let maxErr = pts.map { abs(hypot(($0.x - cx) / rx, ($0.y - cy) / ry) - 1.0) }.max() ?? 1.0
            if maxErr <= 0.012 { return true }
        }
        if pts.count == 17 {
            let maxRectErr = pts.map { p -> Double in
                min(min(abs(p.x - minX), abs(maxX - p.x)), min(abs(p.y - minY), abs(maxY - p.y)))
            }.max() ?? 1.0
            if maxRectErr <= 0.15 { return true }
        }
        if pts.count == 13 {
            let v0 = pts[0]
            let v1 = pts[4]
            let v2 = pts[8]
            let rms = rmsDistanceToPolygon(pts, vertices: [v0, v1, v2])
            if rms <= 0.15 { return true }
        }
        return false
    }
}
