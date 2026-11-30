import Combine
import CoreData
import Foundation
import SwiftData

#if os(macOS)
typealias NoteAttachmentFileStore = AttachmentFileStore

#else
typealias NoteAttachmentFileStore = Any
#endif

private struct NoteReplicaSnapshot: Equatable {
    let id: UUID
    let title: [UInt16]
    let body: [UInt16]
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?
    let deletionGroupID: UUID?
    let deletedAttachmentIDsRaw: String?
    let tagsRaw: String
    let content: Data?
    let contentFormat: Int
    let plainText: String
    let imageCount: Int
    let fileCount: Int
    let firstFileName: String?
    let taskID: UUID?
    let revision: Int64
    let revisionID: UUID?

    init(_ note: NoteItem) {
        id = note.id
        title = Array(note.title.utf16)
        body = Array(note.body.utf16)
        createdAt = note.createdAt
        updatedAt = note.updatedAt
        deletedAt = note.deletedAt
        deletionGroupID = note.deletionGroupID
        deletedAttachmentIDsRaw = note.deletedAttachmentIDsRaw
        tagsRaw = note.tagsRaw
        content = note.content
        contentFormat = note.contentFormat
        plainText = note.plainText
        imageCount = note.imageCount
        fileCount = note.fileCount
        firstFileName = note.firstFileName
        taskID = note.taskID
        revision = note.revision
        revisionID = note.revisionID
    }
}

private struct PresentationIndex {
    let revision: UInt64
    let ordered: [NoteItem]
}

private enum NoteReplicaMutationError: LocalizedError {
    case missingReplica(UUID)
    case notRecentlyDeleted(UUID)
    case attachmentOwnersDisagree(UUID)

    var errorDescription: String? {
        switch self {
        case let .missingReplica(id):
            "The note replicas for \(id.uuidString) could not be loaded safely."
        case let .notRecentlyDeleted(id):
            "The note \(id.uuidString) is not in Recently Deleted."
        case .attachmentOwnersDisagree:
            "Copies of this attachment belong to different notes, so it can’t be removed safely. Refresh and try again."
        }
    }
}

#if os(macOS)
/// Every stored field of an attachment row, bytes included.
private struct NoteAttachmentReplicaSnapshot: Equatable {
    let id: UUID
    let noteID: UUID
    let originalFilename: [UInt16]
    let contentTypeIdentifier: [UInt16]
    let byteCount: Int64
    let sortIndex: Int64
    let contentDigest: [UInt16]
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?
    let payload: Data?

    init(_ row: NoteAttachment) {
        id = row.id
        noteID = row.noteID
        originalFilename = Array(row.originalFilename.utf16)
        contentTypeIdentifier = Array(row.contentTypeIdentifier.utf16)
        byteCount = row.byteCount
        sortIndex = row.sortIndex
        contentDigest = Array(row.contentDigest.utf16)
        createdAt = row.createdAt
        updatedAt = row.updatedAt
        deletedAt = row.deletedAt
        payload = row.payload
    }
}

private struct NotePresentationSnapshot {
    let notes: [NoteItem]
    let attachments: [NoteAttachment]
}

private enum NotePersistenceRefreshOutcome {
    case persisted
    case persistedButRefreshFailed(String)
    case failed(String)
}
#endif

/// Local-first store for notes, sharing the same CloudKit-backed container as
/// tasks. It follows the same invariants as `TaskStore`: deduplicate physical
/// replicas only for presentation, apply mutations to every replica, replace
/// the long-lived `ModelContext` after a CloudKit import, and hold a bounded
/// `ProcessInfo` activity assertion around export/import windows so the
/// `LSUIElement` Mac app does not nap while Core Data is mirroring.
@MainActor
final class NoteStore: ObservableObject {
    #if DEBUG
    /// Counts real stored-document decodes by UUID. Warm session reuse must
    /// not decode the same document again just to reopen its page.
    var documentDecodeCountByIDForTesting: [UUID: Int] = [:]
    #endif
    /// S10 chooses the same oldest physical creation date as the registry.
    /// Keep this with the published snapshot, rather than fetching per row.
    private(set) var itemWritingIDs: [UUID: UUID] = [:]
    @Published private(set) var notes: [NoteItem] = [] {
        didSet { presentationIndex = nil; presentationByID = nil; tagInventory = nil }
    }
    /// One value record per presented note (`NoteRecord`), brought up to date before `revision`
    /// moves: per changed id after a plain commit, in one pass after a reload. Views and page
    /// models read these, never the `NoteItem`s, so no view body holds a model object. A plain
    /// stored property: the revision is what publishes.
    private(set) var records: [UUID: NoteRecord] = [:] {
        didSet { orderedRecordsCache = nil }
    }
    private var orderedRecordsCache: [NoteRecord]?
    #if os(macOS)
    /// The shown file rows of each note as values, in presentation order.
    private(set) var attachmentNamesByNoteID: [UUID: [NoteAttachmentName]] = [:]
    #endif
    #if DEBUG
    /// How many whole passes over the presented notes built records (one per reload).
    private(set) var recordPassCount = 0
    /// How many records were rebuilt one at a time (a plain commit's changed ids).
    private(set) var recordPerIDBuildCount = 0
    /// Test seam: when on, every publish compares the records with the presented rows and keeps
    /// what differs here (design/content-scale-cause.md, risk "a record older than its object").
    static var checksRecordsAtPublish = false
    private(set) var recordCheckFailures: [String] = []
    func resetRecordCheckFailures() { recordCheckFailures = [] }
    #endif
    /// Wired by AtticLibrary to the shared tag inventory. No store scans on save.
    var tagInventoryWillSave: (ModelContext) -> Void = { _ in }
    var tagInventoryDidSave: () -> Void = {}
    /// A reload read every note row: every replica, deleted ones included,
    /// from one committed context. The shared inventory reconciles from
    /// them, and treats a row it holds but is not given as gone, so never
    /// pass a partial or filtered list.
    var tagInventoryDidReload: (_ allRows: [NoteItem]) -> Void = { _ in }
    /// What the store holds is not known from here: a failed save (its
    /// outcome is not proven), a failed reload, an outside import. The shared
    /// inventory rebuilds from the store.
    var tagInventoryNeedsRebuild: () -> Void = {}
    /// `refresh()` ran: a reload after a commit made elsewhere, which may
    /// have changed other kinds too.
    var tagInventoryRefreshed: () -> Void = {}
    private var tagInventory: (counts: [String: Int], rows: [UUID: String])?
    private(set) var tagInventoryBuildCount = 0
    private(set) var tagInventoryNoteReadCount = 0
    #if DEBUG
    /// Whole-store reloads (`reloadModels`): every note and attachment read into a fresh context.
    private(set) var fullNoteReloadCount = 0
    func resetFullNoteReloadCount() { fullNoteReloadCount = 0 }
    /// Test seam: the next N presentation reloads throw before reading (board id undo-unresolved-staging, Notes side).
    var reloadFailures = 0
    /// What the last spent context replaced at the staging entry still held that was not durable (build condition
    /// 5). Empty: replacing it discarded nothing.
    private(set) var lastSpentContextUnsaved: [String]?
    #endif

    /// Warm suggestions read values only, without revisiting the library's
    /// models. Content-only saves do not invalidate this inventory.
    var sharedTagCounts: (() -> [String: Int]?)?
    var tagCounts: [String: Int] {
        if let counts = sharedTagCounts?() { return counts }
        if let inventory = tagInventory { return inventory.counts }
        var counts: [String: Int] = [:], rows: [UUID: String] = [:]
        for record in records.values {
            let raw = record.tagsRaw
            rows[record.id] = raw
            for tag in AtticTag.decode(raw) { counts[tag, default: 0] += 1 }
            tagInventoryNoteReadCount += 1
        }
        tagInventoryBuildCount += 1
        tagInventory = (counts, rows)
        return counts
    }

    /// Compare only this transaction's changed notes with the warmed metadata
    /// snapshot. An equal assignment of tags during replica convergence is
    /// not an invalidation; rollback and imported contexts replace `notes`.
    private func invalidateTagInventory(in transaction: ModelContext) {
        tagInventoryWillSave(transaction)
        guard let inventory = tagInventory else { return }
        if (transaction.insertedModelsArray + transaction.deletedModelsArray).contains(where: { $0 is NoteItem }) {
            tagInventory = nil
            return
        }
        for case let note as NoteItem in transaction.changedModelsArray {
            if note.deletedAt != nil || inventory.rows[note.id] != note.tagsRaw {
                tagInventory = nil
                return
            }
        }
    }

    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var revision: UInt64 = 0
    /// Nil for imports or a commit whose changed note owners cannot be
    /// identified; task-writing search then makes a complete reconciliation.
    private(set) var revisionChangedNoteIDs: Set<UUID>?
    let purgedNoteIDs = PassthroughSubject<Set<UUID>, Never>()
    @Published private(set) var cloudSyncStatus = CloudSyncStatus()
#if os(macOS)
    @Published private(set) var attachmentsByNoteID: [UUID: [NoteAttachment]] = [:]
    @Published private(set) var attachmentFailures: [UUID: String] = [:]
    @Published private(set) var attachmentRetryVersions: [UUID: UInt64] = [:]

#endif

    let container: ModelContainer
    /// The Notes page decides whether an agent edit can reach this note.
    var agentWriteDisposition: (UUID) -> NoteAgentWriteDisposition = { _ in .direct }
    /// Whether an agent Undo may put a note back while it is on screen: only
    /// when its editor holds nothing unsaved. The Notes page decides.
    var agentUndoMayReplaceOnScreen: (UUID) -> Bool = { _ in false }
    /// Told when an agent Undo replaced a note on screen: a clean editor reloads.
    var agentUndoReplacedOnScreen: (UUID) -> Void = { _ in }
    /// Each note's text from just before the agent's last applied write, so a
    /// watched run can show what it added (presentation only). Taken once.
    var agentWriteBases: [UUID: NoteDocument] = [:]
    func takeAgentWriteBase(_ noteID: UUID) -> NoteDocument? { agentWriteBases.removeValue(forKey: noteID) }
    /// Observes the editor's revision check in unit tests; absent in normal use.
    var documentSaveAttempt: ((UUID?, UUID?) -> Void)?
    var documentSaveCommitted: ((UUID?, UUID?) -> Void)?
    /// Controlled read-failure injection; nil in normal use. It throws before
    /// the real auxiliary fetch so tests exercise the caller's error path.
    var auxiliaryFetchWillRead: ((Any.Type) throws -> Void)?
    /// Recovery checkpoints can reference image rows after the note itself
    /// disappears. A failed read must stop purging rather than guess.
    private struct AttachmentProofKey: Equatable {
        let contextGeneration: UInt64
        let familyGeneration: UInt64
        let owner: UUID
        let digest: String
        let byteCount: Int64
        let type: String
    }
    private var attachmentProofContextGeneration: UInt64 = 0
    private var attachmentFamilyGenerations: [UUID: UInt64] = [:]
    private var verifiedByteAvailability: [UUID: (AttachmentProofKey, Bool)] = [:]
    private var verifyingByteAvailability = Set<UUID>()

    private func attachmentProofKey(_ id: UUID) -> AttachmentProofKey? {
        let family = attachmentFamily(id)
        guard let first = family.first, family.allSatisfy({ $0.noteID == first.noteID
            && $0.contentDigest == first.contentDigest && $0.byteCount == first.byteCount
            && $0.contentTypeIdentifier == first.contentTypeIdentifier }) else { return nil }
        return AttachmentProofKey(contextGeneration: attachmentProofContextGeneration,
            familyGeneration: attachmentFamilyGenerations[id, default: 0], owner: first.noteID,
            digest: first.contentDigest, byteCount: first.byteCount, type: first.contentTypeIdentifier)
    }

    /// Invalidate only physical attachment families touched by this transaction,
    /// including payload-only repairs whose metadata and digest did not change.
    private func invalidateAttachmentProofs(in transaction: ModelContext) {
        let changed = transaction.insertedModelsArray + transaction.changedModelsArray + transaction.deletedModelsArray
        invalidateAttachmentProofs(ids: Set(changed.compactMap { ($0 as? NoteAttachment)?.id }))
    }
    private func invalidateAttachmentProofs(ids: Set<UUID>) {
        for id in ids {
            attachmentFamilyGenerations[id, default: 0] &+= 1
            verifiedAttachmentPayloads[id] = nil
            verifiedPayloadGenerations[id] = nil
            verifiedByteAvailability[id] = nil
            verifiedPayloadRecency.removeAll { $0 == id }
        }
    }

