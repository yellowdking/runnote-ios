import RunNoteCore
import SwiftUI

/// Reusable relay configuration section encapsulating segmented mode switch, 7-tap unlock (`SevenTapTracker`),
/// `"口令验证"` prompt, live status indicator + `"测试"` button, and custom endpoint form (`v3.6.0`).
public struct RelayServiceSectionView<MiddleContent: View, FooterContent: View>: View {
    @Binding public var selectedChoice: String
    public let savedMode: String
    public let statusText: String
    public let pingOk: Bool?
    @Binding public var hostDraft: String
    public var portBinding: Binding<String>?
    public var allowOffline: Bool
    public var hostPlaceholder: String
    public var portPlaceholder: String
    public var saveButtonTitle: String
    public var showRestoreDefaultButton: Bool
    public var isBusy: Bool
    public var deployCommandTitle: String?
    public var deployCommand: String?
    public var onCopyDeployCommand: (() -> Void)?
    public var onHostChanged: ((String) -> Void)?
    public var onSelectOffline: (() -> Void)?
    public let onSelectBuiltin: () -> Void
    public let onSelectCustom: () -> Void
    public let onResetCnToDefault: () -> Void
    public let onUnlockCnPasscode: (String) -> Void
    public let onInvalidPasscode: () -> Void
    public let onPing: () -> Void
    public let onSaveCustom: () -> Void
    public var onRestoreDefault: (() -> Void)?
    private let middleContent: MiddleContent
    private let footerContent: FooterContent

    @Environment(\.runPalette) private var palette
    @State private var tapTracker = SevenTapTracker()
    @State private var showPasscodePrompt: Bool = false
    @State private var passcodeDraft: String = ""

    public init(
        selectedChoice: Binding<String>,
        savedMode: String,
        statusText: String,
        pingOk: Bool?,
        hostDraft: Binding<String>,
        portBinding: Binding<String>? = nil,
        allowOffline: Bool = false,
        hostPlaceholder: String = "IP 地址或域名",
        portPlaceholder: String = "18620",
        saveButtonTitle: String = "保存",
        showRestoreDefaultButton: Bool = true,
        isBusy: Bool = false,
        deployCommandTitle: String? = nil,
        deployCommand: String? = nil,
        onCopyDeployCommand: (() -> Void)? = nil,
        onHostChanged: ((String) -> Void)? = nil,
        onSelectOffline: (() -> Void)? = nil,
        onSelectBuiltin: @escaping () -> Void,
        onSelectCustom: @escaping () -> Void,
        onResetCnToDefault: @escaping () -> Void,
        onUnlockCnPasscode: @escaping (String) -> Void,
        onInvalidPasscode: @escaping () -> Void,
        onPing: @escaping () -> Void,
        onSaveCustom: @escaping () -> Void,
        onRestoreDefault: (() -> Void)? = nil,
        @ViewBuilder middleContent: () -> MiddleContent,
        @ViewBuilder footerContent: () -> FooterContent
    ) {
        self._selectedChoice = selectedChoice
        self.savedMode = savedMode
        self.statusText = statusText
        self.pingOk = pingOk
        self._hostDraft = hostDraft
        self.portBinding = portBinding
        self.allowOffline = allowOffline
        self.hostPlaceholder = hostPlaceholder
        self.portPlaceholder = portPlaceholder
        self.saveButtonTitle = saveButtonTitle
        self.showRestoreDefaultButton = showRestoreDefaultButton
        self.isBusy = isBusy
        self.deployCommandTitle = deployCommandTitle
        self.deployCommand = deployCommand
        self.onCopyDeployCommand = onCopyDeployCommand
        self.onHostChanged = onHostChanged
        self.onSelectOffline = onSelectOffline
        self.onSelectBuiltin = onSelectBuiltin
        self.onSelectCustom = onSelectCustom
        self.onResetCnToDefault = onResetCnToDefault
        self.onUnlockCnPasscode = onUnlockCnPasscode
        self.onInvalidPasscode = onInvalidPasscode
        self.onPing = onPing
        self.onSaveCustom = onSaveCustom
        self.onRestoreDefault = onRestoreDefault
        self.middleContent = middleContent()
        self.footerContent = footerContent()
    }

