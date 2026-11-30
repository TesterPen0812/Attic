import Combine
import CoreData
import Foundation
import SwiftData

struct TaskSectionSnapshot: Identifiable {
    let status: TaskStatus
    let tasks: [TaskItem]

    var id: TaskStatus { status }
}

struct TaskScopeSnapshot {
    let sections: [TaskSectionSnapshot]
    let visibleCount: Int
    let activeCount: Int
}

enum CloudSyncActivityKind: Equatable {
    case setup
    case importData
    case exportData
}

struct CloudSyncEventUpdate: Equatable {
    let id: UUID
    let kind: CloudSyncActivityKind
    let endedAt: Date?
    let succeeded: Bool
    let errorMessage: String?
}

struct CloudSyncStatus: Equatable {
    private(set) var activeEventIDs: Set<UUID> = []
    private(set) var lastSuccessfulImportAt: Date?
    private(set) var lastSuccessfulExportAt: Date?
    private(set) var lastErrorMessage: String?
    private var lastErrorKind: CloudSyncActivityKind?

    var isSyncing: Bool { !activeEventIDs.isEmpty }

    var lastSuccessfulActivityAt: Date? {
        [lastSuccessfulImportAt, lastSuccessfulExportAt]
            .compactMap { $0 }
            .max()
    }

    var title: String {
        if isSyncing { return "Syncing…" }
        if lastErrorMessage != nil { return "Sync issue" }
        if lastSuccessfulActivityAt != nil { return "Synced" }
        return "Waiting for iCloud"
    }

    var symbolName: String {
        if isSyncing { return "arrow.triangle.2.circlepath.icloud" }
        if lastErrorMessage != nil { return "exclamationmark.icloud" }
        if lastSuccessfulActivityAt != nil { return "checkmark.icloud" }
        return "icloud"
    }

    mutating func apply(_ update: CloudSyncEventUpdate) {
        guard let endedAt = update.endedAt else {
            activeEventIDs.insert(update.id)
            return
        }

        activeEventIDs.remove(update.id)
        if update.succeeded {
            switch update.kind {
            case .setup:
                break
            case .importData:
                lastSuccessfulImportAt = endedAt
            case .exportData:
                lastSuccessfulExportAt = endedAt
            }
            if lastErrorKind == update.kind {
                lastErrorMessage = nil
                lastErrorKind = nil
            }
        } else {
            lastErrorMessage = update.errorMessage ?? "iCloud couldn't complete the sync operation."
            lastErrorKind = update.kind
        }
    }
}

struct CloudSyncProtectionState: Equatable {
    private var localSaveGeneration: UInt64 = 0
    private var exportedSaveGeneration: UInt64 = 0
    private var exportStartGenerationByID: [UUID: UInt64] = [:]
    private var activeImportEventIDs: Set<UUID> = []
    private var importRefreshPending = false

    var protectsExport: Bool {
        exportedSaveGeneration < localSaveGeneration
            || !exportStartGenerationByID.isEmpty
    }

    var protectsImport: Bool {
        !activeImportEventIDs.isEmpty || importRefreshPending
    }

    mutating func noteLocalSave() {
        localSaveGeneration &+= 1
    }

    mutating func apply(_ update: CloudSyncEventUpdate) {
        switch (update.kind, update.endedAt) {
        case (.exportData, nil):
            if exportStartGenerationByID[update.id] == nil {
                exportStartGenerationByID[update.id] = localSaveGeneration
            }
        case (.exportData, .some):
            if let coveredGeneration = exportStartGenerationByID.removeValue(forKey: update.id),
               update.succeeded {
                exportedSaveGeneration = max(exportedSaveGeneration, coveredGeneration)
            }
        case (.importData, nil):
            activeImportEventIDs.insert(update.id)
        case (.importData, .some):
            activeImportEventIDs.remove(update.id)
            importRefreshPending = true
        case (.setup, _):
            break
        }
    }

    mutating func completeImportRefresh() {
        importRefreshPending = false
    }
}

private struct TaskReplicaSnapshot: Equatable {
    let id: UUID
    let title: [UInt16]
    let statusRaw: String
    let priorityRaw: String
    let createdAt: Date
    let updatedAt: Date
    let completedAt: Date?
    var manualOrder: Int64?
    let parentID: UUID?
    private(set) var imageReferencesData: Data?
    let deletedAt: Date?
    let deletionRootID: UUID?
    let deletionMembersRaw: String
    private(set) var removedAttachmentsData: Data?
    let doneLoggedAt: Date?
    let tagsRaw: String
    let dueDayRaw: String?
    let dueTimeMinutesRaw: Int?
    let completedFromRaw: String?
    let completedFromOrder: Int64?


    var ignoringListOrder: TaskReplicaSnapshot {
        var copy = self
        copy.manualOrder = nil
        return copy
    }

    init(_ task: TaskItem) {
        id = task.id
        title = Array(task.title.utf16)
        statusRaw = task.statusRaw
        priorityRaw = task.priorityRaw
        createdAt = task.createdAt
        updatedAt = task.updatedAt
        completedAt = task.completedAt
        manualOrder = task.manualOrder
        parentID = task.parentID
        imageReferencesData = task.imageReferencesData
        deletedAt = task.deletedAt
        deletionRootID = task.deletionRootID
        deletionMembersRaw = task.deletionMembersRaw
        removedAttachmentsData = task.removedAttachmentsData
        doneLoggedAt = task.doneLoggedAt
        tagsRaw = task.tagsRaw
        dueDayRaw = task.dueDayRaw
        dueTimeMinutesRaw = task.dueTimeMinutesRaw
        completedFromRaw = task.completedFromRaw
        completedFromOrder = task.completedFromOrder
    }
}

/// What a task holds, without when it was last touched or how it was
/// deleted: two replicas with equal content show the same task.
struct TaskContentSnapshot: Equatable {
    let title: [UInt16]
    let statusRaw: String
    let priorityRaw: String
    let createdAt: Date
    let completedAt: Date?
    let manualOrder: Int64?
    let parentID: UUID?
    let imageReferencesData: Data?
    let removedAttachmentsData: Data?
    let doneLoggedAt: Date?
    let tagsRaw: String
    let dueDayRaw: String?
    let dueTimeMinutesRaw: Int?
    let completedFromRaw: String?
    let completedFromOrder: Int64?

    init(_ task: TaskItem) {
        title = Array(task.title.utf16)
        statusRaw = task.statusRaw
        priorityRaw = task.priorityRaw
        createdAt = task.createdAt
        completedAt = task.completedAt
        manualOrder = task.manualOrder
        parentID = task.parentID
        imageReferencesData = task.imageReferencesData
        removedAttachmentsData = task.removedAttachmentsData
        doneLoggedAt = task.doneLoggedAt
        tagsRaw = task.tagsRaw
        dueDayRaw = task.dueDayRaw
        dueTimeMinutesRaw = task.dueTimeMinutesRaw
        completedFromRaw = task.completedFromRaw
        completedFromOrder = task.completedFromOrder
    }
}

/// The fields an undo step puts back on a task: everything a person can
/// edit in the list, plus the ordering and completion time they imply.
struct TaskEditableState: Codable, Equatable {
    let id: UUID
    let title: String
    let statusRaw: String
    let priorityRaw: String
    let completedAt: Date?
    let manualOrder: Int64?
    let tagsRaw: String
    let dueDayRaw: String?
    let dueTimeMinutesRaw: Int?
    /// Where a finished task was finished from (see `TaskItem`): part of
    /// its completion, so an undo puts it back with the state.
    let completedFromRaw: String?
    let completedFromOrder: Int64?
    /// The main task a subtask belongs to (nil for a main task): Move to
    /// Task… and Make Standalone Task change it (control audit item 5), so
    /// their undo puts it back like any other field.
    let parentID: UUID?

    init(_ task: TaskItem) {
        id = task.id
        title = task.title
        statusRaw = task.statusRaw
        priorityRaw = task.priorityRaw
        completedAt = task.completedAt
        manualOrder = task.manualOrder
        tagsRaw = task.tagsRaw
        dueDayRaw = task.dueDayRaw
        dueTimeMinutesRaw = task.dueTimeMinutesRaw
        completedFromRaw = task.completedFromRaw
        completedFromOrder = task.completedFromOrder
        parentID = task.parentID
    }
}

private struct TaskSchedule: Equatable {
    let day: String?
    let time: Int?
    init(_ task: TaskItem) { day = task.dueDayRaw; time = task.dueTimeMinutesRaw }
    init(_ state: TaskEditableState) { day = state.dueDayRaw; time = state.dueTimeMinutesRaw }
}

enum TaskReplicaMutationError: LocalizedError {
    case missingReplica(UUID)
    case notRecentlyDeleted(UUID)
    case incompleteRestore(UUID)
    case parentNotLive(UUID)
    case attachmentNotRemoved(UUID)
    case divergentLiveCopy(UUID)

    var errorDescription: String? {
        switch self {
        case let .missingReplica(id):
            "The task replicas for \(id.uuidString) could not be loaded safely."
        case let .notRecentlyDeleted(id):
            "The task \(id.uuidString) is not in Recently Deleted."
        case .incompleteRestore:
            "Part of this deleted task is missing or its copies disagree, so it can’t be restored safely."
        case .parentNotLive:
            "Restore its main task first; this subtask returns to it."
        case .attachmentNotRemoved:
            "That attachment is not in Recently Deleted."
        case .divergentLiveCopy:
            "Another copy of this task changed after it was deleted, so it can’t be restored safely. Refresh and try again."
        }
    }
}

@MainActor
final class TaskStore: ObservableObject {
    @Published private(set) var tasks: [TaskItem] = [] {
        // The family index follows the visible list itself, not only the
        // revision counter: `$revision` sinks run in willSet, before the new
        // value stores, and must already see a deleted task gone.
        didSet { familyIndexCache = nil }
    }
    /// A task failure together with the surface that owns it. Message and
    /// owner are one value on purpose: while they were separate properties
    /// every later `lastErrorMessage = …` inherited the previous operation's
    /// owner, so a general failure that followed a family-scoped one stayed
    /// attached to that family — the main banner suppressed it and a closed
    /// family panel could not show it either.
    struct ErrorNotice: Equatable {
        let message: String
        /// The family whose panel shows the message. nil is a general or
        /// main-composer error, shown by the main panel alone.
        let owner: UUID?
    }

    @Published private(set) var errorNotice: ErrorNotice?

    var lastErrorMessage: String? { errorNotice?.message }
    /// The family a task error concerns, when it concerns one: its panel
    /// shows the message and the main panel stays quiet. nil is a general
    /// or main-composer error, shown by the main panel alone.
    var lastErrorOwnerID: UUID? { errorNotice?.owner }

    /// The user dismissed the notice, or a later success made it stale.
    func dismissError() {
        guard errorNotice != nil else { return }
        errorNotice = nil
    }

    /// The single boundary every task error passes through, so no message can
    /// reach the UI without the owner that operation decided.
    private func report(_ message: String, owner: UUID?, retryable: Bool = true) {
        errorNotice = ErrorNotice(message: message, owner: owner)
        lastErrorIsRetryable = retryable
        errorSerial &+= 1
    }

    /// A thrown failure: a refusal (the edit breaks a rule, such as
    /// completing a task with open subtasks) cannot succeed by retrying.
    private func report(_ error: Error, owner: UUID?) {
        report(error.localizedDescription, owner: owner, retryable: !(error is TaskEditRefusal))
    }

    /// Counts every failure reported, so a command can tell whether the
    /// notice is its own (`AtticLibrary` turns it into a `CommandOutcome`).
    private(set) var errorSerial: UInt64 = 0
    /// Whether the last failure reported could succeed if tried again.
    private(set) var lastErrorIsRetryable = true

    func reportUnavailableAttachment(named filename: String, owner: UUID? = nil) {
        report("“\(filename)” is missing or changed in Attic’s private storage.", owner: owner)
    }

    func reportAttachmentOpenFailure(named filename: String, error: Error, owner: UUID? = nil) {
        report("Couldn’t open “\(filename)”. \(error.localizedDescription)", owner: owner)
    }

    /// The surface that owns a failure concerning `task`. A validated child's
    /// failure belongs to its family panel, which is the only place that row
    /// can be acted on; a root's belongs to the main panel. Orphaned,
    /// self-linked and nested links resolve to nil because `parent(of:)` and
    /// the family index already present them as roots — naming a family that
    /// has no panel would hide the message from every surface.
    private func familyOwner(of task: TaskItem) -> UUID? {
        parent(of: task)?.id
    }

    /// The owner for an operation that names a family directly rather than a
    /// row, such as creating a subtask. The family exists only while that id
    /// is a live top-level task; anything else is a general failure.
    private func familyOwner(forParentID parentID: UUID?) -> UUID? {
        guard let parentID, let parent = task(withID: parentID),
              parent.parentID == nil else { return nil }
        return parentID
    }

    /// The same rule for an operation that only has an id: a row that is gone
    /// leaves the failure general, which is where it can still be read.
    private func familyOwner(forTaskID taskID: UUID) -> UUID? {
        guard let task = task(withID: taskID) else { return nil }
        return familyOwner(of: task)
    }
    /// Wired by AtticLibrary to the shared tag inventory. No store scans on save.
    var tagInventoryWillSave: (ModelContext) -> Void = { _ in }
    var tagInventoryDidSave: () -> Void = {}
    /// A reload read every task row: every replica, deleted ones included,
    /// from one committed context. The shared inventory reconciles from
    /// them, and treats a row it holds but is not given as gone, so never
    /// pass a partial or filtered list.
    var tagInventoryDidReload: (_ allRows: [TaskItem]) -> Void = { _ in }
    /// What the store holds is not known from here: a failed save (its
    /// outcome is not proven), a failed reload, an outside import. The shared
    /// inventory rebuilds from the store.
    var tagInventoryNeedsRebuild: () -> Void = {}
    /// `refresh()` ran: a reload after a commit made elsewhere, which may
    /// have changed other kinds too.
    var tagInventoryRefreshed: () -> Void = {}

    @Published private(set) var revision: UInt64 = 0
    /// The two moments of a `revision` for a listener that keeps something
    /// drawn in step with the store (the Tasks page's row states, PR 48).
    /// `$revision` sends in willSet, so its subscribers run before the value
    /// is stored, and SwiftUI can run bodies inside that send or as soon as
    /// the call returns: neither is a moment to bring drawn state up.
    enum RevisionMoment {
        /// The tasks, `taskDataRevision` and `revisionChangedTaskIDs` are
        /// final and `revision` is about to move: nothing has been sent for
        /// it yet. What `$revision`'s subscribers see, before any of them.
        case willSend
        /// `revision` is stored and this publication changes nothing more.
        case stored
    }
    /// Sent at every publication of `revision`, around it (`RevisionMoment`).
    let revisionMoments = PassthroughSubject<RevisionMoment, Never>()
    /// Task-row state changes only on durable task publications; task-writing
    /// search can publish `revision` without invalidating the unfiltered list.
    private(set) var taskDataRevision: UInt64 = 0
    /// IDs touched by the most recently published revision. Nil means a
    /// full reload or an uncertain change; subscribers must then refresh.
    private(set) var revisionChangedTaskIDs: Set<UUID>?
    @Published private(set) var cloudSyncStatus = CloudSyncStatus()
    /// The command layer built over this store (the app has one), so a page
    /// handed only the store still records its changes in the same undo
    /// history agents use. Set by `AtticLibrary`.
    weak var commandLibrary: AtticLibrary?

    let container: ModelContainer
    private var context: ModelContext {
        didSet { contextGeneration &+= 1 }
    }
    /// Counts the times the store started reading through a new context. A
    /// page that keeps rows it read (the Done log) reads them again when this
    /// changed, so it never presents rows of a context the store let go.
    private(set) var contextGeneration: UInt64 = 0
    private var taskEditNeedsReload = false
    /// The last list read failed, so the list may lack tasks that are saved.
    var hasUnresolvedTaskReload: Bool { taskEditNeedsReload }
    private let now: () -> Date
    let taskImageFiles: TaskImageFiles
    @Published private(set) var importingAttachmentTaskIDs: Set<UUID> = []
    /// Phase 3 slice 2: which families' files are in their note, and their
    /// Earlier files (UX plan § 2.4, § 13).
    let fileMigration = TaskFilesState()
    private let persist: (ModelContext) throws -> Void
    private(set) var remoteChangeObservation: AnyCancellable?
    private(set) var cloudKitEventObservation: AnyCancellable?
    private(set) var cloudImportRefreshTask: Task<Void, Never>?
    private var cloudSyncProtection = CloudSyncProtectionState()
#if os(macOS)
    private(set) var exportActivityToken: NSObjectProtocol?
    private(set) var importActivityToken: NSObjectProtocol?
    private(set) var exportActivityTimeoutTask: Task<Void, Never>?
    private(set) var importActivityTimeoutTask: Task<Void, Never>?
#endif
    private var snapshotCache: [TaskScope: (revision: UInt64, snapshot: TaskScopeSnapshot)] = [:]
    #if DEBUG
    private var modelScopeSnapshotBuilds = 0
    /// Scope snapshots built, on models or on records: whoever asked, each build walks a scope.
    var scopeSnapshotBuildCount: Int { modelScopeSnapshotBuilds + recordIndex.snapshotBuilds }
    #endif
    /// Family relationships indexed once per revision (see `familyIndex`).
    private var familyIndexCache: FamilyIndex?
    /// Every listed task as a value, kept in step before each revision moves (`TaskRecord`).
    /// Pages read these (`TaskStore+Records.swift`); the models stay with the store.
    let recordIndex = TaskRecordIndex()
    #if DEBUG
    /// Test seam: check at every publication that the records equal the shown tasks.
    static var checksRecordsAtPublish = false
    private(set) var recordCheckFailures: [String] = []
    #endif

    /// `id → task`, the visible root list, and `parent → children`, built in
    /// one pass over the visible tasks and reused until the next mutation.
    /// Row bodies ask for a family's children several times per evaluation,
    /// so each lookup must be O(1) rather than a scan of every task. Child
    /// rows are sorted per family on first use: the index is rebuilt after
    /// every mutation, and eagerly materializing sort keys for every family
    /// made each post-edit snapshot dominate toggle cost at scale (every
    /// model property read goes through SwiftData's storage).
    private final class FamilyIndex {
        var revision: UInt64
        private(set) var byID: [UUID: TaskItem]
        let positions: [UUID: Int]
        let parentIDs: [UUID: UUID]
        /// Tasks that are not a validated child of a live top-level parent:
        /// true roots plus orphaned, self-linked and nested links, which stay
        /// visible instead of vanishing (same rule as `parent(of:)`).
        private(set) var roots: [TaskItem]
        private let rootPositions: [UUID: Int]
        private var childrenByParent: [UUID: [TaskItem]]
        private var sortedChildrenByParent: [UUID: [TaskItem]] = [:]

        init(
            revision: UInt64,
            byID: [UUID: TaskItem],
            positions: [UUID: Int], parentIDs: [UUID: UUID],
            roots: [TaskItem],
            childrenByParent: [UUID: [TaskItem]]
        ) {
            self.revision = revision
            self.byID = byID
            self.positions = positions; self.parentIDs = parentIDs
            self.roots = roots
            self.rootPositions = Dictionary(uniqueKeysWithValues: roots.enumerated().map { ($0.element.id, $0.offset) })
            self.childrenByParent = childrenByParent
        }

        func canRebind(_ rows: [TaskItem]) -> Bool {
            rows.allSatisfy { byID[$0.id] != nil && parentIDs[$0.id] == $0.parentID }
        }
        func isRoot(_ id: UUID) -> Bool { rootPositions[id] != nil }
        func rebind(_ rows: [TaskItem], revision: UInt64) {
            for row in rows {
                let id = row.id
                byID[id] = row
                if let position = rootPositions[id] { roots[position] = row }
                else if let parent = parentIDs[id], let position = childrenByParent[parent]?.firstIndex(where: { $0.id == id }) {
                    childrenByParent[parent]?[position] = row
                    sortedChildrenByParent.removeValue(forKey: parent)
                }
            }
            self.revision = revision
        }

        func children(of parentID: UUID) -> [TaskItem] {
            if let sorted = sortedChildrenByParent[parentID] { return sorted }
            guard let unsorted = childrenByParent[parentID] else { return [] }
            // Sort keys are read once per task: comparators must not re-read
            // model properties O(n log n) times.
            let sorted = unsorted
                .map(SubtaskSortKey.init)
                .sorted(by: SubtaskSortKey.comesBefore)
                .map(\.task)
            sortedChildrenByParent[parentID] = sorted
            return sorted
        }

        func hasChildren(_ parentID: UUID) -> Bool {
            childrenByParent[parentID]?.isEmpty == false
        }
    }
    private static let manualOrderStride: Int64 = 1_024
    #if ATTIC_OPERATION_CRASH_TESTS
    var onSaveTiming: ((String, Duration) -> Void)?
    #endif
#if os(macOS)
    private static let cloudSyncActivityTimeout: Duration = .seconds(120)
#endif

    init(
        container: ModelContainer,
        now: @escaping () -> Date = Date.init,
        persist: @escaping (ModelContext) throws -> Void = { try $0.save() },
        taskImageFiles: TaskImageFiles = .shared
    ) {
        self.container = container
        context = Self.makeStoreContext(container)
        self.now = now
        self.persist = persist
        self.taskImageFiles = taskImageFiles
        #if os(macOS)
        if let coordinator = try? WorkspaceLegacyBridge.coordinator(for: container) {
            coordinator.registerLegacyFiles(taskImageFiles.files)
            taskImageFiles.files.registerByteOwners(coordinator.ownership.identity) { [weak self] in
            await MainActor.run {
                guard let self else { return nil }
                do {
                    let fresh = ModelContext(self.container)
                    var ids = Set(try fresh.fetch(WholeTableRead.all(TaskItem.self)).flatMap { try WorkspacePurge.legacyReferences($0).map(\.id) })
                    ids.formUnion(try TaskAttachmentMigration.coveredAttachmentIDs(in: fresh))
                    let coordinator = try WorkspaceLegacyBridge.coordinator(for: self.container)
                    ids.formUnion(coordinator.retainedHistoryBytes)
                    ids.formUnion(coordinator.retainedRecoveryBytes)
                    let generation = coordinator.ledger.generation
                    let history = coordinator.retainedHistoryBytes, recovery = coordinator.retainedRecoveryBytes
                    return AttachmentByteOwnership(ids: ids, isCurrent: {
                        coordinator.ledger.generation == generation && coordinator.retainedHistoryBytes == history
                            && coordinator.retainedRecoveryBytes == recovery
                    })
                } catch { return nil }
            }
            }
        }
        #endif
        migrateListOrderIfNeeded()
        // A failed migration stays on screen: refresh() clears notices.
        let migrationNotice = errorNotice
        do { try reloadTasks(using: context); errorNotice = nil }
        catch { report(error, owner: nil) }
        if let migrationNotice, errorNotice == nil { errorNotice = migrationNotice }
        // Deferred iPhone/CloudKit work stays dormant in local-only builds,
        // exactly as NoteStore and CanvasStore keep theirs: no observers, no
        // event handling, no activity assertions.
        #if !ATTIC_LOCAL_ONLY
        observeRemoteChanges()
        observeCloudKitEvents()
        #endif
    }

