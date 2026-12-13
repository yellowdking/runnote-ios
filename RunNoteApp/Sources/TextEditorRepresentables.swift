import Foundation
import SwiftUI
import UIKit

// MARK: - Paste-Aware UITextView + Formatting Accessory & Camera Picker

struct MarkdownAccessoryTextView: UIViewRepresentable {
    @Binding var text: String
    let isDark: Bool
    let onPasteImage: (UIImage) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PasteAwareTextView {
        let tv = PasteAwareTextView()
        tv.delegate = context.coordinator
        tv.onPasteImage = onPasteImage
        tv.font = UIFont.systemFont(ofSize: 16)
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 14, left: 14, bottom: 36, right: 14)
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.inputAccessoryView = context.coordinator.buildFormattingAccessory(for: tv)
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: PasteAwareTextView, context: Context) {
        context.coordinator.parent = self
        uiView.onPasteImage = onPasteImage
        uiView.textColor = UIColor(red: 0.086, green: 0.165, blue: 0.180, alpha: 1) // #162A2E
        uiView.tintColor = UIColor(red: 0.180, green: 0.545, blue: 0.541, alpha: 1) // #2E8B8A
        // Preserve active IME composition (`markedTextRange`) so external state refreshes never drop Pinyin input
        guard uiView.markedTextRange == nil else { return }
        if uiView.text != text {
            let sel = uiView.selectedRange
            uiView.text = text
            if sel.location <= (text as NSString).length {
                uiView.selectedRange = NSRange(location: sel.location, length: 0)
            }
        }
    }

    final class PasteAwareTextView: UITextView {
        var onPasteImage: ((UIImage) -> Void)?

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)) && UIPasteboard.general.hasImages {
                return true
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if UIPasteboard.general.hasImages, let img = UIPasteboard.general.image {
                onPasteImage?(img)
                return
            }
            super.paste(sender)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MarkdownAccessoryTextView
        weak var textView: UITextView?

        init(parent: MarkdownAccessoryTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            parent.text = textView.text ?? ""
        }

        func buildFormattingAccessory(for tv: UITextView) -> UIView {
            self.textView = tv
            let initWidth = max(320, tv.window?.bounds.width ?? min(RunNoteAdaptiveLayout.maxReadingWidth, UIScreen.main.bounds.width))
            let bar = UIScrollView(frame: CGRect(x: 0, y: 0, width: initWidth, height: 44))
            bar.autoresizingMask = [.flexibleWidth]
            bar.showsHorizontalScrollIndicator = false
            bar.backgroundColor = UIColor(red: 0.820, green: 0.867, blue: 0.871, alpha: 1) // #D1DDDE

            let stack = UIStackView()
            stack.axis = .horizontal
            stack.spacing = 6
            stack.alignment = .center
            stack.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: bar.contentLayoutGuide.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: bar.contentLayoutGuide.trailingAnchor, constant: -10),
                stack.centerYAnchor.constraint(equalTo: bar.frameLayoutGuide.centerYAnchor),
                stack.heightAnchor.constraint(equalToConstant: 32),
            ])

            let actions: [(String, () -> Void)] = [
                ("撤销", { [weak tv] in tv?.undoManager?.undo() }),
                ("重做", { [weak tv] in tv?.undoManager?.redo() }),
                ("H1", { [weak self] in self?.toggleLinePrefix("# ") }),
                ("H2", { [weak self] in self?.toggleLinePrefix("## ") }),
                ("粗体", { [weak self] in self?.wrapSelection("**", "**", placeholder: "粗体") }),
                ("斜体", { [weak self] in self?.wrapSelection("*", "*", placeholder: "斜体") }),
                ("高亮", { [weak self] in self?.wrapSelection("==", "==", placeholder: "重点") }),
                ("待办", { [weak self] in self?.toggleLinePrefix("- [ ] ") }),
                ("列表", { [weak self] in self?.toggleLinePrefix("- ") }),
                ("引用", { [weak self] in self?.toggleLinePrefix("> ") }),
                ("代码", { [weak self] in self?.wrapSelection("`", "`", placeholder: "代码") }),
                ("表格", { [weak self] in self?.insertSnippet("\n| 列 1 | 列 2 | 列 3 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n") }),
                ("分割线", { [weak self] in self?.insertSnippet("\n---\n") }),
                ("收起", { [weak tv] in tv?.resignFirstResponder() }),
            ]

            for (label, handler) in actions {
                let btn = UIActionButton(title: label, onTap: handler)
                stack.addArrangedSubview(btn)
            }
            return bar
        }

        private func toggleLinePrefix(_ prefix: String) {
            guard let tv = textView else { return }
            let ns = (tv.text ?? "") as NSString
            let sel = tv.selectedRange
            let lineRange = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
            let line = ns.substring(with: lineRange)
            let hasNewline = line.hasSuffix("\n")
            let core = hasNewline ? String(line.dropLast()) : line
            let replacedCore: String
            if prefix == "- [ ] " {
                if core.hasPrefix("- [ ] ") {
                    replacedCore = "- [x] " + String(core.dropFirst(6))
                } else if core.lowercased().hasPrefix("- [x] ") {
                    replacedCore = String(core.dropFirst(6))
                } else {
                    replacedCore = "- [ ] " + core
                }
            } else {
                replacedCore = core.hasPrefix(prefix) ? String(core.dropFirst(prefix.count)) : (prefix + core)
            }
            let replacement = replacedCore + (hasNewline ? "\n" : "")
            if let textRange = tv.textRange(from: lineRange) {
                tv.replace(textRange, withText: replacement)
            }
        }

        private func wrapSelection(_ left: String, _ right: String, placeholder: String) {
            guard let tv = textView else { return }
            let ns = (tv.text ?? "") as NSString
            let sel = tv.selectedRange
            let selected = sel.length > 0 ? ns.substring(with: sel) : placeholder
            let snippet = "\(left)\(selected)\(right)"
            if let textRange = tv.textRange(from: sel) {
                tv.replace(textRange, withText: snippet)
                let cursor = sel.location + (left as NSString).length + (selected as NSString).length
                tv.selectedRange = NSRange(location: cursor, length: 0)
            }
        }

        private func insertSnippet(_ snippet: String) {
            guard let tv = textView else { return }
            let sel = tv.selectedRange
            if let textRange = tv.textRange(from: sel) {
                tv.replace(textRange, withText: snippet)
            }
        }
    }
}

