import Foundation
import LocalAuthentication
import RunNoteCore
import Security
import SwiftUI
import UIKit

@MainActor
public final class AppViewModel: ObservableObject {
    public let vault: VaultManager
    public let syncBridge: SyncBridge

    @Published public var isInitializing: Bool = true
    @Published public var initErrorMessage: String?
    @Published public var vaultStatus: VaultStatus
    @Published public var config: AppConfig = AppConfig()

    @Published public var notes: [NoteSummary] = []
    @Published public var activeNote: Note?
    @Published public var selectedNoteId: String?

    @Published public var filterType: String? // nil = all
    @Published public var selectedNotebookId: String?
    @Published public var favoriteOnly: Bool = false
    @Published public var trashedOnly: Bool = false

    @Published public var inboxCount: Int = 0
    @Published public var toastMessage: String?

    // Modal Presentation States
    @Published public var showSearchSheet: Bool = false
    @Published public var showSettingsSheet: Bool = false
    @Published public var showSyncSheet: Bool = false
    @Published public var syncShareNote: NoteSummary?
    @Published public var historyTargetNoteId: String?
    @Published public var shareSheetPayload: ActivityShareItem?

    public var activeEditorFlushHandler: (() async -> Void)?
    private var backgroundedAt: Date?
    private var lastTrashPurgeAt: Date?
    private var toastTask: Task<Void, Never>?

    public init() {
        let v = VaultManager()
        self.vault = v
        self.syncBridge = SyncBridge(vault: v)
        self.vaultStatus = v.status()

        Task {
            await bootstrap()
        }
    }

    public func showToast(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        toastMessage = trimmed
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    // MARK: - Bootstrap & Auth

    public func bootstrap() async {
        isInitializing = true
        initErrorMessage = nil

        let current = vault.status()
        if !current.exists {
            do {
                let st = try vault.initVault(mode: "local", password: "")
                vaultStatus = st
                await enterUnlockedWorkspace()
            } catch {
                initErrorMessage = error.localizedDescription
            }
            isInitializing = false
            return
        }

        if current.unlocked {
            vaultStatus = current
            await enterUnlockedWorkspace()
            isInitializing = false
            return
        }

        if current.authMode == "local" {
            do {
                let st = try vault.unlock(password: "")
                vaultStatus = st
                await enterUnlockedWorkspace()
            } catch {
                initErrorMessage = error.localizedDescription
            }
            isInitializing = false
            return
        }

        vaultStatus = current
        isInitializing = false
    }

    public func unlockWithPassword(_ password: String) async throws {
        let st = try vault.unlock(password: password)
        vaultStatus = st
        await enterUnlockedWorkspace()
        if config.biometricEnabled, let dek = try? vault.exportCurrentDekForBiometrics() {
            BiometricDekStore.save(dek)
        }
    }

    public var canUseBiometricUnlock: Bool {
        guard vaultStatus.authMode == "password", BiometricDekStore.hasStoredDek() else {
            return false
        }
        let ctx = LAContext()
        var err: NSError?
        return ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
    }

    public func unlockWithBiometrics() async {
        guard let dek = BiometricDekStore.load() else { return }
        let ctx = LAContext()
        ctx.localizedCancelTitle = "输入密码"
        do {
            let ok = try await ctx.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: "解锁润记"
            )
            guard ok else { return }
            let st = try vault.unlockWithDek(dek)
            vaultStatus = st
            await enterUnlockedWorkspace()
        } catch {
            // User cancelled or failed; remain on password input
        }
    }

    public func lockVaultNow() async {
        guard vaultStatus.authMode == "password" else {
            showToast("请先开启密码")
            showSettingsSheet = true
            return
        }
        await flushActiveEditorIfNeeded()
        syncBridge.lock()
        if let st = try? vault.lock() {
            vaultStatus = st
        } else {
            vaultStatus = vault.status()
        }
        activeNote = nil
        selectedNoteId = nil
        notes = []
    }

    public func setOrChangePassword(current: String, next: String) throws {
        let st = try vault.setOrChangePassword(currentPassword: current, newPassword: next)
        vaultStatus = st
        config = (try? vault.getConfig()) ?? config
        if config.biometricEnabled, let dek = try? vault.exportCurrentDekForBiometrics() {
            BiometricDekStore.save(dek)
        }
    }

    public func removePassword(current: String) throws {
        let st = try vault.removePassword(currentPassword: current)
        vaultStatus = st
        BiometricDekStore.clear()
        config = (try? vault.saveConfig { cfg in
            cfg.idleLockMin = 0
            cfg.biometricEnabled = false
        }) ?? config
    }

    public func setBiometricEnabled(_ enabled: Bool) {
        guard vaultStatus.authMode == "password" else { return }
        if enabled {
            if let dek = try? vault.exportCurrentDekForBiometrics() {
                BiometricDekStore.save(dek)
                if let updated = try? vault.saveConfig({ $0.biometricEnabled = true }) {
                    config = updated
                }
            }
        } else {
            BiometricDekStore.clear()
            if let updated = try? vault.saveConfig({ $0.biometricEnabled = false }) {
                config = updated
            }
        }
    }

