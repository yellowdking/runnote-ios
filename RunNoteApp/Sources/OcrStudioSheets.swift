import Foundation
import PDFKit
import RunNoteCore
import SwiftUI
import UIKit

// MARK: - Thread-Safe Serialized PDF Page Renderer & Security-Scoped Wrapper

actor PdfPageRenderSerialQueue {
    func renderPage(in session: ScopedPdfDocument, oneBasedPage: Int) -> (aspect: CGSize, thumb: UIImage?)? {
        var result: (CGSize, UIImage?)?
        autoreleasepool {
            guard let pg = session.document.page(at: oneBasedPage - 1) else { return }
            let aspect = PdfZoneProcessor.uprightPageSize(for: pg)
            let img = pg.thumbnail(of: CGSize(width: 960, height: 1280), for: .cropBox)
            result = (aspect, img)
        }
        return result
    }
}

final class ScopedPdfDocument: Identifiable, @unchecked Sendable {
    let id = UUID()
    let url: URL
    let document: PDFDocument
    let totalPages: Int
    let firstPageAspect: CGSize
    let firstPageIsPortrait: Bool
    let renderActor = PdfPageRenderSerialQueue()
    private let hasSecurityScope: Bool

    init?(url: URL) {
        let granted = url.startAccessingSecurityScopedResource()
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            if granted {
                url.stopAccessingSecurityScopedResource()
            }
            return nil
        }
        let firstAspect: CGSize
        if let p0 = doc.page(at: 0) {
            firstAspect = PdfZoneProcessor.uprightPageSize(for: p0)
        } else {
            firstAspect = CGSize(width: 595, height: 842)
        }
        self.url = url
        self.document = doc
        self.totalPages = doc.pageCount
        self.firstPageAspect = firstAspect
        self.firstPageIsPortrait = (firstAspect.height >= firstAspect.width)
        self.hasSecurityScope = granted
    }

    deinit {
        if hasSecurityScope {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

// MARK: - Perspective Rectification Request & Sheet (`区域矫正`)

struct PerspectiveCropRequest: Identifiable {
    enum SourceMode {
        case existingAsset(assetId: String)
        case cameraCapture
        case externalOnly
    }

    let id = UUID()
    let imageData: Data
    let mime: String
    let mode: SourceMode
}

struct PerspectiveCropSheet: View {
    let request: PerspectiveCropRequest
    let onConfirm: (_ rectifiedJpeg: Data, _ secondaryToggleOn: Bool) -> Void

    @Environment(\.dismiss) private var dismiss

    private let stageBg = Color(red: 0.071, green: 0.086, blue: 0.082) // #121615
    private let celadon = Color(red: 0.420, green: 0.702, blue: 0.608) // #6BB39B
    private let amber = Color(red: 0.878, green: 0.639, blue: 0.306)

    @State private var basePreviewImage: UIImage?
    @State private var rotatedPreviewImage: UIImage?
    @State private var initialAutoQuad: NormalizedQuad = .defaultInset
    @State private var autoQuad: NormalizedQuad = .defaultInset
    /// Stored directly in rotated display `[0..1]` coordinates `[topLeft, topRight, bottomRight, bottomLeft]`.
    @State private var quad: NormalizedQuad = .defaultInset
    @State private var hasManualQuadEdit: Bool = false
    @State private var quarterTurns: Int = 0
    @State private var rotateDetectTask: Task<Void, Never>?
    @State private var aspectPreset: AspectPreset = .auto
    @State private var enhance: Bool = false
    @State private var replaceOriginal: Bool = false
    @State private var insertIntoNote: Bool = true
    @State private var isWarping: Bool = false
    @State private var decodeFailed: Bool = false
    @State private var errorHint: String = ""

    private enum QuadHandle: Equatable {
        case topLeft, topRight, bottomRight, bottomLeft
        case edgeTop, edgeRight, edgeBottom, edgeLeft
    }

    @State private var activeHandle: QuadHandle?
    @State private var dragStartDisplayQuad: [CGPoint]?
    @State private var loupeDisplayNorm: CGPoint?
    @State private var fingerStagePoint: CGPoint?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            stageArea
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if !errorHint.isEmpty {
                    Text(errorHint)
                        .font(.system(size: 12))
                        .foregroundStyle(amber)
                        .padding(.vertical, 4)
                }
                aspectPresetBar
                bottomBar
            }
            .background(stageBg)
        }
        .background(stageBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task(id: request.id) {
            decodeFailed = false
            let raw = request.imageData
            let loaded: (UIImage?, NormalizedQuad) = await Task.detached(priority: .userInitiated) {
                let preview = downsampledUIImage(from: raw, maxPixelSize: 1600)
                let detected = preview != nil ? PerspectiveRectifier.detectQuad(imageData: raw) : .defaultInset
                return (preview, detected)
            }.value
            guard let img = loaded.0 else {
                decodeFailed = true
                errorHint = "无法读取图片"
                return
            }
            basePreviewImage = img
            rotatedPreviewImage = img
            initialAutoQuad = loaded.1
            autoQuad = loaded.1
            quad = loaded.1
            hasManualQuadEdit = false
        }
        .onDisappear {
            rotateDetectTask?.cancel()
        }
    }

    // MARK: - Top, Preset & Bottom Bars

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("取消") {
                rotateDetectTask?.cancel()
                dismiss()
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))

            Spacer()

            Text("区域矫正")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)

            Spacer()

            Button {
                handleRotate90Clockwise()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "rotate.right")
                    Text("旋转")
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.white.opacity(0.12), in: Capsule())
            }
            .disabled(isWarping || basePreviewImage == nil)

            Button {
                enhance.toggle()
            } label: {
                Text("增强")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(enhance ? Color.black : .white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(enhance ? celadon : .white.opacity(0.12), in: Capsule())
            }
            .disabled(isWarping)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var aspectPresetBar: some View {
        HStack(spacing: 8) {
            ForEach(AspectPreset.allCases) { preset in
                let active = (aspectPreset == preset)
                Button {
                    aspectPreset = preset
                } label: {
                    Text(preset.label)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Color.black : .white.opacity(0.85))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(active ? celadon : .white.opacity(0.10), in: Capsule())
                }
                .disabled(isWarping)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var bottomBar: some View {
        let isValidQuad = quad.isConvex
        return HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        rotateDetectTask?.cancel()
                        quarterTurns = 0
                        rotatedPreviewImage = basePreviewImage
                        autoQuad = initialAutoQuad
                        quad = initialAutoQuad
                        hasManualQuadEdit = false
                        errorHint = ""
                    } label: {
                        Text("重置")
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.white.opacity(0.10), in: Capsule())
                    }
                    .disabled(isWarping)

                    Button {
                        rotateDetectTask?.cancel()
                        hasManualQuadEdit = true
                        quad = .fullFrame
                        errorHint = ""
                    } label: {
                        Text("铺满")
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.white.opacity(0.10), in: Capsule())
                    }
                    .disabled(isWarping)

                    switch request.mode {
                    case .existingAsset:
                        Button {
                            replaceOriginal.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                if replaceOriginal {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                }
                                Text("替换原图")
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .foregroundStyle(replaceOriginal ? celadon : .white.opacity(0.82))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(replaceOriginal ? celadon.opacity(0.22) : Color.clear, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(replaceOriginal ? celadon : .white.opacity(0.22), lineWidth: 1)
                            )
                        }
                        .disabled(isWarping)
                    case .cameraCapture:
                        Button {
                            insertIntoNote.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                if insertIntoNote {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                }
                                Text("插入笔记")
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .foregroundStyle(insertIntoNote ? celadon : .white.opacity(0.82))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(insertIntoNote ? celadon.opacity(0.22) : Color.clear, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(insertIntoNote ? celadon : .white.opacity(0.22), lineWidth: 1)
                            )
                        }
                        .disabled(isWarping)
                    case .externalOnly:
                        EmptyView()
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                confirmWarp()
            } label: {
                HStack(spacing: 6) {
                    if isWarping {
                        ProgressView()
                            .tint(.black)
                            .scaleEffect(0.8)
                    }
                    Text("确认")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
                .foregroundStyle(isValidQuad ? Color.black : .white.opacity(0.45))
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(isValidQuad ? celadon : .white.opacity(0.15), in: Capsule())
            }
            .disabled(!isValidQuad || isWarping || basePreviewImage == nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Interactive 4-Corner + 4-Mid-Edge Stage & Loupe

    private var stageArea: some View {
        GeometryReader { geo in
            let stageSize = geo.size
            ZStack {
                if let img = rotatedPreviewImage {
                    let imgRect = Self.aspectFitRect(imageSize: img.size, in: stageSize, inset: 22)
                    let dispPts = quad.points
                    let strokeColor = quad.isConvex ? celadon : amber

                    Image(uiImage: img)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: imgRect.width, height: imgRect.height)
                        .position(x: imgRect.midX, y: imgRect.midY)

                    Canvas { ctx, _ in
                        var maskPath = Path()
                        maskPath.addRect(imgRect)
                        maskPath.addPath(quadPath(dispPts, in: imgRect))
                        ctx.fill(maskPath, with: .color(.black.opacity(0.52)), style: FillStyle(eoFill: true))

                        let gridAlpha = activeHandle != nil ? 0.55 : 0.25
                        var gridPath = Path()
                        for frac in [CGFloat(1.0 / 3.0), CGFloat(2.0 / 3.0)] {
                            let topP = Self.lerp(dispPts[0], dispPts[1], frac)
                            let botP = Self.lerp(dispPts[3], dispPts[2], frac)
                            gridPath.move(to: Self.denorm(topP, in: imgRect))
                            gridPath.addLine(to: Self.denorm(botP, in: imgRect))

                            let leftP = Self.lerp(dispPts[0], dispPts[3], frac)
                            let rightP = Self.lerp(dispPts[1], dispPts[2], frac)
                            gridPath.move(to: Self.denorm(leftP, in: imgRect))
                            gridPath.addLine(to: Self.denorm(rightP, in: imgRect))
                        }
                        ctx.stroke(gridPath, with: .color(strokeColor.opacity(gridAlpha)), lineWidth: 0.9)

                        let border = quadPath(dispPts, in: imgRect)
                        ctx.stroke(border, with: .color(strokeColor), lineWidth: 2.2)
                    }
                    .allowsHitTesting(false)

                    ForEach(0..<4, id: \.self) { i in
                        let next = (i + 1) % 4
                        let mid = Self.lerp(dispPts[i], dispPts[next], 0.5)
                        let pt = Self.denorm(mid, in: imgRect)
                        let angle = atan2(
                            (dispPts[next].y - dispPts[i].y) * imgRect.height,
                            (dispPts[next].x - dispPts[i].x) * imgRect.width
                        )
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 20, height: 6)
                            .overlay(Capsule().strokeBorder(strokeColor, lineWidth: 1.5))
                            .rotationEffect(.radians(Double(angle)))
                            .position(pt)
                            .allowsHitTesting(false)
                    }

                    ForEach(0..<4, id: \.self) { i in
                        let pt = Self.denorm(dispPts[i], in: imgRect)
                        Circle()
                            .fill(Color.white.opacity(0.22))
                            .frame(width: 26, height: 26)
                            .overlay(Circle().strokeBorder(strokeColor, lineWidth: 2.6))
                            .overlay(Circle().fill(Color.white).frame(width: 6, height: 6))
                            .position(pt)
                            .allowsHitTesting(false)
                    }

                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    handleStageDragChanged(value: value, imgRect: imgRect)
                                }
                                .onEnded { _ in
                                    activeHandle = nil
                                    dragStartDisplayQuad = nil
                                    loupeDisplayNorm = nil
                                    fingerStagePoint = nil
                                }
                        )

                    if let focusNorm = loupeDisplayNorm, let finger = fingerStagePoint {
                        magnifierLoupe(
                            image: img,
                            focusNorm: focusNorm,
                            dispPts: dispPts,
                            strokeColor: strokeColor,
                            finger: finger,
                            stageSize: stageSize
                        )
                    }
                } else if decodeFailed {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 32))
                            .foregroundStyle(.white.opacity(0.65))
                        Text("无法读取图片")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                } else {
                    ProgressView()
                        .tint(celadon)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func magnifierLoupe(
        image: UIImage,
        focusNorm: CGPoint,
        dispPts: [CGPoint],
        strokeColor: Color,
        finger: CGPoint,
        stageSize: CGSize
    ) -> some View {
        let loupeDiameter: CGFloat = 96
        let zoom: CGFloat = 2.5
        let imgAspect = max(0.1, image.size.width / max(1, image.size.height))
        let baseW: CGFloat = imgAspect >= 1 ? 320 * imgAspect : 320
        let baseH: CGFloat = imgAspect >= 1 ? 320 : 320 / imgAspect
        let zoomedW = baseW * zoom
        let zoomedH = baseH * zoom
        let offsetX = (0.5 - focusNorm.x) * zoomedW
        let offsetY = (0.5 - focusNorm.y) * zoomedH

        let loupeCenter: CGPoint = {
            if finger.y < 110 {
                let targetX = (finger.x < stageSize.width * 0.5)
                    ? (stageSize.width - 62)
                    : 62
                return CGPoint(x: targetX, y: 62)
            }
            let clampedX = min(max(56, finger.x), stageSize.width - 56)
            return CGPoint(x: clampedX, y: max(56, finger.y - 72))
        }()

        return ZStack {
            stageBg
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: zoomedW, height: zoomedH)
                .offset(x: offsetX, y: offsetY)

            Canvas { ctx, size in
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                var poly = Path()
                for idx in 0..<4 {
                    let p = CGPoint(
                        x: center.x + (dispPts[idx].x - focusNorm.x) * zoomedW,
                        y: center.y + (dispPts[idx].y - focusNorm.y) * zoomedH
                    )
                    if idx == 0 { poly.move(to: p) } else { poly.addLine(to: p) }
                }
                poly.closeSubpath()
                ctx.stroke(poly, with: .color(strokeColor.opacity(0.9)), lineWidth: 1.8)

                var cross = Path()
                cross.move(to: CGPoint(x: center.x - 10, y: center.y))
                cross.addLine(to: CGPoint(x: center.x + 10, y: center.y))
                cross.move(to: CGPoint(x: center.x, y: center.y - 10))
                cross.addLine(to: CGPoint(x: center.x, y: center.y + 10))
                ctx.stroke(cross, with: .color(celadon), lineWidth: 1.4)
            }
        }
        .frame(width: loupeDiameter, height: loupeDiameter)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
        .shadow(color: .black.opacity(0.45), radius: 8, x: 0, y: 4)
        .position(loupeCenter)
        .allowsHitTesting(false)
    }

    // MARK: - Display-Space Rotation & Drag Helpers

    private func handleRotate90Clockwise() {
        guard let base = basePreviewImage else { return }
        rotateDetectTask?.cancel()

        let nextTurns = (quarterTurns + 1) % 4
        quarterTurns = nextTurns
        let nextImg = Self.rotateUIImageClockwise(base, turns: nextTurns)
        rotatedPreviewImage = nextImg

        // Immediately rotate existing display quad 90° CW: (x, y) -> (1 - y, x) with [BL, TL, TR, BR]
        let rotatedExisting = Self.rotateQuadClockwise90(quad)
        quad = rotatedExisting
        autoQuad = Self.rotateQuadClockwise90(autoQuad)

        guard !hasManualQuadEdit else { return }
        if nextTurns == 0 {
            autoQuad = initialAutoQuad
            quad = initialAutoQuad
            return
        }

        // Re-run auto-detect cleanly on the rotated preview thumbnail when user has not manually edited handles
        guard let rotJpeg = nextImg.jpegData(compressionQuality: 0.85) else { return }
        let expectedTurns = nextTurns
        rotateDetectTask = Task {
            let detected = await Task.detached(priority: .userInitiated) {
                PerspectiveRectifier.detectQuad(imageData: rotJpeg)
            }.value
            guard !Task.isCancelled else { return }
            if quarterTurns == expectedTurns && !hasManualQuadEdit {
                autoQuad = detected
                quad = detected
            }
        }
    }

    private func handleStageDragChanged(value: DragGesture.Value, imgRect: CGRect) {
        guard imgRect.width > 10, imgRect.height > 10 else { return }

        if activeHandle == nil {
            let currentPts = quad.points
            guard let hit = pickNearestHandle(at: value.startLocation, dispPts: currentPts, imgRect: imgRect) else {
                return
            }
            rotateDetectTask?.cancel()
            activeHandle = hit
            dragStartDisplayQuad = currentPts
        }

        guard let handle = activeHandle, var pts = dragStartDisplayQuad, pts.count == 4 else { return }
        let dx = (value.location.x - value.startLocation.x) / imgRect.width
        let dy = (value.location.y - value.startLocation.y) / imgRect.height

        let focusPoint: CGPoint
        switch handle {
        case .topLeft:
            pts[0] = Self.clampUnit(CGPoint(x: pts[0].x + dx, y: pts[0].y + dy))
            focusPoint = pts[0]
        case .topRight:
            pts[1] = Self.clampUnit(CGPoint(x: pts[1].x + dx, y: pts[1].y + dy))
            focusPoint = pts[1]
        case .bottomRight:
            pts[2] = Self.clampUnit(CGPoint(x: pts[2].x + dx, y: pts[2].y + dy))
            focusPoint = pts[2]
        case .bottomLeft:
            pts[3] = Self.clampUnit(CGPoint(x: pts[3].x + dx, y: pts[3].y + dy))
            focusPoint = pts[3]
        case .edgeTop:
            let cDx = Self.clampedEdgeDelta(dx, a: pts[0].x, b: pts[1].x)
            let cDy = Self.clampedEdgeDelta(dy, a: pts[0].y, b: pts[1].y)
            pts[0] = CGPoint(x: pts[0].x + cDx, y: pts[0].y + cDy)
            pts[1] = CGPoint(x: pts[1].x + cDx, y: pts[1].y + cDy)
            focusPoint = Self.lerp(pts[0], pts[1], 0.5)
        case .edgeRight:
            let cDx = Self.clampedEdgeDelta(dx, a: pts[1].x, b: pts[2].x)
            let cDy = Self.clampedEdgeDelta(dy, a: pts[1].y, b: pts[2].y)
            pts[1] = CGPoint(x: pts[1].x + cDx, y: pts[1].y + cDy)
            pts[2] = CGPoint(x: pts[2].x + cDx, y: pts[2].y + cDy)
            focusPoint = Self.lerp(pts[1], pts[2], 0.5)
        case .edgeBottom:
            let cDx = Self.clampedEdgeDelta(dx, a: pts[2].x, b: pts[3].x)
            let cDy = Self.clampedEdgeDelta(dy, a: pts[2].y, b: pts[3].y)
            pts[2] = CGPoint(x: pts[2].x + cDx, y: pts[2].y + cDy)
            pts[3] = CGPoint(x: pts[3].x + cDx, y: pts[3].y + cDy)
            focusPoint = Self.lerp(pts[2], pts[3], 0.5)
        case .edgeLeft:
            let cDx = Self.clampedEdgeDelta(dx, a: pts[3].x, b: pts[0].x)
            let cDy = Self.clampedEdgeDelta(dy, a: pts[3].y, b: pts[0].y)
            pts[3] = CGPoint(x: pts[3].x + cDx, y: pts[3].y + cDy)
            pts[0] = CGPoint(x: pts[0].x + cDx, y: pts[0].y + cDy)
            focusPoint = Self.lerp(pts[3], pts[0], 0.5)
        }

        hasManualQuadEdit = true
        quad = NormalizedQuad(
            topLeft: pts[0],
            topRight: pts[1],
            bottomRight: pts[2],
            bottomLeft: pts[3]
        )
        loupeDisplayNorm = focusPoint
        fingerStagePoint = value.location
    }

    private func pickNearestHandle(at pt: CGPoint, dispPts: [CGPoint], imgRect: CGRect) -> QuadHandle? {
        let hitRadius: CGFloat = 28 // >= 44pt diameter touch hit-zone
        let corners: [(QuadHandle, CGPoint)] = [
            (.topLeft, Self.denorm(dispPts[0], in: imgRect)),
            (.topRight, Self.denorm(dispPts[1], in: imgRect)),
            (.bottomRight, Self.denorm(dispPts[2], in: imgRect)),
            (.bottomLeft, Self.denorm(dispPts[3], in: imgRect)),
        ]
        var bestCorner: (QuadHandle, CGFloat)?
        for (h, p) in corners {
            let d = hypot(pt.x - p.x, pt.y - p.y)
            if d <= hitRadius && (bestCorner == nil || d < bestCorner!.1) {
                bestCorner = (h, d)
            }
        }
        if let hit = bestCorner { return hit.0 }

        let edges: [(QuadHandle, CGPoint)] = [
            (.edgeTop, Self.denorm(Self.lerp(dispPts[0], dispPts[1], 0.5), in: imgRect)),
            (.edgeRight, Self.denorm(Self.lerp(dispPts[1], dispPts[2], 0.5), in: imgRect)),
            (.edgeBottom, Self.denorm(Self.lerp(dispPts[2], dispPts[3], 0.5), in: imgRect)),
            (.edgeLeft, Self.denorm(Self.lerp(dispPts[3], dispPts[0], 0.5), in: imgRect)),
        ]
        var bestEdge: (QuadHandle, CGFloat)?
        for (h, p) in edges {
            let d = hypot(pt.x - p.x, pt.y - p.y)
            if d <= hitRadius && (bestEdge == nil || d < bestEdge!.1) {
                bestEdge = (h, d)
            }
        }
        return bestEdge?.0
    }

    private func quadPath(_ pts: [CGPoint], in rect: CGRect) -> Path {
        var path = Path()
        guard pts.count == 4 else { return path }
        path.move(to: Self.denorm(pts[0], in: rect))
        path.addLine(to: Self.denorm(pts[1], in: rect))
        path.addLine(to: Self.denorm(pts[2], in: rect))
        path.addLine(to: Self.denorm(pts[3], in: rect))
        path.closeSubpath()
        return path
    }

    private func confirmWarp() {
        guard quad.isConvex, !isWarping else { return }
        rotateDetectTask?.cancel()
        isWarping = true
        errorHint = ""
        let raw = request.imageData
        let displayQuad = quad
        let turns = quarterTurns
        let preset = aspectPreset
        let enh = enhance
        let toggleVal: Bool = {
            switch request.mode {
            case .existingAsset: return replaceOriginal
            case .cameraCapture: return insertIntoNote
            case .externalOnly: return false
            }
        }()

        Task {
            do {
                let jpegData = try await Task.detached(priority: .userInitiated) {
                    try PerspectiveRectifier.rectify(
                        imageData: raw,
                        quad: displayQuad,
                        quarterTurnsClockwise: turns,
                        aspectPreset: preset,
                        enhance: enh,
                        maxOutputEdge: 3808
                    )
                }.value
                isWarping = false
                dismiss()
                onConfirm(jpegData, toggleVal)
            } catch {
                isWarping = false
                errorHint = "矫正失败"
            }
        }
    }

    private static func rotateQuadClockwise90(_ q: NormalizedQuad) -> NormalizedQuad {
        func rot(_ p: CGPoint) -> CGPoint {
            clampUnit(CGPoint(x: 1.0 - p.y, y: p.x))
        }
        return NormalizedQuad(
            topLeft: rot(q.bottomLeft),
            topRight: rot(q.topLeft),
            bottomRight: rot(q.topRight),
            bottomLeft: rot(q.bottomRight)
        )
    }

    private static func clampUnit(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(1.0, max(0.0, p.x)), y: min(1.0, max(0.0, p.y)))
    }

    private static func clampedEdgeDelta(_ delta: CGFloat, a: CGFloat, b: CGFloat) -> CGFloat {
        let lo = max(-a, -b)
        let hi = min(1.0 - a, 1.0 - b)
        return min(hi, max(lo, delta))
    }

    private static func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private static func denorm(_ p: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height)
    }

    static func aspectFitRect(imageSize: CGSize, in container: CGSize, inset: CGFloat) -> CGRect {
        let availW = max(1, container.width - inset * 2)
        let availH = max(1, container.height - inset * 2)
        let imgW = max(1, imageSize.width)
        let imgH = max(1, imageSize.height)
        let scale = min(availW / imgW, availH / imgH)
        let w = imgW * scale
        let h = imgH * scale
        return CGRect(
            x: (container.width - w) * 0.5,
            y: (container.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    private static func rotateUIImageClockwise(_ image: UIImage, turns: Int) -> UIImage {
        let t = ((turns % 4) + 4) % 4
        guard t != 0 else { return image }
        let srcSize = image.size
        let dstSize = (t % 2 == 1)
            ? CGSize(width: srcSize.height, height: srcSize.width)
            : srcSize
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1.0
        return UIGraphicsImageRenderer(size: dstSize, format: fmt).image { rendererCtx in
            let cg = rendererCtx.cgContext
            cg.translateBy(x: dstSize.width * 0.5, y: dstSize.height * 0.5)
            cg.rotate(by: CGFloat(t) * (.pi / 2.0))
            image.draw(in: CGRect(
                x: -srcSize.width * 0.5,
                y: -srcSize.height * 0.5,
                width: srcSize.width,
                height: srcSize.height
            ))
        }
    }
}

// MARK: - Layout-Aware Table & Formula OCR Helper (`识表`)

enum OcrLayoutStudioHelper {
    static func recognizeTablesAndFormulas(
        sources: [OcrSourceItem]
    ) async -> (ok: Bool, markdown: String, error: String) {
        guard !sources.isEmpty else {
            return (false, "", "图片数据无效")
        }
        return await Task.detached(priority: .userInitiated) {
            var blocks: [String] = []
            var lastErr = ""
            for src in sources {
                do {
                    let layout = try OfflineAiEngine.shared.recognizeImageLayoutData(src.data)
                    let out = layout.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !out.isEmpty {
                        blocks.append(out)
                    } else if !layout.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        blocks.append(layout.plainText.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                } catch {
                    lastErr = error.localizedDescription
                }
            }
            if !blocks.isEmpty {
                return (true, blocks.joined(separator: "\n\n"), "")
            }
            return (false, "", lastErr.isEmpty ? "未识别到表格或文字" : lastErr)
        }.value
    }
}