    /// The Phase 1 order migration (spec: "task states migrate in phase 1;
    /// nothing is deleted"). Before Phase 1 a list sorted by priority first,
    /// and `manualOrder` ordered each (state, priority) group on its own;
    /// from Phase 1 one manual order runs through each state group. So that
    /// no list changes order when this version first opens a store, each
    /// state group of main tasks that still holds version-0 rows gets fresh,
    /// spaced orders that reproduce exactly what it showed.
    ///
    /// - Rows already on version 1 keep their order, first; version-0 rows
    ///   follow in the order the old sort gave them. (Only seeds and tests
    ///   mix versions: the migration marks every row of the store at once.)
    /// - Groups are read from the replica presentation shows; every replica
    ///   of a moved task takes its new order, and no other field is touched,
    ///   not even `updatedAt`, so no copy starts to win.
    /// - Every version-0 row (subtasks, rows in Recently Deleted and in the
    ///   Done log included) is marked version 1 in the same save, so the
    ///   migration runs once per store, travels with the store, and a failed
    ///   save leaves the store exactly as it was (it is retried next launch).
    ///
    /// Returns how many rows it marked; 0 when there was nothing to do or the
    /// save failed (reported).
    @discardableResult
    func migrateListOrderIfNeeded() -> Int {
        let migration = Self.makeStoreContext(container)
        do {
            var pending = FetchDescriptor<TaskItem>(predicate: #Predicate { $0.listOrderVersion == 0 })
            pending.fetchLimit = 1
            guard try !migration.fetch(pending).isEmpty else { return 0 }

            let stored = try migration.fetch(WholeTableRead.all(TaskItem.self))
            let replicasByID = Dictionary(grouping: stored, by: \.id)
            let live = Self.canonicalReplicas(from: stored).filter { $0.deletedAt == nil && $0.doneLoggedAt == nil }
            let liveByID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Same root rule as the family index: a child counts only under a
            // live main task; orphaned or nested links show as main tasks.
            let roots = live.filter { task in
                guard let parentID = task.parentID, parentID != task.id,
                      let parent = liveByID[parentID], parent.parentID == nil else { return true }
                return false
            }
            let stride = Self.manualOrderStride
            var orderChanges: [(TaskItem, Int64)] = []
            for (_, group) in Dictionary(grouping: roots, by: \.statusRaw) {
                let legacy = group.filter { $0.listOrderVersion == 0 }
                guard !legacy.isEmpty else { continue }
                let current = group.filter { $0.listOrderVersion != 0 }
                    .map(SectionSortKey.init).sorted(by: SectionSortKey.comesBefore).map(\.task)
                let migrated = legacy
                    .map(LegacySectionSortKey.init).sorted(by: LegacySectionSortKey.comesBefore).map(\.task)
                let ordered = current + migrated
                for (index, task) in ordered.enumerated() {
                    let order = Int64(ordered.count - index) * stride
                    for replica in replicasByID[task.id] ?? [] where replica.manualOrder != order {
                        orderChanges.append((replica, order))
                    }
                }
            }
            let participating = Dictionary((stored.filter { $0.listOrderVersion == 0 } + orderChanges.map { $0.0 }).map {
                ($0.persistentModelID, $0)
            }, uniquingKeysWith: { first, _ in first })
            let preserved = participating.mapValues { TaskReplicaSnapshot($0).ignoringListOrder }
            let generations = participating.mapValues { $0.associationGeneration }
            for (replica, order) in orderChanges { replica.manualOrder = order }
            let pendingRows = stored.filter { $0.listOrderVersion == 0 }
            for row in pendingRows { row.listOrderVersion = TaskItem.currentListOrderVersion }
            // This launch-only bookkeeping save changes exactly the two order
            // fields; it does not acquire operation tokens or classify a write.
            guard migration.insertedModelsArray.isEmpty, migration.deletedModelsArray.isEmpty,
                  migration.changedModelsArray.allSatisfy({ model in
                      guard let row = model as? TaskItem else { return false }
                      return preserved[row.persistentModelID] == TaskReplicaSnapshot(row).ignoringListOrder
                          && generations[row.persistentModelID] == row.associationGeneration
                          && row.listOrderVersion == TaskItem.currentListOrderVersion
                  }) else { throw WorkspaceFoundationError.conflict }
            try WorkspaceLegacyBridge.coordinator(for: container).saveListOrderMigration(migration, using: persist)
            context = migration
            let marked = pendingRows.count
            return marked
        } catch {
            migration.rollback()
            report("Attic couldn’t update the task order for this version: \(error.localizedDescription)", owner: nil)
            return 0
        }
    }

    /// Indexed lookup of a visible task in the current presentation.
    func task(withID id: UUID) -> TaskItem? { familyIndex.byID[id] }

    private var familyIndex: FamilyIndex {
        if let familyIndexCache, familyIndexCache.revision == revision {
            return familyIndexCache
        }
        #if DEBUG
        modelFamilyIndexRebuilds += 1
        modelFamilyIndexRowsBuilt += tasks.count
        #endif
        var byID: [UUID: TaskItem] = [:]
        var positions: [UUID: Int] = [:], parents: [UUID: UUID] = [:]
        var records: [(UUID, TaskItem)] = []
        byID.reserveCapacity(tasks.count)
        for (offset, task) in tasks.enumerated() {
            let id = task.id
            if byID[id] == nil {
                byID[id] = task; positions[id] = offset; records.append((id, task))
                if let parent = task.parentID { parents[id] = parent }
            }
        }
        var childrenByParent: [UUID: [TaskItem]] = [:]
        var roots: [TaskItem] = []
        for (id, task) in records {
            // Same root-validation rule as parent(of:): a child counts only
            // under a live top-level parent; orphaned links stay visible as
            // roots instead of vanishing.
            if let parentID = parents[id], parentID != id,
               byID[parentID] != nil, parents[parentID] == nil {
                childrenByParent[parentID, default: []].append(task)
            } else {
                roots.append(task)
            }
        }
        let index = FamilyIndex(
            revision: revision, byID: byID, positions: positions, parentIDs: parents, roots: roots,
            childrenByParent: childrenByParent
        )
        familyIndexCache = index
        return index
    }

    private struct SubtaskSortKey {
        let task: TaskItem
        let isDone: Bool
        let manualOrder: Int64?
        let createdAt: Date
        let id: UUID

        init(_ task: TaskItem) {
            self.task = task
            isDone = task.statusRaw == TaskStatus.done.rawValue
            manualOrder = task.manualOrder
            createdAt = task.createdAt
            id = task.id
        }

        static func comesBefore(_ lhs: SubtaskSortKey, _ rhs: SubtaskSortKey) -> Bool {
            if lhs.isDone != rhs.isDone { return !lhs.isDone }
            if lhs.manualOrder != rhs.manualOrder {
                return (lhs.manualOrder ?? 0) > (rhs.manualOrder ?? 0)
            }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Section ordering key, read once per task per rebuild. Within a state
    /// group the order is manual (drag), newest placement on top; priority
    /// shows on the status ring and no longer sorts (spec § Tasks). Rows
    /// without an order (none after the Phase 1 migration, except seeds and
    /// tests) follow, most recently changed first.
    private struct SectionSortKey {
        let task: TaskItem
        let statusRaw: String
        let manualOrder: Int64?
        let updatedAt: Date
        let id: UUID

        init(_ task: TaskItem) {
            self.task = task
            statusRaw = task.listedStatus.rawValue
            manualOrder = task.manualOrder
            updatedAt = task.updatedAt
            id = task.id
        }

        static func comesBefore(_ lhs: SectionSortKey, _ rhs: SectionSortKey) -> Bool {
            switch (lhs.manualOrder, rhs.manualOrder) {
            case let (.some(lhsOrder), .some(rhsOrder)) where lhsOrder != rhsOrder:
                return lhsOrder > rhsOrder
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                break
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// The order a list showed before Phase 1: priority first, then the
    /// manual order kept per (state, priority) group, then the newest
    /// change. Used only to migrate that order (`migrateListOrderIfNeeded`).
    private struct LegacySectionSortKey {
        let task: TaskItem
        let priorityRank: Int
        let manualOrder: Int64?
        let updatedAt: Date
        let id: UUID

        init(_ task: TaskItem) {
            self.task = task
            priorityRank = task.priority.sortRank
            manualOrder = task.manualOrder
            updatedAt = task.updatedAt
            id = task.id
        }

        static func comesBefore(_ lhs: LegacySectionSortKey, _ rhs: LegacySectionSortKey) -> Bool {
            if lhs.priorityRank != rhs.priorityRank {
                return lhs.priorityRank > rhs.priorityRank
            }
            switch (lhs.manualOrder, rhs.manualOrder) {
            case let (.some(lhsOrder), .some(rhsOrder)) where lhsOrder != rhsOrder:
                return lhsOrder > rhsOrder
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                break
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    @discardableResult
    func create(
        title: String,
        priority: TaskPriority = .none,
        status: TaskStatus = .todo,
        parentID: UUID? = nil,
        attachments: [TaskImageReference] = []
    ) -> TaskItem? {
        commit([TaskDraft(
            title: title,
            priority: priority,
            status: status,
            parentID: parentID,
            attachments: attachments
        )])?.first
    }

    /// Turns drafts into tasks in one save: either every draft becomes a
    /// task or none does. Drafts keep their order: the first ends up highest
    /// in its group, as if each later one had been added below it. Returns
    /// the tasks in draft order, or nil after reporting why nothing changed
    /// (a draft with no title is refused silently, like an empty add bar).
    @discardableResult
    func commit(_ drafts: [TaskDraft], ids: [UUID]? = nil) -> [TaskItem]? {
        guard !drafts.isEmpty else { return [] }
        guard drafts.allSatisfy({ !Self.normalized($0.title).isEmpty }) else { return nil }
        let ids = ids ?? drafts.map { _ in UUID() }
        guard ids.count == drafts.count, Set(ids).count == ids.count else { return nil }
        let parentIDs = Set(drafts.map(\.parentID))
        let owner = parentIDs.count == 1 ? familyOwner(forParentID: parentIDs.first ?? nil) : nil
        guard prepareTaskEdit(owner: owner) else { return nil }
        do {
            let created = try stageCreation(drafts, ids: ids, timestamp: now())
            guard save(owner: owner) else { return nil }
            return created.map { task(withID: $0.id) ?? $0 }
        } catch {
            context.rollback()
            try? reloadTasks()
            report(error.localizedDescription, owner: owner)
            return nil
        }
    }

    private func stageCreation(_ drafts: [TaskDraft], ids: [UUID], timestamp: Date, allowingBlankTitle: Bool = false) throws -> [TaskItem] {
        guard ids.count == drafts.count else { throw TaskEditRefusal("Task identity count does not match the draft count.") }
        // Note conversion keeps the literal title, including an empty one.
        let titles = drafts.map { allowingBlankTitle ? $0.title : Self.normalized($0.title) }
        guard allowingBlankTitle || titles.allSatisfy({ !$0.isEmpty }) else { throw TaskEditRefusal("A task needs a title.") }
        let parentIDs = Set(drafts.map(\.parentID))
        var created: [TaskItem?] = Array(repeating: nil, count: drafts.count)
            for parentID in parentIDs.compactMap({ $0 }) {
                let parents = try storedTasks(matching: parentID)
                guard task(withID: parentID) != nil,
                      parents.allSatisfy({ $0.parentID == nil && $0.status != .done
                          && $0.deletedAt == nil && $0.doneLoggedAt == nil }) else {
                    throw TaskEditRefusal("Subtasks need an unfinished main task. Reopen the main task first.")
                }
            }
            // Main tasks are inserted last-first: each new task is placed
            // above the ones already in its group, so the first draft ends up
            // on top. Subtasks follow canonical insertion (Phase 3 UX plan
            // § 2.3.1): after the last subtask of their state group, in the
            // drafts' order.
            let subtaskIndices = drafts.indices.filter { drafts[$0].parentID != nil }
            let taskIndices = drafts.indices.filter { drafts[$0].parentID == nil }
            for index in Array(taskIndices.reversed()) + subtaskIndices {
                let draft = drafts[index]
                // A lone task in an unordered group stays unordered, exactly as
                // before; a batch is ordered explicitly so its tasks, which
                // share one timestamp, keep the drafts' order.
                let manualOrder = draft.parentID != nil
                    ? try endManualOrder(status: draft.status, parentID: draft.parentID, batch: drafts.count > 1, updatedAt: timestamp)
                    : try nextManualOrder(
                        status: draft.status,
                        parentID: draft.parentID,
                        updatedAt: timestamp
                    ) ?? (drafts.count > 1 ? Self.manualOrderStride : nil)
                let task = TaskItem(
                    id: ids[index],
                    title: titles[index],
                    status: draft.status,
                    priority: draft.priority,
                    createdAt: timestamp,
                    completedAt: draft.status == .done ? timestamp : nil,
                    manualOrder: manualOrder,
                    parentID: draft.parentID
                )
                task.tags = draft.tags
                task.dueDay = draft.dueDay
                task.dueTimeMinutes = draft.dueTimeMinutes
                task.listOrderVersion = TaskItem.currentListOrderVersion
                // References the composer already imported are bound in this
                // same save, so a new task never exists without them (or they
                // without it).
                if !draft.attachments.isEmpty {
                    task.imageReferencesData = try JSONEncoder().encode(draft.attachments)
                }
                context.insert(task)
                tasks.append(task)
                created[index] = task
            }
        return created.compactMap { $0 }
    }

    #if os(macOS)
    /// A staging-only adapter invokes the same guarded family machinery on a
    /// supplied context. It has no observers and cannot persist or publish.
    private init(staging context: ModelContext, timestamp: Date) throws {
        self.container = context.container
        self.context = context
        self.now = { timestamp }
        self.persist = { _ in throw WorkspaceFoundationError.conflict }
        self.taskImageFiles = TaskImageFiles(rootURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("AtticWorkspaceStaging-\(UUID().uuidString)"))
        self.tasks = try context.fetch(WholeTableRead.all(TaskItem.self)).filter { $0.deletedAt == nil }
    }

    static func stageCreation(in context: ModelContext, drafts: [TaskDraft], ids: [UUID], timestamp: Date, allowingBlankTitle: Bool = false) throws -> [TaskItem] {
        let adapter = try TaskStore(staging: context, timestamp: timestamp)
        let rows = try adapter.stageCreation(drafts, ids: ids, timestamp: timestamp, allowingBlankTitle: allowingBlankTitle)
        WorkspaceCrashHook.reach("K3-task")
        return rows
    }

    static func stageUpdate(in context: ModelContext, taskID: UUID, title: String? = nil,
                            status: TaskStatus? = nil, tags: [String]? = nil, timestamp: Date) throws {
        let adapter = try TaskStore(staging: context, timestamp: timestamp)
        guard let task = adapter.task(withID: taskID) else { throw WorkspaceFoundationError.conflict }
        _ = try adapter.stageUpdate(task, title: title, status: status, tags: tags, at: timestamp)
        WorkspaceCrashHook.reach("K3-task")
    }


    #endif

    @discardableResult
    func rename(_ task: TaskItem, to title: String) -> Bool {
        update(task, title: title)
    }

    @discardableResult
    func setPriority(_ priority: TaskPriority, for task: TaskItem) -> Bool {
        update(task, priority: priority)
    }

    @discardableResult
    func setStatus(_ status: TaskStatus, for task: TaskItem, allowingUnfinishedSubtasks: Bool = false) -> Bool {
        update(task, status: status, allowingUnfinishedSubtasks: allowingUnfinishedSubtasks)
    }

    /// Applies a task edit as one SwiftData transaction so callers never see
    /// a partially persisted title, priority, or status change.
    @discardableResult
    func update(
        _ task: TaskItem,
        title: String? = nil,
        priority: TaskPriority? = nil,
        status: TaskStatus? = nil,
        tags: [String]? = nil,
        dueDay: DueDay?? = nil,
        dueTimeMinutes: Int?? = nil,
        allowingUnfinishedSubtasks: Bool = false
    ) -> Bool {
        guard prepareTaskEdit(owner: familyOwner(of: task)) else { return false }
        guard let task = tasks.first(where: { $0.id == task.id }) else { return false }
        // Every refusal and every failure below concerns this row, so they all
        // belong to the surface that owns it: a child's family panel, or the
        // main panel for a root.
        let owner = familyOwner(of: task)
        if let title, Self.normalized(title).isEmpty { return false }
        let retainedEdits = RetainedTaskEdits()
        let changed: Bool
        do {
            changed = try stageUpdate(task, title: title, priority: priority, status: status, tags: tags,
                                      dueDay: dueDay, dueTimeMinutes: dueTimeMinutes, allowingUnfinishedSubtasks: allowingUnfinishedSubtasks, retaining: retainedEdits)
        } catch {
            if rollback(retaining: retainedEdits) { try? reloadTasks() }
            report(error, owner: owner)
            return false
        }
        return changed ? save(owner: owner, retaining: retainedEdits) : true
    }

    /// A refused edit: the reason is shown to the person.
    private struct TaskEditRefusal: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// SwiftData on macOS 26 can roll back its context without reverting
    /// retained model instances. Keep each instance's own values, including
    /// divergent replicas, until the edit's save outcome is known.
    final class RetainedTaskEdits {
        /// One typed field table drives capture, change detection and restore.
        /// Keep the raw clock after the day: the day's observer can clear it.
        private static let fields: [Field] = [
            Field("title", \.title),
            Field("statusRaw", \.statusRaw),
            Field("priorityRaw", \.priorityRaw),
            Field("completedAt", \.completedAt),
            Field("manualOrder", \.manualOrder),
            Field("parentID", \.parentID),
            Field("tagsRaw", \.tagsRaw),
            Field("dueDayRaw", \.dueDayRaw),
            Field("dueTimeMinutesRaw", \.dueTimeMinutesRaw),
            Field("completedFromRaw", \.completedFromRaw),
            Field("completedFromOrder", \.completedFromOrder),
            Field("updatedAt", \.updatedAt),
            Field("listOrderVersion", \.listOrderVersion),
            Field("doneLoggedAt", \.doneLoggedAt)
        ]
        static var restoredFields: Set<String> { Set(fields.map(\.name)) }

        /// Guarded edit commands do not write these fields. The schema test
        /// requires every new stored attribute or relationship to be decided.
        static let notWrittenByEditCommands: [String: String] = [
            "id": "Edits preserve the task's logical identity.",
            "createdAt": "Edits preserve the original creation time.",
            "associationGeneration": "Only workspace association and lifecycle commands bump this generation.",
            "imageReferencesData": "Only attachment commands change file references.",
            "removedAttachmentsData": "Only attachment commands change removed-file history.",
            "deletedAt": "Only lifecycle commands change soft deletion.",
            "deletionGroupID": "Only lifecycle commands change deletion groups.",
            "deletionRootID": "Only lifecycle commands change deletion roots.",
            "deletionMembersRaw": "Only lifecycle commands change deletion membership."
        ]

        private struct CapturedField {
            let hasChanged: () -> Bool
            let apply: () -> Void
        }

        private struct Field {
            let name: String
            let capture: (TaskItem) -> CapturedField

            init<Value: Equatable>(_ name: String, _ keyPath: ReferenceWritableKeyPath<TaskItem, Value>) {
                self.name = name
                capture = { task in
                    let value = task[keyPath: keyPath]
                    return CapturedField(hasChanged: { task[keyPath: keyPath] != value },
                                         apply: { task[keyPath: keyPath] = value })
                }
            }
        }

        private var restorations: [ObjectIdentifier: () -> Bool] = [:]

        func capture(_ task: TaskItem) {
            let key = ObjectIdentifier(task)
            guard restorations[key] == nil else { return }
            let snapshot = Self.fields.map { $0.capture(task) }
            restorations[key] = {
                guard snapshot.contains(where: { $0.hasChanged() }) else { return false }
                snapshot.forEach { $0.apply() }
                return true
            }
        }

        func capture(_ tasks: [TaskItem]) { tasks.forEach(capture) }
        func restore() -> Bool {
            var restored = false
            for restoration in restorations.values {
                if restoration() { restored = true }
            }
            return restored
        }
    }

    @discardableResult
    private func rollback(retaining edits: RetainedTaskEdits?) -> Bool {
        context.rollback()
        guard edits?.restore() == true else { return false }
        // Restoration setters dirty the old context. Abandon it even when
        // the following presentation reload fails; never save these values.
        context = Self.makeStoreContext(container)
        taskEditNeedsReload = true
        return true
    }

    /// Command entry points recover once before collecting Undo snapshots
    /// or deriving a family scope. UI and snapshot lookups stay read-only.
    ///
    /// This is the store's one staging entry (board id undo-unresolved-staging): every command that stages on
    /// `context` passes it first. The context also needs replacing when the bridge has marked it spent, which a
    /// journaled commit does (the context still holds what was committed): that is the bridge's fact, read here,
    /// not a second flag beside `taskEditNeedsReload`.
    func prepareTaskEdit(owner: UUID? = nil) -> Bool {
        let spent = WorkspaceLegacyBridge.isSpent(context)
        guard taskEditNeedsReload || spent else { return true }
        #if DEBUG
        if spent { lastSpentContextUnsaved = (try? WorkspaceLegacyBridge.unsavedChanges(in: context)) ?? ["unreadable"] }
        #endif
        do {
            try reloadTasks()
            return true
        } catch {
            report(error.localizedDescription, owner: owner)
            return false
        }
    }

    /// Writes one edit into the context without saving (see `update`), so a
    /// batch can stage several and save once. Returns whether anything
    /// changed; throws when the edit is refused or a read fails, leaving it
    /// to the caller to roll the context back.
    private func stageUpdate(
        _ task: TaskItem,
        title: String? = nil,
        priority: TaskPriority? = nil,
        status: TaskStatus? = nil,
        tags: [String]? = nil,
        dueDay: DueDay?? = nil,
        dueTimeMinutes: Int?? = nil,
        allowingUnfinishedSubtasks: Bool = false,
        at fixedTimestamp: Date? = nil,
        retaining edits: RetainedTaskEdits? = nil
    ) throws -> Bool {
        let normalizedTitle = title.map(Self.normalized)
        if let normalizedTitle, normalizedTitle.isEmpty { throw TaskEditRefusal("A task needs a title.") }
        // The workspace guard compares against the presented baseline, but
        // refusal restoration must keep any values refreshed by this fetch.
        WorkspaceLegacyBridge.captureBeforeMutation(task, in: context)
        let replicas = try storedTasks(matching: task.id)
        edits?.capture(replicas)
        edits?.capture(task)

        let destinationTitle = normalizedTitle ?? task.title
        let destinationPriority = priority ?? task.priority
        var destinationStatus = status ?? task.listedStatus
        let destinationTagsRaw = tags.map { AtticTag.encode($0) } ?? task.tagsRaw
        var destinationDueDayRaw = dueDay.map { $0?.rawValue } ?? task.dueDayRaw
        // Dating a Backlog task moves it to Now. Merely moving it to Backlog
        // preserves its existing schedule (Accepted 2026-11-05).
        if destinationStatus == .backlog {
            if case .some(.some) = dueDay {
                destinationStatus = .todo
            }
        }
        if let requested = dueTimeMinutes, let minutes = requested,
           destinationDueDayRaw == nil || !(0..<1440).contains(minutes) {
            throw TaskEditRefusal("A task time needs a date and a valid time of day.")
        }
        if let requested = dueTimeMinutes, requested != nil, dueDay == nil,
           replicas.contains(where: { $0.dueDay == nil }) {
            throw TaskEditRefusal("Set a date on every copy before adding a task time.")
        }
        let destinationTime = destinationDueDayRaw == nil ? nil : (dueTimeMinutes ?? task.dueTimeMinutes)

        // Status rules are checked against every stored replica, but only
        // the rows they concern: a title or priority edit fetches nothing.
        if destinationStatus != task.status {
            let doneRaw = TaskStatus.done.rawValue
            if destinationStatus == .done, !allowingUnfinishedSubtasks {
                let taskID = task.id
                var unfinishedChildren = FetchDescriptor<TaskItem>(
                    predicate: #Predicate {
                        $0.parentID == taskID && $0.statusRaw != doneRaw && $0.deletedAt == nil
                    }
                )
                unfinishedChildren.fetchLimit = 1
                if try !context.fetch(unfinishedChildren).isEmpty {
                    throw TaskEditRefusal("Finish the subtasks before completing this task.")
                }
            }
            if destinationStatus != .done, task.status == .done, let parentID = task.parentID {
                var doneParents = FetchDescriptor<TaskItem>(
                    predicate: #Predicate {
                        $0.id == parentID && $0.statusRaw == doneRaw && $0.deletedAt == nil
                    }
                )
                doneParents.fetchLimit = 1
                if try !context.fetch(doneParents).isEmpty {
                    throw TaskEditRefusal("Reopen the main task before reopening a subtask.")
                }
            }
        }
        let titleChanged = destinationTitle != task.title
        let priorityChanged = destinationPriority != task.priority
        let statusChanged = destinationStatus != task.status
        let tagsChanged = destinationTagsRaw != task.tagsRaw
        let dueChanged = destinationDueDayRaw != task.dueDayRaw
            || (dueDay != nil && replicas.contains { $0.dueDayRaw != destinationDueDayRaw })
        let clearsDate = destinationDueDayRaw == nil && dueDay != nil
        let timeChanged = destinationTime != task.dueTimeMinutes
            || ((dueTimeMinutes != nil || clearsDate) && replicas.contains { $0.dueTimeMinutesRaw != destinationTime })
        guard titleChanged || priorityChanged || statusChanged || tagsChanged || dueChanged || timeChanged else {
            return false
        }

        let timestamp = fixedTimestamp ?? now()
        // A state change moves the task to the top of its new group (a done
        // task lands at the top of the done group); nothing else moves it.
        var destinationManualOrder: Int64?
        if destinationStatus != task.listedStatus {
            destinationManualOrder = try nextManualOrder(
                status: destinationStatus,
                parentID: task.parentID,
                excluding: task.id,
                updatedAt: timestamp, retaining: edits
            )
        }
        let destinationCompletedAt: Date? = destinationStatus == .done ? timestamp : nil
        // Finishing records where from (Astra 20); any other state clears it.
        let destinationCompletedFrom: (raw: String?, order: Int64?) = destinationStatus == .done
            ? (task.statusRaw, task.manualOrder) : (nil, nil)

        // Only the edited fields (and what they imply: a state change's
        // completion time and place in its group) are written, on every
        // replica; everything else each replica holds stays its own, so a
        // divergent copy never loses a value the edit did not touch
        // (deferred replica safety, Phase 1). Only copies that agreed with
        // the shown one take the new time. Never move their clock backwards:
        // an imported future timestamp must not promote a divergent older copy.
        let shown = TaskContentSnapshot(task)
        let agreeing = Set(replicas.filter { $0 === task || (TaskContentSnapshot($0) == shown && $0.deletedAt == task.deletedAt) }
            .map(\.persistentModelID))
        WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
        for replica in replicas {
            if titleChanged { replica.title = destinationTitle }
            if priorityChanged { replica.priority = destinationPriority }
            if statusChanged {
                replica.status = destinationStatus
                replica.completedAt = destinationCompletedAt
                replica.completedFromRaw = destinationCompletedFrom.raw
                replica.completedFromOrder = destinationCompletedFrom.order
            }
            if let destinationManualOrder {
                replica.manualOrder = destinationManualOrder
                replica.listOrderVersion = TaskItem.currentListOrderVersion
            }
            if tagsChanged { replica.tagsRaw = destinationTagsRaw }
            if dueChanged { replica.dueDay = destinationDueDayRaw.flatMap(DueDay.init(rawValue:)) }
            if timeChanged || dueTimeMinutes != nil { replica.dueTimeMinutes = destinationTime }
            if destinationDueDayRaw == nil && dueDay != nil { replica.dueDay = nil }
            if agreeing.contains(replica.persistentModelID) { replica.updatedAt = max(replica.updatedAt, timestamp) }
        }
        return true
    }

    /// The selection bar's edit: the same change on several tasks, staged
    /// in one context and saved once, so either every task changes or none
    /// does (a refusal or a failed save leaves the store as it was).
    /// Completing (`status` done alone) takes each task's open subtasks
    /// along, as the circle does.
    @discardableResult
    func updateBatch(
        _ ids: [UUID],
        priority: TaskPriority? = nil,
        status: TaskStatus? = nil,
        addingTag: String? = nil
    ) -> Bool {
        guard !ids.isEmpty else { return false }
        guard prepareTaskEdit() else { return false }
        let retainedEdits = RetainedTaskEdits()
        var changed = false
        do {
            for id in ids {
                guard let task = task(withID: id) else { throw TaskReplicaMutationError.missingReplica(id) }
                if status == .done, priority == nil, addingTag == nil {
                    changed = try stageCompleteFamily(task, retaining: retainedEdits) || changed
                } else {
                    changed = try stageUpdate(
                        task, priority: priority, status: status,
                        tags: addingTag.map { AtticTag.normalizedSet(task.tags + [$0]) },
                        allowingUnfinishedSubtasks: true, retaining: retainedEdits
                    ) || changed
                }
            }
        } catch {
            rollback(retaining: retainedEdits)
            try? reloadTasks()
            report(error, owner: nil)
            return false
        }
        return changed ? save(owner: nil, retaining: retainedEdits) : true
    }

    @discardableResult
    func setTags(_ tags: [String], for task: TaskItem) -> Bool {
        update(task, tags: tags)
    }


    /// The right-click menu's and a row popover's Date and Tags on several
    /// tasks (owner fixes 3 and 5): the due day set or removed, a tag added
    /// or removed, on every task in one context and one save, or on none.
    func updateBatchFields(
        _ ids: [UUID],
        dueDay: DueDay?? = nil,
        dueTimeMinutes: Int?? = nil,
        addingTag: String? = nil,
        removingTag: String? = nil
    ) -> Bool {
        guard !ids.isEmpty else { return false }
        guard prepareTaskEdit() else { return false }
        let retainedEdits = RetainedTaskEdits()
        var changed = false
        do {
            for id in ids {
                guard let task = task(withID: id) else { throw TaskReplicaMutationError.missingReplica(id) }
                var tags: [String]?
                if let addingTag { tags = AtticTag.normalizedSet(task.tags + [addingTag]) }
                if let removingTag {
                    let removed = (tags ?? task.tags).filter { $0.caseInsensitiveCompare(removingTag) != .orderedSame }
                    tags = removed
                }
                changed = try stageUpdate(task, tags: tags, dueDay: dueDay, dueTimeMinutes: dueTimeMinutes, allowingUnfinishedSubtasks: true, retaining: retainedEdits) || changed
            }
        } catch {
            rollback(retaining: retainedEdits)
            try? reloadTasks()
            report(error.localizedDescription, owner: nil)
            return false
        }
        return changed ? save(owner: nil, retaining: retainedEdits) : true
    }

    /// The editable fields of a visible task, for an undo step.
    func editableState(of id: UUID) -> TaskEditableState? {
        task(withID: id).map(TaskEditableState.init)
    }

    /// Moves tasks from the editable state an undo step recorded (`expected`)
    /// to the one it restores (`target`), in one save. Used only by undo and
    /// redo, which restore a state the store itself produced, so the status
    /// rules are not re-applied: undoing a completion brings back the exact
    /// earlier completion time and order.
    ///
    /// Only the fields the step changed are written, and each only while it
    /// still holds the value the step left: a field changed since, through
    /// another history or another path, keeps its newer value. Tags move as a
    /// difference (the tags the step added are removed, the ones it removed
    /// come back), so a tag added or renamed since survives. Status and its
    /// completion time count as one field.
    ///
    /// A target is resolved over all of its replicas, so a task the daily
    /// cleanup moved to the Done log is still found. When the restored status
    /// is no longer done, the task's family (its main task and subtasks) comes
    /// back from the Done log with it, exactly as it left. Each physical
    /// replica moves by itself: a field is written only on replicas that
    /// still hold the value the step left, and tags move by the step's
    /// difference on each replica's own tags, so a divergent copy keeps what
    /// only it holds. Only the replicas that agreed with the shown one take
    /// the new time, so the shown copy stays the one shown.
    ///
    /// `.obsolete` when a target is gone for good or in Recently Deleted, or
    /// when every field it would write was changed since.
    func applyEditableTransition(
        from expected: [TaskEditableState],
        to target: [TaskEditableState]
    ) -> UndoOutcome {
        guard !target.isEmpty else { return .applied }
        let owner = target.count == 1 ? familyOwner(forTaskID: target[0].id) : nil
        guard prepareTaskEdit(owner: owner) else { return .failed }
        let retainedEdits = RetainedTaskEdits()
        let staged: EditableTransitionStage
        do {
            staged = try stageEditableTransition(from: expected, to: target, retaining: retainedEdits)
        } catch {
            rollback(retaining: retainedEdits)
            try? reloadTasks()
            report(error.localizedDescription, owner: owner)
            return .failed
        }
        switch staged {
        case .nothingToWrite:
            return .applied
        case let .obsolete(message):
            report(message, owner: owner, retryable: false)
            return .obsolete
        case let .staged(returningFamilies):
            guard save(owner: owner, retaining: retainedEdits) else { return .failed }
            if !returningFamilies.isEmpty {
                do {
                    try reloadTasks()
                } catch {
                    report("Undone, but the list could not be refreshed: \(error.localizedDescription)", owner: owner)
                }
            }
            return .applied
        }
    }

    /// What `stageEditableTransition` left in the context.
    private enum EditableTransitionStage {
        /// Written, not saved; the families that come back from the Done log.
        case staged(returningFamilies: Set<UUID>)
        /// Every field already holds its target: nothing to write.
        case nothingToWrite
        /// The step can never apply again (nothing was written).
        case obsolete(String)
    }

    /// `applyEditableTransition` without saving, so another change can join
    /// the same save (Restore to Now's undo, Astra 4). Throws when a read
    /// fails; the caller rolls the context back.
    private func stageEditableTransition(
        from expected: [TaskEditableState],
        to target: [TaskEditableState],
        retaining edits: RetainedTaskEdits? = nil
    ) throws -> EditableTransitionStage {
        guard !target.isEmpty else { return .nothingToWrite }
        let expectedByID = Dictionary(expected.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = Array(Set(target.map(\.id)))
        let groups: [UUID: [TaskItem]] = Dictionary(grouping: try context.fetch(FetchDescriptor<TaskItem>(
            predicate: #Predicate { ids.contains($0.id) }
        )), by: \.id)
        edits?.capture(groups.values.flatMap { $0 })
        edits?.capture(target.compactMap { task(withID: $0.id) })
        WorkspaceLegacyBridge.prepareMutations(groups.values.flatMap { $0 }, in: context)
        var winners: [UUID: TaskItem] = [:]
        for state in target {
            guard let replicas = groups[state.id],
                  let winner = Self.canonicalReplicas(from: replicas).first,
                  winner.deletedAt == nil else {
                return .obsolete("The task is no longer available.")
            }
            winners[state.id] = winner
        }
        // A step that puts a task back under a main task (undoing Make
        // Standalone Task, or either side of Move to Task…) applies only
        // while that main task can still hold it: live, a main task, not
        // finished while the subtask is open, and the task itself has no
        // subtasks of its own (one level). "Open" is decided on the state
        // each copy will have once the step has run: a copy whose
        // completion the step does not move keeps its own. Checked before
        // anything is written, so a refusal leaves the context untouched.
        let doneRaw = TaskStatus.done.rawValue
        for state in target {
            guard let from = expectedByID[state.id], from.parentID != state.parentID,
                  let newParentID = state.parentID, let winner = winners[state.id],
                  winner.parentID == from.parentID, let replicas = groups[state.id] else { continue }
            let was = Self.completionKey(from), becomes = Self.completionKey(state)
            let winnerHoldsWas = Self.completionKey(winner) == was
            let staysOpen = replicas.filter { $0.parentID == from.parentID }.contains { replica in
                let moves = was != becomes && winnerHoldsWas && Self.completionKey(replica) == was
                return (moves ? state.statusRaw : replica.statusRaw) != doneRaw
            }
            guard try canHoldSubtask(state.id, under: newParentID, isOpen: staysOpen) else {
                return .obsolete("Its main task is no longer available, so this step can’t be undone.")
            }
        }

        let timestamp = now()
        var wroteAny = false
        var conflicted = false
        var returningFamilies = Set<UUID>()
        for state in target {
            guard let from = expectedByID[state.id], let winner = winners[state.id],
                  let replicas = groups[state.id] else { continue }
            // Whether a field moves is decided on the shown copy; each
            // physical replica then moves by itself: a scalar field is
            // written only on replicas still holding the value the step
            // left, and tags move by the step's difference applied to each
            // replica's own tags. A divergent replica keeps whatever only it
            // holds.
            var edits: [(TaskItem) -> Void] = []
            func field<Value: Equatable>(
                _ value: @escaping (TaskItem) -> Value, _ was: Value, _ becomes: Value,
                _ write: @escaping (TaskItem) -> Void
            ) {
                guard was != becomes else { return }
                let current = value(winner)
                if current == was {
                    edits.append { replica in
                        if value(replica) == was { write(replica) }
                    }
                } else if current != becomes {
                    conflicted = true
                }
            }
            field({ $0.title }, from.title, state.title) { $0.title = state.title }
            field({ $0.priorityRaw }, from.priorityRaw, state.priorityRaw) { $0.priorityRaw = state.priorityRaw }
            field({ Self.completionKey($0) }, Self.completionKey(from), Self.completionKey(state)) {
                $0.statusRaw = state.statusRaw
                $0.completedAt = state.completedAt
                $0.completedFromRaw = state.completedFromRaw
                $0.completedFromOrder = state.completedFromOrder
            }
            field({ $0.manualOrder }, from.manualOrder, state.manualOrder) { $0.manualOrder = state.manualOrder }
            field({ $0.parentID }, from.parentID, state.parentID) { $0.parentID = state.parentID }
            // Date and clock form one schedule. Never transplant an old
            // clock onto a concurrently edited date, or create an orphan.
            field({ TaskSchedule($0) }, TaskSchedule(from), TaskSchedule(state)) {
                $0.dueDayRaw = state.dueDayRaw
                $0.dueTimeMinutesRaw = state.dueTimeMinutesRaw
            }
            let fromTags = Set(AtticTag.decode(from.tagsRaw))
            let toTags = Set(AtticTag.decode(state.tagsRaw))
            if fromTags != toTags {
                let removing = fromTags.subtracting(toTags)
                let adding = toTags.subtracting(fromTags)
                func moved(_ raw: String) -> String {
                    AtticTag.encode(Set(AtticTag.decode(raw)).subtracting(removing).union(adding))
                }
                if replicas.contains(where: { moved($0.tagsRaw) != $0.tagsRaw }) {
                    edits.append { replica in
                        let tagsRaw = moved(replica.tagsRaw)
                        if tagsRaw != replica.tagsRaw { replica.tagsRaw = tagsRaw }
                    }
                }
            }
            guard !edits.isEmpty else { continue }
            wroteAny = true
            let shown = TaskContentSnapshot(winner)
            let agreeing = Set(replicas.filter { $0 === winner || TaskContentSnapshot($0) == shown }
                .map(\.persistentModelID))
            WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
            for replica in replicas {
                edits.forEach { $0(replica) }
                if agreeing.contains(replica.persistentModelID) { replica.updatedAt = max(replica.updatedAt, timestamp) }
            }
            if winner.doneLoggedAt != nil, winner.statusRaw != doneRaw {
                returningFamilies.insert(winner.parentID ?? winner.id)
            }
        }
        guard wroteAny else {
            return conflicted ? .obsolete("The task changed since, so this step can no longer be undone.") : .nothingToWrite
        }
        try returnFamiliesFromDoneLog(returningFamilies, retaining: edits)
        return .staged(returningFamilies: returningFamilies)
    }

    /// Brings each family (a main task and its subtasks, every replica) the
    /// daily cleanup moved to the Done log back to the list. Rows in
    /// Recently Deleted stay there. Not saved here.
    private func returnFamiliesFromDoneLog(_ rootIDs: Set<UUID>, retaining edits: RetainedTaskEdits? = nil) throws {
        guard !rootIDs.isEmpty else { return }
        let roots = Array(rootIDs)
        let linked = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { roots.contains($0.id) }))
        // Children are matched on the value: predicates that unwrap the
        // optional parent link are rejected on hosted macOS 26.6 (see
        // `moveCompletedToDoneLog`).
        let children = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.parentID != nil }))
            .filter { $0.parentID.map(rootIDs.contains) == true }
        let childIDs = Array(Set(children.map(\.id)))
        let childReplicas = childIDs.isEmpty ? [] : try context.fetch(FetchDescriptor<TaskItem>(
            predicate: #Predicate { childIDs.contains($0.id) }
        ))
        for row in linked + childReplicas where row.doneLoggedAt != nil && row.deletedAt == nil {
            edits?.capture(row)
            WorkspaceLegacyBridge.prepareMutation(row, in: context)
            row.doneLoggedAt = nil
        }
    }

    @discardableResult
    func advanceToInProgress(_ task: TaskItem) -> Bool {
        guard let task = tasks.first(where: { $0.id == task.id }) else { return false }
        guard task.status == .todo else { return false }
        return setStatus(.inProgress, for: task)
    }

    /// Imports images and general files into the parent that owns them. A
    /// child row resolves to its parent (subtasks are one level deep). Files
    /// are copied into private storage first; the reference list is written to
    /// every replica in one save, and a failed save removes the new copies.
    @discardableResult
    func attachFiles(_ urls: [URL], to taskID: UUID) async -> Bool {
        guard !urls.isEmpty else { return false }
        return await attachStagedFiles(to: taskID) { TaskAttachmentStaging(urls: urls) } != nil
    }

    /// The shared import path for pickers and drops. The owner is reserved
    /// before `stage` runs, so loading dropped content, copying and binding
    /// are one serialized operation: an overlapping import for the same owner
    /// is refused with a message instead of silently doing nothing. Returns
    /// the new attachment IDs, or nil after reporting why nothing attached.
    /// Only the staging's owned directory is ever discarded, never originals.
    /// A `stage` that throws must already have discarded any directory it
    /// owns (`TaskDroppedFiles.stage` does); only a returned staging is
    /// discarded here.
    func attachStagedFiles(
        to taskID: UUID,
        stage: () async throws -> TaskAttachmentStaging
    ) async -> [UUID]? {
        await attachImported(to: taskID) { _, existing in
            var staging = TaskAttachmentStaging()
            defer { staging.discard() }
            staging = try await stage()
            return try await taskImageFiles.importAttachments(staging.urls, existing: existing)
        }
    }

    /// Gallery cards dropped on another task: each source becomes a new,
    /// separately owned private copy (see `TaskImageFiles.importCopies`),
    /// under the same reservation, binding and rollback as any import.
    /// `sources` runs inside the reservation, and its result is checked
    /// against the store before anything is read.
    func attachCopies(
        to taskID: UUID,
        of sources: () async throws -> [TaskAttachmentSource]
    ) async -> [UUID]? {
        await attachImported(to: taskID) { ownerID, existing in
            let references = try verifiedCopySources(try await sources(), excludingOwner: ownerID)
            return try await taskImageFiles.importCopies(of: references, existing: existing)
        }
    }

    /// The owner and stored reference of an attachment, resolved from the
    /// store alone. nil when no task holds it, more than one does, or its
    /// subtask has no parent to resolve to.
    func attachmentSource(for attachmentID: UUID) -> TaskAttachmentSource? {
        var found: TaskAttachmentSource?
        for task in tasks {
            guard let reference = task.attachments.first(where: { $0.id == attachmentID }) else { continue }
            guard found == nil, let ownerID = attachmentOwnerID(for: task.id) else { return nil }
            found = TaskAttachmentSource(reference: reference, ownerID: ownerID)
        }
        return found
    }

    /// Dragged sources that still match the store exactly (same attachment,
    /// digest and owner) and never belong to `excludedOwner`.
    func verifiedCopySources(_ sources: [TaskAttachmentSource], excludingOwner excludedOwner: UUID?) throws -> [TaskImageReference] {
        guard !sources.isEmpty else { throw TaskDropError.attachmentUnavailable }
        return try sources.map { source in
            guard attachmentSource(for: source.reference.id) == source else { throw TaskDropError.attachmentUnavailable }
            guard source.ownerID != excludedOwner else { throw TaskDropError.alreadyAttached }
            return source.reference
        }
    }

    /// `importing` receives the owner and its current attachments, and on
    /// throwing must leave no private copies behind (the importer rolls back
    /// its own batch).
    private func attachImported(
        to taskID: UUID,
        importing: (_ ownerID: UUID, _ existing: [TaskImageReference]) async throws -> [TaskImageReference]
    ) async -> [UUID]? {
        // The attachment owner is where the files are written; the error owner
        // is the surface the user acted on. They differ for a parent, whose
        // row exists in the main panel as well as in its own family panel —
        // and a family panel is not opened for a failed import, so reporting
        // there would leave nothing on screen.
        let errorOwner = familyOwner(forTaskID: taskID)
        guard prepareTaskEdit(owner: errorOwner) else { return nil }
        guard let ownerID = attachmentOwnerID(for: taskID),
              let initial = tasks.first(where: { $0.id == ownerID }) else {
            report("Couldn’t attach files. The task is no longer available.", owner: errorOwner)
            return nil
        }
        guard !importingAttachmentTaskIDs.contains(ownerID) else {
            report("Attic is still attaching files to “\(initial.title)”. Try again when it finishes.", owner: errorOwner)
            return nil
        }
        importingAttachmentTaskIDs.insert(ownerID)
        defer { importingAttachmentTaskIDs.remove(ownerID) }
        var imported: [TaskImageReference] = []
        do {
            // Refuse malformed physical families before creating private copies.
            // The post-import read below still revalidates across the await.
            for replica in try storedTasks(matching: ownerID) { _ = try Self.attachmentLists(of: replica) }
            imported = try await importing(ownerID, initial.attachments)
            // The context may have been spent by a commit during the await: pass the staging entry again.
            guard prepareTaskEdit(owner: errorOwner) else { await taskImageFiles.remove(imported); return nil }
            guard let current = tasks.first(where: { $0.id == ownerID }) else {
                await taskImageFiles.remove(imported)
                report("Couldn’t attach files. The task was deleted while they were copied.", owner: errorOwner)
                return nil
            }
            // Each replica gains the new files on top of its own list, never
            // the visible copy's, so a reference only a duplicate holds is
            // kept (see `removeAttachment`).
            let timestamp = now()
            let shownCopy = TaskReplicaSnapshot(current)
            // Decode and encode the entire family before changing any row.
            // A later malformed sibling must not leave a partial attachment.
            let proposed = try storedTasks(matching: ownerID).map { replica in
                let stamp = replica === current || TaskReplicaSnapshot(replica) == shownCopy
                let shown = try Self.attachmentLists(of: replica).shown
                return (replica, try Self.encodedAttachments(shown + imported), stamp)
            }
            WorkspaceLegacyBridge.prepareMutations(proposed.map { $0.0 }, in: context)
            for (replica, bytes, stamp) in proposed {
                replica.imageReferencesData = bytes
                if stamp { replica.updatedAt = max(replica.updatedAt, timestamp) }
            }
            guard save(owner: errorOwner) else {
                await taskImageFiles.remove(imported); return nil
            }
            return imported.map(\.id)
        } catch is CancellationError {
            // Cancelled (V-13): nothing kept, nothing to report.
            await taskImageFiles.remove(imported)
            return nil
        } catch {
            context.rollback()
            refresh()
            await taskImageFiles.remove(imported)
            reportAttachmentImportFailure(error, owner: errorOwner)
            return nil
        }
    }

    private var hasSweptAttachmentStorage = false
    private var isSweepingAttachmentStorage = false

    /// Once per launch, before anything is being attached: removes private
    /// attachment copies no stored task references, such as a composer's
    /// pending items when Attic quit before the task was added, and drop
    /// staging a quit left behind. References are collected from every
    /// physical replica, so a duplicate that differs from the visible task
    /// still keeps its files, and a replica whose references can't be read
    /// stops the sweep. Anything created or modified within `minimumAge` is
    /// kept, which also covers an import that starts while the sweep runs.
    /// Only Attic's own storage is touched, never originals. Returns how many
    /// copies were removed, or nil when the sweep did not run. A partial pass
    /// whose collection was refused does not consume the launch's attempt.
    @discardableResult
    func sweepUnreferencedAttachmentStorage(minimumAge: TimeInterval = 24 * 60 * 60,
                                            dropStagingRoot: URL = TaskAttachmentStaging.ownedRootURL) async -> Int? {
        guard !hasSweptAttachmentStorage, !isSweepingAttachmentStorage, importingAttachmentTaskIDs.isEmpty else { return nil }
        isSweepingAttachmentStorage = true
        defer { isSweepingAttachmentStorage = false }
        let referencedIDs: Set<UUID>
        do {
            try await WorkspaceLegacyBridge.coordinator(for: container).finishRegisteredLaunch()
            guard importingAttachmentTaskIDs.isEmpty else { return nil }
            referencedIDs = try storedAttachmentIDs(excludingTaskIDs: [])
        } catch {
            return nil
        }
        // File dates are wall-clock times, whatever clock the store was given.
        let cutoff = Date().addingTimeInterval(-minimumAge)
        TaskAttachmentStaging.removeAbandoned(modifiedBefore: cutoff, in: dropStagingRoot)
        let removed = await taskImageFiles.removeUnreferenced(keeping: referencedIDs, modifiedBefore: cutoff,
                                                            limit: Self.attachmentSweepLimit)
        if removed.complete { hasSweptAttachmentStorage = true }
        return removed.removed
    }

    private static let attachmentSweepLimit = 500

    /// Calm, task-worded reason an import did not attach anything. `owner`
    /// is the family whose panel should show it; nil for the main composer.
    func reportAttachmentImportFailure(_ error: Error, owner: UUID? = nil) {
        report("Couldn’t attach files. \(Self.attachmentErrorDescription(error))", owner: owner)
    }

    /// Attachments belong to a top-level task; a child resolves to its parent.
    func attachmentOwnerID(for taskID: UUID) -> UUID? {
        guard let task = task(withID: taskID) else { return nil }
        guard let parentID = task.parentID else { return task.id }
        return parent(of: task) != nil ? parentID : nil
    }

    private static func attachmentErrorDescription(_ error: Error) -> String {
        switch error as? AttachmentFileStoreError {
        case .tooManyAttachments:
            "A task can hold at most \(AttachmentLimits.maxAttachmentsPerNote) attachments."
        case .noteTooLarge:
            "A task’s files can add up to \(AttachmentLimits.sizeText(AttachmentLimits.maxBytesPerNote))."
        default:
            error.localizedDescription
        }
    }

    /// Removes one attachment from a task into Recently Deleted: the
    /// reference moves to the task's removed list on every replica, and its
    /// file stays until the removal is purged 30 days later.
    ///
    /// Each replica is changed from its own lists, never overwritten from the
    /// visible one: a duplicate that holds attachments the visible task does
    /// not keeps every one of them, so no reference (and no file the launch
    /// sweep would then treat as unreferenced) is lost. A replica whose lists
    /// can't be read refuses the removal.
    @discardableResult
    func removeAttachment(_ attachmentID: UUID, from taskID: UUID) -> Bool {
        guard prepareTaskEdit(owner: familyOwner(forTaskID: taskID)) else { return false }
        guard let task = tasks.first(where: { $0.id == taskID }),
              let removed = task.attachments.first(where: { $0.id == attachmentID }) else { return false }
        // Attachments are reached from the family panel — a parent’s through
        // its own attachments view, a subtask’s through its row — so a failed
        // removal has to be visible there rather than behind a closed panel.
        let owner = familyOwner(of: task)
        do {
            let timestamp = now()
            let shownCopy = TaskReplicaSnapshot(task)
            for replica in try storedTasks(matching: taskID) {
                // An identical copy is stamped with the shown one and stays
                // identical. A differing duplicate keeps its time, so the
                // shown copy stays the one shown: restamping it could let it
                // win the next refresh and change what the task displays.
                let stamp = replica === task || TaskReplicaSnapshot(replica) == shownCopy
                let lists = try Self.attachmentLists(of: replica)
                // The replica's own copy of the reference, if it holds one.
                let reference = lists.shown.first { $0.id == attachmentID } ?? removed
                let kept = lists.shown.filter { $0.id != attachmentID }
                let removedList = lists.removed.filter { $0.reference.id != attachmentID }
                    + [RemovedTaskAttachment(reference: reference, removedAt: timestamp)]
                replica.imageReferencesData = kept.isEmpty && replica.imageReferencesData == nil
                    ? nil : try Self.encodedAttachments(kept)
                replica.removedAttachmentsData = try Self.encodedAttachments(removedList)
                if stamp { replica.updatedAt = max(replica.updatedAt, timestamp) }
            }
        } catch {
            context.rollback()
            report(error.localizedDescription, owner: owner)
            return false
        }
        return save(owner: owner)
    }

    /// Attachment lists written one replica at a time are encoded here, with
    /// sorted keys. Plain `JSONEncoder` key order follows an internal
    /// dictionary whose order can change between two encodes of the same
    /// value, so replicas holding equal lists could get different bytes and
    /// look divergent to every replica comparison (and so block cleanup).
    nonisolated static func encodedAttachments<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    /// A replica's shown and removed attachments, decoded strictly: callers
    /// that rewrite them refuse rather than drop what they can't read.
    private static func attachmentLists(of replica: TaskItem) throws
        -> (shown: [TaskImageReference], removed: [RemovedTaskAttachment]) {
        let decoder = JSONDecoder()
        let shown = try replica.imageReferencesData.flatMap { $0.isEmpty ? nil : $0 }
            .map { try decoder.decode([TaskImageReference].self, from: $0) } ?? []
        let removed = try replica.removedAttachmentsData.flatMap { $0.isEmpty ? nil : $0 }
            .map { try decoder.decode([RemovedTaskAttachment].self, from: $0) } ?? []
        return (shown, removed)
    }

    /// Resolve all replicas before filtering owners: Done-log tasks retain
    /// the same attachment recovery window as tasks in the active lists.
    private func attachmentRecoveryOwners() throws -> [TaskItem] {
        let candidates = try context.fetch(FetchDescriptor<TaskItem>(
            predicate: #Predicate { $0.removedAttachmentsData != nil }))
        let ids = Array(Set(candidates.map(\.id)))
        guard !ids.isEmpty else { return [] }
        let replicas = try context.fetch(FetchDescriptor<TaskItem>(
            predicate: #Predicate { ids.contains($0.id) }))
        return Self.canonicalReplicas(from: replicas).filter { $0.deletedAt == nil }
    }

    /// Attachments removed from non-deleted tasks, including Done, newest first.
    func recentlyDeletedAttachments() -> [DeletedAttachmentSummary] {
        do {
            return try attachmentRecoveryOwners().flatMap { task in
                task.removedAttachments.map {
                    DeletedAttachmentSummary(
                        attachmentID: $0.reference.id,
                        owner: AtticItemRef(.task, task.id),
                        filename: $0.reference.filename,
                        deletedAt: $0.removedAt
                    )
                }
            }
            .sorted { $0.deletedAt != $1.deletedAt ? $0.deletedAt > $1.deletedAt : $0.attachmentID.uuidString < $1.attachmentID.uuidString }
        } catch {
            report(error.localizedDescription, owner: nil)
            return []
        }
    }

    /// Puts a removed attachment back at the end of its task's attachments,
    /// on every replica, in one save. As with removal, each replica is
    /// changed from its own lists, so references only a duplicate holds stay.
    @discardableResult
    func restoreAttachment(_ attachmentID: UUID) -> Bool {
        guard prepareTaskEdit() else { return false }
        let owners: [TaskItem]
        do { owners = try attachmentRecoveryOwners() }
        catch { report(error.localizedDescription, owner: nil); return false }
        guard let task = owners.first(where: { $0.removedAttachments.contains { $0.reference.id == attachmentID } }),
              let entry = task.removedAttachments.first(where: { $0.reference.id == attachmentID }) else {
            report(TaskReplicaMutationError.attachmentNotRemoved(attachmentID).localizedDescription, owner: nil)
            return false
        }
        let owner = familyOwner(of: task)
        guard task.attachments.count < AttachmentLimits.maxAttachmentsPerNote else {
            report("A task can hold at most \(AttachmentLimits.maxAttachmentsPerNote) attachments.", owner: owner)
            return false
        }
        do {
            let timestamp = now()
            let shownCopy = TaskReplicaSnapshot(task)
            for replica in try storedTasks(matching: task.id) {
                let stamp = replica === task || TaskReplicaSnapshot(replica) == shownCopy
                let lists = try Self.attachmentLists(of: replica)
                let reference = lists.removed.first { $0.reference.id == attachmentID }?.reference ?? entry.reference
                let shown = lists.shown.contains { $0.id == attachmentID } ? lists.shown : lists.shown + [reference]
                let remaining = lists.removed.filter { $0.reference.id != attachmentID }
                replica.imageReferencesData = try Self.encodedAttachments(shown)
                replica.removedAttachmentsData = remaining.isEmpty ? nil : try Self.encodedAttachments(remaining)
                if stamp { replica.updatedAt = max(replica.updatedAt, timestamp) }
            }
        } catch {
            context.rollback()
            report(error.localizedDescription, owner: owner)
            return false
        }
        return save(owner: owner)
    }

    /// Drops removals older than `cutoff` from every task whose replicas
    /// agree, then releases files no surviving replica (shown, removed or
    /// deleted) still references. Returns how many attachments were purged.
    /// `confirmed` limits it to the removals the person was shown
    /// (attachment id and removal time), as for `purgeDeleted`.
    @discardableResult
    func purgeRemovedAttachments(before cutoff: Date, confirmed: [UUID: Date]? = nil) -> Int {
        guard prepareTaskEdit() else { return 0 }
        var expired: [TaskImageReference] = []
        do {
            let rows = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.removedAttachmentsData != nil }
            ))
            let ids = Array(Set(rows.map(\.id)))
            let all = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) }))
            for replicas in Dictionary(grouping: all, by: \.id).values {
                guard let first = replicas.first, let data = first.removedAttachmentsData else { continue }
                let snapshot = TaskReplicaSnapshot(first)
                guard replicas.allSatisfy({ TaskReplicaSnapshot($0) == snapshot }) else { continue }
                let entries = try JSONDecoder().decode([RemovedTaskAttachment].self, from: data)
                let isExpired = { (entry: RemovedTaskAttachment) in
                    entry.removedAt < cutoff && (confirmed.map { $0[entry.reference.id] == entry.removedAt } ?? true)
                }
                let old = entries.filter(isExpired)
                guard !old.isEmpty else { continue }
                let remaining = entries.filter { !isExpired($0) }
                let remainingData = remaining.isEmpty ? nil : try JSONEncoder().encode(remaining)
                WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
                for replica in replicas {
                    replica.removedAttachmentsData = remainingData
                }
                expired += old.map(\.reference)
            }
        } catch {
            context.rollback()
            report(error.localizedDescription, owner: nil)
            return 0
        }
        guard !expired.isEmpty, save() else { return 0 }
        removeAttachmentFiles(expired, excludingTaskIDs: [])
        return expired.count
    }