    private func enterUnlockedWorkspace() async {
        if let cfg = try? vault.getConfig() {
            config = cfg
        }
        purgeExpiredTrashIfNeeded(force: true)
        refreshNotes()
        _ = await syncBridge.pruneInactiveDevices(force: false)
        await refreshInboxSilently()
    }

    public func purgeExpiredTrashIfNeeded(force: Bool = false) {
        guard vaultStatus.unlocked else { return }
        let now = Date()
        if !force, let prev = lastTrashPurgeAt, now.timeIntervalSince(prev) < 6 * 3600 {
            return
        }
        lastTrashPurgeAt = now
        let purged = (try? vault.purgeExpiredTrash()) ?? 0
        if purged > 0 {
            if let curId = activeNote?.id, (try? vault.getNote(noteId: curId)) == nil {
                activeNote = nil
                selectedNoteId = nil
            }
            refreshNotes()
        }
    }

    // MARK: - Scene Phase & Background Task Handling

    public func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .background:
            backgroundedAt = Date()
            let bgId = UIApplication.shared.beginBackgroundTask(withName: "RunNoteFlush")
            Task { @MainActor in
                await flushActiveEditorIfNeeded()
                syncBridge.handleSceneDidEnterBackground()
                if bgId != .invalid {
                    UIApplication.shared.endBackgroundTask(bgId)
                }
            }
        case .active:
            let prevBg = backgroundedAt
            backgroundedAt = nil
            guard vaultStatus.unlocked else { return }
            if vaultStatus.authMode == "password",
               config.idleLockMin > 0,
               let prevBg,
               Date().timeIntervalSince(prevBg) >= Double(config.idleLockMin * 60) {
                Task { await lockVaultNow() }
                return
            }
            Task {
                purgeExpiredTrashIfNeeded(force: false)
                let pulled = await syncBridge.handleSceneDidBecomeActive()
                if !pulled.isEmpty {
                    refreshNotes()
                    if let currentId = activeNote?.id, let refreshed = try? vault.getNote(noteId: currentId) {
                        activeNote = refreshed
                    }
                    showToast("已同步 \(pulled.count) 篇笔记")
                }
                await refreshInboxSilently()
            }
        case .inactive:
            Task { await flushActiveEditorIfNeeded() }
        @unknown default:
            break
        }
    }

    public func flushActiveEditorIfNeeded() async {
        if let handler = activeEditorFlushHandler {
            await handler()
        }
    }

    // MARK: - Notes, Notebooks & Filters

    public func refreshNotes() {
        guard vaultStatus.unlocked else { return }
        if let cfg = try? vault.getConfig() {
            config = cfg
        }
        let fetched = (try? vault.listNotes(
            trashed: trashedOnly,
            type: filterType,
            notebookId: trashedOnly ? nil : selectedNotebookId,
            favoriteOnly: trashedOnly ? false : favoriteOnly
        )) ?? []
        notes = fetched
    }

    public func openNote(id: String) async {
        await flushActiveEditorIfNeeded()
        guard let full = try? vault.getNote(noteId: id) else { return }
        activeNote = full
        selectedNoteId = full.id
        _ = try? vault.saveConfig { $0.lastNoteId = full.id }
    }

    public func closeActiveNote() async {
        await flushActiveEditorIfNeeded()
        activeNote = nil
        selectedNoteId = nil
        refreshNotes()
    }

    public func createNewNote(type: String) async {
        await flushActiveEditorIfNeeded()
        let nbId = selectedNotebookId ?? config.notebooks.first?.id
        guard let created = try? vault.createNote(type: type, notebookId: nbId) else {
            showToast("新建失败")
            return
        }
        trashedOnly = false
        refreshNotes()
        activeNote = created
        selectedNoteId = created.id
    }

    @discardableResult
    public func saveNote(_ updated: Note, skipAutoHistory: Bool = false) -> NoteSummary? {
        guard vaultStatus.unlocked else { return nil }
        guard let summary = try? vault.saveNote(updated, skipAutoHistory: skipAutoHistory) else {
            return nil
        }
        if activeNote?.id == updated.id {
            activeNote = (try? vault.getNote(noteId: updated.id)) ?? updated
        }
        refreshNotes()

        if summary.autoPush {
            let noteId = updated.id
            let bgId = UIApplication.shared.beginBackgroundTask(withName: "RunNoteAutoPush")
            Task.detached(priority: .utility) { [syncBridge] in
                _ = await syncBridge.pushNoteToAutoPeers(noteId: noteId)
                await MainActor.run {
                    if bgId != .invalid {
                        UIApplication.shared.endBackgroundTask(bgId)
                    }
                }
            }
        }
        return summary
    }

    public func togglePin(_ summary: NoteSummary) {
        guard var full = try? vault.getNote(noteId: summary.id) else { return }
        full.pinned.toggle()
        _ = saveNote(full, skipAutoHistory: true)
    }

    public func toggleFavorite(_ summary: NoteSummary) {
        guard var full = try? vault.getNote(noteId: summary.id) else { return }
        full.favorite.toggle()
        _ = saveNote(full, skipAutoHistory: true)
    }

    public func duplicateNote(_ summary: NoteSummary) {
        guard let copy = try? vault.duplicateNote(noteId: summary.id) else { return }
        refreshNotes()
        showToast("已创建副本：\(copy.title)")
    }

    public func moveNoteOrder(_ summary: NoteSummary, direction: Int) {
        if let reordered = try? vault.moveNoteOrder(noteId: summary.id, direction: direction) {
            notes = reordered
        }
    }

    public func deleteNote(_ summary: NoteSummary, permanent: Bool) {
        try? vault.deleteNote(noteId: summary.id, permanent: permanent)
        if activeNote?.id == summary.id {
            activeNote = nil
            selectedNoteId = nil
        }
        refreshNotes()
        showToast(permanent ? "已彻底删除" : "已移入废纸篓")
    }

    public func restoreNoteFromTrash(_ summary: NoteSummary) {
        _ = try? vault.restoreNote(noteId: summary.id)
        refreshNotes()
        showToast("已恢复笔记")
    }

    public func emptyTrash() {
        let count = (try? vault.emptyTrash()) ?? 0
        if let active = activeNote, active.trashed {
            activeNote = nil
            selectedNoteId = nil
        }
        refreshNotes()
        if count > 0 {
            showToast("已清空 \(count) 篇笔记")
        }
    }

    public func addNotebook(name: String, color: String = "#4B8B78") {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if (try? vault.addNotebook(name: clean, color: color)) != nil {
            refreshNotes()
        }
    }

    public func renameNotebook(id: String, name: String, color: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if (try? vault.renameNotebook(notebookId: id, name: clean, color: color)) != nil {
            refreshNotes()
        }
    }

    public func deleteNotebook(id: String) {
        if (try? vault.deleteNotebook(notebookId: id)) != nil {
            if selectedNotebookId == id {
                selectedNotebookId = nil
            }
            refreshNotes()
        }
    }

    // MARK: - Sync, History & Backup Helpers

    public func refreshInboxSilently() async {
        guard vaultStatus.unlocked else { return }
        if let items = try? await syncBridge.listInbox() {
            inboxCount = items.count
        }
    }

    public func openSyncSheet(forNote summary: NoteSummary? = nil) async {
        await flushActiveEditorIfNeeded()
        syncShareNote = summary
        showSyncSheet = true
    }

    public func openHistorySheet(forNoteId noteId: String) async {
        await flushActiveEditorIfNeeded()
        historyTargetNoteId = noteId
    }

    public func restoreHistoryVersion(noteId: String, versionId: String) async -> Bool {
        await flushActiveEditorIfNeeded()
        guard let restored = try? vault.restoreNoteVersion(noteId: noteId, versionId: versionId) else {
            showToast("恢复失败")
            return false
        }
        activeNote = restored
        selectedNoteId = restored.id
        refreshNotes()
        if notes.first(where: { $0.id == noteId })?.autoPush == true {
            let bgId = UIApplication.shared.beginBackgroundTask(withName: "RunNoteRestoreAutoPush")
            Task.detached(priority: .utility) { [syncBridge] in
                _ = await syncBridge.pushNoteToAutoPeers(noteId: noteId)
                await MainActor.run {
                    if bgId != .invalid {
                        UIApplication.shared.endBackgroundTask(bgId)
                    }
                }
            }
        }
        showToast("已恢复版本")
        return true
    }

    public func presentMarkdownShare(for note: Note) async {
        await flushActiveEditorIfNeeded()
        let latest = (try? vault.getNote(noteId: note.id)) ?? note
        let md = NoteCodec.exportNoteAsMarkdown(latest)
        let safeTitle = latest.title
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (safeTitle.isEmpty ? "笔记" : safeTitle) + ".md"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try? md.data(using: .utf8)?.write(to: tempURL, options: .atomic)
        shareSheetPayload = ActivityShareItem(items: [tempURL])
    }

    public func handleImportedBackupURL(_ url: URL) async {
        await flushActiveEditorIfNeeded()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let res = try vault.restoreBackup(from: url)
            vaultStatus = res.status
            BiometricDekStore.clear()
            activeNote = nil
            selectedNoteId = nil
            if res.needsUnlock || !res.status.unlocked {
                notes = []
                showToast("已导入备份，请解锁")
            } else {
                await enterUnlockedWorkspace()
                showToast("已恢复备份")
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }
}

// MARK: - Keychain Biometric DEK Store

private enum BiometricDekStore {
    private static let service = "com.yellowdking.runnote.biodek"
    private static let account = "vault_dek"

    static func save(_ data: Data) {
        clear()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    static func hasStoredDek() -> Bool {
        load() != nil
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
