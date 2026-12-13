import RunNoteCore
import SwiftUI

private struct PresenterStroke: Identifiable {
    let id = UUID()
    let kind: String // "pen" | "highlighter"
    let color: Color
    let width: CGFloat
    var points: [CGPoint]
}

private struct PresenterLaserPoint {
    let pt: CGPoint
    let ts: TimeInterval
}

private struct IdentifiablePresenterAsset: Identifiable {
    let id: String
}

public struct NotePresenterSheet: View {
    public let note: Note
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @StateObject private var canvasController: WebCanvasBridgeController

    @State private var activeTool: String = "pen" // "browse" | "pen" | "highlighter" | "laser" | "eraser"
    @State private var activeColorIdx: Int = 0
    @State private var strokes: [PresenterStroke] = []
    @State private var currentPoints: [CGPoint] = []
    @State private var laserTrail: [PresenterLaserPoint] = []
    @State private var previewAssetId: String?

    private let penColors: [Color] = [
        Color(red: 0.776, green: 0.345, blue: 0.353), // #C6585A
        Color(red: 0.769, green: 0.533, blue: 0.306), // #C4884E
        Color(red: 0.180, green: 0.545, blue: 0.541), // #2E8B8A
        Color(red: 0.220, green: 0.486, blue: 0.651), // #387CA6
        Color(red: 0.086, green: 0.165, blue: 0.180), // #162A2E
    ]

