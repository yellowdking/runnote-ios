import RunNoteCore
import SwiftUI

// MARK: - Shared Spaces Tab inside SyncCenterSheet

public struct SharedSpacesTabView: View {
    public let devices: [SyncBridge.PairedDevice]
    public let autoCreateOnAppear: Bool
    public let onStatusMessage: (String) -> Void
    public let onRefreshAll: () async -> Void

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette

    @State private var showCreateForm: Bool = false
    @State private var newSpaceName: String = ""
    @State private var selectedInviteDeviceIds: Set<String> = []
    @State private var inviteTargetSpace: SharedSpaceRecord?
    @State private var confirmLeaveSpace: SharedSpaceRecord?
    @State private var busy: Bool = false

    public init(
        devices: [SyncBridge.PairedDevice],
        autoCreateOnAppear: Bool = false,
        onStatusMessage: @escaping (String) -> Void,
        onRefreshAll: @escaping () async -> Void
    ) {
        self.devices = devices
        self.autoCreateOnAppear = autoCreateOnAppear
        self.onStatusMessage = onStatusMessage
        self.onRefreshAll = onRefreshAll
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !viewModel.spacesSnapshot.invites.isEmpty {
                Text("空间邀请")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                ForEach(viewModel.spacesSnapshot.invites) { inv in
                    inviteCard(inv)
                }
            }

            HStack {
                Text("共享空间")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showCreateForm.toggle()
                        if showCreateForm {
                            newSpaceName = ""
                            selectedInviteDeviceIds = Set(devices.map(\.deviceId))
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showCreateForm ? "xmark" : "plus")
                            .font(.system(size: 12, weight: .semibold))
                        Text(showCreateForm ? "取消" : "新建空间")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(showCreateForm ? palette.textSecondary : palette.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(showCreateForm ? palette.bgInset : palette.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if showCreateForm {
                createSpaceCard
            }

            if viewModel.spacesSnapshot.spaces.isEmpty && !showCreateForm {
                Text("暂无共享空间")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textMuted)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 18)
            } else {
                ForEach(viewModel.spacesSnapshot.spaces) { sp in
                    spaceCard(sp)
                }
            }
        }
        .onAppear {
            if autoCreateOnAppear {
                showCreateForm = true
                selectedInviteDeviceIds = Set(devices.map(\.deviceId))
            }
        }
        .sheet(item: $inviteTargetSpace) { sp in
            let candidates = devices.filter { sp.members[$0.deviceId.lowercased()]?.status != "active" }
            InvitePeersSheetView(
                space: sp,
                candidates: candidates
            ) { selectedIds in
                Task {
                    busy = true
                    do {
                        let cnt = try await viewModel.syncBridge.sharedSpaces.inviteToSpace(
                            spaceId: sp.id,
                            deviceIds: Array(selectedIds)
                        )
                        await viewModel.refreshSpaces()
                        onStatusMessage(cnt > 0 ? "已发送邀请" : "未发送邀请")
                    } catch {
                        onStatusMessage(error.localizedDescription)
                    }
                    busy = false
                }
            }
            .environment(\.runPalette, palette)
        }
        .confirmationDialog(
            isSpaceOwnedByMe(confirmLeaveSpace) ? "解散共享空间？" : "退出共享空间？",
            isPresented: Binding(
                get: { confirmLeaveSpace != nil },
                set: { if !$0 { confirmLeaveSpace = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let sp = confirmLeaveSpace {
                let owned = isSpaceOwnedByMe(sp)
                Button(owned ? "解散「\(sp.name)」" : "退出「\(sp.name)」", role: .destructive) {
                    confirmLeaveSpace = nil
                    Task {
                        busy = true
                        try? await viewModel.syncBridge.sharedSpaces.leaveSpace(spaceId: sp.id)
                        await viewModel.refreshSpaces()
                        onStatusMessage(owned ? "已解散空间" : "已退出空间")
                        busy = false
                    }
                }
            }
            Button("取消", role: .cancel) { confirmLeaveSpace = nil }
        }
    }

    private func isSpaceOwnedByMe(_ sp: SharedSpaceRecord?) -> Bool {
        guard let sp else { return false }
        let owner = sp.ownerDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let myId = viewModel.spacesSnapshot.localDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return owner.isEmpty || myId.isEmpty || owner == myId
    }

    @ViewBuilder
    private func inviteCard(_ inv: IncomingSpaceInvite) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(inv.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("来自 \(inv.fromLabel)")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textMuted)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        busy = true
                        do {
                            _ = try await viewModel.syncBridge.sharedSpaces.respondSpaceInvite(spaceId: inv.spaceId, accept: true)
                            await viewModel.refreshSpaces()
                            await onRefreshAll()
                            onStatusMessage("已加入「\(inv.name)」")
                        } catch {
                            onStatusMessage(error.localizedDescription)
                        }
                        busy = false
                    }
                } label: {
                    Text("同意")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(palette.accent, in: Capsule())
                }
                .disabled(busy)

                Button {
                    Task {
                        busy = true
                        _ = try? await viewModel.syncBridge.sharedSpaces.respondSpaceInvite(spaceId: inv.spaceId, accept: false)
                        await viewModel.refreshSpaces()
                        onStatusMessage("已拒绝")
                        busy = false
                    }
                } label: {
                    Text("拒绝")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(palette.bgInset, in: Capsule())
                }
                .disabled(busy)
            }
        }
        .padding(14)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.accent.opacity(0.4), lineWidth: 1.2)
        )
    }

    private var createSpaceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("空间名称", text: $newSpaceName)
                .textFieldStyle(.plain)
                .modifier(RunInputBoxModifier())

            if !devices.isEmpty {
                Text("邀请已配对设备")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textSecondary)

                ForEach(devices) { dev in
                    let chosen = selectedInviteDeviceIds.contains(dev.deviceId)
                    Button {
                        if chosen {
                            selectedInviteDeviceIds.remove(dev.deviceId)
                        } else {
                            selectedInviteDeviceIds.insert(dev.deviceId)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16))
                                .foregroundStyle(chosen ? palette.accent : palette.textMuted)
                            Text(dev.label)
                                .font(.system(size: 14))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                let name = newSpaceName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else {
                    onStatusMessage("请输入空间名称")
                    return
                }
                Task {
                    busy = true
                    do {
                        _ = try await viewModel.syncBridge.sharedSpaces.createSpace(
                            name: name,
                            deviceIds: Array(selectedInviteDeviceIds)
                        )
                        newSpaceName = ""
                        showCreateForm = false
                        await viewModel.refreshSpaces()
                        onStatusMessage("已创建空间")
                    } catch {
                        onStatusMessage(error.localizedDescription)
                    }
                    busy = false
                }
            } label: {
                Text(busy ? "创建中…" : "创建")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(palette.accent, in: Capsule())
            }
            .disabled(busy || newSpaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(14)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                .strokeBorder(palette.borderSubtle, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func spaceCard(_ sp: SharedSpaceRecord) -> some View {
        let isOwner = isSpaceOwnedByMe(sp)
        let ownerId = sp.ownerDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ownerLabel: String = {
            if let lbl = devices.first(where: { $0.deviceId.lowercased() == ownerId })?.label, !lbl.isEmpty {
                return lbl
            }
            if let lbl = sp.members[ownerId]?.label, !lbl.isEmpty {
                return lbl
            }
            return "已配对设备"
        }()
        let sortedMembers = sp.members.values.sorted { $0.label < $1.label }
        let inviteable = isOwner ? devices.filter { sp.members[$0.deviceId.lowercased()]?.status != "active" } : []

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.accent)
                Text(sp.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                if isOwner && !inviteable.isEmpty {
                    Button("邀请") {
                        inviteTargetSpace = sp
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.accentSoft, in: Capsule())
                    .buttonStyle(.plain)
                }
                Button(isOwner ? "解散" : "退出") {
                    confirmLeaveSpace = sp
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.danger)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.bgInset, in: Capsule())
                .buttonStyle(.plain)
            }

            if !isOwner {
                Text("由 \(ownerLabel) 创建")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textMuted)
            } else if sortedMembers.isEmpty {
                Text("仅本机")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textMuted)
            } else {
                VStack(spacing: 6) {
                    ForEach(sortedMembers) { m in
                        HStack(spacing: 8) {
                            Text(m.label)
                                .font(.system(size: 13))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                            Text(m.status == "active" ? "已加入" : "待确认")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(m.status == "active" ? palette.accent : palette.textMuted)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(m.status == "active" ? palette.accentSoft : palette.bgInset, in: Capsule())
                            Button {
                                Task {
                                    busy = true
                                    try? await viewModel.syncBridge.sharedSpaces.leaveSpace(spaceId: sp.id, targetDeviceId: m.deviceId)
                                    await viewModel.refreshSpaces()
                                    onStatusMessage("已移除")
                                    busy = false
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.textMuted)
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(.plain)
                            .disabled(busy)
                        }
                    }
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
}

// MARK: - Standalone Invite Peers Sheet (Independent Selection State + Glacial-Jade Styling)

private struct InvitePeersSheetView: View {
    let space: SharedSpaceRecord
    let candidates: [SyncBridge.PairedDevice]
    let onSend: (Set<String>) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette
    @State private var selectedIds: Set<String>

    init(
        space: SharedSpaceRecord,
        candidates: [SyncBridge.PairedDevice],
        onSend: @escaping (Set<String>) -> Void
    ) {
        self.space = space
        self.candidates = candidates
        self.onSend = onSend
        self._selectedIds = State(initialValue: Set(candidates.map(\.deviceId)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    if candidates.isEmpty {
                        Text("暂无可邀请设备")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 36)
                    } else {
                        ForEach(candidates) { dev in
                            let chosen = selectedIds.contains(dev.deviceId)
                            Button {
                                if chosen {
                                    selectedIds.remove(dev.deviceId)
                                } else {
                                    selectedIds.insert(dev.deviceId)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 20))
                                        .foregroundStyle(chosen ? palette.accent : palette.textMuted)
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
                                }
                                .padding(14)
                                .background(
                                    chosen ? palette.accentSoft : palette.bgSurface,
                                    in: RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                                        .strokeBorder(
                                            chosen ? palette.accent.opacity(0.45) : palette.borderSubtle,
                                            lineWidth: 1
                                        )
                                )
                                .contentShape(RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("邀请加入「\(space.name)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        let chosen = selectedIds
                        dismiss()
                        onSend(chosen)
                    }
                    .disabled(selectedIds.isEmpty)
                }
            }
        }
    }
}

// MARK: - Space Picker Sheet (Share Single Note to Space)

public struct SpacePickerSheetView: View {
    public let note: NoteSummary
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    public init(note: NoteSummary) {
        self.note = note
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    if viewModel.spaceNotebooks.isEmpty {
                        Text("暂无共享空间")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                            .padding(.top, 24)
                    } else {
                        ForEach(viewModel.spaceNotebooks) { sp in
                            Button {
                                dismiss()
                                Task { await viewModel.shareNoteToSpace(noteId: note.id, spaceId: sp.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "person.2.fill")
                                        .font(.system(size: 15))
                                        .foregroundStyle(palette.accent)
                                    Text(sp.name)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(palette.textPrimary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.textMuted)
                                }
                                .padding(14)
                                .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                                .overlay(
                                    RoundedRectangle(cornerRadius: RunNoteRadii.card)
                                        .strokeBorder(palette.borderSubtle, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button {
                        dismiss()
                        Task { await viewModel.openSpacesTab(autoCreate: true) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                            Text("新建空间")
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(palette.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                }
                .padding(16)
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("共享到空间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Batch Add Notes to Space Sheet

public struct BatchAddSpaceNotesSheetView: View {
    public let space: Notebook
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var candidates: [NoteSummary] = []
    @State private var selectedIds: Set<String> = []

    public init(space: Notebook) {
        self.space = space
    }

    public var body: some View {
        NavigationStack {
            Group {
                if candidates.isEmpty {
                    VStack(spacing: 8) {
                        Text("暂无可共享的笔记")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textMuted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(candidates) { item in
                        let chosen = selectedIds.contains(item.id)
                        Button {
                            if chosen {
                                selectedIds.remove(item.id)
                            } else {
                                selectedIds.insert(item.id)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18))
                                    .foregroundStyle(chosen ? palette.accent : palette.textMuted)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title.isEmpty ? "无标题" : item.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                    if !item.excerpt.isEmpty {
                                        Text(item.excerpt)
                                            .font(.system(size: 12))
                                            .foregroundStyle(palette.textMuted)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("共享到「\(space.name)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selectedIds.isEmpty ? "确定" : "共享 (\(selectedIds.count))") {
                        let ids = Array(selectedIds)
                        dismiss()
                        Task { await viewModel.batchAddNotesToSpace(spaceId: space.id, noteIds: ids) }
                    }
                    .disabled(selectedIds.isEmpty)
                }
            }
            .onAppear {
                candidates = viewModel.loadCandidateNotesForSpace(spaceId: space.id)
            }
        }
    }
}
