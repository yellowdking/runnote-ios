import Foundation

public struct SpaceManifestEntry: Sendable, Equatable {
    public let id: String
    public let contentHash: String
    public let updatedAt: String
    public let spaceOwnerId: String
    public let spaceSourceNoteId: String

    public init(
        id: String,
        contentHash: String,
        updatedAt: String,
        spaceOwnerId: String = "",
        spaceSourceNoteId: String = ""
    ) {
        self.id = id
        self.contentHash = contentHash
        self.updatedAt = updatedAt
        self.spaceOwnerId = spaceOwnerId
        self.spaceSourceNoteId = spaceSourceNoteId
    }
}

extension VaultManager {
    public static let spaceIdPrefix: String = "space_"

    public static func isSpaceId(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let low = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return low.hasPrefix(spaceIdPrefix) && low.count > spaceIdPrefix.count
    }

    public func isNoteInSpace(_ noteId: String) -> Bool {
        synchronized {
            guard let summary = index[noteId] else { return false }
            return !summary.trashed && Self.isSpaceId(summary.notebookId)
        }
    }

    @discardableResult
    public func ensureSpaceNotebook(spaceId: String, name: String, color: String = "#4B8B78") throws -> Notebook {
        try synchronized {
            _ = try requireUnlocked()
            let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.isSpaceId(sid) else {
                throw VaultError.invalidArgument("无效的共享空间 ID")
            }
            let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
            let effName = cleanName.isEmpty ? "共享空间" : cleanName
            let cleanColor = color.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "#4B8B78" : color.trimmingCharacters(in: .whitespacesAndNewlines)

            if let idx = config.notebooks.firstIndex(where: { $0.id.lowercased() == sid }) {
                var existing = config.notebooks[idx]
                if existing.name != effName || existing.color != cleanColor {
                    existing.name = effName
                    existing.color = cleanColor
                    config.notebooks[idx] = existing
                    try persistConfig()
                }
                return existing
            }
            let nb = Notebook(id: sid, name: effName, color: cleanColor)
            config.notebooks.append(nb)
            try persistConfig()
            return nb
        }
    }

    public func removeSpaceNotebook(spaceId: String) throws {
        try synchronized {
            _ = try requireUnlocked()
            let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let before = config.notebooks.count
            config.notebooks.removeAll { $0.id.lowercased() == sid }
            if config.notebooks.count != before {
                try persistConfig()
            }
        }
    }

    public func listSpaceManifestEntries(spaceId: String, limit: Int = 500) -> [SpaceManifestEntry] {
        synchronized {
            guard let key = dek else { return [] }
            let sid = spaceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.isSpaceId(sid) else { return [] }
            let matching = index.values
                .filter { !$0.trashed && $0.notebookId?.lowercased() == sid }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(max(1, limit))

            var out: [SpaceManifestEntry] = []
            out.reserveCapacity(matching.count)
            for summary in matching {
                if let f = try? noteFile(summary.id),
                   let note = try? readEncryptedNote(f, noteId: summary.id, key: key) {
                    let h = NoteCodec.computeNoteContentHash(note)
                    out.append(
                        SpaceManifestEntry(
                            id: note.id,
                            contentHash: h,
                            updatedAt: note.updatedAt,
                            spaceOwnerId: note.spaceOwnerId.isEmpty ? summary.spaceOwnerId : note.spaceOwnerId,
                            spaceSourceNoteId: note.spaceSourceNoteId.isEmpty ? summary.spaceSourceNoteId : note.spaceSourceNoteId
                        )
                    )
                } else {
                    out.append(
                        SpaceManifestEntry(
                            id: summary.id,
                            contentHash: "",
                            updatedAt: summary.updatedAt,
                            spaceOwnerId: summary.spaceOwnerId,
                            spaceSourceNoteId: summary.spaceSourceNoteId
                        )
                    )
                }
            }
            return out
        }
    }

    public func createPreparedNote(_ raw: Note, prevOcrText: String = "") throws -> Note {
        try synchronized {
            _ = try requireUnlocked()
            var draft = raw
            if draft.sortOrder == 0.0 {
                draft.sortOrder = nextTopSortOrder(pinned: draft.pinned)
            }
            return try createNoteInternal(draft, prevOcrText: prevOcrText, persistIdx: true)
        }
    }
}