    /// Removes private files only for references no surviving replica still
    /// holds. A crafted or corrupt store can share one attachment identity
    /// across two logical tasks; deleting one must never break the other, so
    /// the same replica-wide check the launch sweep performs runs here too.
    /// A failed check keeps every file (the sweep reclaims true orphans later).
    private func removeAttachmentFiles(_ references: [TaskImageReference], excludingTaskIDs deleted: Set<UUID>) {
        guard !references.isEmpty else { return }
        let survivingIDs: Set<UUID>
        do {
            survivingIDs = try storedAttachmentIDs(excludingTaskIDs: deleted)
        } catch {
            return
        }
        let removable = references.filter { !survivingIDs.contains($0.id) }
        guard !removable.isEmpty else { return }
        Task { await taskImageFiles.remove(removable) }
    }

    /// Attachment identities held by every stored replica (of any task not
    /// in `deleted`). Only rows that carry attachments are fetched; a replica
    /// whose references cannot be decoded aborts the query so callers keep
    /// files rather than guess.
    private func storedAttachmentIDs(excludingTaskIDs deleted: Set<UUID>) throws -> Set<UUID> {
        let withAttachments = FetchDescriptor<TaskItem>(
            predicate: #Predicate { $0.imageReferencesData != nil || $0.removedAttachmentsData != nil }
        )
        var referencedIDs = Set<UUID>()
        for replica in try context.fetch(withAttachments) where !deleted.contains(replica.id) {
            if let data = replica.imageReferencesData, !data.isEmpty {
                let references = try JSONDecoder().decode([TaskImageReference].self, from: data)
                referencedIDs.formUnion(references.map(\.id))
            }
            // Removed attachments keep their files while they are restorable.
            if let data = replica.removedAttachmentsData, !data.isEmpty {
                let removed = try JSONDecoder().decode([RemovedTaskAttachment].self, from: data)
                referencedIDs.formUnion(removed.map(\.reference.id))
            }
        }
        // § 13: originals a migration record covers stay until an approved,
        // separate step deletes them.
        referencedIDs.formUnion(try TaskAttachmentMigration.coveredAttachmentIDs(in: context))
        return referencedIDs
    }

