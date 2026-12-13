import SwiftUI
import UIKit

public struct RunNotePalette: Sendable, Equatable {
    public let isDark: Bool
    public let bgApp: Color
    public let bgSidebar: Color
    public let bgSurface: Color
    public let bgSurfaceHover: Color
    public let bgInset: Color
    public let textPrimary: Color
    public let textSecondary: Color
    public let textMuted: Color
    public let accent: Color
    public let accentSoft: Color
    public let onAccent: Color
    public let amber: Color
    public let danger: Color
    public let info: Color
    public let success: Color
    public let border: Color
    public let borderSubtle: Color

    public static let mistyGlacialJade = RunNotePalette(
        isDark: false,
        bgApp: Color(hex: 0xDCE5E6),
        bgSidebar: Color(hex: 0xD1DDDE),
        bgSurface: Color(hex: 0xE8EFEF),
        bgSurfaceHover: Color(hex: 0xDFE9EA),
        bgInset: Color(hex: 0xD5E1E2),
        textPrimary: Color(hex: 0x162A2E),
        textSecondary: Color(hex: 0x415B60),
        textMuted: Color(hex: 0x688287),
        accent: Color(hex: 0x2E8B8A),
        accentSoft: Color(hex: 0xCBE4E3),
        onAccent: Color(hex: 0xEFF7F7),
        amber: Color(hex: 0xC4884E),
        danger: Color(hex: 0xC6585A),
        info: Color(hex: 0x387CA6),
        success: Color(hex: 0x2E8E7A),
        border: Color(hex: 0xAABEC1),
        borderSubtle: Color(hex: 0xC0D0D2)
    )
}

public enum RunNoteRadii {
    public static let xs: CGFloat = 8
    public static let sm: CGFloat = 12
    public static let md: CGFloat = 14
    public static let card: CGFloat = 16
    public static let sheet: CGFloat = 18
    public static let modal: CGFloat = 24
}

public enum RunNoteAdaptiveLayout {
    public static let maxReadingWidth: CGFloat = 820
    public static let maxFormWidth: CGFloat = 640
    public static let sidebarMinWidth: CGFloat = 280
    public static let sidebarIdealWidth: CGFloat = 330
    public static let sidebarMaxWidth: CGFloat = 390
}

public extension View {
    func runAdaptiveColumn(maxWidth: CGFloat, isRegular: Bool) -> some View {
        frame(maxWidth: isRegular ? maxWidth : .infinity)
            .frame(maxWidth: .infinity)
    }
}

public struct MorandiSwatch: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let lightHex: String
    public let darkHex: String

    public func hex(isDark: Bool) -> String { isDark ? darkHex : lightHex }
    public func color(isDark: Bool) -> Color { Color(hexString: hex(isDark: isDark)) }
}

public let MorandiSwatches: [MorandiSwatch] = [
    MorandiSwatch(id: "ink", name: "墨", lightHex: "#162A2E", darkHex: "#E6F4F5"),
    MorandiSwatch(id: "jade", name: "玉", lightHex: "#2E8B8A", darkHex: "#5CC6C4"),
    MorandiSwatch(id: "blue", name: "蓝", lightHex: "#387CA6", darkHex: "#66B0DC"),
    MorandiSwatch(id: "amber", name: "琥", lightHex: "#C4884E", darkHex: "#E0A36A"),
    MorandiSwatch(id: "rose", name: "绛", lightHex: "#C4686D", darkHex: "#DC8388"),
    MorandiSwatch(id: "plum", name: "梅", lightHex: "#8772A8", darkHex: "#A893C7"),
    MorandiSwatch(id: "bamboo", name: "竹", lightHex: "#549674", darkHex: "#7BC29E"),
    MorandiSwatch(id: "stone", name: "石", lightHex: "#7B999E", darkHex: "#94B5BA"),
]

public extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }

    init(hexString: String, fallback: Color = Color(hex: 0x2E8B8A)) {
        let trimmed = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let named = MorandiSwatches.first(where: { $0.id == trimmed }) {
            self = Color(hexString: named.lightHex, fallback: fallback)
            return
        }
        let clean = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard clean.count == 6, let val = UInt32(clean, radix: 16) else {
            self = fallback
            return
        }
        self.init(hex: val)
    }
}

private struct RunNotePaletteKey: EnvironmentKey {
    static let defaultValue: RunNotePalette = .mistyGlacialJade
}

public extension EnvironmentValues {
    var runPalette: RunNotePalette {
        get { self[RunNotePaletteKey.self] }
        set { self[RunNotePaletteKey.self] = newValue }
    }
}

