import Foundation
import RunNoteCore
import SwiftUI

extension AppViewModel {
    // MARK: - Shared Spaces & Web Share State Helpers

    public var localNotebooks: [Notebook] {
        config.notebooks.filter { !VaultManager.isSpaceId($0.id) }
    }

    public var spaceNotebooks: [Notebook] {
        config.notebooks.filter { VaultManager.isSpaceId($0.id) }
    }

    public var activeSpaceNotebook: Notebook? {
        guard !trashedOnly, let sel = selectedNotebookId, VaultManager.isSpaceId(sel) else { return nil }
        return spaceNotebooks.first { $0.id.lowercased() == sel.lowercased() }
    }

    public var pendingSyncBadgeCount: Int {
        inboxCount + spacesSnapshot.invites.count
    }

    public func isReadOnlySpaceNote(_ note: Note) -> Bool {
        guard !note.trashed, VaultManager.isSpaceId(note.notebookId) else { return false }
        let owner = note.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let myId = spacesSnapshot.localDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !owner.isEmpty && !myId.isEmpty && owner != myId
    }

    public func isReadOnlySpaceNote(_ summary: NoteSummary) -> Bool {
        guard !summary.trashed, VaultManager.isSpaceId(summary.notebookId) else { return false }
        let owner = summary.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let myId = spacesSnapshot.localDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !owner.isEmpty && !myId.isEmpty && owner != myId
    }

    public func spaceOwnerBadge(for summary: NoteSummary) -> String? {
        guard !summary.trashed, VaultManager.isSpaceId(summary.notebookId) else { return nil }
        let owner = summary.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let myId = spacesSnapshot.localDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if owner.isEmpty || myId.isEmpty || owner == myId {
            return "我共享"
        }
        if let label = peerLabelMap[owner], !label.isEmpty {
            return "来自 \(label)"
        }
        return "只读"
    }

    public func spaceOwnerBannerText(for note: Note) -> String {
        let owner = note.spaceOwnerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let myId = spacesSnapshot.localDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if owner.isEmpty || myId.isEmpty || owner == myId {
            return "我共享"
        }
        if let label = peerLabelMap[owner], !label.isEmpty {
            return "来自 \(label) · 只读"
        }
        return "只读"
    }

    public func refreshSpaces() async {
        guard vaultStatus.unlocked else {
            spacesSnapshot = SpacesSnapshot()
            peerLabelMap = [:]
            return
        }
        let snap = await syncBridge.sharedSpaces.listSpaces()
        let devs = await syncBridge.listDevices(pruneBeforeListing: false)
        var labels: [String: String] = [:]
        for d in devs where !d.label.isEmpty {
            labels[d.deviceId.lowercased()] = d.label
        }
        for sp in snap.spaces {
            for (pid, m) in sp.members where !m.label.isEmpty {
                let k = pid.lowercased()
                if labels[k] == nil { labels[k] = m.label }
            }
        }
        spacesSnapshot = snap
        peerLabelMap = labels
        if let sel = selectedNotebookId,
           VaultManager.isSpaceId(sel),
           !snap.spaces.contains(where: { $0.id.lowercased() == sel.lowercased() }) {
            selectedNotebookId = nil
        }
        refreshNotes()
    }

    public func openSpacesTab(autoCreate: Bool = false) async {
        await flushActiveEditorIfNeeded()
        syncShareNote = nil
        syncInitialTab = "spaces"
        syncAutoCreateSpace = autoCreate
        showSyncSheet = true
    }

    public func openWebShareSheet(forNote summary: NoteSummary? = nil) async {
        if let s = summary, vault.isNoteLockedEffective(s.id) || s.noteLocked {
            showToast("已加锁笔记不支持网页分享")
            return
        }
        await flushActiveEditorIfNeeded()
        webShareTargetNote = summary
        showWebShareSheet = true
    }

    public func loadCandidateNotesForSpace(spaceId: String) -> [NoteSummary] {
        guard vaultStatus.unlocked else { return [] }
        let allLocal = (try? vault.listNotes(trashed: false)) ?? []
        let existingSources = Set(
            vault.listSpaceManifestEntries(spaceId: spaceId).map(\.spaceSourceNoteId).filter { !$0.isEmpty }
        )
        return allLocal.filter { !$0.trashed && !$0.noteLocked && !existingSources.contains($0.id) }
    }

    public func shareNoteToSpace(noteId: String, spaceId: String) async {
        await flushActiveEditorIfNeeded()
        do {
            let res = try await syncBridge.sharedSpaces.shareNoteToSpace(noteId: noteId, spaceId: spaceId)
            await refreshSpaces()
            showToast(res.updated ? "已更新空间" : "已共享到空间")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func batchAddNotesToSpace(spaceId: String, noteIds: [String]) async {
        await flushActiveEditorIfNeeded()
        var added = 0
        for nid in noteIds {
            if (try? await syncBridge.sharedSpaces.shareNoteToSpace(noteId: nid, spaceId: spaceId)) != nil {
                added += 1
            }
        }
        await refreshSpaces()
        if added > 0 {
            showToast("已共享 \(added) 篇笔记")
        }
    }

    public func unshareSpaceNote(noteId: String) async {
        if activeNote?.id == noteId {
            clearEditorFlushHandler()
            activeNote = nil
            selectedNoteId = nil
        }
        do {
            _ = try await syncBridge.sharedSpaces.unshareSpaceNote(noteId: noteId)
            await refreshSpaces()
            showToast("已取消共享")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func copySpaceNoteToLocal(noteId: String, targetNotebookId: String? = nil) async {
        do {
            let fallbackNb = targetNotebookId ?? localNotebooks.first?.id
            let copied = try await syncBridge.sharedSpaces.copySpaceNoteToLocal(
                noteId: noteId,
                targetNotebookId: fallbackNb
            )
            refreshNotes()
            showToast("已复制到笔记本：\(copied.title)")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func pushSpaceNoteInBackground(noteId: String) {
        let bridge = syncBridge
        Task.detached(priority: .utility) {
            _ = await bridge.sharedSpaces.pushSpaceNote(noteId: noteId)
        }
    }

    public func syncLinkedSpaceCopiesInBackground(noteId: String) {
        let bridge = syncBridge
        Task.detached(priority: .utility) {
            _ = await bridge.sharedSpaces.syncLinkedSpaceCopies(savedNoteId: noteId)
        }
    }

    public func handleSharedSpacesChangedNotification() async {
        guard vaultStatus.unlocked else { return }
        await refreshSpaces()
        if let curId = activeNote?.id {
            reloadActiveNoteIfAffected(updatedIds: [curId])
        }
    }
}
