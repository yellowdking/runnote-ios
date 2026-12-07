import RunNoteCore
import SwiftUI
import UIKit

@MainActor
final class PrivacyCurtainWindowManager {
    static let shared = PrivacyCurtainWindowManager()
    private var overlayWindow: UIWindow?
    private var hostingController: UIHostingController<PrivacyCurtainView>?

    private func resolveWindowScene() -> UIWindowScene? {
        var fallback: UIWindowScene?
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            if fallback == nil {
                fallback = ws
            }
            if ws.activationState == .foregroundActive || ws.activationState == .foregroundInactive {
                return ws
            }
        }
        return fallback
    }

    func update(visible: Bool, theme: String) {
        let palette = theme == "dark" ? RunNotePalette.inkJadeDark : RunNotePalette.celadonLight
        if visible {
            if overlayWindow == nil, let scene = resolveWindowScene() {
                let win = UIWindow(windowScene: scene)
                win.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1.0)
                win.backgroundColor = UIColor.clear
                let host = UIHostingController(rootView: PrivacyCurtainView(palette: palette))
                host.view.backgroundColor = UIColor.clear
                win.rootViewController = host
                self.hostingController = host
                self.overlayWindow = win
            } else {
                hostingController?.rootView = PrivacyCurtainView(palette: palette)
            }
            overlayWindow?.isUserInteractionEnabled = true
            overlayWindow?.isHidden = false
        } else {
            overlayWindow?.isUserInteractionEnabled = false
            overlayWindow?.isHidden = true
        }
    }
}

struct PrivacyCurtainView: View {
    let palette: RunNotePalette