    @discardableResult
    func performDoubleClickAction(_ task: TaskItem) -> Bool {
        guard let task = tasks.first(where: { $0.id == task.id }) else { return false }
        guard let destination = task.status.doubleClickDestination else { return false }
        return setStatus(destination, for: task)
    }

    @discardableResult
    func markDone(_ task: TaskItem) -> Bool {
        guard let task = tasks.first(where: { $0.id == task.id }) else { return false }
        guard task.status != .done else { return true }
        return setStatus(.done, for: task)
    }

    @discardableResult
    func performPrimaryAction(_ task: TaskItem) -> Bool {
        guard let task = tasks.first(where: { $0.id == task.id }) else { return false }
        return setStatus(task.status.primaryActionDestination, for: task)
    }

    /// Moves a task, and its subtasks when it is a main task, to Recently
    /// Deleted. Nothing is removed: every replica is marked with the deletion
    /// time and the id of the task this delete started from, and files stay
    /// in private storage, so `restoreDeleted(taskID:)` can bring back the
    /// family exactly as it was. The same family rules as before refuse an
    /// ambiguous or nested family instead of hiding a peer's task.
    @discardableResult
    func delete(_ task: TaskItem) -> Bool {
        delete(taskIDs: [task.id])
    }

    /// Several deletes in one save (undoing a batch creation): each task and
    /// its family move to Recently Deleted as their own entry, or nothing
    /// changes when any of them is refused.
    /// `includingDoneLog` (round 10, Done's Delete): tasks the daily
    /// cleanup moved to the Done log can be deleted too, with their family;
    /// restoring them from Recently Deleted puts them back in the log.
    @discardableResult
    func delete(taskIDs: [UUID], includingDoneLog: Bool = false) -> Bool {
        guard prepareTaskEdit(owner: taskIDs.first) else { return false }
        let release: () -> Void
        do { release = try WorkspaceItemLifecycle.beginDeletion(taskIDs: Set(taskIDs), noteID: nil, container: container) }
        catch { report(error.localizedDescription, owner: taskIDs.first); return false }
        defer { release() }
        if !context.hasChanges { context = Self.makeStoreContext(container) }
        let visible = taskIDs.compactMap { id in
            tasks.first(where: { $0.id == id }) ?? (includingDoneLog ? listedTask(withID: id) : nil)
        }
        guard !visible.isEmpty, visible.count == Set(taskIDs).count else { return false }
        // Read while the rows are still there: the family a deleted subtask
        // belonged to is the panel the user is looking at, and a refusal has
        // to appear beside the row it refused.
        let owner = visible.count == 1 ? familyOwner(of: visible[0]) : nil
        // A subtask whose main task is in the same batch goes with it.
        let requested = Set(taskIDs)
        let roots = visible.filter { task in
            guard let parentID = task.parentID, parent(of: task) != nil else { return true }
            return !requested.contains(parentID)
        }
        var staged: [(root: UUID, rows: [TaskItem])] = []
        for task in roots {
            guard let family = deletionFamily(of: task, owner: owner) else { return false }
            staged.append((task.id, family))
        }
        let timestamp = now()
        var deletedIDs = Set<UUID>()
        do {
            for (root, rows) in staged {
                try WorkspaceItemLifecycle.stageDeletion(rootID: root, tasks: rows, timestamp: timestamp, in: context)
                deletedIDs.formUnion(rows.map(\.id))
            }
        } catch {
            context.rollback(); refresh(); report(error.localizedDescription, owner: owner); return false
        }
        tasks.removeAll { deletedIDs.contains($0.id) }
        guard save(owner: owner) else { return false }
        WorkspaceItemLifecycle.didCommit(in: container, freshTasks: freshAfterSave)
        return true
    }

    /// The ids of the subtasks a delete of the main task `parentID` would take
    /// along with it right now: every subtask with a copy that is not in
    /// Recently Deleted, the Done log included, whichever copy is shown. This
    /// is the same reading `deletionFamily` makes, for callers that must know
    /// the family before they delete.
    func liveSubtaskIDs(of parentID: UUID) throws -> Set<UUID> {
        let linked = try context.fetch(FetchDescriptor<TaskItem>(
            predicate: #Predicate { $0.parentID == parentID && $0.deletedAt == nil }
        ))
        return Set(linked.map(\.id))
    }

    /// The tasks each delete recorded, for the deletes rooted at `ids` that are
    /// in Recently Deleted right now (the root and every subtask that went
    /// with it, whichever replica says so). Read before a restore clears the
    /// record, or after a delete wrote it, so an undo step can remember what
    /// it owns. A root with no record is left out.
    func recordedDeletionMembers(ofRoots ids: [UUID]) -> [UUID: Set<UUID>] {
        (try? deletionRecords(ofRoots: ids)) ?? [:]
    }

    /// The same read, but an unreadable store throws instead of looking like
    /// "no record": a history restore must tell the two apart.
    func deletionRecords(ofRoots ids: [UUID]) throws -> [UUID: Set<UUID>] {
        guard !ids.isEmpty else { return [:] }
        let rows = try context.fetch(FetchDescriptor<TaskItem>(
            predicate: #Predicate { ids.contains($0.id) && $0.deletedAt != nil }
        ))
        var result: [UUID: Set<UUID>] = [:]
        for row in rows where row.deletionRootID == row.id {
            result[row.id, default: [row.id]].formUnion(row.deletionMembers)
        }
        return result
    }

