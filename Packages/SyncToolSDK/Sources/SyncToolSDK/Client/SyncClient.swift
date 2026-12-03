import Foundation

public typealias Handshake = SyncHandshake

private extension KeyedDecodingContainer {
    func dec<T: Decodable>(_ key: Key, _ fallback: T) throws -> T { (try decodeIfPresent(T.self, forKey: key)) ?? fallback }
}

public struct SyncClientConfig: Sendable {
    public var relay: RelayProfile, keyStore: any SyncKeyStore, appId: String, deviceLabel: String, platform: String
    public var tempDir: URL?
    public var onCertExpiring: (@Sendable (RelayCertExpiringEvent) -> Void)?

    public init(
        relay: RelayProfile, keyStore: any SyncKeyStore = MemoryKeyStore(), appId: String = "synctool.sdk",
        deviceLabel: String = "", platform: String = Self.defaultPlatform(), tempDir: URL? = nil,
        onCertExpiring: (@Sendable (RelayCertExpiringEvent) -> Void)? = nil
    ) {
        self.relay = relay; self.keyStore = keyStore; self.appId = appId
        self.deviceLabel = deviceLabel; self.platform = platform; self.tempDir = tempDir; self.onCertExpiring = onCertExpiring
    }

    public static func defaultPlatform() -> String {
        #if os(iOS)
        return "ios"
        #elseif os(macOS)
        return "macos"
        #else
        return "apple"
        #endif
    }
}

public struct DeviceIdentity: Sendable, Equatable {
    public let deviceId: String, label: String, signPkB64u: String, kemPkB64u: String, mailboxId: String, relayId: String
}

public struct PingResult: Codable, Sendable, Equatable {
    public var protoV: Int = 1, minProtoV: Int = 1, maxProtoV: Int = 1
    public var serverVersion: String = "", serverTs: Int64 = 0, profile: String = "", spoolBackend: String = ""
    public var certExpiresAt: Int64 = 0, certRotateRecommended: Bool = false, rttMs: Int64 = 0, clockOffsetSec: Int64 = 0
    enum CodingKeys: String, CodingKey {
        case protoV = "proto_v", minProtoV = "min_proto_v", maxProtoV = "max_proto_v", serverVersion = "server_version"
        case serverTs = "server_ts", profile, spoolBackend = "spool_backend", certExpiresAt = "cert_expires_at"
        case certRotateRecommended = "cert_rotate_recommended", rttMs = "rtt_ms", clockOffsetSec = "clock_offset_sec"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protoV = try c.dec(.protoV, 1); minProtoV = try c.dec(.minProtoV, 1); maxProtoV = try c.dec(.maxProtoV, 1)
        serverVersion = try c.dec(.serverVersion, ""); serverTs = try c.dec(.serverTs, 0)
        profile = try c.dec(.profile, ""); spoolBackend = try c.dec(.spoolBackend, "")
        certExpiresAt = try c.dec(.certExpiresAt, 0); certRotateRecommended = try c.dec(.certRotateRecommended, false)
        rttMs = try c.dec(.rttMs, 0); clockOffsetSec = try c.dec(.clockOffsetSec, 0)
    }
}

public struct StreamingCaps: Codable, Sendable, Equatable {
    public var enabled: Bool = true, blocksPerChunk: Int = 16, maxTransportChunkBytes: Int = 1_048_832
    public var recommendedParallelChunks: Int = 1, maxParallelChunks: Int = 3, rendezvousTimeoutSec: Int = 30, roomTtlMaxSec: Int = 600
    enum CodingKeys: String, CodingKey {
        case enabled, blocksPerChunk = "blocks_per_chunk", maxTransportChunkBytes = "max_transport_chunk_bytes"
        case recommendedParallelChunks = "recommended_parallel_chunks", maxParallelChunks = "max_parallel_chunks"
        case rendezvousTimeoutSec = "rendezvous_timeout_sec", roomTtlMaxSec = "room_ttl_max_sec"
    }
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.dec(.enabled, true); blocksPerChunk = try c.dec(.blocksPerChunk, 16)
        maxTransportChunkBytes = try c.dec(.maxTransportChunkBytes, 1_048_832)
        recommendedParallelChunks = try c.dec(.recommendedParallelChunks, 1); maxParallelChunks = try c.dec(.maxParallelChunks, 3)
        rendezvousTimeoutSec = try c.dec(.rendezvousTimeoutSec, 30); roomTtlMaxSec = try c.dec(.roomTtlMaxSec, 600)
    }
}