    /// nil means verification is pending, rather than pretending that payload
    /// presence proves intact bytes. Agent responses expose that uncertainty.
    func knownAttachmentAvailability(_ id: UUID) -> Bool? {
        guard let key = attachmentProofKey(id) else { return false }
        if cachedVerifiedAttachmentBytes(id) != nil { return true }
        if let known = verifiedByteAvailability[id], known.0 == key { return known.1 }
        if verifyingByteAvailability.insert(id).inserted {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let available = await self.verifiedAttachmentBytes(id) != nil
                self.verifyingByteAvailability.remove(id)
                if self.attachmentProofKey(id) == key {
                    self.verifiedByteAvailability[id] = (key, available)
                }
            }
        }
        return nil
    }

    private(set) var verifiedAttachmentPayloads: [UUID: StagedNoteAttachment] = [:]
    private var verifiedPayloadGenerations: [UUID: AttachmentProofKey] = [:]
    private var verifiedPayloadRecency: [UUID] = []
    static let verifiedPayloadCacheByteLimit = 32 * 1_024 * 1_024
    static let verifiedPayloadCacheCountLimit = 64
    var verifiedPayloadCacheBytes: Int { verifiedAttachmentPayloads.values.reduce(0) { $0 + $1.data.count } }

    func clearVerifiedAttachmentCache() {
        attachmentProofContextGeneration &+= 1
        attachmentFamilyGenerations.removeAll()
        verifiedByteAvailability.removeAll()
        verifiedAttachmentPayloads.removeAll()
        verifiedPayloadGenerations.removeAll()
        verifiedPayloadRecency.removeAll()
    }

    func cacheVerifiedAttachment(_ item: StagedNoteAttachment) {
        guard item.payloadIsVerified else { return }
        verifiedAttachmentPayloads[item.id] = item
        verifiedPayloadGenerations[item.id] = attachmentProofKey(item.id)
        verifiedPayloadRecency.removeAll { $0 == item.id }
        verifiedPayloadRecency.append(item.id)
        while verifiedPayloadCacheBytes > Self.verifiedPayloadCacheByteLimit
            || verifiedAttachmentPayloads.count > Self.verifiedPayloadCacheCountLimit {
            let id = verifiedPayloadRecency.removeFirst()
            verifiedAttachmentPayloads[id] = nil
            verifiedPayloadGenerations[id] = nil
        }
    }

    /// A proof belongs to its attachment family and installed context. This path reads metadata only: external
    /// payload faults and comparisons belong to the background verifier.
    func cachedVerifiedAttachmentBytes(_ id: UUID) -> StagedNoteAttachment? {
        guard let key = attachmentProofKey(id), verifiedPayloadGenerations[id] == key,
              let proof = verifiedAttachmentPayloads[id], proof.payloadIsVerified else { return nil }
        let family = attachmentFamily(id)
        guard let first = family.first, family.allSatisfy({ $0.noteID == first.noteID
            && $0.contentDigest == proof.digest && $0.byteCount == proof.byteCount
            && $0.contentTypeIdentifier == proof.contentTypeIdentifier }) else { return nil }
        verifiedPayloadRecency.removeAll { $0 == id }; verifiedPayloadRecency.append(id)
        return proof
    }

    func verifiedAttachmentBytes(_ id: UUID, allowMaterialized: Bool = true) async -> StagedNoteAttachment? {
        if let cached = cachedVerifiedAttachmentBytes(id) { return cached }
        let family = attachmentFamily(id)
        guard let first = family.first,
              family.allSatisfy({ $0.noteID == first.noteID && $0.contentDigest == first.contentDigest
                  && $0.byteCount == first.byteCount && $0.contentTypeIdentifier == first.contentTypeIdentifier }) else { return nil }
        guard let keyAtRead = attachmentProofKey(id) else { return nil }
        let owner = first.noteID
        let digest = first.contentDigest, count = first.byteCount, name = first.originalFilename, type = first.contentTypeIdentifier
        let container = self.container, files = attachmentFileStore
        let reference = AttachmentFileReference(first, includePayload: false)
        let verified = await Task.detached(priority: .utility) { () -> (StagedNoteAttachment, Bool)? in
            // Never transfer live models or fault their external payloads on main.
            let context = ModelContext(container)
            guard let rows = try? context.fetch(FetchDescriptor<NoteAttachment>(predicate: #Predicate { $0.id == id })),
                  !rows.isEmpty, rows.allSatisfy({ $0.noteID == owner && $0.contentDigest == digest
                    && $0.byteCount == count && $0.contentTypeIdentifier == type }) else { return nil }
            let payloads = rows.compactMap(\.payload)
            let data: Data?
            if let payload = payloads.first {
                guard payloads.allSatisfy({ $0 == payload }) else { return nil }
                data = payload
            } else if allowMaterialized, let url = try? await files.verifiedMaterializedURL(for: reference) {
                data = try? Data(contentsOf: url)
            } else { data = nil }
            guard let data else { return nil }
            let item = StagedNoteAttachment(id: id, filename: name, contentTypeIdentifier: type,
                byteCount: count, digest: digest, data: data)
            return item.payloadIsVerified ? (item, !payloads.isEmpty) : nil
        }.value
        let currentFamily = attachmentFamily(id)
        guard let (proof, storedPayload) = verified, attachmentProofKey(id) == keyAtRead, !currentFamily.isEmpty,
              currentFamily.allSatisfy({ $0.noteID == owner && $0.contentDigest == digest
                && $0.byteCount == count && $0.contentTypeIdentifier == type }) else { return nil }
        // A materialized fallback is readable, but cannot prove a handoff
        // into the saved document's rows for synchronous retirement.
        if storedPayload { cacheVerifiedAttachment(proof) }
        verifiedByteAvailability[id] = (keyAtRead, true)
        return proof
    }

#if os(macOS)
    /// The byte authority survives its presentation facade. A released store
    /// still owns durable documents and recovery copies in a shared file root.
    @MainActor
    private final class AttachmentRetentionSource {
        let container: ModelContainer
        var recoveryIDs: () throws -> Set<UUID> = { [] }
        var durableRecoveryIDs: (() async throws -> Set<UUID>)?
        var recoveryGeneration = UUID()

        init(container: ModelContainer) { self.container = container }

        func retainedIDs() async -> AttachmentByteOwnership? {
            do {
                let generation = recoveryGeneration
                var ids = try await NoteStore.readDurableAttachmentIDs(in: container)
                guard !Task.isCancelled else { return nil }
                if let durableRecoveryIDs {
                    ids.formUnion(try await durableRecoveryIDs())
                } else {
                    ids.formUnion(try recoveryIDs())
                }
                guard !Task.isCancelled else { return nil }
                let retained = ids
                return AttachmentByteOwnership(ids: retained) { [self] in
                    guard recoveryGeneration == generation, let current = try? recoveryIDs() else { return false }
                    return current.isSubset(of: retained)
                }
            } catch { return nil }
        }
    }
    private let attachmentRetentionSource: AttachmentRetentionSource
    var recoveryReferencedAttachmentIDs: () throws -> Set<UUID> {
        get { attachmentRetentionSource.recoveryIDs }
        set {
            attachmentRetentionSource.recoveryIDs = newValue
            attachmentRetentionSource.durableRecoveryIDs = nil
            attachmentRetentionSource.recoveryGeneration = UUID()
        }
    }
    var recoveryReferencedAttachmentIDsDurably: (() async throws -> Set<UUID>)? {
        get { attachmentRetentionSource.durableRecoveryIDs }
        set {
            attachmentRetentionSource.durableRecoveryIDs = newValue
            attachmentRetentionSource.recoveryGeneration = UUID()
        }
    }
#else
    var recoveryReferencedAttachmentIDs: () throws -> Set<UUID> = { [] }
#endif
    var recoveryProtectedRevisionIDs: () throws -> Set<UUID> = { [] }
#if os(macOS)
    private let attachmentFileStore: AttachmentFileStore
#endif
    private var context: ModelContext
    /// A successful save keeps this context alive. Reuse the capability check
    /// for identical bytes instead of decoding every replica on each autosave.
    // Keep only the attachment placements needed by admission and removal,
    // not another copy of each decoded note body. Exact bytes and revision
    // still invalidate the proof even when an external writer reuses a token.
    var documentReplicaCapabilityCache: [ObjectIdentifier: (revisionID: UUID?, content: Data, editable: Bool,
                                                           attachmentBlocks: [NoteBlock], hasTaskNote: Bool)] = [:]
    var pendingEditFetchCount = 0
    /// Test seam for a failed destructive-retention scan. Presentation reads
    /// continue to use their own deduplicated query.
    var pendingEditRetentionRowsOverride: ((UUID) throws -> [NotePendingEdit])?
    private(set) var documentReplicaDecodeCount = 0
    func countDocumentReplicaDecode() { documentReplicaDecodeCount += 1 }
    private var presentationIndex: PresentationIndex?
    private var presentationByID: [UUID: NoteItem]?
    private let now: () -> Date
    weak var commandLibrary: AtticLibrary?
    private let persist: (ModelContext) throws -> Void
    /// Versions held by an open browser or a restore's Undo ticket.
    var historyRetainedVersionIDs = Set<UUID>()
    #if DEBUG
    var s7FailNextRestoreForUITesting = false
    #endif
    private let makeFreshContext: () throws -> ModelContext
    private(set) var remoteChangeObservation: AnyCancellable?
    private(set) var cloudKitEventObservation: AnyCancellable?
    private(set) var cloudImportRefreshTask: Task<Void, Never>?
    private var cloudSyncProtection = CloudSyncProtectionState()
#if os(macOS)
    private(set) var exportActivityToken: NSObjectProtocol?
    private(set) var importActivityToken: NSObjectProtocol?
    private(set) var exportActivityTimeoutTask: Task<Void, Never>?
    private(set) var importActivityTimeoutTask: Task<Void, Never>?
    private var attachmentReconciliationTask: Task<Void, Never>?
    /// Cancellation does not finish a suspended actor call. Keep every pass
    /// and post-save unlink until it returns, including superseded passes.
    private var attachmentFileTasks: [UUID: Task<Void, Never>] = [:]
    #if ATTIC_OPERATION_CRASH_TESTS
    /// Barrier for proving that drains include superseded work before IO.
    var attachmentReconciliationWillBegin: (() async -> Void)?
    #endif
    private var attachmentReconciliationGeneration: UInt64 = 0
    private var reconciledAttachmentSignature: Int?
    /// Test/diagnostic seam: how many full metadata reconciliations ran.
    private(set) var attachmentReconciliationPasses = 0
    var attachmentReconciliationLog: (String) -> Void = { NSLog("%@", $0) }

    /// Test/diagnostic seam: drain all file work before releasing its root.
    func waitForAttachmentReconciliation() async {
        while !attachmentFileTasks.isEmpty {
            let pending = Array(attachmentFileTasks.values)
            for task in pending { await task.value }
        }
    }
    private static let cloudSyncActivityTimeout: Duration = .seconds(120)
#endif

    init(
        container: ModelContainer,
        now: @escaping () -> Date = Date.init,
        persist: @escaping (ModelContext) throws -> Void = { try $0.save() },
        attachmentFileStore: NoteAttachmentFileStore? = nil,
        makeFreshContext: (() throws -> ModelContext)? = nil
    ) {
        self.container = container
#if os(macOS)
        let resolvedAttachmentFileStore = attachmentFileStore ?? AttachmentFileStore()
        self.attachmentFileStore = resolvedAttachmentFileStore
        attachmentRetentionSource = AttachmentRetentionSource(container: container)
#endif
        context = Self.makeStoreContext(container)
        self.now = now
        self.persist = persist
        let contextFactory = makeFreshContext ?? { ModelContext(container) }
        self.makeFreshContext = {
            let fresh = try contextFactory()
            #if os(macOS)
            try WorkspaceLegacyBridge.registerContext(fresh, captureScopes: false)
            #endif
            return fresh
        }
#if os(macOS)
        if let coordinator = try? WorkspaceLegacyBridge.coordinator(for: container) {
            resolvedAttachmentFileStore.registerWriter(coordinator.ownership)
        }
        resolvedAttachmentFileStore.registerByteOwners(UUID()) { [weak self, source = attachmentRetentionSource] in
            guard let owner = self else { return await source.retainedIDs() }
            return await owner.retainedAttachmentIDsForFiles()
        }
#endif
        refresh()
        observeRemoteChanges()
        observeCloudKitEvents()
    }

#if os(macOS)
    /// Test observer for the actual retention-provider decoding worker.
    var retentionDecodeObserver: (@Sendable () -> Void)?
    var retentionContentReadObserver: (@Sendable (NoteDocumentRetentionSnapshot.Owner) -> Void)?

    private static func readDurableAttachmentIDs(in container: ModelContainer,
        observeDecode: (@Sendable () -> Void)? = nil,
        observeRead: (@Sendable (NoteDocumentRetentionSnapshot.Owner) -> Void)? = nil) async throws -> Set<UUID> {
        try await Task.detached(priority: .utility) {
            let workerContext = ModelContext(container)
            let snapshot = try NoteDocumentRetentionSnapshot.read(in: workerContext, observeRead: observeRead)
            var ids = try snapshot.attachmentIDs(observeDecode: observeDecode)
            ids.formUnion(try workerContext.fetch(WholeTableRead.all(NoteAttachment.self)).map(\.id))
            return ids
        }.value
    }

    private func retainedAttachmentIDsForFiles() async -> AttachmentByteOwnership? {
        do {
            while !Task.isCancelled {
                // A worker context sees durable rows only. Pending ownership
                // must keep all bytes, without faulting external blobs on main.
                guard !context.hasChanges else { return nil }
                let generation = revision
                let context = self.context
                let recoveryGeneration = attachmentRetentionSource.recoveryGeneration
                let container = self.container
                let observer = retentionDecodeObserver, readObserver = retentionContentReadObserver
                var ids = try await Self.readDurableAttachmentIDs(in: container,
                    observeDecode: observer, observeRead: readObserver)
                // Retry this requested sweep with fresh ownership if a save
                // crossed the worker. Never authorize destruction from stale
                // results or leave cleanup waiting for another unrelated event.
                guard !Task.isCancelled else { return nil }
                guard self.context === context, revision == generation else { continue }
                guard !context.hasChanges else { return nil }
                if let durableRecovery = recoveryReferencedAttachmentIDsDurably {
                    ids.formUnion(try await durableRecovery())
                } else {
                    ids.formUnion(try recoveryReferencedAttachmentIDs())
                }
                // A released controller requires a fresh journal read. Saves,
                // imports or a replacement controller may cross that await.
                guard !Task.isCancelled else { return nil }
                guard self.context === context, revision == generation,
                      attachmentRetentionSource.recoveryGeneration == recoveryGeneration else { continue }
                guard !context.hasChanges else { return nil }
                let retained = ids
                // The provider may be this facade's last owner. Keep it alive
                // until every awaited inventory is validated together.
                return AttachmentByteOwnership(ids: retained) { [self] in
                    guard self.context === context, !context.hasChanges,
                          self.revision == generation,
                          self.attachmentRetentionSource.recoveryGeneration == recoveryGeneration,
                          let current = try? self.recoveryReferencedAttachmentIDs() else { return false }
                    return current.isSubset(of: retained)
                }
            }
            return nil
        } catch { return nil }
    }
#endif

    @discardableResult
    func create(id: UUID = UUID(), title: String = "", body: String = "") -> NoteItem? {
        let normalizedTitle = Self.normalizedTitle(title)
        guard !normalizedTitle.isEmpty || Self.hasMeaningfulBody(body) else { return nil }

        // An id that belongs to a note in Recently Deleted is never reused: a
        // live replica beside deleted ones would make the copies disagree and
        // could resurrect the deleted note's attachments. A draft that reserved
        // that id simply gets a new note (callers adopt the returned id).
        var resolvedID = id
        if let existing = try? storedNotesIncludingDeleted(matching: id),
           existing.contains(where: { $0.deletedAt != nil }) {
            resolvedID = UUID()
        }
        let document = NoteDocument(blocks: [.text(normalizedTitle)] + body.components(separatedBy: "\n").map { .text($0) })
        guard case let .success((noteID, _)) = createDocumentNote(id: resolvedID, document: document) else { return nil }
        return note(withID: noteID)
    }

    /// Plain-text caller API, using the same validated document writer as the editor.
    @discardableResult
    func update(_ note: NoteItem, title: String? = nil, body: String? = nil) -> Bool {
        let nextTitle = title ?? note.title, nextBody = body ?? note.body
        guard !nextTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !nextBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let loaded = loadDocument(noteID: note.id), let base = loaded.content.document else { return false }
        do {
            let document = try NoteAgentTextParser.document(title: title ?? NoteTextExport.agentTitle(base),
                body: body ?? NoteTextExport.agentBody(base), base: base)
            guard case .success = saveDocument(noteID: note.id, document: document, baseRevisionID: loaded.revisionID) else { return false }
            return true
        } catch { recordError(error.localizedDescription); return false }
    }

    /// Tags are metadata: setting them does not move the note in the
    /// newest-first list (its `updatedAt` is kept), on every replica.
    @discardableResult
    func setTags(_ tags: [String], for note: NoteItem) -> Bool {
        guard prepareNoteEdit() else { return false }
        guard let note = notes.first(where: { $0.id == note.id }) else { return false }
        let encoded = AtticTag.encode(tags)
        let retainedEdits = RetainedNoteEdits()
        do {
            let replicas = try storedNotes(matching: note.id)
            guard replicas.contains(where: { $0.tagsRaw != encoded }) else { return true }
            retainedEdits.capture(replicas)
            retainedEdits.capture([note])
            WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
            for replica in replicas { replica.tagsRaw = encoded }
        } catch {
            rollback(retaining: retainedEdits)
            lastErrorMessage = error.localizedDescription
            return false
        }
        return save(retaining: retainedEdits)
    }

    /// Moves a note to Recently Deleted. Every replica is marked; the note's
    /// attachment rows, their bytes and their files are left exactly as they
    /// are, so a restore brings everything back. An import still copying into
    /// this note is refused when it finishes, as before.
    @discardableResult
    func delete(_ note: NoteItem) -> Bool {
        guard prepareNoteEdit() else { return false }
        // Only the id crosses `beginItemDeletion`, which settles editors through this store and may replace its context.
        let noteID = note.id
        guard notes.contains(where: { $0.id == noteID }) else { return false }
        guard let release = beginItemDeletion(noteID: noteID) else { return false }
        defer { release() }
        do {
            if let taskID = try WorkspaceItemLifecycle.taskOwner(noteID: noteID, in: context) {
                try TaskStore.stageItemDeletion(in: context, taskID: taskID, timestamp: now())
            } else {
                try WorkspaceItemLifecycle.stageWritingDeletion(try storedNotesIncludingDeleted(matching: noteID),
                    group: UUID(), timestamp: now(), in: context)
            }
        } catch {
            context.rollback(); lastErrorMessage = error.localizedDescription; return false
        }
        var index = presentationByID
        notes.removeAll { $0.id == noteID }
        index?[noteID] = nil
        presentationByID = index
        records[noteID] = nil
#if os(macOS)
        attachmentsByNoteID[noteID] = nil
        attachmentNamesByNoteID[noteID] = nil
#endif
        guard save() else { return false }
        WorkspaceItemLifecycle.didCommit(in: container)
        return true
    }

    /// Exact inverse of restoring a pre-group independent note deletion.
    /// This is not a user Delete route; it must not hide the surviving task.
    func deleteRestoredLegacyNote(noteID: UUID) -> Bool {
        guard prepareNoteEdit() else { return false }
        do {
            let rows = try storedNotesIncludingDeleted(matching: noteID)
            guard rows.contains(where: { $0.deletedAt == nil }) else { return false }
            try WorkspaceItemLifecycle.stageWritingDeletion(rows, group: UUID(), timestamp: now(), in: context)
        } catch { context.rollback(); lastErrorMessage = error.localizedDescription; return false }
        guard save() else { return false }
        WorkspaceItemLifecycle.didCommit(in: container)
        return true
    }

    /// Notes in Recently Deleted, newest deletion first.
    func recentlyDeletedNotes() -> [DeletedItemSummary] {
        do {
            let freshContext = try makeFreshContext()
            let deletedRows = try freshContext.fetch(FetchDescriptor<NoteItem>(
                predicate: #Predicate { $0.deletedAt != nil }
            ))
            // Resolved over every replica of each id, live ones included: a
            // note is listed only when the replica the list would show is the
            // deleted one (the rule `AtticLibrary.state` and restore use).
            let deletedIDs = Array(Set(deletedRows.map(\.id)))
            let deleted = try freshContext.fetch(FetchDescriptor<NoteItem>(
                predicate: #Predicate { deletedIDs.contains($0.id) }
            ))
#if os(macOS)
            let attachmentNoteIDs = try freshContext.fetch(WholeTableRead.all(NoteAttachment.self)).map(\.noteID)
            var attachmentCounts: [UUID: Int] = [:]
            for noteID in attachmentNoteIDs { attachmentCounts[noteID, default: 0] += 1 }
#else
            let attachmentCounts: [UUID: Int] = [:]
#endif
            return visibleUniqueNotes(from: deleted).compactMap { note -> DeletedItemSummary? in
                guard let deletedAt = note.deletedAt else { return nil }
                let title = note.title.isEmpty
                    ? String(note.body.split(whereSeparator: \.isNewline).first ?? "")
                    : note.title
                return DeletedItemSummary(
                    ref: AtticItemRef(.note, note.id),
                    title: title,
                    deletedAt: deletedAt,
                    includedCount: attachmentCounts[note.id] ?? 0,
                    retentionStart: deletedAt
                )
            }
            .sorted { lhs, rhs in
                lhs.deletedAt != rhs.deletedAt
                    ? lhs.deletedAt > rhs.deletedAt
                    : lhs.ref.id.uuidString < rhs.ref.id.uuidString
            }
        } catch {
            lastErrorMessage = error.localizedDescription
            return []
        }
    }

    /// Brings a note back with its attachments, on every replica, in one
    /// save. Its place in the list is where it was (its `updatedAt` is kept).
    @discardableResult
    func restoreDeleted(noteID: UUID, staging: ((ModelContext) throws -> Void)? = nil) -> Bool {
        restoreDeletedNote(noteID: noteID, staging: staging) != nil
    }

    /// `restoreDeleted`, returning what this call brought back (nil when refused). The result is this call's own,
    /// so a restore nested in its refresh callbacks cannot change it.
    func restoreDeletedNote(noteID: UUID, staging: ((ModelContext) throws -> Void)? = nil) -> RestoredNote? {
        guard prepareNoteEdit() else { return nil }
        let retainedEdits = RetainedNoteEdits()
        var separated = false
        var owner: UUID?
        do {
            let replicas = try storedNotesIncludingDeleted(matching: noteID)
            guard replicas.contains(where: { $0.deletedAt != nil }) else {
                throw NoteReplicaMutationError.notRecentlyDeleted(noteID)
            }
            retainedEdits.capture(replicas, includingDocument: true)
            // Read once, before anything is staged or saved: a save may replace the context these rows belong to.
            owner = replicas.first?.taskID
            let groups = Set(replicas.compactMap(\.deletionGroupID))
            if !groups.isEmpty {
                guard groups.count == 1, let group = groups.first else { throw WorkspaceFoundationError.conflict }
                try WorkspaceItemLifecycle.stageRestore(group: group, timestamp: now(), in: context)
                try staging?(context)
                guard save(retaining: retainedEdits) else { return nil }
                let restored = RestoredNote(separate: false, group: group, owner: owner)
                // The commit step refreshes this store when it reaches it; only a store it misses refreshes itself.
                if !WorkspaceItemLifecycle.didCommitRefreshes(self, in: container) { refresh() }
                WorkspaceItemLifecycle.didCommit(in: container)
                return restored
            }
            WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
            // § 2.7.2: a task's note restored while the task has a newer own
            // note returns as an ordinary note, materialized, in this save.
            separated = try stageSeparationIfTaskHasNewerNote(noteID: noteID, replicas: replicas)
            for replica in replicas where !separated {
                guard let bytes = replica.content, case let .editable(document) = NoteContentCodec.decode(bytes) else {
                    if context.container.schema.entities.contains(where: { $0.name == "TaskNoteAssociation" }),
                       try context.fetch(FetchDescriptor<TaskNoteAssociation>()).contains(where: { $0.noteID == noteID && $0.detachedPreservationID != nil }) {
                        throw NoteDocumentStoreError.readOnly
                    }
                    continue
                }
                let materialized = try WorkspaceRestoreNormalization.materialization(document, noteID: noteID, in: context)
                let normalized = try materialized?.document ?? WorkspaceRestoreNormalization.document(document, noteID: noteID, in: context)
                if let materialized { replica.tags = materialized.tags }
                if normalized != document {
                    Self.stageDocumentContent(try PreparedNoteDocument(normalized), format: normalized.format,
                        on: [replica], timestamp: currentDate, revision: replica.revision, revisionID: UUID(), in: context)
                }
            }
            WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
            for replica in replicas {
                replica.deletedAt = nil
                replica.deletedAttachmentIDsRaw = nil
            }
            try staging?(context)
        } catch {
            rollback(retaining: retainedEdits)
            lastErrorMessage = error.localizedDescription
            return nil
        }
        guard save(retaining: retainedEdits) else { return nil }
        let restored = RestoredNote(separate: separated, group: nil, owner: owner)
#if os(macOS)
        // Reconcile the returning attachments' files in full on the reload.
        reconciledAttachmentSignature = nil
#endif
        do {
            try reloadModels()
        } catch {
            lastErrorMessage = "Restored, but the list could not be refreshed: \(error.localizedDescription)"
        }
        return restored
    }

    /// What a successful `restoreDeletedNote` brought back, read from the
    /// rows it restored, before its save.
    /// `group` is the deletion group it restored, nil for a pre-group
    /// independent deletion; `owner` is the task the note belonged to;
    /// `separate` says it returned as an ordinary note (§ 2.7.2: the task had
    /// a newer own note). An Undo for the restore is built from this, never
    /// from a read taken before the restore's entry.
    struct RestoredNote: Equatable {
        let separate: Bool
        let group: UUID?
        let owner: UUID?
    }

    /// Stages the "task has a newer note" restore (§ 2.7.2, § 2.12): every
    /// replica becomes ordinary (block 0 the task's title, `taskNote`
    /// removed, the task's tags copied), its task link and open
    /// associations are cleared, all in the caller's one save. False (and
    /// nothing staged) when the note's task has no other live own note.
    private func stageSeparationIfTaskHasNewerNote(noteID: UUID, replicas: [NoteItem]) throws -> Bool {
        let owners = Set(replicas.compactMap(\.taskID))
        guard owners.count == 1, let taskID = owners.first,
              context.container.schema.entities.contains(where: { $0.name == "TaskNoteAssociation" }) else { return false }
        let others = try context.fetch(FetchDescriptor<NoteItem>(predicate: #Predicate { $0.taskID == taskID && $0.deletedAt == nil }))
            .filter { $0.id != noteID }
        guard !others.isEmpty else { return false }
        let preservation = try WorkspaceTaskNoteMaterializer.preservation(taskID: taskID, in: context)
        let now = currentDate
        for replica in replicas {
            guard let bytes = replica.content, case let .editable(document) = NoteContentCodec.decode(bytes) else {
                // Unreadable or newer-format bytes are never rewritten.
                throw NoteDocumentStoreError.readOnly
            }
            let materialized = try WorkspaceTaskNoteMaterializer.materialize(document, taskID: taskID, preservation: preservation)
            let ordinary = materialized.document
            Self.stageDocumentContent(try PreparedNoteDocument(ordinary), format: ordinary.format,
                on: [replica], timestamp: now, revision: replica.revision, revisionID: UUID(), in: context)
            if replica.tags.isEmpty { replica.tags = materialized.tags }
            replica.taskID = nil
            replica.associationGeneration += 1
        }
        let links = try context.fetch(FetchDescriptor<TaskNoteAssociation>(predicate: #Predicate { $0.noteID == noteID && $0.detachedAt == nil }))
        WorkspaceLegacyBridge.prepareMutations(links, in: context)
        for link in links {
            link.detachedAt = now
            link.noteGeneration += 1
        }
        return true
    }

    /// S10 "Keep as Separate Note": another live note claiming a task
    /// becomes an ordinary note (materialized as § 2.12 says), in one gated
    /// save. Refused when the task has no other live own note.
    @discardableResult
    func keepAsSeparateNote(noteID: UUID) -> Bool {
        guard prepareNoteEdit() else { return false }
        do {
            let replicas = try storedNotesIncludingDeleted(matching: noteID)
            guard !replicas.isEmpty, replicas.allSatisfy({ $0.deletedAt == nil }) else {
                throw NoteDocumentStoreError.noteMissing(noteID)
            }
            WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
            guard try stageSeparationIfTaskHasNewerNote(noteID: noteID, replicas: replicas) else {
                throw NoteDocumentStoreError.saveFailed(String(localized: "This is the task's only note."))
            }
        } catch {
            context.rollback()
            lastErrorMessage = error.localizedDescription
            return false
        }
        guard save() else { return false }
        do { try reloadModels() } catch {
            lastErrorMessage = "Saved, but the list could not be refreshed: \(error.localizedDescription)"
        }
        return true
    }

    /// Removes for good the notes deleted before `cutoff`, with their
    /// attachment rows and private files. A note is purged only when every
    /// replica agrees and its attachments are exactly what the delete hid
    /// (none added or changed after it, replicas identical); anything else
    /// keeps it. Returns the purged ids. `alongside` stages dependent
    /// removals (their links) in the same context, so they are saved with
    /// the notes or not at all; if it throws, nothing is purged.
    ///
    /// `confirmed` (emptying Recently Deleted by hand) limits the purge to
    /// the notes the person was shown, each with the deletion time it had
    /// then; a note deleted since, or deleted again, stays.
    @discardableResult
    func purgeDeleted(
        before cutoff: Date,
        confirmed: [UUID: Date]? = nil,
        alongside: ((ModelContext, Set<UUID>) throws -> Void)? = nil
    ) -> Set<UUID> {
        guard prepareNoteEdit() else { return [] }
        var purgedIDs = Set<UUID>()
#if os(macOS)
        var references: [AttachmentFileReference] = []
#endif
        do {
            // Eligibility and the writer baseline must describe the same
            // fresh physical family, including rows another context removed
            // since the previous attempt.
            // Install the fresh context and its presentation together, even
            // when every family is retained. A no-op purge must not leave
            // presented notes belonging to the previous staging context.
            try reloadModels()
            let deleted = try context.fetch(FetchDescriptor<NoteItem>(
                predicate: #Predicate { $0.deletedAt != nil }
            ))
            let expiredIDs = Set(deleted.filter { ($0.deletedAt ?? .distantFuture) < cutoff }.map(\.id))
            let preserved = try WorkspacePurge.preservationOwners(in: context)
#if os(macOS)
            let circles = try TaskStore.circleRemovedRoots(in: context)
            let redirectNotes = WorkspaceItemLifecycle.has("TaskNoteAssociation", in: context)
                ? Set(try context.fetch(FetchDescriptor<TaskNoteAssociation>()).filter {
                    circles.contains($0.taskID) && $0.detachedAt != nil && $0.detachedPreservationID != nil
                }.map(\.noteID)) : []
#else
            let redirectNotes = Set<UUID>()
#endif
            for id in expiredIDs {
                guard !preserved.contains(.init(entity: .note, id: id)), !redirectNotes.contains(id) else { continue }
                let replicas = try storedNotesIncludingDeleted(matching: id)
                guard let first = replicas.first, first.deletedAt.map({ $0 < cutoff }) == true else { continue }
                if let group = first.deletionGroupID {
                    // A writing endpoint of a task group never enters the
                    // independent collector, even if its task is divergent.
                    let groupedTasks = WorkspaceItemLifecycle.has("TaskItem", in: context) ? try context.fetch(WholeTableRead.all(TaskItem.self)).filter { $0.deletionGroupID == group } : []
                    let groupedNotes = try context.fetch(WholeTableRead.all(NoteItem.self)).filter { $0.deletionGroupID == group }
                    guard groupedTasks.isEmpty, Set(groupedNotes.map(\.id)) == [id] else { continue }
                }
                if let confirmed, confirmed[id] != first.deletedAt { continue }
                let snapshot = NoteReplicaSnapshot(first)
                guard NotePhysicalFamilyRetention.mayDelete(replicas, decision: {
                    NoteReplicaSnapshot($0) == snapshot ? .eligible : .unknown
                }) else { continue }
                // The delete must have recorded its attachment family; a note
                // deleted before that was recorded is kept, not guessed at.
                guard let recordedFamily = first.deletedAttachmentIDs else { continue }
#if os(macOS)
                let attachments = try storedAttachments(forNoteID: id)
                let retainedElsewhere = try documentReferencedAttachmentIDs(excludingNoteID: id)
                guard Set(attachments.map(\.id)).isDisjoint(with: retainedElsewhere) else { continue }
                // A file is removed only when no surviving row anywhere holds
                // the same attachment identity; an attachment id that also
                // appears under another note makes the purge ambiguous, so the
                // note waits.
                var shared = false
                for attachmentID in Set(attachments.map(\.id)) {
                    if try storedAttachments(matching: attachmentID).contains(where: { $0.noteID != id }) {
                        shared = true
                        break
                    }
                }
                guard !shared else { continue }
                // The attachments must be exactly what the delete hid: the
                // same ids it recorded (a row that arrived later, whatever
                // its timestamps, has an id outside the record), no row
                // changed after the delete, and the replicas of each
                // attachment identical, bytes included. Anything else keeps
                // the note for now.
                guard Set(attachments.map(\.id)) == recordedFamily,
                      let deletedAt = first.deletedAt,
                      Dictionary(grouping: attachments, by: \.id).values.allSatisfy({ group in
                          let snapshot = NoteAttachmentReplicaSnapshot(group[0])
                          return NotePhysicalFamilyRetention.mayDelete(group, decision: { row in
                              guard row.createdAt <= deletedAt && row.updatedAt <= deletedAt,
                                    row.deletedAt.map({ $0 <= deletedAt }) ?? true,
                                    NoteAttachmentReplicaSnapshot(row) == snapshot else { return .unknown }
                              return .eligible
                          })
                      }) else { continue }
                references += attachments.map { AttachmentFileReference($0, includePayload: false) }
                attachments.forEach { WorkspaceLegacyBridge.delete($0, in: context) }
#else
                _ = recordedFamily
#endif
                replicas.forEach { WorkspaceLegacyBridge.delete($0, in: context) }
                purgedIDs.insert(id)
            }
#if os(macOS)
            // A purged note's versions and pending agent edits go with it.
            if !purgedIDs.isEmpty { try stageRemovalOfHistory(forNoteIDs: purgedIDs) }
#endif
            if !purgedIDs.isEmpty { try alongside?(context, purgedIDs) }
        } catch {
            context.rollback()
            lastErrorMessage = error.localizedDescription
            return []
        }
        guard !purgedIDs.isEmpty else { return [] }
        guard save() else { return [] }
#if os(macOS)
        removeMaterializationsAfterSuccessfulSave(references)
#endif
        purgedNoteIDs.send(purgedIDs)
        return purgedIDs
    }

#if os(macOS)
    func attachments(for noteID: UUID) -> [NoteAttachment] {
        attachmentsByNoteID[noteID] ?? []
    }

    func removeAttachment(_ attachment: NoteAttachment) -> Bool {
        guard prepareNoteEdit() else { return false }
        let replicas: [NoteAttachment]
        do {
            replicas = try storedAttachments(matching: attachment.id)
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
        guard let noteID = replicas.first?.noteID, replicas.allSatisfy({ $0.noteID == noteID }) else {
            lastErrorMessage = NoteReplicaMutationError.attachmentOwnersDisagree(attachment.id).localizedDescription
            return false
        }
        if note(withID: noteID)?.usesDocumentFormat == true,
           loadDocument(noteID: noteID)?.content.document?.attachmentIDs.contains(attachment.id) == true {
            return removeDocumentAttachment(attachment.id, noteID: noteID)
        }
        let retainedEdits = RetainedNoteEdits()
        retainedEdits.capture(replicas)
        let timestamp = now()
        do {
            let notes = try storedNotesIfPresent(matching: noteID)
            retainedEdits.capture(notes, includingTimestamp: true)
            if let visible = note(withID: noteID) {
                retainedEdits.capture([visible], includingTimestamp: true)
            }
            WorkspaceLegacyBridge.prepareMutations(notes, in: context)
            let preferred = Self.canonicalReplicas(from: notes).first
            for note in notes { note.updatedAt = timestamp }
            if let preferred, notes.contains(where: {
                NoteReplicaSnapshot($0) != NoteReplicaSnapshot(preferred)
                    || $0.pinnedAt != preferred.pinnedAt
                    || $0.externalEditorName != preferred.externalEditorName
                    || $0.externalEditedAt != preferred.externalEditedAt
            }) {
                for note in notes where note !== preferred {
                    note.updatedAt = Date(timeIntervalSinceReferenceDate: timestamp.timeIntervalSinceReferenceDate.nextDown)
                }
            }
        } catch {
            rollback(retaining: retainedEdits)
            lastErrorMessage = error.localizedDescription
            return false
        }
        WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
        // Include removed rows: a stale removal must preserve the same
        // winner too. This is the presentation comparator before staging.
        let preferred = replicas.max {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt < $1.updatedAt }
            return String(reflecting: $0.persistentModelID) < String(reflecting: $1.persistentModelID)
        }
        for replica in replicas {
            replica.deletedAt = timestamp
            replica.updatedAt = timestamp
        }
        if let preferred {
            let snapshot = NoteAttachmentReplicaSnapshot(preferred)
            if replicas.contains(where: { NoteAttachmentReplicaSnapshot($0) != snapshot }) {
                for replica in replicas where replica !== preferred {
                    replica.updatedAt = Date(timeIntervalSinceReferenceDate: timestamp.timeIntervalSinceReferenceDate.nextDown)
                }
            }
        }
        for noteID in attachmentsByNoteID.keys {
            attachmentsByNoteID[noteID]?.removeAll { $0.id == attachment.id }
        }
        rebuildAttachmentNames()
        guard save(retaining: retainedEdits) else { return false }
        attachmentFailures[attachment.id] = nil
        attachmentRetryVersions[attachment.id] = nil
        // Visibility changed in place; reconcile the retained file inventory.
        if let rows = try? context.fetch(WholeTableRead.all(NoteAttachment.self)) { reconcileFileStorage(with: rows) }
        return true
    }

    /// Attachments removed from notes that are still shown, newest first.
    func recentlyDeletedAttachments() -> [DeletedAttachmentSummary] {
        do {
            let fresh = try makeFreshContext()
            let removed = try fresh.fetch(FetchDescriptor<NoteAttachment>(
                predicate: #Predicate { $0.deletedAt != nil }
            ))
            guard !removed.isEmpty else { return [] }
            let ids = Array(Set(removed.map(\.id)))
            // A live physical replica may be newer than a removed one. Choose
            // the canonical winner before deciding whether to list deletion.
            let rows = try fresh.fetch(FetchDescriptor<NoteAttachment>(
                predicate: #Predicate { ids.contains($0.id) }
            ))
            let liveNoteIDs = Set(notes.map(\.id))
            return Self.canonicalAttachmentRows(from: rows).values.compactMap { row -> DeletedAttachmentSummary? in
                guard liveNoteIDs.contains(row.noteID), let deletedAt = row.deletedAt else { return nil }
                return DeletedAttachmentSummary(
                    attachmentID: row.id,
                    owner: AtticItemRef(.note, row.noteID),
                    filename: row.originalFilename,
                    deletedAt: deletedAt
                )
            }
            .sorted { $0.deletedAt != $1.deletedAt ? $0.deletedAt > $1.deletedAt : $0.attachmentID.uuidString < $1.attachmentID.uuidString }
        } catch {
            lastErrorMessage = error.localizedDescription
            return []
        }
    }

    /// Brings a removed attachment back to its note, every replica, in one save.
    @discardableResult
    func restoreAttachment(_ attachmentID: UUID) -> Bool {
        guard prepareNoteEdit() else { return false }
        let family = attachmentFamily(attachmentID)
        guard let row = family.first,
              family.allSatisfy({ $0.noteID == row.noteID }),
              family.contains(where: { $0.deletedAt != nil }) else { return false }
        return restoreDocumentAttachment(row)
    }

    /// Removes for good the attachments removed before `cutoff`, when every
    /// replica of the attachment is identical (bytes included) and its note
    /// is not itself in Recently Deleted.
    /// Returns how many attachments were purged.
    /// `confirmed` limits it to the removals the person was shown
    /// (attachment id and removal time).
    @discardableResult
    func purgeRemovedAttachments(before cutoff: Date, confirmed: [UUID: Date]? = nil) -> Int {
        guard prepareNoteEdit() else { return 0 }
        var references: [AttachmentFileReference] = []
        do {
            let removed = try context.fetch(FetchDescriptor<NoteAttachment>(
                predicate: #Predicate { $0.deletedAt != nil }
            ))
            let ids = Set(removed.filter { ($0.deletedAt ?? .distantFuture) < cutoff }.map(\.id))
            // Reference-aware retention: a row a note's document, a kept
            // version or a pending agent edit still shows is never purged
            // (a failed read keeps everything).
            let retained = ids.isEmpty ? [] : try documentReferencedAttachmentIDs()
            for id in ids where !retained.contains(id) {
                let replicas = try storedAttachments(matching: id)
                // Every replica identical (same note, same removal, same
                // bytes, not just the same stored digest) and removed before
                // the cutoff.
                guard let first = replicas.first, (first.deletedAt ?? .distantFuture) < cutoff else { continue }
                if let confirmed, confirmed[id] != first.deletedAt { continue }
                let snapshot = NoteAttachmentReplicaSnapshot(first)
                guard NotePhysicalFamilyRetention.mayDelete(replicas, decision: {
                    NoteAttachmentReplicaSnapshot($0) == snapshot ? .eligible : .unknown
                }) else {
                    continue
                }
                // An attachment of a note in Recently Deleted belongs to that
                // note's delete: it stays until the note is purged (which
                // removes it with the rest of the family the delete recorded)
                // or comes back with it on restore.
                guard try storedNotesIncludingDeleted(matching: first.noteID).allSatisfy({ $0.deletedAt == nil }) else {
                    continue
                }
                references.append(AttachmentFileReference(first, includePayload: false))
                replicas.forEach { WorkspaceLegacyBridge.delete($0, in: context) }
            }
        } catch {
            context.rollback()
            lastErrorMessage = error.localizedDescription
            return 0
        }
        guard !references.isEmpty, save() else { return 0 }
        removeMaterializationsAfterSuccessfulSave(references)
        return references.count
    }

    func materializedURL(for attachment: NoteAttachment, allowRetained: Bool = false) async -> URL? {
        let metadata = AttachmentFileReference(attachment, includePayload: false)
        do {
            let url: URL
            if let existing = try await attachmentFileStore.verifiedMaterializedURL(
                for: metadata
            ) {
                url = existing
            } else {
                guard let bytes = await verifiedAttachmentBytes(metadata.id), bytes.digest == metadata.digest else {
                    reportAttachmentFailure(metadata.id,
                        message: "The original file is missing. Locate it to restore this attachment.")
                    return nil
                }
                let reference = AttachmentFileReference(id: bytes.id, digest: bytes.digest, filename: bytes.filename,
                    byteCount: bytes.byteCount, payload: bytes.data)
                guard let repaired = try await attachmentFileStore.ensureMaterialized(reference) else {
                    reportAttachmentFailure(metadata.id, message: "The original file is missing. Locate it to restore this attachment.")
                    return nil
                }
                url = repaired
            }

            // A thumbnail or Quick Look request may outlive a row that was
            // removed while the filesystem actor was materializing its bytes.
            // Do not hand an orphaned file back to the UI; remove it after the
            // actor finishes so removal and materialization remain serialized.
            let stillStored = allowRetained
                ? attachmentFamily(metadata.id).contains { $0.contentDigest == metadata.digest }
                : attachmentsByNoteID.values.contains { rows in
                    rows.contains { $0.id == metadata.id && $0.contentDigest == metadata.digest }
                }
            guard stillStored else {
                // The request is refused either way. The file goes only when
                // no stored row still holds this attachment: one removed into
                // Recently Deleted, or in a deleted note, may have no bytes in
                // its row (`payload` is optional), so its file can be the
                // only copy a restore brings back.
                if !storedRowsReference(metadata) {
                    try? await attachmentFileStore.removeMaterializations([metadata])
                }
                return nil
            }
            if attachmentFailures[metadata.id] != nil { attachmentFailures[metadata.id] = nil }
            return url
        } catch {
            reportAttachmentFailure(metadata.id, message: error.localizedDescription)
            return nil
        }
    }

    /// True when any stored attachment row, shown, removed or in a deleted
    /// note, has this identity and content. A failed read counts as
    /// referenced, so a file is never removed on a guess.
    private func storedRowsReference(_ reference: AttachmentFileReference) -> Bool {
        let targetID = reference.id
        let digest = reference.digest.lowercased()
        do {
            return try context.fetch(FetchDescriptor<NoteAttachment>(
                predicate: #Predicate { $0.id == targetID }
            )).contains { $0.contentDigest.lowercased() == digest }
        } catch {
            return true
        }
    }

    /// Byte lookup includes soft-deleted rows. Presentation indexes exclude
    /// them, but Undo, versions and recovery may still own their bytes.
    func attachmentFamily(_ id: UUID) -> [NoteAttachment] {
        (try? storedAttachments(matching: id)) ?? []
    }

    func reportAttachmentFailure(_ id: UUID, message: String) {
        guard attachmentsByNoteID.values.contains(where: { $0.contains(where: { $0.id == id }) }) else { return }
        guard attachmentFailures[id] != message else { return }
        attachmentFailures[id] = message
    }

    func retryAttachment(_ attachment: NoteAttachment) {
        attachmentFailures[attachment.id] = nil
        attachmentRetryVersions[attachment.id, default: 0] &+= 1
    }

    /// Repairs the existing logical attachment using an explicitly selected
    /// original file. Different bytes are rejected rather than replacing it.
    @discardableResult
    func locateAttachment(_ attachment: NoteAttachment, at sourceURL: URL) async -> Bool {
        let id = attachment.id
        let expectedSnapshot = NoteAttachmentReplicaSnapshot(attachment)
        let expectedDigest = attachment.contentDigest
        let expectedBytes = attachment.byteCount
        guard let initial = try? storedAttachments(matching: id),
              initial.allSatisfy({ NoteAttachmentReplicaSnapshot($0) == NoteAttachmentReplicaSnapshot(attachment) }) else { return false }
        let snapshots = initial.map(NoteAttachmentReplicaSnapshot.init)
        var imported: [ImportedAttachment] = []
        var transactionContext: ModelContext?
        do {
            imported = try await attachmentFileStore.importFiles(
                [sourceURL], baseSortIndex: 0, existingCount: 0, existingBytes: 0
            )
            try Task.checkCancellation()
            guard let original = imported.first,
                  original.digest == expectedDigest,
                  original.byteCount == expectedBytes else {
                throw AttachmentFileStoreError.inaccessible(sourceURL, "Choose the original file; this file has different contents.")
            }
            let refreshedContext = try makeFreshContext()
            transactionContext = refreshedContext
            let replicas = try storedAttachments(matching: id, in: refreshedContext)
            guard replicas.map(NoteAttachmentReplicaSnapshot.init) == snapshots,
                  replicas.allSatisfy({ NoteAttachmentReplicaSnapshot($0) == expectedSnapshot }) else {
                throw AttachmentFileStoreError.inaccessible(sourceURL, "The attachment changed while the file was being selected. Retry with its current version.")
            }
            WorkspaceLegacyBridge.prepareMutations(replicas, in: refreshedContext)
            for replica in replicas { replica.payload = original.payload }
            let presentation = try presentationSnapshot(in: refreshedContext)
            if case let .failed(message) = persistImport(in: refreshedContext, fallbackPresentation: presentation) {
                reportAttachmentFailure(id, message: message)
                try? await removeImportedMaterializations(imported)
                return false
            }
            try? await removeImportedMaterializations(imported)
            retryAttachment(attachment)
            return true
        } catch {
            transactionContext?.rollback()
            try? await removeImportedMaterializations(imported)
            var message = error.localizedDescription
            do {
                try reloadModels()
            } catch {
                message += " · Reload failed: \(error.localizedDescription)"
            }
            reportAttachmentFailure(id, message: message)
            return false
        }
    }

    /// Repairs an exact document placement, including an absent row. The
    /// selected file is verified off-main; ownership is checked again before
    /// the same transaction reconstructs the UUID and stores its bytes.
    func locatePlacement(_ block: NoteBlock, noteID: UUID, at url: URL,
                         stillCurrent: @MainActor () -> Bool) async -> Bool {
        guard let id = block.attachmentID,
              let loaded = loadDocument(noteID: noteID), loaded.content.document?.blocks.contains(block) == true else {
            setAttachmentError("The owning note or placement changed. Reopen it before locating its original."); return false
        }
        guard let initial = try? storedAttachments(matching: id, allowMissing: true) else { return false }
        let initialSnapshots = initial.map(NoteAttachmentReplicaSnapshot.init)
        let digest: String
        let size: Int64
        let type: String
        let filename: String
        if let first = initial.first {
            guard first.noteID == noteID, initial.allSatisfy({ NoteAttachmentReplicaSnapshot($0) == NoteAttachmentReplicaSnapshot(first) }) else { return false }
            digest = first.contentDigest; size = first.byteCount
            type = first.contentTypeIdentifier; filename = first.originalFilename
        } else {
            guard case let .string(expected)? = block.extras["contentDigest"],
                  case let .int(count)? = block.extras["expectedByteCount"], count > 0,
                  count <= AttachmentLimits.maxBytesPerAttachment,
                  case let .string(contentType)? = block.extras["expectedContentType"],
                  case let .string(name)? = block.extras["expectedFilename"] else {
                setAttachmentError("This older placement has no verified original identity. Use Replace Missing Attachment to choose new contents.")
                return false
            }
            digest = expected; size = Int64(count); type = contentType; filename = name
        }
        let item = await NotesPageController.loadFile(url, type: type)
        guard let bytes = item.staged, bytes.digest == digest, bytes.byteCount == size,
              stillCurrent(), loadDocument(noteID: noteID) == loaded else {
            setAttachmentError("Choose the original file; its bytes or owning placement no longer match."); return false
        }
        var repairContext: ModelContext?
        do {
            let transaction = try makeFreshContext()
            repairContext = transaction
            let owners = try storedNotes(matching: noteID, in: transaction)
            guard owners.allSatisfy({ $0.deletedAt == nil && $0.revisionID == loaded.revisionID
                && $0.content.flatMap({ NoteContentCodec.decode($0).document }) == loaded.content.document }) else {
                setAttachmentError("The owning note changed while its original was being located."); return false
            }
            let family = try storedAttachments(matching: id, in: transaction, allowMissing: true)
            guard family.count == initialSnapshots.count,
                  family.map(NoteAttachmentReplicaSnapshot.init) == initialSnapshots else { return false }
            if family.isEmpty {
                transaction.insert(NoteAttachment(id: id, noteID: noteID, originalFilename: filename,
                    contentTypeIdentifier: type, byteCount: size, sortIndex: 0, contentDigest: digest,
                    createdAt: currentDate, payload: bytes.data))
            } else {
                WorkspaceLegacyBridge.prepareMutations(family, in: transaction)
                for row in family { row.payload = bytes.data }
            }
            let presentation = try presentationSnapshot(in: transaction)
            if case let .failed(message) = persistImport(in: transaction, fallbackPresentation: presentation) {
                setAttachmentError(message); return false
            }
            return true
        } catch { repairContext?.rollback(); setAttachmentError(error.localizedDescription); return false }
    }

    /// The user dismissed the notice; the next save clears it anyway.
    func dismissError() {
        guard lastErrorMessage != nil else { return }
        lastErrorMessage = nil
    }

    func setAttachmentError(_ message: String) {
        lastErrorMessage = message
    }
#endif

    /// Newest first, with a deterministic tiebreak so a refreshed duplicate
    /// keeps its position instead of flickering between physical rows.
    ///
    /// The panel asks for this list several times per note revision and once
    /// per body evaluation, and every read touches persistent-store backed
    /// properties. Memoizing per `revision` — the same pattern as
    /// `TaskStore.snapshotCache` — keeps the sort to once per change
    /// (PERF-14/PERF-008). `notes` invalidates the index on assignment, so a
    /// mutation that fails before its revision bump cannot serve stale rows.
    func orderedNotes() -> [NoteItem] {
        currentPresentationIndex().ordered
    }

    /// The presented notes as records, in the library's order (`orderedNotes()`'s: last edit
    /// first, ties by id). Sorted once per change of the records; reads no model object.
    func orderedRecords() -> [NoteRecord] {
        if let orderedRecordsCache { return orderedRecordsCache }
        let ordered = records.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id.uuidString > rhs.id.uuidString
        }
        orderedRecordsCache = ordered
        return ordered
    }

    /// The presented note's record: the deduplicated presentation value, as `note(withID:)` is the
    /// presentation row.
    func record(withID id: UUID) -> NoteRecord? { records[id] }

    /// Reads a presented note's stored document (bytes, plain text and their identity) without
    /// registering the caller with Observation. The one way code above the store reaches a note's
    /// large fields; every small field comes from `record(withID:)`.
    func withStoredDocument<T>(forID id: UUID, _ read: (StoredNoteDocument) -> T) -> T? {
        guard let note = note(withID: id) else { return nil }
        return read(StoredNoteDocument(note))
    }

    #if os(macOS)
    /// The note's shown file rows as values, in presentation order.
    func attachmentNames(for noteID: UUID) -> [NoteAttachmentName] {
        attachmentNamesByNoteID[noteID] ?? []
    }
    #endif

    // MARK: Records (kept equal to the presented rows at every publish)

    /// One pass over the presented notes: every record and the by-id index. After a reload.
    private func rebuildRecords() {
        var fresh = [UUID: NoteRecord](minimumCapacity: notes.count)
        var byID = [UUID: NoteItem](minimumCapacity: notes.count)
        for note in notes {
            let record = NoteRecord(note)
            guard fresh[record.id] == nil else { continue }
            fresh[record.id] = record
            byID[record.id] = note
        }
        records = fresh
        presentationByID = byID
        #if DEBUG
        recordPassCount += 1
        #endif
        #if os(macOS)
        rebuildAttachmentNames()
        #endif
    }

    /// The records of the notes a plain commit changed in place, one at a time.
    private func refreshRecords(for ids: Set<UUID>) {
        for id in ids {
            let fresh = note(withID: id).map { NoteRecord($0) }
            if records[id] != fresh { records[id] = fresh }
            #if DEBUG
            recordPerIDBuildCount += 1
            #endif
        }
    }

    #if os(macOS)
    private func rebuildAttachmentNames() {
        attachmentNamesByNoteID = attachmentsByNoteID.mapValues { rows in
            rows.map { NoteAttachmentName(originalFilename: $0.originalFilename, sortIndex: $0.sortIndex) }
        }
    }
    #endif

    /// What a commit did to the presented rows, for the records.
    private enum RecordRefresh {
        /// A reload just rebuilt them; it left the publish to the save.
        case upToDate
        /// The commit wrote another context, so the presented rows are unchanged, and the reload
        /// that follows rebuilds the records from the committed rows and publishes them. Nothing here.
        case reloadFollows
        /// A plain commit changed these notes in place (and, if said, file rows).
        case changed(Set<UUID>, attachments: Bool)
        /// Not known: read every presented row again.
        case all
    }

    private func refreshRecords(_ refresh: RecordRefresh) {
        switch refresh {
        case .upToDate, .reloadFollows: break
        case let .changed(ids, attachments):
            refreshRecords(for: ids)
            #if os(macOS)
            if attachments { rebuildAttachmentNames() }
            #endif
        case .all: rebuildRecords()
        }
    }

    #if DEBUG
    /// Where the records differ from the presented rows; empty when they agree.
    func recordMismatches() -> [String] {
        var found: [String] = []
        let presented = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if presented.count != records.count { found.append("count: \(records.count) records for \(presented.count) presented notes") }
        for (id, note) in presented where records[id] != NoteRecord(note) {
            found.append("note \(id): record \(records[id].map { "\($0)" } ?? "missing") differs from the row")
        }
        if orderedRecords().map(\.id) != orderedNotes().map(\.id) { found.append("order differs") }
        #if os(macOS)
        let names = attachmentsByNoteID.mapValues { rows in
            rows.map { NoteAttachmentName(originalFilename: $0.originalFilename, sortIndex: $0.sortIndex) }
        }
        if names != attachmentNamesByNoteID { found.append("file-row names differ") }
        #endif
        return found
    }
    #endif

    /// Every publish of the note list goes through here: the records are already current.
    private func publishRevision(changedNoteIDs: Set<UUID>?) {
        #if DEBUG
        if Self.checksRecordsAtPublish { recordCheckFailures += recordMismatches() }
        #endif
        revisionChangedNoteIDs = changedNoteIDs
        revision &+= 1
    }

    /// Presentation lookup by app-level UUID. `notes` already holds one
    /// visible row per UUID, so this is the deduplicated presentation record —
    /// never a substitute for the replica fetches that mutations use.
    func note(withID id: UUID) -> NoteItem? {
        if presentationByID == nil {
            presentationByID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        return presentationByID?[id]
    }

    /// Captures metadata whose changes do not necessarily increment a note's
    /// document revision. Content edits are guarded separately by revision.
    /// Physical identities prevent an additional identical UUID replica from
    /// being mistaken for the original family after relaunch.
    func agentCreatedNoteMetadata(_ id: UUID) -> String? {
        struct Metadata: Encodable {
            let physicalIdentity: Data
            let title: [UInt16]
            let body: [UInt16]
            let contentDigest: String
            let contentFormat: Int
            let plainText: [UInt16]
            let createdAt: Date
            let tags: String
            let pinnedAt: Date?
            let taskID: UUID?
            let associationGeneration: Int64
            let deletedAt: Date?
            let deletionGroupID: UUID?
            let imageCount: Int
            let fileCount: Int
            let firstFileName: String?
        }
        struct Association: Encodable {
            let physicalIdentity: Data
            let id: UUID
            let taskID: UUID
            let noteID: UUID
            let taskGeneration: Int64
            let noteGeneration: Int64
            let detachedAt: Date?
            let detachedPreservationID: UUID?
        }
        do {
            // This string is a durable, exact-match Undo seal. JSONEncoder's
            // default object-key order is unspecified, including for the
            // nested SwiftData persistent identifiers; encoding the same
            // unchanged row twice must produce identical bytes.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let fresh = ModelContext(container)
            let replicas = try storedNotesIncludingDeleted(matching: id, in: fresh)
            guard !replicas.isEmpty else { return nil }
            let strings = try replicas.map { note -> String in
                let metadata = Metadata(physicalIdentity: try encoder.encode(note.persistentModelID),
                                        title: Array(note.title.utf16), body: Array(note.body.utf16),
                                        contentDigest: NoteItem.fingerprint(note.content),
                                        contentFormat: note.contentFormat, plainText: Array(note.plainText.utf16),
                                        createdAt: note.createdAt, tags: note.tagsRaw, pinnedAt: note.pinnedAt,
                                        taskID: note.taskID,
                                        associationGeneration: note.associationGeneration,
                                        deletedAt: note.deletedAt, deletionGroupID: note.deletionGroupID,
                                        imageCount: note.imageCount, fileCount: note.fileCount,
                                        firstFileName: note.firstFileName)
                return try encoder.encode(metadata).base64EncodedString()
            }.sorted()
            let links = WorkspaceItemLifecycle.has("TaskNoteAssociation", in: fresh)
                ? try fresh.fetch(FetchDescriptor<TaskNoteAssociation>(predicate: #Predicate { $0.noteID == id })) : []
            let associations = try links.map { link -> String in
                let metadata = Association(physicalIdentity: try encoder.encode(link.persistentModelID),
                                           id: link.id, taskID: link.taskID, noteID: link.noteID,
                                           taskGeneration: link.taskGeneration, noteGeneration: link.noteGeneration,
                                           detachedAt: link.detachedAt, detachedPreservationID: link.detachedPreservationID)
                return try encoder.encode(metadata).base64EncodedString()
            }.sorted()
            return strings.joined(separator: "|") + "#" + associations.joined(separator: "|")
        } catch { return nil }
    }

    func agentCreatedNoteIsUnchanged(_ id: UUID, revision: String, metadata: String) -> Bool {
        do {
            let fresh = ModelContext(container)
            let replicas = try storedNotesIncludingDeleted(matching: id, in: fresh)
            return !replicas.isEmpty && replicas.allSatisfy {
                $0.deletedAt == nil && $0.revisionToken == revision &&
                $0.imageCount == 0 && $0.fileCount == 0
            } && agentCreatedNoteMetadata(id) == metadata
        } catch { return false }
    }

    /// Prepares deleting `noteID`'s item. Settling the open editors it reaches saves them through this store, and a
    /// journaled save whose reload fails leaves the context spent, so the deletion gets a usable context again here,
    /// after that and before it stages. Returns the release, or nil when refused (reported).
    private func beginItemDeletion(noteID: UUID) -> (() -> Void)? {
        let release: () -> Void
        do { release = try WorkspaceItemLifecycle.beginDeletion(taskIDs: [], noteID: noteID, container: container) }
        catch { lastErrorMessage = error.localizedDescription; return nil }
        guard prepareNoteEdit() else { release(); return nil }
        return release
    }

    /// Reverse an agent's newly created note without deleting the task that
    /// owns its writing. A task note's newly created association is detached
    /// in the same commit, leaving the task available for another own note.
    /// Refuse a changed physical note or association before staging anything.
    @discardableResult
    func undoAgentCreatedNote(_ id: UUID, revision: String, metadata: String) -> Bool {
        guard prepareNoteEdit() else { return false }
        guard agentCreatedNoteIsUnchanged(id, revision: revision, metadata: metadata) else { return false }
        guard let release = beginItemDeletion(noteID: id) else { return false }
        defer { release() }
        guard agentCreatedNoteIsUnchanged(id, revision: revision, metadata: metadata) else { return false }
        do {
            let rows = try storedNotesIncludingDeleted(matching: id)
            guard !rows.isEmpty, rows.allSatisfy({ $0.deletedAt == nil && $0.revisionToken == revision }),
                  agentCreatedNoteMetadata(id) == metadata else { return false }
            let links = WorkspaceItemLifecycle.has("TaskNoteAssociation", in: context)
                ? try context.fetch(FetchDescriptor<TaskNoteAssociation>(predicate: #Predicate { $0.noteID == id })) : []
            let timestamp = now()
            try WorkspaceItemLifecycle.stageWritingDeletion(rows, group: UUID(), timestamp: timestamp, in: context)
            WorkspaceLegacyBridge.prepareMutations(
                rows.map { $0 as any PersistentModel } + links.map { $0 as any PersistentModel }, in: context)
            for row in rows where row.taskID != nil {
                row.taskID = nil
                row.associationGeneration += 1
            }
            for link in links where link.detachedAt == nil {
                link.detachedAt = timestamp
                link.noteGeneration += 1
            }
        } catch { context.rollback(); lastErrorMessage = error.localizedDescription; return false }
        guard save() else { return false }
        WorkspaceItemLifecycle.didCommit(in: container)
        return true
    }

    private func currentPresentationIndex() -> PresentationIndex {
        if let presentationIndex, presentationIndex.revision == revision {
            return presentationIndex
        }
        let ordered = notes.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id.uuidString > rhs.id.uuidString
        }
        let index = PresentationIndex(
            revision: revision,
            ordered: ordered
        )
        presentationIndex = index
        return index
    }

    /// True when every note was read again from a fresh context and presented.
    @discardableResult
    func refresh() -> Bool {
        defer { tagInventoryRefreshed() }
        do {
            try reloadModels()
            lastErrorMessage = nil
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    func handleCloudSyncEvent(_ update: CloudSyncEventUpdate) {
        #if ATTIC_LOCAL_ONLY
        return
        #else
        cloudSyncProtection.apply(update)
        reconcileProtectedCloudSyncActivity(for: update.kind)
        cloudSyncStatus.apply(update)
        if !update.succeeded, let errorMessage = update.errorMessage {
            NSLog("CloudKit %@ failed: %@", String(describing: update.kind), errorMessage)
        }
        // A failed import may still have committed earlier batches. Refresh
        // after every completed import so partially applied changes are not
        // left hidden behind stale SwiftData model instances.
        guard update.kind == .importData, update.endedAt != nil else { return }

        cloudImportRefreshTask?.cancel()
        cloudImportRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.refresh()
            self?.tagInventoryNeedsRebuild()
            self?.cloudSyncProtection.completeImportRefresh()
            self?.reconcileProtectedCloudSyncActivity(for: .importData)
            self?.cloudImportRefreshTask = nil
        }
        #endif
    }

    // MARK: - Hooks for the note-format store (NoteStore+Documents.swift)

    /// The long-lived context mutations stage into.
    var modelContext: ModelContext { context }
    func fetchAuxiliary<Model: PersistentModel>(_ descriptor: FetchDescriptor<Model>) throws -> [Model] {
        try auxiliaryFetchWillRead?(Model.self)
        return try modelContext.fetch(descriptor)
    }
    /// Cache readers can be called during SwiftUI rendering. Report once on
    /// the next actor turn rather than publish from inside a view update.
    func reportAuxiliaryReadFailure(_ message: String) {
        guard lastErrorMessage != message else { return }
        Task { @MainActor [weak self] in
            guard let self, self.lastErrorMessage != message else { return }
            self.recordError(message)
        }
    }
    var currentDate: Date { now() }

    /// The store's one staging entry (board id undo-unresolved-staging): every command that stages on `context`
    /// passes it first. A journaled commit leaves the context spent (it still holds what was committed); when the
    /// reload after it failed, the spent context is still installed, and staging on it would propose the committed
    /// inserts again. Replace it with a fresh read, or refuse. The fact is the bridge's, read here; Notes keeps no
    /// flag of its own.
    ///
    /// A context replaced here ends the command (pr40-wall-design.md): whatever the caller decided on the presented
    /// rows was decided on the old context, which the commit guard can no longer check. `.decision` (the default)
    /// reloads and refuses once with `refreshedRefusal`; the person or agent repeats it on fresh rows. `.values` goes
    /// on, and is only for a call whose arguments are the whole write and are rechecked against the fresh rows; each
    /// such site names its recheck.
    func prepareNoteEdit(_ entry: NoteEditEntry = .decision) -> Bool {
        guard WorkspaceLegacyBridge.isSpent(context) else { return true }
        #if DEBUG
        lastSpentContextUnsaved = (try? WorkspaceLegacyBridge.unsavedChanges(in: context)) ?? ["unreadable"]
        #endif
        do {
            // A deferred reload, not the tail of this store's own transaction: outside writes may have landed since,
            // so attachment proofs do not cross it (they belong to the context they were made in).
            try reloadModels()
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
        guard entry == .values else {
            lastErrorMessage = Self.refreshedRefusal
            return false
        }
        return true
    }

    /// The fixed message a command refused at its entry leaves (the list was refreshed; repeat it).
    static let refreshedRefusal = "The notes list was refreshed. Try again."

    /// Saves staged changes; on failure rolls back, reloads and records the
    /// error (the same rule every mutation here follows).
    func commitStagedChanges(retaining edits: RetainedNoteEdits? = nil) -> Bool { save(retaining: edits) }

    func recordError(_ message: String) { lastErrorMessage = message }

    /// Presents a note row inserted and saved by the note-format store.
    func present(_ note: NoteItem) {
        guard !notes.contains(where: { $0.id == note.id }) else { return }
        // The by-id index gains the row; it is not built again for one more note.
        var index = presentationByID
        notes.append(note)
        index?[note.id] = note
        presentationByID = index
        records[note.id] = NoteRecord(note)
        guard note.taskID != nil else { return }
        // A newly inserted plain-text note was not in the published array
        // when its save revision fired. Publish its new owner after present.
        publishRevision(changedNoteIDs: [note.id])
    }

    /// Every physical row of a live note (throws when none).
    func liveReplicas(of id: UUID, in sourceContext: ModelContext? = nil) throws -> [NoteItem] {
        let rows = try storedNotes(matching: id, in: sourceContext)
        return rows
    }

    func replicasIncludingDeleted(of id: UUID) throws -> [NoteItem] {
        try storedNotesIncludingDeleted(matching: id)
    }

    /// Replaces the presented models with a fresh read of the store.
    func reloadPresentation() throws { try reloadModels() }

    /// A committed local document save already invalidated its changed byte families.
    /// Keep unrelated verified bytes when presenting the newly inserted rows.
    func reloadAfterDocumentSave() throws { try reloadModels(preservingAttachmentProofs: true) }

#if os(macOS)
    /// Every attachment row (shown or removed) a note owns.
    func attachmentRows(forNoteID noteID: UUID) throws -> [NoteAttachment] {
        try auxiliaryFetchWillRead?(NoteAttachment.self)
        return try storedAttachments(forNoteID: noteID)
    }
#endif

    // MARK: - Persistence

    /// On this SwiftData runtime, ModelContext.rollback() can leave existing
    /// NoteItem references with the rejected values. Restore those references
    /// from their own pre-edit fields before replacing the transaction context.
    final class RetainedNoteEdits {
        private struct CapturedField {
            let changed: () -> Bool
            let restore: () -> Void
        }

        private struct Field {
            let capture: (NoteItem) -> CapturedField

            init<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<NoteItem, Value>) {
                capture = { note in
                    let value = note[keyPath: keyPath]
                    return CapturedField(changed: { note[keyPath: keyPath] != value },
                                         restore: { note[keyPath: keyPath] = value })
                }
            }
        }

        private static let metadataFields: [Field] = [
            Field(\.tagsRaw), Field(\.deletedAt), Field(\.deletionGroupID),
            Field(\.deletedAttachmentIDsRaw), Field(\.pinnedAt),
            Field(\.externalEditorName), Field(\.externalEditedAt),
            Field(\.taskID), Field(\.associationGeneration)
        ]
        private static let documentFields: [Field] = [
            Field(\.title), Field(\.body), Field(\.updatedAt), Field(\.content),
            Field(\.contentFingerprint), Field(\.contentFormat), Field(\.plainText),
            Field(\.imageCount), Field(\.fileCount), Field(\.firstFileName),
            Field(\.revision), Field(\.revisionID)
        ]

        private var restorations: [ObjectIdentifier: () -> Bool] = [:]

        func capture(_ notes: [NoteItem], includingDocument: Bool = false,
                     includingTimestamp: Bool = false) {
            for note in notes {
                let key = ObjectIdentifier(note)
                guard restorations[key] == nil else { continue }
                let fields = (Self.metadataFields + (includingDocument ? Self.documentFields
                    : includingTimestamp ? [Field(\.updatedAt)] : []))
                    .map { $0.capture(note) }
                restorations[key] = {
                    guard fields.contains(where: { $0.changed() }) else { return false }
                    fields.forEach { $0.restore() }
                    return true
                }
            }
        }

        func capture(_ attachments: [NoteAttachment]) {
            for row in attachments {
                let key = ObjectIdentifier(row)
                guard restorations[key] == nil else { continue }
                let previousUpdatedAt = row.updatedAt, previousDeletedAt = row.deletedAt
                restorations[key] = {
                    guard row.updatedAt != previousUpdatedAt || row.deletedAt != previousDeletedAt else { return false }
                    row.updatedAt = previousUpdatedAt
                    row.deletedAt = previousDeletedAt
                    return true
                }
            }
        }

        func capture(_ proposals: [NotePendingEdit]) {
            for row in proposals {
                let key = ObjectIdentifier(row)
                guard restorations[key] == nil else { continue }
                let needsReview = row.needsReview
                restorations[key] = {
                    guard row.needsReview != needsReview else { return false }
                    row.needsReview = needsReview
                    return true
                }
            }
        }

        func restore() -> Bool {
            var changed = false
            for restore in restorations.values where restore() { changed = true }
            return changed
        }
    }

    @discardableResult
    func rollback(retaining edits: RetainedNoteEdits?) -> Bool {
        context.rollback()
        guard edits?.restore() == true else { return false }
        // The restorative setters dirtied the old context. Never let a later
        // successful save flush any of those values to disk.
        context = Self.makeStoreContext(container)
        return true
    }

    @discardableResult
    private func save(retaining edits: RetainedNoteEdits? = nil) -> Bool {
        do {
            invalidateTagInventory(in: context)
            invalidateAttachmentProofs(in: context)
            let changedNotes = Set((context.insertedModelsArray + context.changedModelsArray + context.deletedModelsArray)
                .compactMap { ($0 as? NoteItem)?.id })
            // An attachment can move between owners or disappear during a
            // document replacement. The safe fallback recomputes every owner.
            let changedAttachments = (context.insertedModelsArray + context.changedModelsArray + context.deletedModelsArray)
                .contains { $0 is NoteAttachment }
            #if os(macOS)
            try PerformanceSignposts.storeSave { try Self.persistStoreContext(context, using: persist) }
            #else
            try Self.persistStoreContext(context, using: persist)
            #endif
            var changedNoteIDs: Set<UUID>?
            // Unknown until one branch below says what happened to the presented rows.
            var recordRefresh = RecordRefresh.all
            do {
                if try WorkspaceLegacyBridge.wasPlainCommit(in: context) {
                    if !changedAttachments { changedNoteIDs = changedNotes }
                    recordRefresh = .changed(changedNotes, attachments: changedAttachments)
                } else {
                    // A plain commit whose guard update failed left a spent context: its proofs do not cross, so they
                    // go now, before a reload that can fail (a later document-save reload would otherwise keep them).
                    let plainGuardFailed = WorkspaceLegacyBridge.plainGuardFailed(in: context)
                    if plainGuardFailed { clearVerifiedAttachmentCache() }
                    // One publish per save: the reload's is left to `registerSuccessfulLocalSave`, after the tag
                    // inventory has applied the save, so nothing reads the new revision before that.
                    try reloadModels(preservingAttachmentProofs: !plainGuardFailed, publishing: false)
                    recordRefresh = .upToDate
                }
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = "Saved, but presentation is still updating: \(error.localizedDescription)"
            }
            registerSuccessfulLocalSave(changedNoteIDs: changedNoteIDs, records: recordRefresh)
            return true
        } catch {
            let saveError = error is WorkspaceLegacyBridge.CommitHeld
                ? "The save outcome is still being checked. This note is held."
                : error.localizedDescription
            rollback(retaining: edits)
            tagInventoryNeedsRebuild()
            do {
                try reloadModels()
                lastErrorMessage = saveError
            } catch {
                lastErrorMessage = "\(saveError) · Reload failed: \(error.localizedDescription)"
            }
            return false
        }
    }

    /// Every Notes reload ends with the shared tag inventory told what it read: the rows it
    /// installed (`installPresentation`), or, when it read nothing, that it must rebuild from the
    /// store. A reload can follow a note write the inventory never saw (an
    /// outside context, the workspace coordinator's transaction), so a failed one must not leave
    /// the inventory as it was.
    /// A failed reload also drops every attachment proof: what is installed afterwards is not known to be the context
    /// the proofs were made in.
    /// `publishing: false` is only for a save that publishes right after (`save`'s reload of a spent context).
    private func reloadModels(preservingAttachmentProofs: Bool = false, publishing: Bool = true) throws {
        do {
            #if DEBUG
            if reloadFailures > 0 { reloadFailures -= 1; throw WorkspaceFoundationError.unknown }
            fullNoteReloadCount += 1
            #endif
            let refreshedContext = try makeFreshContext()
            let presentation = try presentationSnapshot(in: refreshedContext)
            installPresentation(presentation, using: refreshedContext, preservingAttachmentProofs: preservingAttachmentProofs,
                                publishing: publishing)
        } catch {
            clearVerifiedAttachmentCache()
            tagInventoryNeedsRebuild()
            throw error
        }
    }

    private func registerSuccessfulLocalSave(changedNoteIDs: Set<UUID>? = nil, records: RecordRefresh = .all) {
        tagInventoryDidSave()
        refreshRecords(records)
        if case .reloadFollows = records {} else { publishRevision(changedNoteIDs: changedNoteIDs) }
        #if !ATTIC_LOCAL_ONLY
        cloudSyncProtection.noteLocalSave()
        reconcileProtectedCloudSyncActivity(for: .exportData)
        #endif
    }

#if os(macOS)
    private func presentationSnapshot(
        in sourceContext: ModelContext
    ) throws -> NotePresentationSnapshot {
        let fetchedNotes = try sourceContext.fetch(WholeTableRead.all(NoteItem.self))
        let fetchedAttachments = try sourceContext.fetch(WholeTableRead.all(NoteAttachment.self))
        return NotePresentationSnapshot(
            notes: fetchedNotes,
            attachments: fetchedAttachments
        )
    }

    private func installPresentation(
        _ presentation: NotePresentationSnapshot,
        using sourceContext: ModelContext,
        preservingAttachmentProofs: Bool = false,
        publishing: Bool = true
    ) {
        context = sourceContext
        let sourceID = ObjectIdentifier(sourceContext)
        WorkspaceLegacyBridge.observeForeignAttachmentWrites(in: sourceContext) { [weak self] ids in
            guard let self, ObjectIdentifier(self.context) == sourceID else { return }
            if let ids { self.invalidateAttachmentProofs(ids: ids) }
            else { self.clearVerifiedAttachmentCache() }
        }
        if !preservingAttachmentProofs { clearVerifiedAttachmentCache() }
        documentReplicaCapabilityCache.removeAll()
        try? WorkspaceLegacyBridge.establishScopeBaseline(sourceContext, roots: presentation.notes + presentation.attachments, entities: [.note, .attachment])
        let uniqueNotes = visibleUniqueNotes(from: presentation.notes)
        itemWritingIDs = Self.itemWritingIDs(from: presentation.notes)
        notes = uniqueNotes.filter { $0.deletedAt == nil }
        tagInventoryDidReload(presentation.notes)
        // A deleted note's attachments stay stored (and their files stay
        // reconciled below) but are not presented.
        let deletedNoteIDs = Set(uniqueNotes.filter { $0.deletedAt != nil }.map(\.id))
        attachmentsByNoteID = Self.visibleUniqueAttachments(from: presentation.attachments)
            .filter { !deletedNoteIDs.contains($0.key) }
        let availableIDs = Set(attachmentsByNoteID.values.flatMap { $0.map(\.id) })
        attachmentFailures = attachmentFailures.filter { availableIDs.contains($0.key) }
        attachmentRetryVersions = attachmentRetryVersions.filter { availableIDs.contains($0.key) }
        // The records come from these fresh rows in the same step, so a record is never older
        // than the context presented.
        rebuildRecords()
        if publishing { publishRevision(changedNoteIDs: nil) }
        reconcileFileStorage(with: presentation.attachments)
    }

    private func persistImport(
        in transactionContext: ModelContext,
        fallbackPresentation: NotePresentationSnapshot
    ) -> NotePersistenceRefreshOutcome {
        do {
            invalidateTagInventory(in: transactionContext)
            invalidateAttachmentProofs(in: transactionContext)
            try Self.persistStoreContext(transactionContext, using: persist)
            // The reload below (or its fallback) builds the records once, from the committed rows, and
            // publishes once; when both fail, the exit at the end publishes.
            registerSuccessfulLocalSave(records: .reloadFollows)
        } catch {
            let saveError = error.localizedDescription
            transactionContext.rollback()
            tagInventoryNeedsRebuild()
            do {
                try reloadModels()
                lastErrorMessage = saveError
            } catch {
                lastErrorMessage = "\(saveError) · Reload failed: \(error.localizedDescription)"
            }
            return .failed(lastErrorMessage ?? "Unable to save attachments.")
        }

        do {
            // This successful local transaction already invalidated every
            // attachment family it touched. Unrelated proofs remain valid
            // across the fresh presentation context. Rollback/external reloads
            // continue to invalidate the whole context generation.
            try reloadModels(preservingAttachmentProofs: true)
            lastErrorMessage = nil
            return .persisted
        } catch {
            // Persistence has already succeeded. Read the committed rows
            // directly instead of reporting total failure or leaving the
            // old arrays visible when the presentation factory fails.
            // The source staging context was never saved by the fresh writer.
            // Its inserted objects still have temporary IDs. Present actual
            // committed rows so a later save cannot insert their replicas.
            do {
                let committed = Self.makeStoreContext(container)
                installPresentation(try presentationSnapshot(in: committed), using: committed, preservingAttachmentProofs: true)
            } catch {
                let message = "Attachments were saved, but their presentation is still updating: \(error.localizedDescription)"
                lastErrorMessage = message
                // Nothing was installed: the presented rows, and so the records, are the ones from before.
                publishRevision(changedNoteIDs: nil)
                return .persistedButRefreshFailed(message)
            }
            let message = "Attachments were saved and the saved version is shown, but a fresh reload failed: \(error.localizedDescription)"
            lastErrorMessage = message
            return .persistedButRefreshFailed(message)
        }
    }
#else
    private func presentationSnapshot(in sourceContext: ModelContext) throws -> [NoteItem] {
        try sourceContext.fetch(WholeTableRead.all(NoteItem.self))
    }

    private func installPresentation(_ fetchedNotes: [NoteItem], using sourceContext: ModelContext,
                                     preservingAttachmentProofs: Bool = false, publishing: Bool = true) {
        context = sourceContext
        if !preservingAttachmentProofs { clearVerifiedAttachmentCache() }
        documentReplicaCapabilityCache.removeAll()
        itemWritingIDs = Self.itemWritingIDs(from: fetchedNotes)
        notes = visibleUniqueNotes(from: fetchedNotes).filter { $0.deletedAt == nil }
        tagInventoryDidReload(fetchedNotes)
        rebuildRecords()
        if publishing { publishRevision(changedNoteIDs: nil) }
    }
#endif

    /// CloudKit can't enforce a unique UUID attribute. If a malformed import
    /// ever produces duplicates, expose one app-level record. Never delete
    /// duplicates during refresh: a cleanup save could destroy the valid peer
    /// copy across CloudKit.
    private func visibleUniqueNotes(from fetched: [NoteItem]) -> [NoteItem] {
        Self.canonicalReplicas(from: fetched)
    }

    /// The one replica per id that presentation shows, in fetch order. Every
    /// question about a logical note (shown, in Recently Deleted, tagged) is
    /// answered from it after all of the id's replicas were read.
    nonisolated static func canonicalReplicas(from fetched: [NoteItem]) -> [NoteItem] {
        var newestByID: [UUID: NoteItem] = [:]

        for note in fetched {
            guard let existing = newestByID[note.id] else {
                newestByID[note.id] = note
                continue
            }

            if note.updatedAt > existing.updatedAt {
                newestByID[note.id] = note
            } else if note.updatedAt == existing.updatedAt,
                      tieBreakKey(for: note) > tieBreakKey(for: existing) {
                newestByID[note.id] = note
            }
        }

        return fetched.filter { note in
            newestByID[note.id] === note
        }
    }

    nonisolated static func itemWritingIDs(from physical: [NoteItem]) -> [UUID: UUID] {
        let created = Dictionary(grouping: physical, by: \.id).mapValues { $0.map(\.createdAt).min()! }
        var result: [UUID: UUID] = [:]
        for note in canonicalReplicas(from: physical) where note.deletedAt == nil {
            guard let owner = note.taskID else { continue }
            if let old = result[owner], (created[old]!, old.uuidString) <= (created[note.id]!, note.id.uuidString) { continue }
            result[owner] = note.id
        }
        return result
    }

    private func storedNotes(
        matching id: UUID,
        in sourceContext: ModelContext? = nil
    ) throws -> [NoteItem] {
        let replicas = try storedNotesIfPresent(matching: id, in: sourceContext)
        guard !replicas.isEmpty else {
            throw NoteReplicaMutationError.missingReplica(id)
        }
        return replicas
    }

    private func storedNotesIfPresent(
        matching id: UUID,
        in sourceContext: ModelContext? = nil
    ) throws -> [NoteItem] {
        // A note in Recently Deleted is absent for every edit and import: only
        // a restore brings it back. Copies that disagree (some deleted) stay
        // editable, and the edit makes them agree again.
        let replicas = try storedNotesIncludingDeleted(matching: id, in: sourceContext)
        return replicas.allSatisfy({ $0.deletedAt != nil }) ? [] : replicas
    }

    private func storedNotesIncludingDeleted(
        matching id: UUID,
        in sourceContext: ModelContext? = nil
    ) throws -> [NoteItem] {
        let targetID = id
        let descriptor = FetchDescriptor<NoteItem>(
            predicate: #Predicate<NoteItem> { note in
                note.id == targetID
            }
        )
        let source = sourceContext ?? context
        let rows = try source.fetch(descriptor)
        return rows
    }

#if os(macOS)
    private func storedAttachments(
        matching id: UUID,
        in sourceContext: ModelContext? = nil,
        allowMissing: Bool = false
    ) throws -> [NoteAttachment] {
        let targetID = id
        let descriptor = FetchDescriptor<NoteAttachment>(
            predicate: #Predicate<NoteAttachment> { attachment in
                attachment.id == targetID
            }
        )
        let source = sourceContext ?? context
        let replicas = try source.fetch(descriptor)
        guard allowMissing || !replicas.isEmpty else {
            throw NoteReplicaMutationError.missingReplica(id)
        }
        return replicas
    }

    private func storedAttachments(
        forNoteID noteID: UUID,
        in sourceContext: ModelContext? = nil
    ) throws -> [NoteAttachment] {
        let targetNoteID = noteID
        let descriptor = FetchDescriptor<NoteAttachment>(
            predicate: #Predicate<NoteAttachment> { attachment in
                attachment.noteID == targetNoteID
            }
        )
        let source = sourceContext ?? context
        let rows = try source.fetch(descriptor)
        return rows
    }

    static func visibleUniqueAttachments(
        from fetched: [NoteAttachment]
    ) -> [UUID: [NoteAttachment]] {
        let newestByID = canonicalAttachmentRows(from: fetched)
        // An attachment removed into Recently Deleted is stored but not shown
        // and does not count toward a note's limits.
        return Dictionary(grouping: newestByID.values.filter { $0.deletedAt == nil }) { $0.noteID }
            .mapValues { attachments in
                attachments.sorted {
                    if $0.sortIndex != $1.sortIndex { return $0.sortIndex < $1.sortIndex }
                    if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                    return $0.id.uuidString < $1.id.uuidString
                }
            }
    }

    private static func canonicalAttachmentRows(from fetched: [NoteAttachment]) -> [UUID: NoteAttachment] {
        var newestByID: [UUID: NoteAttachment] = [:]
        for attachment in fetched {
            guard let existing = newestByID[attachment.id] else {
                newestByID[attachment.id] = attachment
                continue
            }
            if attachment.updatedAt > existing.updatedAt
                || (attachment.updatedAt == existing.updatedAt
                    && String(reflecting: attachment.persistentModelID)
                    > String(reflecting: existing.persistentModelID)) {
                newestByID[attachment.id] = attachment
            }
        }
        return newestByID
    }

    /// Metadata reconciliation only reads id, digest, filename and byte count.
    /// An unchanged attachment set therefore cannot produce a different report,
    /// so a note-body edit no longer re-runs the full pass (PERF-14/PERF-008).
    /// The first load and every attachment change still reconcile completely,
    /// and a failed or cancelled pass clears the signature so the next
    /// revision retries.
    private func attachmentReconciliationSignature(_ attachments: [NoteAttachment]) -> Int {
        var hasher = Hasher()
        hasher.combine(attachments.count)
        for attachment in attachments {
            hasher.combine(attachment.id)
            hasher.combine(attachment.contentDigest)
            hasher.combine(attachment.originalFilename)
            hasher.combine(attachment.byteCount)
            // Removing or restoring an attachment changes what is shown.
            hasher.combine(attachment.deletedAt != nil)
        }
        return hasher.finalize()
    }

    private func reconcileFileStorage(with attachments: [NoteAttachment]) {
        let signature = attachmentReconciliationSignature(attachments)
        guard reconciledAttachmentSignature != signature else { return }
        reconciledAttachmentSignature = signature
        attachmentReconciliationPasses += 1
        attachmentReconciliationTask?.cancel()
        attachmentReconciliationGeneration &+= 1
        let generation = attachmentReconciliationGeneration
        let metadata = attachments.map {
            AttachmentFileReference($0, includePayload: false)
        }
        let workID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { attachmentFileTasks[workID] = nil }
            do {
                #if ATTIC_OPERATION_CRASH_TESTS
                await attachmentReconciliationWillBegin?()
                #endif
                try Task.checkCancellation()
                try await WorkspaceLegacyBridge.coordinator(for: container).finishRegisteredLaunch()
                try Task.checkCancellation()
                let report = try await attachmentFileStore.reconcileMetadata(metadata)
                guard !Task.isCancelled, generation == attachmentReconciliationGeneration else { return }
                let neededKeys = Set(report.needsMaterialization.map {
                    "\($0.id.uuidString)/\($0.digest.lowercased())"
                })
                let repairs = attachmentsByNoteID.values.flatMap { $0 }.compactMap { attachment -> AttachmentFileReference? in
                    let key = "\(attachment.id.uuidString)/\(attachment.contentDigest.lowercased())"
                    return neededKeys.contains(key) ? AttachmentFileReference(attachment) : nil
                }
                let repairFailures = await attachmentFileStore.repairMaterializations(repairs)
                guard !Task.isCancelled, generation == attachmentReconciliationGeneration else { return }
                for failure in report.failures + repairFailures {
                    reportAttachmentFailure(failure.attachmentID, message: failure.message)
                    NSLog(
                        "Attic attachment reconciliation skipped an attachment"
                    )
                }
            } catch is CancellationError {
                if generation == attachmentReconciliationGeneration { reconciledAttachmentSignature = nil }
                attachmentReconciliationLog("Attic attachment reconciliation cancelled")
            } catch {
                // Only this pass owns its signature. An obsolete failure
                // cannot invalidate a newer pass that is already succeeding.
                if generation == attachmentReconciliationGeneration { reconciledAttachmentSignature = nil }
                attachmentReconciliationLog("Attic attachment reconciliation failed")
            }
        }
        attachmentFileTasks[workID] = task
        attachmentReconciliationTask = task
    }

    private func removeMaterializationsAfterSuccessfulSave(
        _ references: [AttachmentFileReference]
    ) {
        guard !references.isEmpty else { return }
        let workID = UUID()
        attachmentFileTasks[workID] = Task { [self] in
            defer { attachmentFileTasks[workID] = nil }
            try? await attachmentFileStore.removeMaterializations(references)
        }
    }

    private func removeImportedMaterializations(
        _ imported: [ImportedAttachment]
    ) async throws {
        guard !imported.isEmpty else { return }
        try await attachmentFileStore.removeMaterializations(
            imported.map {
                AttachmentFileReference(
                    id: $0.id,
                    digest: $0.digest,
                    filename: $0.filename,
                    payload: nil
                )
            }
        )
    }
#endif

    private func observeRemoteChanges() {
        #if !ATTIC_LOCAL_ONLY
        remoteChangeObservation = NotificationCenter.default.publisher(
            for: .NSPersistentStoreRemoteChange
        )
        .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.refresh()
            // An outside import always rebuilds the shared tag inventory.
            self?.tagInventoryNeedsRebuild()
        }
        #endif
    }

    private func observeCloudKitEvents() {
        #if !ATTIC_LOCAL_ONLY
        cloudKitEventObservation = NotificationCenter.default.publisher(
            for: NSPersistentCloudKitContainer.eventChangedNotification
        )
        .compactMap { notification in
            notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                as? NSPersistentCloudKitContainer.Event
        }
        .receive(on: DispatchQueue.main)
        .sink { [weak self] event in
            guard let self, let kind = Self.activityKind(for: event.type) else { return }
            handleCloudSyncEvent(CloudSyncEventUpdate(
                id: event.identifier,
                kind: kind,
                endedAt: event.endDate,
                succeeded: event.succeeded,
                errorMessage: Self.cloudSyncErrorMessage(event.error)
            ))
        }
        #endif
    }

    private func reconcileProtectedCloudSyncActivity(for kind: CloudSyncActivityKind) {
        let shouldProtect: Bool
        switch kind {
        case .exportData:
            shouldProtect = cloudSyncProtection.protectsExport
        case .importData:
            shouldProtect = cloudSyncProtection.protectsImport
        case .setup:
            return
        }

        if shouldProtect {
            beginProtectedCloudSyncActivity(for: kind)
        } else {
            endProtectedCloudSyncActivity(for: kind)
        }
    }

    /// Keep the `LSUIElement` app out of App Nap only while Core Data is handing
    /// a local note save to CloudKit or applying an import, then release the
    /// assertion immediately. The timeout is a safety net for framework events
    /// that never complete.
    private func beginProtectedCloudSyncActivity(for kind: CloudSyncActivityKind) {
#if os(macOS)
        guard kind != .setup else { return }

        let processInfo = ProcessInfo.processInfo
        switch kind {
        case .exportData:
            if exportActivityToken == nil {
                exportActivityToken = processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep,
                    reason: "Exporting Attic notes to iCloud"
                )
            }
            exportActivityTimeoutTask?.cancel()
            exportActivityTimeoutTask = activityTimeoutTask(for: .exportData)
        case .importData:
            if importActivityToken == nil {
                importActivityToken = processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep,
                    reason: "Importing Attic notes from iCloud"
                )
            }
            importActivityTimeoutTask?.cancel()
            importActivityTimeoutTask = activityTimeoutTask(for: .importData)
        case .setup:
            break
        }
#endif
    }

    private func endProtectedCloudSyncActivity(for kind: CloudSyncActivityKind) {
#if os(macOS)
        switch kind {
        case .exportData:
            exportActivityTimeoutTask?.cancel()
            exportActivityTimeoutTask = nil
            if let exportActivityToken {
                ProcessInfo.processInfo.endActivity(exportActivityToken)
                self.exportActivityToken = nil
            }
        case .importData:
            importActivityTimeoutTask?.cancel()
            importActivityTimeoutTask = nil
            if let importActivityToken {
                ProcessInfo.processInfo.endActivity(importActivityToken)
                self.importActivityToken = nil
            }
        case .setup:
            break
        }
#endif
    }

#if os(macOS)
    private func activityTimeoutTask(
        for kind: CloudSyncActivityKind
    ) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.cloudSyncActivityTimeout)
            guard !Task.isCancelled else { return }
            self?.endProtectedCloudSyncActivity(for: kind)
        }
    }
