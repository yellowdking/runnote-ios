import SwiftUI

@main
public struct RunNoteApp: App {
    @UIApplicationDelegateAdaptor(RunNoteAppDelegate.self) private var appDelegate
    @StateObject private var viewModel = AppViewModel()
    @ObservedObject private var quickActionBridge = QuickActionBridge.shared
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some Scene {
        WindowGroup {
            RunNoteThemedRoot(theme: viewModel.config.theme) {
                MainShellView()
                    .environmentObject(viewModel)
                    .onOpenURL { url in
                        Task { @MainActor in
                            await viewModel.handleIncomingURL(url)
                        }
                    }
                    .onAppear {
                        consumePendingShortcutIfNeeded()
                    }
                    .onChange(of: quickActionBridge.pendingRequest?.id) { _ in
                        consumePendingShortcutIfNeeded()
                    }
            }
        }
        .onChange(of: scenePhase) { newPhase in
            viewModel.handleScenePhaseChange(newPhase)
        }
    }

    private func consumePendingShortcutIfNeeded() {
        guard let request = quickActionBridge.pendingRequest else { return }
        quickActionBridge.pendingRequest = nil
        viewModel.presentQuickCapture(mode: request.mode)
    }
}