    private var normalizedSavedMode: String {
        RelayGate.normalizeMode(savedMode)
    }

    private var modeOptions: [(key: String, label: String)] {
        if allowOffline {
            return [
                (RelayGate.modeOffline, "本地离线"),
                (RelayGate.modeBuiltin, "官方默认"),
                (RelayGate.modeCustom, "自定义中继"),
            ]
        }
        return [
            (RelayGate.modeBuiltin, "官方默认"),
            (RelayGate.modeCustom, "自定义中继"),
        ]
    }

    private func statusDotColor(_ ok: Bool?) -> Color {
        switch ok {
        case .some(true): return palette.success
        case .some(false): return palette.danger
        case .none: return palette.textMuted
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PillSegmentedControl(
                options: modeOptions,
                selectedKey: selectedChoice
            ) { next in
                handleModeSelection(next)
            }
            .alert("口令验证", isPresented: $showPasscodePrompt) {
                SecureField("输入验证口令", text: $passcodeDraft)
                Button("取消", role: .cancel) {
                    passcodeDraft = ""
                }
                Button("确认") {
                    let candidate = passcodeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    passcodeDraft = ""
                    if RelayGate.verifyPasscode(candidate) {
                        onUnlockCnPasscode(candidate)
                    } else {
                        onInvalidPasscode()
                    }
                }
            }

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor(pingOk))
                        .frame(width: 8, height: 8)
                    Text(statusText)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Button("测试", action: onPing)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .disabled(isBusy)
            }

            middleContent

            if selectedChoice == RelayGate.modeCustom {
                HStack(spacing: 8) {
                    TextField(hostPlaceholder, text: $hostDraft)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: hostDraft) { nextVal in
                            onHostChanged?(nextVal)
                        }
                        .modifier(RunInputBoxModifier())

                    if let portBinding {
                        TextField(portPlaceholder, text: portBinding)
                            .textFieldStyle(.plain)
                            .keyboardType(.numberPad)
                            .frame(width: 88)
                            .modifier(RunInputBoxModifier())
                    }
                }

                HStack(spacing: 8) {
                    if showRestoreDefaultButton,
                       normalizedSavedMode == RelayGate.modeCustom,
                       let onRestoreDefault {
                        Button(action: onRestoreDefault) {
                            Text("恢复默认")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(palette.bgInset, in: Capsule())
                        }
                        .disabled(isBusy)
                    }

                    Button(action: onSaveCustom) {
                        Text(saveButtonTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(palette.accent, in: Capsule())
                    }
                    .disabled(isBusy)
                }

                if let cmdTitle = deployCommandTitle,
                   let cmd = deployCommand,
                   let onCopy = onCopyDeployCommand {
                    DeployCommandGuideBox(
                        title: cmdTitle,
                        command: cmd,
                        onCopy: onCopy
                    )
                }
            }

            footerContent
        }
    }

    private func handleModeSelection(_ next: String) {
        if next == RelayGate.modeOffline {
            tapTracker.reset()
            selectedChoice = RelayGate.modeOffline
            onSelectOffline?()
        } else if next == RelayGate.modeBuiltin {
            selectedChoice = RelayGate.modeBuiltin
            if tapTracker.registerTap() {
                if normalizedSavedMode == RelayGate.modeBuiltinCn {
                    onResetCnToDefault()
                } else {
                    passcodeDraft = ""
                    showPasscodePrompt = true
                }
                return
            }
            onSelectBuiltin()
        } else {
            tapTracker.reset()
            selectedChoice = RelayGate.modeCustom
            onSelectCustom()
        }
    }
}

