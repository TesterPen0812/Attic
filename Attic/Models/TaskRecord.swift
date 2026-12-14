import Foundation

/// A listed task's fields as a plain value (design/content-scale-cause.md, "bodies read values").
/// `TaskStore` brings one up to date for every shown task and every task in the Done log before
/// its revision moves, and everything above the store reads these instead of the `TaskItem`.
///
/// Why: SwiftUI keeps, for each view body, every observable object that body has read until one of
/// them changes in place. A full reload swaps every `TaskItem` for a fresh one and never changes
/// the old ones, so a body that reads models pays for every generation it ever read, at every
/// evaluation. A value has nothing to register with.
///
/// The fields are `var`: a row the page shows ahead of its save (an acknowledged edit, a row being
/// created) is a changed copy of the record, never a model.
struct TaskRecord: Equatable, Sendable, Identifiable {
    var id: UUID
    var associationGeneration: Int64 = 0
    var title: String
    var statusRaw: String
    var priorityRaw: String
    var createdAt: Date
    var updatedAt: Date
    var completedAt: Date?
    var manualOrder: Int64?
    var parentID: UUID?
    /// The stored payload and its decoded list, kept together: `attachments` is what rows read.
    private(set) var imageReferencesData: Data?
    private(set) var attachments: [TaskImageReference] = []
    var deletedAt: Date?
    var deletionGroupID: UUID?
    var deletionRootID: UUID?
    var deletionMembersRaw: String = ""
    var removedAttachmentsData: Data?
    var doneLoggedAt: Date?
    var tagsRaw: String = ""
    var dueDayRaw: String? {
        didSet { if dueDayRaw == nil { dueTimeMinutesRaw = nil } }
    }
    var dueTimeMinutesRaw: Int?
    var listOrderVersion: Int = 0
    var completedFromRaw: String?
    var completedFromOrder: Int64?

    /// The record of `task` as it is now. `previous` is the record this one replaces, if any: its
    /// decoded attachment list is reused while the stored payload is the same bytes, so a reload
    /// decodes nothing that did not change.
    init(_ task: TaskItem, replacing previous: TaskRecord? = nil) {
        id = task.id
        associationGeneration = task.associationGeneration
        title = task.title
        statusRaw = task.statusRaw
        priorityRaw = task.priorityRaw
        createdAt = task.createdAt
        updatedAt = task.updatedAt
        completedAt = task.completedAt
        manualOrder = task.manualOrder
        parentID = task.parentID
        let data = task.imageReferencesData
        imageReferencesData = data
        if let data, !data.isEmpty {
            attachments = previous?.imageReferencesData == data ? previous?.attachments ?? [] : Self.decode(data)
        }
        deletedAt = task.deletedAt
        deletionGroupID = task.deletionGroupID
        deletionRootID = task.deletionRootID
        deletionMembersRaw = task.deletionMembersRaw
        removedAttachmentsData = task.removedAttachmentsData
        doneLoggedAt = task.doneLoggedAt
        tagsRaw = task.tagsRaw
        dueDayRaw = task.dueDayRaw
        dueTimeMinutesRaw = task.dueTimeMinutesRaw
        listOrderVersion = task.listOrderVersion
        completedFromRaw = task.completedFromRaw
        completedFromOrder = task.completedFromOrder
    }

    /// A row shown before its task exists (the same arguments as `TaskItem.init`).
    init(
        id: UUID = UUID(),
        title: String,
        status: TaskStatus = .todo,
        priority: TaskPriority = .none,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        completedAt: Date? = nil,
        manualOrder: Int64? = nil,
        parentID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        statusRaw = status.rawValue
        priorityRaw = priority.rawValue
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.completedAt = completedAt
        self.manualOrder = manualOrder
        self.parentID = parentID
    }

    private static func decode(_ data: Data) -> [TaskImageReference] {
        (try? JSONDecoder().decode([TaskImageReference].self, from: data)) ?? []
    }

    // The model's computed readers, under the same names, so call sites keep their spelling.

    var status: TaskStatus {
        get { TaskStatus(rawValue: statusRaw) ?? .todo }
        set { statusRaw = newValue.rawValue }
    }

    /// A dated Backlog task stays in Backlog until its date is explicitly edited.
    var listedStatus: TaskStatus { status }