    public init(note: Note) {
        self.note = note
        self._canvasController = StateObject(
            wrappedValue: WebCanvasBridgeController(note: note, readOnly: true)
        )
        self._activeTool = State(initialValue: note.type == "voice" ? "browse" : "pen")
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                NoteTypeBadgeView(type: note.type)
                Text(note.title.isEmpty ? "无标题" : note.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer()
                if note.type != "text" && note.type != "voice" {
                    Button("适配") {
                        canvasController.fitView()
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                }
                Button("退出") {
                    dismiss()
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.accent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(palette.bgSurface)

            Divider().overlay(palette.borderSubtle)

            ZStack(alignment: .bottom) {
                if note.type == "text" {
                    lockedTextBody
                } else if note.type == "voice" {
                    VoiceNoteReadOnlyPreviewPane(note: note, vault: viewModel.vault)
                        .padding(.bottom, 64)
                } else {
                    WebCanvasView(
                        controller: canvasController,
                        vault: viewModel.vault,
                        theme: "light"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.bgSurface)
                }

                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: laserTrail.isEmpty)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { context, _ in
                        for s in strokes {
                            drawStroke(in: &context, points: s.points, color: s.color, width: s.width, alpha: s.kind == "highlighter" ? 0.36 : 0.96)
                        }
                        if !currentPoints.isEmpty && (activeTool == "pen" || activeTool == "highlighter") {
                            drawStroke(
                                in: &context,
                                points: currentPoints,
                                color: penColors[activeColorIdx],
                                width: activeTool == "highlighter" ? 18 : 3.5,
                                alpha: activeTool == "highlighter" ? 0.36 : 0.96
                            )
                        }
                        let recent = laserTrail.filter { now - $0.ts < 0.82 }
                        if recent.count >= 2 {
                            for i in 1..<recent.count {
                                let p0 = recent[i - 1]
                                let p1 = recent[i]
                                let age = max(0, min(1, (now - p1.ts) / 0.82))
                                var seg = Path()
                                seg.move(to: p0.pt)
                                seg.addLine(to: p1.pt)
                                context.stroke(
                                    seg,
                                    with: .color(Color.red.opacity((1 - age) * 0.85)),
                                    style: StrokeStyle(lineWidth: CGFloat(5.0 * (1.0 - age * 0.45)), lineCap: .round)
                                )
                            }
                        }
                        if let tip = recent.last {
                            let age = max(0, min(1, (now - tip.ts) / 0.82))
                            let r: CGFloat = 5.5
                            let rect = CGRect(x: tip.pt.x - r, y: tip.pt.y - r, width: r * 2, height: r * 2)
                            context.fill(Path(ellipseIn: rect), with: .color(Color.red.opacity(1 - age)))
                        }
                    }
                }
                .allowsHitTesting(activeTool != "browse")
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            guard activeTool != "browse" else { return }
                            let pt = val.location
                            let now = Date().timeIntervalSinceReferenceDate
                            switch activeTool {
                            case "eraser":
                                eraseNear(pt)
                            case "laser":
                                laserTrail.removeAll { now - $0.ts > 0.82 }
                                laserTrail.append(PresenterLaserPoint(pt: pt, ts: now))
                            case "pen", "highlighter":
                                currentPoints.append(pt)
                            default:
                                break
                            }
                        }
                        .onEnded { _ in
                            if (activeTool == "pen" || activeTool == "highlighter"), !currentPoints.isEmpty {
                                strokes.append(
                                    PresenterStroke(
                                        kind: activeTool,
                                        color: penColors[activeColorIdx],
                                        width: activeTool == "highlighter" ? 18 : 3.5,
                                        points: currentPoints
                                    )
                                )
                                currentPoints.removeAll()
                            }
                        }
                )

                presenterDock
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
            }
        }
        .background(palette.bgApp.ignoresSafeArea())
        .onAppear {
            canvasController.viewModel = viewModel
        }
        .fullScreenCover(item: Binding(
            get: { previewAssetId.map { IdentifiablePresenterAsset(id: $0) } },
            set: { previewAssetId = $0?.id }
        )) { item in
            FullscreenAssetImageViewer(
                assetId: item.id,
                vault: viewModel.vault,
                onRequestRectify: nil,
                onToast: { viewModel.showToast($0) }
            )
        }
    }

    private var lockedTextBody: some View {
        let mdRaw = note.content["markdown"]?.stringValue
        let htmlRaw = note.content["html"]?.stringValue ?? ""
        let resolvedMd = NoteCodec.stripLegacyDiagramFooterMarkdown(
            (mdRaw?.isEmpty == false) ? mdRaw! : NoteCodec.htmlToMarkdown(htmlRaw)
        )
        let embeds = NoteCodec.extractTextEmbeds(content: note.content, markdown: resolvedMd)
        let diagrams = NoteCodec.extractLinkedDiagrams(content: note.content)

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TextMarkdownPreviewPane(
                    markdown: resolvedMd,
                    embeds: embeds,
                    voiceClips: parseTextVoiceClips(note.content),
                    docAttachments: parseTextDocAttachments(note.content),
                    videoAttachments: parseTextVideoAttachments(note.content),
                    readOnly: true,
                    vault: viewModel.vault,
                    onPreviewAsset: { previewAssetId = $0 },
                    onToggleTodoLine: { _ in }
                )

                if !diagrams.isEmpty {
                    TextLinkedDiagramsSection(
                        diagrams: diagrams,
                        vault: viewModel.vault,
                        editable: false,
                        onOpenDiagram: { _ in },
                        onRemoveDiagram: { _ in }
                    )
                }
            }
            .padding(18)
            .padding(.bottom, 64)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.bgSurface)
    }

    private var presenterDock: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach([
                    ("browse", "浏览"),
                    ("pen", "画笔"),
                    ("highlighter", "荧光笔"),
                    ("laser", "激光笔"),
                    ("eraser", "橡皮"),
                ], id: \.0) { key, lbl in
                    let active = (activeTool == key)
                    Button {
                        activeTool = key
                    } label: {
                        Text(lbl)
                            .font(.system(size: 12, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? palette.accent : palette.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(active ? palette.accentSoft : Color.clear, in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(active ? palette.accent : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

                ForEach(penColors.indices, id: \.self) { idx in
                    let selected = (activeColorIdx == idx)
                    Button {
                        activeColorIdx = idx
                        if activeTool != "pen" && activeTool != "highlighter" {
                            activeTool = "pen"
                        }
                    } label: {
                        Circle()
                            .fill(penColors[idx])
                            .frame(width: selected ? 20 : 16, height: selected ? 20 : 16)
                            .overlay(
                                Circle().strokeBorder(selected ? palette.bgSurface : Color.clear, lineWidth: 2)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    if !strokes.isEmpty { strokes.removeLast() }
                } label: {
                    Text("撤销")
                        .font(.system(size: 12))
                        .foregroundStyle(strokes.isEmpty ? palette.textMuted : palette.textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .disabled(strokes.isEmpty)

                Button {
                    strokes.removeAll()
                    laserTrail.removeAll()
                } label: {
                    Text("清屏")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(palette.bgSurface.opacity(0.96), in: Capsule())
        .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
    }

    private func drawStroke(in context: inout GraphicsContext, points: [CGPoint], color: Color, width: CGFloat, alpha: Double) {
        guard !points.isEmpty else { return }
        if points.count == 1 {
            let p = points[0]
            let r = width * 0.5
            context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: width, height: width)), with: .color(color.opacity(alpha)))
            return
        }
        var path = Path()
        path.move(to: points[0])
        if points.count == 2 {
            path.addLine(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(x: (points[i].x + points[i + 1].x) * 0.5, y: (points[i].y + points[i + 1].y) * 0.5)
                path.addQuadCurve(to: mid, control: points[i])
            }
            if let last = points.last {
                path.addLine(to: last)
            }
        }
        context.stroke(path, with: .color(color.opacity(alpha)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func eraseNear(_ pt: CGPoint) {
        let rSq: CGFloat = 24 * 24
        strokes.removeAll { stroke in
            stroke.points.contains { p in
                let dx = p.x - pt.x
                let dy = p.y - pt.y
                return dx * dx + dy * dy <= rSq
            }
        }
    }
}
