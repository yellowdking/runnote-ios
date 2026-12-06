import Foundation
import RunNoteCore
import SwiftUI

// MARK: - Rich Markdown Wiki-Link Renderer (`runnote://wikilink?target=...`)

func renderMarkdownWithWikiLinks(_ raw: String, accent: Color) -> AttributedString {
    guard raw.contains("[[") else {
        return (try? AttributedString(markdown: raw)) ?? AttributedString(raw)
    }

    guard let codeRegex = try? NSRegularExpression(pattern: #"`([^`]+)`"#),
          let wikiRegex = try? NSRegularExpression(pattern: #"\[\[([^\[\]\r\n]+?)\]\]"#) else {
        return (try? AttributedString(markdown: raw)) ?? AttributedString(raw)
    }

    var working = raw
    var codeSpans: [String] = []
    let codeMatches = codeRegex.matches(
        in: working,
        range: NSRange(working.startIndex..<working.endIndex, in: working)
    )
    for m in codeMatches.reversed() where m.numberOfRanges >= 1 {
        guard let fullRange = Range(m.range(at: 0), in: working) else { continue }
        let idx = codeSpans.count
        codeSpans.append(String(working[fullRange]))
        working.replaceSubrange(fullRange, with: "RNCODESPAN\(idx)END")
    }

    let wikiMatches = wikiRegex.matches(
        in: working,
        range: NSRange(working.startIndex..<working.endIndex, in: working)
    )
    for m in wikiMatches.reversed() where m.numberOfRanges >= 2 {
        guard let fullRange = Range(m.range(at: 0), in: working),
              let innerRange = Range(m.range(at: 1), in: working) else { continue }
        let rawInner = String(working[innerRange])
        guard let parsed = NoteCodec.parseWikiLinkInner(rawInner) else { continue }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encodedTarget = rawInner.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let safeDisplay = parsed.noteTitle
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
        let mdLink = "[⌈\(safeDisplay)⌋](runnote://wikilink?target=\(encodedTarget))"
        working.replaceSubrange(fullRange, with: mdLink)
    }

    for (idx, span) in codeSpans.enumerated() {
        working = working.replacingOccurrences(of: "RNCODESPAN\(idx)END", with: span)
    }

    var attributed = (try? AttributedString(markdown: working)) ?? AttributedString(raw)
    let linkRanges: [Range<AttributedString.Index>] = attributed.runs.compactMap { run in
        run.link?.scheme == "runnote" ? run.range : nil
    }
    for range in linkRanges {
        attributed[range].foregroundColor = accent
    }
    return attributed
}

func extractWikiLinkTargetFromURL(_ url: URL) -> String? {
    guard url.scheme?.lowercased() == "runnote",
          url.host?.lowercased() == "wikilink",
          let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let val = comps.queryItems?.first(where: { $0.name == "target" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines),
          !val.isEmpty else {
        return nil
    }
    return val
}

// MARK: - 1. Wiki-Link Note Picker Sheet (`关联` + `新建并关联`)

public struct WikiLinkPickerSheet: View {
    public let vault: VaultManager
    public let excludingNoteId: String?
    public let onSelectNote: (NoteSummary) -> Void
    public let onCreateAndLink: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @State private var query: String = ""
    @State private var results: [NoteSummary] = []

    public init(
        vault: VaultManager,
        excludingNoteId: String? = nil,
        onSelectNote: @escaping (NoteSummary) -> Void,
        onCreateAndLink: @escaping (String) -> Void
    ) {
        self.vault = vault
        self.excludingNoteId = excludingNoteId
        self.onSelectNote = onSelectNote
        self.onCreateAndLink = onCreateAndLink
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textMuted)
                    TextField("搜索或输入标题", text: $query)
                        .font(.system(size: 15))
                        .foregroundStyle(palette.textPrimary)
                        .textFieldStyle(.plain)
                        .onChange(of: query) { _ in
                            reloadCandidates()
                        }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            reloadCandidates()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(palette.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: RunNoteRadii.sm, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Button {
                    let newTitle = trimmedQuery.isEmpty ? "未命名图文笔记" : trimmedQuery
                    dismiss()
                    onCreateAndLink(newTitle)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                        Text(trimmedQuery.isEmpty ? "新建并关联" : "新建并关联「\(trimmedQuery)」")
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                    }
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)

                if results.isEmpty {
                    Spacer()
                    Text("无匹配笔记")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textMuted)
                    Spacer()
                } else {
                    List {
                        ForEach(results) { item in
                            Button {
                                dismiss()
                                onSelectNote(item)
                            } label: {
                                HStack(spacing: 10) {
                                    NoteTypeBadgeView(type: item.type)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title.isEmpty ? "无标题" : item.title)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(palette.textPrimary)
                                            .lineLimit(1)
                                        if !item.excerpt.isEmpty {
                                            Text(item.excerpt)
                                                .font(.system(size: 12))
                                                .foregroundStyle(palette.textSecondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(palette.bgSurface)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("关联")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                reloadCandidates()
            }
        }
    }

    private func reloadCandidates() {
        results = (try? NoteLinkGraphEngine.searchLinkableNotes(
            in: vault,
            query: query,
            excludingNoteId: excludingNoteId
        )) ?? []
    }
}

// MARK: - 2. Outgoing Wiki-Link Quick Chips (Edit Mode Navigation) & Backlinks Footer Bar (`反向链接`)

public struct OutgoingWikiLinksStrip: View {
    public let tokens: [WikiLinkToken]
    public let onTapToken: (WikiLinkToken) -> Void

    @Environment(\.runPalette) private var palette

    public init(tokens: [WikiLinkToken], onTapToken: @escaping (WikiLinkToken) -> Void) {
        self.tokens = tokens
        self.onTapToken = onTapToken
    }

    public var body: some View {
        if !tokens.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        Image(systemName: "link")
                            .font(.system(size: 10, weight: .semibold))
                        Text("关联")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(palette.textMuted)
                    .padding(.trailing, 2)

                    ForEach(Array(tokens.enumerated()), id: \.offset) { _, tok in
                        Button {
                            onTapToken(tok)
                        } label: {
                            HStack(spacing: 4) {
                                Text(tok.targetTitle)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(palette.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

public struct BacklinksFooterBar: View {
    public let backlinks: [NoteRelationItem]
    public let onOpenNote: (String) -> Void

    @Environment(\.runPalette) private var palette

    public init(backlinks: [NoteRelationItem], onOpenNote: @escaping (String) -> Void) {
        self.backlinks = backlinks
        self.onOpenNote = onOpenNote
    }

    public var body: some View {
        if !backlinks.isEmpty {
            VStack(spacing: 0) {
                Divider().overlay(palette.borderSubtle)
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.turn.up.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("反向链接")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(palette.textMuted)
                    .fixedSize()

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(backlinks) { item in
                                Button {
                                    if !item.noteId.isEmpty {
                                        onOpenNote(item.noteId)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: noteTypeSymbol(item.noteType))
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.accent)
                                        Text(chipLabel(for: item))
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(palette.textPrimary)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(palette.bgInset, in: Capsule())
                                    .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(palette.bgSurface)
            }
        }
    }

    private func chipLabel(for item: NoteRelationItem) -> String {
        let base = item.noteTitle.isEmpty ? "无标题" : item.noteTitle
        if let via = item.viaNodeLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !via.isEmpty {
            return "\(base) · \(via)"
        }
        return base
    }
}

// MARK: - 3. Topology & Mindmap Node Mount Sheet (`挂载笔记`)

public struct DiagramNodeMountSheet: View {
    @Binding public var diagramNote: Note
    public let vault: VaultManager
    public let onDiagramUpdated: (Note) -> Void
    public let onJumpToNote: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @State private var pickingNode: DiagramNodeDescriptor?
    @State private var refreshedLinks: [String: [MountedNodeNoteRef]] = [:]

    public init(
        diagramNote: Binding<Note>,
        vault: VaultManager,
        onDiagramUpdated: @escaping (Note) -> Void,
        onJumpToNote: @escaping (String) -> Void
    ) {
        self._diagramNote = diagramNote
        self.vault = vault
        self.onDiagramUpdated = onDiagramUpdated
        self.onJumpToNote = onJumpToNote
    }

    private var diagramNodes: [DiagramNodeDescriptor] {
        NoteLinkGraphEngine.extractDiagramNodes(from: diagramNote)
    }

    public var body: some View {
        NavigationStack {
            Group {
                let nodes = diagramNodes
                if nodes.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: noteTypeSymbol(diagramNote.type))
                            .font(.system(size: 28))
                            .foregroundStyle(palette.textMuted)
                        Text("暂无节点")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(nodes) { node in
                                nodeCard(for: node)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("挂载笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                reloadLinks()
            }
            .sheet(item: $pickingNode) { targetNode in
                WikiLinkPickerSheet(
                    vault: vault,
                    excludingNoteId: diagramNote.id,
                    onSelectNote: { summary in
                        mountExisting(noteId: summary.id, on: targetNode.id)
                    },
                    onCreateAndLink: { newTitle in
                        mountNew(title: newTitle, on: targetNode.id)
                    }
                )
                .environment(\.runPalette, palette)
            }
        }
    }

    @ViewBuilder
    private func nodeCard(for node: DiagramNodeDescriptor) -> some View {
        let mounted = refreshedLinks[node.id] ?? []
        let indent = CGFloat(min(node.depth, 4)) * 10.0

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: diagramNote.type == "topology" ? "server.rack" : "circle.hexagongrid")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text(node.label.isEmpty ? node.id : node.label)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    if !node.subtitle.isEmpty {
                        Text(node.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Button {
                    pickingNode = node
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                        Text("关联")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if !mounted.isEmpty {
                VStack(spacing: 6) {
                    ForEach(mounted) { ref in
                        HStack(spacing: 8) {
                            Button {
                                dismiss()
                                onJumpToNote(ref.noteId)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.accent)
                                    Text(ref.noteTitle.isEmpty ? "无标题" : ref.noteTitle)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(palette.textMuted)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                unmount(noteId: ref.noteId, from: node.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(palette.textMuted)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous))
                    }
                }
            }
        }
        .padding(12)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
        .padding(.leading, indent)
    }

    private func reloadLinks() {
        if let rel = try? NoteLinkGraphEngine.relations(for: diagramNote.id, in: vault) {
            refreshedLinks = rel.nodeLinks
        } else {
            refreshedLinks = NoteLinkGraphEngine.parseNodeLinks(from: diagramNote.content)
        }
    }

    private func mountExisting(noteId: String, on nodeId: String) {
        guard let updated = try? NoteLinkGraphEngine.mountNoteOnNode(
            vault: vault,
            diagramNoteId: diagramNote.id,
            nodeId: nodeId,
            targetNoteId: noteId
        ) else { return }
        diagramNote = updated
        reloadLinks()
        onDiagramUpdated(updated)
    }

    private func mountNew(title: String, on nodeId: String) {
        guard let updated = try? NoteLinkGraphEngine.mountNoteOnNode(
            vault: vault,
            diagramNoteId: diagramNote.id,
            nodeId: nodeId,
            createTitle: title
        ) else { return }
        diagramNote = updated
        reloadLinks()
        onDiagramUpdated(updated)
    }

    private func unmount(noteId: String, from nodeId: String) {
        guard let updated = try? NoteLinkGraphEngine.unmountNoteFromNode(
            vault: vault,
            diagramNoteId: diagramNote.id,
            nodeId: nodeId,
            targetNoteId: noteId
        ) else { return }
        diagramNote = updated
        reloadLinks()
        onDiagramUpdated(updated)
    }
}

// MARK: - 4. Interactive Force-Directed Knowledge Graph Sheet (`图谱`)

public struct KnowledgeGraphSheetView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var snapshot = KnowledgeGraphSnapshot()
    @State private var panOffset: CGSize = .zero
    @State private var dragDelta: CGSize = .zero
    @State private var zoom: CGFloat = 1.0
    @State private var gestureZoom: CGFloat = 1.0

    public init() {}

    private var effectiveZoom: CGFloat {
        min(3.2, max(0.32, zoom * gestureZoom))
    }

    private var effectivePan: CGSize {
        CGSize(width: panOffset.width + dragDelta.width, height: panOffset.height + dragDelta.height)
    }

    public var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ZStack {
                    palette.bgApp.ignoresSafeArea()

                    if snapshot.nodes.isEmpty {
                        Text("暂无笔记")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                    } else {
                        Canvas { context, size in
                            drawGraph(in: &context, size: size)
                        }
                        .contentShape(Rectangle())
                        .gesture(
                            SpatialTapGesture()
                                .onEnded { event in
                                    handleTap(at: event.location, in: geo.size)
                                }
                        )
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 4)
                                .onChanged { value in
                                    dragDelta = value.translation
                                }
                                .onEnded { value in
                                    panOffset = CGSize(
                                        width: panOffset.width + value.translation.width,
                                        height: panOffset.height + value.translation.height
                                    )
                                    dragDelta = .zero
                                }
                        )
                        .simultaneousGesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    gestureZoom = value
                                }
                                .onEnded { value in
                                    zoom = min(3.2, max(0.32, zoom * value))
                                    gestureZoom = 1.0
                                }
                        )
                    }
                }
            }
            .navigationTitle("图谱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            panOffset = .zero
                            dragDelta = .zero
                            zoom = 1.0
                            gestureZoom = 1.0
                        }
                    } label: {
                        Image(systemName: "scope")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("重置")
                }
            }
            .onAppear {
                reloadSnapshot()
            }
        }
    }

    private func reloadSnapshot() {
        if let built = try? NoteLinkGraphEngine.buildKnowledgeGraph(in: viewModel.vault) {
            snapshot = built
        }
    }

    private func screenPoint(for noteId: String, in size: CGSize) -> CGPoint {
        let world = snapshot.layoutPositions[noteId] ?? GraphPoint2D(x: 0, y: 0)
        let z = effectiveZoom
        let pan = effectivePan
        return CGPoint(
            x: size.width * 0.5 + pan.width + CGFloat(world.x) * z,
            y: size.height * 0.5 + pan.height + CGFloat(world.y) * z
        )
    }

    private func nodeRadius(for node: KnowledgeGraphNode) -> CGFloat {
        let base = min(24.0, 12.0 + Double(node.degree) * 2.0)
        let scale = min(1.45, max(0.72, Double(effectiveZoom)))
        return CGFloat(base * scale)
    }

    private func nodeColor(for type: String) -> Color {
        switch type {
        case "sketch": return palette.amber
        case "mindmap": return palette.info
        case "topology": return palette.accent
        case "voice": return palette.success
        default: return palette.accent
        }
    }

    private func drawGraph(in context: inout GraphicsContext, size: CGSize) {
        let activeId = viewModel.activeNote?.id
        let nodesById = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.id, $0) })

        // 1. Edges
        for edge in snapshot.edges {
            let p1 = screenPoint(for: edge.sourceNoteId, in: size)
            let p2 = screenPoint(for: edge.targetNoteId, in: size)
            let dx = p2.x - p1.x
            let dy = p2.y - p1.y
            let dist = hypot(dx, dy)
            guard dist > 1 else { continue }

            var line = Path()
            line.move(to: p1)
            line.addLine(to: p2)

            let isMount = (edge.kind == "nodeMount")
            let strokeColor = isMount ? palette.accent.opacity(0.58) : palette.textMuted.opacity(0.42)
            let style = isMount
                ? StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [5, 3])
                : StrokeStyle(lineWidth: 1.3, lineCap: .round)
            context.stroke(line, with: .color(strokeColor), style: style)

            // Directional arrowhead near target perimeter
            let targetRadius = nodesById[edge.targetNoteId].map { nodeRadius(for: $0) } ?? 14
            if dist > targetRadius + 14 {
                let ux = dx / dist
                let uy = dy / dist
                let tip = CGPoint(x: p2.x - ux * (targetRadius + 3), y: p2.y - uy * (targetRadius + 3))
                let arrowLen: CGFloat = 6.5
                let arrowHalfW: CGFloat = 3.6
                let left = CGPoint(
                    x: tip.x - ux * arrowLen - uy * arrowHalfW,
                    y: tip.y - uy * arrowLen + ux * arrowHalfW
                )
                let right = CGPoint(
                    x: tip.x - ux * arrowLen + uy * arrowHalfW,
                    y: tip.y - uy * arrowLen - ux * arrowHalfW
                )
                var arrow = Path()
                arrow.move(to: tip)
                arrow.addLine(to: left)
                arrow.addLine(to: right)
                arrow.closeSubpath()
                context.fill(arrow, with: .color(strokeColor))
            }

            if effectiveZoom >= 1.12, let via = edge.viaNodeLabel, !via.isEmpty {
                let mid = CGPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5 - 8)
                let edgeLabel = context.resolve(
                    Text(String(via.prefix(10)))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(palette.textMuted)
                )
                context.draw(edgeLabel, at: mid, anchor: .center)
            }
        }

        // 2. Nodes & Labels
        for node in snapshot.nodes {
            let center = screenPoint(for: node.id, in: size)
            let r = nodeRadius(for: node)
            let fill = nodeColor(for: node.type)
            let isCurrent = (node.id == activeId)

            if isCurrent {
                let haloRect = CGRect(x: center.x - r - 5, y: center.y - r - 5, width: (r + 5) * 2, height: (r + 5) * 2)
                context.stroke(
                    Path(ellipseIn: haloRect),
                    with: .color(fill.opacity(0.45)),
                    lineWidth: 2.5
                )
            }

            let circleRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            context.fill(Path(ellipseIn: circleRect), with: .color(fill))
            context.stroke(Path(ellipseIn: circleRect), with: .color(palette.bgSurface), lineWidth: 2)

            let rawTitle = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = String((rawTitle.isEmpty ? "无标题" : rawTitle).prefix(14))
            let resolvedText = context.resolve(
                Text(displayTitle)
                    .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                    .foregroundColor(palette.textPrimary)
            )
            context.draw(
                resolvedText,
                at: CGPoint(x: center.x, y: center.y + r + 11),
                anchor: .center
            )
        }
    }

    private func handleTap(at location: CGPoint, in size: CGSize) {
        var bestNode: KnowledgeGraphNode?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for node in snapshot.nodes {
            let center = screenPoint(for: node.id, in: size)
            let hitRadius = max(24.0, nodeRadius(for: node) + 10.0)
            let d = hypot(location.x - center.x, location.y - center.y)
            if d <= hitRadius && d < bestDist {
                bestDist = d
                bestNode = node
            }
        }
        guard let chosen = bestNode else { return }
        dismiss()
        Task {
            await viewModel.openNote(id: chosen.id)
        }
    }
}