public struct RunNoteThemedRoot<Content: View>: View {
    @ViewBuilder public let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        let palette = RunNotePalette.mistyGlacialJade
        content()
            .environment(\.runPalette, palette)
            .preferredColorScheme(.light)
            .tint(palette.accent)
    }
}

// MARK: - Brand Mark & Shared Minimalist UI Components

public struct RunNoteBrandMark: View {
    public var tint: Color? = nil
    public var onBadge: Bool = false
    @Environment(\.runPalette) private var palette

    public init(tint: Color? = nil, onBadge: Bool = false) {
        self.tint = tint
        self.onBadge = onBadge
    }

    public var body: some View {
        let resolvedTint = tint ?? palette.accent
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let sx = w / 108.0
            let sy = h / 108.0

            if onBadge {
                let badgeRect = CGRect(origin: .zero, size: size)
                let badgePath = Path(roundedRect: badgeRect, cornerRadius: 24.0 * min(sx, sy), style: .continuous)
                let gradient = Gradient(colors: [
                    Color(hex: 0x7DD0CE),
                    Color(hex: 0x2E8B8A),
                    Color(hex: 0x154752),
                ])
                context.fill(
                    badgePath,
                    with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: w, y: h))
                )
            }

            let strokeCol = onBadge ? Color(hex: 0xF4FEFE) : resolvedTint

            var wingRight = Path()
            wingRight.move(to: CGPoint(x: 63.5 * sx, y: 26.5 * sy))
            wingRight.addQuadCurve(
                to: CGPoint(x: 80.5 * sx, y: 54.0 * sy),
                control: CGPoint(x: 73.8 * sx, y: 38.8 * sy)
            )
            wingRight.addLine(to: CGPoint(x: 63.5 * sx, y: 54.0 * sy))
            wingRight.closeSubpath()
            context.fill(wingRight, with: .color(strokeCol.opacity(onBadge ? 0.28 : 0.22)))

            var wingLeft = Path()
            wingLeft.move(to: CGPoint(x: 27.5 * sx, y: 54.0 * sy))
            wingLeft.addQuadCurve(
                to: CGPoint(x: 44.5 * sx, y: 81.5 * sy),
                control: CGPoint(x: 34.2 * sx, y: 69.2 * sy)
            )
            wingLeft.addLine(to: CGPoint(x: 44.5 * sx, y: 54.0 * sy))
            wingLeft.closeSubpath()
            context.fill(wingLeft, with: .color(strokeCol.opacity(onBadge ? 0.22 : 0.16)))

            var strokes = Path()
            strokes.move(to: CGPoint(x: 44.5 * sx, y: 26.5 * sy))
            strokes.addLine(to: CGPoint(x: 44.5 * sx, y: 81.5 * sy))
            strokes.move(to: CGPoint(x: 63.5 * sx, y: 26.5 * sy))
            strokes.addLine(to: CGPoint(x: 63.5 * sx, y: 81.5 * sy))
            strokes.move(to: CGPoint(x: 27.5 * sx, y: 54.0 * sy))
            strokes.addLine(to: CGPoint(x: 80.5 * sx, y: 54.0 * sy))
            strokes.move(to: CGPoint(x: 63.5 * sx, y: 26.5 * sy))
            strokes.addQuadCurve(
                to: CGPoint(x: 80.5 * sx, y: 54.0 * sy),
                control: CGPoint(x: 73.8 * sx, y: 38.8 * sy)
            )
            strokes.move(to: CGPoint(x: 27.5 * sx, y: 54.0 * sy))
            strokes.addQuadCurve(
                to: CGPoint(x: 44.5 * sx, y: 81.5 * sy),
                control: CGPoint(x: 34.2 * sx, y: 69.2 * sy)
            )

            let lw = (onBadge ? 5.6 : 6.4) * min(sx, sy)
            context.stroke(
                strokes,
                with: .color(strokeCol),
                style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
            )
        }
    }
}

public func noteTypeLabel(_ type: String) -> String {
    switch type {
    case "sketch": return "涂鸦"
    case "mindmap": return "导图"
    case "topology": return "拓扑"
    case "voice": return "语音"
    default: return "图文"
    }
}

public func noteTypeSymbol(_ type: String) -> String {
    switch type {
    case "sketch": return "scribble.variable"
    case "mindmap": return "point.3.connected.trianglepath.dotted"
    case "topology": return "network"
    case "voice": return "waveform"
    default: return "doc.text"
    }
}

public struct NoteTypeBadgeView: View {
    public let type: String
    @Environment(\.runPalette) private var palette

    public init(type: String) { self.type = type }