    var body: some View {
        ZStack {
            palette.bgApp.ignoresSafeArea()
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                        .fill(palette.accentSoft)
                        .frame(width: 54, height: 54)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
                Text("润记")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct IdentifiableNoteId: Identifiable {
    let id: String
}

public struct MainShellView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @StateObject private var ttsPlayer = OfflineTtsPlayer.shared
    @State private var splitVisibility: NavigationSplitViewVisibility = .automatic

    public init() {}

    private var historyBinding: Binding<IdentifiableNoteId?> {
        Binding(
            get: { viewModel.historyTargetNoteId.map { IdentifiableNoteId(id: $0) } },
            set: { viewModel.historyTargetNoteId = $0?.id }
        )
    }

    private var noteLockSetupBinding: Binding<IdentifiableNoteId?> {
        Binding(
            get: { viewModel.noteLockSetupTargetId.map { IdentifiableNoteId(id: $0) } },
            set: { viewModel.noteLockSetupTargetId = $0?.id }
        )
    }

    public var body: some View {
        ZStack(alignment: .top) {
            palette.bgApp.ignoresSafeArea()

            if viewModel.isInitializing {
                Color.clear
            } else if let initErr = viewModel.initErrorMessage {
                InitRetryView(errorMessage: initErr) {
                    Task { await viewModel.bootstrap() }
                }
            } else if !viewModel.vaultStatus.unlocked {
                if viewModel.vaultStatus.corrupt {
                    InitRetryView(errorMessage: "保险库校验异常，请重试或恢复备份") {
                        Task { await viewModel.bootstrap() }
                    }
                } else {
                    UnlockVaultView()
                }
            } else {
                workspaceContent
            }

            if viewModel.isPrivacyCurtainVisible {
                PrivacyCurtainView(palette: palette)
                    .zIndex(200)
                    .allowsHitTesting(true)
            }

            if viewModel.vaultStatus.unlocked && !viewModel.isPrivacyCurtainVisible && ttsPlayer.isActive {
                VStack {
                    Spacer()
                    FloatingReadAloudBar(player: ttsPlayer)
                        .padding(.bottom, 56)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(90)
            }

            if let toast = viewModel.toastMessage {
                Text(toast)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(
                        Capsule()
                            .fill(palette.bgSurface)
                            .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                    )
                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(100)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.toastMessage)
        .sheet(isPresented: $viewModel.showQuickCaptureSheet) {
            QuickCaptureSheetView(
                initialMode: viewModel.quickCaptureLaunchMode,
                launchToken: viewModel.quickCaptureLaunchToken
            )
            .environmentObject(viewModel)
            .environment(\.runPalette, palette)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.showTodoBoardSheet) {
            TodoBoardSheetView()
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.showKnowledgeGraphSheet) {
            KnowledgeGraphSheetView()
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
        }
        .sheet(isPresented: $viewModel.showSearchSheet) {
            SearchSheet()
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
        }
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            SettingsSheet()
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
        }
        .sheet(isPresented: $viewModel.showSyncSheet) {
            SyncCenterSheet(initialNote: viewModel.syncShareNote)
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
        }
        .sheet(item: historyBinding) { item in
            HistorySheet(noteId: item.id)
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
        }
        .sheet(item: noteLockSetupBinding) { item in
            NoteLockSetupSheet(noteId: item.id)
                .environmentObject(viewModel)
                .environment(\.runPalette, palette)
        }
        .sheet(item: $viewModel.shareSheetPayload) { item in
            ActivityShareSheet(items: item.items)
        }
        .onAppear {
            PrivacyCurtainWindowManager.shared.update(
                visible: viewModel.isPrivacyCurtainVisible,
                theme: viewModel.config.theme
            )
        }
        .onChange(of: viewModel.isPrivacyCurtainVisible) { visible in
            PrivacyCurtainWindowManager.shared.update(visible: visible, theme: viewModel.config.theme)
        }
        .onChange(of: viewModel.vaultStatus.unlocked) { unlocked in
            if !unlocked {
                ttsPlayer.stop()
                viewModel.showQuickCaptureSheet = false
                viewModel.showTodoBoardSheet = false
                viewModel.showKnowledgeGraphSheet = false
                viewModel.historyTargetNoteId = nil
                viewModel.noteLockSetupTargetId = nil
                viewModel.showSyncSheet = false
                viewModel.showSearchSheet = false
                viewModel.showSettingsSheet = false
                viewModel.shareSheetPayload = nil
            }
        }
    }

    @ViewBuilder
    private var workspaceContent: some View {
        if horizontalSizeClass == .regular {
            NavigationSplitView(columnVisibility: $splitVisibility) {
                NoteListView(isSplitSidebar: true)
            } detail: {
                if let note = viewModel.activeNote {
                    ActiveEditorContainer(
                        note: note,
                        showBackButton: false,
                        onToggleSidebar: toggleSplitSidebar
                    )
                    .id(note.id)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 32))
                            .foregroundStyle(palette.textMuted)
                        Text("选择或新建笔记")
                            .font(.system(size: 15))
                            .foregroundStyle(palette.textMuted)
                        HStack(spacing: 10) {
                            Button {
                                viewModel.presentQuickCapture(mode: .text)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "bolt.horizontal.circle")
                                        .font(.system(size: 14, weight: .semibold))
                                    Text("速记")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(palette.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task { await viewModel.openTodoBoard() }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "checklist")
                                        .font(.system(size: 14, weight: .semibold))
                                    Text("待办")
                                        .font(.system(size: 13, weight: .semibold))
                                    if viewModel.pendingTodoCount > 0 {
                                        Text(viewModel.pendingTodoCount > 99 ? "99+" : "\(viewModel.pendingTodoCount)")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(palette.onAccent)
                                            .padding(.horizontal, 5)
                                            .frame(minWidth: 16, minHeight: 16)
                                            .background(palette.accent, in: Capsule())
                                    }
                                }
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(palette.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task { await viewModel.openKnowledgeGraph() }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "circle.hexagongrid")
                                        .font(.system(size: 14, weight: .semibold))
                                    Text("图谱")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(palette.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.bgApp)
                }
            }
            .onChange(of: viewModel.activeNote?.id) { nextId in
                guard nextId != nil else { return }
                let bounds = UIScreen.main.bounds
                if bounds.height > bounds.width && splitVisibility == .all {
                    splitVisibility = .automatic
                }
            }
        } else {
            if let note = viewModel.activeNote {
                NavigationStack {
                    ActiveEditorContainer(note: note, showBackButton: true, onToggleSidebar: nil)
                        .id(note.id)
                }
            } else {
                NavigationStack {
                    NoteListView(isSplitSidebar: false)
                }
            }
        }
    }

    private func toggleSplitSidebar() {
        withAnimation(.easeInOut(duration: 0.2)) {
            if splitVisibility == .detailOnly {
                splitVisibility = .all
            } else if splitVisibility == .all || splitVisibility == .doubleColumn {
                splitVisibility = .detailOnly
            } else {
                let bounds = UIScreen.main.bounds
                splitVisibility = (bounds.height > bounds.width) ? .all : .detailOnly
            }
        }
    }
}

private struct ActiveEditorContainer: View {
    let note: Note
    let showBackButton: Bool
    let onToggleSidebar: (() -> Void)?
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        Group {
            if viewModel.isCurrentNoteLocked {
                LockedNoteGateView(
                    note: note,
                    showBackButton: showBackButton,
                    onToggleSidebar: onToggleSidebar
                )
            } else if note.type == "text" {
                TextNoteEditorView(note: note, showBackButton: showBackButton, onToggleSidebar: onToggleSidebar)
            } else if note.type == "voice" {
                VoiceNoteEditorView(note: note, showBackButton: showBackButton, onToggleSidebar: onToggleSidebar)
            } else {
                WebCanvasEditorScreen(note: note, showBackButton: showBackButton, onToggleSidebar: onToggleSidebar)
            }
        }
    }
}

