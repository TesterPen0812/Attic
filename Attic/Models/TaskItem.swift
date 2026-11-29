import Foundation
import SwiftData

@Model
final class TaskItem {
    // CloudKit can't enforce SwiftData uniqueness. UUID generation plus the
    // TaskStore refresh deduplication keep the app-level identity stable.
    var id: UUID = UUID()
    /// Both endpoints bump when association or task lifecycle changes.
    var associationGeneration: Int64 = 0
    var title: String = ""
    var statusRaw: String = TaskStatus.todo.rawValue
    var priorityRaw: String = TaskPriority.none.rawValue
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var completedAt: Date? = nil
    var manualOrder: Int64? = nil
    /// A scalar, optional link keeps existing local stores compatible and
    /// avoids SwiftData relationship ownership across duplicate UUID replicas.
    var parentID: UUID? = nil
    /// Small file references only; image and file bytes live in the private
    /// local attachment directory and are never decoded by task-list queries.
    /// The stored name predates general files and stays for compatibility.
    var imageReferencesData: Data? = nil
    /// Soft deletion (Recently Deleted). A deleted task keeps every field,
    /// its subtasks and its files; it is only hidden until it is restored or
    /// purged 30 days later.
    var deletedAt: Date? = nil
    /// Only rows newly hidden by one whole-item deletion share this ID.
    var deletionGroupID: UUID? = nil
    /// The task whose deletion hid this row: its own id, or its parent's when
    /// the whole family was deleted together. Restoring that id brings back
    /// exactly the rows one delete hid, never a subtask deleted on its own.
    var deletionRootID: UUID? = nil
    /// Every task id one delete hid, recorded on each of its rows (sorted,
    /// space-separated), so a restore can prove it brings the whole set back.
    var deletionMembersRaw: String = ""
    /// Attachments removed one at a time: the references (with when they were
    /// removed) wait here for 30 days, their files kept, so each can be
    /// restored. JSON of `[RemovedTaskAttachment]`.
    var removedAttachmentsData: Data? = nil
    /// Set when the daily cleanup moves a finished task into the Done log.
    /// The row is kept indefinitely; today's list simply no longer shows it.
    var doneLoggedAt: Date? = nil
    /// Normalised tags (see `AtticTag`), space-separated and sorted. A plain
    /// string keeps the model CloudKit-compatible and duplicate-safe.
    var tagsRaw: String = ""
    /// A floating calendar day (`yyyy-MM-dd`, see `DueDay`), so a due date
    /// never moves when the Mac changes time zone.
    var dueDayRaw: String? = nil {
        didSet { if dueDayRaw == nil { dueTimeMinutesRaw = nil } }
    }
    /// Floating local minutes since midnight. Optional for lightweight
    /// migration; no absolute instant, notification or alarm is implied.
    // Raw access is reserved for lossless workspace snapshots. Normal
    // task writes use the validated dueTimeMinutes property below.
    var dueTimeMinutesRaw: Int? = nil
    /// Which ordering `manualOrder` belongs to. 0 is the pre-Phase 1 order,
    /// kept per (state, priority) group and read after priority; 1 is the
    /// Phase 1 order, one manual order per state group, which priority no
    /// longer splits. `TaskStore` migrates version-0 rows once, keeping the
    /// order each list showed (see `TaskStore.migrateListOrderIfNeeded`).
    var listOrderVersion: Int = 0
    /// Where a finished task was finished from (Astra 20): the state it had
    /// (`TaskStatus` raw value) and its place in that state's group. Written
    /// in the same save that finishes it and cleared in the save that
    /// reopens it, so "click the circle again: back to what it was" survives
    /// relaunches and never depends on the undo history. A subtask finished
    /// along with its main task records its own origin and the same
    /// `completedAt`, which is how reopening the main task knows which
    /// subtasks to reopen with it. Nil on everything else.
    var completedFromRaw: String? = nil
    var completedFromOrder: Int64? = nil

    /// The ordering every row written by this version uses.
    static let currentListOrderVersion = 1

    /// Images and general files in one ordered list, parent-owned. Decoded
    /// once per stored payload: SwiftUI reads this several times per row body,
    /// so the last decode is kept beside the bytes it came from and reused
    /// until the stored data changes (any replica write replaces the data).
    var attachments: [TaskImageReference] {
        guard let imageReferencesData, !imageReferencesData.isEmpty else { return [] }
        if let cached = decodedAttachments, cached.data == imageReferencesData {
            return cached.references
        }
        let references = (try? JSONDecoder().decode([TaskImageReference].self, from: imageReferencesData)) ?? []
        decodedAttachments = DecodedAttachments(data: imageReferencesData, references: references)
        return references
    }

    /// Memo for `attachments`; never persisted.
    @Transient private var decodedAttachments: DecodedAttachments? = nil

    private struct DecodedAttachments {
        let data: Data
        let references: [TaskImageReference]
    }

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

    /// A clock belongs to the task's single floating date. Invalid or
    /// orphaned imported values never become a usable time.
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

    /// Attachments in Recently Deleted. Unreadable data reads as empty here;
    /// file cleanup decodes strictly and keeps files when it cannot read.
    var removedAttachments: [RemovedTaskAttachment] {
        guard let removedAttachmentsData, !removedAttachmentsData.isEmpty else { return [] }
        return (try? JSONDecoder().decode([RemovedTaskAttachment].self, from: removedAttachmentsData)) ?? []
    }

    var deletionMembers: Set<UUID> {
        Set(deletionMembersRaw.split(separator: " ").compactMap { UUID(uuidString: String($0)) })
    }
    var isInDoneLog: Bool { doneLoggedAt != nil }
}

/// A task attachment removed on its own, kept restorable for 30 days.
struct RemovedTaskAttachment: Codable, Equatable, Sendable {
    let reference: TaskImageReference
    let removedAt: Date
}

#if DEBUG
extension TaskItem {
    /// Test seam (content-scale guards): every persisted key path, taken from the schema so a new
    /// property is never missed, each with its own value type. Never used to read a value.
    @MainActor static let observedKeyPathsForTesting: [any TaskItemObservedPath] = schemaMetadata.compactMap { meta in
        Mirror(reflecting: meta).children.compactMap { $0.value as? any TaskItemObservedPath }.first
    }
    /// Test seam: tells every observer of this instance, on every persisted key path, that it
    /// changed, while changing nothing. A body or tracking scope that read this object runs again.
    @MainActor func pokeObserversForTesting() {
        for path in Self.observedKeyPathsForTesting { path.pokeObservers(of: self) }
    }
}
/// Test seam: a key path of `TaskItem` that can tell the observers of its own property.
protocol TaskItemObservedPath {
    @MainActor func pokeObservers(of model: TaskItem)
}
extension KeyPath: TaskItemObservedPath where Root == TaskItem {
    @MainActor func pokeObservers(of model: TaskItem) { model.withMutation(keyPath: self) {} }
}
#endif
