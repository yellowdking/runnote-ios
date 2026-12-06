import RunNoteCore
import SwiftUI

public struct LockedNoteGateView: View {
    public let note: Note
    public let showBackButton: Bool
    public let onToggleSidebar: (() -> Void)?

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette
    @State private var passcode: String = ""
    @State private var errorText: String = ""
    @State private var busy: Bool = false

    public init(
        note: Note,
        showBackButton: Bool = true,
        onToggleSidebar: (() -> Void)? = nil
    ) {
        self.note = note
        self.showBackButton = showBackButton
        self.onToggleSidebar = onToggleSidebar
    }

    private var biometricSymbolName: String {
        NotePrivacyLockEngine.biometricSymbolName()
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if showBackButton {
                    Button {
                        Task { await viewModel.closeActiveNote() }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                            .frame(width: 34, height: 34)
                    }
                } else if let onToggleSidebar {
                    Button(action: onToggleSidebar) {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .frame(width: 34, height: 34)
                    }
                }

                NoteTypeBadgeView(type: note.type)

                Text(note.title.isEmpty ? "无标题" : note.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.bgApp)

            Divider().overlay(palette.borderSubtle)

            VStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                        .fill(palette.accentSoft)
                        .frame(width: 54, height: 54)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }

                Text("已加锁")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                SecureField("口令", text: $passcode)
                    .textFieldStyle(.plain)
                    .modifier(RunInputBoxModifier())
                    .submitLabel(.go)
                    .onSubmit { submitPasscodeUnlock() }
                    .onChange(of: passcode) { _ in errorText = "" }

                if !errorText.isEmpty {
                    Text(errorText)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.danger)
                }

                Button {
                    submitPasscodeUnlock()
                } label: {
                    Text("解锁")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(palette.accent, in: Capsule())
                }
                .disabled(busy)

                if viewModel.canUseBiometricForNote(note) {
                    Button {
                        triggerBiometricUnlock()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: biometricSymbolName)
                            Text("生物识别解锁")
                        }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.accent)
                    }
                    .disabled(busy)
                    .padding(.top, 2)
                }
            }
            .padding(26)
            .frame(maxWidth: 360)
            .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.modal))
            .overlay(
                RoundedRectangle(cornerRadius: RunNoteRadii.modal)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.bgApp.ignoresSafeArea())
        .navigationBarHidden(true)
        .task(id: note.id) {
            passcode = ""
            errorText = ""
            if viewModel.canUseBiometricForNote(note) {
                _ = await viewModel.unlockActiveNoteWithBiometrics()
            }
        }
    }

    private func submitPasscodeUnlock() {
        guard !busy else { return }
        if passcode.isEmpty {
            errorText = "请输入口令"
            return
        }
        busy = true
        do {
            try viewModel.unlockActiveNoteWithPasscode(passcode)
            passcode = ""
            errorText = ""
        } catch {
            errorText = "口令错误"
        }
        busy = false
    }

    private func triggerBiometricUnlock() {
        guard !busy else { return }
        busy = true
        Task {
            _ = await viewModel.unlockActiveNoteWithBiometrics()
            busy = false
        }
    }
}

public struct NoteLockSetupSheet: View {
    public let noteId: String

    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var loadedNote: Note?
    @State private var currentPasscode: String = ""
    @State private var passcode: String = ""
    @State private var confirmPasscode: String = ""
    @State private var biometricAllowed: Bool = true
    @State private var errorText: String = ""
    @State private var busy: Bool = false

    public init(noteId: String) {
        self.noteId = noteId
    }