public extension RelayServiceSectionView where MiddleContent == EmptyView, FooterContent == EmptyView {
    init(
        selectedChoice: Binding<String>,
        savedMode: String,
        statusText: String,
        pingOk: Bool?,
        hostDraft: Binding<String>,
        portBinding: Binding<String>? = nil,
        allowOffline: Bool = false,
        hostPlaceholder: String = "IP 地址或域名",
        portPlaceholder: String = "18620",
        saveButtonTitle: String = "保存",
        showRestoreDefaultButton: Bool = true,
        isBusy: Bool = false,
        deployCommandTitle: String? = nil,
        deployCommand: String? = nil,
        onCopyDeployCommand: (() -> Void)? = nil,
        onHostChanged: ((String) -> Void)? = nil,
        onSelectOffline: (() -> Void)? = nil,
        onSelectBuiltin: @escaping () -> Void,
        onSelectCustom: @escaping () -> Void,
        onResetCnToDefault: @escaping () -> Void,
        onUnlockCnPasscode: @escaping (String) -> Void,
        onInvalidPasscode: @escaping () -> Void,
        onPing: @escaping () -> Void,
        onSaveCustom: @escaping () -> Void,
        onRestoreDefault: (() -> Void)? = nil
    ) {
        self.init(
            selectedChoice: selectedChoice,
            savedMode: savedMode,
            statusText: statusText,
            pingOk: pingOk,
            hostDraft: hostDraft,
            portBinding: portBinding,
            allowOffline: allowOffline,
            hostPlaceholder: hostPlaceholder,
            portPlaceholder: portPlaceholder,
            saveButtonTitle: saveButtonTitle,
            showRestoreDefaultButton: showRestoreDefaultButton,
            isBusy: isBusy,
            deployCommandTitle: deployCommandTitle,
            deployCommand: deployCommand,
            onCopyDeployCommand: onCopyDeployCommand,
            onHostChanged: onHostChanged,
            onSelectOffline: onSelectOffline,
            onSelectBuiltin: onSelectBuiltin,
            onSelectCustom: onSelectCustom,
            onResetCnToDefault: onResetCnToDefault,
            onUnlockCnPasscode: onUnlockCnPasscode,
            onInvalidPasscode: onInvalidPasscode,
            onPing: onPing,
            onSaveCustom: onSaveCustom,
            onRestoreDefault: onRestoreDefault,
            middleContent: { EmptyView() },
            footerContent: { EmptyView() }
        )
    }
}

public extension RelayServiceSectionView where MiddleContent == EmptyView {
    init(
        selectedChoice: Binding<String>,
        savedMode: String,
        statusText: String,
        pingOk: Bool?,
        hostDraft: Binding<String>,
        portBinding: Binding<String>? = nil,
        allowOffline: Bool = false,
        hostPlaceholder: String = "IP 地址或域名",
        portPlaceholder: String = "18620",
        saveButtonTitle: String = "保存",
        showRestoreDefaultButton: Bool = true,
        isBusy: Bool = false,
        deployCommandTitle: String? = nil,
        deployCommand: String? = nil,
        onCopyDeployCommand: (() -> Void)? = nil,
        onHostChanged: ((String) -> Void)? = nil,
        onSelectOffline: (() -> Void)? = nil,
        onSelectBuiltin: @escaping () -> Void,
        onSelectCustom: @escaping () -> Void,
        onResetCnToDefault: @escaping () -> Void,
        onUnlockCnPasscode: @escaping (String) -> Void,
        onInvalidPasscode: @escaping () -> Void,
        onPing: @escaping () -> Void,
        onSaveCustom: @escaping () -> Void,
        onRestoreDefault: (() -> Void)? = nil,
        @ViewBuilder footerContent: () -> FooterContent
    ) {
        self.init(
            selectedChoice: selectedChoice,
            savedMode: savedMode,
            statusText: statusText,
            pingOk: pingOk,
            hostDraft: hostDraft,
            portBinding: portBinding,
            allowOffline: allowOffline,
            hostPlaceholder: hostPlaceholder,
            portPlaceholder: portPlaceholder,
            saveButtonTitle: saveButtonTitle,
            showRestoreDefaultButton: showRestoreDefaultButton,
            isBusy: isBusy,
            deployCommandTitle: deployCommandTitle,
            deployCommand: deployCommand,
            onCopyDeployCommand: onCopyDeployCommand,
            onHostChanged: onHostChanged,
            onSelectOffline: onSelectOffline,
            onSelectBuiltin: onSelectBuiltin,
            onSelectCustom: onSelectCustom,
            onResetCnToDefault: onResetCnToDefault,
            onUnlockCnPasscode: onUnlockCnPasscode,
            onInvalidPasscode: onInvalidPasscode,
            onPing: onPing,
            onSaveCustom: onSaveCustom,
            onRestoreDefault: onRestoreDefault,
            middleContent: { EmptyView() },
            footerContent: footerContent
        )
    }
}