#endif

    private static func activityKind(
        for type: NSPersistentCloudKitContainer.EventType
    ) -> CloudSyncActivityKind? {
        switch type {
        case .setup: .setup
        case .import: .importData
        case .export: .exportData
        @unknown default: nil
        }
    }

    private static func cloudSyncErrorMessage(_ error: Error?) -> String? {
        guard let error else { return nil }
        let nsError = error as NSError
        var message = "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)"
        if let underlyingError = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            message += " · \(underlyingError.domain) \(underlyingError.code): "
                + underlyingError.localizedDescription
        }
        return message
    }

    nonisolated static func normalizedTitle(_ title: String) -> String {
        title
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func hasMeaningfulBody(_ body: String) -> Bool {
        !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    nonisolated private static func tieBreakKey(for note: NoteItem) -> String {
        [
            note.title,
            note.body,
            String(note.createdAt.timeIntervalSinceReferenceDate.bitPattern),
            String(note.updatedAt.timeIntervalSinceReferenceDate.bitPattern),
            note.deletedAt.map { String($0.timeIntervalSinceReferenceDate.bitPattern) } ?? "",
            note.tagsRaw,
            String(note.contentFormat),
            note.revisionID?.uuidString ?? "",
            String(reflecting: note.persistentModelID)
        ].joined(separator: "\u{1F}")
    }
}


extension NoteStore {
    private static func makeStoreContext(_ container: ModelContainer) -> ModelContext {
        #if os(macOS)
        return WorkspaceLegacyBridge.context(for: container, captureScopes: false)
        #else
        let context = ModelContext(container); context.autosaveEnabled = false; return context
        #endif
    }
    private static func persistStoreContext(_ context: ModelContext, using writer: @escaping (ModelContext) throws -> Void) throws {
        #if os(macOS)
        try WorkspaceLegacyBridge.persist(context, using: writer, sourceName: "NoteStore", history: false)
        #else
        try writer(context)
        #endif
    }
}