    var priority: TaskPriority {
        get { TaskPriority(rawValue: priorityRaw) ?? .none }
        set { priorityRaw = newValue.rawValue }
    }

    var tags: [String] {
        get { AtticTag.decode(tagsRaw) }
        set { tagsRaw = AtticTag.encode(newValue) }
    }

    var dueDay: DueDay? {
        get { dueDayRaw.flatMap(DueDay.init(rawValue:)) }
        set { dueDayRaw = newValue?.rawValue }
    }

    var dueTimeMinutes: Int? {
        get {
            guard dueDay != nil, let value = dueTimeMinutesRaw, (0..<1440).contains(value) else { return nil }
            return value
        }
        set {
            dueTimeMinutesRaw = dueDay == nil ? nil : newValue.flatMap { (0..<1440).contains($0) ? $0 : nil }
        }
    }

    var isSoftDeleted: Bool { deletedAt != nil }

    var removedAttachments: [RemovedTaskAttachment] {
        guard let removedAttachmentsData, !removedAttachmentsData.isEmpty else { return [] }
        return (try? JSONDecoder().decode([RemovedTaskAttachment].self, from: removedAttachmentsData)) ?? []
    }

    var deletionMembers: Set<UUID> {
        Set(deletionMembersRaw.split(separator: " ").compactMap { UUID(uuidString: String($0)) })
    }

    var isInDoneLog: Bool { doneLoggedAt != nil }
}