public extension RelayServiceSectionView where FooterContent == EmptyView {
    init(
        selectedChoice: Binding<String>,
        savedMode: String,
        statusText: String,
        pingOk: Bool?,
        hostDraft: Binding<String>,
        portBinding: Binding<String>? = nil,
        allowOffline: Bool = false,
        hostPlaceholder: String = "IP 地址或域名",
        portPlaceholder: String = "18620",
        saveButtonTitle: String = "保存",
        showRestoreDefaultButton: Bool = true,
        isBusy: Bool = false,
        deployCommandTitle: String? = nil,
        deployCommand: String? = nil,
        onCopyDeployCommand: (() -> Void)? = nil,
        onHostChanged: ((String) -> Void)? = nil,
        onSelectOffline: (() -> Void)? = nil,
        onSelectBuiltin: @escaping () -> Void,
        onSelectCustom: @escaping () -> Void,
        onResetCnToDefault: @escaping () -> Void,
        onUnlockCnPasscode: @escaping (String) -> Void,
        onInvalidPasscode: @escaping () -> Void,
        onPing: @escaping () -> Void,
        onSaveCustom: @escaping () -> Void,
        onRestoreDefault: (() -> Void)? = nil,
        @ViewBuilder middleContent: () -> MiddleContent
    ) {
        self.init(
            selectedChoice: selectedChoice,
            savedMode: savedMode,
            statusText: statusText,
            pingOk: pingOk,
            hostDraft: hostDraft,
            portBinding: portBinding,
            allowOffline: allowOffline,
            hostPlaceholder: hostPlaceholder,
            portPlaceholder: portPlaceholder,
            saveButtonTitle: saveButtonTitle,
            showRestoreDefaultButton: showRestoreDefaultButton,
            isBusy: isBusy,
            deployCommandTitle: deployCommandTitle,
            deployCommand: deployCommand,
            onCopyDeployCommand: onCopyDeployCommand,
            onHostChanged: onHostChanged,
            onSelectOffline: onSelectOffline,
            onSelectBuiltin: onSelectBuiltin,
            onSelectCustom: onSelectCustom,
            onResetCnToDefault: onResetCnToDefault,
            onUnlockCnPasscode: onUnlockCnPasscode,
            onInvalidPasscode: onInvalidPasscode,
            onPing: onPing,
            onSaveCustom: onSaveCustom,
            onRestoreDefault: onRestoreDefault,
            middleContent: middleContent,
            footerContent: { EmptyView() }
        )
    }
}

public struct DeployCommandGuideBox: View {
    public let title: String
    public let command: String
    public let onCopy: () -> Void
    @Environment(\.runPalette) private var palette

    public init(title: String, command: String, onCopy: @escaping () -> Void) {
        self.title = title
        self.command = command
        self.onCopy = onCopy
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                Button("复制", action: onCopy)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm))
        }
        .padding(12)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.border, lineWidth: 1)
        )
    }
}

public struct RunInputBoxModifier: ViewModifier {
    @Environment(\.runPalette) private var palette

    public init() {}

    public func body(content: Content) -> some View {
        content
            .font(.system(size: 14))
            .foregroundStyle(palette.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm))
            .overlay(
                RoundedRectangle(cornerRadius: RunNoteRadii.sm)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
    }
}
