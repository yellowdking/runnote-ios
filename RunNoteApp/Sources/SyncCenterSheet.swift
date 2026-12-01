import RunNoteCore
import SwiftUI
import UIKit

@MainActor
private final class SasModalCoordinator: ObservableObject {
    @Published var responderCodeToDisplay: String?
    @Published var showInitiatorSasInput: Bool = false
    @Published var initiatorCodeDraft: String = ""

    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var inputContinuation: CheckedContinuation<String, Error>?

    func requestResponderConfirm(sas: String) async -> Bool {
        responderCodeToDisplay = sas
        return await withCheckedContinuation { cont in
            confirmContinuation = cont
        }
    }

    func resolveResponder(accepted: Bool) {
        responderCodeToDisplay = nil
        confirmContinuation?.resume(returning: accepted)
        confirmContinuation = nil
    }

    func requestInitiatorInput() async throws -> String {
        initiatorCodeDraft = ""
        showInitiatorSasInput = true
        return try await withCheckedThrowingContinuation { cont in
            inputContinuation = cont
        }
    }

    func resolveInitiatorInput(code: String?) {
        showInitiatorSasInput = false
        if let code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            inputContinuation?.resume(returning: code.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            inputContinuation?.resume(throwing: CancellationError())
        }
        inputContinuation = nil
    }

    func cancelAll() {
        resolveResponder(accepted: false)
        resolveInitiatorInput(code: nil)
    }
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
    @State private var pingStatusText: String = "官方默认中继"
    @State private var pingOk: Bool?

    @State private var activeTab: String = "inbox"
    @State private var devices: [SyncBridge.PairedDevice] = []
    @State private var inboxItems: [SyncBridge.InboxItem] = []

    @State private var activeOffer: SyncBridge.PairOfferInfo?
    @State private var offerIsOneshot: Bool = false
    @State private var smartInputText: String = ""
    @State private var statusHint: String = ""
    @State private var busy: Bool = false
    @State private var showScanner: Bool = false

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

