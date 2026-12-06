import RunNoteCore
import SwiftUI
import UIKit

@MainActor
private final class SasModalCoordinator: ObservableObject {
    @Published var responderCodeToDisplay: String?
    @Published var showInitiatorSasInput: Bool = false
    @Published var initiatorCodeDraft: String = ""
    @Published var initiatorAttempt: Int = 0

    private var inputContinuation: CheckedContinuation<String, Error>?

    func showResponderCode(_ sas: String) {
        responderCodeToDisplay = sas
    }

    func clearResponderCode() {
        responderCodeToDisplay = nil
    }

    func requestInitiatorInput() async throws -> String {
        initiatorAttempt += 1
        initiatorCodeDraft = ""
        showInitiatorSasInput = true
        return try await withCheckedThrowingContinuation { cont in
            inputContinuation = cont
        }
    }

    func resolveInitiatorInput(code: String?) {
        let trimmed = (code ?? "").filter(\.isNumber)
        if trimmed.count == 6 {
            showInitiatorSasInput = false
            let cont = inputContinuation
            inputContinuation = nil
            cont?.resume(returning: trimmed)
        } else if code == nil {
            showInitiatorSasInput = false
            initiatorAttempt = 0
            let cont = inputContinuation
            inputContinuation = nil
            cont?.resume(throwing: CancellationError())
        }
    }

    func resetSession() {
        responderCodeToDisplay = nil
        showInitiatorSasInput = false
        initiatorCodeDraft = ""
        initiatorAttempt = 0
        if let cont = inputContinuation {
            inputContinuation = nil
            cont.resume(throwing: CancellationError())
        }
    }
}

private struct LiveIncomingPreview: Equatable {
    let title: String
    let noteType: String
}

public struct SyncCenterSheet: View {
    public let initialNote: NoteSummary?
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @StateObject private var sasCoordinator = SasModalCoordinator()

    @State private var relayStatus: SyncBridge.RelayStatus?
    @State private var relayChoice: String = "builtin"
    @State private var deviceLabel: String = SyncBridge.defaultDeviceLabel
    @State private var customUriInput: String = ""
    @State private var pingStatusText: String = "官方中继"
    @State private var pingOk: Bool?
    @State private var relayBuiltinTapCount: Int = 0
    @State private var relayBuiltinLastTapAt: Date = .distantPast
    @State private var showCnRelayPrompt: Bool = false
    @State private var cnRelayPassDraft: String = ""

    @State private var activeTab: String = "recv"
    @State private var devices: [SyncBridge.PairedDevice] = []
    @State private var inboxItems: [SyncBridge.InboxItem] = []

    @State private var activeOffer: SyncBridge.PairOfferInfo?
    @State private var offerIsOneshot: Bool = false
    @State private var incomingLivePreview: LiveIncomingPreview?
    @State private var lastReceivedNote: NoteSummary?
    @State private var smartInputText: String = ""
    @State private var statusHint: String = ""
    @State private var busy: Bool = false
    @State private var showScanner: Bool = false
    @State private var sessionGeneration: UInt64 = 0
    @State private var activeSessionTask: Task<Void, Never>?

