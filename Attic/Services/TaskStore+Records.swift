import Foundation
import SwiftData

/// What the pages read: tasks as values (`TaskRecord`), by id. Nothing here hands out a model.
/// The shown lists and families come from `recordIndex`, which reads values only, so a view body
/// may call them. The Done log and Recently Deleted reads fetch as before and return the records
/// of what they read; they are for handlers and loads, never for a body.
extension TaskStore {
    // MARK: Shown tasks

    /// A shown task (not deleted, not in the Done log).
    func record(withID id: UUID) -> TaskRecord? { recordIndex.record(withID: id) }

    /// A task wherever it is listed: shown, or in the Done log (never one in Recently Deleted).
    /// The same answer as `listedTask(withID:)`, from the records, with no read.
    func listedRecord(withID id: UUID) -> TaskRecord? { recordIndex.listedRecord(withID: id) }

    /// The listed ones among `ids`. Optional as `listedTasks(withIDs:)` is, so its callers keep
    /// their shape; the records need no read, so this never fails.
    func listedRecords(withIDs ids: Set<UUID>) -> [UUID: TaskRecord]? {
        var found: [UUID: TaskRecord] = [:]
        for id in ids {
            if let record = recordIndex.listedRecord(withID: id) { found[id] = record }
        }
        return found
    }

    /// Every shown task, subtasks included, in the store's own order (`tasks`).
    var shownRecords: [TaskRecord] { recordIndex.order.compactMap { recordIndex.shown[$0] } }

    /// Invalid and orphaned links remain visible as roots, as with `parent(of:)`.
    func parentRecord(of record: TaskRecord) -> TaskRecord? { recordIndex.parent(of: record) }

    /// The family's children in display order: unfinished first, then manual order, then creation.
    func subtaskRecords(of parentID: UUID) -> [TaskRecord] { recordIndex.children(of: parentID) }

    func hasSubtaskRecords(_ parentID: UUID) -> Bool { recordIndex.hasChildren(parentID) }

    func recordSnapshot(for scope: TaskScope) -> TaskRecordScopeSnapshot { recordIndex.snapshot(for: scope) }

    /// The finished, not yet logged top-level tasks (`doneTodayTasks()` on records).
    func doneTodayRecords() -> [TaskRecord] { recordIndex.doneToday() }

    /// `openItemSearchCount(for:matching:tags:)` on records.
    func openItemRecordCount(for scope: TaskScope, matching query: String, tags: TagPicks) -> Int {
        let statuses = scope.countedStatuses
        return recordIndex.roots.reduce(into: 0) { count, record in
            guard statuses.contains(record.listedStatus),
                  tags.isEmpty || tags.matches(record.tags),
                  matchesItemSearch(record, query: query) else { return }
            count += 1
        }
    }

    /// `attachmentOwnerID(for:)` on records.
    func attachmentOwnerRecordID(for taskID: UUID) -> UUID? {
        guard let record = record(withID: taskID) else { return nil }
        guard let parentID = record.parentID else { return record.id }
        return parentRecord(of: record) != nil ? parentID : nil
    }

    /// `orderGroup(of:)` on records.
    func orderGroupRecords(of record: TaskRecord) -> [TaskRecord] {
        (record.parentID.flatMap { parentRecord(of: record) != nil ? subtaskRecords(of: $0) : nil }
            ?? recordIndex.ordered(for: record.listedStatus))
            .filter { $0.parentID == record.parentID && $0.listedStatus == record.listedStatus }
    }

    /// `moveTargets(forSubtask:)` on records.
    func moveTargetRecords(forSubtask id: UUID) -> [TaskRecord] {
        guard let record = record(withID: id), let parentID = record.parentID, parentRecord(of: record) != nil else { return [] }
        return [TaskStatus.inProgress, .todo, .backlog].flatMap { status in
            recordIndex.ordered(for: status).filter { $0.parentID == nil && $0.id != parentID && $0.id != id }
        }
    }

    // MARK: Writes by id (the page holds a record; the store finds the task)

    /// `rename(_:to:)` for a shown task, by id.
    func rename(id: UUID, to title: String) -> Bool {
        guard let task = task(withID: id) else { return false }
        return rename(task, to: title)
    }

    /// `setStatus(_:for:)` for a listed task, by id.
    func setStatus(_ status: TaskStatus, forID id: UUID) -> Bool {
        guard let task = listedTask(withID: id) else { return false }
        return setStatus(status, for: task)
    }