                    if let offer = activeOffer {
                        activeOfferCard(offer)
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
            .navigationTitle(initialNote != nil ? "分享 · \(initialNote?.title ?? "")" : "多端同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        sasCoordinator.cancelAll()
                        viewModel.syncBridge.cancelActiveRoom()
                        dismiss()
                    }
                }
            }
            .onAppear {
                activeTab = initialNote != nil ? "send" : "inbox"
                Task { await refreshAllAndPing() }
            }
            .onDisappear {
                sasCoordinator.cancelAll()
                viewModel.syncBridge.cancelActiveRoom()
                Task { await viewModel.refreshInboxSilently() }
            }
            .sheet(isPresented: $showScanner) {
                QrScannerView { scanned in
                    smartInputText = scanned
                    submitSmartAccept(scanned)
                }
                .environment(\.runPalette, palette)
            }
            .alert(
                "配对验证码",
                isPresented: Binding(
                    get: { sasCoordinator.responderCodeToDisplay != nil },
                    set: { if !$0 { sasCoordinator.resolveResponder(accepted: false) } }
                )
            ) {
                Button("对方已输入，完成") {
                    sasCoordinator.resolveResponder(accepted: true)
                }
                Button("取消", role: .cancel) {
                    sasCoordinator.resolveResponder(accepted: false)
                }
            } message: {
                Text("请在对方设备输入验证码：\n\(sasCoordinator.responderCodeToDisplay ?? "")")
            }
            .alert("输入验证码", isPresented: $sasCoordinator.showInitiatorSasInput) {
                TextField("6 位数字验证码", text: $sasCoordinator.initiatorCodeDraft)
                    .keyboardType(.numberPad)
                Button("确认") {
                    sasCoordinator.resolveInitiatorInput(code: sasCoordinator.initiatorCodeDraft)
                }
                Button("取消", role: .cancel) {
                    sasCoordinator.resolveInitiatorInput(code: nil)
                }
            } message: {
                Text("请输入对方屏幕显示的 6 位验证码")
            }
        }
    }

    private var tabOptions: [(key: String, label: String)] {
        var list: [(key: String, label: String)] = []
        if initialNote != nil {
            list.append(("send", "发送"))
        }
        let inboxTitle = inboxItems.isEmpty ? "收件箱" : "收件箱 (\(inboxItems.count))"
        list.append(("inbox", inboxTitle))
        list.append(("pair", "设备与配对"))
        return list
    }

    // MARK: - Subviews

    private var relayHeaderCard: some View {
        let isCustomSaved = relayStatus?.mode == .custom
        return VStack(alignment: .leading, spacing: 10) {
            PillSegmentedControl(
                options: [("builtin", "官方默认"), ("custom", "自定义中继")],
                selectedKey: relayChoice
            ) { next in
                relayChoice = next
                if next == "builtin" && isCustomSaved {
                    Task {
                        let res = await viewModel.syncBridge.useDefaultRelay(deviceLabel: deviceLabel)
                        pingOk = res.ok
                        pingStatusText = res.ok ? "已连通 \(res.latencyMs)ms" : "官方默认中继"
                        await refreshAll()
                        statusHint = "已切换为官方默认中继"
                    }
                }
            }

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(pingOk == false ? palette.danger : palette.success)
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

            if relayChoice == "custom" {
                TextField("本机名称", text: $deviceLabel)
                    .textFieldStyle(.plain)
                    .modifier(RunInputBoxModifier())

                TextField("粘贴 synctool://relay?... 中继链接", text: $customUriInput)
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
                    title: "自建中转部署命令（Docker，放行 TCP 54843）",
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
    private func sendNoteSection(_ note: NoteSummary) -> some View {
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
                            Text("扫码配对电脑或手机")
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
                    let isAutoPush = note.syncedPeers.first(where: { $0.deviceId == dev.deviceId })?.autoPush ?? false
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
            // Prominent Scan QR Button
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

                Button("确认") {
                    submitSmartAccept(smartInputText)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.onAccent)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.accent, in: Capsule())
                .disabled(busy || smartInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack {
                Text("收件箱")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button("刷新") {
                    Task { await refreshInboxOnly() }
                }
                .font(.system(size: 13))
                .foregroundStyle(palette.textSecondary)

                if !inboxItems.isEmpty {
                    Button("全部接收") {
                        Task {
                            busy = true
                            if let pulled = try? await viewModel.syncBridge.pullAllInbox() {
                                statusHint = "已接收 \(pulled.count) 篇笔记"
                                viewModel.refreshNotes()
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
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title.isEmpty ? "无标题" : item.title)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Text("来自 \(item.senderLabel)")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textMuted)
                        }
                        Spacer()
                        Button {
                            Task {
                                busy = true
                                if let merged = try? await viewModel.syncBridge.pullInboxItem(itemId: item.itemId) {
                                    statusHint = "已接收：\(merged.summary.title)"
                                    viewModel.refreshNotes()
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
                    Text("扫描对方二维码")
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
                    Text("生成配对码（连电脑）")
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

                Button("加入") {
                    submitSmartAccept(smartInputText)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.onAccent)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.accent, in: Capsule())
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
                    viewModel.syncBridge.cancelActiveRoom()
                    activeOffer = nil
                    busy = false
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
                        Text("复制完整链接")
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
        }
    }

    private func refreshAllAndPing() async {
        await refreshAll()
        await runPing()
    }

    private func runPing() async {
        pingStatusText = "测试中…"
        let res = await viewModel.syncBridge.ping()
        pingOk = res.ok
        pingStatusText = res.ok
            ? (res.statusText.isEmpty ? "已连通 \(res.latencyMs)ms" : res.statusText)
            : (res.error.isEmpty ? "连接失败" : res.error)
    }

    private func startPairOffer(mode: Int) {
        busy = true
        offerIsOneshot = false
        statusHint = ""
        let coordinator = sasCoordinator
        Task {
            do {
                let dev = try await viewModel.syncBridge.pairOffer(
                    mode: mode,
                    deviceLabel: deviceLabel,
                    includeRelay: true,
                    onOfferReady: { info in
                        await MainActor.run { activeOffer = info }
                    },
                    onSasInputRequired: {
                        try await coordinator.requestInitiatorInput()
                    },
                    onSasConfirmRequired: { sas in
                        await coordinator.requestResponderConfirm(sas: sas)
                    }
                )
                activeOffer = nil
                statusHint = "已配对：\(dev.label)"
                await refreshAll()
            } catch {
                activeOffer = nil
                if !(error is CancellationError) {
                    statusHint = error.localizedDescription
                }
            }
            busy = false
        }
    }

    private func startOneshotOffer(noteId: String, mode: Int) {
        busy = true
        offerIsOneshot = true
        statusHint = ""
        let coordinator = sasCoordinator
        Task {
            do {
                _ = try await viewModel.syncBridge.sendOneShotOffer(
                    noteId: noteId,
                    mode: mode,
                    includeRelay: true,
                    onOfferReady: { info in
                        await MainActor.run { activeOffer = info }
                    },
                    onSasInputRequired: {
                        try await coordinator.requestInitiatorInput()
                    }
                )
                activeOffer = nil
                statusHint = "已发送"
            } catch {
                activeOffer = nil
                if !(error is CancellationError) {
                    statusHint = error.localizedDescription
                }
            }
            busy = false
        }
    }

    private func submitSmartAccept(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busy = true
        statusHint = "正在连接…"
        let coordinator = sasCoordinator
        Task {
            do {
                let outcome = try await viewModel.syncBridge.acceptSmartInput(
                    rawInput: trimmed,
                    deviceLabel: deviceLabel,
                    onSasConfirmRequired: { sas in
                        await coordinator.requestResponderConfirm(sas: sas)
                    },
                    onStatusHint: { hint in
                        await MainActor.run { statusHint = hint }
                    }
                )
                smartInputText = ""
                switch outcome {
                case .paired(let dev, let pulled):
                    if !pulled.isEmpty {
                        statusHint = "已配对 \(dev.label)，同步 \(pulled.count) 篇笔记"
                    } else {
                        statusHint = "已配对：\(dev.label)"
                    }
                case .received(let merged):
                    statusHint = "已接收：\(merged.summary.title)"
                }
                viewModel.refreshNotes()
                await refreshAll()
            } catch {
                if !(error is CancellationError) {
                    statusHint = error.localizedDescription
                }
            }
            busy = false
        }
    }
}