    private var tint: Color {
        switch type {
        case "sketch": return palette.amber
        case "mindmap": return palette.info
        case "topology": return palette.accent
        case "voice": return palette.accent
        default: return palette.textSecondary
        }
    }

    public var body: some View {
        HStack(spacing: 4) {
            Image(systemName: noteTypeSymbol(type))
                .font(.system(size: 10, weight: .semibold))
            Text(noteTypeLabel(type))
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tint.opacity(0.13), in: Capsule())
    }
}

public struct PillSegmentedControl: View {
    public let options: [(key: String, label: String)]
    public let selectedKey: String
    public let onSelect: (String) -> Void
    @Environment(\.runPalette) private var palette

    public init(
        options: [(key: String, label: String)],
        selectedKey: String,
        onSelect: @escaping (String) -> Void
    ) {
        self.options = options
        self.selectedKey = selectedKey
        self.onSelect = onSelect
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.key) { item in
                let active = item.key == selectedKey
                Button {
                    onSelect(item.key)
                } label: {
                    Text(item.label)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 10)
                        .background(
                            Group {
                                if active {
                                    Capsule().fill(palette.bgSurface)
                                        .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
                                } else {
                                    Capsule().fill(Color.clear)
                                }
                            }
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(palette.bgInset, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
    }
}

public struct QrMatrixView: View {
    public let matrix: [[Bool]]
    public var size: CGFloat = 190
    @Environment(\.runPalette) private var palette

    public init(matrix: [[Bool]], size: CGFloat = 190) {
        self.matrix = matrix
        self.size = size
    }

    public var body: some View {
        Canvas { context, canvasSize in
            let rows = matrix.count
            guard rows > 0 else { return }
            let cols = matrix[0].count
            guard cols > 0 else { return }
            let quiet = 3
            let total = CGFloat(max(rows, cols) + quiet * 2)
            let cell = min(canvasSize.width, canvasSize.height) / total
            let fg = Color(hex: 0x162A2E)

            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(.white))
            for r in 0..<rows {
                for c in 0..<cols where matrix[r][c] {
                    let rect = CGRect(
                        x: CGFloat(c + quiet) * cell,
                        y: CGFloat(r + quiet) * cell,
                        width: cell + 0.35,
                        height: cell + 0.35
                    )
                    context.fill(Path(rect), with: .color(fg))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
    }
}

public struct ActivityShareItem: Identifiable {
    public let id = UUID()
    public let items: [Any]
    public init(items: [Any]) { self.items = items }
}

public struct ActivityShareSheet: UIViewControllerRepresentable {
    public let items: [Any]
    public init(items: [Any]) { self.items = items }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = vc.popoverPresentationController {
            popover.permittedArrowDirections = []
            if popover.sourceView == nil {
                let activeWindow = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .first(where: { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive })?
                    .windows
                    .first(where: { $0.isKeyWindow })
                if let win = activeWindow {
                    popover.sourceView = win
                    popover.sourceRect = CGRect(x: win.bounds.midX, y: win.bounds.midY, width: 1, height: 1)
                }
            }
        }
        return vc
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// Disables `UINavigationController.interactivePopGestureRecognizer` on canvas screens
/// so left-edge drawing/dragging never triggers accidental back-swipe or drops strokes.
public struct InteractivePopDisabler: UIViewControllerRepresentable {
    public init() {}

    public func makeUIViewController(context: Context) -> PopDisablerController {
        PopDisablerController()
    }

    public func updateUIViewController(_ uiViewController: PopDisablerController, context: Context) {}

    public final class PopDisablerController: UIViewController {
        private var previousEnabled: Bool?

        public override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if let pop = navigationController?.interactivePopGestureRecognizer {
                previousEnabled = pop.isEnabled
                pop.isEnabled = false
            }
        }

        public override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if let pop = navigationController?.interactivePopGestureRecognizer {
                pop.isEnabled = previousEnabled ?? true
            }
        }
    }
}

public func formatRelativeIso(_ iso: String) -> String {
    guard !iso.isEmpty else { return "" }
    let f1 = ISO8601DateFormatter()
    f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let f2 = ISO8601DateFormatter()
    f2.formatOptions = [.withInternetDateTime]
    guard let date = f1.date(from: iso) ?? f2.date(from: iso) else {
        return String(iso.prefix(10))
    }
    let diff = Date().timeIntervalSince(date)
    if diff < 60 { return "刚刚" }
    if diff < 3600 { return "\(Int(diff / 60))分钟前" }
    let cal = Calendar.current
    let df = DateFormatter()
    if cal.isDateInToday(date) {
        df.dateFormat = "HH:mm"
    } else {
        df.dateFormat = "MM-dd HH:mm"
    }
    return df.string(from: date)
}
