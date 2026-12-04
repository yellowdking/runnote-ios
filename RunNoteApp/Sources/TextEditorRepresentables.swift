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
        uiView.textColor = isDark ? UIColor(red: 0.906, green: 0.937, blue: 0.918, alpha: 1) : UIColor(red: 0.137, green: 0.169, blue: 0.153, alpha: 1)
        uiView.tintColor = isDark ? UIColor(red: 0.420, green: 0.702, blue: 0.608, alpha: 1) : UIColor(red: 0.294, green: 0.545, blue: 0.471, alpha: 1)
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
            let bar = UIScrollView(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 44))
            bar.autoresizingMask = [.flexibleWidth]
            bar.showsHorizontalScrollIndicator = false
            bar.backgroundColor = UIColor.secondarySystemBackground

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