public struct SpoolCaps: Codable, Sendable, Equatable {
    public var enabled: Bool = false, backend: String = "off"
    public var maxItemBytes: Int64 = 0, maxMailboxBytes: Int64 = 0, maxTotalBytes: Int64 = 0
    public var maxItemsPerMailbox: Int = 0, defaultTtlSec: Int = 0, maxTtlSec: Int = 0, uncommittedTtlSec: Int = 0
    public var maxManifestDownloads: Int = 0, maxDownloadsPerChunk: Int = 0, maxDepositTokensPerMailbox: Int = 0
    enum CodingKeys: String, CodingKey {
        case enabled, backend, maxItemBytes = "max_item_bytes", maxMailboxBytes = "max_mailbox_bytes", maxTotalBytes = "max_total_bytes"
        case maxItemsPerMailbox = "max_items_per_mailbox", defaultTtlSec = "default_ttl_sec", maxTtlSec = "max_ttl_sec"
        case uncommittedTtlSec = "uncommitted_ttl_sec", maxManifestDownloads = "max_manifest_downloads"
        case maxDownloadsPerChunk = "max_downloads_per_chunk", maxDepositTokensPerMailbox = "max_deposit_tokens_per_mailbox"
    }
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.dec(.enabled, false); backend = try c.dec(.backend, "off")
        maxItemBytes = try c.dec(.maxItemBytes, 0); maxMailboxBytes = try c.dec(.maxMailboxBytes, 0); maxTotalBytes = try c.dec(.maxTotalBytes, 0)
        maxItemsPerMailbox = try c.dec(.maxItemsPerMailbox, 0); defaultTtlSec = try c.dec(.defaultTtlSec, 0); maxTtlSec = try c.dec(.maxTtlSec, 0)
        uncommittedTtlSec = try c.dec(.uncommittedTtlSec, 0); maxManifestDownloads = try c.dec(.maxManifestDownloads, 0)
        maxDownloadsPerChunk = try c.dec(.maxDownloadsPerChunk, 0); maxDepositTokensPerMailbox = try c.dec(.maxDepositTokensPerMailbox, 0)
    }
}

public struct RelayCaps: Codable, Sendable, Equatable {
    public var protoV: Int = 1, minProtoV: Int = 1, maxProtoV: Int = 1, serverVersion: String = ""
    public var features: [String] = [], profile: String = "standard", serverTs: Int64 = 0
    public var certExpiresAt: Int64 = 0, certRotateRecommended: Bool = false
    public var cryptoPlaintextBlockBytes: Int = 65536, cryptoBlockBytes: Int = 65552
    public var streaming: StreamingCaps = StreamingCaps(), spool: SpoolCaps = SpoolCaps()
    enum CodingKeys: String, CodingKey {
        case protoV = "proto_v", minProtoV = "min_proto_v", maxProtoV = "max_proto_v", serverVersion = "server_version"
        case features, profile, serverTs = "server_ts", certExpiresAt = "cert_expires_at", certRotateRecommended = "cert_rotate_recommended"
        case cryptoPlaintextBlockBytes = "crypto_plaintext_block_bytes", cryptoBlockBytes = "crypto_block_bytes", streaming, spool
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protoV = try c.dec(.protoV, 1); minProtoV = try c.dec(.minProtoV, 1); maxProtoV = try c.dec(.maxProtoV, 1)
        serverVersion = try c.dec(.serverVersion, ""); features = try c.dec(.features, []); profile = try c.dec(.profile, "standard")
        serverTs = try c.dec(.serverTs, 0); certExpiresAt = try c.dec(.certExpiresAt, 0); certRotateRecommended = try c.dec(.certRotateRecommended, false)
        cryptoPlaintextBlockBytes = try c.dec(.cryptoPlaintextBlockBytes, 65536); cryptoBlockBytes = try c.dec(.cryptoBlockBytes, 65552)
        streaming = try c.dec(.streaming, StreamingCaps()); spool = try c.dec(.spool, SpoolCaps())
    }
}

public struct MailboxRegisterResponse: Codable, Sendable, Equatable {
    public var mailboxId: String, registered: Bool, depositTokenCount: Int
    enum CodingKeys: String, CodingKey { case mailboxId = "mailbox_id", registered, depositTokenCount = "deposit_token_count" }
    public init(mailboxId: String, registered: Bool = true, depositTokenCount: Int = 0) {
        self.mailboxId = mailboxId; self.registered = registered; self.depositTokenCount = depositTokenCount
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mailboxId = try c.decode(String.self, forKey: .mailboxId); registered = try c.dec(.registered, true); depositTokenCount = try c.dec(.depositTokenCount, 0)
    }
}