    public init(initialNote: NoteSummary? = nil) {
        self.initialNote = initialNote
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    relayHeaderCard

                    if !statusHint.isEmpty {
                        Text(statusHint)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    PillSegmentedControl(
                        options: tabOptions,
                        selectedKey: activeTab
                    ) { activeTab = $0 }

                    if let sas = sasCoordinator.responderCodeToDisplay {
                        responderSasCard(sas)
                    } else if sasCoordinator.showInitiatorSasInput {
                        initiatorSasInputCard
                    } else if let offer = activeOffer {
                        activeOfferCard(offer)
                    }

                    if let live = incomingLivePreview {
                        liveReceivingCard(live)
                    } else if let received = lastReceivedNote, activeTab == "recv" {
                        completedReceiveCard(received)
                    }

                    switch activeTab {
                    case "send":
                        if let note = initialNote {
                            sendNoteSection(note)
                        }
                    case "pair":
                        pairAndDevicesSection
                    default:
                        inboxAndReceiveSection
                    }
                }
                .padding(16)
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle(sheetNavigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        cancelCurrentSession()
                        dismiss()
                    }
                }
            }
            .onAppear {
                activeTab = initialNote != nil ? "send" : "recv"
                Task { await refreshAllAndPing() }
            }
            .onDisappear {
                cancelCurrentSession()
                Task { await viewModel.refreshInboxSilently() }
            }
            .sheet(isPresented: $showScanner) {
                QrScannerView { scanned in
                    smartInputText = scanned
                    submitSmartAccept(scanned)
                }
                .environment(\.runPalette, palette)
            }
        }
    }

    private var tabOptions: [(key: String, label: String)] {
        var list: [(key: String, label: String)] = []
        if initialNote != nil {
            list.append(("send", "发送"))
        }
        let recvTitle = inboxItems.isEmpty ? "接收" : "接收 (\(inboxItems.count))"
        list.append(("recv", recvTitle))
        list.append(("pair", "设备"))
        return list
    }

    private func formatSasDisplay(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        guard digits.count == 6 else { return raw }
        let idx = digits.index(digits.startIndex, offsetBy: 3)
        return "\(digits[..<idx]) \(digits[idx...])"
    }

    private var sheetNavigationTitle: String {
        guard let initialNote else { return "多端同步" }
        let trimmed = initialNote.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "分享" : "分享 · \(trimmed)"
    }

    private func cancelCurrentSession() {
        sessionGeneration &+= 1
        activeSessionTask?.cancel()
        activeSessionTask = nil
        sasCoordinator.resetSession()
        viewModel.syncBridge.cancelActiveRoom()
        activeOffer = nil
        incomingLivePreview = nil
        busy = false
    }

    // MARK: - Subviews

    private var relayHeaderCard: some View {
        let isCustomSaved = relayStatus?.mode == .custom
        let isCnSaved = relayStatus?.mode == .builtinCn
        return VStack(alignment: .leading, spacing: 10) {
            PillSegmentedControl(
                options: [("builtin", "官方默认"), ("custom", "自定义中继")],
                selectedKey: relayChoice
            ) { next in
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
                                _ = await viewModel.syncBridge.useDefaultRelay(deviceLabel: deviceLabel)
                                pingOk = nil
                                pingStatusText = "官方中继"
                                await refreshAll()
                                statusHint = "已切换为官方中继"
                            }
                        } else {
                            cnRelayPassDraft = ""
                            showCnRelayPrompt = true
                        }
                        return
                    }
                    if isCustomSaved {
                        Task {
                            _ = await viewModel.syncBridge.useDefaultRelay(deviceLabel: deviceLabel)
                            pingOk = nil
                            pingStatusText = "官方中继"
                            await refreshAll()
                            statusHint = "已切换为官方中继"
                        }
                    } else {
                        pingOk = nil
                        pingStatusText = isCnSaved ? "真·官方中继" : "官方中继"
                    }
                } else {
                    relayChoice = next
                    pingOk = nil
                    pingStatusText = isCustomSaved ? "自定义中继" : "未配置"
                }
            }
            .alert("口令验证", isPresented: $showCnRelayPrompt) {
                SecureField("输入验证口令", text: $cnRelayPassDraft)
                Button("取消", role: .cancel) {}
                Button("确认") {
                    let pass = cnRelayPassDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        let res = await viewModel.syncBridge.useCnBuiltinRelay(passcode: pass, deviceLabel: deviceLabel)
                        await refreshAll()
                        if res.ok || relayStatus?.mode == .builtinCn {
                            pingOk = res.ok
                            pingStatusText = "真·官方中继"
                            statusHint = "已切换为真·官方中继"
                        } else {
                            statusHint = res.error.isEmpty ? "口令错误" : res.error
                        }
                    }
                }
            }

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(pingOk == nil ? palette.textMuted : (pingOk == true ? palette.success : palette.danger))
                        .frame(width: 8, height: 8)
                    Text(pingStatusText)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Button("测试") {
                    Task { await runPing() }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.accent)
            }

            HStack(spacing: 8) {
                TextField("本机名称", text: $deviceLabel)
                    .textFieldStyle(.plain)
                    .modifier(RunInputBoxModifier())

                Button {
                    let clean = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else {
                        statusHint = "请输入本机名称"
                        return
                    }
                    Task {
                        let saved = await viewModel.syncBridge.setDeviceLabel(clean)
                        deviceLabel = saved
                        relayStatus = await viewModel.syncBridge.getRelayStatus()
                        statusHint = "已保存"
                    }
                } label: {
                    Text("保存")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(palette.accent, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
                .disabled(busy)
            }

            if relayChoice == "custom" {
                TextField("粘贴中继链接", text: $customUriInput)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .modifier(RunInputBoxModifier())

                Button {
                    Task {
                        let uri = customUriInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !uri.isEmpty else {
                            statusHint = "请粘贴中继链接"
                            return
                        }
                        busy = true
                        let res = await viewModel.syncBridge.configureCustomRelay(rawUri: uri, deviceLabel: deviceLabel)
                        busy = false
                        pingOk = res.ok
                        pingStatusText = res.ok ? "已连通 \(res.latencyMs)ms" : (res.error.isEmpty ? "配置失败" : res.error)
                        if res.ok {
                            customUriInput = ""
                            statusHint = "已保存自定义中继"
                        }
                        await refreshAll()
                    }
                } label: {
                    Text("保存中继")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(palette.accent, in: Capsule())
                }
                .disabled(busy)

                DeployCommandGuideBox(
                    title: "自建部署命令",
                    command: SyncBridge.relayDeployCommand
                ) {
                    UIPasteboard.general.string = SyncBridge.relayDeployCommand
                    statusHint = "已复制命令"
                }
            }
        }
        .padding(14)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func responderSasCard(_ sas: String) -> some View {
        VStack(spacing: 12) {
            Text(formatSasDisplay(sas))
                .font(.system(size: 28, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm))

            HStack {
                Text("等待对方输入 6 位码")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                Button("取消") {
                    cancelCurrentSession()
                    statusHint = ""
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.danger)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.accent.opacity(0.45), lineWidth: 1.2)
        )
    }

    private var initiatorSasInputCard: some View {
        let digitsOnly = sasCoordinator.initiatorCodeDraft.filter(\.isNumber)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("输入 6 位码")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button("取消") {
                    cancelCurrentSession()
                    statusHint = ""
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.danger)
            }

            if sasCoordinator.initiatorAttempt > 1 {
                Text("核验码不匹配，请重试")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.danger)
            }

            HStack(spacing: 10) {
                TextField("6 位数字", text: Binding(
                    get: { sasCoordinator.initiatorCodeDraft },
                    set: { next in
                        sasCoordinator.initiatorCodeDraft = String(next.filter(\.isNumber).prefix(6))
                    }
                ))
                .keyboardType(.numberPad)
                .font(.system(size: 18, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .textFieldStyle(.plain)
                .submitLabel(.done)
                .onSubmit {
                    if digitsOnly.count == 6 {
                        sasCoordinator.resolveInitiatorInput(code: digitsOnly)
                    }
                }
                .modifier(RunInputBoxModifier())

                Button {
                    sasCoordinator.resolveInitiatorInput(code: digitsOnly)
                } label: {
                    Text("确定")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(palette.accent, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
                .disabled(digitsOnly.count != 6)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.accent.opacity(0.45), lineWidth: 1.2)
        )
    }

    @ViewBuilder
    private func liveReceivingCard(_ live: LiveIncomingPreview) -> some View {
        HStack(spacing: 10) {
            NoteTypeBadgeView(type: live.noteType)
            Text("正在接收：\(live.title)")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
            Spacer()
            ProgressView()
                .scaleEffect(0.85)
        }
        .padding(14)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func completedReceiveCard(_ note: NoteSummary) -> some View {
        HStack(spacing: 10) {
            NoteTypeBadgeView(type: note.type)
            Text(note.title.isEmpty ? "无标题" : note.title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
            Spacer()
            Button {
                let targetId = note.id
                dismiss()
                Task {
                    await viewModel.openNote(id: targetId)
                }
            } label: {
                Text("打开")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.onAccent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(palette.accent, in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(14)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.accent.opacity(0.35), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func sendNoteSection(_ note: NoteSummary) -> some View {
        let liveNote = viewModel.notes.first(where: { $0.id == note.id }) ?? note
        VStack(alignment: .leading, spacing: 12) {
            if devices.isEmpty {
                VStack(spacing: 10) {
                    Text("尚未配对设备")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textSecondary)
                    Button {
                        showScanner = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "qrcode.viewfinder")
                            Text("扫码配对")
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(palette.accent, in: Capsule())
                    }
                }
                .padding(16)
                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
            } else {
                Text("已配对设备")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                ForEach(devices) { dev in
                    let isAutoPush = liveNote.syncedPeers.first(where: { $0.deviceId == dev.deviceId })?.autoPush ?? false
                    VStack(spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dev.label)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                if !dev.platform.isEmpty {
                                    Text(dev.platform)
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.textMuted)
                                }
                            }
                            Spacer()
                            Button {
                                Task {
                                    busy = true
                                    do {
                                        let res = try await viewModel.syncBridge.sendNote(noteId: note.id, toDeviceId: dev.deviceId)
                                        statusHint = "已发送至 \(res.peerLabel)"
                                        viewModel.refreshNotes()
                                    } catch {
                                        statusHint = error.localizedDescription
                                    }
                                    busy = false
                                }
                            } label: {
                                Text("发送")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.onAccent)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 7)
                                    .background(palette.accent, in: Capsule())
                            }
                            .disabled(busy)
                        }

                        Toggle(isOn: Binding(
                            get: { isAutoPush },
                            set: { nextVal in
                                _ = try? viewModel.vault.setNoteAutoPush(noteId: note.id, peerId: dev.deviceId, enabled: nextVal)
                                viewModel.refreshNotes()
                            }
                        )) {
                            Text("编辑后自动同步")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .tint(palette.accent)
                    }
                    .padding(14)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )
                }
            }

            HStack(spacing: 8) {
                Button {
                    startOneshotOffer(noteId: note.id, mode: 1)
                } label: {
                    Text("单次二维码")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(palette.bgSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                }
                .disabled(busy)

                Button {
                    startOneshotOffer(noteId: note.id, mode: 2)
                } label: {
                    Text("单次配对码")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(palette.bgSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                }
                .disabled(busy)
            }
        }
    }

    private var inboxAndReceiveSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                showScanner = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 17, weight: .semibold))
                    Text("扫码接收或配对")
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(palette.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(palette.accent, in: Capsule())
            }
            .disabled(busy)

            HStack(spacing: 8) {
                TextField("粘贴链接或输入 8 位码", text: $smartInputText)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .modifier(RunInputBoxModifier())

                Button("接收") {
                    submitSmartAccept(smartInputText)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.onAccent)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.accent, in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
                .disabled(busy || smartInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack {
                Text(inboxItems.count >= 2 ? "待接收 \(inboxItems.count) 篇" : "待接收")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button("刷新") {
                    Task { await refreshInboxOnly() }
                }
                .font(.system(size: 13))
                .foregroundStyle(palette.textSecondary)

                if inboxItems.count >= 2 {
                    Button("全部接收") {
                        Task {
                            busy = true
                            if let pulled = try? await viewModel.syncBridge.pullAllInbox() {
                                lastReceivedNote = pulled.first?.summary
                                statusHint = "已接收 \(pulled.count) 篇笔记"
                                let affected = Set(pulled.flatMap { [$0.note.id, $0.conflictCopy?.id].compactMap { $0 } })
                                viewModel.refreshNotes()
                                viewModel.reloadActiveNoteIfAffected(updatedIds: affected)
                                await refreshAll()
                            }
                            busy = false
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
                }
            }
            .padding(.top, 4)

            if inboxItems.isEmpty {
                Text("暂无待接收笔记")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textMuted)
                    .padding(.vertical, 8)
            } else {
                ForEach(inboxItems) { item in
                    HStack(spacing: 10) {
                        NoteTypeBadgeView(type: item.noteType)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title.isEmpty ? "无标题" : item.title)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Text("来自 \(item.senderLabel)")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textMuted)
                                .lineLimit(1)
                        }

                        Spacer()

                        Button {
                            Task {
                                busy = true
                                if let merged = try? await viewModel.syncBridge.pullInboxItem(itemId: item.itemId) {
                                    lastReceivedNote = merged.summary
                                    statusHint = "已接收：\(merged.summary.title)"
                                    let affected = Set([merged.note.id, merged.conflictCopy?.id].compactMap { $0 })
                                    viewModel.refreshNotes()
                                    viewModel.reloadActiveNoteIfAffected(updatedIds: affected)
                                    await refreshAll()
                                }
                                busy = false
                            }
                        } label: {
                            Text("接收")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.onAccent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(palette.accent, in: Capsule())
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .disabled(busy)
                    }
                    .padding(14)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )
                }
            }
        }
    }

    private var pairAndDevicesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                showScanner = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "qrcode.viewfinder")
                    Text("扫码配对")
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(palette.accent, in: Capsule())
            }
            .disabled(busy)

            HStack(spacing: 8) {
                Button {
                    startPairOffer(mode: 1)
                } label: {
                    Text("生成二维码")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(palette.bgSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                }
                .disabled(busy)

                Button {
                    startPairOffer(mode: 2)
                } label: {
                    Text("生成配对码")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(palette.bgSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                }
                .disabled(busy)
            }

            HStack(spacing: 8) {
                TextField("粘贴配对链接或输入 8 位码", text: $smartInputText)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .modifier(RunInputBoxModifier())

                Button("连接") {
                    submitSmartAccept(smartInputText)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.onAccent)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.accent, in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
                .disabled(busy || smartInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !devices.isEmpty {
                Text("已配对设备")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .padding(.top, 4)

                ForEach(devices) { dev in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dev.label)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                            if !dev.platform.isEmpty {
                                Text(dev.platform)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.textMuted)
                            }
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task {
                                try? await viewModel.syncBridge.removeDevice(deviceId: dev.deviceId)
                                await refreshAll()
                            }
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.danger)
                        }
                    }
                    .padding(14)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func activeOfferCard(_ offer: SyncBridge.PairOfferInfo) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text(offerIsOneshot ? "等待对方接收…" : "等待对方加入…")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button("取消") {
                    cancelCurrentSession()
                    statusHint = ""
                }
                .font(.system(size: 13))
                .foregroundStyle(palette.danger)
            }

            if offer.mode == 1 {
                if !offer.qrMatrix.isEmpty {
                    QrMatrixView(matrix: offer.qrMatrix, size: 188)
                }
                Button {
                    UIPasteboard.general.string = offer.pairUri
                    statusHint = "已复制链接"
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.on.doc")
                        Text("复制链接")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.accent)
                }
            } else {
                Text(offer.displayCode)
                    .font(.system(size: 26, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.accent)
                    .padding(.vertical, 8)
                Button {
                    UIPasteboard.general.string = offer.displayCode
                    statusHint = "已复制配对码"
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.on.doc")
                        Text("复制配对码")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.accent)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.accent.opacity(0.45), lineWidth: 1.2)
        )
    }

    // MARK: - Async Operations

    private func refreshAll() async {
        let st = await viewModel.syncBridge.getRelayStatus()
        relayStatus = st
        relayChoice = st.mode == .custom ? "custom" : "builtin"
        deviceLabel = st.deviceLabel
        devices = await viewModel.syncBridge.listDevices()
        await refreshInboxOnly()
    }

    private func refreshInboxOnly() async {
        if let items = try? await viewModel.syncBridge.listInbox() {
            inboxItems = items
            viewModel.inboxCount = items.count
            devices = await viewModel.syncBridge.listDevices(pruneBeforeListing: false)
        }
    }

    private func refreshAllAndPing() async {
        await refreshAll()
        if relayStatus?.configured == true {
            await runPing()
        } else {
            pingOk = nil
            pingStatusText = relayStatus?.statusText ?? "官方中继"
        }
    }

    private func runPing() async {
        if relayChoice == "custom" {
            let draftUri = customUriInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !draftUri.isEmpty {
                pingStatusText = "测试中…"
                let res = await viewModel.syncBridge.pingRelayDraft(rawUri: draftUri)
                pingOk = res.ok
                pingStatusText = res.ok
                    ? (res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText)
                    : (res.error.isEmpty ? "连接失败" : res.error)
                return
            } else if relayStatus?.mode != .custom {
                pingOk = false
                pingStatusText = "请粘贴中继链接"
                return
            }
        }
        pingStatusText = "测试中…"
        let res = await viewModel.syncBridge.ping()
        pingOk = res.ok
        if res.ok {
            let base = res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText
            pingStatusText = (relayStatus?.mode == .builtinCn && relayChoice == "builtin") ? "真·官方中继 · \(base)" : base
        } else {
            pingStatusText = res.error.isEmpty ? "连接失败" : res.error
        }
    }

    private func startPairOffer(mode: Int) {
        activeSessionTask?.cancel()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        sasCoordinator.resetSession()
        busy = true
        offerIsOneshot = false
        incomingLivePreview = nil
        statusHint = ""
        let coordinator = sasCoordinator
        activeSessionTask = Task {
            do {
                let dev = try await viewModel.syncBridge.pairOffer(
                    mode: mode,
                    deviceLabel: deviceLabel,
                    includeRelay: true,
                    onOfferReady: { info in
                        await MainActor.run {
                            guard sessionGeneration == gen else { return }
                            activeOffer = info
                        }
                    },
                    onSasInputRequired: {
                        try await coordinator.requestInitiatorInput()
                    },
                    onSasDisplay: { sas in
                        await MainActor.run {
                            guard sessionGeneration == gen else { return }
                            coordinator.showResponderCode(sas)
                        }
                    }
                )
                guard sessionGeneration == gen else { return }
                activeOffer = nil
                coordinator.resetSession()
                statusHint = "已配对：\(dev.label)"
                await refreshAll()
            } catch {
                guard sessionGeneration == gen else { return }
                activeOffer = nil
                coordinator.resetSession()
                if !(error is CancellationError) {
                    statusHint = error.localizedDescription
                }
            }
            if sessionGeneration == gen {
                busy = false
            }
        }
    }

    private func startOneshotOffer(noteId: String, mode: Int) {
        activeSessionTask?.cancel()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        sasCoordinator.resetSession()
        busy = true
        offerIsOneshot = true
        incomingLivePreview = nil
        statusHint = ""
        let coordinator = sasCoordinator
        activeSessionTask = Task {
            do {
                _ = try await viewModel.syncBridge.sendOneShotOffer(
                    noteId: noteId,
                    mode: mode,
                    includeRelay: true,
                    onOfferReady: { info in
                        await MainActor.run {
                            guard sessionGeneration == gen else { return }
                            activeOffer = info
                        }
                    },
                    onSasInputRequired: {
                        try await coordinator.requestInitiatorInput()
                    }
                )
                guard sessionGeneration == gen else { return }
                activeOffer = nil
                coordinator.resetSession()
                statusHint = "已发送"
            } catch {
                guard sessionGeneration == gen else { return }
                activeOffer = nil
                coordinator.resetSession()
                if !(error is CancellationError) {
                    statusHint = error.localizedDescription
                }
            }
            if sessionGeneration == gen {
                busy = false
            }
        }
    }

    private func submitSmartAccept(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        activeSessionTask?.cancel()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        sasCoordinator.resetSession()
        busy = true
        incomingLivePreview = nil
        lastReceivedNote = nil
        statusHint = "正在连接…"
        let coordinator = sasCoordinator
        activeSessionTask = Task {
            do {
                let outcome = try await viewModel.syncBridge.acceptSmartInput(
                    rawInput: trimmed,
                    deviceLabel: deviceLabel,
                    onSasDisplay: { sas in
                        await MainActor.run {
                            guard sessionGeneration == gen else { return }
                            coordinator.showResponderCode(sas)
                        }
                    },
                    onManifestReady: { title, ntype in
                        await MainActor.run {
                            guard sessionGeneration == gen else { return }
                            coordinator.clearResponderCode()
                            incomingLivePreview = LiveIncomingPreview(title: title, noteType: ntype)
                        }
                    },
                    onStatusHint: { hint in
                        await MainActor.run {
                            guard sessionGeneration == gen else { return }
                            statusHint = hint
                        }
                    }
                )
                guard sessionGeneration == gen else { return }
                coordinator.resetSession()
                incomingLivePreview = nil
                smartInputText = ""
                var affectedIds = Set<String>()
                switch outcome {
                case .paired(let dev, let pulled):
                    if let first = pulled.first?.summary {
                        lastReceivedNote = first
                    }
                    affectedIds = Set(pulled.flatMap { [$0.note.id, $0.conflictCopy?.id].compactMap { $0 } })
                    if !pulled.isEmpty {
                        statusHint = "已配对 \(dev.label)，同步 \(pulled.count) 篇笔记"
                    } else {
                        statusHint = "已配对：\(dev.label)"
                    }
                case .received(let merged):
                    lastReceivedNote = merged.summary
                    affectedIds = Set([merged.note.id, merged.conflictCopy?.id].compactMap { $0 })
                    statusHint = "已接收：\(merged.summary.title)"
                }
                viewModel.refreshNotes()
                viewModel.reloadActiveNoteIfAffected(updatedIds: affectedIds)
                await refreshAll()
            } catch {
                guard sessionGeneration == gen else { return }
                coordinator.resetSession()
                incomingLivePreview = nil
                if !(error is CancellationError) {
                    statusHint = error.localizedDescription
                }
            }
            if sessionGeneration == gen {
                busy = false
            }
        }
    }
}
