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
    @Published public var pendingTodoCount: Int = 0
    @Published public var localSnapshots: [LocalSnapshotInfo] = []
    @Published public var toastMessage: String?

    // Modal Presentation States
    @Published public var showQuickCaptureSheet: Bool = false
    @Published public var quickCaptureLaunchMode: QuickCaptureLaunchMode = .text
    @Published public var quickCaptureLaunchToken: UUID = UUID()
    @Published public var showTodoBoardSheet: Bool = false
    @Published public var showKnowledgeGraphSheet: Bool = false
    @Published public var showSearchSheet: Bool = false
    @Published public var showSettingsSheet: Bool = false
    @Published public var showSyncSheet: Bool = false
    @Published public var syncShareNote: NoteSummary?
    @Published public var syncInitialTab: String?
    @Published public var syncAutoCreateSpace: Bool = false
    @Published public var showWebShareSheet: Bool = false
    @Published public var webShareTargetNote: NoteSummary?
    @Published public var spacePickerNote: NoteSummary?
    @Published public var batchAddSpaceTarget: Notebook?
    @Published public var spacesSnapshot: SpacesSnapshot = SpacesSnapshot()
    @Published public var peerLabelMap: [String: String] = [:]
    @Published public var historyTargetNoteId: String?
    @Published public var noteLockSetupTargetId: String?
    @Published public var noteLockStateRevision: UInt64 = 0
    @Published public var shareSheetPayload: ActivityShareItem?
    @Published public var isPrivacyCurtainVisible: Bool = false {
        didSet {
            PrivacyCurtainWindowManager.shared.update(visible: isPrivacyCurtainVisible)
        }
    }

    private var activeEditorFlushToken: UUID?
    private var activeEditorFlushHandler: (() async -> Void)?
    private var bootstrapTask: Task<Void, Never>?
    private var backgroundedUptime: TimeInterval?
    private var lastUserActivityUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var foregroundIdleTask: Task<Void, Never>?
    private var openNoteGeneration: UInt64 = 0
    private var lastTrashPurgeAt: Date?
    private var toastTask: Task<Void, Never>?
    private var todoNotificationSyncTask: Task<Void, Never>?
    private var pendingQuickCaptureMode: QuickCaptureLaunchMode?
    private var spacesObserverTask: Task<Void, Never>?

    public init() {
        let v = VaultManager(appVersion: "4.9.6")
        self.vault = v
        self.syncBridge = SyncBridge(vault: v)
        self.vaultStatus = v.status()
        Self.cleanupTemporaryExports()

        spacesObserverTask = Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .runNoteSharedSpacesDidChange) {
                guard let self, !Task.isCancelled else { break }
                await self.handleSharedSpacesChangedNotification()
            }
        }

        bootstrapTask = Task {
            await bootstrap()
        }
    }

    public func registerEditorFlushHandler(token: UUID, handler: @escaping () async -> Void) {
        activeEditorFlushToken = token
        activeEditorFlushHandler = handler
    }

    public func unregisterEditorFlushHandler(token: UUID) {
        if activeEditorFlushToken == token {
            activeEditorFlushToken = nil
            activeEditorFlushHandler = nil
        }
    }

    public func clearEditorFlushHandler() {
        activeEditorFlushToken = nil
        activeEditorFlushHandler = nil
    }

    public func recordUserActivity() {
        lastUserActivityUptime = ProcessInfo.processInfo.systemUptime
    }

    nonisolated public static var exportsTempDir: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("runnote-exports", isDirectory: true)
    }

    nonisolated public static func cleanupTemporaryExports() {
        let fm = FileManager.default
        let baseTmp = fm.temporaryDirectory
        try? fm.removeItem(at: exportsTempDir)
        try? fm.removeItem(at: baseTmp.appendingPathComponent("runnote_doc_share", isDirectory: true))
        guard let entries = try? fm.contentsOfDirectory(at: baseTmp, includingPropertiesForKeys: nil) else {
            return
        }
        for url in entries {
            let name = url.lastPathComponent
            let shouldSweep = name == "runnote_doc_share"
                || (name.hasPrefix("runnote_") && name.hasSuffix(".gif"))
                || name.hasPrefix("rn_vid_")
                || name.hasPrefix("rn_asr_")
                || name.hasPrefix("probe_")
                || name.hasPrefix("rec_")
            if shouldSweep {
                try? fm.removeItem(at: url)
            }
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
        foregroundIdleTask?.cancel()
        foregroundIdleTask = nil
        await flushActiveEditorIfNeeded()
        performImmediateVaultLock()
    }

    private func performImmediateVaultLock() {
        foregroundIdleTask?.cancel()
        foregroundIdleTask = nil
        backgroundedUptime = nil
        clearEditorFlushHandler()
        syncBridge.lock()
        if let st = try? vault.lock() {
            vaultStatus = st
        } else {
            vaultStatus = vault.status()
        }
        activeNote = nil
        selectedNoteId = nil
        notes = []
        localSnapshots = []
        pendingTodoCount = 0
        showQuickCaptureSheet = false
        showTodoBoardSheet = false
        showKnowledgeGraphSheet = false
        showWebShareSheet = false
        webShareTargetNote = nil
        spacePickerNote = nil
        batchAddSpaceTarget = nil
        spacesSnapshot = SpacesSnapshot()
        peerLabelMap = [:]
        noteLockSetupTargetId = nil
        noteLockStateRevision &+= 1
        shareSheetPayload = nil
        Self.cleanupTemporaryExports()
    }

    public func setOrChangePassword(current: String, next: String) throws {
        let st = try vault.setOrChangePassword(currentPassword: current, newPassword: next)
        vaultStatus = st
        config = (try? vault.getConfig()) ?? config
        if config.biometricEnabled, let dek = try? vault.exportCurrentDekForBiometrics() {
            BiometricDekStore.save(dek)
        }
        recordUserActivity()
        restartForegroundIdleTimer()
        refreshTodoSummaryAndNotifications(promptIfNeeded: false)
    }

    public func removePassword(current: String) throws {
        let st = try vault.removePassword(currentPassword: current)
        vaultStatus = st
        BiometricDekStore.clear()
        config = (try? vault.saveConfig { cfg in
            cfg.idleLockMin = 0
            cfg.biometricEnabled = false
        }) ?? config
        restartForegroundIdleTimer()
        refreshTodoSummaryAndNotifications(promptIfNeeded: false)
    }

    public func updateIdleLockMinutes(_ minutes: Int) {
        if let updated = try? vault.saveConfig({ $0.idleLockMin = minutes }) {
            config = updated
            recordUserActivity()
            restartForegroundIdleTimer()
        }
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
        isPrivacyCurtainVisible = false
        recordUserActivity()
        restartForegroundIdleTimer()
        purgeExpiredTrashIfNeeded(force: true)
        refreshNotes()
        localSnapshots = vault.listLocalSnapshots()
        _ = await syncBridge.pruneInactiveDevices(force: false)
        await refreshSpaces()
        await refreshInboxSilently()
        if let pendingMode = pendingQuickCaptureMode {
            pendingQuickCaptureMode = nil
            presentQuickCapture(mode: pendingMode)
        }
    }

    private func restartForegroundIdleTimer() {
        foregroundIdleTask?.cancel()
        foregroundIdleTask = nil
        guard vaultStatus.unlocked,
              vaultStatus.authMode == "password",
              config.idleLockMin > 0 else {
            return
        }
        let timeoutSec = TimeInterval(config.idleLockMin * 60)
        foregroundIdleTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                guard self.vaultStatus.unlocked,
                      self.vaultStatus.authMode == "password",
                      self.config.idleLockMin > 0 else {
                    break
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - self.lastUserActivityUptime
                let remaining = timeoutSec - elapsed
                if remaining <= 0 {
                    await self.lockVaultNow()
                    break
                }
                let sleepSec = min(max(1.0, remaining), 15.0)
                try? await Task.sleep(nanoseconds: UInt64(sleepSec * 1_000_000_000))
            }
        }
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
            if vaultStatus.unlocked && vaultStatus.authMode == "password" {
                isPrivacyCurtainVisible = true
            }
            backgroundedUptime = ProcessInfo.processInfo.systemUptime
            foregroundIdleTask?.cancel()
            foregroundIdleTask = nil
            let bgToken = BackgroundTaskToken(name: "RunNoteFlush")
            Task { @MainActor in
                await flushActiveEditorIfNeeded()
                syncBridge.handleSceneDidEnterBackground()
                bgToken.end()
            }
        case .active:
            let prevBg = backgroundedUptime
            backgroundedUptime = nil
            guard vaultStatus.unlocked else {
                isPrivacyCurtainVisible = false
                return
            }
            if vaultStatus.authMode == "password",
               config.idleLockMin > 0,
               let prevBg,
               (ProcessInfo.processInfo.systemUptime - prevBg) >= Double(config.idleLockMin * 60) {
                performImmediateVaultLock()
                isPrivacyCurtainVisible = false
                return
            }
            isPrivacyCurtainVisible = false
            recordUserActivity()
            restartForegroundIdleTimer()
            Task {
                purgeExpiredTrashIfNeeded(force: false)
                let pulled = await syncBridge.handleSceneDidBecomeActive()
                if !pulled.isEmpty {
                    refreshNotes()
                    let affected = Set(pulled.flatMap { res in
                        [res.note.id, res.conflictCopy?.id].compactMap { $0 }
                    })
                    reloadActiveNoteIfAffected(updatedIds: affected)
                    showToast("已同步 \(pulled.count) 篇笔记")
                }
                await refreshSpaces()
                await refreshInboxSilently()
            }
        case .inactive:
            if vaultStatus.unlocked && vaultStatus.authMode == "password" {
                isPrivacyCurtainVisible = true
            }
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
        refreshTodoSummaryAndNotifications(promptIfNeeded: false)
    }

    public func reloadActiveNoteIfAffected(updatedIds: Set<String>) {
        guard vaultStatus.unlocked,
              !updatedIds.isEmpty,
              let currentId = activeNote?.id,
              updatedIds.contains(currentId) else {
            return
        }
        guard let refreshed = try? vault.getNote(noteId: currentId) else {
            clearEditorFlushHandler()
            activeNote = nil
            selectedNoteId = nil
            return
        }
        if refreshed.trashed && !trashedOnly {
            clearEditorFlushHandler()
            activeNote = nil
            selectedNoteId = nil
        } else {
            activeNote = refreshed
        }
    }

    public func openNote(id: String) async {
        recordUserActivity()
        openNoteGeneration &+= 1
        let gen = openNoteGeneration
        await flushActiveEditorIfNeeded()
        guard openNoteGeneration == gen, vaultStatus.unlocked else { return }
        guard let full = try? vault.getNote(noteId: id) else { return }
        if vault.isNoteLockedEffective(full.id) {
            clearEditorFlushHandler()
        }
        activeNote = full
        selectedNoteId = full.id
        noteLockStateRevision &+= 1
        _ = try? vault.saveConfig { $0.lastNoteId = full.id }
    }

    public func closeActiveNote() async {
        recordUserActivity()
        openNoteGeneration &+= 1
        await flushActiveEditorIfNeeded()
        activeNote = nil
        selectedNoteId = nil
        refreshNotes()
    }

    public func createNewNote(type: String) async {
        recordUserActivity()
        openNoteGeneration &+= 1
        await flushActiveEditorIfNeeded()
        let inSpace = selectedNotebookId.map { VaultManager.isSpaceId($0) } ?? false
        let nbId = selectedNotebookId ?? localNotebooks.first?.id
        guard var created = try? vault.createNote(type: type, notebookId: nbId) else {
            showToast("新建失败")
            return
        }
        if inSpace {
            let owner = spacesSnapshot.localDeviceId
            if !owner.isEmpty {
                created.spaceOwnerId = owner
                _ = try? vault.saveNote(created, skipAutoHistory: true)
                created = (try? vault.getNote(noteId: created.id)) ?? created
            }
            pushSpaceNoteInBackground(noteId: created.id)
        }
        trashedOnly = false
        refreshNotes()
        activeNote = created
        selectedNoteId = created.id
    }

    @discardableResult
    public func saveNote(_ updated: Note, skipAutoHistory: Bool = false) -> NoteSummary? {
        guard vaultStatus.unlocked else { return nil }
        if isReadOnlySpaceNote(updated) {
            return nil
        }
        recordUserActivity()
        guard let summary = try? vault.saveNote(updated, skipAutoHistory: skipAutoHistory) else {
            return nil
        }
        if activeNote?.id == updated.id {
            activeNote = (try? vault.getNote(noteId: updated.id)) ?? updated
        }
        refreshNotes()

        if VaultManager.isSpaceId(updated.notebookId) && !updated.trashed {
            pushSpaceNoteInBackground(noteId: updated.id)
        } else if summary.autoPush {
            let noteId = updated.id
            let bgToken = BackgroundTaskToken(name: "RunNoteAutoPush")
            Task.detached(priority: .utility) { [syncBridge] in
                _ = await syncBridge.pushNoteToAutoPeers(noteId: noteId)
                await MainActor.run {
                    bgToken.end()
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
        if vault.isNoteLockedEffective(summary.id) {
            showToast("请先解锁")
            return
        }
        guard let copy = try? vault.duplicateNote(noteId: summary.id) else { return }
        refreshNotes()
        showToast("已创建副本：\(copy.title)")
    }

    // MARK: - Per-Note Secondary Privacy Lock

    public var isCurrentNoteLocked: Bool {
        _ = noteLockStateRevision
        guard let note = activeNote else { return false }
        guard vaultStatus.unlocked else { return true }
        return vault.isNoteLockedEffective(note.id)
    }

    public func isNoteLockedEffective(_ noteId: String) -> Bool {
        _ = noteLockStateRevision
        guard vaultStatus.unlocked else { return true }
        return vault.isNoteLockedEffective(noteId)
    }

    public func canUseBiometricForNote(_ note: Note) -> Bool {
        guard let nl = note.noteLock, nl.enabled, nl.biometricAllowed else {
            return false
        }
        return NotePrivacyLockEngine.canUseBiometrics()
    }

    public func openNoteLockSetup(forNoteId noteId: String) async {
        recordUserActivity()
        if activeNote?.id == noteId && !isCurrentNoteLocked {
            await flushActiveEditorIfNeeded()
        }
        noteLockSetupTargetId = noteId
    }

    public func unlockActiveNoteWithPasscode(_ passcode: String) throws {
        recordUserActivity()
        guard let cur = activeNote else { return }
        let unlocked = try vault.unlockNoteWithPasscode(noteId: cur.id, passcode: passcode)
        activeNote = unlocked
        noteLockStateRevision &+= 1
        refreshNotes()
    }

    @discardableResult
    public func unlockActiveNoteWithBiometrics() async -> Bool {
        recordUserActivity()
        guard let cur = activeNote, canUseBiometricForNote(cur) else { return false }
        let ok = await NotePrivacyLockEngine.evaluateBiometrics(reason: "解锁笔记")
        guard ok else { return false }
        guard let unlocked = try? vault.unlockNoteWithBiometrics(noteId: cur.id) else {
            return false
        }
        activeNote = unlocked
        noteLockStateRevision &+= 1
        refreshNotes()
        return true
    }

    public func configureNoteLock(
        noteId: String,
        passcode: String,
        biometricAllowed: Bool,
        currentPasscode: String = ""
    ) async throws {
        recordUserActivity()
        let wasLockedBefore = (try? vault.getNote(noteId: noteId))?.noteLock?.enabled == true
        if activeNote?.id == noteId && !isCurrentNoteLocked {
            await flushActiveEditorIfNeeded()
        }
        _ = try vault.setNoteLock(
            noteId: noteId,
            passcode: passcode,
            biometricAllowed: biometricAllowed,
            currentPasscode: currentPasscode
        )
        if activeNote?.id == noteId, let refreshed = try? vault.getNote(noteId: noteId) {
            activeNote = refreshed
        }
        noteLockStateRevision &+= 1
        refreshNotes()
        autoPushNoteIfConfigured(noteId: noteId)
        showToast(wasLockedBefore ? "已修改口令" : "已加锁")
    }

    public func relockNoteNow(noteId: String) async {
        recordUserActivity()
        if activeNote?.id == noteId && !isCurrentNoteLocked {
            await flushActiveEditorIfNeeded()
            clearEditorFlushHandler()
        }
        _ = try? vault.relockNote(noteId: noteId)
        if activeNote?.id == noteId, let refreshed = try? vault.getNote(noteId: noteId) {
            activeNote = refreshed
        }
        noteLockStateRevision &+= 1
        refreshNotes()
        showToast("已加锁")
    }

    public func removeNoteLock(
        noteId: String,
        passcode: String = "",
        biometricVerified: Bool = false
    ) async throws {
        recordUserActivity()
        if activeNote?.id == noteId && !isCurrentNoteLocked {
            await flushActiveEditorIfNeeded()
        }
        _ = try vault.removeNoteLock(
            noteId: noteId,
            passcode: passcode,
            biometricVerified: biometricVerified
        )
        if activeNote?.id == noteId, let refreshed = try? vault.getNote(noteId: noteId) {
            activeNote = refreshed
        }
        noteLockStateRevision &+= 1
        refreshNotes()
        autoPushNoteIfConfigured(noteId: noteId)
        showToast("已移除锁")
    }

    public func moveNoteOrder(_ summary: NoteSummary, direction: Int) {
        if let reordered = try? vault.moveNoteOrder(noteId: summary.id, direction: direction) {
            notes = reordered
        }
    }

    public func deleteNote(_ summary: NoteSummary, permanent: Bool) {
        recordUserActivity()
        if activeNote?.id == summary.id {
            clearEditorFlushHandler()
            activeNote = nil
            selectedNoteId = nil
        }
        try? vault.deleteNote(noteId: summary.id, permanent: permanent)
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
            clearEditorFlushHandler()
            activeNote = nil
            selectedNoteId = nil
        }
        refreshNotes()
        if count > 0 {
            showToast("已清空 \(count) 篇笔记")
        }
    }

    public func addNotebook(name: String, color: String = "#2E8B8A") {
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
            if let curId = activeNote?.id, activeNote?.notebookId == id,
               let refreshed = try? vault.getNote(noteId: curId) {
                activeNote = refreshed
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
        syncInitialTab = nil
        syncAutoCreateSpace = false
        showSyncSheet = true
    }

    public func openHistorySheet(forNoteId noteId: String) async {
        if vault.isNoteLockedEffective(noteId) {
            showToast("请先解锁")
            return
        }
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
            let bgToken = BackgroundTaskToken(name: "RunNoteRestoreAutoPush")
            Task.detached(priority: .utility) { [syncBridge] in
                _ = await syncBridge.pushNoteToAutoPeers(noteId: noteId)
                await MainActor.run {
                    bgToken.end()
                }
            }
        }
        showToast("已恢复版本")
        return true
    }

    public func presentMarkdownShare(for note: Note) async {
        if vault.isNoteLockedEffective(note.id) {
            showToast("请先解锁")
            return
        }
        await flushActiveEditorIfNeeded()
        let latest = (try? vault.getNote(noteId: note.id)) ?? note
        let md = NoteCodec.exportNoteAsMarkdown(latest)
        let safeTitle = Self.sanitizeExportFilename(latest.title, fallback: "笔记")
        let fileName = "\(safeTitle).md"
        Self.cleanupTemporaryExports()
        try? FileManager.default.createDirectory(at: Self.exportsTempDir, withIntermediateDirectories: true)
        let tempURL = Self.exportsTempDir.appendingPathComponent(fileName)
        try? md.data(using: .utf8)?.write(to: tempURL, options: .atomic)
        shareSheetPayload = ActivityShareItem(items: [tempURL])
    }

    public func presentPdfShare(for note: Note) async {
        recordUserActivity()
        if vault.isNoteLockedEffective(note.id) {
            showToast("请先解锁")
            return
        }
        await flushActiveEditorIfNeeded()
        let v = vault
        let latest = (try? v.getNote(noteId: note.id)) ?? note
        let safeTitle = Self.sanitizeExportFilename(latest.title, fallback: "笔记")
        Self.cleanupTemporaryExports()
        let dir = Self.exportsTempDir
        let exportedURL: URL? = await Task.detached(priority: .userInitiated) {
            guard let pdfBytes = try? PdfAndImageExporter.exportNoteAsPdf(note: latest, vault: v),
                  !pdfBytes.isEmpty else {
                return nil
            }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let tempURL = dir.appendingPathComponent("\(safeTitle).pdf")
            do {
                try pdfBytes.write(to: tempURL, options: .atomic)
                return tempURL
            } catch {
                return nil
            }
        }.value

        if let exportedURL {
            shareSheetPayload = ActivityShareItem(items: [exportedURL])
        } else {
            showToast("导出失败")
        }
    }

    public func presentLongImageShare(for note: Note) async {
        recordUserActivity()
        if vault.isNoteLockedEffective(note.id) {
            showToast("请先解锁")
            return
        }
        await flushActiveEditorIfNeeded()
        let v = vault
        let latest = (try? v.getNote(noteId: note.id)) ?? note
        let safeTitle = Self.sanitizeExportFilename(latest.title, fallback: "笔记")
        Self.cleanupTemporaryExports()
        let dir = Self.exportsTempDir
        let exportedURL: URL? = await Task.detached(priority: .userInitiated) {
            guard let pngBytes = try? PdfAndImageExporter.exportNoteAsLongPng(note: latest, vault: v, widthPx: 1240),
                  !pngBytes.isEmpty else {
                return nil
            }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let tempURL = dir.appendingPathComponent("\(safeTitle).png")
            do {
                try pngBytes.write(to: tempURL, options: .atomic)
                return tempURL
            } catch {
                return nil
            }
        }.value

        if let exportedURL {
            shareSheetPayload = ActivityShareItem(items: [exportedURL])
        } else {
            showToast("导出失败")
        }
    }

    public func presentPdfShare(forSummary summary: NoteSummary) async {
        if vault.isNoteLockedEffective(summary.id) {
            showToast("请先解锁")
            return
        }
        await flushActiveEditorIfNeeded()
        guard let full = try? vault.getNote(noteId: summary.id) else {
            showToast("导出失败")
            return
        }
        await presentPdfShare(for: full)
    }

    public func presentLongImageShare(forSummary summary: NoteSummary) async {
        if vault.isNoteLockedEffective(summary.id) {
            showToast("请先解锁")
            return
        }
        await flushActiveEditorIfNeeded()
        guard let full = try? vault.getNote(noteId: summary.id) else {
            showToast("导出失败")
            return
        }
        await presentLongImageShare(for: full)
    }

    nonisolated public static func sanitizeExportFilename(_ raw: String, fallback: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return fallback
        }
        return cleaned
    }

    public func exportBackupDataAsync() async throws -> Data {
        let v = vault
        return try await Task.detached(priority: .userInitiated) {
            try v.exportBackupData()
        }.value
    }

    // MARK: - Global Quick Capture & URL Routing

    public func presentQuickCapture(mode: QuickCaptureLaunchMode = .text) {
        recordUserActivity()
        guard vaultStatus.unlocked else {
            pendingQuickCaptureMode = mode
            return
        }
        showTodoBoardSheet = false
        showKnowledgeGraphSheet = false
        showSearchSheet = false
        showSettingsSheet = false
        showSyncSheet = false
        historyTargetNoteId = nil
        shareSheetPayload = nil
        quickCaptureLaunchMode = mode
        quickCaptureLaunchToken = UUID()
        showQuickCaptureSheet = true
    }

    public func openTodoBoard() async {
        recordUserActivity()
        guard vaultStatus.unlocked else { return }
        await flushActiveEditorIfNeeded()
        refreshNotes()
        showQuickCaptureSheet = false
        showKnowledgeGraphSheet = false
        showSearchSheet = false
        showSettingsSheet = false
        showSyncSheet = false
        historyTargetNoteId = nil
        shareSheetPayload = nil
        showTodoBoardSheet = true
    }

    public func openKnowledgeGraph() async {
        recordUserActivity()
        guard vaultStatus.unlocked else { return }
        await flushActiveEditorIfNeeded()
        refreshNotes()
        showQuickCaptureSheet = false
        showTodoBoardSheet = false
        showSearchSheet = false
        showSettingsSheet = false
        showSyncSheet = false
        historyTargetNoteId = nil
        shareSheetPayload = nil
        showKnowledgeGraphSheet = true
    }

    public func openOrCreateWikiLink(_ idOrTitle: String) async {
        recordUserActivity()
        guard vaultStatus.unlocked else { return }
        await flushActiveEditorIfNeeded()
        guard let result = try? NoteLinkGraphEngine.resolveOrCreateWikiLink(
            vault: vault,
            idOrTitle: idOrTitle
        ) else {
            showToast("打开失败")
            return
        }
        if trashedOnly {
            trashedOnly = false
        }
        refreshNotes()
        activeNote = result.note
        selectedNoteId = result.note.id
        _ = try? vault.saveConfig { $0.lastNoteId = result.note.id }
        if result.created {
            showToast("已新建笔记")
        }
    }

    public func openNoteFromTodo(id: String) async {
        recordUserActivity()
        if trashedOnly {
            trashedOnly = false
            refreshNotes()
        }
        await openNote(id: id)
    }

    @discardableResult
    public func toggleAggregatedTodo(_ item: AggregatedTodoItem) async -> Bool {
        guard vaultStatus.unlocked else { return false }
        recordUserActivity()
        if activeNote?.id == item.noteId {
            await flushActiveEditorIfNeeded()
        }
        guard let updatedNote = try? TodoAggregator.setTodoChecked(
            vault: vault,
            noteId: item.noteId,
            itemIndex: item.itemIndex,
            checked: !item.checked
        ) else {
            showToast("更新失败")
            return false
        }
        reloadActiveNoteIfAffected(updatedIds: [updatedNote.id])
        refreshNotes()
        autoPushNoteIfConfigured(noteId: updatedNote.id)
        return true
    }

    @discardableResult
    public func updateAggregatedTodoDue(
        _ item: AggregatedTodoItem,
        dueAt: String,
        requestNotificationAuth: Bool
    ) async -> Bool {
        guard vaultStatus.unlocked else { return false }
        recordUserActivity()
        if activeNote?.id == item.noteId {
            await flushActiveEditorIfNeeded()
        }
        guard let updatedNote = try? TodoAggregator.setTodoDue(
            vault: vault,
            noteId: item.noteId,
            itemIndex: item.itemIndex,
            dueAt: dueAt
        ) else {
            showToast("更新失败")
            return false
        }
        reloadActiveNoteIfAffected(updatedIds: [updatedNote.id])
        refreshNotes()
        if requestNotificationAuth {
            let latestTodos = (try? TodoAggregator.listTodos(in: vault)) ?? []
            await TodoNotificationScheduler.sync(
                todos: latestTodos,
                isPasswordProtected: vaultStatus.authMode == "password",
                promptIfNeeded: true
            )
        }
        autoPushNoteIfConfigured(noteId: updatedNote.id)
        return true
    }

    @discardableResult
    public func quickAddAggregatedTodo(
        text: String,
        dueAt: String,
        requestNotificationAuth: Bool
    ) async -> Bool {
        guard vaultStatus.unlocked else { return false }
        recordUserActivity()
        await flushActiveEditorIfNeeded()
        do {
            let savedNote = try TodoAggregator.quickAddTodo(vault: vault, text: text, dueAt: dueAt)
            if trashedOnly {
                trashedOnly = false
            }
            reloadActiveNoteIfAffected(updatedIds: [savedNote.id])
            refreshNotes()
            if requestNotificationAuth {
                let latestTodos = (try? TodoAggregator.listTodos(in: vault)) ?? []
                await TodoNotificationScheduler.sync(
                    todos: latestTodos,
                    isPasswordProtected: vaultStatus.authMode == "password",
                    promptIfNeeded: true
                )
            }
            autoPushNoteIfConfigured(noteId: savedNote.id)
            return true
        } catch {
            showToast(error.localizedDescription)
            return false
        }
    }

    private func refreshTodoSummaryAndNotifications(promptIfNeeded: Bool) {
        guard vaultStatus.unlocked else {
            pendingTodoCount = 0
            return
        }
        let todos = (try? TodoAggregator.listTodos(in: vault)) ?? []
        pendingTodoCount = todos.filter { !$0.checked }.count
        let isProtected = vaultStatus.authMode == "password"
        todoNotificationSyncTask?.cancel()
        todoNotificationSyncTask = Task {
            await TodoNotificationScheduler.sync(
                todos: todos,
                isPasswordProtected: isProtected,
                promptIfNeeded: promptIfNeeded
            )
        }
    }

    public func autoPushNoteIfConfigured(noteId: String) {
        guard notes.first(where: { $0.id == noteId })?.autoPush == true else { return }
        let bgToken = BackgroundTaskToken(name: "RunNoteTodoAutoPush")
        Task.detached(priority: .utility) { [syncBridge] in
            _ = await syncBridge.pushNoteToAutoPeers(noteId: noteId)
            await MainActor.run {
                bgToken.end()
            }
        }
    }

    public func handleIncomingURL(_ url: URL) async {
        if url.pathExtension.lowercased() == "rnbak" {
            await handleImportedBackupURL(url)
            return
        }
        if let mode = QuickCaptureLaunchMode.fromURL(url) {
            presentQuickCapture(mode: mode)
            return
        }
        if url.scheme?.lowercased() == "runnote",
           url.host?.lowercased() == "todo" {
            await openTodoBoard()
            return
        }
        if url.scheme?.lowercased() == "runnote",
           url.host?.lowercased() == "graph" {
            await openKnowledgeGraph()
            return
        }
        if let wikiTarget = extractWikiLinkTargetFromURL(url) {
            await openOrCreateWikiLink(wikiTarget)
            return
        }
        if url.scheme?.lowercased() == "runnote",
           url.host?.lowercased() == "note" {
            let noteId = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            if NoteCodec.isValidSafeId(noteId), vaultStatus.unlocked {
                await openNote(id: noteId)
            }
        }
    }

    @discardableResult
    public func submitQuickCapture(
        text: String,
        imagePayloads: [(data: Data, mime: String)] = [],
        audioPayload: (data: Data, mime: String, durationMs: Int)? = nil,
        appendToDaily: Bool = false
    ) async throws -> NoteDetail {
        recordUserActivity()
        await flushActiveEditorIfNeeded()
        let saved = try QuickCaptureService.submitQuickCapture(
            vault: vault,
            text: text,
            imagePayloads: imagePayloads,
            audioPayload: audioPayload,
            appendToDaily: appendToDaily
        )
        trashedOnly = false
        refreshNotes()
        reloadActiveNoteIfAffected(updatedIds: [saved.id])

        if notes.first(where: { $0.id == saved.id })?.autoPush == true {
            let noteId = saved.id
            let bgToken = BackgroundTaskToken(name: "RunNoteQuickCaptureAutoPush")
            Task.detached(priority: .utility) { [syncBridge] in
                _ = await syncBridge.pushNoteToAutoPeers(noteId: noteId)
                await MainActor.run {
                    bgToken.end()
                }
            }
        }
        showToast("已保存")
        return saved
    }

    public func handleImportedBackupURL(_ url: URL) async {
        if let task = bootstrapTask {
            await task.value
        }
        await flushActiveEditorIfNeeded()
        clearEditorFlushHandler()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let v = vault
        do {
            let res = try await Task.detached(priority: .userInitiated) {
                try v.restoreBackup(from: url)
            }.value
            foregroundIdleTask?.cancel()
            foregroundIdleTask = nil
            backgroundedUptime = nil
            isPrivacyCurtainVisible = false
            vaultStatus = res.status
            BiometricDekStore.clear()
            activeNote = nil
            selectedNoteId = nil
            noteLockSetupTargetId = nil
            noteLockStateRevision &+= 1
            Self.cleanupTemporaryExports()
            if res.needsUnlock || !res.status.unlocked {
                notes = []
                localSnapshots = []
                showToast("已导入备份，请解锁")
            } else {
                await enterUnlockedWorkspace()
                showToast("已恢复备份")
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    // MARK: - Rolling Local Snapshots

    public func refreshLocalSnapshots() {
        guard vaultStatus.unlocked else {
            localSnapshots = []
            return
        }
        localSnapshots = vault.listLocalSnapshots()
    }

    @discardableResult
    public func createLocalSnapshotAsync() async throws -> LocalSnapshotInfo {
        recordUserActivity()
        await flushActiveEditorIfNeeded()
        let v = vault
        let info = try await Task.detached(priority: .userInitiated) {
            try v.createLocalSnapshot()
        }.value
        localSnapshots = vault.listLocalSnapshots()
        return info
    }

    public func restoreLocalSnapshotAsync(id: String) async {
        if let task = bootstrapTask {
            await task.value
        }
        await flushActiveEditorIfNeeded()
        clearEditorFlushHandler()
        let v = vault
        do {
            let res = try await Task.detached(priority: .userInitiated) {
                try v.restoreLocalSnapshot(id: id)
            }.value
            foregroundIdleTask?.cancel()
            foregroundIdleTask = nil
            backgroundedUptime = nil
            isPrivacyCurtainVisible = false
            vaultStatus = res.status
            activeNote = nil
            selectedNoteId = nil
            noteLockSetupTargetId = nil
            noteLockStateRevision &+= 1
            Self.cleanupTemporaryExports()
            if res.needsUnlock || !res.status.unlocked {
                notes = []
                localSnapshots = []
                showToast("已恢复快照，请解锁")
            } else {
                await enterUnlockedWorkspace()
                showToast("已恢复快照")
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func deleteLocalSnapshot(id: String) throws {
        recordUserActivity()
        try vault.deleteLocalSnapshot(id: id)
        localSnapshots = vault.listLocalSnapshots()
    }
}

@MainActor
private final class BackgroundTaskToken {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        self.id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        let cur = id
        id = .invalid
        UIApplication.shared.endBackgroundTask(cur)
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
