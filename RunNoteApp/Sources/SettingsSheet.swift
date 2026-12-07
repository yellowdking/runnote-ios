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
    @State private var ocrChoice: String = RelayGate.modeBuiltin
    @State private var ocrHostDraft: String = ""
    @State private var ocrPortDraft: String = "18620"
    @State private var ocrAutoIndex: Bool = true
    @State private var ocrStatusLabel: String = RelayGate.statusLabel(mode: RelayGate.modeBuiltin)
    @State private var ocrPingOk: Bool?

    // Voice & Translation state
    @State private var voiceChoice: String = RelayGate.modeBuiltin
    @State private var voiceHostDraft: String = ""
    @State private var voicePortDraft: String = "18630"
    @State private var voiceStatusLabel: String = RelayGate.statusLabel(mode: RelayGate.modeBuiltin)
    @State private var voicePingOk: Bool?

    // Sync Relay state
    @State private var relayStatus: SyncBridge.RelayStatus?
    @State private var relayChoice: String = RelayGate.modeBuiltin
    @State private var deviceLabelDraft: String = SyncBridge.defaultDeviceLabel
    @State private var customRelayUriDraft: String = ""
    @State private var relayPingText: String = ""
    @State private var relayPingOk: Bool?

    // Backup export / import & local snapshots
    @State private var exportDocument: BackupArchiveDocument?
    @State private var showExporter: Bool = false
    @State private var showImporter: Bool = false
    @State private var exportingBackup: Bool = false
    @State private var creatingSnapshot: Bool = false
    @State private var pendingRestoreSnapshot: LocalSnapshotInfo?
    @State private var suppressOcrAutoIndexSave: Bool = false

    public init() {}

    private var isProtected: Bool {
        viewModel.vaultStatus.authMode == "password"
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
                    localSnapshotsCard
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
            .confirmationDialog(
                "恢复此快照？",
                isPresented: Binding(
                    get: { pendingRestoreSnapshot != nil },
                    set: { if !$0 { pendingRestoreSnapshot = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let snap = pendingRestoreSnapshot {
                    Button("恢复", role: .destructive) {
                        let targetId = snap.id
                        pendingRestoreSnapshot = nil
                        dismiss()
                        Task { await viewModel.restoreLocalSnapshotAsync(id: targetId) }
                    }
                }
                Button("取消", role: .cancel) {
                    pendingRestoreSnapshot = nil
                }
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
        settingsCard(title: "文字识别") {
            RelayServiceSectionView(
                selectedChoice: $ocrChoice,
                savedMode: viewModel.config.ocr.mode,
                statusText: ocrStatusLabel,
                pingOk: ocrPingOk,
                hostDraft: $ocrHostDraft,
                portBinding: $ocrPortDraft,
                allowOffline: true,
                hostPlaceholder: "IP 地址或域名",
                portPlaceholder: "18620",
                saveButtonTitle: "保存",
                deployCommandTitle: "部署命令",
                deployCommand: OcrClient.deployCommand,
                onCopyDeployCommand: {
                    UIPasteboard.general.string = OcrClient.deployCommand
                    viewModel.showToast("已复制")
                },
                onHostChanged: { newVal in
                    splitHostPortIfNeeded(newVal)
                },
                onSelectOffline: {
                    selectOfflineOcrAction()
                },
                onSelectBuiltin: {
                    selectBuiltinOcrAction()
                },
                onSelectCustom: {
                    ocrPingOk = nil
                    let saved = viewModel.config.ocr
                    let isCustomSaved = RelayGate.normalizeMode(saved.mode) == RelayGate.modeCustom
                    ocrStatusLabel = (isCustomSaved && !saved.host.isEmpty) ? "自定义中继" : "未配置"
                },
                onResetCnToDefault: {
                    restoreDefaultOcrAction()
                },
                onUnlockCnPasscode: { _ in
                    unlockOcrCnAction()
                },
                onInvalidPasscode: {
                    viewModel.showToast("口令错误")
                },
                onPing: {
                    pingOcrAction()
                },
                onSaveCustom: {
                    saveCustomOcrAction()
                },
                onRestoreDefault: {
                    restoreDefaultOcrAction()
                },
                footerContent: {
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
            )
        }
    }

    private var voiceCard: some View {
        settingsCard(title: "语音与翻译") {
            RelayServiceSectionView(
                selectedChoice: $voiceChoice,
                savedMode: viewModel.config.voice.mode,
                statusText: voiceStatusLabel,
                pingOk: voicePingOk,
                hostDraft: $voiceHostDraft,
                portBinding: $voicePortDraft,
                allowOffline: true,
                hostPlaceholder: "IP 地址或域名",
                portPlaceholder: "18630",
                saveButtonTitle: "保存",
                deployCommandTitle: "部署命令",
                deployCommand: VoiceClient.deployCommand,
                onCopyDeployCommand: {
                    UIPasteboard.general.string = VoiceClient.deployCommand
                    viewModel.showToast("已复制")
                },
                onSelectOffline: {
                    selectOfflineVoiceAction()
                },
                onSelectBuiltin: {
                    selectBuiltinVoiceAction()
                },
                onSelectCustom: {
                    voicePingOk = nil
                    let saved = viewModel.config.voice
                    let isCustomSaved = RelayGate.normalizeMode(saved.mode) == RelayGate.modeCustom
                    voiceStatusLabel = (isCustomSaved && !saved.host.isEmpty) ? "自定义中继" : "未配置"
                },
                onResetCnToDefault: {
                    restoreDefaultVoiceAction()
                },
                onUnlockCnPasscode: { _ in
                    unlockVoiceCnAction()
                },
                onInvalidPasscode: {
                    viewModel.showToast("口令错误")
                },
                onPing: {
                    pingVoiceAction()
                },
                onSaveCustom: {
                    saveCustomVoiceAction()
                },
                onRestoreDefault: {
                    restoreDefaultVoiceAction()
                }
            )
        }
    }

    private var syncRelayCard: some View {
        let savedRelayMode = relayStatus?.mode.rawValue ?? RelayGate.modeBuiltin
        let isCustomSaved = relayStatus?.mode == .custom
        let isCnSaved = relayStatus?.mode == .builtinCn
        let defaultBuiltinLabel = RelayGate.statusLabel(mode: isCnSaved ? RelayGate.modeBuiltinCn : RelayGate.modeBuiltin)
        let computedStatusText = !relayPingText.isEmpty
            ? relayPingText
            : (relayChoice == RelayGate.modeBuiltin ? defaultBuiltinLabel : (isCustomSaved ? "自定义中继" : "未配置"))

        return settingsCard(title: "同步中继") {
            RelayServiceSectionView(
                selectedChoice: $relayChoice,
                savedMode: savedRelayMode,
                statusText: computedStatusText,
                pingOk: relayPingOk,
                hostDraft: $customRelayUriDraft,
                portBinding: nil,
                hostPlaceholder: "粘贴中继链接",
                saveButtonTitle: "保存中继",
                deployCommandTitle: "部署命令",
                deployCommand: SyncBridge.relayDeployCommand,
                onCopyDeployCommand: {
                    UIPasteboard.general.string = SyncBridge.relayDeployCommand
                    viewModel.showToast("已复制")
                },
                onSelectBuiltin: {
                    selectBuiltinSyncRelayAction()
                },
                onSelectCustom: {
                    relayPingText = ""
                    relayPingOk = nil
                },
                onResetCnToDefault: {
                    restoreDefaultSyncRelayAction()
                },
                onUnlockCnPasscode: { pass in
                    unlockSyncCnPasscodeAction(pass)
                },
                onInvalidPasscode: {
                    viewModel.showToast("口令错误")
                },
                onPing: {
                    pingSyncRelayAction()
                },
                onSaveCustom: {
                    saveCustomSyncRelayAction()
                },
                onRestoreDefault: {
                    restoreDefaultSyncRelayAction()
                },
                middleContent: {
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
                }
            )
        }
    }

    private var localSnapshotsCard: some View {
        settingsCard(title: "本地快照") {
            Button {
                guard !creatingSnapshot else { return }
                creatingSnapshot = true
                Task {
                    do {
                        _ = try await viewModel.createLocalSnapshotAsync()
                        viewModel.showToast("已创建快照")
                    } catch {
                        viewModel.showToast(error.localizedDescription)
                    }
                    creatingSnapshot = false
                }
            } label: {
                Text(creatingSnapshot ? "创建中…" : "创建快照")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(palette.accent, in: Capsule())
            }
            .disabled(creatingSnapshot)

            if !viewModel.localSnapshots.isEmpty {
                VStack(spacing: 8) {
                    ForEach(viewModel.localSnapshots) { snap in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(formatSnapshotTime(snap.createdAt))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                Text(OfficeCodec.formatDocSize(snap.sizeBytes))
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textMuted)
                            }
                            Spacer()
                            Button {
                                pendingRestoreSnapshot = snap
                            } label: {
                                Text("恢复")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(palette.bgSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                do {
                                    try viewModel.deleteLocalSnapshot(id: snap.id)
                                    viewModel.showToast("已删除")
                                } catch {
                                    viewModel.showToast(error.localizedDescription)
                                }
                            } label: {
                                Text("删除")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.danger)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(palette.bgSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm))
                    }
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

            HStack(spacing: 10) {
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

                Button {
                    UIPasteboard.general.string = DiagLogger.shared.exportJSON(appVersion: "4.3.0")
                    viewModel.showToast("已复制诊断信息")
                } label: {
                    Text("导出诊断")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    // MARK: - Actions & Helpers

    private func loadInitialStates() {
        viewModel.refreshLocalSnapshots()
        let ocr = viewModel.config.ocr
        let normOcrMode = RelayGate.normalizeMode(ocr.mode)
        if normOcrMode == RelayGate.modeOffline {
            ocrChoice = RelayGate.modeOffline
            ocrPingOk = true
        } else if normOcrMode == RelayGate.modeCustom {
            ocrChoice = RelayGate.modeCustom
            ocrPingOk = nil
        } else {
            ocrChoice = RelayGate.modeBuiltin
            ocrPingOk = nil
        }
        ocrHostDraft = ocr.host
        ocrPortDraft = "\(ocr.port)"
        if ocrAutoIndex != ocr.autoIndex {
            suppressOcrAutoIndexSave = true
            ocrAutoIndex = ocr.autoIndex
        }
        ocrStatusLabel = normOcrMode == RelayGate.modeCustom && ocr.host.isEmpty
            ? "未配置"
            : RelayGate.statusLabel(mode: normOcrMode, customEndpoint: ocr.host)

        let voice = viewModel.config.voice
        let normVoiceMode = RelayGate.normalizeMode(voice.mode)
        if normVoiceMode == RelayGate.modeOffline {
            voiceChoice = RelayGate.modeOffline
            voicePingOk = true
        } else if normVoiceMode == RelayGate.modeCustom {
            voiceChoice = RelayGate.modeCustom
            voicePingOk = nil
        } else {
            voiceChoice = RelayGate.modeBuiltin
            voicePingOk = nil
        }
        voiceHostDraft = voice.host
        voicePortDraft = "\(voice.port)"
        voiceStatusLabel = normVoiceMode == RelayGate.modeCustom && voice.host.isEmpty
            ? "未配置"
            : RelayGate.statusLabel(mode: normVoiceMode, customEndpoint: voice.host)

        Task {
            let st = await viewModel.syncBridge.getRelayStatus()
            relayStatus = st
            relayChoice = st.mode == .custom ? RelayGate.modeCustom : RelayGate.modeBuiltin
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

    // MARK: - OCR Relay Actions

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

    private func selectOfflineOcrAction() {
        let portNum = Int(ocrPortDraft) ?? 18620
        if let saved = try? viewModel.vault.saveOcrConfig(
            host: ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            autoIndex: ocrAutoIndex,
            mode: RelayGate.modeOffline
        ) {
            viewModel.config.ocr = saved
            ocrChoice = RelayGate.modeOffline
            ocrPingOk = true
            ocrStatusLabel = RelayGate.statusLabel(mode: RelayGate.modeOffline)
        }
    }

    private func selectBuiltinOcrAction() {
        ocrPingOk = nil
        let savedMode = RelayGate.normalizeMode(viewModel.config.ocr.mode)
        if savedMode == RelayGate.modeCustom || savedMode == RelayGate.modeOffline {
            restoreDefaultOcrAction()
        } else {
            ocrStatusLabel = RelayGate.statusLabel(mode: savedMode)
        }
    }

    private func unlockOcrCnAction() {
        let portNum = Int(ocrPortDraft) ?? 18620
        if let saved = try? viewModel.vault.saveOcrConfig(
            host: ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            autoIndex: ocrAutoIndex,
            mode: RelayGate.modeBuiltinCn
        ) {
            viewModel.config.ocr = saved
            ocrChoice = RelayGate.modeBuiltin
            ocrPingOk = nil
            ocrStatusLabel = RelayGate.statusLabel(mode: RelayGate.modeBuiltinCn)
            viewModel.showToast("已切换为真·官方中继")
        }
    }

    private func restoreDefaultOcrAction() {
        let portNum = Int(ocrPortDraft) ?? 18620
        if let saved = try? viewModel.vault.saveOcrConfig(
            host: ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            autoIndex: ocrAutoIndex,
            mode: RelayGate.modeBuiltin
        ) {
            viewModel.config.ocr = saved
            ocrChoice = RelayGate.modeBuiltin
            ocrPingOk = nil
            ocrStatusLabel = RelayGate.statusLabel(mode: RelayGate.modeBuiltin)
            viewModel.showToast("已切换为官方中继")
        }
    }

    private func handleOcrAutoIndexChanged(_ nextVal: Bool) {
        if suppressOcrAutoIndexSave {
            suppressOcrAutoIndexSave = false
            return
        }
        let currentMode = RelayGate.normalizeMode(viewModel.config.ocr.mode)
        let effMode: String
        if currentMode == RelayGate.modeOffline {
            effMode = RelayGate.modeOffline
        } else if currentMode == RelayGate.modeCustom && !viewModel.config.ocr.host.isEmpty {
            effMode = RelayGate.modeCustom
        } else if currentMode == RelayGate.modeBuiltinCn {
            effMode = RelayGate.modeBuiltinCn
        } else {
            effMode = RelayGate.modeBuiltin
        }
        let effHost = effMode == RelayGate.modeCustom
            ? viewModel.config.ocr.host
            : ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let effPort = effMode == RelayGate.modeCustom
            ? viewModel.config.ocr.port
            : (Int(ocrPortDraft) ?? 18620)
        if let saved = try? viewModel.vault.saveOcrConfig(
            host: effHost,
            port: effPort,
            autoIndex: nextVal,
            mode: effMode
        ) {
            viewModel.config.ocr = saved
        }
    }

    private func pingOcrAction() {
        let choice = ocrChoice
        let host = ocrHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(ocrPortDraft) ?? 18620
        if choice == RelayGate.modeCustom && host.isEmpty {
            ocrPingOk = false
            ocrStatusLabel = "请输入服务地址"
            return
        }
        let effMode: String
        if choice == RelayGate.modeOffline {
            effMode = RelayGate.modeOffline
        } else if choice == RelayGate.modeBuiltin {
            effMode = RelayGate.normalizeMode(viewModel.config.ocr.mode) == RelayGate.modeBuiltinCn
                ? RelayGate.modeBuiltinCn
                : RelayGate.modeBuiltin
        } else {
            effMode = RelayGate.modeCustom
        }
        ocrStatusLabel = "测试中…"
        ocrPingOk = nil
        Task {
            let res = await OcrClient.ping(
                host: (choice == RelayGate.modeBuiltin || choice == RelayGate.modeOffline) ? "" : host,
                port: port,
                mode: effMode
            )
            ocrPingOk = res.ok
            if res.ok {
                let base = res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText
                ocrStatusLabel = effMode == RelayGate.modeBuiltinCn ? "真·官方中继 · \(base)" : base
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
                mode: RelayGate.modeCustom
            )
            viewModel.config.ocr = saved
            ocrChoice = RelayGate.normalizeMode(saved.mode) == RelayGate.modeCustom ? RelayGate.modeCustom : RelayGate.modeBuiltin
            ocrStatusLabel = RelayGate.statusLabel(mode: saved.mode, customEndpoint: saved.host)
            ocrPingOk = nil
            viewModel.showToast("已保存")
        } catch {
            viewModel.showToast("服务地址无效")
        }
    }

    // MARK: - Voice Relay Actions

    private func selectOfflineVoiceAction() {
        let portNum = Int(voicePortDraft) ?? 18630
        if let saved = try? viewModel.vault.saveVoiceConfig(
            host: voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            mode: RelayGate.modeOffline
        ) {
            viewModel.config.voice = saved
            voiceChoice = RelayGate.modeOffline
            voicePingOk = true
            voiceStatusLabel = RelayGate.statusLabel(mode: RelayGate.modeOffline)
        }
    }

    private func selectBuiltinVoiceAction() {
        voicePingOk = nil
        let savedMode = RelayGate.normalizeMode(viewModel.config.voice.mode)
        if savedMode == RelayGate.modeCustom || savedMode == RelayGate.modeOffline {
            restoreDefaultVoiceAction()
        } else {
            voiceStatusLabel = RelayGate.statusLabel(mode: savedMode)
        }
    }

    private func unlockVoiceCnAction() {
        let portNum = Int(voicePortDraft) ?? 18630
        if let saved = try? viewModel.vault.saveVoiceConfig(
            host: voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            mode: RelayGate.modeBuiltinCn
        ) {
            viewModel.config.voice = saved
            voiceChoice = RelayGate.modeBuiltin
            voicePingOk = nil
            voiceStatusLabel = RelayGate.statusLabel(mode: RelayGate.modeBuiltinCn)
            viewModel.showToast("已切换为真·官方中继")
        }
    }

    private func restoreDefaultVoiceAction() {
        let portNum = Int(voicePortDraft) ?? 18630
        if let saved = try? viewModel.vault.saveVoiceConfig(
            host: voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            port: portNum,
            mode: RelayGate.modeBuiltin
        ) {
            viewModel.config.voice = saved
            voiceChoice = RelayGate.modeBuiltin
            voicePingOk = nil
            voiceStatusLabel = RelayGate.statusLabel(mode: RelayGate.modeBuiltin)
            viewModel.showToast("已切换为官方中继")
        }
    }

    private func pingVoiceAction() {
        let choice = voiceChoice
        let host = voiceHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(voicePortDraft) ?? 18630
        if choice == RelayGate.modeCustom && host.isEmpty {
            voicePingOk = false
            voiceStatusLabel = "请输入服务地址"
            return
        }
        let effMode: String
        if choice == RelayGate.modeOffline {
            effMode = RelayGate.modeOffline
        } else if choice == RelayGate.modeBuiltin {
            effMode = RelayGate.normalizeMode(viewModel.config.voice.mode) == RelayGate.modeBuiltinCn
                ? RelayGate.modeBuiltinCn
                : RelayGate.modeBuiltin
        } else {
            effMode = RelayGate.modeCustom
        }
        let cfg = VoiceConfig(
            mode: effMode,
            host: (choice == RelayGate.modeBuiltin || choice == RelayGate.modeOffline) ? "" : host,
            port: port
        )
        voiceStatusLabel = "测试中…"
        voicePingOk = nil
        Task {
            let res = await VoiceClient.ping(config: cfg)
            voicePingOk = res.ok
            if res.ok {
                let base = res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText
                voiceStatusLabel = effMode == RelayGate.modeBuiltinCn ? "真·官方中继 · \(base)" : base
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
                mode: RelayGate.modeCustom
            )
            viewModel.config.voice = saved
            voiceChoice = RelayGate.normalizeMode(saved.mode) == RelayGate.modeCustom ? RelayGate.modeCustom : RelayGate.modeBuiltin
            voiceStatusLabel = RelayGate.statusLabel(mode: saved.mode, customEndpoint: saved.host)
            voicePingOk = nil
            viewModel.showToast("已保存")
        } catch {
            viewModel.showToast("服务地址无效")
        }
    }

    // MARK: - Sync Relay Actions

    private func selectBuiltinSyncRelayAction() {
        relayPingText = ""
        relayPingOk = nil
        if relayStatus?.mode == .custom {
            restoreDefaultSyncRelayAction()
        }
    }

    private func restoreDefaultSyncRelayAction() {
        Task {
            _ = await viewModel.syncBridge.useDefaultRelay(deviceLabel: deviceLabelDraft)
            relayStatus = await viewModel.syncBridge.getRelayStatus()
            relayChoice = RelayGate.modeBuiltin
            relayPingOk = nil
            relayPingText = ""
            viewModel.showToast("已切换为官方中继")
        }
    }

    private func unlockSyncCnPasscodeAction(_ pass: String) {
        Task {
            let res = await viewModel.syncBridge.useCnBuiltinRelay(passcode: pass, deviceLabel: deviceLabelDraft)
            let st = await viewModel.syncBridge.getRelayStatus()
            relayStatus = st
            relayChoice = st.mode == .custom ? RelayGate.modeCustom : RelayGate.modeBuiltin
            if res.ok || st.mode == .builtinCn {
                relayPingOk = res.ok
                relayPingText = ""
                viewModel.showToast("已切换为真·官方中继")
            } else {
                viewModel.showToast(res.error.isEmpty ? "口令错误" : res.error)
            }
        }
    }

    private func pingSyncRelayAction() {
        let isCustomSaved = relayStatus?.mode == .custom
        Task {
            if relayChoice == RelayGate.modeCustom {
                let draftUri = customRelayUriDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !draftUri.isEmpty {
                    relayPingText = "测试中…"
                    let res = await viewModel.syncBridge.pingRelayDraft(rawUri: draftUri)
                    relayPingOk = res.ok
                    relayPingText = res.ok
                        ? (res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText)
                        : (res.error.isEmpty ? "连接失败" : res.error)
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
                relayPingText = (relayStatus?.mode == .builtinCn && relayChoice == RelayGate.modeBuiltin)
                    ? "真·官方中继 · \(base)"
                    : base
            } else {
                relayPingText = res.error.isEmpty ? "连接失败" : res.error
            }
        }
    }

    private func saveCustomSyncRelayAction() {
        let isCustomSaved = relayStatus?.mode == .custom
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
    }

    private func backupDefaultFilename() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmm"
        return "runnote-\(df.string(from: Date())).rnbak"
    }

    private func formatSnapshotTime(_ iso: String) -> String {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        guard let date = f1.date(from: iso) ?? f2.date(from: iso) else {
            return String(iso.prefix(19))
        }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df.string(from: date)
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