private extension UITextView {
    func textRange(from nsRange: NSRange) -> UITextRange? {
        guard let start = position(from: beginningOfDocument, offset: nsRange.location),
              let end = position(from: start, offset: nsRange.length) else {
            return nil
        }
        return textRange(from: start, to: end)
    }
}

struct InlineSegmentTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let minHeight: CGFloat
    let isDark: Bool
    var exclusionRect: CGRect? = nil
    var onNaturalTextHeightChange: ((CGFloat) -> Void)? = nil
    let onFocus: () -> Void
    let onSelectionChange: (Int) -> Void
    let onPasteImage: (UIImage) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> SegmentPasteTextView {
        let tv = SegmentPasteTextView()
        tv.delegate = context.coordinator
        tv.onPasteImage = onPasteImage
        tv.isScrollEnabled = false
        tv.font = UIFont.systemFont(ofSize: 16)
        tv.backgroundColor = .clear
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainerInset = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        tv.keyboardDismissMode = .interactive
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.inputAccessoryView = context.coordinator.buildFormattingAccessory(for: tv)
        tv.text = text
        tv.applyExclusionRect(exclusionRect, invalidateSize: false)
        tv.updatePlaceholder(text: placeholder, isDark: isDark)
        return tv
    }

    func updateUIView(_ uiView: SegmentPasteTextView, context: Context) {
        context.coordinator.parent = self
        uiView.onPasteImage = onPasteImage
        uiView.textColor = UIColor(red: 0.086, green: 0.165, blue: 0.180, alpha: 1) // #162A2E
        uiView.tintColor = UIColor(red: 0.180, green: 0.545, blue: 0.541, alpha: 1) // #2E8B8A
        if uiView.markedTextRange == nil && uiView.text != text {
            let sel = uiView.selectedRange
            uiView.text = text
            let maxLen = (text as NSString).length
            if sel.location <= maxLen {
                uiView.selectedRange = NSRange(location: sel.location, length: 0)
            }
            uiView.invalidateIntrinsicContentSize()
        }
        uiView.applyExclusionRect(exclusionRect, invalidateSize: true)
        uiView.updatePlaceholder(text: placeholder, isDark: isDark)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SegmentPasteTextView, context: Context) -> CGSize {
        let screenFallback = min(RunNoteAdaptiveLayout.maxReadingWidth, max(120, UIScreen.main.bounds.width - 36))
        let fallbackW = uiView.bounds.width > 40 ? uiView.bounds.width : screenFallback
        let targetW = max(80, proposal.width ?? fallbackW)
        uiView.applyExclusionRect(exclusionRect, referenceWidth: targetW, invalidateSize: false)
        let fitted = uiView.sizeThatFits(CGSize(width: targetW, height: .greatestFiniteMagnitude))
        let naturalH = ceil(fitted.height)
        if let onNaturalTextHeightChange, naturalH > 0 {
            DispatchQueue.main.async {
                onNaturalTextHeightChange(naturalH)
            }
        }
        let exclBottom = exclusionRect.map { ceil($0.maxY + 8) } ?? 0
        return CGSize(width: targetW, height: max(minHeight, naturalH, exclBottom))
    }

    final class SegmentPasteTextView: UITextView {
        var onPasteImage: ((UIImage) -> Void)?
        private let placeholderLabel = UILabel()
        private var placeholderLeadingConstraint: NSLayoutConstraint?
        private var placeholderTrailingConstraint: NSLayoutConstraint?
        private var targetOuterExclusionRect: CGRect?
        private var appliedContainerExclusionRect: CGRect?
        private var lastLayoutWidth: CGFloat = 0

        override init(frame: CGRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
            placeholderLabel.font = UIFont.systemFont(ofSize: 16)
            placeholderLabel.numberOfLines = 1
            placeholderLabel.isUserInteractionEnabled = false
            placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(placeholderLabel)
            let lead = placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0)
            let trail = placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: 0)
            placeholderLeadingConstraint = lead
            placeholderTrailingConstraint = trail
            NSLayoutConstraint.activate([
                lead,
                trail,
                placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            ])
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            if abs(bounds.width - lastLayoutWidth) > 0.5 {
                lastLayoutWidth = bounds.width
                if targetOuterExclusionRect != nil {
                    applyExclusionRect(targetOuterExclusionRect, referenceWidth: bounds.width, invalidateSize: true)
                }
            }
        }

        private static func rectsApproxEqual(_ a: CGRect?, _ b: CGRect, tolerance: CGFloat = 0.5) -> Bool {
            guard let a else { return false }
            return abs(a.origin.x - b.origin.x) <= tolerance
                && abs(a.origin.y - b.origin.y) <= tolerance
                && abs(a.size.width - b.size.width) <= tolerance
                && abs(a.size.height - b.size.height) <= tolerance
        }

        func applyExclusionRect(
            _ outerRect: CGRect?,
            referenceWidth: CGFloat? = nil,
            invalidateSize: Bool = true
        ) {
            targetOuterExclusionRect = outerRect
            guard let rect = outerRect, rect.width > 0, rect.height > 0 else {
                let hadExclusion = appliedContainerExclusionRect != nil || !textContainer.exclusionPaths.isEmpty
                appliedContainerExclusionRect = nil
                if !textContainer.exclusionPaths.isEmpty {
                    textContainer.exclusionPaths = []
                }
                if placeholderLeadingConstraint?.constant != 0 {
                    placeholderLeadingConstraint?.constant = 0
                }
                if placeholderTrailingConstraint?.constant != 0 {
                    placeholderTrailingConstraint?.constant = 0
                }
                if hadExclusion && invalidateSize {
                    invalidateIntrinsicContentSize()
                    setNeedsLayout()
                }
                return
            }

            let inset = textContainerInset
            let refW = referenceWidth ?? (bounds.width > 20 ? bounds.width : 0)
            let containerW = max(0, refW - inset.left - inset.right)
            let resolvedOuterX: CGFloat = (refW > rect.width)
                ? min(max(0, rect.origin.x), refW - rect.width)
                : max(0, rect.origin.x)
            let cx = max(0, resolvedOuterX - inset.left)
            let cy = max(0, rect.origin.y - inset.top)
            let rawMaxX = cx + rect.width
            let rawMaxY = max(cy + 1, rect.maxY - inset.top)

            let padX: CGFloat = 10
            let padY: CGFloat = 4
            let minSideCol: CGFloat = 44

            var exMinX: CGFloat = (cx > 4) ? max(0, cx - padX) : 0
            if cx < minSideCol || exMinX < minSideCol {
                exMinX = 0
            }

            let exMaxX: CGFloat
            if containerW > 0 {
                var candidateMaxX: CGFloat = (rawMaxX < containerW - 4) ? min(containerW, rawMaxX + padX) : containerW
                if (containerW - rawMaxX) < minSideCol || (containerW - candidateMaxX) < minSideCol {
                    candidateMaxX = containerW
                }
                exMaxX = max(exMinX + 1, candidateMaxX)
            } else {
                exMaxX = max(exMinX + 1, rawMaxX + padX)
            }

            let exMinY: CGFloat = (cy > 4) ? max(0, cy - padY) : 0
            let exMaxY: CGFloat = max(exMinY + 1, rawMaxY + padY)
            let containerRect = CGRect(
                x: exMinX,
                y: exMinY,
                width: max(1, exMaxX - exMinX),
                height: max(1, exMaxY - exMinY)
            )

            let leadPad: CGFloat
            let trailPad: CGFloat
            if rect.minY > 28 {
                leadPad = 0
                trailPad = 0
            } else if exMinX <= 8 || (containerW > 0 && exMinX < (containerW - exMaxX)) {
                leadPad = exMaxX
                trailPad = 0
            } else {
                leadPad = 0
                trailPad = containerW > 0 ? -(containerW - exMinX) : -rect.width
            }
            if placeholderLeadingConstraint?.constant != leadPad {
                placeholderLeadingConstraint?.constant = leadPad
            }
            if placeholderTrailingConstraint?.constant != trailPad {
                placeholderTrailingConstraint?.constant = trailPad
            }

            guard !Self.rectsApproxEqual(appliedContainerExclusionRect, containerRect) else {
                return
            }
            appliedContainerExclusionRect = containerRect
            textContainer.exclusionPaths = [UIBezierPath(rect: containerRect)]
            if invalidateSize {
                invalidateIntrinsicContentSize()
                setNeedsLayout()
            }
        }

        func updatePlaceholder(text: String, isDark: Bool) {
            placeholderLabel.text = text
            placeholderLabel.textColor = UIColor(red: 0.408, green: 0.510, blue: 0.529, alpha: 0.72) // #688287
            placeholderLabel.isHidden = text.isEmpty || !(self.text ?? "").isEmpty
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)) && UIPasteboard.general.hasImages {
                return true
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if UIPasteboard.general.hasImages, let img = UIPasteboard.general.image {
                onPasteImage?(img)
                return
            }
            super.paste(sender)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: InlineSegmentTextView
        weak var textView: SegmentPasteTextView?

        init(parent: InlineSegmentTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.onFocus()
            parent.onSelectionChange(textView.selectedRange.location)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.isFirstResponder {
                parent.onSelectionChange(textView.selectedRange.location)
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            if let segTv = textView as? SegmentPasteTextView {
                segTv.updatePlaceholder(text: parent.placeholder, isDark: parent.isDark)
            }
            textView.invalidateIntrinsicContentSize()
            guard textView.markedTextRange == nil else { return }
            parent.text = textView.text ?? ""
        }

        func buildFormattingAccessory(for tv: SegmentPasteTextView) -> UIView {
            self.textView = tv
            let initWidth = max(320, tv.window?.bounds.width ?? min(RunNoteAdaptiveLayout.maxReadingWidth, UIScreen.main.bounds.width))
            let bar = UIScrollView(frame: CGRect(x: 0, y: 0, width: initWidth, height: 44))
            bar.autoresizingMask = [.flexibleWidth]
            bar.showsHorizontalScrollIndicator = false
            bar.backgroundColor = UIColor(red: 0.820, green: 0.867, blue: 0.871, alpha: 1) // #D1DDDE

            let stack = UIStackView()
            stack.axis = .horizontal
            stack.spacing = 6
            stack.alignment = .center
            stack.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: bar.contentLayoutGuide.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: bar.contentLayoutGuide.trailingAnchor, constant: -10),
                stack.centerYAnchor.constraint(equalTo: bar.frameLayoutGuide.centerYAnchor),
                stack.heightAnchor.constraint(equalToConstant: 32),
            ])

            let actions: [(String, () -> Void)] = [
                ("撤销", { [weak tv] in tv?.undoManager?.undo() }),
                ("重做", { [weak tv] in tv?.undoManager?.redo() }),
                ("H1", { [weak self] in self?.toggleLinePrefix("# ") }),
                ("H2", { [weak self] in self?.toggleLinePrefix("## ") }),
                ("粗体", { [weak self] in self?.wrapSelection("**", "**", placeholder: "粗体") }),
                ("斜体", { [weak self] in self?.wrapSelection("*", "*", placeholder: "斜体") }),
                ("高亮", { [weak self] in self?.wrapSelection("==", "==", placeholder: "重点") }),
                ("待办", { [weak self] in self?.toggleLinePrefix("- [ ] ") }),
                ("列表", { [weak self] in self?.toggleLinePrefix("- ") }),
                ("引用", { [weak self] in self?.toggleLinePrefix("> ") }),
                ("代码", { [weak self] in self?.wrapSelection("`", "`", placeholder: "代码") }),
                ("表格", { [weak self] in self?.insertSnippet("\n| 列 1 | 列 2 | 列 3 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n") }),
                ("分割线", { [weak self] in self?.insertSnippet("\n---\n") }),
                ("收起", { [weak tv] in tv?.resignFirstResponder() }),
            ]

            for (label, handler) in actions {
                let btn = UIActionButton(title: label, onTap: handler)
                stack.addArrangedSubview(btn)
            }
            return bar
        }

        private func toggleLinePrefix(_ prefix: String) {
            guard let tv = textView else { return }
            let ns = (tv.text ?? "") as NSString
            let sel = tv.selectedRange
            let lineRange = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
            let line = ns.substring(with: lineRange)
            let hasNewline = line.hasSuffix("\n")
            let core = hasNewline ? String(line.dropLast()) : line
            let replacedCore: String
            if prefix == "- [ ] " {
                if core.hasPrefix("- [ ] ") {
                    replacedCore = "- [x] " + String(core.dropFirst(6))
                } else if core.lowercased().hasPrefix("- [x] ") {
                    replacedCore = String(core.dropFirst(6))
                } else {
                    replacedCore = "- [ ] " + core
                }
            } else {
                replacedCore = core.hasPrefix(prefix) ? String(core.dropFirst(prefix.count)) : (prefix + core)
            }
            let replacement = replacedCore + (hasNewline ? "\n" : "")
            if let textRange = tv.textRange(from: lineRange) {
                tv.replace(textRange, withText: replacement)
            }
        }

        private func wrapSelection(_ left: String, _ right: String, placeholder: String) {
            guard let tv = textView else { return }
            let ns = (tv.text ?? "") as NSString
            let sel = tv.selectedRange
            let selected = sel.length > 0 ? ns.substring(with: sel) : placeholder
            let snippet = "\(left)\(selected)\(right)"
            if let textRange = tv.textRange(from: sel) {
                tv.replace(textRange, withText: snippet)
                let cursor = sel.location + (left as NSString).length + (selected as NSString).length
                tv.selectedRange = NSRange(location: cursor, length: 0)
            }
        }

        private func insertSnippet(_ snippet: String) {
            guard let tv = textView else { return }
            let sel = tv.selectedRange
            if let textRange = tv.textRange(from: sel) {
                tv.replace(textRange, withText: snippet)
            }
        }
    }
}

private final class UIActionButton: UIButton {
    private let onTap: () -> Void

    init(title: String, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        var cfg = UIButton.Configuration.gray()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 13, weight: .medium)
            return out
        }
        self.configuration = cfg
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func handleTap() {
        onTap()
    }
}

struct CameraCapturePickerView: UIViewControllerRepresentable {
    let onCaptured: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraCapturePickerView
        init(parent: CameraCapturePickerView) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let img = info[.originalImage] as? UIImage {
                parent.onCaptured(img)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