private struct InitRetryView: View {
    let errorMessage: String
    let onRetry: () -> Void
    @Environment(\.runPalette) private var palette

    var body: some View {
        VStack(spacing: 16) {
            Text("润记")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
            Text(errorMessage)
                .font(.system(size: 14))
                .foregroundStyle(palette.danger)
                .multilineTextAlignment(.center)
            Button("重试", action: onRetry)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.onAccent)
                .padding(.horizontal, 28)
                .padding(.vertical, 10)
                .background(palette.accent, in: Capsule())
        }
        .padding(28)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.modal))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.modal)
                .strokeBorder(palette.border, lineWidth: 1)
        )
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct UnlockVaultView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.runPalette) private var palette
    @State private var password: String = ""
    @State private var errorText: String = ""
    @State private var busy: Bool = false

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: RunNoteRadii.card, style: .continuous)
                    .fill(palette.accentSoft)
                    .frame(width: 54, height: 54)
                Image(systemName: "lock.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }

            Text("解锁润记")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(palette.textPrimary)

            SecureField("输入密码", text: $password)
                .textFieldStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: RunNoteRadii.sm)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
                .submitLabel(.go)
                .onSubmit { submitUnlock() }
                .onChange(of: password) { _ in errorText = "" }

            if !errorText.isEmpty {
                Text(errorText)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.danger)
            }

            Button {
                submitUnlock()
            } label: {
                Text("解锁")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(palette.accent, in: Capsule())
            }
            .disabled(busy)

            if viewModel.canUseBiometricUnlock {
                Button {
                    Task { await viewModel.unlockWithBiometrics() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "faceid")
                        Text("面容解锁")
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.accent)
                }
                .padding(.top, 2)
            }
        }
        .padding(26)
        .frame(maxWidth: 380)
        .background(palette.bgSurface, in: RoundedRectangle(cornerRadius: RunNoteRadii.modal))
        .overlay(
            RoundedRectangle(cornerRadius: RunNoteRadii.modal)
                .strokeBorder(palette.border, lineWidth: 1)
        )
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            if viewModel.canUseBiometricUnlock {
                await viewModel.unlockWithBiometrics()
            }
        }
    }

    private func submitUnlock() {
        guard !busy else { return }
        if password.isEmpty {
            errorText = "请输入密码"
            return
        }
        busy = true
        Task {
            do {
                try await viewModel.unlockWithPassword(password)
                password = ""
            } catch {
                errorText = "密码错误"
            }
            busy = false
        }
    }
}