/// The orders the lists show, on records. The same rules as `TaskStore`'s sort keys for models
/// (`SectionSortKey`, `SubtaskSortKey`, `doneLogOrder`); `ContentScaleTaskRecordTests` holds the
/// two in step.
enum TaskRecordOrder {
    /// Within a state group: manual order, newest placement on top; rows without one follow, most
    /// recently changed first; then id.
    static func section(_ lhs: TaskRecord, _ rhs: TaskRecord) -> Bool {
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
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /// A family's children: unfinished first, then manual order, then creation, then id.
    static func subtask(_ lhs: TaskRecord, _ rhs: TaskRecord) -> Bool {
        let lhsDone = lhs.statusRaw == TaskStatus.done.rawValue, rhsDone = rhs.statusRaw == TaskStatus.done.rawValue
        if lhsDone != rhsDone { return !lhsDone }
        if lhs.manualOrder != rhs.manualOrder { return (lhs.manualOrder ?? 0) > (rhs.manualOrder ?? 0) }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

struct TaskRecordSection: Identifiable, Equatable {
    let status: TaskStatus
    var tasks: [TaskRecord]

    var id: TaskStatus { status }
}

/// `TaskScopeSnapshot` on records: one scope's sections in display order.
struct TaskRecordScopeSnapshot: Equatable {
    var sections: [TaskRecordSection]
    var visibleCount: Int
    var activeCount: Int

    init(sections: [TaskRecordSection], scope: TaskScope) {
        self.sections = sections
        let active = Set(scope.countedStatuses)
        visibleCount = sections.reduce(0) { $0 + $1.tasks.count }
        activeCount = sections.reduce(0) { $0 + (active.contains($1.status) ? $1.tasks.count : 0) }
    }
}

/// The records `TaskStore` keeps: every shown task and every task in the Done log, by id, and the
/// family and section structure of the shown ones, all built from values only. Nothing here reads
/// a model, so a view body may call any of it.
///
/// The structure is built on first use and then kept in step: an edit that leaves a task's family
/// as it was moves only that task's slot (the same rule as `TaskStore.rebindScopeSnapshots`);
/// anything else drops the structure, and the next reader builds it once.
@MainActor
final class TaskRecordIndex {
    /// Shown tasks: not deleted, not in the Done log.
    private(set) var shown: [UUID: TaskRecord] = [:]
    /// Tasks in the Done log (never one in Recently Deleted), subtasks included.
    private(set) var logged: [UUID: TaskRecord] = [:]
    /// The shown tasks' ids in the store's own order (`TaskStore.tasks`): what a list that shows
    /// them unsorted (Calendar's day) keeps.
    private(set) var order: [UUID] = []

    private final class Structure {
        /// A validated child → its parent: the parent is shown and is itself top-level.
        var parentOfChild: [UUID: UUID] = [:]
        var childIDs: [UUID: [UUID]] = [:]
        var rootIDs: Set<UUID> = []
        var sortedChildren: [UUID: [TaskRecord]] = [:]
        var snapshots: [TaskScope: TaskRecordScopeSnapshot] = [:]
        var doneToday: [TaskRecord]?
    }
    private var structureCache: Structure?

    #if DEBUG
    /// Whole-structure builds, and the records they read (each build reads every shown one).
    /// `TaskStore` adds these to its own counts of the model index (`familyIndexRebuilds`…),
    /// so a guard on an edit's cost holds whichever of the two a caller reads.
    private(set) var structureBuilds = 0
    private(set) var structureRowsBuilt = 0
    /// Scope snapshots built from the roots, and the roots they read.
    private(set) var snapshotBuilds = 0
    private(set) var snapshotRootsRead = 0
    /// Records brought up to date, one per changed task (a full reload counts every one).
    private(set) var recordsBuilt = 0
    func resetStructureBuilds() { structureBuilds = 0 }
    func resetSnapshotRootsRead() { snapshotRootsRead = 0 }
    func resetRecordsBuilt() { recordsBuilt = 0 }
    #endif

    // MARK: Writing (the store only)

    /// A full reload: every record is built again from the fresh rows.
    func reset(shown tasks: [TaskItem], logged loggedTasks: [TaskItem]) {
        var nextShown: [UUID: TaskRecord] = [:], nextLogged: [UUID: TaskRecord] = [:]
        nextShown.reserveCapacity(tasks.count); nextLogged.reserveCapacity(loggedTasks.count)
        var nextOrder: [UUID] = []
        nextOrder.reserveCapacity(tasks.count)
        for task in tasks {
            let id = task.id
            guard nextShown[id] == nil else { continue }
            nextShown[id] = TaskRecord(task, replacing: shown[id] ?? logged[id])
            nextOrder.append(id)
        }
        for task in loggedTasks {
            let id = task.id
            guard nextLogged[id] == nil else { continue }
            nextLogged[id] = TaskRecord(task, replacing: logged[id] ?? shown[id])
        }
        #if DEBUG
        recordsBuilt += nextShown.count + nextLogged.count
        #endif
        shown = nextShown
        logged = nextLogged
        order = nextOrder
        structureCache = nil
    }

    /// The shown order after a save that changed which tasks are shown.
    func setOrder(_ ids: [UUID]) { order = ids }

    /// Tasks a save made, in the place the store's list gave them: its end.
    func appendOrder(_ ids: [UUID]) { order.append(contentsOf: ids) }

    /// One saved change: `winners` holds the shown replica of every changed id that still exists.
    func apply(changed ids: Set<UUID>, winners: [TaskItem]) {
        var next: [UUID: TaskRecord] = [:]
        for task in winners {
            let id = task.id
            guard ids.contains(id), next[id] == nil, task.deletedAt == nil else { continue }
            next[id] = TaskRecord(task, replacing: shown[id] ?? logged[id])
        }
        #if DEBUG
        recordsBuilt += next.count
        #endif
        // A family that stays as it was moves only the changed slots.
        let rebinds = structureCache != nil && ids.allSatisfy { id in
            guard let old = shown[id], let new = next[id] else { return false }
            return new.doneLoggedAt == nil && old.parentID == new.parentID
        }
        if rebinds, let structure = structureCache {
            for id in ids {
                guard let old = shown[id], let new = next[id], old != new else { continue }
                shown[id] = new
                rebind(new, in: structure)
            }
            return
        }
        for id in ids {
            guard let record = next[id] else { shown[id] = nil; logged[id] = nil; continue }
            if record.doneLoggedAt == nil { shown[id] = record; logged[id] = nil }
            else { logged[id] = record; shown[id] = nil }
        }
        structureCache = nil
    }

    private func rebind(_ record: TaskRecord, in structure: Structure) {
        structure.doneToday = nil
        let id = record.id
        if let parent = structure.parentOfChild[id] {
            structure.sortedChildren[parent] = nil
            return
        }
        for (scope, cached) in structure.snapshots {
            var sections = Dictionary(uniqueKeysWithValues: cached.sections.map { ($0.status, $0.tasks) })
            for status in scope.statuses { sections[status]?.removeAll { $0.id == id } }
            let status = record.listedStatus
            if scope.statuses.contains(status) {
                var group = sections[status] ?? []
                var lower = 0, upper = group.count
                while lower < upper {
                    let middle = (lower + upper) / 2
                    if TaskRecordOrder.section(record, group[middle]) { upper = middle } else { lower = middle + 1 }
                }
                group.insert(record, at: lower)
                sections[status] = group
            }
            structure.snapshots[scope] = TaskRecordScopeSnapshot(sections: scope.statuses.compactMap { status in
                guard let rows = sections[status], !rows.isEmpty else { return nil }
                return TaskRecordSection(status: status, tasks: rows)
            }, scope: scope)
        }
    }

    // MARK: Reading

    private var structure: Structure {
        if let structureCache { return structureCache }
        #if DEBUG
        structureBuilds += 1
        structureRowsBuilt += shown.count
        #endif
        let built = Structure()
        for (id, record) in shown {
            // The same rule as `TaskStore.parent(of:)`: a child counts only under a shown
            // top-level parent; orphaned, self-linked and nested links stay visible as roots.
            if let parentID = record.parentID, parentID != id, let parent = shown[parentID], parent.parentID == nil {
                built.parentOfChild[id] = parentID
                built.childIDs[parentID, default: []].append(id)
            } else {
                built.rootIDs.insert(id)
            }
        }
        structureCache = built
        return built
    }

    func record(withID id: UUID) -> TaskRecord? { shown[id] }

    /// Shown, or in the Done log.
    func listedRecord(withID id: UUID) -> TaskRecord? { shown[id] ?? logged[id] }

    func parent(of record: TaskRecord) -> TaskRecord? {
        guard let parentID = structure.parentOfChild[record.id] else { return nil }
        return shown[parentID]
    }

    func children(of parentID: UUID) -> [TaskRecord] {
        let structure = structure
        if let sorted = structure.sortedChildren[parentID] { return sorted }
        guard let ids = structure.childIDs[parentID] else { return [] }
        let sorted = ids.compactMap { shown[$0] }.sorted(by: TaskRecordOrder.subtask)
        structure.sortedChildren[parentID] = sorted
        return sorted
    }

    func hasChildren(_ parentID: UUID) -> Bool { structure.childIDs[parentID]?.isEmpty == false }

    /// The shown top-level rows (true roots and rows whose link is not valid), in no order.
    var roots: [TaskRecord] {
        structure.rootIDs.compactMap { shown[$0] }
    }

    func snapshot(for scope: TaskScope) -> TaskRecordScopeSnapshot {
        let structure = structure
        if let cached = structure.snapshots[scope] { return cached }
        #if DEBUG
        snapshotBuilds += 1
        snapshotRootsRead += structure.rootIDs.count
        #endif
        var byStatus: [TaskStatus: [TaskRecord]] = [:]
        for id in structure.rootIDs {
            guard let record = shown[id] else { continue }
            byStatus[record.listedStatus, default: []].append(record)
        }
        let snapshot = TaskRecordScopeSnapshot(sections: scope.statuses.compactMap { status in
            guard let rows = byStatus[status], !rows.isEmpty else { return nil }
            return TaskRecordSection(status: status, tasks: rows.sorted(by: TaskRecordOrder.section))
        }, scope: scope)
        structure.snapshots[scope] = snapshot
        return snapshot
    }

    /// The finished, not yet logged top-level rows, in section order.
    func doneToday() -> [TaskRecord] {
        let structure = structure
        if let cached = structure.doneToday { return cached }
        let done = structure.rootIDs.compactMap { id -> TaskRecord? in
            guard let record = shown[id], record.statusRaw == TaskStatus.done.rawValue else { return nil }
            return record
        }.sorted(by: TaskRecordOrder.section)
        structure.doneToday = done
        return done
    }

    /// Every shown row of one state, subtasks included, in section order.
    func ordered(for status: TaskStatus) -> [TaskRecord] {
        shown.values.filter { $0.listedStatus == status }.sorted(by: TaskRecordOrder.section)
    }
}
