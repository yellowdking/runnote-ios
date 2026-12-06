import RunNoteCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let backupUTType: UTType =
    UTType("com.yellowdking.runnote.backup") ?? UTType(filenameExtension: "rnbak") ?? .data

private struct BackupArchiveDocument: FileDocument {
    static var readableContentTypes: [UTType] { [backupUTType, .data] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

public struct SettingsSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    // Password state
    @State private var currentPassword: String = ""
    @State private var newPassword: String = ""
    @State private var confirmPassword: String = ""
    @State private var pwdError: String = ""

    // OCR state
    @State private var ocrChoice: String = "builtin"
    @State private var ocrHostDraft: String = ""
    @State private var ocrPortDraft: String = "18620"
    @State private var ocrAutoIndex: Bool = true
    @State private var ocrStatusLabel: String = "官方中继"
    @State private var ocrPingOk: Bool?
    @State private var ocrBuiltinTapCount: Int = 0
    @State private var ocrBuiltinLastTapAt: Date = .distantPast
    @State private var showOcrCnPrompt: Bool = false
    @State private var ocrCnPassDraft: String = ""

    // Voice & Translation state
    @State private var voiceChoice: String = "builtin"
    @State private var voiceHostDraft: String = ""
    @State private var voicePortDraft: String = "18630"
    @State private var voiceStatusLabel: String = "官方中继"
    @State private var voicePingOk: Bool?
    @State private var voiceBuiltinTapCount: Int = 0
    @State private var voiceBuiltinLastTapAt: Date = .distantPast
    @State private var showVoiceCnPrompt: Bool = false
    @State private var voiceCnPassDraft: String = ""

    // Sync Relay state
    @State private var relayStatus: SyncBridge.RelayStatus?
    @State private var relayChoice: String = "builtin"
    @State private var deviceLabelDraft: String = SyncBridge.defaultDeviceLabel
    @State private var customRelayUriDraft: String = ""
    @State private var relayPingText: String = ""
    @State private var relayPingOk: Bool?
    @State private var relayBuiltinTapCount: Int = 0
    @State private var relayBuiltinLastTapAt: Date = .distantPast
    @State private var showCnRelayPrompt: Bool = false
    @State private var cnRelayPassDraft: String = ""

    // Backup export / import
    @State private var exportDocument: BackupArchiveDocument?
    @State private var showExporter: Bool = false
    @State private var showImporter: Bool = false
    @State private var exportingBackup: Bool = false
    @State private var suppressOcrAutoIndexSave: Bool = false

    public init() {}

    private var isProtected: Bool {
        viewModel.vaultStatus.authMode == "password"
    }

    private func statusDotColor(_ ok: Bool?) -> Color {
        switch ok {
        case .some(true): return palette.success
        case .some(false): return palette.danger
        case .none: return palette.textMuted
        }
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    appearanceCard
                    securityCard
                    ocrCard
                    voiceCard
                    syncRelayCard
                    backupCard
                }
                .padding(16)
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                loadInitialStates()
            }
            .background(backupExporterAnchor)
            .background(backupImporterAnchor)
        }
    }

    private var backupExporterAnchor: some View {
        Color.clear.frame(width: 0, height: 0)
            .fileExporter(
                isPresented: $showExporter,
                document: exportDocument,
                contentType: backupUTType,
                defaultFilename: backupDefaultFilename()
            ) { result in
                switch result {
                case .success:
                    viewModel.showToast("已导出备份")
                case .failure(let err):
                    if (err as NSError).code != NSUserCancelledError {
                        viewModel.showToast(err.localizedDescription)
                    }
                }
            }
    }

    private var backupImporterAnchor: some View {
        Color.clear.frame(width: 0, height: 0)
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [backupUTType, .data, .item],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let first = urls.first {
                        dismiss()
                        Task { await viewModel.handleImportedBackupURL(first) }
                    }
                case .failure(let err):
                    if (err as NSError).code != NSUserCancelledError {
                        viewModel.showToast(err.localizedDescription)
                    }
                }
            }
    }

    // MARK: - Sections

    private var appearanceCard: some View {
        settingsCard(title: "外观") {
            PillSegmentedControl(
                options: [("light", "羊脂浅色"), ("dark", "墨玉深色")],
                selectedKey: viewModel.config.theme
            ) { nextTheme in
                if let updated = try? viewModel.vault.saveConfig({ $0.theme = nextTheme }) {
                    viewModel.config = updated
                }
            }
        }
    }

    private var securityCard: some View {
        settingsCard(title: isProtected ? "修改密码" : "设置密码") {
            if isProtected {
                SecureField("当前密码", text: $currentPassword)
                    .textFieldStyle(.plain)
                    .modifier(RunInputBoxModifier())
            }
            SecureField(isProtected ? "新密码" : "设置密码", text: $newPassword)
                .textFieldStyle(.plain)
                .modifier(RunInputBoxModifier())
            SecureField(isProtected ? "确认新密码" : "确认密码", text: $confirmPassword)
                .textFieldStyle(.plain)
                .modifier(RunInputBoxModifier())

            if !pwdError.isEmpty {
                Text(pwdError)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.danger)
            }

            HStack(spacing: 10) {
                Button {
                    savePasswordAction()
                } label: {
                    Text(isProtected ? "保存密码" : "开启密码")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(palette.accent, in: Capsule())
                }

                if isProtected {
                    Button {
                        disablePasswordAction()
                    } label: {
                        Text("关闭密码")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(palette.bgInset, in: Capsule())
                    }
                }
            }

            Divider().overlay(palette.borderSubtle)

            VStack(alignment: .leading, spacing: 8) {
                Text("自动锁屏")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
                PillSegmentedControl(
                    options: [("0", "关闭"), ("5", "5分钟"), ("15", "15分钟"), ("30", "30分钟")],
                    selectedKey: isProtected ? "\(viewModel.config.idleLockMin)" : "0"
                ) { raw in
                    guard isProtected else {
                        viewModel.showToast("需先开启密码")
                        return
                    }
                    let mins = Int(raw) ?? 0
                    viewModel.updateIdleLockMinutes(mins)
                }
                .opacity(isProtected ? 1.0 : 0.55)
            }

            if isProtected {
                Toggle(isOn: Binding(
                    get: { viewModel.config.biometricEnabled },
                    set: { viewModel.setBiometricEnabled($0) }
                )) {
                    Text("面容解锁")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textPrimary)
                }
                .tint(palette.accent)

                Button {
                    dismiss()
                    Task { await viewModel.lockVaultNow() }
                } label: {
                    Text("立即锁定")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(palette.bgInset, in: Capsule())
                }
            }
        }
    }

    private var ocrCard: some View {
        let isCustomSaved = viewModel.config.ocr.mode == "custom"
        return settingsCard(title: "文字识别") {
            PillSegmentedControl(
                options: [("builtin", "官方默认"), ("custom", "自定义中继")],
                selectedKey: ocrChoice
            ) { next in
                handleOcrModeSelection(next)
            }
            .alert("口令验证", isPresented: $showOcrCnPrompt) {
                SecureField("输入验证口令", text: $ocrCnPassDraft)
                Button("取消", role: .cancel) {}
                Button("确认") {
                    confirmOcrCnPasscodeAction()
                }
            }

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor(ocrPingOk))
                        .frame(width: 8, height: 8)
                    Text(ocrStatusLabel)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Button("测试") {
                    pingOcrAction()
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.accent)
            }

            if ocrChoice == "custom" {
                HStack(spacing: 8) {
                    TextField("IP 地址或域名", text: $ocrHostDraft)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: ocrHostDraft) { newVal in
                            splitHostPortIfNeeded(newVal)
                        }
                        .modifier(RunInputBoxModifier())

                    TextField("18620", text: $ocrPortDraft)
                        .textFieldStyle(.plain)
                        .keyboardType(.numberPad)
                        .frame(width: 88)
                        .modifier(RunInputBoxModifier())
                }

                HStack(spacing: 8) {
                    if isCustomSaved {
                        Button {
                            restoreDefaultOcrAction()
                        } label: {
                            Text("恢复默认")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(palette.bgInset, in: Capsule())
                        }
                    }

                    Button {
                        saveCustomOcrAction()
                    } label: {
                        Text("保存")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(palette.accent, in: Capsule())
                    }
                }

                DeployCommandGuideBox(
                    title: "部署命令",
                    command: OcrClient.deployCommand
                ) {
                    UIPasteboard.general.string = OcrClient.deployCommand
                    viewModel.showToast("已复制")
                }
            }

            Toggle(isOn: $ocrAutoIndex) {
                Text("自动索引图片")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.textPrimary)
            }
            .tint(palette.accent)
            .onChange(of: ocrAutoIndex) { nextVal in
                handleOcrAutoIndexChanged(nextVal)
            }
        }
    }

    private var voiceCard: some View {
        let isCustomSaved = viewModel.config.voice.mode == "custom"
        return settingsCard(title: "语音与翻译") {
            PillSegmentedControl(
                options: [("builtin", "官方默认"), ("custom", "自定义中继")],
                selectedKey: voiceChoice
            ) { next in
                handleVoiceModeSelection(next)
            }
            .alert("口令验证", isPresented: $showVoiceCnPrompt) {
                SecureField("输入验证口令", text: $voiceCnPassDraft)
                Button("取消", role: .cancel) {}
                Button("确认") {
                    confirmVoiceCnPasscodeAction()
                }
            }

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor(voicePingOk))
                        .frame(width: 8, height: 8)
                    Text(voiceStatusLabel)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Button("测试") {
                    pingVoiceAction()
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.accent)
            }

            if voiceChoice == "custom" {
                HStack(spacing: 8) {
                    TextField("IP 地址或域名", text: $voiceHostDraft)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .modifier(RunInputBoxModifier())

                    TextField("18630", text: $voicePortDraft)
                        .textFieldStyle(.plain)
                        .keyboardType(.numberPad)
                        .frame(width: 88)
                        .modifier(RunInputBoxModifier())
                }

                HStack(spacing: 8) {
                    if isCustomSaved {
                        Button {
                            restoreDefaultVoiceAction()
                        } label: {
                            Text("恢复默认")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(palette.bgInset, in: Capsule())
                        }
                    }

                    Button {
                        saveCustomVoiceAction()
                    } label: {
                        Text("保存")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(palette.accent, in: Capsule())
                    }
                }

                DeployCommandGuideBox(
                    title: "部署命令",
                    command: VoiceClient.deployCommand
                ) {
                    UIPasteboard.general.string = VoiceClient.deployCommand
                    viewModel.showToast("已复制")
                }
            }
        }
    }

    private var syncRelayCard: some View {
        let isCustomSaved = relayStatus?.mode == .custom
        let isCnSaved = relayStatus?.mode == .builtinCn
        let defaultBuiltinLabel = isCnSaved ? "真·官方中继" : "官方中继"
        let statusText = !relayPingText.isEmpty
            ? relayPingText
            : (relayChoice == "builtin" ? defaultBuiltinLabel : (isCustomSaved ? "自定义中继" : "未配置"))

        return settingsCard(title: "同步中继") {
            PillSegmentedControl(
                options: [("builtin", "官方默认"), ("custom", "自定义中继")],
                selectedKey: relayChoice
            ) { next in
                handleRelayModeSelection(next)
            }
            .alert("口令验证", isPresented: $showCnRelayPrompt) {
                SecureField("输入验证口令", text: $cnRelayPassDraft)
                Button("取消", role: .cancel) {}
                Button("确认") {
                    confirmSyncCnPasscodeAction()
                }
            }

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor(relayPingOk))
                        .frame(width: 8, height: 8)
                    Text(statusText)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Button("测试") {
                    Task {
                        if relayChoice == "custom" {
                            let draftUri = customRelayUriDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !draftUri.isEmpty {
                                relayPingText = "测试中…"
                                let res = await viewModel.syncBridge.pingRelayDraft(rawUri: draftUri)
                                relayPingOk = res.ok
                                relayPingText = res.ok ? (res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText) : (res.error.isEmpty ? "连接失败" : res.error)
                                return
                            } else if !isCustomSaved {
                                relayPingOk = false
                                relayPingText = "请粘贴中继链接"
                                return
                            }
                        }
                        relayPingText = "测试中…"
                        let res = await viewModel.syncBridge.ping()
                        relayPingOk = res.ok
                        if res.ok {
                            let base = res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText
                            relayPingText = (relayStatus?.mode == .builtinCn && relayChoice == "builtin") ? "真·官方中继 · \(base)" : base
                        } else {
                            relayPingText = res.error.isEmpty ? "连接失败" : res.error
                        }
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.accent)
            }

            HStack(spacing: 8) {
                TextField("本机名称", text: $deviceLabelDraft)
                    .textFieldStyle(.plain)
                    .modifier(RunInputBoxModifier())

                Button {
                    let clean = deviceLabelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else {
                        viewModel.showToast("请输入本机名称")
                        return
                    }
                    Task {
                        let saved = await viewModel.syncBridge.setDeviceLabel(clean)
                        deviceLabelDraft = saved
                        relayStatus = await viewModel.syncBridge.getRelayStatus()
                        viewModel.showToast("已保存")
                    }
                } label: {
                    Text("保存")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(palette.accent, in: Capsule())
                }
            }

            if relayChoice == "custom" {
                TextField("粘贴中继链接", text: $customRelayUriDraft)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .modifier(RunInputBoxModifier())

                HStack(spacing: 8) {
                    if isCustomSaved {
                        Button {
                            Task {
                                _ = await viewModel.syncBridge.useDefaultRelay(deviceLabel: deviceLabelDraft)
                                relayStatus = await viewModel.syncBridge.getRelayStatus()
                                relayChoice = "builtin"
                                relayPingOk = nil
                                relayPingText = ""
                                viewModel.showToast("已切换为官方中继")
                            }
                        } label: {
                            Text("恢复默认")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(palette.bgInset, in: Capsule())
                        }
                    }

                    Button {
                        Task {
                            let cleanUri = customRelayUriDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            if cleanUri.isEmpty && isCustomSaved {
                                await viewModel.syncBridge.setDeviceLabel(deviceLabelDraft)
                                relayStatus = await viewModel.syncBridge.getRelayStatus()
                                viewModel.showToast("已保存")
                                return
                            }
                            guard !cleanUri.isEmpty else {
                                viewModel.showToast("请粘贴中继链接")
                                return
                            }
                            let res = await viewModel.syncBridge.configureCustomRelay(
                                rawUri: cleanUri,
                                deviceLabel: deviceLabelDraft
                            )
                            relayPingOk = res.ok
                            relayPingText = res.ok ? "已连通 \(res.latencyMs)ms" : (res.error.isEmpty ? "配置失败" : res.error)
                            relayStatus = await viewModel.syncBridge.getRelayStatus()
                            if res.ok {
                                customRelayUriDraft = ""
                                viewModel.showToast("已保存自定义中继")
                            }
                        }
                    } label: {
                        Text("保存中继")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(palette.accent, in: Capsule())
                    }
                }

                DeployCommandGuideBox(
                    title: "部署命令",
                    command: SyncBridge.relayDeployCommand
                ) {
                    UIPasteboard.general.string = SyncBridge.relayDeployCommand
                    viewModel.showToast("已复制")
                }
            }
        }
    }

    private var backupCard: some View {
        settingsCard(title: "备份与存储") {
            HStack(spacing: 10) {
                Button {
                    guard !exportingBackup else { return }
                    exportingBackup = true
                    Task {
                        await viewModel.flushActiveEditorIfNeeded()
                        if let data = try? await viewModel.exportBackupDataAsync() {
                            exportDocument = BackupArchiveDocument(data: data)
                            showExporter = true
                        } else {
                            viewModel.showToast("导出失败")
                        }
                        exportingBackup = false
                    }
                } label: {
                    Text(exportingBackup ? "导出中…" : "导出备份")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(palette.bgInset, in: Capsule())
                }
                .disabled(exportingBackup)

                Button {
                    showImporter = true
                } label: {
                    Text("恢复备份")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(palette.bgInset, in: Capsule())
                }
            }

            Button {
                let pruned = (try? viewModel.vault.pruneOrphanAssets()) ?? 0
                viewModel.showToast(pruned > 0 ? "已清理 \(pruned) 项" : "无需清理")
            } label: {
                Text("清理缓存")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
    }

    // MARK: - Actions & Helpers

    private func loadInitialStates() {
        let ocr = viewModel.config.ocr
        ocrChoice = ocr.mode == "custom" ? "custom" : "builtin"
        ocrHostDraft = ocr.host
        ocrPortDraft = "\(ocr.port)"
        if ocrAutoIndex != ocr.autoIndex {
            suppressOcrAutoIndexSave = true
            ocrAutoIndex = ocr.autoIndex
        }
        if ocr.mode == "builtin_cn" {
            ocrStatusLabel = "真·官方中继"
        } else if ocr.mode == "custom" {
            ocrStatusLabel = ocr.host.isEmpty ? "未配置" : "自定义中继"
        } else {
            ocrStatusLabel = "官方中继"
        }

        let voice = viewModel.config.voice
        voiceChoice = voice.mode == "custom" ? "custom" : "builtin"
        voiceHostDraft = voice.host
        voicePortDraft = "\(voice.port)"
        if voice.mode == "builtin_cn" {
            voiceStatusLabel = "真·官方中继"
        } else if voice.mode == "custom" {
            voiceStatusLabel = voice.host.isEmpty ? "未配置" : "自定义中继"
        } else {
            voiceStatusLabel = "官方中继"
        }

        Task {
            let st = await viewModel.syncBridge.getRelayStatus()
            relayStatus = st
            relayChoice = st.mode == .custom ? "custom" : "builtin"
            deviceLabelDraft = st.deviceLabel
        }
    }

    private func savePasswordAction() {
        pwdError = ""
        guard newPassword.count >= 4 else {
            pwdError = "密码至少 4 位"
            return
        }
        guard newPassword == confirmPassword else {
            pwdError = "两次密码不一致"
            return
        }
        let wasProtected = isProtected
        do {
            try viewModel.setOrChangePassword(current: isProtected ? currentPassword : "", next: newPassword)
            currentPassword = ""
            newPassword = ""
            confirmPassword = ""
            viewModel.showToast(wasProtected ? "密码已更新" : "已开启密码")
        } catch {
            pwdError = "当前密码不正确"
        }
    }

    private func disablePasswordAction() {
        pwdError = ""
        guard !currentPassword.isEmpty else {
            pwdError = "请输入当前密码"
            return
        }
        do {
            try viewModel.removePassword(current: currentPassword)
            currentPassword = ""
            newPassword = ""
            confirmPassword = ""
            viewModel.showToast("已关闭密码")
        } catch {
            pwdError = "当前密码不正确"
        }
    }

    private func splitHostPortIfNeeded(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(":") || trimmed.contains("/") else { return }
        let candidate = trimmed.lowercased().hasPrefix("http") ? trimmed : "http://\(trimmed)"
        if let url = URL(string: candidate), let host = url.host, !host.isEmpty {
            if ocrHostDraft != host {
                ocrHostDraft = host
            }
            if let port = url.port {
                ocrPortDraft = "\(port)"
            }
        }
    }

    private func handleOcrModeSelection(_ next: String) {
        let isCustomSaved = viewModel.config.ocr.mode == "custom"
        let isCnSaved = viewModel.config.ocr.mode == "builtin_cn"
        if next == "builtin" {
            let now = Date()
            if now.timeIntervalSince(ocrBuiltinLastTapAt) <= 2.5 {
                ocrBuiltinTapCount += 1
            } else {
                ocrBuiltinTapCount = 1
            }
            ocrBuiltinLastTapAt = now
            ocrChoice = "builtin"
            if ocrBuiltinTapCount >= 7 {
                ocrBuiltinTapCount = 0
                if isCnSaved {
                    let portNum = Int(ocrPortDraft) ?? 18620
                    if let saved = try? viewModel.vault.saveOcrConfig(
                        host: ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                        port: portNum,
                        autoIndex: ocrAutoIndex,
                        mode: "builtin"
                    ) {
                        viewModel.config.ocr = saved
                    }
                    ocrPingOk = nil
                    ocrStatusLabel = "官方中继"
                    viewModel.showToast("已切换为官方中继")
                } else {
                    ocrCnPassDraft = ""
                    showOcrCnPrompt = true
                }
                return
            }
            ocrPingOk = nil
            if isCustomSaved {
                let portNum = Int(ocrPortDraft) ?? 18620
                if let saved = try? viewModel.vault.saveOcrConfig(
                    host: ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                    port: portNum,
                    autoIndex: ocrAutoIndex,
                    mode: "builtin"
                ) {
                    viewModel.config.ocr = saved
                    ocrStatusLabel = "官方中继"
                    viewModel.showToast("已切换为官方中继")
                } else {
                    ocrStatusLabel = "官方中继"
                }
            } else {
                ocrStatusLabel = isCnSaved ? "真·官方中继" : "官方中继"
            }
        } else {
            ocrChoice = next
            ocrPingOk = nil
            ocrStatusLabel = (isCustomSaved && !viewModel.config.ocr.host.isEmpty) ? "自定义中继" : "未配置"
        }
    }

    private func confirmOcrCnPasscodeAction() {
        let pass = ocrCnPassDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SyncBridge.verifyCnRelayPasscode(pass) else {
            viewModel.showToast("口令错误")
            return
        }
        let portNum = Int(ocrPortDraft) ?? 18620
        if let saved = try? viewModel.vault.saveOcrConfig(
            host: ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            autoIndex: ocrAutoIndex,
            mode: "builtin_cn"
        ) {
            viewModel.config.ocr = saved
            ocrChoice = "builtin"
            ocrPingOk = nil
            ocrStatusLabel = "真·官方中继"
            viewModel.showToast("已切换为真·官方中继")
        }
    }

    private func restoreDefaultOcrAction() {
        let portNum = Int(ocrPortDraft) ?? 18620
        if let saved = try? viewModel.vault.saveOcrConfig(
            host: ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            autoIndex: ocrAutoIndex,
            mode: "builtin"
        ) {
            viewModel.config.ocr = saved
            ocrChoice = "builtin"
            ocrPingOk = nil
            ocrStatusLabel = "官方中继"
            viewModel.showToast("已切换为官方中继")
        }
    }

    private func handleOcrAutoIndexChanged(_ nextVal: Bool) {
        if suppressOcrAutoIndexSave {
            suppressOcrAutoIndexSave = false
            return
        }
        let currentMode = viewModel.config.ocr.mode
        let effMode: String
        if currentMode == "custom" && !viewModel.config.ocr.host.isEmpty {
            effMode = "custom"
        } else if currentMode == "builtin_cn" {
            effMode = "builtin_cn"
        } else {
            effMode = "builtin"
        }
        let effHost = effMode == "custom" ? viewModel.config.ocr.host : ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let effPort = effMode == "custom" ? viewModel.config.ocr.port : (Int(ocrPortDraft) ?? 18620)
        if let saved = try? viewModel.vault.saveOcrConfig(
            host: effHost,
            port: effPort,
            autoIndex: nextVal,
            mode: effMode
        ) {
            viewModel.config.ocr = saved
        }
    }

    private func handleRelayModeSelection(_ next: String) {
        let isCustomSaved = relayStatus?.mode == .custom
        let isCnSaved = relayStatus?.mode == .builtinCn
        if next == "builtin" {
            let now = Date()
            if now.timeIntervalSince(relayBuiltinLastTapAt) <= 2.5 {
                relayBuiltinTapCount += 1
            } else {
                relayBuiltinTapCount = 1
            }
            relayBuiltinLastTapAt = now
            relayChoice = "builtin"
            if relayBuiltinTapCount >= 7 {
                relayBuiltinTapCount = 0
                if isCnSaved {
                    Task {
                        _ = await viewModel.syncBridge.useDefaultRelay(deviceLabel: deviceLabelDraft)
                        relayPingOk = nil
                        relayPingText = ""
                        relayStatus = await viewModel.syncBridge.getRelayStatus()
                        viewModel.showToast("已切换为官方中继")
                    }
                } else {
                    cnRelayPassDraft = ""
                    showCnRelayPrompt = true
                }
                return
            }
            relayPingText = ""
            relayPingOk = nil
            if isCustomSaved {
                Task {
                    _ = await viewModel.syncBridge.useDefaultRelay(deviceLabel: deviceLabelDraft)
                    relayPingOk = nil
                    relayPingText = ""
                    relayStatus = await viewModel.syncBridge.getRelayStatus()
                    viewModel.showToast("已切换为官方中继")
                }
            }
        } else {
            relayChoice = next
            relayPingText = ""
            relayPingOk = nil
        }
    }

    private func confirmSyncCnPasscodeAction() {
        let pass = cnRelayPassDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let res = await viewModel.syncBridge.useCnBuiltinRelay(passcode: pass, deviceLabel: deviceLabelDraft)
            let st = await viewModel.syncBridge.getRelayStatus()
            relayStatus = st
            relayChoice = st.mode == .custom ? "custom" : "builtin"
            if res.ok || st.mode == .builtinCn {
                relayPingOk = res.ok
                relayPingText = ""
                viewModel.showToast("已切换为真·官方中继")
            } else {
                viewModel.showToast(res.error.isEmpty ? "口令错误" : res.error)
            }
        }
    }

    private func pingOcrAction() {
        let choice = ocrChoice
        let host = ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(ocrPortDraft) ?? 18620
        if choice == "custom" && host.isEmpty {
            ocrPingOk = false
            ocrStatusLabel = "请输入服务地址"
            return
        }
        let effMode: String
        if choice == "builtin" {
            effMode = viewModel.config.ocr.mode == "builtin_cn" ? "builtin_cn" : "builtin"
        } else {
            effMode = "custom"
        }
        ocrStatusLabel = "测试中…"
        ocrPingOk = nil
        Task {
            let res = await OcrClient.ping(
                host: choice == "builtin" ? "" : host,
                port: port,
                mode: effMode
            )
            ocrPingOk = res.ok
            if res.ok {
                let base = res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText
                ocrStatusLabel = effMode == "builtin_cn" ? "真·官方中继 · \(base)" : base
            } else {
                ocrStatusLabel = res.error.isEmpty ? "连接失败" : res.error
            }
        }
    }

    private func saveCustomOcrAction() {
        let cleanHost = ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPort = Int(ocrPortDraft) ?? 18620
        guard !cleanHost.isEmpty else {
            viewModel.showToast("请输入服务地址")
            return
        }
        do {
            let saved = try viewModel.vault.saveOcrConfig(
                host: cleanHost,
                port: cleanPort,
                autoIndex: ocrAutoIndex,
                mode: "custom"
            )
            viewModel.config.ocr = saved
            ocrChoice = saved.mode == "custom" ? "custom" : "builtin"
            ocrStatusLabel = saved.mode == "custom" ? "自定义中继" : "官方中继"
            ocrPingOk = nil
            viewModel.showToast("已保存")
        } catch {
            viewModel.showToast("服务地址无效")
        }
    }

    private func handleVoiceModeSelection(_ next: String) {
        let isCustomSaved = viewModel.config.voice.mode == "custom"
        let isCnSaved = viewModel.config.voice.mode == "builtin_cn"
        if next == "builtin" {
            let now = Date()
            if now.timeIntervalSince(voiceBuiltinLastTapAt) <= 2.5 {
                voiceBuiltinTapCount += 1
            } else {
                voiceBuiltinTapCount = 1
            }
            voiceBuiltinLastTapAt = now
            voiceChoice = "builtin"
            if voiceBuiltinTapCount >= 7 {
                voiceBuiltinTapCount = 0
                if isCnSaved {
                    let portNum = Int(voicePortDraft) ?? 18630
                    if let saved = try? viewModel.vault.saveVoiceConfig(
                        host: voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                        port: portNum,
                        mode: "builtin"
                    ) {
                        viewModel.config.voice = saved
                    }
                    voicePingOk = nil
                    voiceStatusLabel = "官方中继"
                    viewModel.showToast("已切换为官方中继")
                } else {
                    voiceCnPassDraft = ""
                    showVoiceCnPrompt = true
                }
                return
            }
            voicePingOk = nil
            if isCustomSaved {
                let portNum = Int(voicePortDraft) ?? 18630
                if let saved = try? viewModel.vault.saveVoiceConfig(
                    host: voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                    port: portNum,
                    mode: "builtin"
                ) {
                    viewModel.config.voice = saved
                    voiceStatusLabel = "官方中继"
                    viewModel.showToast("已切换为官方中继")
                } else {
                    voiceStatusLabel = "官方中继"
                }
            } else {
                voiceStatusLabel = isCnSaved ? "真·官方中继" : "官方中继"
            }
        } else {
            voiceChoice = next
            voicePingOk = nil
            voiceStatusLabel = (isCustomSaved && !viewModel.config.voice.host.isEmpty) ? "自定义中继" : "未配置"
        }
    }

    private func confirmVoiceCnPasscodeAction() {
        let pass = voiceCnPassDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SyncBridge.verifyCnRelayPasscode(pass) else {
            viewModel.showToast("口令错误")
            return
        }
        let portNum = Int(voicePortDraft) ?? 18630
        if let saved = try? viewModel.vault.saveVoiceConfig(
            host: voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            mode: "builtin_cn"
        ) {
            viewModel.config.voice = saved
            voiceChoice = "builtin"
            voicePingOk = nil
            voiceStatusLabel = "真·官方中继"
            viewModel.showToast("已切换为真·官方中继")
        }
    }

    private func restoreDefaultVoiceAction() {
        let portNum = Int(voicePortDraft) ?? 18630
        if let saved = try? viewModel.vault.saveVoiceConfig(
            host: voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            mode: "builtin"
        ) {
            viewModel.config.voice = saved
            voiceChoice = "builtin"
            voicePingOk = nil
            voiceStatusLabel = "官方中继"
            viewModel.showToast("已切换为官方中继")
        }
    }

    private func pingVoiceAction() {
        let choice = voiceChoice
        let host = voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(voicePortDraft) ?? 18630
        if choice == "custom" && host.isEmpty {
            voicePingOk = false
            voiceStatusLabel = "请输入服务地址"
            return
        }
        let effMode: String
        if choice == "builtin" {
            effMode = viewModel.config.voice.mode == "builtin_cn" ? "builtin_cn" : "builtin"
        } else {
            effMode = "custom"
        }
        let cfg = VoiceConfig(
            mode: effMode,
            host: choice == "builtin" ? "" : host,
            port: port
        )
        voiceStatusLabel = "测试中…"
        voicePingOk = nil
        Task {
            let res = await VoiceClient.ping(config: cfg)
            voicePingOk = res.ok
            if res.ok {
                let base = res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText
                voiceStatusLabel = effMode == "builtin_cn" ? "真·官方中继 · \(base)" : base
            } else {
                voiceStatusLabel = res.error.isEmpty ? "连接失败" : res.error
            }
        }
    }

    private func saveCustomVoiceAction() {
        let cleanHost = voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPort = Int(voicePortDraft) ?? 18630
        guard !cleanHost.isEmpty else {
            viewModel.showToast("请输入服务地址")
            return
        }
        do {
            let saved = try viewModel.vault.saveVoiceConfig(
                host: cleanHost,
                port: cleanPort,
                mode: "custom"
            )
            viewModel.config.voice = saved
            voiceChoice = saved.mode == "custom" ? "custom" : "builtin"
            voiceStatusLabel = saved.mode == "custom" ? "自定义中继" : "官方中继"
            voicePingOk = nil
            viewModel.showToast("已保存")
        } catch {
            viewModel.showToast("服务地址无效")
        }
    }

    private func backupDefaultFilename() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmm"
        return "runnote-\(df.string(from: Date())).rnbak"
    }

    @ViewBuilder
    private func settingsCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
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