    /// The Done log's order (`doneLogOrder` on records).
    static func doneLogOrder(_ lhs: TaskRecord, _ rhs: TaskRecord) -> Bool {
        let left = lhs.completedAt ?? lhs.updatedAt
        let right = rhs.completedAt ?? rhs.updatedAt
        if left != right { return left > right }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    // MARK: The Done log and Recently Deleted (reads; not for a body)

    struct DoneLogRecordPage {
        var tasks: [TaskRecord]
        var next: DoneLogCursor
        var hasMore: Bool
        var failure: String?
    }

    func indexedDoneLogRecordPage(from cursor: DoneLogCursor = DoneLogCursor(), limit: Int,
                                  matching query: String = "", tags: TagPicks = .none) -> DoneLogRecordPage {
        let page = indexedDoneLogPage(from: cursor, limit: limit, matching: query, tags: tags)
        return DoneLogRecordPage(tasks: indexedRecords(of: page.tasks), next: page.next, hasMore: page.hasMore, failure: page.failure)
    }

    func doneLogRecords(withIDs ids: [UUID]) -> (tasks: [TaskRecord], failure: String?) {
        let read = doneLogTasks(withIDs: ids)
        return (indexedRecords(of: read.tasks), read.failure)
    }

    func doneLogFamilyRecords(ofParents parentIDs: [UUID]) -> (families: [UUID: [TaskRecord]], failure: String?) {
        let read = doneLogFamilies(ofParents: parentIDs)
        return (read.families.mapValues { indexedRecords(of: $0) }, read.failure)
    }

    func doneLogSubtaskRecords(ofParents parentIDs: [UUID]) -> [UUID: [TaskRecord]] {
        doneLogFamilyRecords(ofParents: parentIDs).families
    }

    func doneLogSubtaskRecords(of parentID: UUID) -> [TaskRecord] {
        indexedRecords(of: doneLogSubtasks(of: parentID))
    }

    /// A listed task's subtasks: a shown family's from the records, a Done-log family's from the
    /// log (`readListedSubtasks(of:)`).
    func readListedSubtaskRecords(of parentID: UUID) throws -> [TaskRecord] {
        if record(withID: parentID) != nil { return subtaskRecords(of: parentID) }
        return indexedRecords(of: try readListedSubtasks(of: parentID))
    }

    func deletedFamilyRecords(rootID: UUID) -> (root: TaskRecord, subtasks: [TaskRecord])? {
        guard let family = deletedFamily(rootID: rootID) else { return nil }
        return (TaskRecord(family.root), records(of: family.subtasks))
    }

    /// The records of Done log rows just read: the index's own (PR 98 fix round 1). Each of these
    /// reads returns the shown replica of each id (`canonicalReplicas`), the one the index holds a
    /// record of whenever it is listed, and the index is brought up to date at every save and
    /// reload before anyone is told (`loggedRecordMismatches` checks it), so the row's record is
    /// already built. A record is built from the row only when the index has none for its id: a
    /// deleted subtask of a logged family (`readDoneLogSubtasks` keeps deleted children). Any
    /// other build means the index lacks a listed task; `rowRecordsBuilt` counts every build.
    private func indexedRecords(of tasks: [TaskItem]) -> [TaskRecord] {
        tasks.map { task in
            if let record = recordIndex.listedRecord(withID: task.id) { return record }
            #if DEBUG
            rowRecordsBuilt += 1
            #endif
            return TaskRecord(task)
        }
    }

    /// The records of rows just read that the index does not list (Recently Deleted). A row the
    /// index holds unchanged reuses its decoded attachment list.
    private func records(of tasks: [TaskItem]) -> [TaskRecord] {
        #if DEBUG
        rowRecordsBuilt += tasks.count
        #endif
        return tasks.map { TaskRecord($0, replacing: recordIndex.listedRecord(withID: $0.id)) }
    }
}

#if DEBUG
// Test seams: the page's own rules take records. These take a task and ask the same rule of its
// record, for the tests' oracles, which hold tasks.
extension TasksViewOptions {
    func includes(_ task: TaskItem, today: DueDay) -> Bool { includes(TaskRecord(task), today: today) }
}
extension TasksPageModel {
    func doneMetadata(for task: TaskItem) -> String? { doneMetadata(for: TaskRecord(task)) }
    func rowModel(for task: TaskItem, match: String? = nil) -> TasksListRow { rowModel(for: TaskRecord(task), match: match) }
    func quickLookSubtasks(of id: UUID, _ subtasks: [TaskItem]) -> [TaskRecord] {
        quickLookSubtasks(of: id, subtasks.map { TaskRecord($0) })
    }
}
#endif
