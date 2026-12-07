import Foundation
import PDFKit

internal struct IndexEnvelope: Codable {
    var version: Int = 2
    var notes: [String: NoteSummary] = [:]
}

internal struct DocTextCacheEnvelope: Codable {
    var version: Int = 1
    var entries: [String: String] = [:]
}

internal struct VisualTagsCacheEnvelope: Codable {
    var version: Int = 1
    var entries: [String: String] = [:]
}

internal struct AssetHeaderMeta: Codable {
    var mime: String = "image/png"
}

/// Thread-safe encrypted vault storage manager for RunNote iOS / macOS.
/// - Supports dual KDF (`argon2id` + `pbkdf2_sha256`), default passwordless `local` mode (`idleLockMin = 0`),
///   lossless `Note` JSON preservation, deterministic 4-branch 3-way sync merge, HEIC->sRGB transcoding,
///   and sync-identity-isolated `.rnbak` backup & restore.
public final class VaultManager: @unchecked Sendable {
    public static func defaultDataDirectory() -> URL {
        let fm = FileManager.default
        let appSupport = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        let dir = appSupport
            .appendingPathComponent("RunNote", isDirectory: true)
            .appendingPathComponent("RunNoteConfig", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        VaultCrypto.excludeFromCloudBackup(dir)
        return dir
    }

    public let dataDir: URL
    internal let lockObj = NSRecursiveLock()
    internal let historyMinIntervalSec: TimeInterval
    internal let historyMaxPerNote: Int
    internal let appVersion: String
    internal let argon2MemoryCost: Int
    internal let argon2Iterations: Int
    internal let argon2Lanes: Int

    public let notesDir: URL
    public let historyDir: URL
    public let assetsDir: URL
    public let backupsDir: URL
    public let manifestFile: URL
    public let configFile: URL
    public let indexFile: URL
    public let docTextCacheFile: URL
    public let visualTagsCacheFile: URL
    public let syncStateFile: URL

    internal let ftsEngine = FtsSearchEngine()
    internal var dek: Data?
    internal var manifest: VaultManifest?
    internal var config: AppConfig = AppConfig()
    internal var index: [String: NoteSummary] = [:]
    internal var docTextCache: [String: String] = [:]
    internal var nonDocAssetIds: Set<String> = []
    internal var visualTagsCache: [String: String] = [:]
    internal var nonImageAssetIds: Set<String> = []
    internal var unlockedNoteIds: Set<String> = []
    internal var lastSnapshotMeta: [String: (ts: TimeInterval, hash: String)] = [:]
    internal var lastLocalSnapSecKey: String = ""
    internal var lastLocalSnapSubSeq: Int = 0
    internal var pendingMigratedSyncState: Data?
    internal var stateEpochInternal: UInt64 = 1

    public init(
        dataDir: URL = VaultManager.defaultDataDirectory(),
        appVersion: String = "1.0.0",
        argon2MemoryCost: Int = VaultCrypto.defaultArgon2MemoryCost,
        argon2Iterations: Int = VaultCrypto.defaultArgon2Iterations,
        argon2Lanes: Int = VaultCrypto.defaultArgon2Lanes,
        historyMinIntervalSec: TimeInterval = 120.0,
        historyMaxPerNote: Int = 30
    ) {
        self.dataDir = dataDir
        self.appVersion = appVersion
        self.argon2MemoryCost = argon2MemoryCost
        self.argon2Iterations = argon2Iterations
        self.argon2Lanes = argon2Lanes
        self.historyMinIntervalSec = historyMinIntervalSec
        self.historyMaxPerNote = max(1, historyMaxPerNote)

        self.notesDir = dataDir.appendingPathComponent("notes", isDirectory: true)
        self.historyDir = dataDir.appendingPathComponent("history", isDirectory: true)
        self.assetsDir = dataDir.appendingPathComponent("assets", isDirectory: true)
        self.backupsDir = dataDir.appendingPathComponent("backups", isDirectory: true)
        self.manifestFile = dataDir.appendingPathComponent("vault.json")
        self.configFile = dataDir.appendingPathComponent("config.enc")
        self.indexFile = dataDir.appendingPathComponent("index.enc")
        self.docTextCacheFile = dataDir.appendingPathComponent("doc_text_cache.enc")
        self.visualTagsCacheFile = dataDir.appendingPathComponent("visual_tags_cache.enc")
        self.syncStateFile = dataDir.appendingPathComponent("sync_state.enc")

        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        VaultCrypto.excludeFromCloudBackup(dataDir)
    }

    internal func synchronized<T>(_ body: () throws -> T) rethrows -> T {
        lockObj.lock()
        defer { lockObj.unlock() }
        return try body()
    }

    public var isUnlocked: Bool {
        synchronized { dek != nil }
    }

    public var stateEpoch: UInt64 {
        synchronized { stateEpochInternal }
    }

    internal func bumpStateEpochUnlocked() {
        stateEpochInternal &+= 1
    }

    public var exists: Bool {
        FileManager.default.fileExists(atPath: manifestFile.path)
    }

    internal func requireUnlocked() throws -> Data {
        guard let key = dek else { throw VaultError.locked }
        return key
    }

    internal func ensureDirs() throws {
        let fm = FileManager.default
        for d in [dataDir, notesDir, historyDir, assetsDir, backupsDir] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        VaultCrypto.excludeFromCloudBackup(dataDir)
    }

    internal func readManifest() throws -> VaultManifest? {
        guard FileManager.default.fileExists(atPath: manifestFile.path) else { return nil }
        do {
            let raw = try Data(contentsOf: manifestFile)
            return try JSONDecoder().decode(VaultManifest.self, from: raw)
        } catch {
            throw VaultError.corrupt("清单文件已损坏")
        }
    }

    internal func writeManifest(_ mf: VaultManifest) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let raw = try encoder.encode(mf)
        try VaultCrypto.atomicWriteBytes(to: manifestFile, data: raw)
    }

    internal func persistConfig() throws {
        let key = try requireUnlocked()
        let blob = try VaultCrypto.encryptCodable(config, dek: key, kind: VaultCrypto.kindConfig, fileId: "config")
        try VaultCrypto.atomicWriteBytes(to: configFile, data: blob)
    }

    internal func persistIndex() throws {
        let key = try requireUnlocked()
        let env = IndexEnvelope(version: 2, notes: index)
        let blob = try VaultCrypto.encryptCodable(env, dek: key, kind: VaultCrypto.kindIndex, fileId: "index")
        try VaultCrypto.atomicWriteBytes(to: indexFile, data: blob)
    }