    private var hasLock: Bool {
        loadedNote?.noteLock?.enabled == true
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if hasLock && !viewModel.isNoteLockedEffective(noteId) {
                        VStack(spacing: 12) {
                            Button {
                                guard !busy else { return }
                                busy = true
                                Task {
                                    await viewModel.relockNoteNow(noteId: noteId)
                                    busy = false
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("立即锁定")
                                        .font(.system(size: 14, weight: .semibold))
                                }
                                .foregroundStyle(palette.onAccent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(palette.accent, in: Capsule())
                            }
                            .disabled(busy)
                        }
                        .padding(16)
                        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                        .overlay(
                            RoundedRectangle(cornerRadius: RunNoteRadii.card)
                                .strokeBorder(palette.borderSubtle, lineWidth: 1)
                        )
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        if hasLock {
                            SecureField("当前口令", text: $currentPasscode)
                                .textFieldStyle(.plain)
                                .modifier(RunInputBoxModifier())
                                .onChange(of: currentPasscode) { _ in errorText = "" }
                        }

                        SecureField("口令", text: $passcode)
                            .textFieldStyle(.plain)
                            .modifier(RunInputBoxModifier())
                            .onChange(of: passcode) { _ in errorText = "" }

                        SecureField("确认口令", text: $confirmPasscode)
                            .textFieldStyle(.plain)
                            .modifier(RunInputBoxModifier())
                            .onChange(of: confirmPasscode) { _ in errorText = "" }

                        Toggle(isOn: $biometricAllowed) {
                            Text("允许生物识别")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.textPrimary)
                        }
                        .tint(palette.accent)

                        if !errorText.isEmpty {
                            Text(errorText)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.danger)
                        }

                        Button {
                            submitSaveLock()
                        } label: {
                            Text(hasLock ? "修改口令" : "加锁")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.onAccent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(palette.accent, in: Capsule())
                        }
                        .disabled(busy)

                        if hasLock {
                            Button {
                                submitRemoveLock()
                            } label: {
                                Text("移除锁")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(palette.danger)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(palette.bgInset, in: Capsule())
                            }
                            .disabled(busy)
                        }
                    }
                    .padding(16)
                    .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.card)
                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                    )
                }
                .padding(16)
            }
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle(hasLock ? "已加锁" : "加锁")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if let fetched = try? viewModel.vault.getNote(noteId: noteId) {
                    loadedNote = fetched
                    biometricAllowed = fetched.noteLock?.biometricAllowed ?? true
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func submitSaveLock() {
        guard !busy else { return }
        errorText = ""
        if hasLock && currentPasscode.isEmpty {
            errorText = "请输入当前口令"
            return
        }
        guard passcode.count >= NotePrivacyLockEngine.minPasscodeLength else {
            errorText = "口令至少 4 位"
            return
        }
        guard passcode == confirmPasscode else {
            errorText = "两次口令不一致"
            return
        }
        busy = true
        Task {
            do {
                try await viewModel.configureNoteLock(
                    noteId: noteId,
                    passcode: passcode,
                    biometricAllowed: biometricAllowed,
                    currentPasscode: currentPasscode
                )
                busy = false
                dismiss()
            } catch {
                errorText = "口令错误"
                busy = false
            }
        }
    }

    private func submitRemoveLock() {
        guard !busy else { return }
        errorText = ""
        busy = true
        Task {
            if !currentPasscode.isEmpty {
                do {
                    try await viewModel.removeNoteLock(
                        noteId: noteId,
                        passcode: currentPasscode,
                        biometricVerified: false
                    )
                    busy = false
                    dismiss()
                } catch {
                    errorText = "口令错误"
                    busy = false
                }
                return
            }

            if let note = loadedNote,
               note.noteLock?.biometricAllowed == true,
               NotePrivacyLockEngine.canUseBiometrics() {
                let bioOk = await NotePrivacyLockEngine.evaluateBiometrics(reason: "解锁笔记")
                if bioOk {
                    do {
                        try await viewModel.removeNoteLock(
                            noteId: noteId,
                            passcode: "",
                            biometricVerified: true
                        )
                        busy = false
                        dismiss()
                        return
                    } catch {
                        errorText = "口令错误"
                        busy = false
                        return
                    }
                }
            }

            errorText = "请输入当前口令"
            busy = false
        }
    }
}
