import SwiftUI

@main
public struct RunNoteApp: App {
    @StateObject private var viewModel = AppViewModel()
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some Scene {
        WindowGroup {
            RunNoteThemedRoot(theme: viewModel.config.theme) {
                MainShellView()
                    .environmentObject(viewModel)
                    .onOpenURL { url in
                        if url.pathExtension.lowercased() == "rnbak" {
                            Task { @MainActor in
                                await viewModel.handleImportedBackupURL(url)
                            }
                        }
                    }
            }
        }
        .onChange(of: scenePhase) { newPhase in
            viewModel.handleScenePhaseChange(newPhase)
        }
    }
}