public struct InboxItemMeta: Codable, Sendable, Equatable {
    public var itemId: String, createdAt: Int64, expiresAt: Int64, totalBytes: Int64, sealedHeader: String, parts: [PartLayout]
    enum CodingKeys: String, CodingKey { case itemId = "item_id", createdAt = "created_at", expiresAt = "expires_at", totalBytes = "total_bytes", sealedHeader = "sealed_header", parts }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemId = try c.decode(String.self, forKey: .itemId); createdAt = try c.dec(.createdAt, 0); expiresAt = try c.dec(.expiresAt, 0)
        totalBytes = try c.dec(.totalBytes, 0); sealedHeader = try c.decode(String.self, forKey: .sealedHeader); parts = try c.dec(.parts, [])
    }
}

public struct InboxPreview: Sendable, Equatable {
    public let itemId: String, createdAt: Int64, expiresAt: Int64, totalBytes: Int64, cached: Bool, manifest: Manifest
}

public struct InboxWatchEvent: Codable, Sendable, Equatable {
    public var itemId: String, totalBytes: Int64, createdAt: Int64, expiresAt: Int64
    enum CodingKeys: String, CodingKey { case itemId = "item_id", totalBytes = "total_bytes", createdAt = "created_at", expiresAt = "expires_at" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemId = try c.decode(String.self, forKey: .itemId); totalBytes = try c.dec(.totalBytes, 0); createdAt = try c.dec(.createdAt, 0); expiresAt = try c.dec(.expiresAt, 0)
    }
}

public struct SendResult: Codable, Sendable, Equatable {
    public var mode: String, msgId: String, itemId: String, roomId: String, totalBytes: Int64, expiresAt: Int64
    enum CodingKeys: String, CodingKey { case mode, msgId = "msg_id", itemId = "item_id", roomId = "room_id", totalBytes = "total_bytes", expiresAt = "expires_at" }
    public init(mode: String, msgId: String, itemId: String = "", roomId: String = "", totalBytes: Int64, expiresAt: Int64 = 0) {
        self.mode = mode; self.msgId = msgId; self.itemId = itemId; self.roomId = roomId; self.totalBytes = totalBytes; self.expiresAt = expiresAt
    }
}

public struct OfferReadyInfo: Sendable, Equatable {
    public let roomId: String, displayCode: String, mode: Int, purpose: String, pairUri: String, expiresAt: Int64
}

public enum RoomJoinOutcome: Sendable {
    case paired(DeviceCard)
    case received(ReceivedParcel)
}

public enum DeliveryMode {
    public static let auto = "auto", spool = "spool", pipe = "pipe"
}

public struct PairOptions: Sendable {
    public var mode: Int, label: String, includeRelay: Bool, ttlSec: Int
    public var onOfferReady: (@Sendable (OfferReadyInfo) async throws -> Void)?
    public var onSASInput: (@Sendable () async throws -> String)?
    public var onSASDisplay: (@Sendable (String) -> Void)?
    /// Mandatory on Responder when `mode == 2` (`commit_sas_x25519`); fails closed before `M2` if `nil`.
    public var onSASConfirm: (@Sendable (String) async throws -> Bool)?
    public var onProgress: (@Sendable (TransferEvent) -> Void)?

    public init(
        mode: Int = SyncHandshake.modeQrOob, label: String = "", includeRelay: Bool = false, ttlSec: Int = 300,
        onOfferReady: (@Sendable (OfferReadyInfo) async throws -> Void)? = nil,
        onSASInput: (@Sendable () async throws -> String)? = nil,
        onSASDisplay: (@Sendable (String) -> Void)? = nil,
        onSASConfirm: (@Sendable (String) async throws -> Bool)? = nil,
        onProgress: (@Sendable (TransferEvent) -> Void)? = nil
    ) {
        self.mode = mode; self.label = label; self.includeRelay = includeRelay; self.ttlSec = ttlSec
        self.onOfferReady = onOfferReady; self.onSASInput = onSASInput; self.onSASDisplay = onSASDisplay
        self.onSASConfirm = onSASConfirm; self.onProgress = onProgress
    }
}

public struct SendOptions: SendOptionsAlias {
    // wait
}
