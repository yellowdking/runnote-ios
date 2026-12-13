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

public struct SyncRelayConfigCard: View {
    public let mode: SyncBridge.RelayMode
    public let customUriSet: Bool
    public let deviceLabel: String
    public let pingText: String
    public let pingOk: Bool?
    public let busy: Bool
    @Binding public var customUriDraft: String
    public let onTestClick: (String?) -> Void
    public let onSaveCustomRelay: (String) -> Void
    public let onClearRelay: () -> Void
    public let onUnlockCnRelay: (String) -> Void
    public let onInvalidPasscode: () -> Void
    public let onSaveDeviceLabel: (String) -> Void
    public let onCopyDeployCmd: () -> Void

    @Environment(\.runPalette) private var palette
    @State private var tapTracker = SevenTapTracker()
    @State private var showConfigEditor: Bool = false
    @State private var editingLabel: Bool = false
    @State private var labelDraft: String = ""
    @State private var guideExpanded: Bool = false
    @State private var showPasscodeDialog: Bool = false
    @State private var passcodeDraft: String = ""

    public init(
        mode: SyncBridge.RelayMode,
        customUriSet: Bool,
        deviceLabel: String,
        pingText: String,
        pingOk: Bool?,
        busy: Bool,
        customUriDraft: Binding<String>,
        onTestClick: @escaping (String?) -> Void,
        onSaveCustomRelay: @escaping (String) -> Void,
        onClearRelay: @escaping () -> Void,
        onUnlockCnRelay: @escaping (String) -> Void,
        onInvalidPasscode: @escaping () -> Void,
        onSaveDeviceLabel: @escaping (String) -> Void,
        onCopyDeployCmd: @escaping () -> Void
    ) {
        self.mode = mode
        self.customUriSet = customUriSet
        self.deviceLabel = deviceLabel
        self.pingText = pingText
        self.pingOk = pingOk
        self.busy = busy
        self._customUriDraft = customUriDraft
        self.onTestClick = onTestClick
        self.onSaveCustomRelay = onSaveCustomRelay
        self.onClearRelay = onClearRelay
        self.onUnlockCnRelay = onUnlockCnRelay
        self.onInvalidPasscode = onInvalidPasscode
        self.onSaveDeviceLabel = onSaveDeviceLabel
        self.onCopyDeployCmd = onCopyDeployCmd
    }

    private var badgeLabel: String {
        switch mode {
        case .custom:
            return customUriSet ? "自定义中继" : "未配置中继"
        case .builtinCn:
            return "官方默认中继"
        case .builtin, .offline:
            return "未配置中继"
        }
    }

    private var badgeBg: Color {
        mode == .builtinCn ? palette.accentSoft : palette.bgSurface
    }

    private var badgeTextColor: Color {
        switch mode {
        case .builtinCn: return palette.accent
        case .custom: return palette.textPrimary
        case .builtin, .offline: return palette.textSecondary
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accent)

                    Text(badgeLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(badgeTextColor)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(badgeBg, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous)
                                .strokeBorder(
                                    mode == .builtinCn ? palette.accent.opacity(0.35) : palette.borderSubtle,
                                    lineWidth: 1
                                )
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard !busy else { return }
                            if tapTracker.registerTap() {
                                if mode == .builtinCn {
                                    onClearRelay()
                                } else {
                                    passcodeDraft = ""
                                    showPasscodeDialog = true
                                }
                            }
                        }
                }

                Spacer(minLength: 4)

                if !pingText.isEmpty {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(pingOk == true ? palette.success : (pingOk == false ? palette.danger : palette.accent))
                            .frame(width: 8, height: 8)
                        Text(pingText)
                            .font(.system(size: 12))
                            .foregroundStyle(pingOk == false ? palette.danger : palette.textSecondary)
                            .lineLimit(1)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    tapTracker.reset()
                    let trimmed = customUriDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    onTestClick((showConfigEditor && !trimmed.isEmpty) ? trimmed : nil)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wifi")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        Text("连接测试")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(busy)

                Button {
                    tapTracker.reset()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showConfigEditor.toggle()
                    }
                } label: {
                    Text("配置中继")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: RunNoteRadii.xs, style: .continuous)
                                .strokeBorder(palette.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }

            if showConfigEditor {
                VStack(spacing: 8) {
                    TextField(
                        customUriSet ? "已保存自定义中继，粘贴新链接可替换" : "粘贴中继链接",
                        text: $customUriDraft
                    )
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .disabled(busy)
                    .modifier(RunInputBoxModifier())

                    HStack(spacing: 8) {
                        Spacer()
                        Button("取消") {
                            showConfigEditor = false
                        }
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                        .disabled(busy)

                        if mode == .custom && customUriSet {
                            Button("清除配置") {
                                onClearRelay()
                                showConfigEditor = false
                            }
                            .font(.system(size: 13))
                            .foregroundStyle(palette.danger)
                            .disabled(busy)
                        }

                        Button {
                            onSaveCustomRelay(customUriDraft)
                            showConfigEditor = false
                        } label: {
                            Text("保存")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.onAccent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(palette.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy || customUriDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }

            Divider().overlay(palette.borderSubtle)

            if editingLabel {
                HStack(spacing: 8) {
                    TextField("本机名称", text: Binding(
                        get: { labelDraft },
                        set: { labelDraft = String($0.prefix(64)) }
                    ))
                    .textFieldStyle(.plain)
                    .disabled(busy)
                    .modifier(RunInputBoxModifier())

                    Button("取消") {
                        labelDraft = deviceLabel
                        editingLabel = false
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
                    .disabled(busy)

                    Button {
                        let clean = String(labelDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
                        if !clean.isEmpty {
                            onSaveDeviceLabel(clean)
                            editingLabel = false
                        }
                    } label: {
                        Text("保存")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(palette.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy || labelDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                HStack(spacing: 8) {
                    Text("本机名称：\(deviceLabel)")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        labelDraft = deviceLabel
                        editingLabel = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "pencil")
                                .font(.system(size: 12))
                            Text("修改名称")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        guideExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: guideExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        Text("自建中继")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if guideExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("自建部署命令")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            Button {
                                onCopyDeployCmd()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 11))
                                    Text("复制命令")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(palette.accent)
                            }
                            .buttonStyle(.plain)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(SyncBridge.relayDeployCommand)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textPrimary)
                                .padding(10)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.xs))
                    }
                    .padding(10)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.md))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.md)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )
                }
            }
        }
        .padding(12)
        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
        .onAppear {
            if labelDraft.isEmpty {
                labelDraft = deviceLabel
            }
        }
        .onChange(of: deviceLabel) { next in
            if !editingLabel {
                labelDraft = next
            }
        }
        .alert("口令验证", isPresented: $showPasscodeDialog) {
            SecureField("输入验证口令", text: $passcodeDraft)
            Button("取消", role: .cancel) {
                passcodeDraft = ""
            }
            Button("确认") {
                let candidate = passcodeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                passcodeDraft = ""
                if RelayGate.verifyPasscode(candidate) {
                    onUnlockCnRelay(candidate)
                } else {
                    onInvalidPasscode()
                }
            }
        }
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