    internal func persistDocTextCache() throws {
        let key = try requireUnlocked()
        let env = DocTextCacheEnvelope(version: 1, entries: docTextCache)
        let blob = try VaultCrypto.encryptCodable(env, dek: key, kind: VaultCrypto.kindIndex, fileId: "doc_text_cache")
        try VaultCrypto.atomicWriteBytes(to: docTextCacheFile, data: blob)
    }

    internal func loadDocTextCacheUnlocked(key: Data) {
        docTextCache.removeAll()
        nonDocAssetIds.removeAll()
        guard FileManager.default.fileExists(atPath: docTextCacheFile.path),
              let blob = try? Data(contentsOf: docTextCacheFile) else {
            return
        }
        if let env = try? VaultCrypto.decryptCodable(
            DocTextCacheEnvelope.self,
            blob: blob,
            dek: key,
            expectedKind: VaultCrypto.kindIndex,
            fileId: "doc_text_cache"
        ) {
            docTextCache = env.entries
        } else if let plainMap = try? VaultCrypto.decryptCodable(
            [String: String].self,
            blob: blob,
            dek: key,
            expectedKind: VaultCrypto.kindIndex,
            fileId: "doc_text_cache"
        ) {
            docTextCache = plainMap
        }
    }

    internal func persistVisualTagsCache() throws {
        let key = try requireUnlocked()
        let env = VisualTagsCacheEnvelope(version: 1, entries: visualTagsCache)
        let blob = try VaultCrypto.encryptCodable(env, dek: key, kind: VaultCrypto.kindIndex, fileId: "visual_tags_cache")
        try VaultCrypto.atomicWriteBytes(to: visualTagsCacheFile, data: blob)
    }

    internal func loadVisualTagsCacheUnlocked(key: Data) {
        visualTagsCache.removeAll(keepingCapacity: false)
        nonImageAssetIds.removeAll(keepingCapacity: false)
        guard FileManager.default.fileExists(atPath: visualTagsCacheFile.path),
              let blob = try? Data(contentsOf: visualTagsCacheFile) else {
            return
        }
        if let env = try? VaultCrypto.decryptCodable(
            VisualTagsCacheEnvelope.self,
            blob: blob,
            dek: key,
            expectedKind: VaultCrypto.kindIndex,
            fileId: "visual_tags_cache"
        ) {
            visualTagsCache = env.entries
        } else if let plainMap = try? VaultCrypto.decryptCodable(
            [String: String].self,
            blob: blob,
            dek: key,
            expectedKind: VaultCrypto.kindIndex,
            fileId: "visual_tags_cache"
        ) {
            visualTagsCache = plainMap
        }
    }

    internal func noteFile(_ noteId: String) throws -> URL {
        guard NoteCodec.isValidSafeId(noteId) else { throw VaultError.invalidArgument("无效的笔记 ID") }
        return notesDir.appendingPathComponent("\(noteId).rn")
    }

    internal func noteHistoryDir(_ noteId: String) throws -> URL {
        guard NoteCodec.isValidSafeId(noteId) else { throw VaultError.invalidArgument("无效的笔记 ID") }
        return historyDir.appendingPathComponent(noteId, isDirectory: true)
    }

    internal func versionFile(_ noteId: String, _ versionId: String) throws -> URL {
        guard NoteCodec.isValidSafeId(versionId) else { throw VaultError.invalidArgument("无效的版本 ID") }
        return try noteHistoryDir(noteId).appendingPathComponent("\(versionId).rnh")
    }

    internal func readEncryptedNote(_ file: URL, noteId: String, key: Data) throws -> Note {
        let blob = try Data(contentsOf: file)
        let jsonVal = try VaultCrypto.decryptJSONValue(blob: blob, dek: key, expectedKind: VaultCrypto.kindNote, fileId: noteId)
        return try Note.fromJSONValue(jsonVal)
    }

    internal func writeEncryptedNote(_ note: Note, key: Data) throws {
        let blob = try VaultCrypto.encryptJSONValue(note.toJSONValue(), dek: key, kind: VaultCrypto.kindNote, fileId: note.id)
        try VaultCrypto.atomicWriteBytes(to: try noteFile(note.id), data: blob)
    }

    internal func nextTopSortOrder(pinned: Bool) -> Double {
        let orders = index.values
            .filter { !$0.trashed && $0.pinned == pinned && $0.sortOrder.isFinite }
            .map { $0.sortOrder }
        guard let minVal = orders.min() else { return 0.0 }
        return minVal - sortStep
    }

    // MARK: - Auth & Lifecycle

    public func status() -> VaultStatus {
        synchronized {
            var corrupt = false
            let mf: VaultManifest?
            do {
                mf = try manifest ?? readManifest()
            } catch {
                corrupt = true
                mf = nil
            }
            return VaultStatus(
                exists: mf != nil || exists,
                unlocked: dek != nil,
                authMode: mf?.authMode,
                dataDir: dataDir.path,
                appVersion: appVersion,
                corrupt: corrupt
            )
        }
    }

    @discardableResult
    public func initVault(mode: String = "local", password: String = "") throws -> VaultStatus {
        try synchronized {
            if exists {
                throw VaultError.invalidArgument("数据目录已存在")
            }
            let effMode = mode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "local" : mode.trimmingCharacters(in: .whitespacesAndNewlines)
            guard effMode == "local" || effMode == "password" else {
                throw VaultError.invalidArgument("无效的认证模式")
            }
            if effMode == "password" && password.count < 4 {
                throw VaultError.invalidArgument("密码至少需要 4 位字符")
            }

            try ensureDirs()
            let vaultId = UUID().uuidString.lowercased()
            let freshDek = VaultCrypto.generateDek()
            let now = NoteCodec.utcNowIso()

            let newManifest: VaultManifest
            if effMode == "password" {
                let salt = VaultCrypto.generateSalt(16)
                var kek: Data? = try VaultCrypto.deriveArgon2id(
                    password: password,
                    salt: salt,
                    memoryCost: argon2MemoryCost,
                    iterations: argon2Iterations,
                    lanes: argon2Lanes,
                    keyLen: 32
                )
                defer { VaultCrypto.zeroData(&kek) }
                let wrapped = try VaultCrypto.wrapDek(dek: freshDek, kek: kek!, vaultId: vaultId, authMode: "password")
                newManifest = VaultManifest(
                    vaultId: vaultId,
                    authMode: "password",
                    createdAt: now,
                    kdf: KdfParams(
                        algorithm: "argon2id",
                        memoryCost: argon2MemoryCost,
                        iterations: argon2Iterations,
                        lanes: argon2Lanes,
                        keyLen: 32,
                        salt: VaultCrypto.b64Encode(salt)
                    ),
                    wrappedDek: wrapped
                )
            } else {
                var localKey: Data? = VaultCrypto.generateDek()
                defer { VaultCrypto.zeroData(&localKey) }
                let wrapped = try VaultCrypto.wrapDek(dek: freshDek, kek: localKey!, vaultId: vaultId, authMode: "local")
                newManifest = VaultManifest(
                    vaultId: vaultId,
                    authMode: "local",
                    createdAt: now,
                    localKey: VaultCrypto.b64Encode(localKey!),
                    wrappedDek: wrapped
                )
            }

            try writeManifest(newManifest)
            manifest = newManifest
            dek = freshDek
            bumpStateEpochUnlocked()
            config = AppConfig()
            index.removeAll()
            docTextCache.removeAll(keepingCapacity: false)
            nonDocAssetIds.removeAll(keepingCapacity: false)
            visualTagsCache.removeAll(keepingCapacity: false)
            nonImageAssetIds.removeAll(keepingCapacity: false)
            unlockedNoteIds.removeAll(keepingCapacity: false)
            ftsEngine.close()
            lastSnapshotMeta.removeAll()

            var firstId: String?
            for seed in NoteCodec.buildSeedNotes() {
                let created = try createNoteInternal(seed, persistIdx: false)
                if firstId == nil { firstId = created.id }
            }
            config.lastNoteId = firstId
            try persistConfig()
            try persistIndex()
            rebuildFtsIndexUnlocked(persistDocCache: true)
            return status()
        }
    }