    /// The rows one delete of `task` hides: every replica of the task and,
    /// for a main task, of its subtasks. The same family rules as before
    /// refuse an ambiguous or nested family instead of hiding a peer's task;
    /// a refusal is reported and returns nil.
    private func deletionFamily(of task: TaskItem, owner: UUID?) -> [TaskItem]? {
        do {
            // Only the task's own replicas and its direct children are read;
            // anything linked below a child is unsupported nesting, checked
            // separately below. Refuse ambiguous family ownership rather than
            // deleting a peer's task through a conflicting imported link.
            let taskID = task.id
            let linked = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.id == taskID || $0.parentID == taskID }
            ))
            // Every physical replica of each linked id, including a duplicate
            // that claims a different parent: that conflict must refuse the
            // deletion rather than slip past a parent-only predicate.
            let linkedIDs = Array(Set(linked.map(\.id)))
            let stored = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { linkedIDs.contains($0.id) }
            ))
            // A subtask already in Recently Deleted on its own keeps its own
            // deletion (and its own restore); it is not part of this one.
            let family = Dictionary(grouping: stored, by: \.id)
                .filter { id, rows in id == taskID || !rows.allSatisfy { $0.deletedAt != nil } }
                .values.flatMap { $0 }
            let groups = Dictionary(grouping: family, by: \.id)
            guard groups[task.id]?.isEmpty == false else {
                throw TaskReplicaMutationError.missingReplica(task.id)
            }
            guard groups.values.allSatisfy({ Set($0.map(\.parentID)).count == 1 }) else {
                report("Conflicting subtask links prevent safe deletion. Refresh and resolve them first.", owner: owner)
                return nil
            }
            guard family.allSatisfy({ item in
                item.id == task.id || (task.parentID == nil && item.parentID == task.id)
            }) else {
                report("An unsupported nested or cyclic subtask link prevents safe deletion.", owner: owner)
                return nil
            }
            for childID in Set(family.map(\.id)).subtracting([task.id]) {
                var nested = FetchDescriptor<TaskItem>(
                    predicate: #Predicate { $0.parentID == childID && $0.deletedAt == nil }
                )
                nested.fetchLimit = 1
                if try !context.fetch(nested).isEmpty {
                    report("An unsupported nested or cyclic subtask link prevents safe deletion.", owner: owner)
                    return nil
                }
            }
            return family
        } catch {
            report(error.localizedDescription, owner: owner)
            return nil
        }
    }

    static func circleRemovedRoots(in context: ModelContext) throws -> Set<UUID> {
        guard WorkspaceItemLifecycle.has("TaskDeletionPreservation", in: context) else { return [] }
        return Set(try context.fetch(FetchDescriptor<TaskDeletionPreservation>()).filter {
            $0.provenance == "circle removed" && $0.retiredAt == nil
        }.map(\.rootID))
    }

    /// Only explicitly captured members are hidden. Old or late independent
    /// deletions outside the circle capture keep their existing visibility.
    static func circleRemovedMembers(in context: ModelContext) throws -> Set<UUID> {
        guard WorkspaceItemLifecycle.has("TaskDeletionPreservation", in: context) else { return [] }
        var ids = Set<UUID>()
        for record in try context.fetch(FetchDescriptor<TaskDeletionPreservation>()) where record.provenance == "circle removed" && record.retiredAt == nil {
            let snapshot = try JSONDecoder().decode(WorkspacePurge.Preservation.self, from: record.snapshot)
            ids.formUnion(snapshot.members.map(\.id))
        }
        return ids
    }

    /// One entry per delete: the task a delete started from, newest first.
    /// Subtasks that went with their parent are counted, not listed.
    func recentlyDeletedTasks() -> [DeletedItemSummary] {
        let deleted: [TaskItem]
        let rootWinners: [UUID: TaskItem]
        let circleRemoved: Set<UUID>
        do {
            let freshContext = Self.makeStoreContext(container)
            circleRemoved = try Self.circleRemovedMembers(in: freshContext)
            deleted = try freshContext.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.deletedAt != nil }
            ))
            // Each delete's root is resolved over all of its replicas, live
            // ones included: an entry is listed only when the replica the list
            // would show is the deleted one (the same rule `AtticLibrary.state`
            // and restore use), never because an older copy was deleted.
            let rootIDs = Array(Set(deleted.map { $0.deletionRootID ?? $0.id }))
            let rootReplicas = try freshContext.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { rootIDs.contains($0.id) }
            ))
            rootWinners = Dictionary(
                Self.canonicalReplicas(from: rootReplicas).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
        } catch {
            report(error.localizedDescription, owner: nil)
            return []
        }
        return Dictionary(grouping: deleted) { $0.deletionRootID ?? $0.id }
            .compactMap { rootID, rows -> DeletedItemSummary? in
                guard !circleRemoved.contains(rootID), let root = rootWinners[rootID],
                      (root.deletionRootID ?? root.id) == rootID,
                      let deletedAt = root.deletedAt else { return nil }
                return DeletedItemSummary(
                    ref: AtticItemRef(.task, rootID),
                    title: root.title,
                    deletedAt: deletedAt,
                    includedCount: Set(rows.map(\.id)).count - 1,
                    retentionStart: deletedAt
                )
            }
            .sorted { lhs, rhs in
                lhs.deletedAt != rhs.deletedAt
                    ? lhs.deletedAt > rhs.deletedAt
                    : lhs.ref.id.uuidString < rhs.ref.id.uuidString
            }
    }

    /// Brings back exactly what one delete hid (the task and the subtasks
    /// that went with it), on every replica, in one save: all of it comes
    /// back or none of it. Order, parent link, files and tags are untouched,
    /// so the family returns where it was.
    @discardableResult
    func restoreDeleted(taskID: UUID) -> Bool {
        restoreDeleted(taskIDs: [taskID])
    }

    /// Several restores in one save (redoing a batch creation). Before
    /// anything is written, every physical replica of every task the delete
    /// recorded is inspected, live duplicates included: each member must still
    /// have its deleted rows, no replica may belong to a different delete,
    /// the copies must agree on who was deleted together, and a live
    /// duplicate must hold the same content as the deleted copies (a changed
    /// one refuses the restore rather than being reconciled by guesswork).
    /// A subtask deleted on its own comes back only while its main task is
    /// live, or, for an archived subtask, still in the Done log (restore the
    /// main task first otherwise), so it always returns to its family, never
    /// as a stray row.
    @discardableResult
    func restoreDeleted(taskIDs: [UUID]) -> Bool {
        guard !taskIDs.isEmpty else { return false }
        guard prepareTaskEdit() else { return false }
        // Restore preflight consumes the current physical family, including
        // replicas saved by another context since the previous refusal, so a
        // clean context is replaced by a fresh one. The staging entry has
        // already replaced a spent one; a context holding staged edits (a
        // command re-entered during a save) is kept, as before.
        if !context.hasChanges { context = Self.makeStoreContext(container) }
        do {
            let retired = try Self.circleRemovedRoots(in: context)
            let requested = try context.fetch(WholeTableRead.all(TaskItem.self)).filter { taskIDs.contains($0.id) }
            let roots = Set(requested.map { $0.deletionRootID ?? $0.id }).union(taskIDs)
            guard retired.isDisjoint(with: roots) else {
                throw TaskEditRefusal("Only Undo can return a task removed from Tasks.")
            }
            try stageRestoration(taskIDs: taskIDs)
        } catch {
            context.rollback()
            report(error.localizedDescription, owner: nil)
            return false
        }
        guard save(owner: nil, presentationFailure: "Restored, but the list could not be refreshed") else { return false }
        WorkspaceItemLifecycle.didCommit(in: container, freshTasks: freshAfterSave)
        return true
    }

    private func stageRestoration(taskIDs: [UUID], includeGroups: Bool = true) throws {
        if includeGroups {
            let all = try context.fetch(WholeTableRead.all(TaskItem.self))
            var selected: [UUID: UUID] = [:]
            for id in taskIDs {
                let candidates = all.filter { $0.id == id && $0.deletedAt != nil }.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
                if let group = candidates.first?.deletionGroupID { selected[id] = group }
            }
            let ordered = Set(selected.values).sorted { left, right in
                let l = all.first { $0.deletionGroupID == left && $0.deletionRootID == $0.id }?.parentID == nil
                let r = all.first { $0.deletionGroupID == right && $0.deletionRootID == $0.id }?.parentID == nil
                return l == r ? left.uuidString < right.uuidString : l
            }
            for group in ordered { try WorkspaceItemLifecycle.stageRestore(group: group, timestamp: now(), in: context) }
            let remaining = taskIDs.filter { selected[$0] == nil }
            if remaining.isEmpty { return }
            try stageRestoration(taskIDs: remaining, includeGroups: false)
            return
        }
        var batches: [UUID: [TaskItem]] = [:]
        for taskID in Set(taskIDs) {
            batches[taskID] = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.deletionRootID == taskID && $0.deletedAt != nil }
            ))
        }
        // A subtask created with its parent in one batch was deleted with
        // it and comes back with it.
        let covered = Set(batches.values.flatMap { $0.map(\.id) })
        var restoring = Set<UUID>()
        for (rootID, batch) in batches {
            if batch.isEmpty {
                guard covered.contains(rootID) else { throw TaskReplicaMutationError.notRecentlyDeleted(rootID) }
                continue
            }
            guard batch.contains(where: { $0.id == rootID }) else {
                throw TaskReplicaMutationError.notRecentlyDeleted(rootID)
            }
            let recorded = batch[0].deletionMembersRaw
            let members = batch[0].deletionMembers
            guard !members.isEmpty, members.contains(rootID),
                  batch.allSatisfy({ $0.deletionMembersRaw == recorded }),
                  members.allSatisfy({ id in batch.contains { $0.id == id } }),
                  Set(batch.map(\.id)).isSubset(of: members) else {
                throw TaskReplicaMutationError.incompleteRestore(rootID)
            }
            let ids = Array(members)
            let replicas = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { ids.contains($0.id) }
            ))
            guard replicas.allSatisfy({ $0.deletedAt == nil || $0.deletionRootID == rootID }) else {
                throw TaskReplicaMutationError.incompleteRestore(rootID)
            }
            // A copy that stayed live (a late replica the delete never
            // reached) must hold what the deleted copies hold. If it was
            // changed, restoring would put two different versions of the
            // task side by side and let the list pick one, so nothing is
            // restored until the copies agree.
            for copies in Dictionary(grouping: replicas, by: \.id).values
            where copies.contains(where: { $0.deletedAt == nil }) {
                let content = TaskContentSnapshot(copies[0])
                guard copies.allSatisfy({ TaskContentSnapshot($0) == content }) else {
                    throw TaskReplicaMutationError.divergentLiveCopy(rootID)
                }
            }
            restoring.formUnion(members)
        }
        // A root that is a subtask returns only under a live main task,
        // or, if it was archived, under a main task still in the Done log.
        for (rootID, batch) in batches where !batch.isEmpty {
            guard let parentID = batch.first(where: { $0.id == rootID })?.parentID,
                  parentID != rootID, !restoring.contains(parentID) else { continue }
            let parentRows = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.id == parentID }
            ))
            // A parent that no longer exists at all leaves the subtask
            // visible as a root, as for any orphaned link.
            if !parentRows.isEmpty, task(withID: parentID) == nil {
                // An archived subtask (round 10b) goes back into its
                // parent's Done-log family with its completion and
                // archive fields as they were; the parent is not reopened.
                let archived = batch.filter { $0.id == rootID }.allSatisfy { $0.doneLoggedAt != nil }
                guard archived, listedTask(withID: parentID) != nil else {
                    throw TaskReplicaMutationError.parentNotLive(rootID)
                }
            }
        }
        try WorkspacePurge.stageRetirement(rootIDs: Set(batches.keys), timestamp: now(), in: context)
        WorkspaceLegacyBridge.prepareMutations(batches.values.flatMap { $0 }, in: context)
        for batch in batches.values {
            for replica in batch {
                WorkspaceLegacyBridge.prepareMutation(replica, in: context)
                replica.deletedAt = nil
                replica.deletionRootID = nil
                replica.deletionMembersRaw = ""
            }
        }
    }

    static func stageRestoreDeleted(in context: ModelContext, taskIDs: [UUID], timestamp: Date, includeGroups: Bool = true) throws {
        let adapter = try TaskStore(staging: context, timestamp: timestamp)
        try adapter.stageRestoration(taskIDs: taskIDs, includeGroups: includeGroups)
    }

    static func stageItemDeletion(in context: ModelContext, taskID: UUID, timestamp: Date) throws {
        let adapter = try TaskStore(staging: context, timestamp: timestamp)
        guard let task = adapter.listedTask(withID: taskID),
              let rows = adapter.deletionFamily(of: task, owner: taskID) else { throw WorkspaceFoundationError.conflict }
        try WorkspaceItemLifecycle.stageDeletion(rootID: taskID, tasks: rows, timestamp: timestamp, in: context)
    }

    static func stageSoftDeletion(in context: ModelContext, taskID: UUID, preservationID: UUID, timestamp: Date) throws {
        let adapter = try TaskStore(staging: context, timestamp: timestamp)
        guard let task = adapter.task(withID: taskID),
              let rows = adapter.deletionFamily(of: task, owner: taskID) else { throw WorkspaceFoundationError.conflict }
        let members = Set(rows.map(\.id)).map(\.uuidString).sorted().joined(separator: " ")
        WorkspaceLegacyBridge.prepareMutations(rows, in: context)
        for row in rows {
            WorkspaceLegacyBridge.prepareMutation(row, in: context)
            row.deletedAt = timestamp; row.deletionRootID = taskID; row.deletionMembersRaw = members
        }
        try WorkspacePurge.stageDeletionCapture(id: preservationID, rootID: taskID, rows: rows, deletedAt: timestamp, in: context)
    }

    /// Lowest shared preflight for an immutable deletion family. Both the
    /// compatibility collector and coordinated purge stage through this guard.
    static func guardedDeletedFamily(in context: ModelContext, rootID: UUID, before cutoff: Date,
                                     confirmed: Date? = nil) throws -> [TaskItem]? {
        let all = try context.fetch(WholeTableRead.all(TaskItem.self))
        let batch = all.filter { $0.deletionRootID == rootID && $0.deletedAt != nil }
        guard let first = batch.first, let deletedAt = first.deletedAt,
              deletedAt < cutoff, confirmed == nil || confirmed == deletedAt else { return nil }
        let members = first.deletionMembers
        let recorded = first.deletionMembersRaw.split(separator: " ")
        guard recorded.count == members.count, recorded.allSatisfy({ UUID(uuidString: String($0)) != nil }),
              !members.isEmpty, members.contains(rootID), Set(batch.map(\.id)) == members,
              batch.allSatisfy({ $0.deletedAt == deletedAt && $0.deletionMembersRaw == first.deletionMembersRaw }) else { return nil }
        let replicas = all.filter { members.contains($0.id) }
        for id in members {
            let family = replicas.filter { $0.id == id }
            guard let row = family.first, family.allSatisfy({
                $0.deletionRootID == rootID && $0.deletedAt == deletedAt && $0.deletionGroupID == row.deletionGroupID
                    && $0.deletionMembersRaw == first.deletionMembersRaw
                    && TaskReplicaSnapshot($0) == TaskReplicaSnapshot(row)
                    && $0.associationGeneration == row.associationGeneration
            }) else { return nil }
        }
        return replicas
    }

    static func stagePermanentRemoval(in context: ModelContext, rootID: UUID, before cutoff: Date,
                                      confirmed: Date? = nil) throws -> Set<UUID> {
        guard let rows = try guardedDeletedFamily(in: context, rootID: rootID, before: cutoff, confirmed: confirmed) else {
            throw WorkspaceFoundationError.protectedOwner
        }
        let ids = Set(rows.map(\.id))
        try WorkspacePurge.stageRetirement(rootIDs: [rootID], timestamp: Date(), purged: true, in: context)
        rows.forEach { WorkspaceLegacyBridge.delete($0, in: context) }
        return ids
    }

    /// Removes for good what was deleted before `cutoff` (30 days ago, at
    /// the daily cleanup). A delete is purged only when every task it
    /// recorded is still there under the same deletion, and every replica of
    /// every task in it agrees; a divergent copy keeps the whole family.
    /// Files go only once no surviving replica references them. Returns the
    /// ids of the purged deletes' tasks. `alongside` stages dependent
    /// removals (their links) in the same context, so they are saved with
    /// the tasks or not at all; if it throws, nothing is purged.
    ///
    /// `confirmed` (emptying Recently Deleted by hand) limits the purge to
    /// the deletes the person was shown: each root id with the deletion time
    /// it had then. A delete made since, or the same task deleted again,
    /// does not match and stays.
    @discardableResult
    func purgeDeleted(
        before cutoff: Date,
        confirmed: [UUID: Date]? = nil,
        alongside: ((ModelContext, Set<UUID>) throws -> Void)? = nil
    ) -> Set<UUID> {
        guard prepareTaskEdit() else { return [] }
        // The current physical family, as for a restore: a clean context is replaced by a fresh one.
        if !context.hasChanges { context = Self.makeStoreContext(container) }
        let rootsByID: [UUID: [TaskItem]]
        let storedByID: [UUID: [TaskItem]]
        do {
            let deleted = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.deletedAt != nil }
            ))
            let expiredRoots = Set(deleted.compactMap { row -> UUID? in
                guard let deletedAt = row.deletedAt, deletedAt < cutoff else { return nil }
                let root = row.deletionRootID ?? row.id
                if let confirmed, confirmed[root] != deletedAt { return nil }
                return root
            })
            guard !expiredRoots.isEmpty else { return [] }
            rootsByID = Dictionary(grouping: deleted.filter { expiredRoots.contains($0.deletionRootID ?? $0.id) }) {
                $0.deletionRootID ?? $0.id
            }
            let ids = Array(Set(rootsByID.values.flatMap { $0.map(\.id) }))
            storedByID = Dictionary(grouping: try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { ids.contains($0.id) }
            )), by: \.id)
        } catch {
            report(error.localizedDescription, owner: nil)
            return []
        }

        var purgedIDs = Set<UUID>()
        var removed: [TaskItem] = []
        for (rootID, batch) in rootsByID {
            let ids = Set(batch.map(\.id))
            // The delete must be exactly the one it recorded: every row names
            // the same root, time and member list, and every recorded member
            // is still here. A family missing a member, or mixing rows from
            // different deletes, is one a restore would refuse, so it is kept
            // rather than purged in part.
            let first = batch[0]
            let members = first.deletionMembers
            guard !members.isEmpty, members.contains(rootID), ids == members,
                  batch.allSatisfy({
                      $0.deletionRootID == rootID && $0.deletedAt == first.deletedAt
                          && $0.deletionMembersRaw == first.deletionMembersRaw
                  }) else { continue }
            guard let complete = try? Self.guardedDeletedFamily(in: context, rootID: rootID, before: cutoff,
                                                                 confirmed: confirmed?[rootID]),
                  Set(complete.map(\.id)) == ids else { continue }
            // Circle-removed groups retain live writing redirects and use
            // the same whole-group coordinator as other one-item groups.
            guard (try? Self.circleRemovedMembers(in: context).contains(rootID)) == false else { continue }
            // Own notes/associations must go through the coordinated path.
            // The legacy collector cannot leave an actionable purged task ID.
            guard (try? WorkspacePurge.hasOwnNotesOrAssociations(ids, in: context)) == false else { continue }
            purgedIDs.formUnion(ids)
            removed += ids.flatMap { storedByID[$0] ?? [] }
        }
        guard !removed.isEmpty else { return [] }
        let removedFiles = removed.flatMap { $0.attachments + $0.removedAttachments.map(\.reference) }
        WorkspaceLegacyBridge.prepareMutations(removed, in: context)
        removed.forEach { WorkspaceLegacyBridge.delete($0, in: context) }
        do {
            try WorkspacePurge.stageRetirement(rootIDs: Set(removed.map { $0.deletionRootID ?? $0.id }), timestamp: now(), purged: true, in: context)
            try alongside?(context, purgedIDs)
        } catch {
            context.rollback()
            report(error.localizedDescription, owner: nil)
            return []
        }
        guard save() else { return [] }
        removeAttachmentFiles(removedFiles, excludingTaskIDs: purgedIDs)
        return purgedIDs
    }

    /// The daily cleanup: finished tasks completed before `cutoff` (the start
    /// of the current local day) leave today's list and move to the Done log.
    /// Nothing is deleted. Same rules as the old purge: every replica of a
    /// candidate must agree (a divergent duplicate blocks it), and a family
    /// moves together or not at all. Running it again changes nothing, so a
    /// repeated wake, clock or time-zone change can never log twice.
    @discardableResult
    func moveCompletedToDoneLog(before cutoff: Date) -> Int {
        guard prepareTaskEdit() else { return 0 }
        // Fetch done rows and parent-linked rows in batches, then retain the
        // expiry candidates and their immediate families. Every candidate's
        // replicas participate so divergent duplicates still refuse cleanup.
        let stored: [TaskItem]
        do {
            let doneRaw = TaskStatus.done.rawValue
            // Read only the done rows, then apply the completion cutoff in
            // memory. Hosted macOS 26.6 rejects the ForcedUnwrap predicate
            // expression used by the previous completedAt comparison. This
            // batch query avoids that unsupported optional operation.
            let candidates = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate {
                    $0.statusRaw == doneRaw && $0.deletedAt == nil && $0.doneLoggedAt == nil
                }
            )).filter { task in
                guard let completedAt = task.completedAt else { return false }
                return completedAt < cutoff
            }
            guard !candidates.isEmpty else { return 0 }
            let candidateIDSet = Set(candidates.map(\.id))
            let candidateIDs = Array(candidateIDSet)
            let parentIDs = Array(Set(candidates.compactMap(\.parentID)))
            let relatedIDs = candidateIDs + parentIDs
            let replicas = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { relatedIDs.contains($0.id) }
            ))
            // Match the optional parent link in memory: the hosted macOS
            // 26.6 runtime rejects any predicate that force-unwraps an
            // optional (`unsupportedPredicate` for PredicateExpressions
            // .ForcedUnwrap), and the old `candidateIDs.contains($0.parentID!)`
            // form therefore made every expiry attempt fail with
            // SwiftDataError-1. Rows carrying a parent link are read, the
            // membership test runs on the values.
            let children = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.parentID != nil }
            )).filter { task in
                guard let parentID = task.parentID else { return false }
                return candidateIDSet.contains(parentID)
            }
            var seen = Set<PersistentIdentifier>()
            let related = (replicas + children).filter { seen.insert($0.persistentModelID).inserted }
            // A subtask in Recently Deleted on its own is no longer part of
            // the family shown in the list, exactly as when deletes removed
            // it: it neither blocks nor follows its parent.
            let hiddenIDs = Set(Dictionary(grouping: related, by: \.id)
                .filter { $0.value.allSatisfy { $0.deletedAt != nil } }.keys)
            stored = related.filter { !hiddenIDs.contains($0.id) }
        } catch {
            report(error.localizedDescription, owner: nil)
            return 0
        }

        let grouped = Dictionary(grouping: stored, by: \.id)
        var expiredIDs = Set(grouped.compactMap { id, replicas -> UUID? in
            guard let first = replicas.first else { return nil }
            let agreedSnapshot = TaskReplicaSnapshot(first)
            guard replicas.dropFirst().allSatisfy({ TaskReplicaSnapshot($0) == agreedSnapshot }) else {
                return nil
            }
            return first.status == .done
                && first.deletedAt == nil
                && first.doneLoggedAt == nil
                && first.completedAt.map { $0 < cutoff } == true
                ? id
                : nil
        })
        // Keep a family together: neither completed children of an active
        // parent nor a parent with active/recent/divergent children may expire.
        var previousCount = -1
        while previousCount != expiredIDs.count {
            previousCount = expiredIDs.count
            for item in stored {
                if let parentID = item.parentID {
                    if !expiredIDs.contains(parentID) { expiredIDs.remove(item.id) }
                    if !expiredIDs.contains(item.id) { expiredIDs.remove(parentID) }
                }
            }
        }
        guard !expiredIDs.isEmpty else { return 0 }
        let timestamp = now()
        WorkspaceLegacyBridge.prepareMutations(stored.filter { expiredIDs.contains($0.id) }, in: context)
        for replica in stored where expiredIDs.contains(replica.id) {
            WorkspaceLegacyBridge.prepareMutation(replica, in: context)
            replica.doneLoggedAt = timestamp
        }
        tasks.removeAll { expiredIDs.contains($0.id) }
        guard save() else { return 0 }
        return expiredIDs.count
    }

    /// Everything the daily cleanup moved out of today's list, most recently
    /// completed first (the Done page arrives in phase 1).
    func doneLog() -> [TaskItem] {
        do {
            // Candidates are ids with any logged row; every replica of each is
            // then resolved before the Done-log filter, so a newer replica
            // that is live or deleted wins over an older logged one.
            let candidates = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { $0.doneLoggedAt != nil }
            ))
            let ids = Array(Set(candidates.map(\.id)))
            guard !ids.isEmpty else { return [] }
            let replicas = try context.fetch(FetchDescriptor<TaskItem>(
                predicate: #Predicate { ids.contains($0.id) }
            ))
            let logged = visibleUniqueTasks(from: replicas).filter {
                $0.doneLoggedAt != nil && $0.deletedAt == nil
            }
            return logged.sorted { lhs, rhs in
                let left = lhs.completedAt ?? lhs.updatedAt
                let right = rhs.completedAt ?? rhs.updatedAt
                return left != right ? left > right : lhs.id.uuidString < rhs.id.uuidString
            }
        } catch {
            report(error.localizedDescription, owner: nil)
            return []
        }
    }

    /// Where a walk through the Done log has got to: the physical rows read
    /// so far, in the log's order.
    struct DoneLogCursor: Equatable {
        var rowOffset = 0
    }

    /// One page of the Done log (`doneLogPage`).
    struct DoneLogPage {
        /// Main tasks, the replica each shows, most recently finished first.
        var tasks: [TaskItem]
        /// Where the next page starts.
        var next: DoneLogCursor
        /// More rows remain (or, after a failure, may remain).
        var hasMore: Bool
        /// Set when a read failed part-way (Astra 18): `tasks` holds what
        /// was read before it, `next` resumes after them, and the page must
        /// say it could not load more, never that there is nothing more.
        var failure: String?
    }

    /// One page of the Done log's main tasks, most recently completed first,
    /// optionally only those whose title contains `query`. The walk is over
    /// physical rows (a raw cursor): each row read moves the cursor on,
    /// whether it shows a task, repeats one already shown (another copy of
    /// it), or is superseded by a newer copy; so a run of duplicates can
    /// never stall the walk, and it goes on until it has `limit` new tasks
    /// or runs out of rows. `excluding` holds tasks already shown.
    ///
    /// Each id is resolved over all its replicas, and the replica shown
    /// (the canonical winner) decides everything (Astra 18): it must be in
    /// the log, not deleted, a main task, and match the search itself; a
    /// stale copy with an old matching title never lets in a task whose
    /// title no longer matches. The page is ordered by the winners'
    /// completion times. A read failure keeps what was read and says so.
    func doneLogPage(
        from cursor: DoneLogCursor = DoneLogCursor(),
        limit: Int,
        matching query: String? = nil,
        excluding shown: Set<UUID> = []
    ) -> DoneLogPage {
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let supplemental = additionalItemIDs(query: trimmed)
        func descriptor(offset: Int, limit: Int) -> FetchDescriptor<TaskItem> {
            let order = [SortDescriptor(\TaskItem.completedAt, order: .reverse),
                         SortDescriptor(\TaskItem.createdAt, order: .reverse)]
            var descriptor = trimmed.isEmpty
                ? FetchDescriptor<TaskItem>(predicate: #Predicate { $0.doneLoggedAt != nil && $0.parentID == nil }, sortBy: order)
                : FetchDescriptor<TaskItem>(predicate: #Predicate {
                    $0.doneLoggedAt != nil && $0.parentID == nil && ($0.title.localizedStandardContains(trimmed) || supplemental.contains($0.id))
                }, sortBy: order)
            descriptor.fetchOffset = offset
            descriptor.fetchLimit = limit
            return descriptor
        }
        var cursor = cursor
        var seen = shown
        var result: [TaskItem] = []
        let batch = max(limit, 32)
        func ordered(_ tasks: [TaskItem]) -> [TaskItem] {
            tasks.sorted(by: Self.doneLogOrder)
        }
        do {
            walk: while result.count < limit {
                let rows = try readDoneLog(descriptor(offset: cursor.rowOffset, limit: batch))
                guard !rows.isEmpty else { break }
                let ids = Array(Set(rows.map(\.id)))
                let replicas = try readDoneLog(FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) }))
                let winners = Dictionary(
                    Self.canonicalReplicas(from: replicas).map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                for row in rows {
                    cursor.rowOffset += 1
                    // A task is admitted where its shown replica's own row
                    // falls in the walk (round 4): a stale copy finished
                    // later never pulls an older task ahead of a newer one
                    // on another page.
                    guard let winner = winners[row.id], winner.persistentModelID == row.persistentModelID,
                          winner.doneLoggedAt != nil, winner.deletedAt == nil,
                          winner.parentID == nil,
                          trimmed.isEmpty || matchesItemSearch(winner, query: trimmed),
                          seen.insert(row.id).inserted else { continue }
                    result.append(winner)
                    if result.count == limit { break walk }
                }
                if rows.count < batch { break }
            }
            let hasMore = try !readDoneLog(descriptor(offset: cursor.rowOffset, limit: 1)).isEmpty
            return DoneLogPage(tasks: ordered(result), next: cursor, hasMore: hasMore)
        } catch {
            report(error.localizedDescription, owner: nil)
            return DoneLogPage(tasks: ordered(result), next: cursor, hasMore: true, failure: error.localizedDescription)
        }
    }

    /// A compact title index, retained with the store that owns the panel.
    /// Reload already resolves every replica; copy only searchable/order fields
    /// there, not on the Find binding's keystroke. Models stay page-sized.
    private struct DoneSearchEntry {
        let id: UUID
        // Bridge once when the index changes, not once per title per key.
        // NSString uses the same locale-aware matching without repeatedly
        // allocating/transcoding the Swift strings during a query.
        let title: NSString
        let completed: Date
        let created: Date
        /// The tag bar filters Done too (T6, Accepted 2026-11-01).
        let tags: [String]

        init(_ task: TaskItem) {
            id = task.id
            title = task.title as NSString
            completed = task.completedAt ?? task.updatedAt
            created = task.createdAt
            tags = task.tags
        }
    }

    // Extra item terms are copied on publication, never fetched per key.
    // A root remains one result even when its writing or a child matches.
    private var itemTaskParts: [UUID: (root: UUID, text: String)] = [:]
    private var itemTaskPartIDsByRoot: [UUID: Set<UUID>] = [:]
    private var itemTaskTerms: [UUID: NSString] = [:]
    private var itemWritingTerms: [UUID: NSString] = [:]
    private var itemWritingPartsByNote: [UUID: (owner: UUID, text: String)] = [:]
    private var itemWritingNoteIDsByOwner: [UUID: Set<UUID>] = [:]
    private var itemWritingObservation: AnyCancellable?
    #if DEBUG
    private(set) var itemSearchIndexPartVisits = 0
    private(set) var doneSearchMembershipVisits = 0
    private(set) var itemWritingBodyJoins = 0

    func resetItemWritingBodyJoins() { itemWritingBodyJoins = 0 }

    func resetSearchIndexVisitCounters() {
        itemSearchIndexPartVisits = 0
        doneSearchMembershipVisits = 0
    }
    #endif

    func observeItemWriting(_ notes: NoteStore) {
        refreshItemWriting(notes, changedNoteIDs: nil)
        itemWritingObservation = notes.$revision.dropFirst().sink { [weak self, weak notes] _ in
            guard let self, let notes else { return }
            self.refreshItemWriting(notes, changedNoteIDs: notes.revisionChangedNoteIDs)
        }
    }

    private func writingText(for note: NoteItem, in notes: NoteStore) -> String {
        #if DEBUG
        itemWritingBodyJoins += 1
        #endif
        var fragments: [String] = []
        if !note.body.isEmpty { fragments.append(note.body) }
        for file in notes.attachmentsByNoteID[note.id] ?? [] where file.deletedAt == nil {
            fragments.append(file.originalFilename)
        }
        return fragments.joined(separator: "\n")
    }

    private func refreshItemWriting(_ notes: NoteStore, changedNoteIDs: Set<UUID>?) {
        if changedNoteIDs == nil {
            itemWritingPartsByNote.removeAll(keepingCapacity: true)
            itemWritingNoteIDsByOwner.removeAll(keepingCapacity: true)
            for note in notes.notes {
                guard let owner = note.taskID else { continue }
                itemWritingPartsByNote[note.id] = (owner, writingText(for: note, in: notes))
                itemWritingNoteIDsByOwner[owner, default: []].insert(note.id)
            }
        } else if let changedNoteIDs {
            guard !changedNoteIDs.isEmpty else { return }
            var affectedOwners: Set<UUID> = []
            for noteID in changedNoteIDs {
                if let old = itemWritingPartsByNote.removeValue(forKey: noteID) {
                    affectedOwners.insert(old.owner)
                    itemWritingNoteIDsByOwner[old.owner]?.remove(noteID)
                    if itemWritingNoteIDsByOwner[old.owner]?.isEmpty == true {
                        itemWritingNoteIDsByOwner[old.owner] = nil
                    }
                }
                if let note = notes.note(withID: noteID), let owner = note.taskID {
                    itemWritingPartsByNote[noteID] = (owner, writingText(for: note, in: notes))
                    itemWritingNoteIDsByOwner[owner, default: []].insert(noteID)
                    affectedOwners.insert(owner)
                }
            }
            var changed = false
            for owner in affectedOwners {
                let next = writingTerms(for: owner)
                if itemWritingTerms[owner] != next {
                    itemWritingTerms[owner] = next
                    changed = true
                }
            }
            guard changed else { return }
            publishWritingSearchChange()
            return
        }
        // Unknown/imported revisions rebuild every owner from the canonical
        // visible note; local commits touch only their old and new owners.
        var next: [UUID: NSString] = [:]
        for owner in itemWritingNoteIDsByOwner.keys {
            next[owner] = writingTerms(for: owner)
        }
        guard next != itemWritingTerms else { return }
        itemWritingTerms = next
        publishWritingSearchChange()
    }

    private func writingTerms(for owner: UUID) -> NSString? {
        guard let noteIDs = itemWritingNoteIDsByOwner[owner], !noteIDs.isEmpty else { return nil }
        let pieces = noteIDs.sorted { $0.uuidString < $1.uuidString }
            .compactMap { itemWritingPartsByNote[$0]?.text }
            .filter { !$0.isEmpty }
        guard !pieces.isEmpty else { return nil }
        return pieces.joined(separator: "\n") as NSString
    }

    private func publishWritingSearchChange() {
        doneSearchMatches = nil
        // This is a presentation invalidation; it writes no model rows.
        revisionChangedTaskIDs = []
        publishRevision(taskData: false)
    }

    /// The one place `revision` and `taskDataRevision` move (PR 48
    /// takeover): every publication goes through here, so none can move
    /// either without the two moments (`RevisionMoment`) the Tasks page
    /// keeps its drawn rows in step by. `taskData`: the tasks themselves
    /// changed (a commit, a reload), not only the writing search.
    ///
    /// The caller has set `tasks` and `revisionChangedTaskIDs`. Nothing is
    /// sent and nobody else is called between `taskDataRevision` moving and
    /// `.willSend`, nor between `revision` being stored and `.stored`.
    ///
    /// The family index is stamped, not dropped: `tasks` drops it as it is
    /// set, so an index built since (a list built at `.willSend`) is this
    /// revision's. A reload dropped it here, which built it twice.
    private func publishRevision(taskData: Bool) {
        #if DEBUG
        if Self.checksRecordsAtPublish { recordCheckFailures += shownRecordMismatches() }
        #endif
        if taskData { taskDataRevision &+= 1 }
        revisionMoments.send(.willSend)
        revision &+= 1
        familyIndexCache?.revision = revision
        revisionMoments.send(.stored)
    }

    private func indexItemTasks(_ winners: [TaskItem], replacing ids: Set<UUID>? = nil) {
        var changed = Set<UUID>()
        if let ids {
            for id in ids {
                guard let old = itemTaskParts.removeValue(forKey: id) else { continue }
                changed.insert(old.root)
                itemTaskPartIDsByRoot[old.root]?.remove(id)
                if itemTaskPartIDsByRoot[old.root]?.isEmpty == true {
                    itemTaskPartIDsByRoot.removeValue(forKey: old.root)
                }
            }
        } else {
            itemTaskParts.removeAll(keepingCapacity: true)
            itemTaskPartIDsByRoot.removeAll(keepingCapacity: true)
            itemTaskTerms.removeAll(keepingCapacity: true)
        }
        for task in winners where task.deletedAt == nil {
            let root = task.parentID ?? task.id
            let text = ([task.parentID == nil ? "" : task.title, task.tagsRaw] + task.attachments.map(\.filename))
                .filter { !$0.isEmpty }.joined(separator: "\n")
            if !text.isEmpty {
                itemTaskParts[task.id] = (root, text)
                itemTaskPartIDsByRoot[root, default: []].insert(task.id)
                changed.insert(root)
            }
        }
        // The reverse index lets an edit assemble only its affected family.
        // Retain the UUID ordering used by the original full-index scan.
        for root in changed {
            let partIDs = (itemTaskPartIDsByRoot[root] ?? []).sorted { $0.uuidString < $1.uuidString }
            let texts = partIDs.compactMap { id -> String? in
                #if DEBUG
                itemSearchIndexPartVisits += 1
                #endif
                return itemTaskParts[id]?.text
            }
            itemTaskTerms[root] = texts.isEmpty ? nil : texts.joined(separator: "\n") as NSString
        }
        // The cached Done search results read these terms. An incremental save
        // that edits a child (or tag, or attachment name) of a logged task
        // changes no Done entry, so `updateDoneSearch` returns early and would
        // leave the stale match list in place.
        if doneSearchMatches != nil, changed.contains(where: doneSearchEntryIDs.contains) {
            doneSearchMatches = nil
        }
    }

    func matchesItemSearch(_ task: TaskItem, query: String) -> Bool {
        query.isEmpty || task.title.localizedStandardContains(query) || additionalItemMatch(task.id, query: query)
    }

    func matchesItemSearch(_ record: TaskRecord, query: String) -> Bool {
        query.isEmpty || record.title.localizedStandardContains(query) || additionalItemMatch(record.id, query: query)
    }

    #if DEBUG
    /// Where the records differ from the shown tasks (empty: in step). Reads every shown task.
    func shownRecordMismatches() -> [String] {
        var found: [String] = []
        var seen = Set<UUID>()
        for task in tasks where seen.insert(task.id).inserted {
            guard let record = recordIndex.record(withID: task.id) else { found.append("missing \(task.id) rev \(revision)"); continue }
            if record != TaskRecord(task, replacing: record) { found.append("stale \(task.id) '\(task.title)' rev \(revision)") }
        }
        if recordIndex.shown.count != seen.count { found.append("extra \(recordIndex.shown.count - seen.count) rev \(revision)") }
        var order: [UUID] = []
        var ordered = Set<UUID>()
        for task in tasks where ordered.insert(task.id).inserted { order.append(task.id) }
        if recordIndex.order != order { found.append("order rev \(revision)") }
        return found
    }
    /// Where the Done log's records differ from a fresh read of the whole table.
    func loggedRecordMismatches() throws -> [String] {
        let fresh = ModelContext(container)
        let winners = Self.canonicalReplicas(from: try fresh.fetch(WholeTableRead.all(TaskItem.self)))
            .filter { $0.deletedAt == nil && $0.doneLoggedAt != nil }
        var found: [String] = []
        for task in winners {
            guard let record = recordIndex.logged[task.id] else { found.append("missing logged \(task.id)"); continue }
            if record != TaskRecord(task, replacing: record) { found.append("stale logged \(task.id) '\(task.title)'") }
        }
        if recordIndex.logged.count != winners.count { found.append("extra logged \(recordIndex.logged.count - winners.count)") }
        return found
    }
    func resetRecordCheckFailures() { recordCheckFailures = [] }
    #endif

    private func additionalItemMatch(_ id: UUID, query: String) -> Bool {
        let tagOrText = query.hasPrefix("#") ? String(query.dropFirst()) : query
        guard !tagOrText.isEmpty else { return false }
        return itemTaskTerms[id]?.localizedStandardContains(tagOrText) == true
            || itemWritingTerms[id]?.localizedStandardContains(query) == true
    }

    private func additionalItemIDs(query: String) -> [UUID] {
        Set(itemTaskTerms.keys).union(itemWritingTerms.keys).filter { additionalItemMatch($0, query: query) }
    }

    /// The Done log index's entries. Change them here; walk them only
    /// through `doneSearchEntries`, which counts the walk. Read directly only
    /// for the O(1) `count` and by the test oracle `walkedDoneLogTags`.
    private var doneSearchEntryStorage: [DoneSearchEntry] = []
    /// Every read of the Done log index's entries. DEBUG counts each read as
    /// a walk of the whole log (`doneLogEntryVisits`), so an edit that walks
    /// the log anywhere shows up in the count guards (TA-05).
    private var doneSearchEntries: [DoneSearchEntry] {
        #if DEBUG
        doneLogEntryVisits += doneSearchEntryStorage.count
        #endif
        return doneSearchEntryStorage
    }
    private var doneSearchEntryIDs = Set<UUID>()
    /// TA-05: how many Done log entries carry each tag, kept with the
    /// entries, so the tag bar lists the log's tags without walking it.
    private var doneSearchTagCounts: [String: Int] = [:]
    private var doneSearchMatches: (query: String, tags: TagPicks, locale: String, ids: [UUID])?
    /// Count requests for an empty query must not displace the active
    /// searched page. Bound this to one separate tag-only projection.
    private var doneTagMatches: (tags: TagPicks, locale: String, ids: [UUID])?
    #if DEBUG
    private(set) var doneSearchFullScanVisits = 0
    /// Done log index entries visited, by any walk of the log (TA-05).
    private(set) var doneLogEntryVisits = 0
    var doneSearchLocaleOverrideForTesting: String?

    func resetDoneSearchFullScanVisits() { doneSearchFullScanVisits = 0 }
    #endif

    private func indexDoneSearch(_ winners: [TaskItem], replacing ids: Set<UUID>? = nil) {
        indexItemTasks(winners, replacing: ids)
        updateDoneSearch(winners.filter {
            $0.doneLoggedAt != nil && $0.deletedAt == nil && $0.parentID == nil
        }.map(DoneSearchEntry.init), replacing: ids)
    }

    private func updateDoneSearch(_ entries: [DoneSearchEntry], replacing ids: Set<UUID>? = nil) {
        if let ids {
            guard !entries.isEmpty || ids.contains(where: { id in
                #if DEBUG
                doneSearchMembershipVisits += 1
                #endif
                return doneSearchEntryIDs.contains(id)
            }) else { return }
            #if DEBUG
            doneLogEntryVisits += doneSearchEntryStorage.count
            #endif
            doneSearchEntryStorage.removeAll { entry in
                guard ids.contains(entry.id) else { return false }
                countDoneSearchTags(of: entry, by: -1)
                return true
            }
            doneSearchEntryIDs.subtract(ids)
        } else {
            doneSearchEntryStorage.removeAll(keepingCapacity: true)
            doneSearchEntryIDs.removeAll(keepingCapacity: true)
            doneSearchTagCounts.removeAll(keepingCapacity: true)
        }
        doneSearchEntryStorage += entries
        doneSearchEntryIDs.formUnion(entries.map(\.id))
        for entry in entries { countDoneSearchTags(of: entry, by: 1) }
        #if DEBUG
        doneLogEntryVisits += doneSearchEntryStorage.count
        #endif
        doneSearchEntryStorage.sort {
            if $0.completed != $1.completed { return $0.completed > $1.completed }
            if $0.created != $1.created { return $0.created > $1.created }
            return $0.id.uuidString < $1.id.uuidString
        }
        doneSearchMatches = nil
        doneTagMatches = nil
    }

    private func doneSearchIDs(matching query: String, tags: TagPicks = .none) -> [UUID] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG
        let locale = doneSearchLocaleOverrideForTesting ?? Locale.current.identifier
        #else
        let locale = Locale.current.identifier
        #endif
        if query.isEmpty {
            if let cached = doneTagMatches, cached.tags == tags, cached.locale == locale { return cached.ids }
        } else if let cached = doneSearchMatches, cached.query == query, cached.tags == tags, cached.locale == locale {
            return cached.ids
        }
        // Keep the exact localized matching semantics, including diacritics;
        // folding to a different comparison would subtly change results.
        let ids = doneSearchEntries.compactMap { entry -> UUID? in
            #if DEBUG
            doneSearchFullScanVisits += 1
            #endif
            if !tags.matches(entry.tags) { return nil }
            return query.isEmpty || entry.title.localizedStandardContains(query) || additionalItemMatch(entry.id, query: query) ? entry.id : nil
        }
        if query.isEmpty {
            doneTagMatches = (tags, locale, ids)
        } else {
            doneSearchMatches = (query, tags, locale, ids)
        }
        return ids
    }

    func indexedDoneLogOffset(of id: UUID, matching query: String, tags: TagPicks = .none) -> Int? {
        doneSearchIDs(matching: query, tags: tags).firstIndex(of: id)
    }

    /// `tags`: the tag bar's picks (several since 13 Nov, Any or All).
    func indexedDoneLogCount(matching query: String = "", tags: TagPicks = .none) -> Int {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && tags.isEmpty
            ? doneSearchEntryStorage.count : doneSearchIDs(matching: query, tags: tags).count
    }

    /// Every tag on a task in the Done log, from the index's tag counts (no
    /// read, and no walk of the log).
    func indexedDoneLogTags() -> Set<String> {
        Set(doneSearchTagCounts.keys)
    }

    /// An entry joining (+1) or leaving (-1) the index: its tags' counts. A
    /// tag counted once per entry, as a set of tags is.
    private func countDoneSearchTags(of entry: DoneSearchEntry, by change: Int) {
        for tag in Set(entry.tags) {
            let count = doneSearchTagCounts[tag, default: 0] + change
            doneSearchTagCounts[tag] = count > 0 ? count : nil
        }
    }

    #if DEBUG
    /// The oracle: the log's tags by walking every entry, as the tag bar
    /// did before TA-05. It reads the storage, so the walk is not counted
    /// in `doneLogEntryVisits`, which counts production walks only.
    func walkedDoneLogTags() -> Set<String> {
        var tags = Set<String>()
        for entry in doneSearchEntryStorage { tags.formUnion(entry.tags) }
        return tags
    }
    #endif

    /// The panel's logical cursor walks matching canonical IDs. Only this
    /// page is hydrated; no SQL string predicate or full-log count on typing.
    /// The raw physical cursor above remains available to command clients.
    func indexedDoneLogPage(from cursor: DoneLogCursor = DoneLogCursor(), limit: Int,
                            matching query: String = "", tags: TagPicks = .none) -> DoneLogPage {
        donePageReadCount += 1
        let ids = doneSearchIDs(matching: query, tags: tags)
        let start = min(cursor.rowOffset, ids.count)
        let end = min(start + max(0, limit), ids.count)
        let pageIDs = Array(ids[start..<end])
        do {
            let rows = try readDoneLog(FetchDescriptor<TaskItem>(predicate: #Predicate { pageIDs.contains($0.id) }))
            let winners = Self.canonicalReplicas(from: rows).filter {
                $0.doneLoggedAt != nil && $0.deletedAt == nil && $0.parentID == nil
            }
            // The index already holds the canonical completion order;
            // avoid comparing hydrated model properties again per page.
            let byID = Dictionary(uniqueKeysWithValues: winners.map { ($0.id, $0) })
            return DoneLogPage(tasks: pageIDs.compactMap { byID[$0] },
                               next: DoneLogCursor(rowOffset: end), hasMore: end < ids.count)
        } catch {
            report(error.localizedDescription, owner: nil)
            return DoneLogPage(tasks: [], next: cursor, hasMore: true, failure: error.localizedDescription)
        }
    }

    /// The first `limit` IDs of the panel's logical cursor and how many it
    /// walks in all, from the index (no read). The Done page compares them
    /// with what it loaded to tell whether a save moved its loaded rows.
    func indexedDoneLogIDs(limit: Int, matching query: String = "", tags: TagPicks = .none) -> (ids: [UUID], total: Int) {
        let ids = doneSearchIDs(matching: query, tags: tags)
        return (Array(ids.prefix(max(0, limit))), ids.count)
    }

    /// Done log main tasks by ID, the replica each shows. A task no longer
    /// in the log is left out. A failed read returns its message, as a
    /// failed page does.
    func doneLogTasks(withIDs ids: [UUID]) -> (tasks: [TaskItem], failure: String?) {
        donePageReadCount += 1
        guard !ids.isEmpty else { return ([], nil) }
        do {
            let rows = try readDoneLog(FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) }))
            return (Self.canonicalReplicas(from: rows).filter {
                $0.doneLoggedAt != nil && $0.deletedAt == nil && $0.parentID == nil
            }, nil)
        } catch {
            report(error.localizedDescription, owner: nil)
            return ([], error.localizedDescription)
        }
    }

    /// The parent of every saved replica of `ids` (a subtask's, wherever it
    /// is: listed, logged or deleted); nil when the read failed. A Done log
    /// read, so a test can make it fail (`doneLogReadFailures`).
    func savedParentIDs(of ids: Set<UUID>) -> Set<UUID>? {
        guard !ids.isEmpty else { return [] }
        let wanted = Array(ids)
        guard let rows = try? readDoneLog(FetchDescriptor<TaskItem>(predicate: #Predicate { wanted.contains($0.id) })) else {
            return nil
        }
        return Set(rows.compactMap(\.parentID))
    }

    /// The Done log's order: most recently finished first (the shown
    /// replica's completion time), then newest created, then id.
    static func doneLogOrder(_ lhs: TaskItem, _ rhs: TaskItem) -> Bool {
        let left = lhs.completedAt ?? lhs.updatedAt
        let right = rhs.completedAt ?? rhs.updatedAt
        if left != right { return left > right }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /// Every Done log read goes through here, so tests can make one fail
    /// (`failDoneLogReads`).
    private func readDoneLog(_ descriptor: FetchDescriptor<TaskItem>) throws -> [TaskItem] {
        if doneLogReadFailures > 0 {
            doneLogReadFailures -= 1
            throw DoneLogReadFailure()
        }
        let rows = try context.fetch(descriptor)
        #if DEBUG
        doneLogRowsReadCount += rows.count
        #endif
        return rows
    }

    private struct DoneLogReadFailure: LocalizedError {
        var errorDescription: String? { "The Done log could not be read." }
    }

    /// Test seam: the next `count` Done log reads fail.
    var doneLogReadFailures = 0
    #if DEBUG
    /// Test seam: the next `count` batch family reads of the Done page
    /// (`doneLogFamilies(ofParents:)`) fail, outside the per-parent fallback.
    var doneFamilyBatchReadFailures = 0
    /// Rows returned by Done log reads (`readDoneLog`), for the count guards.
    private(set) var doneLogRowsReadCount = 0
    /// Records built from rows a Done log or Recently Deleted read returned
    /// (TaskStore+Records.swift), for the count guards.
    var rowRecordsBuilt = 0
    #endif

    /// The subtasks of several Done log tasks, read together (one page's
    /// rows, Astra 19), each list in `doneLogSubtasks`' order. A parent
    /// whose read fails is left out (reported); its row shows no checklist.
    private(set) var doneFamilyParentReadCount = 0
    /// Counts actual archived-family fetches, including failed reads. MCP
    /// lists must not issue two fetches per archived parent.
    private(set) var doneFamilyReadCount = 0
    private(set) var doneFamilyRowsReadCount = 0
    private(set) var donePageReadCount = 0
    func doneLogSubtasks(ofParents parentIDs: [UUID]) -> [UUID: [TaskItem]] {
        doneLogFamilies(ofParents: parentIDs).families
    }

    /// The same families, and the message when the read failed (reported;
    /// no family is returned then). The Done page's in-place update makes no
    /// change when it fails, and a full read or page load that failed one
    /// refuses the next in-place update (Astra r5 R1, PR 31).
    func doneLogFamilies(ofParents parentIDs: [UUID]) -> (families: [UUID: [TaskItem]], failure: String?) {
        doneFamilyParentReadCount += parentIDs.count
        guard !parentIDs.isEmpty else { return ([:], nil) }
        let wanted = Set(parentIDs)
        do {
            #if DEBUG
            if doneFamilyBatchReadFailures > 0 {
                doneFamilyBatchReadFailures -= 1
                throw DoneLogReadFailure()
            }
            #endif
            let optionalIDs: [UUID?] = parentIDs.map { $0 }
            let children: [TaskItem]
            do {
                children = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { optionalIDs.contains($0.parentID) }))
            } catch {
                // A runtime that rejects the optional membership test: one
                // small query per parent instead.
                children = try parentIDs.flatMap { parentID in
                    try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.parentID == parentID }))
                }
            }
            let ids = Array(Set(children.map(\.id)))
            guard !ids.isEmpty else { return ([:], nil) }
            let replicas = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) }))
            var result: [UUID: [TaskItem]] = [:]
            for child in Self.canonicalReplicas(from: replicas) {
                guard let parentID = child.parentID, wanted.contains(parentID), child.deletedAt == nil else { continue }
                result[parentID, default: []].append(child)
            }
            return (result.mapValues { $0.sorted { ($0.completedAt ?? $0.createdAt) < ($1.completedAt ?? $1.createdAt) } }, nil)
        } catch {
            report(error.localizedDescription, owner: nil)
            return ([:], error.localizedDescription)
        }
    }

    /// How many main tasks the Done log holds (one count query).
    func doneLogCount() -> Int {
        // Xcode 26 times out type-checking three `nil` literals in one
        // predicate; typed nil constants keep it fast.
        let noDate: Date? = nil
        let noParent: UUID? = nil
        let predicate = #Predicate<TaskItem> { item in
            item.doneLoggedAt != noDate && item.parentID == noParent && item.deletedAt == noDate
        }
        return (try? context.fetchCount(FetchDescriptor(predicate: predicate))) ?? 0
    }

    /// How many different main tasks in the Done log match `query` (all of
    /// them for an empty query): distinct ids, so a replicated task counts
    /// once (the Done search's "N of M", owner item 17). Nil when the read
    /// failed.
    func doneLogTaskCount(matching query: String = "") -> Int? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let supplemental = additionalItemIDs(query: trimmed)
        let noDate: Date? = nil
        let noParent: UUID? = nil
        var descriptor = trimmed.isEmpty
            ? FetchDescriptor<TaskItem>(predicate: #Predicate<TaskItem> { item in
                item.doneLoggedAt != noDate && item.parentID == noParent && item.deletedAt == noDate
            })
            : FetchDescriptor<TaskItem>(predicate: #Predicate<TaskItem> { item in
                item.doneLoggedAt != noDate && item.parentID == noParent && item.deletedAt == noDate
                    && (item.title.localizedStandardContains(trimmed) || supplemental.contains(item.id))
            })
        descriptor.propertiesToFetch = [\.id]
        guard let rows = try? context.fetch(descriptor) else { return nil }
        return Set(rows.map(\.id)).count
    }

    /// The subtasks of a task in the Done log (they left with it). A read
    /// that fails is reported and shows none; a command that copies the
    /// family uses `readDoneLogSubtasks(of:)` and stops instead.
    func doneLogSubtasks(of parentID: UUID) -> [TaskItem] {
        do {
            return try readDoneLogSubtasks(of: parentID)
        } catch {
            report(error.localizedDescription, owner: nil)
            return []
        }
    }

    /// The same family, but a failed read throws, so no caller can mistake
    /// an unreadable family for an empty one (round 10b: Duplicate saved a
    /// copy without its subtasks).
    func readDoneLogSubtasks(of parentID: UUID) throws -> [TaskItem] {
        let children = try readDoneFamily(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.parentID == parentID }))
        let ids = Array(Set(children.map(\.id)))
        guard !ids.isEmpty else { return [] }
        let replicas = try readDoneFamily(FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) }))
        return Self.canonicalReplicas(from: replicas)
            .filter { $0.parentID == parentID && $0.deletedAt == nil }
            .sorted { ($0.completedAt ?? $0.createdAt) < ($1.completedAt ?? $1.createdAt) }
    }

    /// An MCP Done-log page reads all of its archived child families together.
    /// Unlike the presentation-only batch reader, an incomplete family read
    /// must throw: the MCP response must never claim a partial list is complete.
    func readDoneLogSubtasks(ofParents parentIDs: [UUID]) throws -> [UUID: [TaskItem]] {
        guard !parentIDs.isEmpty else { return [:] }
        let wanted = Set(parentIDs)
        let optionalIDs: [UUID?] = Array(wanted).map { $0 }
        let children: [TaskItem]
        do {
            children = try readDoneFamily(FetchDescriptor<TaskItem>(predicate: #Predicate {
                optionalIDs.contains($0.parentID)
            }))
        } catch is DoneLogReadFailure {
            // The injected failure models an unreadable archived family;
            // do not mask it by retrying as if the query syntax failed.
            throw DoneLogReadFailure()
        } catch {
            // Some SwiftData runtimes reject optional-array membership.
            // Retain the supported per-parent route on those runtimes.
            children = try parentIDs.flatMap { parentID in
                try readDoneFamily(FetchDescriptor<TaskItem>(predicate: #Predicate {
                    $0.parentID == parentID
                }))
            }
        }
        let childIDs = Array(Set(children.map(\.id)))
        guard !childIDs.isEmpty else { return [:] }
        let replicas = try readDoneFamily(FetchDescriptor<TaskItem>(predicate: #Predicate {
            childIDs.contains($0.id)
        }))
        var result: [UUID: [TaskItem]] = [:]
        for child in Self.canonicalReplicas(from: replicas) {
            guard let parentID = child.parentID, wanted.contains(parentID), child.deletedAt == nil else { continue }
            result[parentID, default: []].append(child)
        }
        return result.mapValues { $0.sorted {
            ($0.completedAt ?? $0.createdAt) < ($1.completedAt ?? $1.createdAt)
        } }
    }

    /// A listed task's subtasks: a shown family's from the lists, a
    /// Done-log family's from the log. A Done-log family that cannot be
    /// read is reported and throws, so an export never goes out without
    /// its subtasks.
    func readListedSubtasks(of parentID: UUID) throws -> [TaskItem] {
        if task(withID: parentID) != nil { return subtasks(of: parentID) }
        do {
            return try readDoneLogSubtasks(of: parentID)
        } catch {
            report(error.localizedDescription, owner: nil)
            throw error
        }
    }

    /// Both reads of a Done-log family go through here, so tests can make
    /// either fail (`doneFamilyReadsToSkipBeforeFailing`).
    private func readDoneFamily(_ descriptor: FetchDescriptor<TaskItem>) throws -> [TaskItem] {
        doneFamilyReadCount += 1
        if let skip = doneFamilyReadsToSkipBeforeFailing {
            if skip <= 0 {
                doneFamilyReadsToSkipBeforeFailing = nil
                throw DoneLogReadFailure()
            }
            doneFamilyReadsToSkipBeforeFailing = skip - 1
        }
        let rows = try context.fetch(descriptor)
        doneFamilyRowsReadCount += rows.count
        return rows
    }

    /// Test seam: nil reads normally; N lets N family reads through, then
    /// the next one fails (once).
    var doneFamilyReadsToSkipBeforeFailing: Int?

    /// A task by id wherever it lives in the lists: shown, or in the Done
    /// log (never one in Recently Deleted). Resolved over all replicas.
    #if DEBUG
    private(set) var doneIndividualLookupFetches = 0
    private(set) var doneBatchLookupFetches = 0

    func resetDoneLookupCounts() {
        doneIndividualLookupFetches = 0
        doneBatchLookupFetches = 0
    }
    #endif

    func listedTask(withID id: UUID) -> TaskItem? {
        if let shown = task(withID: id) { return shown }
        #if DEBUG
        doneIndividualLookupFetches += 1
        #endif
        guard let rows = try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })),
              let winner = Self.canonicalReplicas(from: rows).first,
              winner.deletedAt == nil, winner.doneLoggedAt != nil else { return nil }
        return winner
    }

    /// Resolve a selection from the live index and one archive read. The
    /// canonical winner of every physical UUID replica determines whether
    /// the logical task still exists. Nil means the read failed, so callers
    /// should retain their selection until a successful reconciliation.
    func listedTasks(withIDs ids: Set<UUID>) -> [UUID: TaskItem]? {
        var found: [UUID: TaskItem] = [:]
        let index = familyIndex
        for id in ids {
            if let row = index.byID[id] { found[id] = row }
        }
        let archived = Array(ids.subtracting(found.keys))
        guard !archived.isEmpty else { return found }
        #if DEBUG
        doneBatchLookupFetches += 1
        #endif
        guard let rows = try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate {
            archived.contains($0.id)
        })) else { return nil }
        for winner in Self.canonicalReplicas(from: rows)
        where winner.deletedAt == nil && winner.doneLoggedAt != nil {
            found[winner.id] = winner
        }
        return found
    }

    /// The editable fields of a task wherever it is listed (see
    /// `listedTask(withID:)`), for undo steps that reach the Done log.
    func listedEditableState(of id: UUID) -> TaskEditableState? {
        listedTask(withID: id).map(TaskEditableState.init)
    }


    /// Restore to Now for several finished tasks (round 4, Astra's final
    /// review 1): every task, its replicas and any family coming back from
    /// the Done log are staged in one context and written in one save, so
    /// all come back or none does. A task that is no longer listed refuses
    /// the whole command.
    @discardableResult
    func restoreToNow(taskIDs: [UUID]) -> Bool {
        // An empty command touches nothing, as before the staging entry existed: it succeeds even when a read would fail.
        guard !taskIDs.isEmpty else { return true }
        guard prepareTaskEdit() else { return false }
        let timestamp = now()
        var returning = Set<UUID>()
        do {
            for taskID in taskIDs {
                if let shown = task(withID: taskID) {
                    guard shown.status == .done else { continue }
                    _ = try stageUpdate(shown, status: .todo, allowingUnfinishedSubtasks: true)
                    continue
                }
                guard let logged = listedTask(withID: taskID) else {
                    throw TaskEditRefusal("The task is no longer in the Done log.")
                }
                // Match live reopening: any nondeleted completed parent
                // replica blocks a child-only restore, before any mutation.
                if let parentID = logged.parentID {
                    let doneRaw = TaskStatus.done.rawValue
                    var doneParents = FetchDescriptor<TaskItem>(predicate: #Predicate {
                        $0.id == parentID && $0.statusRaw == doneRaw && $0.deletedAt == nil
                    })
                    doneParents.fetchLimit = 1
                    if try !context.fetch(doneParents).isEmpty {
                        throw TaskEditRefusal("Reopen the main task before reopening a subtask.")
                    }
                }
                let replicas = try storedTasks(matching: taskID)
                let order = try nextManualOrder(status: .todo, updatedAt: timestamp)
                let shownCopy = TaskContentSnapshot(logged)
                let agreeing = Set(replicas.filter { $0 === logged || TaskContentSnapshot($0) == shownCopy }
                    .map(\.persistentModelID))
                WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
                for replica in replicas {
                    replica.status = .todo
                    replica.completedAt = nil
                    replica.completedFromRaw = nil
                    replica.completedFromOrder = nil
                    replica.manualOrder = order
                    replica.listOrderVersion = TaskItem.currentListOrderVersion
                    if agreeing.contains(replica.persistentModelID) { replica.updatedAt = max(replica.updatedAt, timestamp) }
                }
                returning.insert(logged.parentID ?? taskID)
            }
            try returnFamiliesFromDoneLog(returning)
        } catch {
            context.rollback()
            try? reloadTasks()
            report(error, owner: nil)
            return false
        }
        guard context.hasChanges else { return true }
        return save(owner: nil, presentationFailure: "Restored, but the list could not be refreshed")
    }

    /// An agent edit that returns an archived task and its family to the
    /// live lists. Validate and stage every requested field before one save;
    /// failure rolls back archive membership and the edit together.
    @discardableResult
    func restoreAndUpdateTask(
        _ id: UUID,
        title: String? = nil,
        priority: TaskPriority? = nil,
        status: TaskStatus,
        tags: [String]? = nil,
        dueDay: DueDay?? = nil,
        dueTimeMinutes: Int?? = nil
    ) -> Bool {
        guard prepareTaskEdit() else { return false }
        let retainedEdits = RetainedTaskEdits()
        do {
            guard let logged = listedTask(withID: id), logged.doneLoggedAt != nil, status != .done else {
                throw TaskEditRefusal("The task must be in the Done log and reopen to an unfinished state.")
            }
            _ = try stageUpdate(logged, title: title, priority: priority, status: status,
                                tags: tags, dueDay: dueDay, dueTimeMinutes: dueTimeMinutes, retaining: retainedEdits)
            try returnFamiliesFromDoneLog([logged.parentID ?? id], retaining: retainedEdits)
        } catch {
            rollback(retaining: retainedEdits)
            try? reloadTasks()
            report(error, owner: nil)
            return false
        }
        return save(owner: nil, presentationFailure: "Updated, but the list could not be refreshed", retaining: retainedEdits)
    }

    /// Puts a family that `restoreToNow` brought back into the Done log
    /// again, when every row is still finished; a family changed since
    /// stays in the list. Written on every replica, in one save.

    /// Stages a return to the Done log without saving. False when a row
    /// of the family is no longer finished, or is already in the log.
    private func stageReturnToDoneLog(taskID: UUID, loggedAt: Date, retaining edits: RetainedTaskEdits? = nil) throws -> Bool {
        let family = try context.fetch(FetchDescriptor<TaskItem>(
            predicate: #Predicate { $0.id == taskID || $0.parentID == taskID }
        ))
        let ids = Array(Set(family.map(\.id)))
        let replicas = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) }))
            .filter { $0.deletedAt == nil }
        let shown = Self.canonicalReplicas(from: replicas)
        guard !shown.isEmpty, shown.allSatisfy({ $0.status == .done && $0.doneLoggedAt == nil }) else {
            return false
        }
        edits?.capture(replicas)
        WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
        for replica in replicas where replica.doneLoggedAt == nil {
            WorkspaceLegacyBridge.prepareMutation(replica, in: context)
            replica.doneLoggedAt = loggedAt
        }
        return true
    }

    /// Reopens finished tasks (the circle, Space, "Mark as Not Done";
    /// Astra 20): each goes back to the state it was finished from and the
    /// place it held there (`TaskItem.completedFromRaw`/`Order`, written in
    /// the save that finished it), to do at the top of its group when that
    /// is unknown. Its subtasks finished along with it (the same completion
    /// time, still finished, with a recorded origin) reopen too; a subtask
    /// changed since keeps its state. A task in the Done log comes back with
    /// its family. Every replica, one save: all reopen or none does, and the
    /// origin stays recorded until the save succeeds. Returns false when
    /// refused or not saved (reported).
    @discardableResult
    func reopen(taskIDs: [UUID]) -> Bool {
        guard !taskIDs.isEmpty else { return true }
        guard prepareTaskEdit(owner: taskIDs.count == 1 ? familyOwner(forTaskID: taskIDs[0]) : nil) else { return false }
        let owner = taskIDs.count == 1 ? familyOwner(forTaskID: taskIDs[0]) : nil
        var returning = Set<UUID>()
        do {
            let groups = try storedTaskGroups(matching: Set(taskIDs))
            let timestamp = now()
            let doneRaw = TaskStatus.done.rawValue
            func origin(_ task: TaskItem) -> TaskStatus {
                task.completedFromRaw.flatMap(TaskStatus.init(rawValue:)).flatMap { $0 == .done ? nil : $0 } ?? .todo
            }
            func reopenCopies(_ copies: [TaskItem], shown: TaskItem, order: Int64?) {
                let target = origin(shown)
                let snapshot = TaskContentSnapshot(shown)
                for replica in copies {
                    let agrees = replica === shown || TaskContentSnapshot(replica) == snapshot
                    WorkspaceLegacyBridge.prepareMutation(replica, in: context)
                    replica.status = target
                    replica.completedAt = nil
                    replica.completedFromRaw = nil
                    replica.completedFromOrder = nil
                    if let order {
                        replica.manualOrder = order
                        replica.listOrderVersion = TaskItem.currentListOrderVersion
                    }
                    if agrees { replica.updatedAt = max(replica.updatedAt, timestamp) }
                }
            }
            for id in taskIDs {
                guard let replicas = groups[id]?.filter({ $0.deletedAt == nil }),
                      let shown = Self.canonicalReplicas(from: replicas).first else {
                    throw TaskReplicaMutationError.missingReplica(id)
                }
                guard shown.status == .done else { continue }
                if let parentID = shown.parentID {
                    let parents = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == parentID }))
                    if let parent = Self.canonicalReplicas(from: parents).first, parent.deletedAt == nil, parent.statusRaw == doneRaw,
                       !taskIDs.contains(parentID) {
                        throw TaskEditRefusal("Reopen the main task before reopening a subtask.")
                    }
                }
                let target = origin(shown)
                let order = try shown.completedFromOrder
                    ?? nextManualOrder(status: target, parentID: shown.parentID, excluding: id, updatedAt: timestamp)
                let completedAt = shown.completedAt
                // Subtasks finished with it: every copy that still holds that
                // completion reopens to its own recorded state.
                let children = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.parentID == id }))
                let childIDs = Array(Set(children.map(\.id)))
                let childReplicas = childIDs.isEmpty ? [] : try context.fetch(FetchDescriptor<TaskItem>(
                    predicate: #Predicate { childIDs.contains($0.id) }
                ))
                for (_, copies) in Dictionary(grouping: childReplicas.filter { $0.deletedAt == nil }, by: \.id) {
                    guard let child = Self.canonicalReplicas(from: copies).first, child.parentID == id,
                          child.status == .done, child.completedFromRaw != nil,
                          completedAt != nil, child.completedAt == completedAt else { continue }
                    reopenCopies(copies.filter { $0.status == .done && $0.completedAt == completedAt }, shown: child,
                                 order: child.completedFromOrder)
                }
                reopenCopies(replicas, shown: shown, order: order)
                if shown.doneLoggedAt != nil { returning.insert(shown.parentID ?? id) }
            }
            try returnFamiliesFromDoneLog(returning)
        } catch {
            context.rollback()
            try? reloadTasks()
            report(error, owner: owner)
            return false
        }
        guard context.hasChanges else { return true }
        return save(owner: owner, presentationFailure: "Reopened, but the list could not be refreshed")
    }

    /// The editable fields of a task and its subtasks wherever they are
    /// listed (today or the Done log), for an undo step over a family.
    func listedFamilyStates(of id: UUID) -> [TaskEditableState] {
        guard let task = listedTask(withID: id) else { return [] }
        let children = self.task(withID: id) != nil ? subtasks(of: id) : doneLogSubtasks(of: id)
        return [TaskEditableState(task)] + (task.parentID == nil ? children.map(TaskEditableState.init) : [])
    }

    /// Undo of Restore to Now (Astra 4), as one transaction over every
    /// replica and the family: the task's editable state goes back to what
    /// it was (`applyEditableTransition`'s rules: only fields nothing
    /// changed since), and, when it came from the Done log (`loggedAt`),
    /// the family returns there, all in one save. A failed save rolls both
    /// back and the step stays to try again. A family changed since (a
    /// subtask reopened) cannot go back to the log: the task takes its
    /// earlier state and stays in today's list, where the daily cleanup
    /// moves it once the family is finished.
    ///
    /// The same undoes reopening a Done log task with the circle: `after`
    /// and `before` then hold its family.

    /// Undoes a return from the Done log: `logging` maps each main task
    /// that came from the Done log to the time it was logged. One save.
    func undoReturnFromDoneLog(from after: [TaskEditableState], to before: [TaskEditableState], logging: [UUID: Date]) -> UndoOutcome {
        guard prepareTaskEdit() else { return .failed }
        let retainedEdits = RetainedTaskEdits()
        let staged: EditableTransitionStage
        do {
            staged = try stageEditableTransition(from: after, to: before, retaining: retainedEdits)
            if case let .obsolete(message) = staged {
                report(message, owner: nil, retryable: false)
                return .obsolete
            }
            for (taskID, loggedAt) in logging {
                _ = try stageReturnToDoneLog(taskID: taskID, loggedAt: loggedAt, retaining: retainedEdits)
            }
        } catch {
            rollback(retaining: retainedEdits)
            try? reloadTasks()
            report(error.localizedDescription, owner: nil)
            return .failed
        }
        guard context.hasChanges else { return .applied }
        guard save(owner: nil, presentationFailure: "Undone, but the list could not be refreshed", retaining: retainedEdits) else { return .failed }
        return .applied
    }

    /// Completes a main task together with its unfinished subtasks, in one
    /// save (the circle, ⇧Space and the selection bar complete the whole
    /// task; a done task with open subtasks would never leave the list).
    /// A subtask, or a task without subtasks, simply completes. Only the
    /// state fields are written, on every replica.
    @discardableResult
    func completeFamily(taskID: UUID) -> Bool {
        guard prepareTaskEdit(owner: familyOwner(forTaskID: taskID)) else { return false }
        guard let task = task(withID: taskID) else { return false }
        guard task.status != .done else { return true }
        let owner = familyOwner(of: task)
        let retainedEdits = RetainedTaskEdits()
        let changed: Bool
        do {
            changed = try stageCompleteFamily(task, retaining: retainedEdits)
        } catch {
            rollback(retaining: retainedEdits)
            try? reloadTasks()
            report(error, owner: owner)
            return false
        }
        return changed ? save(owner: owner, retaining: retainedEdits) : true
    }

    /// Stages `completeFamily` without saving. The subtasks are resolved
    /// over every physical replica, not only the copy each one shows: a
    /// subtask any copy of which is still open is completed on each open
    /// copy (a done copy keeps its own completion time), so no hidden open
    /// copy is left to block the daily cleanup. Copies that disagree about
    /// which main task a subtask belongs to make the family ambiguous, and
    /// the completion is refused.
    private func stageCompleteFamily(_ task: TaskItem, retaining edits: RetainedTaskEdits? = nil) throws -> Bool {
        guard task.status != .done else { return false }
        guard parent(of: task) == nil else {
            return try stageUpdate(task, status: .done, allowingUnfinishedSubtasks: true, retaining: edits)
        }
        let taskID = task.id
        let linked = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.parentID == taskID }))
        let childIDs = Array(Set(linked.map(\.id)))
        let childReplicas = childIDs.isEmpty ? [] : try context.fetch(FetchDescriptor<TaskItem>(
            predicate: #Predicate { childIDs.contains($0.id) }
        ))
        var openChildren: [UUID: [TaskItem]] = [:]
        for (id, copies) in Dictionary(grouping: childReplicas, by: \.id) {
            let live = copies.filter { $0.deletedAt == nil }
            guard !live.isEmpty else { continue }
            guard Set(live.map(\.parentID)).count == 1 else {
                throw TaskEditRefusal("This task's subtasks disagree about where they belong. Refresh and try again.")
            }
            let open = live.filter { $0.status != .done }
            if !open.isEmpty { openChildren[id] = open }
        }
        // One completion time for the family: reopening the main task
        // reopens exactly the subtasks finished with it (Astra 20).
        let timestamp = now()
        let replicas = try storedTasks(matching: taskID)
        edits?.capture(replicas)
        edits?.capture(childReplicas)
        edits?.capture(task)
        edits?.capture(subtasks(of: task.id))
        WorkspaceLegacyBridge.prepareMutations(openChildren.values.flatMap { $0 }, in: context)
        for (id, copies) in openChildren {
            let shownRow = self.task(withID: id)
            let shown = shownRow.map(TaskContentSnapshot.init)
            for replica in copies {
                let agrees = replica === shownRow || shown.map { TaskContentSnapshot(replica) == $0 } == true
                WorkspaceLegacyBridge.prepareMutation(replica, in: context)
                replica.completedFromRaw = replica.statusRaw
                replica.completedFromOrder = replica.manualOrder
                replica.status = .done
                replica.completedAt = timestamp
                if agrees { replica.updatedAt = max(replica.updatedAt, timestamp) }
            }
        }
        _ = try stageUpdate(task, status: .done, allowingUnfinishedSubtasks: true, at: timestamp, retaining: edits)
        return true
    }

    // MARK: - Round 10: duplicate, and edits on the Done log

    /// Duplicates main tasks (round 10, ⌘D): each copy is an unfinished
    /// task with its own id, the same title, priority, tags and due date,
    /// and a copy of every subtask (each with its own id, unfinished, in
    /// the same order). A copy of a Later task stays in Later, right below
    /// its original; a copy of a task in Now (to do, in progress or done,
    /// the Done log's too) is to do in Now, right below its original when
    /// that is to do, else at the top. Files are not copied: they stay
    /// with the original. All copies are made in one save, or none.
    /// Returns the new main tasks, in the order asked.
    @discardableResult
    func duplicate(taskIDs: [UUID]) -> [TaskItem]? {
        guard prepareTaskEdit() else { return nil }
        let sources = taskIDs.compactMap { listedTask(withID: $0) }
        guard !sources.isEmpty, sources.count == taskIDs.count,
              sources.allSatisfy({ $0.parentID == nil || listedTask(withID: $0.parentID!) == nil }) else {
            report("Only main tasks that are still listed can be duplicated.", owner: nil, retryable: false)
            return nil
        }
        let timestamp = now()
        var created: [TaskItem] = []
        do {
            for source in sources {
                let status: TaskStatus = source.listedStatus == .backlog ? .backlog : .todo
                var order: Int64?
                let group = orderedTasks(for: status).filter { $0.parentID == nil || parent(of: $0) == nil }
                if source.listedStatus == status, tasks.contains(where: { $0.id == source.id }),
                   let index = group.firstIndex(where: { $0.id == source.id }) {
                    var placed = group
                    placed.insert(source, at: index + 1)
                    order = sparseManualOrder(at: index + 1, in: placed)
                }
                if order == nil { order = try nextManualOrder(status: status, updatedAt: timestamp) }
                let copy = TaskItem(title: source.title, status: status, priority: source.priority, createdAt: timestamp,
                                    completedAt: nil, manualOrder: order, parentID: nil)
                copy.tags = source.tags
                copy.dueDay = source.dueDay
                copy.dueTimeMinutes = source.dueTimeMinutes
                copy.listOrderVersion = TaskItem.currentListOrderVersion
                context.insert(copy)
                tasks.append(copy)
                // An unreadable Done-log family fails the whole batch (round 10b).
                let children = try task(withID: source.id) != nil ? subtasks(of: source.id) : readDoneLogSubtasks(of: source.id)
                // Unfinished, in the order the family shows them (done ones
                // were listed last; they keep that place as open ones).
                for (index, child) in children.enumerated() {
                    let item = TaskItem(title: child.title, status: .todo, priority: child.priority, createdAt: timestamp,
                                        completedAt: nil, manualOrder: Int64(children.count - index) * Self.manualOrderStride,
                                        parentID: copy.id)
                    item.tags = child.tags
                    item.dueDay = child.dueDay
                    item.dueTimeMinutes = child.dueTimeMinutes
                    item.listOrderVersion = TaskItem.currentListOrderVersion
                    context.insert(item)
                    tasks.append(item)
                }
                created.append(copy)
            }
        } catch {
            context.rollback()
            try? reloadTasks()
            report(error.localizedDescription, owner: nil)
            return nil
        }
        guard save(owner: nil) else { return nil }
        return created.map { task(withID: $0.id) ?? $0 }
    }

    /// Title, priority, tags or due date on tasks wherever they are
    /// listed, the Done log included (round 10: Done's Edit Title and its
    /// metadata), without touching their state: one context, one save,
    /// every task or none.
    @discardableResult
    func updateListed(
        _ ids: [UUID],
        title: String? = nil,
        priority: TaskPriority? = nil,
        tags: [String]? = nil,
        dueDay: DueDay?? = nil,
        dueTimeMinutes: Int?? = nil,
        addingTag: String? = nil,
        removingTag: String? = nil
    ) -> Bool {
        guard !ids.isEmpty else { return false }
        guard prepareTaskEdit() else { return false }
        let retainedEdits = RetainedTaskEdits()
        var changed = false
        do {
            for id in ids {
                guard let task = listedTask(withID: id) else { throw TaskReplicaMutationError.missingReplica(id) }
                var newTags = tags
                if let addingTag { newTags = AtticTag.normalizedSet((newTags ?? task.tags) + [addingTag]) }
                if let removingTag {
                    newTags = (newTags ?? task.tags).filter { $0.caseInsensitiveCompare(removingTag) != .orderedSame }
                }
                changed = try stageUpdate(task, title: title, priority: priority, tags: newTags, dueDay: dueDay, dueTimeMinutes: dueTimeMinutes,
                                          allowingUnfinishedSubtasks: true, retaining: retainedEdits) || changed
            }
        } catch {
            rollback(retaining: retainedEdits)
            try? reloadTasks()
            report(error.localizedDescription, owner: nil)
            return false
        }
        return changed ? save(owner: nil, retaining: retainedEdits) : true
    }

    /// A subtask one place up or down among its siblings (round 10: the
    /// quick look's ⌘↑ ⌘↓), whatever their states: the quick look lists
    /// them in one order.
    @discardableResult
    func moveSubtask(taskID: UUID, by offset: Int) -> Bool {
        guard prepareTaskEdit(owner: familyOwner(forTaskID: taskID)) else { return false }
        // The family index's instance: the same one `subtasks(of:)` sorts
        // and filters (CU 2a: after a plain-commit rebind, the first row in
        // `tasks` with this id could still read the old state, so a ticked
        // subtask was looked for in the wrong group and the move failed).
        guard let task = task(withID: taskID) ?? tasks.first(where: { $0.id == taskID }),
              let parentID = task.parentID else { return false }
        // Among the siblings in the same state (open ones, or done ones):
        // the family lists open subtasks first.
        var siblings = subtasks(of: parentID).filter { ($0.status == .done) == (task.status == .done) }
        guard let index = siblings.firstIndex(where: { $0.id == taskID }) else { return false }
        let destination = index + offset
        guard siblings.indices.contains(destination) else { return true }
        let owner = familyOwner(of: task)
        siblings.remove(at: index)
        siblings.insert(task, at: destination)
        let timestamp = now()
        let retainedEdits = RetainedTaskEdits()
        do {
            if let order = sparseManualOrder(at: destination, in: siblings) {
                let shown = TaskContentSnapshot(task)
                // Every physical replica is captured for the write gate
                // before it changes, as `assignSpacedManualOrders` does.
                let replicas = try storedTasks(matching: taskID)
                retainedEdits.capture([task] + replicas)
                WorkspaceLegacyBridge.captureBeforeMutations([task] + replicas, in: context)
                WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
                for replica in replicas {
                    let agrees = replica === task || TaskContentSnapshot(replica) == shown
                    replica.manualOrder = order
                    replica.listOrderVersion = TaskItem.currentListOrderVersion
                    if agrees { replica.updatedAt = max(replica.updatedAt, timestamp) }
                }
            } else {
                try assignSpacedManualOrders(to: siblings, updatedAt: timestamp, retaining: retainedEdits)
            }
        } catch {
            rollback(retaining: retainedEdits)
            refresh()
            report(error.localizedDescription, owner: owner)
            return false
        }
        return save(owner: owner, retaining: retainedEdits)
    }

    // MARK: - Control audit item 5: Move to Task… and Make Standalone Task

    /// Where a subtask can go: every unfinished main task listed in Now and
    /// Later, except its own (in list order: Now's, then Later's). A main
    /// task that is itself a stray link (shown as a root) is left out.
    func moveTargets(forSubtask id: UUID) -> [TaskItem] {
        guard let task = task(withID: id), let parentID = task.parentID, parent(of: task) != nil else { return [] }
        return [TaskStatus.inProgress, .todo, .backlog].flatMap { status in
            orderedTasks(for: status).filter { $0.parentID == nil && $0.id != parentID && $0.id != id }
        }
    }

    /// The tasks `reparentSubtask(_:to:)` may write, read before it runs so
    /// an undo step can record them: the subtask, and the group it joins
    /// (its new family, or the main tasks of the state it takes), whose
    /// orders a placement can re-space.
    func reparentScope(of id: UUID, to newParentID: UUID?) -> [UUID] {
        guard let task = task(withID: id), let parent = parent(of: task) else { return [id] }
        if let newParentID {
            return [id] + subtasks(of: newParentID).map(\.id)
        }
        let status = Self.standaloneStatus(of: task, parent: parent)
        return [id] + orderedTasks(for: status).filter { $0.parentID == nil || self.parent(of: $0) == nil }.map(\.id)
    }

    /// The state a subtask has once it is a task of its own: where it
    /// lists, except that an open undated subtask of a Later task stays in
    /// Later with it (Later is the backlog: a dated one lists in Now).
    private static func standaloneStatus(of task: TaskItem, parent: TaskItem) -> TaskStatus {
        let own = task.listedStatus
        return own != .done && task.dueDayRaw == nil && parent.listedStatus == .backlog ? .backlog : own
    }

    /// Moves a subtask to another main task (`newParentID`), or makes it a
    /// main task of its own (nil), in one save on every replica (control
    /// audit item 5). It keeps its id, title, state, priority, tags, date
    /// and its own files; the files attached to its old main task stay
    /// there. Moved, it goes to the end of its new family's open (or done)
    /// subtasks. Made standalone, it goes right below its old main task
    /// when they share a state group, else to the top of its group; an open
    /// subtask of a Later task stays in Later.
    ///
    /// Refused (nothing written, not retryable): a task that is not a
    /// subtask, a destination that is not an unfinished main task, a task
    /// that has subtasks of its own (one level), or copies that disagree
    /// about where the subtask belongs.
    @discardableResult
    func reparentSubtask(_ id: UUID, to newParentID: UUID?) -> Bool {
        guard prepareTaskEdit(owner: task(withID: id)?.parentID) else { return false }
        guard let task = tasks.first(where: { $0.id == id }), let oldParentID = task.parentID,
              let oldParent = parent(of: task) else {
            report("Only a subtask can move to another task or become a task of its own.", owner: nil, retryable: false)
            return false
        }
        if newParentID == oldParentID { return true }
        let owner = oldParentID
        let timestamp = now()
        // A refusal is decided before anything is written: only a failure
        // after the first write needs the list reloaded.
        let retainedEdits = RetainedTaskEdits()
        var wrote = false
        do {
            WorkspaceLegacyBridge.captureBeforeMutation(task, in: context)
            let replicas = try storedTasks(matching: id)
            retainedEdits.capture(replicas)
            retainedEdits.capture(task)
            WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
            guard Set(replicas.map(\.parentID)).count == 1 else {
                throw TaskEditRefusal("This subtask’s copies disagree about where it belongs. Refresh and try again.")
            }
            // Which copies agree with the shown one is decided here, before
            // anything is written: a re-spacing below rewrites this subtask's
            // order on every copy, which would make a stale copy look like it
            // agreed.
            let shown = TaskContentSnapshot(task)
            let agreeing = Set(replicas.filter { $0 === task || TaskContentSnapshot($0) == shown }.map(\.persistentModelID))
            var status = task.status
            var order: Int64?
            if let newParentID {
                // The destination must be an unfinished main task on every
                // copy, whatever state the subtask is in.
                guard try canHoldSubtask(id, under: newParentID, isOpen: true) else {
                    throw TaskEditRefusal("A subtask can only move to an unfinished main task.")
                }
                let group = subtasks(of: newParentID).filter { ($0.status == .done) == (task.status == .done) }
                let placed = group + [task]
                order = sparseManualOrder(at: placed.count - 1, in: placed)
                if order == nil {
                    wrote = true
                    try assignSpacedManualOrders(to: placed, updatedAt: timestamp, retaining: retainedEdits)
                    order = Self.manualOrderStride
                }
            } else {
                status = Self.standaloneStatus(of: task, parent: oldParent)
                // A promotion that changes the state (an open subtask of a
                // Later task stays in Later) writes it on every copy, so the
                // copies must agree about it first. One that keeps the state
                // writes placement only.
                if status != task.status {
                    let shownCompletion = Self.completionKey(task)
                    guard replicas.allSatisfy({ Self.completionKey($0) == shownCompletion }) else {
                        throw TaskEditRefusal("This subtask’s copies disagree about whether it is finished. Refresh and try again.")
                    }
                }
                let group = orderedTasks(for: status).filter { $0.parentID == nil || parent(of: $0) == nil }
                if oldParent.listedStatus == status, let index = group.firstIndex(where: { $0.id == oldParentID }) {
                    var placed = group
                    placed.insert(task, at: index + 1)
                    order = sparseManualOrder(at: index + 1, in: placed)
                    if order == nil {
                        // The gap below the old main task is used up: re-space
                        // the group around the insertion point rather than
                        // dropping the task at the top of it.
                        wrote = true
                        try assignSpacedManualOrders(to: placed, updatedAt: timestamp, retaining: retainedEdits)
                        order = Int64(placed.count - (index + 1)) * Self.manualOrderStride
                    }
                }
                if order == nil {
                    wrote = true
                    order = try nextManualOrder(status: status, excluding: id, updatedAt: timestamp, retaining: retainedEdits)
                }
            }
            wrote = true
            // Decided once, before any copy is written: the shown copy is one
            // of the replicas, so reading `task.status` inside the loop would
            // change its answer for the copies after it.
            let changesStatus = status != task.status
            // Parent and placement only: a copy's own state (completion,
            // title, tags…) is never written by a move. A field that already
            // holds its value is left alone.
            for replica in replicas {
                if replica.parentID != newParentID { replica.parentID = newParentID }
                if changesStatus, replica.status != status { replica.status = status }
                if replica.manualOrder != order { replica.manualOrder = order }
                if replica.listOrderVersion != TaskItem.currentListOrderVersion {
                    replica.listOrderVersion = TaskItem.currentListOrderVersion
                }
                if agreeing.contains(replica.persistentModelID) { replica.updatedAt = max(replica.updatedAt, timestamp) }
            }
        } catch {
            rollback(retaining: retainedEdits)
            if wrote { try? reloadTasks() }
            report(error, owner: owner)
            return false
        }
        return save(owner: owner, retaining: retainedEdits)
    }

    /// A task's state of completion, as one comparable value.
    private struct CompletionKey: Equatable {
        let statusRaw: String
        let completedAt: Date?
        let fromRaw: String?
        let fromOrder: Int64?
    }

    private static func completionKey(_ task: TaskItem) -> CompletionKey {
        CompletionKey(statusRaw: task.statusRaw, completedAt: task.completedAt,
                      fromRaw: task.completedFromRaw, fromOrder: task.completedFromOrder)
    }

    private static func completionKey(_ state: TaskEditableState) -> CompletionKey {
        CompletionKey(statusRaw: state.statusRaw, completedAt: state.completedAt,
                      fromRaw: state.completedFromRaw, fromOrder: state.completedFromOrder)
    }

    /// Whether `parentID` can hold `childID` as a subtask: a different task,
    /// live on every copy (not in Recently Deleted or the Done log), a main
    /// task, unfinished on every copy while the subtask is open; and the
    /// child has no subtasks of its own, so the hierarchy stays one level
    /// deep.
    private func canHoldSubtask(_ childID: UUID, under parentID: UUID, isOpen: Bool) throws -> Bool {
        guard parentID != childID, let shownParent = task(withID: parentID), shownParent.parentID == nil else { return false }
        let doneRaw = TaskStatus.done.rawValue
        let parents = try context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == parentID }))
        guard !parents.isEmpty, parents.allSatisfy({ $0.parentID == nil && $0.deletedAt == nil && $0.doneLoggedAt == nil }),
              !isOpen || parents.allSatisfy({ $0.statusRaw != doneRaw }) else { return false }
        var children = FetchDescriptor<TaskItem>(predicate: #Predicate { $0.parentID == childID && $0.deletedAt == nil })
        children.fetchLimit = 1
        return try context.fetch(children).isEmpty
    }

    func orderedTasks(for status: TaskStatus) -> [TaskItem] {
        return tasks
            .filter { $0.listedStatus == status }
            .map(SectionSortKey.init)
            .sorted(by: SectionSortKey.comesBefore)
            .map(\.task)
    }

    /// Invalid/orphaned imported links remain visible as roots; never hide data.
    func parent(of task: TaskItem) -> TaskItem? {
        guard let parentID = task.parentID, parentID != task.id,
              let parent = familyIndex.byID[parentID], parent.parentID == nil else { return nil }
        return parent
    }

    /// The family's children in display order — unfinished first, then
    /// manual order, then creation. O(1) per call between mutations.
    func subtasks(of parentID: UUID) -> [TaskItem] {
        familyIndex.children(of: parentID)
    }

    /// Whether the family has any child, without materializing the list.
    func hasSubtasks(_ parentID: UUID) -> Bool {
        familyIndex.hasChildren(parentID)
    }

    private var doneTodayCache: (revision: UInt64, tasks: [TaskItem])?
    #if DEBUG
    private var modelSnapshotRootKeyBuilds = 0
    /// Roots read to build scope snapshots, on models or on records.
    var snapshotRootKeyBuilds: Int { modelSnapshotRootKeyBuilds + recordIndex.snapshotRootsRead }

    func resetSnapshotRootKeyBuilds() { modelSnapshotRootKeyBuilds = 0; recordIndex.resetSnapshotRootsRead() }
    #endif

    /// Done needs only its unlogged finished roots. Building every Now/Later
    /// section and sort key for this slice dominated the first cold query.
    /// Preserve exactly the snapshot's root validation and section ordering.
    func doneTodayTasks() -> [TaskItem] {
        if let doneTodayCache, doneTodayCache.revision == taskDataRevision { return doneTodayCache.tasks }
        let done = tasks.filter { $0.statusRaw == TaskStatus.done.rawValue && parent(of: $0) == nil }
            .map(SectionSortKey.init).sorted(by: SectionSortKey.comesBefore).map(\.task)
        doneTodayCache = (taskDataRevision, done)
        return done
    }

    /// Cross-tab Find counts do not need another page's ordering. Use the
    /// same canonical roots and listed statuses as its snapshot, without
    /// hydrating sort keys or sorting a page the person has not opened.
    func openItemSearchCount(for scope: TaskScope, matching query: String, tags: TagPicks) -> Int {
        let statuses = scope.countedStatuses
        return familyIndex.roots.reduce(into: 0) { count, task in
            guard statuses.contains(task.listedStatus),
                  tags.isEmpty || tags.matches(task.tags),
                  matchesItemSearch(task, query: query) else { return }
            count += 1
        }
    }

    /// Memoized per revision: SwiftUI evaluates view bodies far more often
    /// than tasks change, so repeated calls between edits are O(1). Every
    /// mutation path goes through save()/reloadTasks(), which bump `revision`.
    func snapshot(for scope: TaskScope) -> TaskScopeSnapshot {
        if let cached = snapshotCache[scope], cached.revision == taskDataRevision {
            return cached.snapshot
        }

        #if DEBUG
        modelScopeSnapshotBuilds += 1
        #endif

        // The index already classified roots, so sections read only root
        // keys; each section then sorts its own slice.
        var keysByStatus: [String: [SectionSortKey]] = [:]
        for task in familyIndex.roots {
            #if DEBUG
            modelSnapshotRootKeyBuilds += 1
            #endif
            let key = SectionSortKey(task)
            keysByStatus[key.statusRaw, default: []].append(key)
        }
        let sections = scope.statuses.compactMap { status -> TaskSectionSnapshot? in
            guard let keys = keysByStatus[status.rawValue], !keys.isEmpty else { return nil }
            return TaskSectionSnapshot(status: status, tasks: keys.sorted(by: SectionSortKey.comesBefore).map(\.task))
        }
        let activeStatuses = Set(scope.countedStatuses)
        let snapshot = TaskScopeSnapshot(
            sections: sections,
            visibleCount: sections.reduce(0) { $0 + $1.tasks.count },
            activeCount: sections.reduce(0) { count, section in
                count + (activeStatuses.contains(section.status) ? section.tasks.count : 0)
            }
        )
        snapshotCache[scope] = (taskDataRevision, snapshot)
        return snapshot
    }

    /// Rebinding a confirmed, unchanged family membership only changes the
    /// touched root's section slot. Keep warmed scopes and their original
    /// durable ordering without sorting every unrelated root on each edit.
    private func rebindScopeSnapshots(_ winners: [TaskItem], using index: FamilyIndex) {
        let roots = winners.filter { index.isRoot($0.id) }
        let changed = Set(roots.map(\.id))
        for scope in TaskScope.allCases {
            guard let cached = snapshotCache[scope], cached.revision == taskDataRevision else { continue }
            guard !changed.isEmpty else {
                snapshotCache[scope] = (taskDataRevision &+ 1, cached.snapshot)
                continue
            }
            var byStatus = Dictionary(uniqueKeysWithValues: cached.snapshot.sections.map { ($0.status, $0.tasks) })
            for status in scope.statuses {
                byStatus[status]?.removeAll { changed.contains($0.id) }
            }
            for root in roots where scope.statuses.contains(root.listedStatus) {
                let key = SectionSortKey(root)
                var group = byStatus[root.listedStatus] ?? []
                var lower = 0, upper = group.count
                while lower < upper {
                    let middle = (lower + upper) / 2
                    if SectionSortKey.comesBefore(key, SectionSortKey(group[middle])) {
                        upper = middle
                    } else {
                        lower = middle + 1
                    }
                }
                group.insert(root, at: lower)
                byStatus[root.listedStatus] = group
            }
            let sections = scope.statuses.compactMap { status -> TaskSectionSnapshot? in
                guard let rows = byStatus[status], !rows.isEmpty else { return nil }
                return TaskSectionSnapshot(status: status, tasks: rows)
            }
            let active = Set(scope.countedStatuses)
            let snapshot = TaskScopeSnapshot(
                sections: sections,
                visibleCount: sections.reduce(0) { $0 + $1.tasks.count },
                activeCount: sections.reduce(0) { $0 + (active.contains($1.status) ? $1.tasks.count : 0) }
            )
            snapshotCache[scope] = (taskDataRevision &+ 1, snapshot)
        }
    }

    /// Drop onto another row: same section reorders, a different section
    /// adopts that section's status (placing the task near the target row
    /// when their priorities allow it).
    @discardableResult
    func drop(taskID: UUID, onto targetID: UUID, allowingUnfinishedSubtasks: Bool = false) -> Bool {
        guard taskID != targetID,
              let task = tasks.first(where: { $0.id == taskID }),
              let target = tasks.first(where: { $0.id == targetID }) else {
            return false
        }

        guard task.parentID == target.parentID else { return false }

        if task.status == target.status {
            return reorder(taskID: taskID, relativeTo: targetID)
        }

        guard setStatus(target.status, for: task, allowingUnfinishedSubtasks: allowingUnfinishedSubtasks) else { return false }
        if task.priority == target.priority {
            reorder(taskID: taskID, relativeTo: targetID)
        }
        return true
    }

    /// Drop onto a section's own area (header, gaps, empty placeholder).
    @discardableResult
    func drop(taskID: UUID, into status: TaskStatus, allowingUnfinishedSubtasks: Bool = false) -> Bool {
        guard let task = tasks.first(where: { $0.id == taskID }),
              task.status != status else {
            return false
        }
        return setStatus(status, for: task, allowingUnfinishedSubtasks: allowingUnfinishedSubtasks)
    }

    /// Moves a task into the place `targetID` holds in their group (the
    /// same parent and state): moving down lands it just after the target,
    /// moving up just before it. ⌘↑ ⌘↓ and drag reorders use this.
    @discardableResult
    func reorder(taskID: UUID, relativeTo targetID: UUID) -> Bool {
        guard taskID != targetID,
              let task = tasks.first(where: { $0.id == taskID }),
              let target = tasks.first(where: { $0.id == targetID }),
              task.parentID == target.parentID,
              task.status == target.status else {
            return false
        }
        let group = orderGroup(of: task)
        guard let targetIndex = group.firstIndex(where: { $0.id == targetID }) else { return false }
        return move(taskID: taskID, toIndex: targetIndex)
    }

    /// The rows sharing `task`'s manual order: its siblings under the same
    /// parent in the same state, in display order.
    func orderGroup(of task: TaskItem) -> [TaskItem] {
        (task.parentID.flatMap { parent(of: task) != nil ? subtasks(of: $0) : nil } ?? orderedTasks(for: task.listedStatus))
            .filter { $0.parentID == task.parentID && $0.listedStatus == task.listedStatus }
    }

    /// Moves a task to `index` within its group (see `orderGroup(of:)`),
    /// clamped to the group. Only the moved task's order changes, unless
    /// the orders around it are too close, when the group is re-spaced once.
    /// Every replica takes the new order; only copies that agreed with the
    /// shown one take the new time.
    @discardableResult
    func move(taskID: UUID, toIndex index: Int) -> Bool {
        guard prepareTaskEdit(owner: familyOwner(forTaskID: taskID)) else { return false }
        guard let task = tasks.first(where: { $0.id == taskID }) else { return false }
        let owner = familyOwner(of: task)
        var group = orderGroup(of: task)
        guard let sourceIndex = group.firstIndex(where: { $0.id == taskID }) else { return false }
        let destinationIndex = min(max(index, 0), group.count - 1)
        guard destinationIndex != sourceIndex else { return true }
        let movedTask = group.remove(at: sourceIndex)
        group.insert(movedTask, at: destinationIndex)

        let timestamp = now()
        let retainedEdits = RetainedTaskEdits()
        retainedEdits.capture(task)
        do {
            try stageOrder(of: task, at: destinationIndex, in: group, updatedAt: timestamp,
                           retaining: retainedEdits)
        } catch {
            rollback(retaining: retainedEdits)
            // refresh() clears the notice on success, so the reorder failure
            // is reported after it, with the surface the row belongs to.
            refresh()
            report(error.localizedDescription, owner: owner)
            return false
        }
        return save(owner: owner, retaining: retainedEdits)
    }

    /// Writes `task`'s new place, `index` in `group` (already in its new
    /// order). Only the moved task's order changes, unless the orders
    /// around it are too close, when the group is re-spaced once.
    private func stageOrder(of task: TaskItem, at index: Int, in group: [TaskItem], updatedAt timestamp: Date,
                            retaining edits: RetainedTaskEdits? = nil) throws {
        if let sparseOrder = sparseManualOrder(at: index, in: group) {
            let replicas = try storedTasks(matching: task.id)
            edits?.capture(replicas)
            let shown = TaskContentSnapshot(task)
            WorkspaceLegacyBridge.prepareMutations(replicas, in: context)
            for replica in replicas {
                let agrees = replica === task || TaskContentSnapshot(replica) == shown
                replica.manualOrder = sparseOrder
                replica.listOrderVersion = TaskItem.currentListOrderVersion
                if agrees { replica.updatedAt = max(replica.updatedAt, timestamp) }
            }
        } else {
            // Legacy stores can have missing or tightly packed values. Pay the
            // O(n) rebalance once, then normal reorders only dirty the moved row.
            try assignSpacedManualOrders(to: group, updatedAt: timestamp, retaining: edits)
        }
    }

    /// A row dragged into another day on Now (Adaptive picks, 2026-11-01):
    /// its date set as the date card sets it (`stageUpdate`, so its time
    /// stays, and goes with the date when the date is cleared), and its
    /// place in its order group just before `beforeID`, or just after
    /// `afterID` (neither: its place is kept), in one save: both change or
    /// neither does.
    @discardableResult
    func moveTask(_ taskID: UUID, toDueDay dueDay: DueDay?, before beforeID: UUID?, after afterID: UUID?) -> Bool {
        guard prepareTaskEdit() else { return false }
        guard let task = task(withID: taskID) else { return false }
        let owner = familyOwner(of: task)
        let retainedEdits = RetainedTaskEdits()
        var changed = false
        do {
            changed = try stageUpdate(task, dueDay: .some(dueDay), allowingUnfinishedSubtasks: true, retaining: retainedEdits)
            var group = orderGroup(of: task)
            if let source = group.firstIndex(where: { $0.id == taskID }) {
                let moved = group.remove(at: source)
                var destination = source
                if let beforeID, let index = group.firstIndex(where: { $0.id == beforeID }) {
                    destination = index
                } else if let afterID, let index = group.firstIndex(where: { $0.id == afterID }) {
                    destination = index + 1
                }
                destination = min(destination, group.count)
                group.insert(moved, at: destination)
                if destination != source {
                    try stageOrder(of: task, at: destination, in: group, updatedAt: now(), retaining: retainedEdits)
                    changed = true
                }
            }
        } catch {
            rollback(retaining: retainedEdits)
            try? reloadTasks()
            report(error.localizedDescription, owner: owner)
            return false
        }
        return changed ? save(owner: owner, retaining: retainedEdits) : true
    }

    /// Set by `save` when the save presented itself from one successful fresh
    /// read of every task row (a journaled commit's reload). A failed read, a
    /// recovery retry or an incremental publish leaves it false.
    private var savePresentedFromFreshRead = false

    /// This store, when its last save already presented from a fresh read;
    /// passed to `WorkspaceItemLifecycle.didCommit` so it is not read twice.
    var freshAfterSave: TaskStore? { savePresentedFromFreshRead ? self : nil }

    func refresh() {
        defer { tagInventoryRefreshed() }
        do {
            try reloadTasks()
            errorNotice = nil
        } catch {
            taskEditNeedsReload = true
            report(error.localizedDescription, owner: nil)
        }
    }

    /// `owner` is the surface a failed save belongs to, decided by the
    /// operation that asked for it; a success clears any notice outright.
    @discardableResult
    private func save(owner: UUID? = nil, presentationFailure: String = "Saved, but presentation is still updating",
                      retaining edits: RetainedTaskEdits? = nil) -> Bool {
        // A failed refresh left `tasks` unconfirmed. The edit is already staged
        // in this context (a reload would abandon it), so save it as before
        // and publish through a full reload instead of an incremental commit.
        let listNeedsReload = taskEditNeedsReload
        savePresentedFromFreshRead = false
        tagInventoryWillSave(context)
        do {
            let removedRows = context.deletedModelsArray.contains { $0 is TaskItem }
            let candidateIDs = try WorkspaceLegacyBridge.coordinator(for: container).taskReferenceIDs(
                (context.insertedModelsArray + context.changedModelsArray).compactMap { $0 as? TaskItem })
            #if ATTIC_OPERATION_CRASH_TESTS
            let writeStart = ContinuousClock.now
            #endif
            let changedIDs = Set((context.insertedModelsArray + context.changedModelsArray + context.deletedModelsArray)
                .compactMap { ($0 as? TaskItem)?.id })
            IdleLatencyTrace.count("task_save_changed_ids", changedIDs.count)
            let deleted = Set(context.deletedModelsArray.map(\.persistentModelID))
            #if os(macOS)
            try IdleLatencyTrace.span("task_save_durable") {
                try PerformanceSignposts.storeSave { try Self.persistStoreContext(context, using: persist, history: commandLibrary != nil) }
            }
            #else
            try IdleLatencyTrace.span("task_save_durable") {
                try Self.persistStoreContext(context, using: persist, history: commandLibrary != nil)
            }
            #endif
            taskImageFiles.files.finishCandidates(candidateIDs)
            #if ATTIC_OPERATION_CRASH_TESTS
            onSaveTiming?("writer", writeStart.duration(to: .now))
            let presentationStart = ContinuousClock.now
            #endif
            var presentationReadFailed = false
            var presentationReloaded = false
            var publishedWinners: [TaskItem]?
            if try !listNeedsReload && WorkspaceLegacyBridge.wasPlainCommit(in: context) {
                do {
                    publishedWinners = try IdleLatencyTrace.span("task_save_publish") {
                        try publishPlainCommit(changedIDs, removedRows: removedRows, deleted: deleted)
                    }
                    presentationReloaded = publishedWinners == nil
                    errorNotice = nil
                } catch {
                    // Durability already succeeded. A presentation read must
                    // not turn that save into a rollback or a reported refusal.
                    familyIndexCache = nil
                    presentationReadFailed = true
                    report("\(presentationFailure): \(error.localizedDescription)", owner: owner)
                }
            } else {
                do { try reloadTasks(); presentationReloaded = true; errorNotice = nil }
                catch {
                    // The journaled writer committed in a different context.
                    // A failed fresh read cannot turn its staging context into
                    // an authoritative, narrowly changed presentation.
                    familyIndexCache = nil
                    presentationReadFailed = true
                    report("\(presentationFailure): \(error.localizedDescription)", owner: owner)
                }
            }
            #if ATTIC_OPERATION_CRASH_TESTS
            onSaveTiming?("presentation", presentationStart.duration(to: .now))
            #endif
            // Publish the revision only after the index sees the durable
            // change. Undo/Redo use the same save path; failed saves rebuild
            // from the rolled-back context below. The changed rows are read
            // after the save is durable (review P3): a failed read must
            // never roll back a save that succeeded; it rebuilds the index
            // from a fresh read instead.
            var indexReadFailed = false
            // A full reload already indexed every canonical replica. Incremental
            // publication has the same confirmed winners available for search.
            if !changedIDs.isEmpty && !presentationReloaded && !presentationReadFailed {
                let ids = Array(changedIDs)
                do {
                    // The plain writer already confirmed every physical
                    // replica synchronously. Reuse those saved instances;
                    // incomplete or invalidated families still use SQL.
                    let changedRows: [TaskItem]
                    #if os(macOS)
                    if let publishedWinners {
                        changedRows = publishedWinners
                    } else if let confirmed = WorkspaceLegacyBridge.confirmedTaskReplicas(changedIDs, in: context) {
                        changedRows = confirmed
                    } else {
                        changedRows = try context.fetch(
                            FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) }))
                    }
                    #else
                    changedRows = try context.fetch(
                        FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) }))
                    #endif
                    let changedWinners = Self.canonicalReplicas(from: changedRows.filter { !deleted.contains($0.persistentModelID) })
                    indexItemTasks(changedWinners, replacing: changedIDs)
                    let changedEntries = changedWinners
                        .filter { $0.doneLoggedAt != nil && $0.deletedAt == nil && $0.parentID == nil }
                        .map(DoneSearchEntry.init)
                    updateDoneSearch(changedEntries, replacing: changedIDs)
                } catch {
                    indexReadFailed = true
                }
            }
            // The tag inventory publishes after the Done index has the saved
            // rows, so chips and Done search never disagree in one update.
            tagInventoryDidSave()
            if indexReadFailed || presentationReadFailed {
                // The fallback reload itself publishes the complete recovered
                // state. Do not notify subscribers of an unconfirmed change.
                taskEditNeedsReload = true
                refresh()
            } else if presentationReloaded {
                // A fact for the lifecycle commit that follows: this save's
                // own fresh read of every row succeeded and is presented.
                savePresentedFromFreshRead = true
            } else {
                // reloadTasks already published one coherent revision when it
                // was required. Plain commits publish here, exactly once.
                revisionChangedTaskIDs = changedIDs
                publishRevision(taskData: true)
            }
            #if !ATTIC_LOCAL_ONLY
            cloudSyncProtection.noteLocalSave()
            reconcileProtectedCloudSyncActivity(for: .exportData)
            #endif
            return true
        } catch {
            let saveError = error is WorkspaceLegacyBridge.CommitHeld
                ? "The save outcome is still being checked. This item is held."
                : error.localizedDescription
            rollback(retaining: edits)
            tagInventoryNeedsRebuild()
            do {
                try reloadTasks()
                report(saveError, owner: owner)
            } catch {
                taskEditNeedsReload = true
                report("\(saveError) · Reload failed: \(error.localizedDescription)", owner: owner)
            }
            return false
        }
    }

    #if DEBUG
    /// Test seam for a failed presentation refresh after a durable save.
    var listRefreshFailures = 0
    /// What the last spent context replaced at the staging entry still held that was not durable (build condition
    /// 5). Empty: replacing it discarded nothing.
    private(set) var lastSpentContextUnsaved: [String]?
    private(set) var fullTaskReloadCount = 0

    func resetFullTaskReloadCount() { fullTaskReloadCount = 0 }

    /// Full family-index rebuilds (the O(n) branch of `familyIndex`).
    private var modelFamilyIndexRebuilds = 0
    private var modelFamilyIndexRowsBuilt = 0
    /// Whole family structures built, the model index's and the records' alike.
    var familyIndexRebuilds: Int { modelFamilyIndexRebuilds + recordIndex.structureBuilds }
    /// Task rows those rebuilds read: each one reads every visible task.
    var familyIndexRowsBuilt: Int { modelFamilyIndexRowsBuilt + recordIndex.structureRowsBuilt }

    func resetFamilyIndexRebuilds() { modelFamilyIndexRebuilds = 0; recordIndex.resetStructureBuilds() }
    #endif

    /// Plain saves can materialize a different instance of a physical row.
    /// Publish the complete confirmed logical family to BOTH list and index,
    /// choosing the presentation winner again (never deduplicating mutations).
    /// Stable families replace changed slots. Membership changes update the
    /// visible list from confirmed winners, without reading the Done archive.
    ///
    /// The records come up first, from the same winners, before `tasks` moves (its own send
    /// goes out as it is set): whoever is told of this save reads records that already hold it.
    private func publishPlainCommit(_ changedIDs: Set<UUID>, removedRows: Bool,
                                    deleted: Set<PersistentIdentifier>) throws -> [TaskItem]? {
        #if DEBUG
        if listRefreshFailures > 0 {
            listRefreshFailures -= 1
            throw NSError(domain: "TaskStoreTestRefresh", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Injected presentation read failure"])
        }
        #endif
        let ids = Array(changedIDs)
        let confirmed = try WorkspaceLegacyBridge.confirmedTaskReplicas(changedIDs, in: context)
            ?? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) }))
        let winners = Self.canonicalReplicas(from: confirmed)
        // What the search index is given below in `save`: the winners among the rows that stay.
        let recordWinners = deleted.isEmpty ? winners
            : Self.canonicalReplicas(from: confirmed.filter { !deleted.contains($0.persistentModelID) })
        let index = familyIndex
        if !removedRows, Set(winners.map(\.id)) == changedIDs,
           winners.allSatisfy({ $0.deletedAt == nil && $0.doneLoggedAt == nil }),
           index.canRebind(winners) {
            // A task made in this save is already at the end of `tasks`: its id joins the
            // records' order in the same place.
            let made = winners.map(\.id).filter { recordIndex.record(withID: $0) == nil }
            recordIndex.apply(changed: changedIDs, winners: recordWinners)
            if !made.isEmpty {
                recordIndex.appendOrder(made.count == 1 ? made
                    : made.sorted { (index.positions[$0] ?? .max) < (index.positions[$1] ?? .max) })
            }
            for row in winners {
                if let position = index.positions[row.id], tasks[position] !== row {
                    tasks[position] = row
                }
            }
            // The cache stays at the current revision: `@Published` sinks run in
            // willSet and read this index before `revision` advances; the bump
            // in save() then moves the cache with it.
            index.rebind(winners, revision: revision)
            rebindScopeSnapshots(winners, using: index)
            familyIndexCache = index
            return winners
        }

        // Every changed logical ID was resolved over its complete physical
        // family. Keep untouched slots in their original order, replace
        // survivors in place, drop deleted/logged winners and append newly
        // live IDs. Sorting still follows their durable manual order keys.
        let visibleWinners = Dictionary(uniqueKeysWithValues: winners
            .filter { $0.deletedAt == nil && $0.doneLoggedAt == nil }
            .map { ($0.id, $0) })
        var remaining = Set(visibleWinners.keys)
        var next: [TaskItem] = []
        next.reserveCapacity(tasks.count + remaining.count)
        var membershipChanged = false
        // The shown order by id, for the records: read here, where each row's id is read anyway.
        var nextIDs: [UUID] = []
        nextIDs.reserveCapacity(tasks.count + remaining.count)
        for row in tasks {
            let id = row.id
            guard changedIDs.contains(id) else { next.append(row); nextIDs.append(id); continue }
            if let winner = visibleWinners[id] {
                next.append(winner)
                nextIDs.append(id)
                remaining.remove(id)
            } else {
                membershipChanged = true
            }
        }
        for row in winners {
            let id = row.id
            guard remaining.remove(id) != nil else { continue }
            next.append(row)
            nextIDs.append(id)
            membershipChanged = true
        }
        recordIndex.apply(changed: changedIDs, winners: recordWinners)
        recordIndex.setOrder(nextIDs)
        if membershipChanged || !next.elementsEqual(tasks, by: { $0 === $1 }) {
            tasks = next
        }
        // A reparent can change root validity even when every instance and
        // visible slot is unchanged; invalidate the family classification.
        familyIndexCache = nil
        return winners
    }

    /// How long the last full reload spent bringing the records up, and how many it built: the
    /// one pass a reload adds for them (content-scale Tasks PR; read by the measuring rigs).
    private(set) var lastReloadRecordPass: (duration: Duration, records: Int)?

    private func reloadTasks(using initialContext: ModelContext? = nil) throws {
        try IdleLatencyTrace.span("task_reload") {
            try reloadTasksMeasured(using: initialContext)
        }
    }

    private func reloadTasksMeasured(using initialContext: ModelContext?) throws {
        IdleLatencyTrace.count("task_reload_count", 1)
        #if DEBUG
        fullTaskReloadCount += 1
        #endif
        var reloaded: [TaskItem]?
        defer { if let reloaded { tagInventoryDidReload(reloaded) } else { tagInventoryNeedsRebuild() } }
        #if DEBUG
        if listRefreshFailures > 0 {
            listRefreshFailures -= 1
            throw NSError(domain: "TaskStoreTestRefresh", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Injected list refresh failure"])
        }
        #endif
        let refreshedContext = initialContext ?? Self.makeStoreContext(container)
        let fetched = try refreshedContext.fetch(WholeTableRead.all(TaskItem.self))
        try WorkspaceLegacyBridge.establishScopeBaseline(refreshedContext, roots: fetched, entities: [.task])
        reloaded = fetched
        let unique = Self.canonicalReplicas(from: fetched)
        context = refreshedContext
        taskEditNeedsReload = false
        // Deduplicate first, then hide: the replica presentation would show
        // decides whether the logical task is in Recently Deleted or the Done
        // log, exactly as it decides every other field.
        let winners = unique
        indexDoneSearch(winners)
        let shown = winners.filter {
            $0.deletedAt == nil && $0.doneLoggedAt == nil
        }
        // One pass, here in the store: every listed task's record, before `tasks` moves and
        // anyone is told.
        let recordsStart = ContinuousClock.now
        recordIndex.reset(shown: shown, logged: winners.filter { $0.deletedAt == nil && $0.doneLoggedAt != nil })
        lastReloadRecordPass = (recordsStart.duration(to: .now), recordIndex.shown.count + recordIndex.logged.count)
        tasks = shown
        revisionChangedTaskIDs = nil
        publishRevision(taskData: true)
    }

    /// CloudKit can't enforce a unique UUID attribute. If a malformed import
    /// ever produces duplicates, expose one app-level record. Never delete
    /// duplicates during refresh: device clocks aren't an ownership signal,
    /// and a cleanup save could destroy the valid peer copy across CloudKit.
    private func visibleUniqueTasks(from fetched: [TaskItem]) -> [TaskItem] {
        Self.canonicalReplicas(from: fetched)
    }

    /// The one replica per id that presentation shows (newest `updatedAt`,
    /// then a deterministic tie-break), in fetch order. Every question about
    /// a logical task — shown, in the Done log, in Recently Deleted, tagged —
    /// is answered from this replica, after all of the id's replicas were
    /// read: filtering rows first would let an older copy answer for a newer
    /// one.
    nonisolated static func canonicalReplicas(from fetched: [TaskItem]) -> [TaskItem] {
        var newestByID: [UUID: TaskItem] = [:]

        for task in fetched {
            guard let existing = newestByID[task.id] else {
                newestByID[task.id] = task
                continue
            }

            if task.updatedAt > existing.updatedAt {
                newestByID[task.id] = task
            } else if task.updatedAt == existing.updatedAt,
                      tieBreakKey(for: task) > tieBreakKey(for: existing) {
                newestByID[task.id] = task
            }
        }

        return fetched.filter { task in
            newestByID[task.id] === task
        }
    }

    private func storedTasks(matching id: UUID) throws -> [TaskItem] {
        let groups = try storedTaskGroups(matching: [id])
        guard let replicas = groups[id], !replicas.isEmpty else {
            throw TaskReplicaMutationError.missingReplica(id)
        }
        return replicas
    }

    private func storedTaskGroups(
        matching ids: Set<UUID>
    ) throws -> [UUID: [TaskItem]] {
        // Every physical replica of each id, and nothing else: mutations
        // still fan out to all duplicates without reading the whole table.
        let idList = Array(ids)
        let stored = try context.fetch(FetchDescriptor<TaskItem>(
            predicate: #Predicate { idList.contains($0.id) }
        ))
        let groups = Dictionary(grouping: stored, by: \.id)
        if let missingID = ids.first(where: { groups[$0]?.isEmpty != false }) {
            throw TaskReplicaMutationError.missingReplica(missingID)
        }
        return groups
    }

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

    /// A successful CloudKit import means the SQLite store has changed, but
    /// macOS does not reliably emit `NSPersistentStoreRemoteChange` for every
    /// SwiftData import. Coalesce completed imports and replace the context so
    /// the panel cannot remain attached to stale model instances.
    func handleCloudSyncEvent(_ update: CloudSyncEventUpdate) {
        #if ATTIC_LOCAL_ONLY
        // Dormant: a local-only build has no CloudKit container, so an event
        // posted in-process must not touch status, protection or refreshes.
        return
        #else
        handleDeferredCloudSyncEvent(update)
        #endif
    }

    private func handleDeferredCloudSyncEvent(_ update: CloudSyncEventUpdate) {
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

    /// Attic is an LSUIElement app and is normally hidden. Keep the process
    /// out of App Nap only while Core Data is handing a local save to CloudKit
    /// or applying an import, then release the assertion immediately. The
    /// timeout is a safety net for framework events that never complete.
    private func beginProtectedCloudSyncActivity(for kind: CloudSyncActivityKind) {
#if os(macOS)
        guard kind != .setup else { return }

        let processInfo = ProcessInfo.processInfo
        let reason: String
        switch kind {
        case .exportData:
            reason = "Exporting Attic changes to iCloud"
            if exportActivityToken == nil {
                exportActivityToken = processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep,
                    reason: reason
                )
            }
            exportActivityTimeoutTask?.cancel()
            exportActivityTimeoutTask = activityTimeoutTask(for: .exportData)
        case .importData:
            reason = "Importing Attic changes from iCloud"
            if importActivityToken == nil {
                importActivityToken = processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep,
                    reason: reason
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

    /// The order that puts a task at the top of its state group, or nil for
    /// a subtask in a group nothing ordered yet (subtasks keep their
    /// creation order until someone reorders them). A main task always gets
    /// one, so renaming or retagging it never moves it.
    private func nextManualOrder(
        status: TaskStatus,
        parentID: UUID? = nil,
        excluding excludedID: UUID? = nil,
        updatedAt: Date,
        retaining edits: RetainedTaskEdits? = nil
    ) throws -> Int64? {
        let group = tasks.filter {
            $0.id != excludedID && $0.listedStatus == status && $0.parentID == parentID
        }
        guard let maximum = group.compactMap(\.manualOrder).max() else {
            return parentID == nil ? Self.manualOrderStride : nil
        }
        guard maximum <= .max - Self.manualOrderStride else {
            let orderedGroup = (parentID.map(subtasks(of:)) ?? orderedTasks(for: status)).filter {
                $0.id != excludedID && $0.listedStatus == status && $0.parentID == parentID
            }
            try assignSpacedManualOrders(to: orderedGroup, updatedAt: updatedAt, retaining: edits)
            return Int64(orderedGroup.count + 1) * Self.manualOrderStride
        }
        return maximum + Self.manualOrderStride
    }

    /// A new subtask's order at the end of its state group (canonical
    /// insertion, Phase 3 UX plan § 2.3.1). Higher orders come first, and a
    /// missing order reads as 0. A lone subtask in an empty or unordered
    /// group stays unordered (creation time puts it last).
    private func endManualOrder(status: TaskStatus, parentID: UUID?, batch: Bool, updatedAt: Date) throws -> Int64? {
        // The display group: every unfinished state together, or Done
        // (review P2-3: a Todo appended after Later rows, not before them).
        let isDone = status == .done
        let group = tasks.filter { ($0.status == .done) == isDone && $0.parentID == parentID }
        let orders = group.map { $0.manualOrder ?? 0 }
        if !batch, group.allSatisfy({ $0.manualOrder == nil }) { return nil }
        guard let lowest = orders.min() else { return Self.manualOrderStride }
        guard lowest >= .min + Self.manualOrderStride else {
            let orderedGroup = (parentID.map(subtasks(of:)) ?? orderedTasks(for: status)).filter {
                ($0.status == .done) == isDone && $0.parentID == parentID
            }
            try assignSpacedManualOrders(to: orderedGroup, updatedAt: updatedAt)
            return 0
        }
        return lowest - Self.manualOrderStride
    }

    private func sparseManualOrder(at index: Int, in orderedGroup: [TaskItem]) -> Int64? {
        guard orderedGroup.indices.contains(index) else { return nil }
        if orderedGroup.count == 1 { return Self.manualOrderStride }

        if index == 0 {
            guard let lower = orderedGroup[1].manualOrder,
                  lower <= .max - Self.manualOrderStride else { return nil }
            return lower + Self.manualOrderStride
        }

        if index == orderedGroup.count - 1 {
            guard let upper = orderedGroup[index - 1].manualOrder,
                  upper >= .min + Self.manualOrderStride else { return nil }
            return upper - Self.manualOrderStride
        }

        guard let upper = orderedGroup[index - 1].manualOrder,
              let lower = orderedGroup[index + 1].manualOrder,
              upper > lower else { return nil }
        let (distance, overflowed) = upper.subtractingReportingOverflow(lower)
        guard !overflowed, distance > 1 else { return nil }
        return lower + (distance / 2)
    }

    /// Re-spaces a group's orders in its current display order. Every
    /// replica takes its row's order, and is written only if that changes it;
    /// only copies that agreed with the shown one take the new time.
    private func assignSpacedManualOrders(
        to orderedGroup: [TaskItem],
        updatedAt: Date,
        retaining edits: RetainedTaskEdits? = nil
    ) throws {
        WorkspaceLegacyBridge.captureBeforeMutations(orderedGroup, in: context)
        let groups = try storedTaskGroups(matching: Set(orderedGroup.map(\.id)))
        edits?.capture(groups.values.flatMap { $0 })
        edits?.capture(orderedGroup)
        WorkspaceLegacyBridge.prepareMutations(groups.values.flatMap { $0 }, in: context)
        for (index, item) in orderedGroup.enumerated() {
            let order = Int64(orderedGroup.count - index) * Self.manualOrderStride
            let shown = TaskContentSnapshot(item)
            for replica in groups[item.id] ?? [] {
                let agrees = replica === item || TaskContentSnapshot(replica) == shown
                var changed = false
                if replica.manualOrder != order { replica.manualOrder = order; changed = true }
                if replica.listOrderVersion != TaskItem.currentListOrderVersion {
                    replica.listOrderVersion = TaskItem.currentListOrderVersion
                    changed = true
                }
                // A copy that already holds its order is not written at all.
                if changed, agrees { replica.updatedAt = max(replica.updatedAt, updatedAt) }
            }
        }
    }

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

    private static func normalized(_ title: String) -> String {
        title
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    nonisolated private static func tieBreakKey(for task: TaskItem) -> String {
        // Built as separately typed statements: one 16-part literal was too
        // slow for some compilers to type-check. Same parts, same order.
        func bits(_ date: Date?) -> String {
            guard let date else { return "" }
            return String(date.timeIntervalSinceReferenceDate.bitPattern)
        }
        var parts: [String] = []
        parts.reserveCapacity(16)
        parts.append(task.title)
        parts.append(task.statusRaw)
        parts.append(task.priorityRaw)
        parts.append(bits(task.createdAt))
        parts.append(bits(task.completedAt))
        parts.append(task.manualOrder.map { String($0) } ?? "")
        parts.append(task.parentID?.uuidString ?? "")
        parts.append(task.imageReferencesData?.base64EncodedString() ?? "")
        parts.append(bits(task.deletedAt))
        parts.append(task.deletionRootID?.uuidString ?? "")
        parts.append(task.deletionMembersRaw)
        parts.append(task.removedAttachmentsData?.base64EncodedString() ?? "")
        parts.append(bits(task.doneLoggedAt))
        parts.append(task.tagsRaw)
        parts.append(task.dueDayRaw ?? "")
        parts.append(String(reflecting: task.persistentModelID))
        return parts.joined(separator: "\u{1F}")
    }
}


extension TaskStore {
    private static func makeStoreContext(_ container: ModelContainer) -> ModelContext {
        #if os(macOS)
        return WorkspaceLegacyBridge.context(for: container, captureScopes: false)
        #else
        let context = ModelContext(container); context.autosaveEnabled = false; return context
        #endif
    }
    private static func persistStoreContext(_ context: ModelContext, using writer: @escaping (ModelContext) throws -> Void, history: Bool) throws {
        #if os(macOS)
        try WorkspaceLegacyBridge.persist(context, using: writer, sourceName: "TaskStore", history: history)
        #else
        try writer(context)
        #endif
    }
}

// MARK: - Phase 3: a deleted task's page

extension TaskStore {
    /// A deleted task and its subtasks as they were deleted (their rows stay
    /// unchanged in Recently Deleted), in canonical order: open subtasks by
    /// manual order, then done ones. Nil for a task that is not deleted (or
    /// is gone). Read through a fresh context: nothing here is written.
    func deletedFamily(rootID: UUID) -> (root: TaskItem, subtasks: [TaskItem])? {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        guard let rows = try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == rootID })),
              let root = Self.canonicalReplicas(from: rows).first, root.deletedAt != nil else { return nil }
        let children = (try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.parentID == rootID }))) ?? []
        let family = Self.canonicalReplicas(from: children).filter { $0.deletedAt != nil && $0.deletionRootID == rootID }
        let ordered = family.map(SubtaskSortKey.init).sorted(by: SubtaskSortKey.comesBefore).map(\.task)
        return (root, ordered)
    }
}

extension TaskStore {
    /// The newest replica of a note's rows (agent reads).
    static func firstNote(_ rows: [NoteItem]) -> NoteItem? {
        rows.max { $0.updatedAt < $1.updatedAt }
    }
}
