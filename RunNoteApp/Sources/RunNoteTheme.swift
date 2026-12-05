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

    public static let celadonLight = RunNotePalette(
        isDark: false,
        bgApp: Color(hex: 0xF4F2EC),
        bgSidebar: Color(hex: 0xECEAE2),
        bgSurface: Color(hex: 0xFCFBF8),
        bgSurfaceHover: Color(hex: 0xF5F3ED),
        bgInset: Color(hex: 0xF0EFE9),
        textPrimary: Color(hex: 0x232B27),
        textSecondary: Color(hex: 0x5B6862),
        textMuted: Color(hex: 0x8B9791),
        accent: Color(hex: 0x4B8B78),
        accentSoft: Color(hex: 0xE5F1EC),
        onAccent: Color.white,
        amber: Color(hex: 0xC88A52),
        danger: Color(hex: 0xC75D57),
        info: Color(hex: 0x4D7FA8),
        success: Color(hex: 0x4F9473),
        border: Color(hex: 0xE0DDD3),
        borderSubtle: Color(hex: 0xEAE7DF)
    )

    public static let inkJadeDark = RunNotePalette(
        isDark: true,
        bgApp: Color(hex: 0x161B19),
        bgSidebar: Color(hex: 0x1B221F),
        bgSurface: Color(hex: 0x212A26),
        bgSurfaceHover: Color(hex: 0x28332E),
        bgInset: Color(hex: 0x181F1C),
        textPrimary: Color(hex: 0xE7EFEA),
        textSecondary: Color(hex: 0x9FB0A7),
        textMuted: Color(hex: 0x6B7D74),
        accent: Color(hex: 0x6BB39B),
        accentSoft: Color(hex: 0x22362F),
        onAccent: Color(hex: 0x0F1715),
        amber: Color(hex: 0xDFA26A),
        danger: Color(hex: 0xE07B75),
        info: Color(hex: 0x6EA1CB),
        success: Color(hex: 0x6BB39B),
        border: Color(hex: 0x2D3833),
        borderSubtle: Color(hex: 0x252F2B)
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

public struct MorandiSwatch: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let lightHex: String
    public let darkHex: String

    public func hex(isDark: Bool) -> String { isDark ? darkHex : lightHex }
    public func color(isDark: Bool) -> Color { Color(hexString: hex(isDark: isDark)) }
}

public let MorandiSwatches: [MorandiSwatch] = [
    MorandiSwatch(id: "jade", name: "青", lightHex: "#4B8B78", darkHex: "#6BB39B"),
    MorandiSwatch(id: "blue", name: "蓝", lightHex: "#4E7FA8", darkHex: "#6FA2CC"),
    MorandiSwatch(id: "amber", name: "琥", lightHex: "#C88A52", darkHex: "#DFA26A"),
    MorandiSwatch(id: "rose", name: "绛", lightHex: "#C4686D", darkHex: "#DC8388"),
    MorandiSwatch(id: "plum", name: "梅", lightHex: "#8772A8", darkHex: "#A893C7"),
    MorandiSwatch(id: "bamboo", name: "竹", lightHex: "#6C9A5E", darkHex: "#86B778"),
    MorandiSwatch(id: "stone", name: "石", lightHex: "#8F9994", darkHex: "#9FAEA7"),
    MorandiSwatch(id: "ink", name: "墨", lightHex: "#2B3530", darkHex: "#E7EFEA"),
]

public extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }

    init(hexString: String, fallback: Color = Color(hex: 0x4B8B78)) {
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
    static let defaultValue: RunNotePalette = .celadonLight
}

public extension EnvironmentValues {
    var runPalette: RunNotePalette {
        get { self[RunNotePaletteKey.self] }
        set { self[RunNotePaletteKey.self] = newValue }
    }
}

public struct RunNoteThemedRoot<Content: View>: View {
    public let theme: String
    @ViewBuilder public let content: () -> Content

    public init(theme: String, @ViewBuilder content: @escaping () -> Content) {
        self.theme = theme
        self.content = content
    }

    public var body: some View {
        let isDark = theme == "dark"
        let palette = isDark ? RunNotePalette.inkJadeDark : RunNotePalette.celadonLight
        content()
            .environment(\.runPalette, palette)
            .preferredColorScheme(isDark ? .dark : .light)
            .tint(palette.accent)
    }
}

// MARK: - Shared Minimalist UI Components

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
            let fg = Color(hex: 0x232B27)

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
        UIActivityViewController(activityItems: items, applicationActivities: nil)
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