    @discardableResult
    public func unlock(password: String = "") throws -> VaultStatus {
        try synchronized {
            guard let mf = try readManifest() else {
                throw VaultError.notFound("尚未初始化保险库")
            }
            var kek: Data?
            defer { VaultCrypto.zeroData(&kek) }

            switch mf.authMode {
            case "password":
                guard let kdf = mf.kdf else { throw VaultError.corrupt("缺少密钥参数") }
                kek = try VaultCrypto.deriveKek(password: password, kdf: kdf)
            case "local":
                guard let lk = mf.localKey else { throw VaultError.corrupt("缺少本地密钥") }
                kek = try VaultCrypto.b64Decode(lk)
            default:
                throw VaultError.corrupt("未知的认证模式")
            }

            let unwrapped = try VaultCrypto.unwrapDek(
                wrapped: mf.wrappedDek,
                kek: kek!,
                vaultId: mf.vaultId,
                authMode: mf.authMode,
                version: mf.formatVersion
            )
            return try finishUnlockWithDek(unwrapped, manifest: mf)
        }
    }

    @discardableResult
    public func unlockWithDek(_ dekData: Data) throws -> VaultStatus {
        try synchronized {
            guard dekData.count == 32 else { throw VaultError.invalidArgument("密钥长度无效") }
            guard let mf = try readManifest() else { throw VaultError.notFound("尚未初始化保险库") }
            return try finishUnlockWithDek(dekData, manifest: mf)
        }
    }

    public func exportCurrentDekForBiometrics() throws -> Data {
        try synchronized {
            let key = try requireUnlocked()
            return Data(key)
        }
    }

    internal func finishUnlockWithDek(_ unwrapped: Data, manifest mf: VaultManifest) throws -> VaultStatus {
        try ensureDirs()
        VaultCrypto.sweepStaleTempFiles(in: [dataDir, notesDir, assetsDir, historyDir, backupsDir])
        manifest = mf
        VaultCrypto.zeroData(&dek)
        dek = unwrapped
        bumpStateEpochUnlocked()
        unlockedNoteIds.removeAll(keepingCapacity: false)
        lastSnapshotMeta.removeAll()

        if let migratedSync = pendingMigratedSyncState {
            pendingMigratedSyncState = nil
            try? saveSyncState(migratedSync)
        }

        if FileManager.default.fileExists(atPath: configFile.path) {
            do {
                let blob = try Data(contentsOf: configFile)
                config = try VaultCrypto.decryptCodable(AppConfig.self, blob: blob, dek: unwrapped, expectedKind: VaultCrypto.kindConfig, fileId: "config")
            } catch {
                config = AppConfig()
                try persistConfig()
            }
        } else {
            config = AppConfig()
            try persistConfig()
        }

        index.removeAll()
        loadDocTextCacheUnlocked(key: unwrapped)
        loadVisualTagsCacheUnlocked(key: unwrapped)
        var needRebuild = false
        if FileManager.default.fileExists(atPath: indexFile.path) {
            do {
                let blob = try Data(contentsOf: indexFile)
                let loaded = try VaultCrypto.decryptCodable(IndexEnvelope.self, blob: blob, dek: unwrapped, expectedKind: VaultCrypto.kindIndex, fileId: "index")
                index = loaded.notes
            } catch {
                needRebuild = true
            }
        } else {
            needRebuild = true
        }

        if needRebuild {
            try rebuildIndexFromNotes()
        } else {
            _ = try? purgeExpiredTrashUnlocked(retentionDays: Self.trashRetentionDays, now: Date())
            rebuildFtsIndexUnlocked(persistDocCache: true)
        }
        if needRebuild {
            _ = try? purgeExpiredTrashUnlocked(retentionDays: Self.trashRetentionDays, now: Date())
        }
        maybeCreateAutoLocalSnapshotUnlocked()
        DiagLogger.shared.record(domain: "vault", code: "OK", stage: "unlock", ok: true, detail: dataDir.path)
        return status()
    }

    public func rebuildSearchIndex() throws {
        try synchronized {
            try rebuildIndexFromNotes()
        }
    }

