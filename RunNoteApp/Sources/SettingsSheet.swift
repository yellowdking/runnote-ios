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
    @State private var ocrAutoIndex: Bool = true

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
        settingsCard(title: "图片识别") {
            Toggle("自动索引图片", isOn: $ocrAutoIndex)
                .font(.system(size: 14))
                .foregroundStyle(palette.textPrimary)
                .tint(palette.accent)
                .onChange(of: ocrAutoIndex) { nextVal in
                    handleOcrAutoIndexChanged(nextVal)
                }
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
                    UIPasteboard.general.string = DiagLogger.shared.exportJSON(appVersion: "4.5.0")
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
        if ocrAutoIndex != ocr.autoIndex {
            suppressOcrAutoIndexSave = true
            ocrAutoIndex = ocr.autoIndex
        }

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

    // MARK: - OCR Auto-Index Action

    private func handleOcrAutoIndexChanged(_ nextVal: Bool) {
        if suppressOcrAutoIndexSave {
            suppressOcrAutoIndexSave = false
            return
        }
        if let saved = try? viewModel.vault.saveOcrConfig(autoIndex: nextVal) {
            viewModel.config.ocr = saved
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