    internal func rebuildIndexFromNotes() throws {
        let key = try requireUnlocked()
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: notesDir, includingPropertiesForKeys: nil)) ?? []
        var loaded: [Note] = []
        for f in files where f.pathExtension == "rn" {
            let nid = f.deletingPathExtension().lastPathComponent
            if let note = try? readEncryptedNote(f, noteId: nid, key: key), !note.id.isEmpty {
                loaded.append(note)
            }
        }
        loaded.sort { $0.updatedAt > $1.updatedAt }
        index.removeAll()
        for (idx, note) in loaded.enumerated() {
            let savedOcr = NoteCodec.normalizeSyncMeta(note.syncMeta, note: note).ocrText
            index[note.id] = NoteCodec.makeNoteSummary(note: note, prevOcrText: savedOcr, fallbackSortOrder: Double(idx) * sortStep)
        }
        try persistIndex()
        rebuildFtsIndexUnlocked(persistDocCache: true)
    }

    @discardableResult
    public func lock() throws -> VaultStatus {
        try synchronized {
            let mf = try manifest ?? readManifest()
            if mf?.authMode == "local" {
                throw VaultError.invalidArgument("尚未设置密码")
            }
            ftsEngine.close()
            docTextCache.removeAll(keepingCapacity: false)
            nonDocAssetIds.removeAll(keepingCapacity: false)
            visualTagsCache.removeAll(keepingCapacity: false)
            nonImageAssetIds.removeAll(keepingCapacity: false)
            unlockedNoteIds.removeAll(keepingCapacity: false)
            VaultCrypto.zeroData(&dek)
            bumpStateEpochUnlocked()
            index.removeAll()
            config = AppConfig()
            lastSnapshotMeta.removeAll()
            return status()
        }
    }

    public func forceClearMemory() {
        synchronized {
            ftsEngine.close()
            docTextCache.removeAll(keepingCapacity: false)
            nonDocAssetIds.removeAll(keepingCapacity: false)
            visualTagsCache.removeAll(keepingCapacity: false)
            nonImageAssetIds.removeAll(keepingCapacity: false)
            unlockedNoteIds.removeAll(keepingCapacity: false)
            VaultCrypto.zeroData(&dek)
            VaultCrypto.zeroData(&pendingMigratedSyncState)
            bumpStateEpochUnlocked()
            index.removeAll()
            config = AppConfig()
            manifest = nil
            lastSnapshotMeta.removeAll()
        }
    }

    @discardableResult
    public func setOrChangePassword(currentPassword: String, newPassword: String) throws -> VaultStatus {
        try synchronized {
            let key = try requireUnlocked()
            guard newPassword.count >= 4 else {
                throw VaultError.invalidArgument("新密码至少需要 4 位字符")
            }
            guard let mf = try manifest ?? readManifest() else {
                throw VaultError.notFound("保险库不存在")
            }

            if mf.authMode == "password" {
                guard let kdf = mf.kdf else { throw VaultError.corrupt("缺少密钥参数") }
                var curKek: Data? = try VaultCrypto.deriveKek(password: currentPassword, kdf: kdf)
                defer { VaultCrypto.zeroData(&curKek) }
                _ = try VaultCrypto.unwrapDek(wrapped: mf.wrappedDek, kek: curKek!, vaultId: mf.vaultId, authMode: "password", version: mf.formatVersion)
            }

            try ensureDirs()
            if mf.authMode == "local" {
                scrubLocalKeyManifestBackups()
            }

            let newSalt = VaultCrypto.generateSalt(16)
            var newKek: Data? = try VaultCrypto.deriveArgon2id(
                password: newPassword,
                salt: newSalt,
                memoryCost: argon2MemoryCost,
                iterations: argon2Iterations,
                lanes: argon2Lanes,
                keyLen: 32
            )
            defer { VaultCrypto.zeroData(&newKek) }

            let newWrapped = try VaultCrypto.wrapDek(dek: key, kek: newKek!, vaultId: mf.vaultId, authMode: "password")
            let newMf = VaultManifest(
                vaultId: mf.vaultId,
                authMode: "password",
                createdAt: mf.createdAt.isEmpty ? NoteCodec.utcNowIso() : mf.createdAt,
                updatedAt: NoteCodec.utcNowIso(),
                kdf: KdfParams(
                    algorithm: "argon2id",
                    memoryCost: argon2MemoryCost,
                    iterations: argon2Iterations,
                    lanes: argon2Lanes,
                    keyLen: 32,
                    salt: VaultCrypto.b64Encode(newSalt)
                ),
                localKey: nil,
                wrappedDek: newWrapped
            )
            try writeManifest(newMf)
            manifest = newMf
            return status()
        }
    }

    @discardableResult
    public func removePassword(currentPassword: String) throws -> VaultStatus {
        try synchronized {
            let key = try requireUnlocked()
            guard let mf = try manifest ?? readManifest() else {
                throw VaultError.notFound("保险库不存在")
            }
            if mf.authMode == "local" {
                if config.idleLockMin != 0 || config.biometricEnabled {
                    config.idleLockMin = 0
                    config.biometricEnabled = false
                    try persistConfig()
                }
                return status()
            }
            guard mf.authMode == "password" else {
                throw VaultError.corrupt("未知的认证模式")
            }
            guard !currentPassword.isEmpty else {
                throw VaultError.wrongPassword
            }
            guard let kdf = mf.kdf else {
                throw VaultError.corrupt("缺少密钥参数")
            }
            var curKek: Data? = try VaultCrypto.deriveKek(password: currentPassword, kdf: kdf)
            defer { VaultCrypto.zeroData(&curKek) }
            _ = try VaultCrypto.unwrapDek(wrapped: mf.wrappedDek, kek: curKek!, vaultId: mf.vaultId, authMode: "password", version: mf.formatVersion)

            try ensureDirs()
            var localKey: Data? = VaultCrypto.generateDek()
            defer { VaultCrypto.zeroData(&localKey) }
            let newWrapped = try VaultCrypto.wrapDek(dek: key, kek: localKey!, vaultId: mf.vaultId, authMode: "local")
            let newMf = VaultManifest(
                vaultId: mf.vaultId,
                authMode: "local",
                createdAt: mf.createdAt.isEmpty ? NoteCodec.utcNowIso() : mf.createdAt,
                updatedAt: NoteCodec.utcNowIso(),
                kdf: nil,
                localKey: VaultCrypto.b64Encode(localKey!),
                wrappedDek: newWrapped
            )
            try writeManifest(newMf)
            manifest = newMf
            config.idleLockMin = 0
            config.biometricEnabled = false
            try persistConfig()
            scrubLocalKeyManifestBackups()
            return status()
        }
    }

    internal func scrubLocalKeyManifestBackups() {
        let files = (try? FileManager.default.contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)) ?? []
        for f in files {
            let name = f.lastPathComponent
            if name.hasSuffix(".json.bak") || (name.hasPrefix("snap_") && name.hasSuffix(".rnbak")) {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    // MARK: - Config & Notebooks

    public func getConfig() throws -> AppConfig {
        try synchronized {
            _ = try requireUnlocked()
            return config
        }
    }

    @discardableResult
    public func saveConfig(_ update: (inout AppConfig) -> Void) throws -> AppConfig {
        try synchronized {
            _ = try requireUnlocked()
            update(&config)
            try persistConfig()
            return config
        }
    }

    @discardableResult
    public func saveOcrConfig(host: String, port: Int = defaultOcrPort, autoIndex: Bool = true, mode: String = "builtin") throws -> OcrConfig {
        try synchronized {
            _ = try requireUnlocked()
            let rawMode = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cleanHostInput = host.trimmingCharacters(in: .whitespacesAndNewlines)
            let effMode: String
            if rawMode.isEmpty {
                effMode = cleanHostInput.isEmpty ? RelayGate.modeBuiltin : RelayGate.modeCustom
            } else {
                effMode = RelayGate.normalizeMode(rawMode)
            }

            let next: OcrConfig
            if effMode != RelayGate.modeCustom {
                if !cleanHostInput.isEmpty, let parsed = try? OcrClient.parseEndpoint(cleanHostInput, port: port) {
                    let savedHost = OcrClient.isBuiltinOcrHost(parsed.host) ? "" : parsed.host
                    next = OcrConfig(mode: effMode, host: savedHost, port: parsed.port, autoIndex: autoIndex)
                } else {
                    let safePort = (1...65535).contains(port) ? port : config.ocr.port
                    next = OcrConfig(mode: effMode, host: config.ocr.host, port: safePort, autoIndex: autoIndex)
                }
            } else {
                if cleanHostInput.isEmpty {
                    throw VaultError.invalidArgument("请输入服务地址")
                }
                let parsed = try OcrClient.parseEndpoint(cleanHostInput, port: port)
                if OcrClient.isBuiltinOcrHost(parsed.host) {
                    next = OcrConfig(mode: RelayGate.modeBuiltin, host: "", port: parsed.port, autoIndex: autoIndex)
                } else {
                    next = OcrConfig(mode: RelayGate.modeCustom, host: parsed.host, port: parsed.port, autoIndex: autoIndex)
                }
            }
            config.ocr = next
            try persistConfig()
            return next
        }
    }

    @discardableResult
    public func saveVoiceConfig(host: String, port: Int = defaultVoicePort, mode: String = "builtin") throws -> VoiceConfig {
        try synchronized {
            _ = try requireUnlocked()
            let rawMode = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cleanHostInput = host.trimmingCharacters(in: .whitespacesAndNewlines)
            let effMode: String
            if rawMode.isEmpty {
                effMode = cleanHostInput.isEmpty ? RelayGate.modeBuiltin : RelayGate.modeCustom
            } else {
                effMode = RelayGate.normalizeMode(rawMode)
            }

            let next: VoiceConfig
            if effMode != RelayGate.modeCustom {
                if !cleanHostInput.isEmpty, let parsed = try? VoiceClient.parseEndpoint(cleanHostInput, port: port) {
                    let savedHost = VoiceClient.isBuiltinVoiceHost(parsed.host) ? "" : parsed.host
                    next = VoiceConfig(mode: effMode, host: savedHost, port: parsed.port)
                } else {
                    let safePort = (1...65535).contains(port) ? port : config.voice.port
                    next = VoiceConfig(mode: effMode, host: config.voice.host, port: safePort)
                }
            } else {
                if cleanHostInput.isEmpty {
                    throw VaultError.invalidArgument("请输入服务地址")
                }
                let parsed = try VoiceClient.parseEndpoint(cleanHostInput, port: port)
                if VoiceClient.isBuiltinVoiceHost(parsed.host) {
                    next = VoiceConfig(mode: RelayGate.modeBuiltin, host: "", port: parsed.port)
                } else {
                    next = VoiceConfig(mode: RelayGate.modeCustom, host: parsed.host, port: parsed.port)
                }
            }
            config.voice = next
            try persistConfig()
            return next
        }
    }

    public func addNotebook(name: String, color: String = "#4B8B78") throws -> Notebook {
        try synchronized {
            _ = try requireUnlocked()
            let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            guard !cleanName.isEmpty else { throw VaultError.invalidArgument("笔记本名称不能为空") }
            let cleanColor = color.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "#4B8B78" : color.trimmingCharacters(in: .whitespacesAndNewlines)
            var nid = ""
            repeat {
                nid = "nb-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))"
            } while config.notebooks.contains(where: { $0.id == nid })
            let created = Notebook(id: nid, name: cleanName, color: cleanColor)
            config.notebooks.append(created)
            try persistConfig()
            return created
        }
    }

    public func renameNotebook(notebookId: String, name: String, color: String) throws -> [Notebook] {
        try synchronized {
            _ = try requireUnlocked()
            let cleanId = notebookId.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            guard !cleanName.isEmpty else { throw VaultError.invalidArgument("笔记本名称不能为空") }
            guard let idx = config.notebooks.firstIndex(where: { $0.id == cleanId }) else {
                throw VaultError.notFound("找不到该笔记本")
            }
            let cleanColor = color.trimmingCharacters(in: .whitespacesAndNewlines)
            config.notebooks[idx].name = cleanName
            if !cleanColor.isEmpty { config.notebooks[idx].color = cleanColor }
            try persistConfig()
            return config.notebooks
        }
    }

    public func deleteNotebook(notebookId: String) throws -> [Notebook] {
        try synchronized {
            let key = try requireUnlocked()
            let cleanId = notebookId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard config.notebooks.contains(where: { $0.id == cleanId }) else {
                throw VaultError.notFound("找不到该笔记本")
            }
            config.notebooks.removeAll { $0.id == cleanId }
            try persistConfig()

            let affectedIds = index.values.filter { $0.notebookId == cleanId }.map { $0.id }
            if !affectedIds.isEmpty {
                for nid in affectedIds {
                    index[nid]?.notebookId = nil
                    let f = try noteFile(nid)
                    if FileManager.default.fileExists(atPath: f.path),
                       var note = try? readEncryptedNote(f, noteId: nid, key: key),
                       note.notebookId == cleanId {
                        note.notebookId = nil
                        try? writeEncryptedNote(note, key: key)
                    }
                }
                try persistIndex()
            }
            return config.notebooks
        }
    }

    // MARK: - Notes CRUD

    public func listNotes(
        trashed: Bool = false,
        type: String? = nil,
        notebookId: String? = nil,
        tag: String? = nil,
        favoriteOnly: Bool = false
    ) throws -> [NoteSummary] {
        try synchronized {
            _ = try requireUnlocked()
            return index.values.filter { entry in
                entry.trashed == trashed
                    && (type == nil || type!.isEmpty || entry.type == type)
                    && (notebookId == nil || notebookId!.isEmpty || entry.notebookId == notebookId)
                    && (tag == nil || tag!.isEmpty || entry.tags.contains(tag!))
                    && (!favoriteOnly || entry.favorite)
            }.sorted { a, b in
                if a.pinned != b.pinned { return a.pinned && !b.pinned }
                if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
                return a.updatedAt > b.updatedAt
            }
        }
    }

    public func getNote(noteId: String) throws -> Note {
        try synchronized {
            let key = try requireUnlocked()
            let f = try noteFile(noteId)
            guard FileManager.default.fileExists(atPath: f.path) else {
                throw VaultError.notFound("找不到该笔记")
            }
            var note = try readEncryptedNote(f, noteId: noteId, key: key)
            note.syncMeta = NoteCodec.normalizeSyncMeta(note.syncMeta, note: note)
            return note
        }
    }

    internal func createNoteInternal(_ raw: Note, prevOcrText: String = "", persistIdx: Bool = true) throws -> Note {
        let key = try requireUnlocked()
        let rawType = raw.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ntype = NoteBlockRegistry.shared.isRegisteredNoteType(rawType) ? rawType : "text"
        let now = NoteCodec.utcNowIso()
        let nid = (!raw.id.isEmpty && NoteCodec.isValidSafeId(raw.id)) ? raw.id : UUID().uuidString.lowercased()
        let sortVal = (raw.sortOrder == 0.0 && !index.isEmpty && raw.createdAt.isEmpty) ? nextTopSortOrder(pinned: raw.pinned) : raw.sortOrder
        let cleanTitle = raw.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var seenTags = Set<String>()
        let cleanTags = raw.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seenTags.insert($0).inserted }

        var cleanNote = Note(
            schemaVersion: 2,
            id: nid,
            type: ntype,
            title: cleanTitle.isEmpty ? NoteCodec.defaultTitle(forType: ntype) : cleanTitle,
            notebookId: raw.notebookId,
            tags: cleanTags,
            pinned: raw.trashed ? false : raw.pinned,
            favorite: raw.favorite,
            trashed: raw.trashed,
            trashedAt: raw.trashed ? ((raw.trashedAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? raw.trashedAt : now) : nil,
            createdAt: raw.createdAt.isEmpty ? now : raw.createdAt,
            updatedAt: raw.updatedAt.isEmpty ? now : raw.updatedAt,
            sortOrder: sortVal,
            content: raw.content,
            conflictOf: raw.conflictOf,
            syncMeta: raw.syncMeta,
            noteLock: raw.noteLock
        )
        let cleanOcr = String((prevOcrText.isEmpty ? cleanNote.syncMeta.ocrText : prevOcrText).prefix(4000))
        var sm = NoteCodec.normalizeSyncMeta(cleanNote.syncMeta, note: cleanNote)
        sm.ocrText = cleanOcr
        cleanNote.syncMeta = sm

        try writeEncryptedNote(cleanNote, key: key)
        let summary = NoteCodec.makeNoteSummary(note: cleanNote, prevOcrText: cleanOcr)
        index[nid] = summary
        if persistIdx {
            try persistIndex()
            syncFtsForNoteUnlocked(cleanNote, summary: summary, persistDocCache: true)
        }
        return cleanNote
    }

    public func createNote(
        type: String = "text",
        title: String = "",
        notebookId: String? = nil,
        tags: [String] = [],
        content: [String: JSONValue]? = nil
    ) throws -> Note {
        try synchronized {
            _ = try requireUnlocked()
            let rawType = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let ntype = NoteBlockRegistry.shared.isRegisteredNoteType(rawType) ? rawType : "text"
            let nb = notebookId ?? config.notebooks.first?.id
            let draft = Note(
                id: UUID().uuidString.lowercased(),
                type: ntype,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NoteCodec.defaultTitle(forType: ntype) : title.trimmingCharacters(in: .whitespacesAndNewlines),
                notebookId: nb,
                tags: tags,
                sortOrder: nextTopSortOrder(pinned: false),
                content: content ?? NoteCodec.defaultContent(forType: ntype)
            )
            return try createNoteInternal(draft, persistIdx: true)
        }
    }

    @discardableResult
    public func saveNote(_ note: Note, skipAutoHistory: Bool = false) throws -> NoteSummary {
        try synchronized {
            let key = try requireUnlocked()
            guard !note.id.isEmpty && NoteCodec.isValidSafeId(note.id) else {
                throw VaultError.invalidArgument("无效的笔记 ID")
            }
            let rawType = note.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let ntype = NoteBlockRegistry.shared.isRegisteredNoteType(rawType) ? rawType : "text"
            let f = try noteFile(note.id)
            let existingDisk: Note? = FileManager.default.fileExists(atPath: f.path) ? (try? readEncryptedNote(f, noteId: note.id, key: key)) : nil
            let existingMeta = index[note.id]
            let now = NoteCodec.utcNowIso()

            let sortVal = (existingMeta != nil && note.pinned != existingMeta!.pinned) ? nextTopSortOrder(pinned: note.pinned) : note.sortOrder
            let cleanTitle = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
            var seenTags = Set<String>()
            let cleanTags = note.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seenTags.insert($0).inserted }

            let resolvedTrashedAt: String? = note.trashed
                ? ((note.trashedAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? note.trashedAt
                    : ((existingDisk?.trashed == true && existingDisk?.trashedAt?.isEmpty == false) ? existingDisk?.trashedAt : now))
                : nil

            var cleanBase = Note(
                schemaVersion: 2,
                id: note.id,
                type: ntype,
                title: cleanTitle.isEmpty ? "未命名笔记" : cleanTitle,
                notebookId: note.notebookId,
                tags: cleanTags,
                pinned: note.pinned,
                favorite: note.favorite,
                trashed: note.trashed,
                trashedAt: resolvedTrashedAt,
                createdAt: note.createdAt.isEmpty ? (existingMeta?.createdAt ?? now) : note.createdAt,
                updatedAt: now,
                sortOrder: sortVal,
                content: note.content,
                conflictOf: note.conflictOf ?? existingDisk?.conflictOf,
                syncMeta: note.syncMeta,
                noteLock: note.noteLock
            )

            let prevSync = NoteCodec.normalizeSyncMeta(existingDisk?.syncMeta ?? note.syncMeta, note: existingDisk ?? cleanBase)
            let diskOcr = existingDisk?.syncMeta.ocrText ?? ""
            let metaOcr = existingMeta?.ocrText ?? ""
            let prevOcr = String((!diskOcr.isEmpty ? diskOcr : metaOcr).prefix(4000))
            let newHash = NoteCodec.computeNoteContentHash(cleanBase)
            var nextSync = prevSync
            if existingDisk != nil && newHash != prevSync.contentHash {
                nextSync.rev = prevSync.rev + 1
            }
            nextSync.contentHash = newHash
            nextSync.ocrText = prevOcr
            cleanBase.syncMeta = nextSync

            try writeEncryptedNote(cleanBase, key: key)
            let summary = NoteCodec.makeNoteSummary(note: cleanBase, prevOcrText: prevOcr)
            index[cleanBase.id] = summary
            try persistIndex()
            syncFtsForNoteUnlocked(cleanBase, summary: summary, persistDocCache: true)

            if !skipAutoHistory && !cleanBase.trashed {
                try? maybeAutoSnapshot(cleanBase)
            }
            return summary
        }
    }

    public func deleteNote(noteId: String, permanent: Bool = false) throws {
        try synchronized {
            _ = try requireUnlocked()
            if permanent {
                let f = try noteFile(noteId)
                try? FileManager.default.removeItem(at: f)
                try? FileManager.default.removeItem(at: try noteHistoryDir(noteId))
                lastSnapshotMeta.removeValue(forKey: noteId)
                unlockedNoteIds.remove(noteId)
                index.removeValue(forKey: noteId)
                ftsEngine.remove(noteId: noteId)
                try persistIndex()
                _ = try? pruneOrphanAssets(minAgeSec: 300)
            } else {
                var cur = try getNote(noteId: noteId)
                let wasTrashed = cur.trashed
                cur.trashed = true
                if !wasTrashed || (cur.trashedAt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    cur.trashedAt = NoteCodec.utcNowIso()
                }
                cur.pinned = false
                _ = try saveNote(cur, skipAutoHistory: true)
            }
        }
    }

    @discardableResult
    public func restoreNote(noteId: String) throws -> NoteSummary {
        try synchronized {
            var cur = try getNote(noteId: noteId)
            cur.trashed = false
            cur.trashedAt = nil
            return try saveNote(cur, skipAutoHistory: true)
        }
    }

    public static let trashRetentionDays: Int = 30

    @discardableResult
    public func purgeExpiredTrash(retentionDays: Int = VaultManager.trashRetentionDays, now: Date = Date()) throws -> Int {
        try synchronized {
            try purgeExpiredTrashUnlocked(retentionDays: retentionDays, now: now)
        }
    }

    internal func purgeExpiredTrashUnlocked(retentionDays: Int, now: Date) throws -> Int {
        let key = try requireUnlocked()
        let nowIso = NoteCodec.utcNowIso(from: now)
        let nowEpoch = Int64(now.timeIntervalSince1970)
        let ttlSec = Int64(max(1, retentionDays)) * 86_400

        let trashedEntries = index.values.filter { $0.trashed }
        guard !trashedEntries.isEmpty else { return 0 }

        var purgedCount = 0
        var indexDirty = false

        for summary in trashedEntries {
            let nid = summary.id
            var candidateIso = summary.trashedAt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if candidateIso.isEmpty,
               let f = try? noteFile(nid),
               let diskNote = try? readEncryptedNote(f, noteId: nid, key: key),
               let diskTa = diskNote.trashedAt?.trimmingCharacters(in: .whitespacesAndNewlines),
               !diskTa.isEmpty {
                candidateIso = diskTa
                index[nid]?.trashedAt = diskTa
                indexDirty = true
            }

            // Legacy soft-deleted notes without `trashedAt`: stamp `nowIso` on first scan rather than deleting immediately
            if candidateIso.isEmpty || NoteCodec.parseIsoEpoch(candidateIso) == nil {
                if let f = try? noteFile(nid), var diskNote = try? readEncryptedNote(f, noteId: nid, key: key) {
                    diskNote.trashed = true
                    diskNote.trashedAt = nowIso
                    try? writeEncryptedNote(diskNote, key: key)
                }
                index[nid]?.trashedAt = nowIso
                indexDirty = true
                continue
            }

            guard nowEpoch >= 1_700_000_000,
                  let trashedEpoch = NoteCodec.parseIsoEpoch(candidateIso),
                  nowEpoch > trashedEpoch else {
                continue
            }

            if (nowEpoch - trashedEpoch) >= ttlSec {
                if let f = try? noteFile(nid) { try? FileManager.default.removeItem(at: f) }
                if let hd = try? noteHistoryDir(nid) { try? FileManager.default.removeItem(at: hd) }
                lastSnapshotMeta.removeValue(forKey: nid)
                unlockedNoteIds.remove(nid)
                index.removeValue(forKey: nid)
                ftsEngine.remove(noteId: nid)
                purgedCount += 1
            }
        }

        if indexDirty || purgedCount > 0 {
            try persistIndex()
        }
        if purgedCount > 0 {
            _ = try? pruneOrphanAssets(minAgeSec: 300, now: now)
        }
        return purgedCount
    }

    @discardableResult
    public func emptyTrash() throws -> Int {
        try synchronized {
            _ = try requireUnlocked()
            let trashedIds = index.values.filter { $0.trashed }.map { $0.id }
            guard !trashedIds.isEmpty else { return 0 }
            for nid in trashedIds {
                if let f = try? noteFile(nid) { try? FileManager.default.removeItem(at: f) }
                if let hd = try? noteHistoryDir(nid) { try? FileManager.default.removeItem(at: hd) }
                lastSnapshotMeta.removeValue(forKey: nid)
                unlockedNoteIds.remove(nid)
                index.removeValue(forKey: nid)
                ftsEngine.remove(noteId: nid)
            }
            try persistIndex()
            _ = try? pruneOrphanAssets(minAgeSec: 300)
            return trashedIds.count
        }
    }

    public func duplicateNote(noteId: String) throws -> Note {
        try synchronized {
            if isNoteLockedEffectiveUnlocked(noteId) {
                throw VaultError.locked
            }
            let src = try getNote(noteId: noteId)
            if src.noteLock?.enabled == true && !unlockedNoteIds.contains(src.id) {
                throw VaultError.locked
            }
            return try createNote(
                type: src.type,
                title: "\(src.title) (副本)",
                notebookId: src.notebookId,
                tags: src.tags,
                content: src.content
            )
        }
    }

    // MARK: - Per-Note Secondary Privacy Lock

    internal func isNoteLockedEffectiveUnlocked(_ noteId: String, note: Note? = nil) -> Bool {
        let cleanId = noteId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return false }
        guard let key = dek else { return true }
        if unlockedNoteIds.contains(cleanId) {
            return false
        }
        if let n = note {
            return n.noteLock?.enabled == true
        }
        if let summary = index[cleanId] {
            return summary.noteLocked
        }
        if let f = try? noteFile(cleanId),
           FileManager.default.fileExists(atPath: f.path),
           let diskNote = try? readEncryptedNote(f, noteId: cleanId, key: key) {
            return diskNote.noteLock?.enabled == true
        }
        return false
    }

    public func isNoteLockedEffective(_ noteId: String) -> Bool {
        synchronized {
            isNoteLockedEffectiveUnlocked(noteId)
        }
    }

    private func matchesNotePasscode(_ note: Note, passcode: String, lockInfo: NoteLockInfo) -> Bool {
        if NotePrivacyLockEngine.verifyNotePasscode(noteId: note.id, passcode: passcode, lockInfo: lockInfo) {
            return true
        }
        if let origId = note.conflictOf?.trimmingCharacters(in: .whitespacesAndNewlines),
           !origId.isEmpty,
           NotePrivacyLockEngine.verifyNotePasscode(noteId: origId, passcode: passcode, lockInfo: lockInfo) {
            return true
        }
        return false
    }

    @discardableResult
    public func setNoteLock(
        noteId: String,
        passcode: String,
        biometricAllowed: Bool = true,
        currentPasscode: String = ""
    ) throws -> NoteSummary {
        try synchronized {
            _ = try requireUnlocked()
            guard passcode.count >= NotePrivacyLockEngine.minPasscodeLength else {
                throw VaultError.invalidArgument("口令至少 4 位")
            }
            var note = try getNote(noteId: noteId)
            if let existingLock = note.noteLock, existingLock.enabled {
                guard matchesNotePasscode(note, passcode: currentPasscode, lockInfo: existingLock) else {
                    throw VaultError.authFailed("口令错误")
                }
            }
            let newLock = try NotePrivacyLockEngine.createNoteLockInfo(
                noteId: note.id,
                passcode: passcode,
                biometricAllowed: biometricAllowed,
                nowIso: NoteCodec.utcNowIso()
            )
            note.noteLock = newLock
            unlockedNoteIds.insert(note.id)
            return try saveNote(note, skipAutoHistory: true)
        }
    }

    @discardableResult
    public func unlockNoteWithPasscode(noteId: String, passcode: String) throws -> Note {
        try synchronized {
            _ = try requireUnlocked()
            let note = try getNote(noteId: noteId)
            if let lockInfo = note.noteLock, lockInfo.enabled {
                guard matchesNotePasscode(note, passcode: passcode, lockInfo: lockInfo) else {
                    throw VaultError.authFailed("口令错误")
                }
            }
            unlockedNoteIds.insert(note.id)
            let summary = index[note.id] ?? NoteCodec.makeNoteSummary(note: note, prevOcrText: note.syncMeta.ocrText)
            index[note.id] = summary
            syncFtsForNoteUnlocked(note, summary: summary, persistDocCache: true)
            return note
        }
    }

    @discardableResult
    public func unlockNoteWithBiometrics(noteId: String) throws -> Note {
        try synchronized {
            _ = try requireUnlocked()
            let note = try getNote(noteId: noteId)
            if let lockInfo = note.noteLock, lockInfo.enabled {
                guard lockInfo.biometricAllowed else {
                    throw VaultError.authFailed("未允许生物识别")
                }
            }
            unlockedNoteIds.insert(note.id)
            let summary = index[note.id] ?? NoteCodec.makeNoteSummary(note: note, prevOcrText: note.syncMeta.ocrText)
            index[note.id] = summary
            syncFtsForNoteUnlocked(note, summary: summary, persistDocCache: true)
            return note
        }
    }

    @discardableResult
    public func relockNote(noteId: String) throws -> NoteSummary {
        try synchronized {
            _ = try requireUnlocked()
            let note = try getNote(noteId: noteId)
            unlockedNoteIds.remove(note.id)
            let summary = NoteCodec.makeNoteSummary(note: note, prevOcrText: note.syncMeta.ocrText)
            index[note.id] = summary
            syncFtsForNoteUnlocked(note, summary: summary, persistDocCache: false)
            return summary
        }
    }

    @discardableResult
    public func removeNoteLock(
        noteId: String,
        passcode: String = "",
        biometricVerified: Bool = false
    ) throws -> NoteSummary {
        try synchronized {
            _ = try requireUnlocked()
            var note = try getNote(noteId: noteId)
            if let lockInfo = note.noteLock, lockInfo.enabled {
                let bioOk = biometricVerified && lockInfo.biometricAllowed
                let passOk = !passcode.isEmpty && matchesNotePasscode(note, passcode: passcode, lockInfo: lockInfo)
                guard bioOk || passOk else {
                    throw VaultError.authFailed("口令错误")
                }
            }
            note.noteLock = nil
            unlockedNoteIds.remove(note.id)
            return try saveNote(note, skipAutoHistory: true)
        }
    }

    public func moveNoteOrder(noteId: String, direction: Int) throws -> [NoteSummary] {
        try synchronized {
            let key = try requireUnlocked()
            guard let target = index[noteId] else { throw VaultError.notFound("找不到该笔记") }
            if target.trashed || direction == 0 { return try listNotes(trashed: false) }
            let group = try listNotes(trashed: false).filter { $0.pinned == target.pinned }
            guard let idx = group.firstIndex(where: { $0.id == noteId }) else { return try listNotes(trashed: false) }
            let targetIdx = direction < 0 ? idx - 1 : idx + 1
            guard group.indices.contains(targetIdx) else { return try listNotes(trashed: false) }

            var updates: [String: Double] = [:]
            let distinctOrders = Set(group.map { $0.sortOrder }.filter { $0.isFinite })
            if distinctOrders.count == group.count {
                updates[group[idx].id] = group[targetIdx].sortOrder
                updates[group[targetIdx].id] = group[idx].sortOrder
            } else {
                var reordered = group
                reordered.swapAt(idx, targetIdx)
                let baseOrder = group.map { $0.sortOrder }.filter { $0.isFinite }.min() ?? 0.0
                for (pos, item) in reordered.enumerated() {
                    updates[item.id] = baseOrder + Double(pos) * sortStep
                }
            }
            try applySortOrderUpdates(updates, key: key)
            return try listNotes(trashed: false)
        }
    }

    public func reorderNote(noteId: String, newSortOrder: Double) throws -> [NoteSummary] {
        try synchronized {
            let key = try requireUnlocked()
            guard index[noteId] != nil else { throw VaultError.notFound("找不到该笔记") }
            try applySortOrderUpdates([noteId: newSortOrder], key: key)
            return try listNotes(trashed: false)
        }
    }

    internal func applySortOrderUpdates(_ updates: [String: Double], key: Data) throws {
        guard !updates.isEmpty else { return }
        for (nid, ord) in updates {
            index[nid]?.sortOrder = ord
            let f = try noteFile(nid)
            if FileManager.default.fileExists(atPath: f.path),
               var cur = try? readEncryptedNote(f, noteId: nid, key: key),
               cur.sortOrder != ord {
                cur.sortOrder = ord
                try? writeEncryptedNote(cur, key: key)
            }
        }
        try persistIndex()
    }
}
