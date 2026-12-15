import AppKit
import Combine
import SwiftUI

/// Where the Tasks page is: Now (in progress and to do, then "Completed
/// today"), Backlog, or the Done log. Direction A shows them as tabs. The
/// model, storage and agent tools have always called it `backlog`; the
/// `later` names left in code (the ⌘B shortcut, `tasks-choose-from-later`)
/// are from when it was shown as Later, and are never displayed.
enum TasksTab: Int, CaseIterable, Hashable, Identifiable {
    case now, backlog, done

    var id: Int { rawValue }

    /// The tab's name ("Now · Backlog · Done").
    var title: String {
        switch self {
        case .now: String(localized: "Now")
        case .backlog: String(localized: "Backlog")
        case .done: String(localized: "Done")
        }
    }

    /// The tab's icon on the top row's switch: Move to Now's and Move to
    /// Backlog's, and a bare check beside them (a circled one would read
    /// as the clock's twin and repeat the island's Tasks).
    var systemName: String {
        switch self {
        case .now: "sun.max"
        case .backlog: "clock"
        case .done: "checkmark"
        }
    }

    /// For UI tests and automation.
    var identifier: String {
        switch self {
        case .now: "now"
        case .backlog: "backlog"
        case .done: "done"
        }
    }
}

/// One row as one page draws it (round 12). A finished task is drawn twice
/// at once, by Now's "Completed today" and by Done, so a task's id alone
/// is not one row: geometry, focus, editors, pickers and menu targets are
/// keyed by the page too.
struct TasksRowID: Hashable {
    let tab: TasksTab
    let id: UUID
}

/// What the page needs from outside itself. The shell (or the preview)
/// supplies it; tests supply fixed clocks.
struct TasksPageServices {
    /// "Attach file…": the host's file picker for the task (it keeps the
    /// panel open while the picker is up). Nil where the page has none.
    var chooseFiles: ((UUID) -> Void)?
    /// The add bar's Attach (O17-06): the same picker, for the task being
    /// written. Nil where the page has none.
    var chooseComposerFiles: (() -> Void)?
    /// Open Task Note (Phase 3: a title click, ⌘Return, the menu and
    /// VoiceOver): the host shows the task's page over the list. Nil where
    /// the page has none (the preview, tests): the row's files open instead.
    var openTaskNote: ((UUID) -> Void)?
    /// Files dropped on a row go into the task's note (Phase 3, `p3-22`
    /// row 4). The receiver owns the staging and discards it once the
    /// import is done. Nil: they attach to the task as before.
    var addFilesToTaskNote: ((UUID, TaskAttachmentStaging) -> Void)?
    /// Add Files to Note… (§ 2.4): the picker, then `addFilesToTaskNote`.
    var chooseFilesForNote: ((UUID) -> Void)?
    var removeFromTasks: ((UUID) -> Void)?
    var canRemoveFromTasks: ((UUID) -> Bool)?
    /// Make Checkbox on a subtask row (One item: owner answers,
    /// 2026-10-23, answer 3): the subtask goes into its item's writing
    /// through the page's producer. Nil where the host has no task pages:
    /// the command is hidden.
    var makeCheckbox: ((UUID) -> Void)?
    /// The next event's row (Accepted 2026-10-29): the host shows that day
    /// on the Calendar page. Nil where the page has no Calendar.
    var openCalendarDay: ((DueDay) -> Void)?
    var now: () -> Date = Date.init
    var calendar: () -> Calendar = { Calendar.autoupdatingCurrent }
    var locale: Locale = .autoupdatingCurrent
    /// How long a finished row stays in place before it slides to the done
    /// group (spec: about a second).
    var doneHold: Duration = .seconds(AtticMotionPreset.doneHold)
    /// Frame opportunity before saving an acknowledged command; tests can hold it.
    var acknowledgementDelay: Duration = .milliseconds(20)
}

/// One row of a list: a main task with what its row and quick look show.
struct TasksListRow: Identifiable, Equatable {
    let id: UUID
    let model: AtticTaskRowModel
    let status: TaskStatus
    /// Only when the quick look is open.
    let subtasks: [AtticSubtaskModel]
    /// The task's due day (the date groups, owner's panel design).
    var due: DueDay? = nil

    static func == (lhs: TasksListRow, rhs: TasksListRow) -> Bool {
        lhs.id == rhs.id && lhs.status == rhs.status && lhs.model.title == rhs.model.title
            && lhs.model.state == rhs.model.state && lhs.model.priority == rhs.model.priority
            && lhs.model.due?.text == rhs.model.due?.text && lhs.model.tags == rhs.model.tags
            && lhs.model.attachments == rhs.model.attachments && lhs.model.titleMatch == rhs.model.titleMatch
            // Phase 3: the note glyph (a list skips rows that compare equal).
            && lhs.model.hasPage == rhs.model.hasPage
            && lhs.model.subtasks?.done == rhs.model.subtasks?.done
            && lhs.model.subtasks?.total == rhs.model.subtasks?.total
            && lhs.subtasks.map(\.id) == rhs.subtasks.map(\.id)
            && lhs.subtasks.map(\.isDone) == rhs.subtasks.map(\.isDone)
            && lhs.subtasks.map(\.title) == rhs.subtasks.map(\.title)
            && lhs.due == rhs.due && lhs.model.tileFiles == rhs.model.tileFiles
    }
}

/// Stable siblings in the lazy list: a task keeps its identity when its
/// due day moves it across headers, rather than being reparented between
/// nested dynamic ForEach collections.
struct TasksDateListEntry: Identifiable {
    let group: TasksPanelDesign.Group
    let row: TasksListRow?
    var reorderIDs: [UUID] = []
    let id: String

    init(group: TasksPanelDesign.Group, row: TasksListRow?, reorderIDs: [UUID] = []) {
        self.group = group
        self.row = row
        self.reorderIDs = reorderIDs
        id = row.map { "task:" + $0.id.uuidString } ?? "group:" + group.key
    }

    static func entries(_ sections: TasksSections) -> [Self] {
        sections.groups.flatMap { group in
            let rows = sections.groupRows[group.key] ?? []
            let byStatus = Dictionary(grouping: rows, by: \.status).mapValues { $0.map(\.id) }
            return [Self(group: group, row: nil)] + rows.map {
                Self(group: group, row: $0, reorderIDs: byStatus[$0.status] ?? [])
            }
        }
    }
}

/// One entry of a list as the list's body lays it out (Option A,
/// reminders-rea.md §6): a row's id, or a date header, and no field of a
/// task. A row's cell looks its row up by id (`TasksPageModel.listRow`)
/// and redraws from its own state, so an edit that moves no row and no
/// header leaves every entry equal and the list's body is not run.
struct TasksListSkeletonEntry: Identifiable, Equatable {
    /// What a header entry draws.
    struct Header: Equatable {
        let kind: TasksPanelDesign.GroupKind
        let title: String
        let isOverdue: Bool
        let count: Int

        var showsHeader: Bool { !title.isEmpty }
    }

    let id: String
    /// A row's entry: its task's id.
    let rowID: UUID?
    let groupKey: String
    /// A header's entry: its header.
    let header: Header?

    static func skeleton(_ entries: [TasksDateListEntry]) -> [Self] {
        entries.map { entry in
            Self(id: entry.id, rowID: entry.row?.id, groupKey: entry.group.key,
                 header: entry.row == nil
                    ? Header(kind: entry.group.kind, title: entry.group.title, isOverdue: entry.group.isOverdue,
                             count: entry.group.ids.count)
                    : nil)
        }
    }
}

/// A list as the page shows it: the open rows (with any finished row still
/// held in place), and on Now the rows finished today, which show under
/// "Completed today" when it is open.
struct TasksSections: Equatable {
    var open: [TasksListRow] = []
    var done: [TasksListRow] = []
    /// The open rows' date groups, in the order drawn (owner's panel
    /// design): every group, folded ones included (their rows are left out
    /// of `open`).
    var groups: [TasksPanelDesign.Group] = []
    /// Each group's rows as drawn (none while it is folded).
    var groupRows: [String: [TasksListRow]] = [:]
}

/// A day of the Done log.
struct TasksDoneDay: Identifiable, Equatable {
    let id: Date
    let title: String
    /// None while the day is folded.
    let rows: [TasksListRow]
    /// The day's tasks, folded or not.
    var total: Int = 0
    var folded = false

    /// The fold's key (the owner's panel design).
    var key: String { TasksPanelDesign.GroupKind.finished(id).key }
}

/// A signal a task row's cell redraws on (see `TasksPageModel.cellUpdates`).
@MainActor
final class TasksCellUpdates: ObservableObject {
    /// Never fires: the rows of a page kept built but not drawn.
    static let quiet = TasksCellUpdates()
}

/// Only the quick look with the active editor observes its draft keys.
@MainActor
final class TasksSubtaskDraftState: ObservableObject {
    static let quiet = TasksSubtaskDraftState()
    @Published var newTitle = ""
    @Published var rename = ""
}

/// The add bar's text and insertion point. Only the add bar observes it.
@MainActor
final class TasksAddBarState: ObservableObject {
    @Published var text = TaskAddBarText()
    /// Filter defaults belong to this draft, whichever page opened it.
    var seededTags: [String]?
    @Published var caret: Int?
    /// The whole selection, for the draft history (not observed: only
    /// undo reads it).
    var selection: NSRange?
    /// The suggestion list's highlighted choice (owner fix 5 B).
    @Published var highlighted = 0
    /// The piece whose suggestions Esc hid; the next edit shows them again.
    @Published var hiddenSuggestion: NSRange?
    /// The draft's undo history, text and pieces together (round 4).
    var history = TaskDraftHistory()
    /// Files waiting for the new task (O17-06), and batches still being
    /// staged. Kept when the text is cleared; they go with the task added,
    /// or the strip's × removes them.
    @Published var files: [TasksComposerFiles] = []
    @Published var stagingFiles = 0
    /// Clear invalidates providers still staging for this draft.
    var filesGeneration = UUID()
    /// The last place given to a batch of files (`nextFilesPlace`).
    var filesPlaced = 0

    /// The owner's side of the token field's undo: text and pieces step
    /// back together; nil when the draft has nothing to undo.
    /// The selection now: the field's last report while it agrees with
    /// the caret, else the caret alone.
    var currentSelection: NSRange? { TaskDraftHistory.selection(selection, caret: caret) }

    func undoDraft() -> (text: String, selection: NSRange)? {
        guard let entry = history.undo(current: text, selection: currentSelection) else { return nil }
        apply(entry)
        return (entry.text.text, entry.selection)
    }

    func redoDraft() -> (text: String, selection: NSRange)? {
        guard let entry = history.redo(current: text, selection: currentSelection) else { return nil }
        apply(entry)
        return (entry.text.text, entry.selection)
    }

    private func apply(_ entry: TaskDraftHistory.Entry) {
        text = entry.text
        caret = entry.selection.location
        selection = entry.selection
    }

    /// The draft is gone (added, or cleared on purpose).
    func clearDraft() {
        text.clear()
        seededTags = nil
        history.reset()
        selection = nil
        hiddenSuggestion = nil
        highlighted = 0
    }
}

/// A rename's draft is observed only by the row being edited. Page state
/// still publishes begin/commit/cancel, but typing and caret movement do not
/// invalidate the page, other rows, or the kept pager pages.
@MainActor
final class TasksTitleDraftState: ObservableObject {
    @Published var text = TaskAddBarText()
    @Published var caret: Int?
}

/// The Tasks page's state and every action it takes. All changes go through
/// `AtticLibrary`, so each is one undoable step in the Tasks history (the
/// same route ⌘Z, the toast and agents use). Lives as long as the panel
/// (the shell keeps it in `TasksPageState`), so switching pages keeps what
/// was typed, selected and expanded.
@MainActor
final class TasksPageModel: ObservableObject, StoredListInputOwner {
    /// Declared here, so a `@Published` on this class sends nothing: every published value is `@StoredThenSent`.
    let objectWillChange = ObservableObjectPublisher()
    private static let live = NSHashTable<TasksPageModel>.weakObjects()

    /// Quit must drain the visible acknowledgement before approving exit,
    /// including models retained by a pulled-out page. Other stores are unrelated.
    static func prepareForTermination(in store: TaskStore) -> Bool {
        var ready = true
        for model in live.allObjects where model.store.container === store.container {
            let failures = model.acknowledgementFailures
            model.settlePendingCompletionAcknowledgements()
            if model.acknowledgementFailures != failures { ready = false }
        }
        return ready
    }

    /// The same as `prepareForTermination`: a task is saved with its files
    /// in one save, so nothing of a submission is left to await.
    static func prepareForTerminationDurably(in store: TaskStore) async -> Bool {
        prepareForTermination(in: store)
    }

    /// This draft's file batches being copied into the attachment store,
    /// and the copies made (`TasksComposerFiles.swift`).
    var composerPreparations: [UUID: Task<[TaskImageReference]?, Never>] = [:]
    var composerPrepared: [UUID: [TaskImageReference]] = [:]
    var composerPreparationTail: Task<[TaskImageReference]?, Never>?

    /// A page model that goes ends its draft's files as the strip's × does:
    /// Attic's staged copies and the copies running or made.
    isolated deinit {
        addBarState.files.forEach { $0.staging.discard() }
        endComposerCopies()
    }

    let library: AtticLibrary
    var store: TaskStore { library.tasks }
    var services: TasksPageServices

    /// The tab shown. Published after it is stored, never before
    /// (host-boundary.md §5.1, TAB-STALL): `@Published` sends its change
    /// before the store, and with the page's tabs in hosts of their own a
    /// switch made by code inside `withAnimation` sometimes flushed the
    /// graph inside that send. The page's body then read the old tab, was
    /// marked clean, and the tab bar, the search field and the shown tab
    /// stayed behind (hb-ab2 run 4: `Published.subscript.setter` →
    /// `ObservableObjectPublisher.send` → `GraphHost.flushTransactions` →
    /// `TasksPage.body`). Sent after the store, a flush in the send reads
    /// the new tab.
    @StoredThenSent var tab: TasksTab = .now {
        willSet {
            #if DEBUG
            TasksPageRenderProbe.settingTab = newValue
            #endif
            // The model lets go of its copy of the leaving tab's row focus
            // (the trunk's "the last page's row keeps no claim"). Nothing
            // writes a row focus state here (host-boundary.md §5.1,
            // KB-CLAIM-RACE): the leaving host gives the keyboard up and its
            // rows' focus state goes nil with it.
            if newValue != tab, keyboardFocus?.page == tab.rawValue {
                keyboardFocus = nil
                keyboardFocusSelectionRevision = nil
            }
            // The arriving tab's rows are brought up to its list before the
            // send, so its first frame thaws them as the model holds them
            // (a send can flush the graph: TAB-STALL above).
            if newValue != tab { syncRowStates(arriving: newValue) }
        }
        didSet {
            // Remembered across relaunch (L7), where the page has a memory.
            if tab != oldValue {
                memory?.savePage(tab)
                // Another page's rows: the list looks again for the row
                // under the pointer (`TasksPointer.updateHover`).
                rowPointer?.scheduleHoverUpdate()
            }
            #if DEBUG
            TasksPageRenderProbe.settingTab = nil
            #endif
        }
    }
    /// Stored only when it changes (`skipsEqual`): ↓ held at the last row,
    /// ⇧↓ at the edge, a click on the selected row or on empty space with
    /// nothing selected store the selection it already is, and a send would
    /// run the page's body and re-check every drawn cell for no change
    /// (SPEED-SELECTION-SETTER-SENDS-UNCHANGED).
    @StoredThenSent(skipsEqual: true) private(set) var selection: Set<UUID> = [] {
        // Before the store: a body run inside the send reads the revision
        // that goes with the selection it reads.
        willSet { if newValue != selection { selectionRevision += 1 } }
        // After it: the row states derive from the stored selection.
        didSet { if selection != oldValue { rowStatesChanged(selection.symmetricDifference(oldValue), runs: true) } }
    }
    private var selectionRevision = 0
    private var keyboardFocusSelectionRevision: Int?
    /// The row a Shift-extension grows from (readable for the tests).
    private(set) var selectionAnchor: UUID?
    /// Rows whose quick look is open (remembered per row for the session).
    @StoredThenSent(listInput: true) private(set) var expanded: Set<UUID> = [] {
        didSet { if expanded != oldValue { rowStatesChanged(expanded.symmetricDifference(oldValue), runs: true) } }
    }
    @StoredThenSent private(set) var editingTitleID: UUID? {
        didSet { if editingTitleID != oldValue { rowStatesChanged([oldValue, editingTitleID]) } }
    }
    /// The title being edited, with its shorthand (owner fix 4): what is
    /// typed as `#tag`, a date or `!` becomes a chip and applies on save.
    let titleDraft = TasksTitleDraftState()
    var titleEdit: TaskAddBarText {
        get { titleDraft.text }
        set { titleDraft.text = newValue }
    }
    var titleEditCaret: Int? {
        get { titleDraft.caret }
        set { titleDraft.caret = newValue }
    }
    /// The title editor's undo history, text and pieces together (round 4).
    var titleHistory = TaskDraftHistory()

    /// The title editor's whole selection (for its undo history only).
    var titleEditSelection: NSRange?
    var titleEditCurrentSelection: NSRange? { TaskDraftHistory.selection(titleEditSelection, caret: titleEditCaret) }

    func undoTitleEdit() -> (text: String, selection: NSRange)? {
        guard let entry = titleHistory.undo(current: titleEdit, selection: titleEditCurrentSelection) else { return nil }
        applyTitle(entry)
        return (entry.text.text, entry.selection)
    }

    func redoTitleEdit() -> (text: String, selection: NSRange)? {
        guard let entry = titleHistory.redo(current: titleEdit, selection: titleEditCurrentSelection) else { return nil }
        applyTitle(entry)
        return (entry.text.text, entry.selection)
    }

    private func applyTitle(_ entry: TaskDraftHistory.Entry) {
        titleEdit = entry.text
        titleEditCaret = entry.selection.location
        titleEditSelection = entry.selection
    }
    /// The plain text being edited.
    var editingTitle: String {
        get { titleEdit.text }
        set { titleEdit.text = newValue }
    }
    /// A title, subtask or paste whose save failed: the text stays where it
    /// was typed and the row offers "Not saved · Retry" until a save works.
    @StoredThenSent private(set) var failedSave: FailedSave? {
        didSet { if failedSave != oldValue { rowStatesChanged([oldValue?.rowID, failedSave?.rowID]) } }
    }

    enum FailedSave: Equatable {
        case title(UUID)
        case newSubtask(UUID)
        case paste

        /// The row whose "Not saved" line it is.
        var rowID: UUID? {
            switch self {
            case let .title(id), let .newSubtask(id): id
            case .paste: nil
            }
        }
    }
    @StoredThenSent private(set) var newSubtaskParentID: UUID? {
        didSet { if newSubtaskParentID != oldValue { rowStatesChanged([oldValue, newSubtaskParentID]) } }
    }
    let subtaskDraft = TasksSubtaskDraftState()
    var newSubtaskTitle: String {
        get { subtaskDraft.newTitle }
        set { subtaskDraft.newTitle = newValue }
    }
    /// A quick-look subtask being renamed in place (round 10), its text,
    /// and whether its save failed ("Not saved · Retry").
    @StoredThenSent var renamingSubtaskID: UUID? {
        // Its row is whichever lists the subtask: every live row is asked.
        didSet { if renamingSubtaskID != oldValue { rowStatesChanged(nil) } }
    }
    /// A rename belongs to the quick look it opened in. A move elsewhere
    /// cannot leave its editor holding that original page's keys.
    var renamingSubtaskParentID: UUID? {
        didSet { if renamingSubtaskParentID != oldValue { rowStatesChanged([oldValue, renamingSubtaskParentID]) } }
    }
    var subtaskRename: String {
        get { subtaskDraft.rename }
        set { subtaskDraft.rename = newValue }
    }
    @StoredThenSent var subtaskRenameFailed = false {
        didSet { if subtaskRenameFailed != oldValue { rowStatesChanged(nil) } }
    }
    /// The subtask line that has the keyboard (round 10b). Not published: it
    /// only steers which row a shortcut targets, and never redraws.
    var focusedSubtaskID: UUID?
    /// The task row that has the keyboard: the page's focus, copied here as
    /// it changes so the rows' cells read it as they draw (deep review
    /// P2-04). Not published: the rows of the old and the new focus are
    /// told through their row states (slice 1b).
    var keyboardFocus: AtticRowFocusID? {
        didSet { if keyboardFocus != oldValue { rowStatesChanged([oldValue?.id, keyboardFocus?.id]) } }
    }

    /// Each listed row's state, per tab (slice 1b, `TasksRowState`): made
    /// when its cell first builds, dropped when its row leaves the tab's
    /// list. One entry per (tab, id): a task's physical replicas (one UUID)
    /// are one row in the list, so one state.
    private var rowStates: [TasksTab: [UUID: TasksRowState]] = [:]
    /// Each tab's row states dropped so far, counted. A mounted cell takes
    /// its state only when the list body runs, and the body runs only when
    /// its key changes, so the count is in the key (`TasksListBodyKey`): a
    /// row that leaves and comes back before a frame lists the same ids,
    /// but its cell still holds the dropped state and must take the new one
    /// (PR 92 review, Fable finding 1).
    private var rowStateDrops: [TasksTab: UInt64] = [:]
    /// Each tab's list builds (`keep`, Done's days), counted, and the build
    /// its row states were last brought up to. A list read only builds and
    /// counts; it never writes a row state (PR 48 round 3: a read can run in
    /// a body, and a write there aborts the view update). The states catch
    /// up in `syncRowStates`, outside any view update.
    private var rowListBuilds: [TasksTab: UInt64] = [:]
    private var rowStatesBuild: [TasksTab: UInt64] = [:]
    /// A row-state sync is queued (`queueRowStateSync`).
    private var rowStateSyncQueued = false
    /// Done log loads running (one calls another): the sync and the
    /// announcement wait for the outermost to end (`doneLogLoadEnded`).
    private var doneLogLoadDepth = 0
    /// `syncRowStates` is running: the lists it builds queue nothing.
    private var rowStateSyncing = false
    #if DEBUG
    /// Tabs a drawn cell read while their states were behind their list:
    /// the catch-up that follows came a frame late.
    private var rowStatesDrawnBehind: [TasksTab: String] = [:]
    /// The inputs the last build of each list was for.
    private var rowListBuildReason: [TasksTab: String] = [:]
    /// The call that last built each tab's list outside a sync (return
    /// addresses, cheap to take). Named only in a late catch-up's route, so
    /// a late frame says which pass or read built the list before its rows
    /// were brought up (PR 48 takeover: CI's ten named only "revision").
    private var rowListBuiltOutsideASyncBy: [TasksTab: [NSNumber]] = [:]
    #endif
    #if DEBUG
    /// The state each mounted cell holds (the oracle's second check).
    private var rowStateMounts: [ObjectIdentifier: RowStateMount] = [:]
    private var rowStateCheckQueued = false
    #endif

    /// Shared by native focus observation and the headless regression tests.
    func receiveKeyboardFocus(_ focus: AtticRowFocusID?, keyboardDriving: Bool) {
        if let focus, focus.page == tab.rawValue, keyboardDriving,
           selection.count == 1, !selection.contains(focus.id) { selectOnly(focus.id) }
        keyboardFocus = focus
        keyboardFocusSelectionRevision = focus?.page == tab.rawValue && keyboardDriving ? selectionRevision : nil
    }

    /// The cursor a prune cleared because its row left the list (a held
    /// completion's release): the list's succession reads it once.
    var departingCursor: AtticRowFocusID?

    func keyboardRow(focused: UUID?, visible: [UUID]) -> UUID? {
        let live = Set(visible)
        let selected = selection.intersection(live)
        let focusIsLater = keyboardFocus?.id == focused && keyboardFocus?.page == tab.rawValue
            && keyboardFocusSelectionRevision == selectionRevision
        if let focused, live.contains(focused), focusIsLater || selected.isEmpty || selected.contains(focused) { return focused }
        return selected.count == 1 ? selected.first : nil
    }
    /// Finished rows held where they were for about a second, with the
    /// list and index they held (spec: "stays in place, then slides").
    @StoredThenSent(listInput: true) private(set) var held: [UUID: HeldPlace] = [:]
    /// A row can acknowledge a press before its family transaction runs.
    /// Retain the intent until that transaction has settled, including failure.
    private var completingAfterAcknowledgement: [(id: UUID, settled: (CommandOutcome) -> Void)] = []
    /// Transient value copies for a command awaiting its durable family
    /// transaction. The store's SwiftData instances are never modified by
    /// this preview, so rollback only removes the copies.
    private var acknowledgedRows: [UUID: TaskRecord] = [:]
    private var acknowledgedDeleted: Set<UUID> = []
    private var acknowledgedCreated: [TaskRecord] = []
    @StoredThenSent(listInput: true) private(set) var acknowledgementRevision: UInt64 = 0
    private var acknowledgedTaskCommand: (() -> Bool)?
    /// Includes failures from commands that reenter settlement to preserve Undo order.
    private var acknowledgementFailures: UInt64 = 0
    private var acknowledgedTaskToken: UUID?

    struct HeldPlace: Equatable {
        let tab: TasksTab
        let index: Int
        /// The list the row was drawn in when it was held: `index` is a
        /// place in that list only (PR 30 ruling).
        var list: HeldList? = nil
    }

    /// What decides which rows a page draws, and in what order: its view,
    /// its Find query, its tag picks and its folded groups.
    struct HeldList: Equatable {
        let view: TasksViewOptions
        let search: String
        let tag: TagPicks
        let folded: Set<String>
    }

    /// Whether Now's "Completed today" shows its rows (remembered for the
    /// session: the model lives as long as the panel).
    @StoredThenSent(listInput: true) var completedTodayExpanded = false
    /// A row is being dragged on Now (Adaptive picks, "Drag a task into
    /// another day"): Today and Tomorrow show as empty headers to drop
    /// under. Set when the drag lifts and cleared when it ends.
    @StoredThenSent(listInput: true) var dayDragLive = false
    /// Today's next event (`TasksNextEventFeed`), shown at the top of Now's
    /// Today; nil without Calendar access, with the switch off, or with no
    /// event still ahead today.
    @StoredThenSent(listInput: true) var nextEvent: TasksNextEvent? = nil
    /// The date groups folded, per page (the owner's panel design: a
    /// header's click folds or unfolds its group).
    @StoredThenSent(listInput: true) private(set) var foldedGroups: [TasksTab: Set<String>] = [:]

    func folded(on tab: TasksTab) -> Set<String> { foldedGroups[tab] ?? [] }

    /// The next event as `tab` shows it: on Now only, and not while Find or
    /// a tag chip narrows the list (the design's `nextToday` rule).
    func nextEvent(on tab: TasksTab) -> TasksNextEvent? {
        guard tab == .now, let nextEvent, trimmedQuery(for: tab).isEmpty, tagPicks(on: tab).isEmpty else { return nil }
        return nextEvent
    }

    /// The next event's row: that day on the Calendar page.
    func openNextEvent() {
        guard let day = nextEvent(on: .now)?.day else { return }
        services.openCalendarDay?(day)
    }

    /// Giving a Later task a date moves it to Now under that day (the
    /// store's rule), and the page follows it there, as the design does.
    func followDatedOutOfLater(_ ids: [UUID]) {
        guard tab == .backlog, ids.contains(where: { store.record(withID: $0)?.listedStatus == .todo }) else { return }
        let keep = selection
        select(tab: .now)
        guard self.tab == .now else { return }
        for id in keep where store.record(withID: id) != nil { selection.insert(id) }
    }

    func foldAllGroups(_ keys: [String], folded: Bool, on tab: TasksTab) {
        var set = foldedGroups[tab] ?? []
        if folded { set.formUnion(keys) } else { set.subtract(keys) }
        foldedGroups[tab] = set
        if folded { pruneInvisibleSelection(on: tab) }
    }

    func toggleGroup(_ key: String, on tab: TasksTab) {
        var set = foldedGroups[tab] ?? []
        if set.contains(key) { set.remove(key) } else { set.insert(key) }
        foldedGroups[tab] = set
        if set.contains(key) { pruneInvisibleSelection(on: tab) }
    }

    /// A fold, filter, completion, or edit can remove a row from the current
    /// page. Don't leave a hidden row selected or holding keyboard shortcuts.
    func pruneInvisibleSelection(on tab: TasksTab) {
        guard self.tab == tab else { return }
        guard !selection.isEmpty || keyboardFocus?.page == tab.rawValue else { return }
        let visible = Set(tab == .done
            ? doneDays().flatMap { $0.rows.map(\.id) }
            : rows(for: tab).map(\.id))
        if !selection.isSubset(of: visible) {
            selection.formIntersection(visible)
            if let anchor = selectionAnchor, !selection.contains(anchor) {
                selectionAnchor = selection.first
            }
        }
        if let focus = keyboardFocus, focus.page == tab.rawValue, !visible.contains(focus.id) {
            departingCursor = focus
            receiveKeyboardFocus(nil, keyboardDriving: false)
        }
    }
    /// Search (the menu-bar item) asked for the Done page's search field;
    /// the page puts the keyboard there and clears it.
    @StoredThenSent var pendingSearchFocus = false
    /// A date group (or a Done day) folding or unfolding, while it turns
    /// (fix round 2, `TasksFoldTurn`). Published on the model, as the
    /// folds themselves are, because the pager rebuilds its pages for the
    /// model's changes and not for the page's own state (on the Air a fold
    /// kept in the page's state jumped closed and an unfold stayed closed).
    @StoredThenSent var foldTurn: TasksFoldTurn?
    /// What is typed in the add bar, kept apart from the page's published
    /// state: typing redraws the bar, not the list.
    let addBarState = TasksAddBarState()
    var addBar: TaskAddBarText {
        get { addBarState.text }
        set { addBarState.text = newValue }
    }
    var addBarCaret: Int? {
        get { addBarState.caret }
        set { addBarState.caret = newValue }
    }
    @StoredThenSent var pasteOffer: TaskPasteOffer?
    /// The applied result query. Typing lives in its own small field state
    /// so it does not invalidate the page and its rows on every key; the
    /// applied query and its results are published to the Done page alone
    /// (`doneResults`), so the first results do not redraw the whole page.
    var doneSearch = "" {
        didSet {
            doneSearchTask?.cancel()
            // Done's list is built from the query: its drawn rows catch up
            // before either send below, as a list input's do (a send can
            // run the Done page, which reads the list).
            if doneSearch != oldValue { listInputWillBeSent() }
            doneSearchInput.replace(doneSearch)
            doneResults.objectWillChange.send()
        }
    }
    let doneSearchInput = TasksDoneSearchInput()
    /// What the Done page shows for its query: `doneSearch`, the loaded log
    /// and its paging state. Only the Done page and Done's query watcher
    /// observe it, not the Tasks page (the results frame: CI measured
    /// 86–116 ms when the whole page redrew for the first results).
    let doneResults = TasksDoneResults()
    private var doneSearchTask: Task<Void, Never>?

    func typeDoneSearch(_ text: String, nativeEdit: Bool = false) {
        // Native edits already changed the editor. Keyboard fallback letters
        // must publish to the input view so the next native edit retains them.
        if nativeEdit { doneSearchInput.edit(text) }
        else { doneSearchInput.replace(text) }
        doneSearchTask?.cancel()
        doneSearchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.flushDoneSearchInput()
        }
    }

    /// Keyboard navigation must use the latest field text, including a
    /// query typed just before Down; Escape/programmatic searches cancel
    /// a pending publication through doneSearch's setter above.
    func flushDoneSearchInput() {
        doneSearchTask?.cancel()
        let query = doneSearchInput.text
        if doneSearch != query { doneSearch = query }
        loadDoneLogIfNeeded()
    }
    /// Now's and Later's Find, per page (follow-up part 2, item 6; Done's
    /// is `doneSearch`). Read through `searchQuery(for:)`.
    @StoredThenSent(listInput: true) var listSearch: [TasksTab: String] = [:]
    /// Now's and Later's View Options, per page (item 6); a page with the
    /// default view has none. Read through `viewOptions(for:)`.
    @StoredThenSent(listInput: true) var viewOptionsByTab: [TasksTab: TasksViewOptions] = [:]
    /// The tags picked in the tag bar (owner, 2026-10-28; several since
    /// Accepted 2026-11-13, 2B), shared by Now, Backlog and Done (T6), for
    /// the app's session (not remembered across launches). None is All.
    @StoredThenSent(listInput: true) var tagPicks: TagPicks = .none {
        // Done draws from its own results (T6). A shared tag change while
        // Now or Later is active must not wake the retained offscreen Done
        // list; opening Done reads the current tags and rebuilds its cache.
        didSet { if tagPicks != oldValue && tab == .done { doneResults.objectWillChange.send() } }
    }
    /// Bumped when the library's tags change (their order, a rename): the
    /// tag chips are rebuilt.
    var tagInventoryRevision: UInt64 = 0
    /// The tag chips, built once per change (`tagChips()`).
    var tagChipsCache: (revision: UInt64, inventory: UInt64, tags: [String])?
    /// Find's counts on the other tabs (T3), built once per query, tag and
    /// change (`searchMatchesElsewhere(from:)`).
    var elsewhereCountsCache: (key: TasksElsewhereKey, counts: [TasksElsewhereCount])?
    /// Where the page and the views are remembered across relaunch (L7).
    var memory: TasksPageMemory?
    /// Loaded pages of the Done log (lazily, a page at a time). Published
    /// through `doneResults`, as `doneSearch` is.
    private(set) var doneLogTasks: [TaskRecord] = [] {
        didSet { doneLogVersion &+= 1; doneResultsChanged() }
    }
    /// Moves at every write of the loaded Done log's records or their families (PR 98 fix round
    /// 2). They are values now: a save no longer changes them in place, and a reload puts fresh
    /// records under the same ids. So the Done list and page token key on this, not the ids: a
    /// list built at the save's revision moment, from the records loaded before it, is built
    /// again once the reload brings the saved ones.
    private var doneLogVersion: UInt64 = 0
    private(set) var doneLogHasMore = false {
        didSet { doneResultsChanged() }
    }
    /// A Done log read failed (Astra 18): what was loaded stays, and the
    /// page offers "Couldn't load more · Retry" instead of claiming there
    /// is nothing more.
    private(set) var doneLogFailure: String? {
        didSet { doneResultsChanged() }
    }
    /// The loaded pages changed inside a load and `doneResults` has not
    /// said so yet (`doneResultsChanged`).
    private var doneResultsUnsent = false
    /// The loaded Done log tasks' subtasks, read with their page (Astra 19):
    /// an archived row shows its checklist from its archived family.
    private var doneLogChildren: [UUID: [TaskRecord]] = [:] {
        didSet { doneLogVersion &+= 1 }
    }
    private var doneLogQuery: String?
    /// The tag the loaded Done log pages were read for (T6).
    private var doneLogTag: TagPicks?
    private var doneLogRevision: UInt64?
    private var doneLogCursor = TaskStore.DoneLogCursor()
    /// The tasks the store's saves named since the loaded pages were read
    /// (`doneLogRevision`); nil once a save named none (a full reload, an
    /// uncertain change). F4 and TA-04: only the loaded families these touch
    /// are read again.
    private var doneLogChangedIDs: Set<UUID>? = []
    /// The store's context the loaded pages were read through
    /// (`TaskStore.contextGeneration`).
    private var doneLogContextGeneration: UInt64?
    /// An edit asked for the loaded pages again (`reloadDoneLogAfterEdit`).
    private var doneLogNeedsRead = false
    /// Each loaded subtask's parent, for a save that names only the subtask.
    private var doneLogParentByChild: [UUID: UUID] = [:]
    /// The loaded pages are as the store is now.
    private var doneLogIsCurrent: Bool { doneLogRevision == store.revision && !doneLogNeedsRead }

    var dateEnvironmentDidPublish: ((Notification) -> Void)?
    /// Resolve the calendar when shorthand is used: the retained page can
    /// outlive a system time-zone change or a change in the injected calendar.
    var parser: TaskTextParser {
        TaskTextParser(calendar: services.calendar(), locale: services.locale, now: services.now)
    }
    /// Where the page's Undo toast shows: the shell's one toast host (the
    /// panel supplies its own; the page alone gets a private one).
    let toasts: PanelToastCenter
    private var holdTasks: [UUID: Task<Void, Never>] = [:]
    private var cancellables: Set<AnyCancellable> = []
    private var pruneQueued = false
    /// Nil means at least one unknown/full store revision was published.
    private var pendingPruneChangedIDs: Set<UUID>? = []
    #if DEBUG
    private(set) var selectionPruneExecutions = 0
    #endif

    /// About three screens of the Done log: more load as its last row
    /// comes on screen. Each search hydrates one page in the keystroke's
    /// budget (16 ms with matching and grouping), and 80 rows took a third
    /// of it on a CI runner (PR prep: 16.0–16.4 ms queries at 80).
    static let doneLogPageSize = 40

    init(library: AtticLibrary, services: TasksPageServices = TasksPageServices(), toasts: PanelToastCenter? = nil,
         memory: TasksPageMemory? = nil) {
        self.library = library
        self.services = services
        self.toasts = toasts ?? PanelToastCenter()
        self.memory = memory
        Self.live.add(self)
        Publishers.MergeMany(DatePresentationEnvironment.notifications.map {
            NotificationCenter.default.publisher(for: $0)
        }).sink { [weak self] notification in
            DispatchQueue.main.async { [weak self] in
                // The day, the clock or the calendar moved: the drawn rows
                // catch up before the send, as a list input's do.
                self?.syncRowStates()
                self?.objectWillChange.send()
                self?.cellUpdates.objectWillChange.send()
                self?.dateEnvironmentDidPublish?(notification)
            }
        }.store(in: &cancellables)
        // A task that left the list (deleted, cleaned up) leaves the
        // selection and the quick look too.
        //
        // The store's change reaches the drawn rows before anything can draw
        // it (PR 48 takeover). Not from `$revision`: that sends in willSet,
        // after the store's own `objectWillChange`, and SwiftUI runs bodies
        // inside a send or as soon as the store's call returns (another
        // transaction's send, a window laid out on demand), before a block
        // queued on the run loop. The store names two moments instead:
        // `.willSend`, its tasks and data revision final and nothing sent
        // for the revision yet (`tasks`' own send has gone out, the lists'
        // key not moved), when the lists built from them catch up; and
        // `.stored`, when
        // the lists built from `revision` itself do (Done's, a searched
        // tab's). Between a value the lists are built from moving and its
        // catch-up the store sends nothing and calls nobody else.
        library.tasks.revisionMoments
            .sink { [weak self] moment in
                guard let self else { return }
                if moment == .willSend {
                    self.noteRowsChanged(self.store.revisionChangedTaskIDs)
                    self.noteDoneLogChanged(self.store.revisionChangedTaskIDs)
                    self.invalidateRowProjections(changedIDs: self.store.revisionChangedTaskIDs)
                    self.queuePruneMissing(changedIDs: self.store.revisionChangedTaskIDs)
                }
                self.syncRowStates()
            }
            .store(in: &cancellables)
        // Row states follow their lists (PR 48 round 3): whatever a list is
        // built from reaches the rows through one sync per change, made
        // outside any view update (`queueRowStateSync`). The model's sends
        // (every published value, the date sink's, a dropped list's), the
        // store's revision above and Done's results.
        objectWillChange
            .sink { [weak self] _ in self?.queueRowStateSync() }
            .store(in: &cancellables)
        doneResults.objectWillChange
            .sink { [weak self] _ in self?.queueRowStateSync() }
            .store(in: &cancellables)
        // The pager's drawn pages are not queued (PR 48 takeover): a tab the
        // span is about to draw has its rows brought up as the span is
        // stored, before its send, as a list input's are (`TasksPagerSpan`).
        pagerSwipe.span.pagesWillBeDrawn = { [weak self] in self?.syncRowStates() }
        library.tags.inventoryChanges
            .sink { [weak self] in
                self?.tagInventoryRevision &+= 1
                self?.objectWillChange.send()
                DispatchQueue.main.async { self?.pruneTagPicks() }
            }
            .store(in: &cancellables)
        // A rename or merge of a picked tag: the pick follows it.
        library.tags.renames
            .sink { [weak self] change in
                guard let self else { return }
                let next = self.tagPicks.renaming(change.sources, to: change.target)
                if next != self.tagPicks { self.tagPicks = next }
            }
            .store(in: &cancellables)
        // Slice 2: a family's files moved into its note (or back).
        // `@Published` sends in its willSet, before the new statuses are
        // stored: the key moves, the rows catch up and the page is told only
        // once they are (PR 48 round 3 review P1-1), as the date sink does.
        library.tasks.fileMigration.$statuses.dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.noteOwnersRevision &+= 1
                    self.syncRowStates()
                    self.objectWillChange.send()
                }
            }
            .store(in: &cancellables)
        // A subtask moved, or a move undone or redone (from here or the
        // shared history): the open quick look takes the new order.
        library.subtaskOrderChanges
            .sink { [weak self] parentID in self?.releaseQuickLookOrder(of: parentID) }
            .store(in: &cancellables)
        // `$revision` publishes before the history changes: check after it.
        library.undo.$revision
            .sink { [weak self] _ in DispatchQueue.main.async { self?.dismissToastIfSuperseded() } }
            .store(in: &cancellables)
        // The page and the views it was left with (L7).
        if let memory {
            tab = memory.page ?? .now
            viewOptionsByTab = memory.viewOptions
            scrollOffsets = memory.scrollOffsets
        }
    }

    // MARK: - Lists

    private var today: DueDay { DueDay(date: services.now(), calendar: services.calendar()) }
    private var dateEnvironment: DatePresentationEnvironment {
        DatePresentationEnvironment(calendar: services.calendar(), locale: services.locale)
    }

    func rowModel(for task: TaskRecord, match: String? = nil) -> TasksListRow {
        #if DEBUG
        rowProjectionBuildCount += 1
        #endif
        let subtasks = rowSubtasks(of: task)
        let open = expanded.contains(task.id)
        var model = TaskRowPresentation.row(for: task, subtasks: subtasks, today: today,
                                            calendar: services.calendar(), locale: services.locale)
        // The tick is the acknowledgement of the press. The durable store
        // can be slow; a failed save cancels the hold and restores this row.
        if held[task.id] != nil, task.status != .done { model.state = .done }
        // Find's matches are marked in the title (item 6, as on Done). A
        // row that matched on its tags or text alone marks nothing, so it
        // holds no query: a keystroke that marks nothing new in its title
        // leaves the row's value as it was, and its cell is not run.
        if let match, !match.isEmpty {
            model.titleMatch = match
            if model.titleMatchRanges.isEmpty { model.titleMatch = nil }
        }
        // Phase 3 (`p3-06`, D11): the note glyph after the subtask count.
        model.hasPage = noteOwners.contains(task.id)
        // Slice 2 (§ 2.4, D11): a family whose files are in its note shows
        // no paperclip, unless Earlier files remain; others as on main.
        let files = store.fileMigration.rowFiles(for: task)
        model.attachments = files.count
        // The owner's panel design: the files as tiles, all of them (the
        // strip scrolls sideways when they overflow).
        model.tileFiles = files
        return TasksListRow(
            id: task.id,
            model: model,
            status: task.listedStatus,
            subtasks: open ? quickLookSubtasks(of: task.id, subtasks).map { AtticSubtaskModel(id: $0.id, title: $0.title, isDone: $0.status == .done) } : [],
            due: task.dueDay
        )
    }

    /// The subtasks a row shows: an archived row's from its loaded family.
    private func rowSubtasks(of task: TaskRecord) -> [TaskRecord] {
        if task.doneLoggedAt != nil {
            // Archived families are loaded with the page. Looking these up
            // in the live-family index needlessly builds all active tasks.
            return doneLogChildren[task.id] ?? []
        } else if store.parentRecord(of: task) != nil {
            return []
        } else if store.record(withID: task.id) != nil {
            return store.subtaskRecords(of: task.id)
        } else {
            // A Done log task: its family left the list with it.
            return doneLogChildren[task.id] ?? []
        }
    }

    private struct RowsKey: Equatable {
        let tab: TasksTab
        let revision: UInt64
        let acknowledgementRevision: UInt64
        let noteOwners: UInt64
        let held: [UUID: HeldPlace]
        let expanded: Set<UUID>
        let completedExpanded: Bool
        let today: DueDay
        let dateEnvironment: DatePresentationEnvironment
        let view: TasksViewOptions
        let search: String
        let tag: TagPicks
        let folded: Set<String>
        let nextEvent: TasksNextEvent?
        /// A row is being dragged on Now: Today and Tomorrow show.
        let dayDrag: Bool

        #if DEBUG
        /// The inputs that differ (the late catch-up's report).
        func changes(from old: RowsKey) -> String {
            let fields: [(String, Bool)] = [
                ("revision", revision != old.revision), ("acknowledgement", acknowledgementRevision != old.acknowledgementRevision),
                ("noteOwners", noteOwners != old.noteOwners), ("held", held != old.held), ("expanded", expanded != old.expanded),
                ("completedToday", completedExpanded != old.completedExpanded), ("today", today != old.today),
                ("dateEnvironment", dateEnvironment != old.dateEnvironment), ("view", view != old.view),
                ("search", search != old.search), ("tag", tag != old.tag), ("folded", folded != old.folded),
                ("nextEvent", nextEvent != old.nextEvent), ("dayDrag", dayDrag != old.dayDrag)
            ]
            return fields.filter(\.1).map(\.0).joined(separator: "+")
        }
        #endif

        /// Everything but the store's data and the holds is the same.
        func sameList(as other: RowsKey) -> Bool {
            tab == other.tab && acknowledgementRevision == other.acknowledgementRevision && noteOwners == other.noteOwners
                && expanded == other.expanded && completedExpanded == other.completedExpanded && today == other.today
                && dateEnvironment == other.dateEnvironment && view == other.view && search == other.search && tag == other.tag
                && folded == other.folded && nextEvent == other.nextEvent && dayDrag == other.dayDrag
        }
    }

    /// What a page shows (round 11): it changes when the page's own rows
    /// could have, not when the model changes elsewhere (a selection, a
    /// keystroke). Tests read it to check what a change touches. The pager
    /// does not build it: a page kept built but not drawn is frozen whatever
    /// changed, and catches up when it is drawn again (`TasksKeptPage`).
    struct PageToken: Equatable {
        let tab: TasksTab
        let revision: UInt64
        let acknowledgementRevision: UInt64
        let noteOwners: UInt64
        let held: [UUID: HeldPlace]
        let expanded: Set<UUID>
        let completedExpanded: Bool
        let today: DueDay
        let dateEnvironment: DatePresentationEnvironment
        /// Done's loaded records (`doneLogVersion`).
        let doneLog: UInt64
        let search: String
        /// Now's and Later's view (item 6).
        let view: TasksViewOptions
        /// The chosen tag chip (Now and Later).
        let tag: TagPicks
        /// The date groups folded on this page.
        let folded: Set<String>
        /// The next event at the top of Today (Now only).
        let nextEvent: TasksNextEvent?
        /// A row is being dragged on Now (its Today and Tomorrow show).
        let dayDrag: Bool
        /// Whether this page is the one that answers the user (the tab
        /// shown, on screen): it gains and loses editors, focus and popovers
        /// with it (round 12).
        let owner: Bool
    }

    #if DEBUG
    /// How many page tokens were built (the pager's warm-page guard).
    private(set) var pageTokenBuildCount = 0
    func resetPageTokenBuildCount() { pageTokenBuildCount = 0 }
    #endif

    func pageToken(_ tab: TasksTab) -> PageToken {
        #if DEBUG
        pageTokenBuildCount += 1
        #endif
        return PageToken(tab: tab, revision: searchQuery(for: tab).isEmpty ? store.taskDataRevision : store.revision, acknowledgementRevision: acknowledgementRevision, noteOwners: noteOwnersRevision, held: held.filter { $0.value.tab == tab }, expanded: expanded,
                  completedExpanded: tab == .now && completedTodayExpanded, today: today, dateEnvironment: dateEnvironment,
                  doneLog: tab == .done ? doneLogVersion : 0, search: searchQuery(for: tab),
                  view: viewOptions(for: tab), tag: self.tab == tab ? tagPicks(on: tab) : .none,
                  folded: folded(on: tab), nextEvent: nextEvent(on: tab),
                  dayDrag: tab == .now && dayDragLive, owner: self.tab == tab && isPageShown)
    }

    /// Rows are rebuilt only when something they show changed: SwiftUI asks
    /// for them many times per change.
    private struct RowsSnapshot {
        let key: RowsKey
        let sections: TasksSections
        let rows: [TasksListRow]
        let entries: [TasksDateListEntry]
        let ids: [UUID]
        let idsByStatus: [TaskStatus: [UUID]]
        let eligibleIDs: Set<UUID>
        /// The clocks the date groups were ordered with (every task's).
        let dueTimes: [UUID: Int]
        var selectedForRuns: Set<UUID>?
        var expandedForRuns: Set<UUID>?
        var selectionRuns: [UUID: AtticSelectionRun] = [:]
        /// Each row's place in `rows` (the first replica's), and the
        /// entries as the list's body lays them out; both made in `keep`.
        var rowIndex: [UUID: Int] = [:]
        var skeleton: [TasksListSkeletonEntry] = []
    }

    private var rowsCache: [TasksTab: RowsSnapshot] = [:]
    /// The rows of each built list that store publications changed since
    /// it was built: a changed row, a changed task that may join it, and
    /// the row of a changed subtask. A list in `rowsChangeUnknown` had a
    /// publication without its ids. Read by `restated(_:to:)`.
    private var rowsChangedSinceBuild: [TasksTab: Set<UUID>] = [:]
    private var rowsChangeUnknown: Set<TasksTab> = []
    /// The store's data revision `noteRowsChanged` last ran for. The store
    /// moves its data revision before `$revision` subscribers run, in an
    /// order Combine does not promise, so a rows read in between must not
    /// take the change set as complete (PR 30 R-2).
    private var rowsChangesNotedRevision: UInt64?
    /// The order `buildRows` last gave each tab, held tasks where they were
    /// kept, and the list it was built for: where a held task stays in it.
    /// Kept apart from the rows cache, which other changes drop. Each build
    /// replaces it with the rows it built; only `buildRows` reads it, and
    /// it is never saved.
    private struct BuiltOrder {
        let list: HeldList
        let ids: [UUID]
    }
    private var rowsBuiltOrder: [TasksTab: BuiltOrder] = [:]
    private struct CachedRowProjection {
        let task: TaskRecord
        let row: TasksListRow
        let match: String?
        let day: DueDay
        let environment: DatePresentationEnvironment
        let noteOwnersRevision: UInt64
        let held: HeldPlace?
        let expanded: Bool
        /// The subtasks the row was built from (its "1/3" count and its quick look), as values.
        let children: [TaskRecord]
        var childIDs: Set<UUID> { Set(children.map(\.id)) }
    }
    private var rowProjections: [TasksTab: [UUID: CachedRowProjection]] = [:]
    /// An old parent still needs invalidating when a child moves away.
    private var rowProjectionParentByChild: [TasksTab: [UUID: UUID]] = [:]

    private func removeRowProjection(_ id: UUID, from tab: TasksTab) {
        guard let removed = rowProjections[tab]?.removeValue(forKey: id) else { return }
        for child in removed.childIDs where rowProjectionParentByChild[tab]?[child] == id {
            rowProjectionParentByChild[tab]?[child] = nil
        }
    }

    private func noteRowsChanged(_ changedIDs: Set<UUID>?) {
        rowsChangesNotedRevision = store.taskDataRevision
        for (tab, snapshot) in rowsCache {
            guard let changedIDs else { rowsChangeUnknown.insert(tab); continue }
            var rows: Set<UUID> = []
            for id in changedIDs {
                let parent = store.record(withID: id)?.parentID
                if parent == nil || snapshot.eligibleIDs.contains(id) { rows.insert(id) }
                if let parent { rows.insert(parent) }
                if let oldParent = rowProjectionParentByChild[tab]?[id] { rows.insert(oldParent) }
            }
            rowsChangedSinceBuild[tab, default: []].formUnion(rows)
        }
    }

    private func invalidateRowProjections(changedIDs: Set<UUID>?) {
        guard let changedIDs else {
            // A full reload names no ids. A kept row is used again only while its task's record
            // and its subtasks' records equal what it was built from (`projectedRow`), so a
            // reload that changed nothing rebuilds no row. Rows of tasks no longer listed go.
            for tab in Array(rowProjections.keys) {
                for id in Array((rowProjections[tab] ?? [:]).keys) where store.listedRecord(withID: id) == nil {
                    removeRowProjection(id, from: tab)
                }
            }
            return
        }
        guard !changedIDs.isEmpty else { return }
        for tab in Array(rowProjections.keys) {
            var affected = changedIDs
            for id in changedIDs {
                if let oldParent = rowProjectionParentByChild[tab]?[id] { affected.insert(oldParent) }
                if let newParent = store.record(withID: id)?.parentID { affected.insert(newParent) }
            }
            for id in affected { removeRowProjection(id, from: tab) }
        }
    }

    private func projectedRow(for task: TaskRecord, tab: TasksTab, match: String?) -> TasksListRow {
        let day = today
        let environment = dateEnvironment
        let open = expanded.contains(task.id)
        let hold = held[task.id]
        let children = rowSubtasks(of: task)
        if let cached = rowProjections[tab]?[task.id], cached.task == task, cached.children == children,
           cached.match == match, cached.day == day, cached.environment == environment,
           cached.noteOwnersRevision == noteOwnersRevision, cached.held == hold, cached.expanded == open {
            return cached.row
        }
        let row = rowModel(for: task, match: match)
        removeRowProjection(task.id, from: tab)
        rowProjections[tab, default: [:]][task.id] = CachedRowProjection(
            task: task, row: row, match: match, day: day, environment: environment,
            noteOwnersRevision: noteOwnersRevision, held: hold, expanded: open, children: children)
        for child in children { rowProjectionParentByChild[tab, default: [:]][child.id] = task.id }
        return row
    }
    #if DEBUG
    private(set) var selectionRunRebuildCount = 0
    private(set) var rowProjectionBuildCount = 0
    /// DEBUG count of row-list rebuilds (rows-cache misses) per tab, for the
    /// count guards in `TasksCountGuardTests`.
    private(set) var rowsCacheMissCount: [TasksTab: Int] = [:]
    /// Lists brought up to date by restating held rows in place.
    private(set) var rowsRestateCount: [TasksTab: Int] = [:]
    /// Test oracle: build every restated list in full as well and count
    /// any difference (the full build is then kept).
    static var checksRowsRestate = false
    private(set) var rowsRestateMismatches = 0

    func resetRowProjectionBuildCount() { rowProjectionBuildCount = 0 }
    /// Tests only: the order each tab's rows were last built in.
    var rowsBuiltOrderForTesting: [TasksTab: [UUID]] { rowsBuiltOrder.mapValues(\.ids) }
    #endif

    /// The rows a list shows, in order (the keyboard walks them): Now's
    /// open rows (in progress, then to do), then today's done rows when
    /// "Completed today" is open; Later's tasks. A task just finished
    /// holds its place for about a second.
    func rows(for tab: TasksTab) -> [TasksListRow] {
        cached(tab).rows
    }

    /// The open rows and today's done rows, apart (the page draws
    /// "Completed today" between them).
    func sections(for tab: TasksTab) -> TasksSections {
        cached(tab).sections
    }

    /// The flattened list's sibling entries change with its rows, folds and
    /// date groups, not with the selected row. Reuse their identities and
    /// reorder groups when a selection redraws the page.
    func listSnapshot(for tab: TasksTab) -> (rows: [TasksListRow], sections: TasksSections, entries: [TasksDateListEntry],
                                              ids: [UUID], idsByStatus: [TaskStatus: [UUID]], selectionRuns: [UUID: AtticSelectionRun]) {
        var snapshot = cached(tab)
        if snapshot.selectedForRuns != selection || snapshot.expandedForRuns != expanded {
            snapshot.selectionRuns = TasksSelectionRuns.make(ids: snapshot.ids, selected: selection, expanded: expanded)
            snapshot.selectedForRuns = selection
            snapshot.expandedForRuns = expanded
            rowsCache[tab] = snapshot
            #if DEBUG
            selectionRunRebuildCount += 1
            #endif
        }
        return (snapshot.rows, snapshot.sections, snapshot.entries, snapshot.ids, snapshot.idsByStatus, snapshot.selectionRuns)
    }

    /// The list's row ids alone (the pager tells a tab's host when they move).
    func listIDs(for tab: TasksTab) -> [UUID] { cached(tab).ids }

    /// The list's entries as its body lays them out: ids and headers only
    /// (`TasksListSkeletonEntry`).
    func listSkeleton(for tab: TasksTab) -> [TasksListSkeletonEntry] { cached(tab).skeleton }

    /// How many of the tab's row states were dropped (`rowStateDrops`).
    func rowStatesDropped(on tab: TasksTab) -> UInt64 { rowStateDrops[tab, default: 0] }

    /// A listed row and its selection run, by id (a cell building for the
    /// first time, or again after its list's body changed): the list as
    /// built now, not as the body last laid it out.
    func listRow(_ id: UUID, on tab: TasksTab) -> (row: TasksListRow, run: AtticSelectionRun)? {
        let runs = listSnapshot(for: tab).selectionRuns
        guard let snapshot = rowsCache[tab], let index = snapshot.rowIndex[id], snapshot.rows.indices.contains(index) else {
            return nil
        }
        return (snapshot.rows[index], runs[id] ?? .single)
    }

    /// File-drag hover uses the current snapshot's membership; it never
    /// walks the task list just because the pointer moved.
    func eligibleRowIDs(for tab: TasksTab) -> Set<UUID> { cached(tab).eligibleIDs }

    private func cached(_ tab: TasksTab) -> RowsSnapshot {
        #if DEBUG
        // Any row-state write made while this read runs is counted
        // (`TasksRowStateCounts.writesDuringListRead`): none is allowed.
        TasksRowStateCounts.listReadDepth += 1
        defer { TasksRowStateCounts.listReadDepth -= 1 }
        #endif
        let key = RowsKey(tab: tab, revision: trimmedQuery(for: tab).isEmpty ? store.taskDataRevision : store.revision, acknowledgementRevision: acknowledgementRevision, noteOwners: noteOwnersRevision, held: held.filter { $0.value.tab == tab }, expanded: expanded,
                          completedExpanded: tab == .now && completedTodayExpanded, today: today, dateEnvironment: dateEnvironment,
                          view: viewOptions(for: tab), search: tab == .done ? "" : trimmedQuery(for: tab), tag: tagPicks(on: tab),
                          folded: folded(on: tab), nextEvent: nextEvent(on: tab), dayDrag: tab == .now && dayDragLive)
        if let cached = rowsCache[tab] {
            if cached.key == key {
                IdleLatencyTrace.count("task_rows_cache_hit", 1)
                return cached
            }
            #if DEBUG
            rowListBuildReason[tab] = key.changes(from: cached.key)
            #endif
            if let restated = restated(cached, to: key) {
                IdleLatencyTrace.count("task_rows_restated", 1)
                #if DEBUG
                rowsRestateCount[tab, default: 0] += 1
                if Self.checksRowsRestate {
                    let built = builtRows(tab, key: key)
                    if built.rows != restated.rows || built.sections != restated.sections || built.ids != restated.ids
                        || built.idsByStatus != restated.idsByStatus
                        || built.entries.map(\.id) != restated.entries.map(\.id)
                        || built.entries.map(\.reorderIDs) != restated.entries.map(\.reorderIDs) {
                        rowsRestateMismatches += 1
                        return keep(built, for: tab)
                    }
                }
                #endif
                return keep(restated, for: tab)
            }
        }
        IdleLatencyTrace.count("task_rows_cache_miss", 1)
        #if DEBUG
        if rowsCache[tab] == nil { rowListBuildReason[tab] = "cache dropped" }
        rowsCacheMissCount[tab, default: 0] += 1
        #endif
        return keep(builtRows(tab, key: key), for: tab)
    }

    private func keep(_ built: RowsSnapshot, for tab: TasksTab) -> RowsSnapshot {
        var snapshot = built
        snapshot.rowIndex = Dictionary(snapshot.rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        snapshot.skeleton = TasksListSkeletonEntry.skeleton(snapshot.entries)
        rowsCache[tab] = snapshot
        rowsChangedSinceBuild[tab] = nil
        rowsChangeUnknown.remove(tab)
        rowListBuilt(tab)
        return snapshot
    }

    /// A tick's press and save, without rebuilding the list (F3): the list
    /// is the one built, with the rows a hold or a save changed restated in
    /// place. Only when nothing but holds and saves changed since it was
    /// built, every held row is at the place its hold names, and every
    /// changed row is held here (a held row stays where it is whatever its
    /// state) with its date and clock as they were. The result is then the
    /// full build's: `buildRows` keeps a held task's place in the order and
    /// `builtRows` puts held rows back at their places. Find, a view filter
    /// and tag picks (which keep what they showed), an acknowledged command,
    /// a change without ids, a change not yet noted, a released hold, a row
    /// held in another list (another view, Find, tag picks or folds) and a
    /// held row off its place (after a rebuild during its hold) all rebuild.
    private func restated(_ old: RowsSnapshot, to key: RowsKey) -> RowsSnapshot? {
        let tab = key.tab
        guard old.key.sameList(as: key), key.search.isEmpty, key.tag.isEmpty, key.view.isDefault,
              acknowledgedRows.isEmpty, acknowledgedDeleted.isEmpty, acknowledgedCreated.isEmpty,
              !rowsChangeUnknown.contains(tab) else { return nil }
        guard old.key.held.allSatisfy({ key.held[$0.key] == $0.value }) else { return nil }
        let list = HeldList(view: key.view, search: key.search, tag: key.tag, folded: key.folded)
        guard key.held.values.allSatisfy({ $0.list == nil || $0.list == list }) else { return nil }
        // A store change this model has not yet noted (a read from a
        // subscriber that runs before its own): only a full build is right.
        guard old.key.revision == key.revision || rowsChangesNotedRevision == key.revision else { return nil }
        // The full build puts every held row back at its index, so the list
        // is that build only while every held row is at its index (one put
        // back at the end of a shorter group after a rebuild is not).
        var changed = rowsChangedSinceBuild[tab] ?? []
        for (id, place) in key.held {
            guard old.rows.indices.contains(place.index), old.rows[place.index].id == id else { return nil }
            if old.key.held[id] == nil { changed.insert(id) }
        }
        guard !changed.isEmpty else { return nil }
        var replacements: [UUID: TasksListRow] = [:]
        for id in changed {
            guard key.held[id] != nil, let task = store.record(withID: id), task.parentID == nil,
                  let was = old.rows.first(where: { $0.id == id }), was.due == task.dueDay,
                  old.dueTimes[id] == task.dueTimeMinutes else { return nil }
            let row = projectedRow(for: task, tab: tab, match: nil)
            var model = row.model
            model.hidesDue = was.model.hidesDue
            replacements[id] = TasksListRow(id: id, model: model, status: row.status, subtasks: row.subtasks, due: row.due)
        }
        func swap(_ rows: [TasksListRow]) -> [TasksListRow] { rows.map { replacements[$0.id] ?? $0 } }
        var sections = old.sections
        sections.open = swap(sections.open)
        sections.done = swap(sections.done)
        for (group, rows) in sections.groupRows where rows.contains(where: { replacements[$0.id] != nil }) {
            sections.groupRows[group] = swap(rows)
        }
        let rows = swap(old.rows)
        var snapshot = RowsSnapshot(key: key, sections: sections, rows: rows, entries: TasksDateListEntry.entries(sections),
                                    ids: old.ids, idsByStatus: Dictionary(grouping: rows, by: \.status).mapValues { $0.map(\.id) },
                                    eligibleIDs: old.eligibleIDs, dueTimes: old.dueTimes)
        // The ids and their order are the built list's, so its selection runs hold.
        snapshot.selectedForRuns = old.selectedForRuns
        snapshot.expandedForRuns = old.expandedForRuns
        snapshot.selectionRuns = old.selectionRuns
        return snapshot
    }

    private func builtRows(_ tab: TasksTab, key: RowsKey) -> RowsSnapshot {
        let all = IdleLatencyTrace.span("task_rows_build") { buildRows(for: tab) }
        IdleLatencyTrace.count("task_rows", all.count)
        var sections = TasksSections()
        var open: [TasksListRow] = []
        for row in all {
            if row.status == .done, held[row.id]?.tab != tab {
                // The owner's panel design (2026-10-27): a finished task
                // leaves Now once its hold ends and lives in Done; Now has
                // no "Completed today".
                if tab != .now { sections.done.append(row) }
            } else {
                open.append(row)
            }
        }
        // The date groups (owner's panel design): Overdue · Today · each
        // later day · No date, clocks first within each day, stable ties. Built
        // here, so only when the rows change (or the day does: `today` is
        // in the key). A folded group's rows are left out of the list.
        let times = Dictionary(store.shownRecords.compactMap { task in task.dueTimeMinutes.map { (task.id, $0) } },
                               uniquingKeysWith: { first, _ in first })
        // Backlog rows retain their dates (Accepted 2026-11-05). Now's
        // Today also shows for the next event alone.
        var groups = tab == .backlog
            ? TasksPanelDesign.backlogGroups(open.map { (id: $0.id, due: $0.due) })
            : TasksPanelDesign.groups(open.map { ($0.id, $0.due) }, times: times, today: key.today,
                                      calendar: services.calendar(), locale: services.locale)
        if key.nextEvent != nil { groups = TasksPanelDesign.withTodayForNextEvent(groups) }
        if key.dayDrag { groups = TasksPanelDesign.withDropDays(groups, today: key.today, calendar: services.calendar()) }
        // A held row stays where it was drawn (spec: "stays in place, then
        // slides"): at its index in the drawn list, inside its own group,
        // whatever its state or its place in the store's order now. Put
        // back in the ungrouped list instead (ordered by state, then manual
        // order), it moved within its group whenever the manual order mixed
        // date groups (PR 30 review, R-1 and R-3). In ascending index order,
        // so a row put back never moves one put back before it.
        // A row held in another list (Find or the view changed during its
        // hold) has no place in this one: it stays where the store's order
        // puts it, as on the trunk.
        let list = HeldList(view: key.view, search: key.search, tag: key.tag, folded: key.folded)
        var heldGroup: [UUID: Int] = [:]
        for (index, group) in groups.enumerated() where !key.folded.contains(group.key) {
            for id in group.ids {
                guard let place = key.held[id], place.list == nil || place.list == list else { continue }
                heldGroup[id] = index
            }
        }
        if !heldGroup.isEmpty {
            for index in Set(heldGroup.values) { groups[index].ids.removeAll { heldGroup[$0] != nil } }
            let places = key.held.sorted { ($0.value.index, $0.key.uuidString) < ($1.value.index, $1.key.uuidString) }
            for (id, place) in places {
                guard let index = heldGroup[id] else { continue }
                let start = groups[..<index].reduce(0) { $0 + (key.folded.contains($1.key) ? 0 : $1.ids.count) }
                groups[index].ids.insert(id, at: min(max(place.index - start, 0), groups[index].ids.count))
            }
        }
        let byID = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for group in groups where !key.folded.contains(group.key) {
            var drawn: [TasksListRow] = []
            defer { sections.groupRows[group.key] = drawn }
            for id in group.ids {
                guard var row = byID[id] else { continue }
                // The header names the date. Time display stays deferred.
                if !group.rowsShowDate, row.model.due != nil {
                    var model = row.model
                    model.hidesDue = true
                    row = TasksListRow(id: row.id, model: model, status: row.status, subtasks: row.subtasks, due: row.due)
                }
                sections.open.append(row)
                drawn.append(row)
            }
        }
        sections.groups = groups
        let rows = key.completedExpanded ? sections.open + sections.done : sections.open
        let ids = rows.map(\.id)
        let entry = RowsSnapshot(key: key, sections: sections, rows: rows, entries: TasksDateListEntry.entries(sections),
                                 ids: ids, idsByStatus: Dictionary(grouping: rows, by: \.status).mapValues { $0.map(\.id) },
                                 eligibleIDs: Set(ids), dueTimes: times)
        return entry
    }

    /// The projected tasks in the order the settled snapshot gives them:
    /// by state in the scope's order, then the store's section order
    /// (manual order, newest change, id), so a row moved or restated on
    /// the first frame is where it will settle. `created`: tasks that go
    /// first in their state (made, or arriving from another state).
    static func inSnapshotOrder(_ tasks: [TaskRecord], scope: TaskScope, created: Set<UUID>) -> [TaskRecord] {
        let rank = Dictionary(uniqueKeysWithValues: scope.statuses.enumerated().map { ($1, $0) })
        return tasks.sorted { lhs, rhs in
            let left = rank[lhs.listedStatus] ?? Int.max, right = rank[rhs.listedStatus] ?? Int.max
            if left != right { return left < right }
            let lhsNew = created.contains(lhs.id), rhsNew = created.contains(rhs.id)
            if lhsNew != rhsNew { return lhsNew }
            switch (lhs.manualOrder, rhs.manualOrder) {
            case let (.some(l), .some(r)) where l != r: return l > r
            case (.some, .none): return true
            case (.none, .some): return false
            default: break
            }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func buildRows(for tab: TasksTab) -> [TasksListRow] {
        let scope: TaskScope = tab == .backlog ? .backlog : .tasks
        // The view (item 6): each state's tasks filtered and ordered, the
        // states in their order. Find shows the open tasks whose title
        // matches (the finished ones are Done's to find). Work done only
        // when the rows are rebuilt (the cache's key holds the view).
        let view = viewOptions(for: tab)
        let query = trimmedQuery(for: tab)
        // The picked tags (owner, 2026-10-28; several since 13 Nov): only
        // their tasks, with the view and the search (all must match).
        let picks = tagPicks(on: tab)
        let day = today
        let sections = store.recordSnapshot(for: scope).sections
        // The tab's tasks as they will settle: the snapshot with the
        // acknowledged command applied (ack-latency-2). The first frame
        // goes through the same filters below as settled data, so it shows
        // the rows the settled snapshot will. A moved row is eligible on
        // its destination tab at once; a delete is absent until the
        // transaction saves or rolls back.
        var universe = sections.flatMap(\.tasks)
        let projecting = !acknowledgedRows.isEmpty || !acknowledgedDeleted.isEmpty || !acknowledgedCreated.isEmpty
        if projecting {
            universe = universe.filter { !acknowledgedDeleted.contains($0.id) }.map { acknowledgedRows[$0.id] ?? $0 }
            let already = Set(universe.map(\.id))
            let additions = (Array(acknowledgedRows.values) + acknowledgedCreated)
                .filter { !already.contains($0.id) && !acknowledgedDeleted.contains($0.id) }
            universe = (additions + universe).filter { tab == .backlog ? $0.status == .backlog : $0.status != .backlog }
            // A new task, and a task changing state, go first in their
            // state, as the store places them.
            let arriving = Set(acknowledgedCreated.map(\.id)).union(acknowledgedRows.values.filter {
                store.record(withID: $0.id)?.listedStatus != $0.listedStatus
            }.map(\.id))
            universe = Self.inSnapshotOrder(universe, scope: scope, created: arriving)
        }
        // A task the person changed while filtered stays where it is until
        // the view changes (Accepted 2026-11-13, "Changed while filtered"):
        // what this same view showed last time is still shown, and a task
        // "+" is making stays as it will once made (`keepInView`).
        let filtering = query.isEmpty && (view.filters || !picks.isEmpty)
        let stayKey = TasksStayKey(view: view, picks: picks)
        var staying: Set<UUID> = filtering && filterStay[tab]?.key == stayKey ? filterStay[tab]?.ids ?? [] : []
        if filtering { staying.formUnion(acknowledgedCreated.map(\.id)) }
        func sortedByStatus(_ items: [TaskRecord]) -> [TaskRecord] {
            scope.statuses.flatMap { status in
                view.sorted(items.filter { $0.listedStatus == status })
            }
        }
        var tasks: [TaskRecord]
        if view.isDefault, query.isEmpty, picks.isEmpty {
            tasks = universe
        } else if !query.isEmpty {
            // Find: the open tasks whose title matches (the finished ones
            // are Done's to find), the picked tags too.
            tasks = sortedByStatus(universe.filter { $0.status != .done && store.matchesItemSearch($0, query: query) && picks.matches($0.tags) })
        } else {
            tasks = sortedByStatus(universe.filter {
                (view.includes($0, today: day) && picks.matches($0.tags)) || staying.contains($0.id)
            })
        }
        if filtering {
            filterStay[tab] = (stayKey, Set(tasks.map(\.id)))
            // The view line's "9 hidden": the open tasks this view leaves out.
            let open = universe.filter { $0.status != .done }.count
            filterHidden[tab] = max(0, open - tasks.filter { $0.status != .done }.count)
        } else {
            filterStay[tab] = nil
            filterHidden[tab] = nil
        }
        let holding = held.filter { $0.value.tab == tab }.sorted { $0.value.index < $1.value.index }
        let list = HeldList(view: view, search: query, tag: picks, folded: folded(on: tab))
        if !holding.isEmpty {
            // A held task keeps its place in this order for its whole hold
            // (PR 30 review): right after the task before it in the last
            // build's order. A save moves a finished task to the end of the
            // store's order, and the date groups order each day's rows by
            // clock within that day's places in this order, so moving it
            // could reorder the rows around it before the release. A task
            // gone from the list, or finished and not held (it has moved),
            // is passed over. That place is known only when the last build
            // was of this same list and no other open task has moved since,
            // and only for a row held in this list (PR 30 ruling); otherwise
            // the held task goes back at its index, as on the trunk.
            // `builtRows` then puts every row held in this list back where it
            // was drawn, inside its date group. A task finished on Later has
            // left the backlog list: the held row is the task as it is now.
            let heldTasks = Dictionary(holding.compactMap { id, _ in (tasks.first { $0.id == id } ?? store.record(withID: id)).map { (id, $0) } },
                                       uniquingKeysWith: { first, _ in first })
            tasks.removeAll { held[$0.id]?.tab == tab }
            var kept: [UUID] = []
            var lastIDs: [UUID] = []
            var lastIndex: [UUID: Int] = [:]
            if let last = rowsBuiltOrder[tab], last.list == list {
                lastIDs = last.ids
                lastIndex = Dictionary(last.ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                let settled = tasks.filter { lastIndex[$0.id] != nil && $0.listedStatus != .done }.map(\.id)
                let settledIDs = Set(settled)
                if last.ids.filter({ settledIDs.contains($0) }) == settled {
                    kept = holding.filter { $0.value.list == nil || $0.value.list == list }.map(\.key)
                        .filter { lastIndex[$0] != nil && heldTasks[$0] != nil }
                        .sorted { lastIndex[$0, default: 0] < lastIndex[$1, default: 0] }
                }
            }
            for id in kept {
                guard let task = heldTasks[id] else { continue }
                let positions = Dictionary(tasks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                var at = 0
                var before = lastIndex[id, default: 0] - 1
                while before >= 0 {
                    let other = lastIDs[before]
                    if let index = positions[other], held[other]?.tab == tab || tasks[index].listedStatus != .done {
                        at = index + 1
                        break
                    }
                    before -= 1
                }
                tasks.insert(task, at: at)
            }
            let keptIDs = Set(kept)
            for (id, place) in holding where !keptIDs.contains(id) {
                if let task = heldTasks[id] { tasks.insert(task, at: min(place.index, tasks.count)) }
            }
        }
        rowsBuiltOrder[tab] = BuiltOrder(list: list, ids: tasks.map(\.id))
        return tasks.map { projectedRow(for: $0, tab: tab, match: query.isEmpty ? nil : query) }
    }

    /// The shared value-only inventory: Notes changes reach the add bar too.
    var cachedTags: [String] { library.tags.names }

    /// Now is empty and Later has tasks: the empty line offers "Choose
    /// from Later" (review 24).
    var offersLater: Bool { !hasDoneToday && backlogCount > 0 }

    var nowCount: Int { store.recordSnapshot(for: .tasks).activeCount }
    var backlogCount: Int { store.recordSnapshot(for: .backlog).visibleCount }
    var hasDoneToday: Bool { store.recordSnapshot(for: .tasks).sections.contains { $0.status == .done } }
    /// "Completed today · N": the done rows no longer held in place.
    var completedTodayCount: Int { sections(for: .now).done.count }

    func toggleCompletedToday() {
        completedTodayExpanded.toggle()
    }

    /// What an empty list says (Direction A): Now with nothing open is
    /// caught up when something was finished today, points to Later when
    /// Later has tasks, and otherwise invites the first task. Every empty
    /// and no-match line is one short sentence with its full stop (U-11).
    var emptyMessage: [TasksTab: String] {
        [
            .now: hasDoneToday ? String(localized: "You’re caught up.")
                : (backlogCount > 0 ? String(localized: "Nothing active.") : String(localized: "Add your first task.")),
            .backlog: String(localized: "Nothing in Backlog.")
        ]
    }

    // MARK: - Done log

    /// The Done page: today's finished tasks (still in Now until the daily
    /// cleanup) and the Done log, grouped by the day they were finished,
    /// newest first; filtered by the search.
    func doneDays() -> [TasksDoneDay] {
        #if DEBUG
        TasksRowStateCounts.listReadDepth += 1
        defer { TasksRowStateCounts.listReadDepth -= 1 }
        #endif
        let key = DoneKey(revision: store.revision, loaded: doneLogVersion, search: doneSearch, tag: tagPicks,
                          today: DueDay(date: services.now(), calendar: services.calendar()), dateEnvironment: dateEnvironment,
                          folded: folded(on: .done))
        if let doneCache, doneCache.key == key { return doneCache.days }
        let days = buildDoneDays().map { day in
            let folded = key.folded.contains(day.key)
            return TasksDoneDay(id: day.id, title: day.title, rows: folded ? [] : day.rows, total: day.rows.count, folded: folded)
        }
        #if DEBUG
        if let old = doneCache?.key {
            let fields: [(String, Bool)] = [("revision", key.revision != old.revision), ("loaded", key.loaded != old.loaded),
                                            ("search", key.search != old.search), ("tag", key.tag != old.tag),
                                            ("today", key.today != old.today), ("dateEnvironment", key.dateEnvironment != old.dateEnvironment),
                                            ("folded", key.folded != old.folded)]
            rowListBuildReason[.done] = fields.filter(\.1).map(\.0).joined(separator: "+")
        } else {
            rowListBuildReason[.done] = "first build"
        }
        #endif
        doneCache = (key, days)
        rowListBuilt(.done)
        return days
    }

    private struct DoneKey: Equatable {
        let revision: UInt64
        /// The loaded records and families (`doneLogVersion`), not their ids.
        let loaded: UInt64
        let search: String
        let tag: TagPicks
        let today: DueDay
        let dateEnvironment: DatePresentationEnvironment
        let folded: Set<String>
    }

    private var doneCache: (key: DoneKey, days: [TasksDoneDay])?

    /// What a filtered view showed last, per page (`buildRows`).
    private var filterStay: [TasksTab: (key: TasksStayKey, ids: Set<UUID>)] = [:]
    /// How many open tasks a filtered view leaves out, per page.
    private var filterHidden: [TasksTab: Int] = [:]

    /// The view line's hidden count on Now or Backlog (nil: not filtered).
    func filterHiddenCount(for tab: TasksTab) -> Int? {
        guard tab != .done else { return doneFilterHiddenCount() }
        _ = cached(tab)
        return filterHidden[tab]
    }

    /// Done's: the finished tasks (today's and the log's) the picked tags
    /// leave out, from the index (no page is read).
    private func doneFilterHiddenCount() -> Int? {
        let picks = tagPicks
        guard !picks.isEmpty else { return nil }
        let today = store.doneTodayRecords()
        let hiddenToday = today.filter { !picks.matches($0.tags) }.count
        return hiddenToday + max(0, store.indexedDoneLogCount() - store.indexedDoneLogCount(tags: picks))
    }

    /// A task just made or changed on a filtered page stays in view until
    /// the view changes ("+" while filtered; Accepted 2026-11-13).
    func keepInView(_ id: UUID, on tab: TasksTab) {
        guard tab != .done, var stay = filterStay[tab] else { return }
        stay.ids.insert(id)
        filterStay[tab] = stay
        rowsCache[tab] = nil
        queueRowStateSync()
    }

    /// The view changed for the person (the panel hid, another tab): what
    /// a filter kept in view leaves.
    func releaseFilterStay() {
        guard !filterStay.isEmpty else { return }
        for tab in filterStay.keys { rowsCache[tab] = nil }
        filterStay = [:]
        syncRowStates()
        objectWillChange.send()
    }

    private func buildDoneDays() -> [TasksDoneDay] {
        let query = doneSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let today = store.doneTodayRecords()
        let picks = tagPicks
        let finished = (today.filter { store.matchesItemSearch($0, query: query) && picks.matches($0.tags) } + doneLogTasks)
        let calendar = services.calendar()
        let now = services.now()
        var days: [TasksDoneDay] = []
        var current: (day: Date, rows: [TasksListRow])?
        for task in finished {
            let day = calendar.startOfDay(for: task.completedAt ?? task.updatedAt)
            // The match is highlighted in the title (owner item 17). TA-04:
            // a row already projected is reused, so a new page or an edit
            // projects only its own rows.
            var row = projectedRow(for: task, tab: .done, match: query.isEmpty ? nil : query)
            if !query.isEmpty { row = TasksListRow(id: row.id, model: row.model, status: row.status, subtasks: row.subtasks) }
            #if DEBUG
            if Self.checksDoneLogInPlace {
                var fresh = rowModel(for: task, match: query.isEmpty ? nil : query)
                if !query.isEmpty { fresh = TasksListRow(id: fresh.id, model: fresh.model, status: fresh.status, subtasks: fresh.subtasks) }
                if fresh != row || fresh.model.subtasks?.total != row.model.subtasks?.total {
                    doneLogInPlaceMismatches.append("projection \(task.title): kept \(row.model.title) \(row.model.priority) read \(fresh.model.title) \(fresh.model.priority)")
                }
            }
            #endif
            if current?.day == day {
                current?.rows.append(row)
            } else {
                if let current {
                    days.append(TasksDoneDay(id: current.day, title: TasksPanelDesign.doneDayTitle(
                        current.day, today: now, calendar: calendar, locale: services.locale), rows: current.rows))
                }
                current = (day, [row])
            }
        }
        if let current {
            days.append(TasksDoneDay(id: current.day, title: TasksPanelDesign.doneDayTitle(
                current.day, today: now, calendar: calendar, locale: services.locale), rows: current.rows))
        }
        return days
    }

    /// The Done search's quiet count (owner item 17): how many done tasks
    /// match, of how many there are (today's done group and the Done log).
    /// Nil with no search, or when the log could not be counted.
    func doneSearchCount() -> (matches: Int, total: Int)? {
        let query = doneSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let key = DoneCountKey(revision: store.revision, query: query, tag: tagPicks)
        if let doneCountCache, doneCountCache.key == key { return doneCountCache.count }
        let tag = tagPicks
        let today = store.doneTodayRecords().filter { tag.matches($0.tags) }
        var count: (matches: Int, total: Int)?
        if doneLogFailure == nil {
            let logMatches = store.indexedDoneLogCount(matching: query, tags: tag)
            let logTotal = store.indexedDoneLogCount(tags: tag)
            count = (today.filter { store.matchesItemSearch($0, query: query) }.count + logMatches, today.count + logTotal)
        }
        doneCountCache = (key, count)
        return count
    }

    private struct DoneCountKey: Equatable {
        let revision: UInt64
        let query: String
        let tag: TagPicks
    }

    private var doneCountCache: (key: DoneCountKey, count: (matches: Int, total: Int)?)?

    /// The loaded Done log pages changed (`doneLogTasks`, whether there is
    /// more, a failed read). Done's list is built from the loaded tasks, and
    /// a load sets them before their families: `doneResults` says nothing
    /// until the outermost load has ended and Done's drawn rows are up to
    /// the list (PR 48 takeover; a send can run the Done page, which reads
    /// the list, and each of these sent as it was set).
    private func doneResultsChanged() {
        doneResultsUnsent = true
        guard doneLogLoadDepth == 0 else { return }
        doneLogLoadDepth += 1
        doneLogLoadEnded()
    }

    /// A Done log load ended; the outermost brings Done's rows up to what
    /// it loaded, then announces it.
    private func doneLogLoadEnded() {
        doneLogLoadDepth -= 1
        guard doneLogLoadDepth == 0 else { return }
        guard doneResultsUnsent else { syncQueuedRowStates(); return }
        doneResultsUnsent = false
        syncRowStates()
        doneResults.objectWillChange.send()
    }

    /// Loads the Done log's first page for the current search, if the store
    /// or the search changed since.
    func loadDoneLogIfNeeded() {
        // Run from `onAppear`, `onChange` and `.task` (TasksDonePage), so
        // inside a commit that lays Done out again before a queued sync:
        // Done's rows catch up as the outermost load ends, its families set.
        doneLogLoadDepth += 1
        defer { doneLogLoadEnded() }
        let query = doneSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = tagPicks
        let same = doneLogQuery == query && doneLogTag == tag
        guard !same || !doneLogIsCurrent else { return }
        if same, refreshLoadedDoneLog(query: query, tag: tag) { return }
        let limit = same ? max(Self.doneLogPageSize, doneLogTasks.count) : Self.doneLogPageSize
        let page = IdleLatencyTrace.span("task_done_load") {
            store.indexedDoneLogRecordPage(limit: limit, matching: query, tags: tag)
        }
        IdleLatencyTrace.count("task_done_reads", page.tasks.count)
        if let failure = page.failure {
            // Keep what the page showed for this search; a new search shows
            // what was read. Not marked as loaded, so Retry reads again.
            if !same { setDoneLog(page.tasks) }
            doneLogCursor = page.next
            doneLogHasMore = true
            doneLogFailure = failure
            return
        }
        doneLogQuery = query
        doneLogTag = tag
        markDoneLogRead()
        if setDoneLog(page.tasks) != nil { refuseNextInPlaceUpdate() }
        doneLogCursor = page.next
        doneLogHasMore = page.hasMore
        doneLogFailure = nil
    }

    /// F4, TA-04: after saves that named their tasks, the loaded pages are
    /// brought up to date in place: only the loaded families the saves
    /// touched are read again, and only their rows are projected again.
    /// That holds while the loaded rows are still the cursor's first rows
    /// (from the index, no read) and the store reads through the context
    /// they came from. Otherwise (false) the pages are read again, as before.
    /// All or nothing (the lead, 19 Nov): every read comes before the first
    /// change, and a read that fails, or a lookup over its bound, changes
    /// nothing and returns false, so the pages are read in full exactly as
    /// the trunk reads them. It has no failure handling of its own.
    private func refreshLoadedDoneLog(query: String, tag: TagPicks) -> Bool {
        guard doneLogRevision != nil, doneLogRevision != store.revision, doneLogFailure == nil,
              let changed = doneLogChangedIDs, doneLogContextGeneration == store.contextGeneration else { return false }
        let loaded = doneLogTasks.map(\.id)
        let loadedIDs = Set(loaded)
        let index = store.indexedDoneLogIDs(limit: loaded.count, matching: query, tags: tag)
        guard index.ids.count == loaded.count, loadedIDs.count == loaded.count, Set(index.ids) == loadedIDs else { return false }
        // A log shorter than one page is loaded whole, and a full read (one
        // page) shows a row that lands below it at once. In place it would
        // wait for loading rows and one more read (review R-1).
        guard loaded.count >= Self.doneLogPageSize || index.total == loaded.count else { return false }
        var touched = Set<UUID>(), unlisted = Set<UUID>()
        for id in changed {
            if loadedIDs.contains(id) { touched.insert(id); continue }
            if let parent = doneLogParentByChild[id] { touched.insert(parent) }
            if let listed = store.record(withID: id) {
                if let parent = listed.parentID, loadedIDs.contains(parent) { touched.insert(parent) }
            } else {
                unlisted.insert(id)
            }
        }
        if !unlisted.isEmpty {
            // Logged, deleted or gone: where its saved replicas belong. A
            // full read reads the loaded rows; finding the parents of more
            // tasks than that costs more (the daily cleanup, Astra r5 R2).
            guard unlisted.count <= loaded.count else { return false }
            guard let parents = store.savedParentIDs(of: unlisted) else { return false }
            touched.formUnion(parents.intersection(loadedIDs))
        }
        if !touched.isEmpty {
            let parents = loaded.filter(touched.contains)
            // Every read comes before the first change. If one fails, nothing
            // is changed and the pages are read in full instead.
            let read = store.doneLogRecords(withIDs: parents)
            guard read.failure == nil, read.tasks.count == parents.count else { return false }
            let familyRead = store.doneLogFamilyRecords(ofParents: parents)
            guard familyRead.failure == nil else { return false }
            let families = familyRead.families
            let fresh = Dictionary(read.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for parent in parents {
                for child in doneLogChildren[parent] ?? [] where doneLogParentByChild[child.id] == parent {
                    doneLogParentByChild[child.id] = nil
                }
                doneLogChildren[parent] = families[parent]
                for child in families[parent] ?? [] { doneLogParentByChild[child.id] = parent }
                removeRowProjection(parent, from: .done)
            }
            doneLogTasks = doneLogTasks.map { fresh[$0.id] ?? $0 }.sorted(by: TaskStore.doneLogOrder)
        }
        doneCountCache = nil
        markDoneLogRead()
        // The loaded rows are the cursor's first rows; a failed full read may
        // have put the cursor back at the start (review R-2).
        doneLogCursor = TaskStore.DoneLogCursor(rowOffset: loaded.count)
        // Set even when unchanged: it tells the Done list to draw the saves,
        // as reading the pages again did.
        doneLogHasMore = loaded.count < index.total
        #if DEBUG
        doneLogInPlaceRefreshCount += 1
        if Self.checksDoneLogInPlace { checkDoneLogInPlace(query: query, tag: tag) }
        #endif
        return true
    }

    /// The loaded pages match the store now.
    private func markDoneLogRead() {
        doneLogRevision = store.revision
        doneLogNeedsRead = false
        doneLogChangedIDs = []
        doneLogContextGeneration = store.contextGeneration
    }

    /// A family the full read or a page load could not read shows no
    /// checklist, as on the trunk, where the next save reads it again. The
    /// in-place update keeps loaded families across saves, so it is refused
    /// until a full read succeeds: no later save sets the changed IDs again
    /// (`noteDoneLogChanged` keeps nil), only `markDoneLogRead` does.
    private func refuseNextInPlaceUpdate() {
        doneLogChangedIDs = nil
    }

    /// A store revision while pages are loaded: what it named, for
    /// `refreshLoadedDoneLog`.
    private func noteDoneLogChanged(_ ids: Set<UUID>?) {
        guard doneLogRevision != nil else { return }
        if let ids, doneLogChangedIDs != nil {
            doneLogChangedIDs?.formUnion(ids)
        } else {
            doneLogChangedIDs = nil
        }
    }

    #if DEBUG
    /// How many times the loaded pages were brought up to date in place.
    private(set) var doneLogInPlaceRefreshCount = 0
    /// Test seam (the oracle): after each in-place update, read the loaded
    /// pages again in full and count any difference.
    static var checksDoneLogInPlace = false
    private(set) var doneLogInPlaceMismatches: [String] = []

    private func checkDoneLogInPlace(query: String, tag: TagPicks) {
        let page = store.indexedDoneLogRecordPage(limit: doneLogTasks.count, matching: query, tags: tag)
        let full = page.tasks.sorted(by: TaskStore.doneLogOrder)
        let families = store.doneLogSubtaskRecords(ofParents: full.map(\.id))
        func describe(_ task: TaskRecord) -> String {
            "\(task.id) \(task.title) \(task.status) \(task.priority) \(task.tags) \(task.completedAt?.timeIntervalSince1970 ?? 0)"
        }
        if full.map(\.id) != doneLogTasks.map(\.id) {
            doneLogInPlaceMismatches.append("order: in place \(doneLogTasks.map(\.title)) read \(full.map(\.title))")
        }
        for (mine, theirs) in zip(doneLogTasks, full) where describe(mine) != describe(theirs) {
            doneLogInPlaceMismatches.append("row: in place \(describe(mine)) read \(describe(theirs))")
        }
        for task in full {
            let mine = (doneLogChildren[task.id] ?? []).map(describe)
            let theirs = (families[task.id] ?? []).map(describe)
            if mine != theirs { doneLogInPlaceMismatches.append("family \(task.title): in place \(mine) read \(theirs)") }
        }
        if page.hasMore != doneLogHasMore {
            doneLogInPlaceMismatches.append("more: in place \(doneLogHasMore) read \(page.hasMore)")
        }
    }

    /// Test seam: everything the Done page's loaded state holds, for a test
    /// that compares it with a full read's (the lead's oracle, PR 31).
    struct DoneLogState: Equatable {
        var rows: [String]
        var families: [String]
        var query: String?
        var tag: TagPicks?
        var revision: UInt64?
        var current: Bool
        var inPlaceAllowed: Bool
        var cursor: Int
        var hasMore: Bool
        var failure: String?
        var days: [String]
    }

    func doneLogState() -> DoneLogState {
        func describe(_ task: TaskRecord) -> String {
            "\(task.id) \(task.title) \(task.status) \(task.priority) \(task.tags) \(task.completedAt?.timeIntervalSince1970 ?? 0)"
        }
        let days = doneDays().map { day in
            "\(day.title) folded=\(day.folded) total=\(day.total): " + day.rows.map { row in
                "\(row.id) \(row.model.title) \(row.model.priority) \(row.model.subtasks.map { "\($0.done)/\($0.total)" } ?? "-")"
            }.joined(separator: ", ")
        }
        return DoneLogState(
            rows: doneLogTasks.map(describe),
            families: doneLogTasks.map { task in "\(task.id): " + (doneLogChildren[task.id] ?? []).map(describe).joined(separator: "; ") },
            query: doneLogQuery, tag: doneLogTag, revision: doneLogRevision, current: doneLogIsCurrent,
            inPlaceAllowed: doneLogChangedIDs != nil, cursor: doneLogCursor.rowOffset, hasMore: doneLogHasMore,
            failure: doneLogFailure, days: days)
    }
    #endif

    /// The next page, when the last loaded row comes on screen. The cursor
    /// walks canonical matching IDs, so duplicate replicas never stop it.
    /// A failed read keeps what loaded and stops until Retry.
    func loadMoreDoneLog(limit: Int = doneLogPageSize) {
        // As `loadDoneLogIfNeeded`.
        doneLogLoadDepth += 1
        defer { doneLogLoadEnded() }
        guard doneLogHasMore, doneLogFailure == nil else { return }
        let query = doneSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if doneLogQuery != query || doneLogTag != tagPicks { loadDoneLogIfNeeded(); return }
        if !doneLogIsCurrent {
            loadDoneLogIfNeeded()
            guard doneLogHasMore, doneLogFailure == nil else { return }
        }
        let page = store.indexedDoneLogRecordPage(from: doneLogCursor, limit: limit, matching: doneLogQuery ?? "", tags: doneLogTag ?? .none)
        doneCountCache = nil
        // The indexed cursor supplies canonical IDs in completion order.
        // Existing families remain valid for this store revision.
        doneLogTasks.append(contentsOf: page.tasks)
        let familyRead = store.doneLogFamilyRecords(ofParents: page.tasks.map(\.id))
        if familyRead.failure != nil { refuseNextInPlaceUpdate() }
        let families = familyRead.families
        doneLogChildren.merge(families) { _, new in new }
        for (parent, children) in families { for child in children { doneLogParentByChild[child.id] = parent } }
        doneLogCursor = page.next
        doneLogHasMore = page.hasMore
        doneLogFailure = page.failure
        // Scrolling on reaches a `show` the paging bound held back.
        if !isRevealing, pendingReveal != nil, doneLogFailure == nil { resumePendingReveal() }
    }

    /// While `revealInDoneLog` pages, loading a page does not resume it again.
    private var isRevealing = false

    /// "Couldn't load more · Retry": the same read again, from where it
    /// stopped (or the first page, when that was what failed).
    func retryDoneLog() {
        doneLogFailure = nil
        if doneLogQuery != doneSearch.trimmingCharacters(in: .whitespacesAndNewlines) || doneLogTag != tagPicks
            || !doneLogIsCurrent {
            loadDoneLogIfNeeded()
        } else {
            loadMoreDoneLog()
        }
        // A `show` the failed read held goes on from here.
        if doneLogFailure == nil { resumePendingReveal() }
    }

    /// Loaded Done log tasks, in the log's order by the replica each shows
    /// (pages are merged, so a divergent copy never splits a day), with
    /// their families read in one go. Returns the family read's failure
    /// (reported; the rows show no checklist then, as on the trunk).
    @discardableResult
    private func setDoneLog(_ tasks: [TaskRecord]) -> String? {
        doneCountCache = nil
        doneLogTasks = tasks.sorted(by: TaskStore.doneLogOrder)
        let familyRead = store.doneLogFamilyRecords(ofParents: doneLogTasks.map(\.id))
        doneLogChildren = familyRead.families
        doneLogParentByChild = [:]
        for (parent, children) in doneLogChildren { for child in children { doneLogParentByChild[child.id] = parent } }
        // The rows kept for these tasks are used again only while their records and their
        // families' records equal what they were built from (`projectedRow`).
        return familyRead.failure
    }

    // MARK: - Tabs

    /// Tasks opens on Now (spec § The shell), except when it was opened to
    /// search or to show a task: then it stays where that put it until the
    /// panel hides. With a memory (the app's panel, L7) it opens on the page
    /// last used, after a relaunch too.
    ///
    /// Unsaved work is never dropped: a title or new subtask that was
    /// changed, or whose save failed, keeps its text and "Not saved ·
    /// Retry", and the page stays where that row is.
    func resetForReveal() {
        isHidden = false
        rowPointer?.scheduleHoverUpdate(refreshingPointer: true)
        // The page is on its tab at once, never sliding in (round 10); the
        // pages beside it are built once it is idle (round 11).
        defer {
            showPagerPage(animated: false)
            warmPager()
        }
        if hasUnsavedEdit { return }
        // Assign only what changes: every assignment redraws the page.
        let target = revealTab ?? (memory != nil ? tab : .now)
        pagerSwipe.cancel()
        if tab != target { tab = target }
        if revealTab == nil, !selection.isEmpty { selection = [] }
        if editingTitleID != nil || newSubtaskParentID != nil || renamingSubtaskID != nil { cancelEditing() }
    }

    /// The page shows again after another page (Notes, Canvas) had the
    /// panel: it is where it was, on the tab it was left on (round 12, CU
    /// bug 3: it returned to Now). Only a reveal of the panel starts on Now
    /// (`resetForReveal`).
    /// The tasks with a live note of their own (Phase 3): their rows show
    /// the note glyph, and deleting one says the note is kept (§ 2.7.1).
    @StoredThenSent(listInput: true) private(set) var noteOwners: Set<UUID> = []
    private(set) var noteOwnersRevision: UInt64 = 0

    private var noteOwnersObservation: AnyCancellable?

    func observeNoteOwners(_ owners: AnyPublisher<Set<UUID>, Never>) {
        noteOwnersObservation = owners.receive(on: DispatchQueue.main).sink { [weak self] in self?.setNoteOwners($0) }
    }

    func setNoteOwners(_ owners: Set<UUID>) {
        guard owners != noteOwners else { return }
        // The revision first: the set brings the rows up, then sends.
        noteOwnersRevision &+= 1
        noteOwners = owners
    }

    /// Back from a task's page: the anchor row takes the keyboard again
    /// (UX plan § 5.3). The page observes the count.
    @StoredThenSent private(set) var returnFocusRequest: UInt64 = 0
    private(set) var returnFocusRow: UUID?

    func requestReturnFocus(_ id: UUID?) {
        guard let id else { return }
        returnFocusRow = id
        returnFocusRequest &+= 1
    }

    func pageDidReturn() {
        isHidden = false
        rowPointer?.scheduleHoverUpdate(refreshingPointer: true)
        defer {
            showPagerPage(animated: false)
            warmPager()
        }
        // An editor with nothing changed does not wait behind the page; one
        // holding text keeps it, as a reveal does.
        if !hasUnsavedEdit, editingTitleID != nil || newSubtaskParentID != nil || renamingSubtaskID != nil { cancelEditing() }
    }

    /// A title, new subtask or subtask rename holds text that is not saved:
    /// it was changed, or its save failed.
    var hasUnsavedEdit: Bool {
        switch failedSave {
        case .title?, .newSubtask?: return true
        case .paste?, nil: break
        }
        if let id = editingTitleID, let task = store.listedRecord(withID: id), titlePatch(for: task) != nil {
            return true
        }
        if subtaskRenameFailed { return true }
        if let id = renamingSubtaskID, let task = store.record(withID: id) {
            let draft = subtaskRename.trimmingCharacters(in: .whitespacesAndNewlines)
            if !draft.isEmpty, draft != task.title { return true }
        }
        return newSubtaskParentID != nil && !newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    #if DEBUG
    /// Capture seam (`ATTIC_UI_TEST_TASKS_TAB`): open on `tab` for this reveal.
    func openForCapture(_ tab: TasksTab) {
        self.tab = tab
        revealTab = tab
    }
    #endif

    /// Emits whenever no title, new subtask or subtask rename is being
    /// edited: the moment a `show` an unsaved edit blocked can run again
    /// (round 10b: a rename's Retry or Esc counts, as the older editors').
    var editorsIdle: AnyPublisher<Void, Never> {
        Publishers.CombineLatest3($editingTitleID, $newSubtaskParentID, $renamingSubtaskID)
            .filter { title, subtask, renaming in title == nil && subtask == nil && renaming == nil }
            .map { _, _, _ in () }
            .eraseToAnyPublisher()
    }

    /// Where the current reveal opened the page (Search, an agent's `show`);
    /// nil opens on Now. Cleared when the panel hides or the person moves.
    private var revealTab: TasksTab?

    /// The panel hid: the next reveal opens on Now again, and the page
    /// ends a drag or an open row picker (`hides` changes).
    func pageDidHide() {
        revealTab = nil
        releaseFilterStay()
        isHidden = true
        // Nothing is hovered while the panel is hidden.
        rowPointer?.updateHover()
        suspendPager()
        hides &+= 1
    }

    /// Counts the panel's hides, for the page's own transient state.
    @StoredThenSent private(set) var hides = 0

    // MARK: - A failed change, where it was made (review 6)

    /// A change to a row (its circle, a subtask's box, a delete, a move)
    /// that did not save: "Not saved · Retry" under that row, with the
    /// store's own sentence when retrying can't help.
    struct RowFailure: Equatable {
        let id: UUID
        let message: String
        let canRetry: Bool
        let token = UUID()
    }

    @StoredThenSent private(set) var rowFailure: RowFailure? {
        didSet { if rowFailure != oldValue { rowStatesChanged([oldValue?.id, rowFailure?.id]) } }
    }
    private var rowRetry: (() -> CommandOutcome)?

    /// Shows `outcome` under row `id` when it failed (and clears that row's
    /// earlier failure when it applied). Returns the outcome. The stored retry
    /// must capture the model weakly and keep only the command's value inputs.
    @discardableResult
    func report(_ outcome: CommandOutcome, on id: UUID, retry: @escaping () -> CommandOutcome) -> CommandOutcome {
        if let failure = outcome.failure {
            rowFailure = RowFailure(id: id, message: failure.message, canRetry: failure.canRetry)
            rowRetry = failure.canRetry ? retry : nil
            AtticSounds.play(.failed)
        } else if rowFailure?.id == id {
            rowFailure = nil
            rowRetry = nil
        }
        // A row command's funnel (PR 48 round 3): its change reaches the
        // drawn rows now, once per action. A drop runs inside the gesture's
        // own commit, which lays the list out again before any queued sync.
        syncQueuedRowStates()
        return outcome
    }

    func retryRowFailure() {
        guard let failure = rowFailure, let retry = rowRetry else { dismissRowFailure(); return }
        report(retry(), on: failure.id, retry: retry)
    }

    func dismissRowFailure() {
        rowFailure = nil
        rowRetry = nil
    }

    /// A change made in an open picker (a row's date or tag list) that did
    /// not save: the picker stays open with what was chosen and shows
    /// "Not saved · Retry" inside itself (round 4).
    @StoredThenSent private(set) var pickerFailure: RowFailure?
    private var pickerRetry: (() -> CommandOutcome)?
    /// What the picker finishes when a retried change saves (a new tag's
    /// typed name is cleared, as a first-time save clears it).
    private var pickerRetrySaved: (() -> Void)?

    /// Runs a picker's change; true when it saved (the caller may close
    /// or finish its input). `onSaved` runs if a later Retry saves it.
    @discardableResult
    func pickerChange(on id: UUID, onSaved: (() -> Void)? = nil, _ change: @escaping () -> CommandOutcome) -> Bool {
        pickerResult(change(), on: id, onSaved: onSaved, retry: change)
    }

    /// A picker shows the new value immediately, but keeps its Retry route
    /// until the deferred family transaction has actually settled.
    @discardableResult
    func pickerResult(_ outcome: CommandOutcome, on id: UUID, onSaved: (() -> Void)? = nil,
                      retry: @escaping () -> CommandOutcome) -> Bool {
        if let failure = outcome.failure {
            pickerFailure = RowFailure(id: id, message: failure.message, canRetry: failure.canRetry)
            pickerRetry = failure.canRetry ? retry : nil
            pickerRetrySaved = failure.canRetry ? onSaved : nil
            AtticSounds.play(.failed)
            return false
        }
        clearPickerFailure()
        return true
    }

    /// Retry in the picker; true when it saved, and then the input the
    /// failed change left pending is finished (round 5, F5).
    @discardableResult
    func retryPickerChange() -> Bool {
        guard let failure = pickerFailure, let retry = pickerRetry else { clearPickerFailure(); return false }
        let saved = pickerRetrySaved
        guard pickerChange(on: failure.id, onSaved: saved, retry) else { return false }
        saved?()
        return true
    }

    func clearPickerFailure() {
        pickerFailure = nil
        pickerRetry = nil
        pickerRetrySaved = nil
    }

    /// The pager's swipe (owner items 21, 22, 24 and 25; round 9: the page
    /// owns the gesture, `TasksPager.swift`). Every explicit way of
    /// choosing a page (a tab, a key, `show`, Search, a reveal) cancels a
    /// swipe in progress, even when it chooses the page already shown
    /// (round 7, R5).
    let pagerSwipe = TasksPagerSwipe(count: TasksTab.allCases.count)

    /// What the rows of a drawn page observe (round 11): every change to
    /// this model. A page kept built but not drawn gives its rows
    /// `TasksCellUpdates.quiet` instead, so they do no work until it is
    /// drawn (or its own rows change, which redraws the page).
    lazy var cellUpdates: TasksCellUpdates = {
        let updates = TasksCellUpdates()
        objectWillChange
            .sink { [weak updates] _ in updates?.objectWillChange.send() }
            .store(in: &cancellables)
        return updates
    }()

    /// Whether the shell shows the Tasks page (not kept built behind Notes
    /// or Canvas): only then does it answer page shortcuts such as ⌘F
    /// (round 7, R2).
    /// Where the page's rows are, for the agent chat's motion. It reads the
    /// frames the list already measures, so a row's body does no more work.
    weak var rowPointer: TasksPointer?

    @StoredThenSent var isPageShown = true {
        // Back on Tasks: the shown tab's rows catch up before the send, as a
        // tab switch's do.
        willSet { if newValue, !isPageShown { syncRowStates(arriving: tab) } }
        didSet {
            guard isPageShown != oldValue else { return }
            // No row is hovered while Tasks is not the page shown.
            rowPointer?.scheduleHoverUpdate(now: !isPageShown)
            // Left for Notes or Canvas: the pager lets go (round 10); back
            // on Tasks, the page is on its tab without travel.
            if isPageShown {
                showPagerPage(animated: false)
                warmPager()
            } else {
                suspendPager()
            }
        }
    }

    /// The panel is hidden (between `pageDidHide` and the next reveal).
    private(set) var isHidden = false

    /// Moving to another page saves an open edit first; if that save
    /// fails, the page stays with the text and Retry (Esc discards it).
    /// `bySwipe`: a swipe's own choice, live as its page crosses halfway
    /// (it cancels nothing).
    func select(tab: TasksTab, bySwipe: Bool = false) {
        if !bySwipe { pagerSwipe.cancel() }
        guard tab != self.tab else { return }
        guard IdleLatencyTrace.span("task_finish_editing", { finishEditing() }) else { return }
        revealTab = nil
        // The person went elsewhere: a `show` still waiting for its Done log
        // page is dropped, never finished later by a scroll (round 5, F3).
        pendingReveal = nil
        if !selection.isEmpty { selection = [] }
        if !bySwipe { PerformanceSignposts.beginPageChoice() }
        // Another page is another view: what a filter kept in view leaves.
        releaseFilterStay()
        self.tab = tab
        IdleLatencyTrace.point("task_tab_selected")
    }

    /// One "finish or keep the current edit" for every way out of it
    /// (review 2): a title or new subtask with changes is saved; a failed
    /// save keeps the editor, its text and "Not saved · Retry", and the
    /// caller stays put (returns false). Nothing typed is ever dropped
    /// here; Esc in the field is the only discard.
    @discardableResult
    func finishEditing() -> Bool {
        guard commitSubtaskRename() else { return false }
        if hasUnsavedEdit {
            guard commitTitle(), commitNewSubtask() else { return false }
        }
        cancelEditing()
        return true
    }

    /// Search (the menu-bar item): the Done page, with the keyboard in the
    /// search field at the top of its list.
    func beginSearch() {
        pagerSwipe.cancel()
        guard finishEditing() else { return }
        selection = []
        tab = .done
        revealTab = .done
        pendingSearchFocus = true
    }

    /// What became of a `show` request.
    enum ShowOutcome: Equatable {
        /// The row is selected, scrolled to and given the keyboard.
        case shown
        /// Its Done log page could not be read yet (a failed read, or the
        /// paging bound): the page holds the request and finishes it when
        /// that page loads (Retry, or scrolling on) (round 5, F3).
        case pending
        /// An edit that can't be saved kept the page where it is: the
        /// caller keeps the request and asks again (review 2).
        case blocked
        /// No list shows the task.
        case missing
    }

    /// An agent's `show` of a task: the tab that lists it, the row selected,
    /// scrolled into view and focused.
    @discardableResult
    func show(_ id: UUID) -> ShowOutcome {
        guard let found = store.listedRecord(withID: id) else { return .missing }
        pagerSwipe.cancel()
        // A subtask shows in its parent's quick look (live) or its parent's
        // details (in the Done log).
        let parent = found.parentID.flatMap { store.listedRecord(withID: $0) }
        let task = parent ?? found
        let archived = store.record(withID: task.id) == nil
        // The owner's panel design: a task finished today lives in Done too.
        let finishedToday = !archived && task.status == .done && held[task.id] == nil
        let target: TasksTab = task.listedStatus == .backlog ? .backlog : (archived || finishedToday ? .done : .now)
        // An edit that can't be saved keeps the page where it is: the
        // request is deferred (review 2) and the caller keeps it.
        guard finishEditing() else { return .blocked }
        pendingReveal = nil
        tab = target
        revealTab = target
        // Establish what the destination needs before revealing it (round
        // 4): an open Completed today, no Done search that hides it, its
        // page of the Done log loaded, its parent's quick look or details.
        if target == .now, task.status == .done { completedTodayExpanded = true }
        if target == .done, finishedToday {
            if doneSearch != doneSearchInput.text { doneSearch = doneSearchInput.text }
            let query = doneSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty, !task.title.localizedStandardContains(query) { doneSearch = "" }
            if !tagPicks.matches(task.tags) { tagPicks = .none }
            if parent != nil { doneDetailID = task.id }
            unfoldDoneDay(of: task.id)
        } else if target == .done {
            if doneSearch != doneSearchInput.text { doneSearch = doneSearchInput.text }
            let query = doneSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty, !store.matchesItemSearch(task, query: query) { doneSearch = "" }
            if !tagPicks.matches(task.tags) { tagPicks = .none }
            if parent != nil { doneDetailID = task.id }
            guard revealInDoneLog(task.id) else {
                // Not loaded: nothing is selected or scrolled to until it is.
                selection = []
                pendingReveal = task.id
                return .pending
            }
        } else if parent != nil {
            expanded.insert(task.id)
        }
        // A view or a Find that hides the task gives way (item 6): its
        // filters and query go, its order stays.
        if target != .done, !rows(for: target).contains(where: { $0.id == task.id }) {
            setSearchQuery("", for: target)
            showAll(on: target)
        }
        // A folded date group opens to show it (the owner's panel design).
        if target != .done, let key = groupKey(of: task.id, on: target), folded(on: target).contains(key) {
            toggleGroup(key, on: target)
        }
        if target == .done { unfoldDoneDay(of: task.id) }
        reveal(task.id)
        return .shown
    }

    /// Opens the folded Done day that holds `id` (a `show`).
    private func unfoldDoneDay(of id: UUID) {
        guard !folded(on: .done).isEmpty,
              let task = store.listedRecord(withID: id), let finished = task.completedAt ?? Optional(task.updatedAt) else { return }
        let key = TasksPanelDesign.GroupKind.finished(services.calendar().startOfDay(for: finished)).key
        if folded(on: .done).contains(key) { toggleGroup(key, on: .done) }
    }

    private func reveal(_ id: UUID) {
        pendingReveal = nil
        selectOnly(id)
        scrollRequest = ScrollRequest(id: id, tab: tab)
    }

    /// How far an explicit reveal reads into the Done log: 16,080 rows, the
    /// reach it had with 80-row pages (the first page and 200 more). It is
    /// counted in rows, so the browsing page size never shortens it
    /// (GPT-6.1's PR prep review, P3: 40-row pages halved it to 8,040).
    static let doneRevealReach = 80 + 200 * 80
    /// Keep the established reveal page boundary when seeking directly.
    static let doneRevealStep = 80

    /// Loads the Done log until `id`'s page is in, and says whether it is.
    /// A failed read or the reach (`doneRevealReach` rows) is an incomplete
    /// result, never taken for success.
    private func revealInDoneLog(_ id: UUID) -> Bool {
        isRevealing = true
        defer { isRevealing = false }
        loadDoneLogIfNeeded()
        if !doneLogTasks.contains(where: { $0.id == id }), doneLogHasMore, doneLogFailure == nil,
           doneLogTasks.count < Self.doneRevealReach {
            let offset = store.indexedDoneLogOffset(of: id, matching: doneLogQuery ?? "", tags: doneLogTag ?? .none) ?? (Self.doneRevealReach - 1)
            let remaining = max(0, offset + 1 - doneLogTasks.count)
            let pages = max(1, (remaining + Self.doneRevealStep - 1) / Self.doneRevealStep)
            loadMoreDoneLog(limit: min(pages * Self.doneRevealStep, Self.doneRevealReach - doneLogTasks.count))
        }
        return doneLogTasks.contains { $0.id == id }
    }

    /// A `show` whose Done log page had not loaded (round 5, F3).
    private(set) var pendingReveal: UUID?

    /// A Done log page loaded: a pending `show` whose task it holds is
    /// finished now; one still out of reach keeps paging towards it.
    private func resumePendingReveal() {
        guard let id = pendingReveal else { return }
        guard store.listedRecord(withID: id) != nil, tab == .done else {
            pendingReveal = nil
            return
        }
        guard revealInDoneLog(id) else { return }
        reveal(id)
    }

    /// A row to bring into view (an agent's `show`); each request is new.
    struct ScrollRequest: Equatable {
        let id: UUID
        /// The page the request is for: a task can be listed by two pages
        /// (Now's kept "Completed today" and Done), and only the destination's
        /// list acts on it (round 12).
        var tab: TasksTab?
        let token = UUID()
    }

    @StoredThenSent private(set) var scrollRequest: ScrollRequest?

    /// The last `scrollRequest` a list acted on. A list built after the
    /// request (a page that was not on screen when `show` chose it) acts on
    /// it as it appears, once (round 10, Astra's round 9 check).
    private var handledScrollToken: UUID?

    /// Takes the current scroll request for a list holding `ids`, once:
    /// the request, or nil when there is none, it was acted on, or the
    /// list does not hold its row.
    func claimScrollRequest(holding ids: some Collection<UUID>, in tab: TasksTab) -> ScrollRequest? {
        guard let request = scrollRequest, request.token != handledScrollToken, ids.contains(request.id),
              request.tab == nil || request.tab == tab else { return nil }
        handledScrollToken = request.token
        // The reveal wins over the list's remembered place.
        scrollOffsets[tab] = nil
        return request
    }

    /// Each list's scroll position while it is not on screen (its page is
    /// not built then): restored when it is built again (round 10). Not
    /// published: saving it redraws nothing.
    private var storedScrollOffsets: [TasksTab: CGFloat] = [:]
    private var scrollSaveWorkItem: DispatchWorkItem?

    var scrollOffsets: [TasksTab: CGFloat] {
        get { storedScrollOffsets }
        set {
            // Explicit navigation and restoration writes stay durable immediately.
            if storedScrollOffsets == newValue {
                flushScrollOffsets()
                return
            }
            scrollSaveWorkItem?.cancel()
            scrollSaveWorkItem = nil
            storedScrollOffsets = newValue
            memory?.saveScrollOffsets(newValue)
        }
    }

    /// Bounds notifications can arrive many times during a single gesture.
    /// Keep the position immediately for warm pages, but checkpoint the whole
    /// three-tab dictionary at a bounded cadence instead of on each event.
    func recordScrollOffset(_ y: CGFloat, on tab: TasksTab) {
        guard y.isFinite, abs(y) < 10_000_000, storedScrollOffsets[tab] != y else { return }
        storedScrollOffsets[tab] = y
        guard memory != nil, scrollSaveWorkItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flushScrollOffsets() }
        }
        scrollSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    func flushScrollOffsets() {
        guard let item = scrollSaveWorkItem else { return }
        scrollSaveWorkItem = nil
        item.cancel()
        memory?.saveScrollOffsets(storedScrollOffsets)
    }

    // MARK: - Selection

    /// A click: ⌘ toggles, ⇧ extends from the last clicked row, otherwise
    /// the row alone is selected. A click that leaves the selection as it
    /// is sends nothing (`selection` skips an equal store); the anchor
    /// still moves.
    func click(_ id: UUID, modifiers: NSEvent.ModifierFlags, visible: [UUID]) {
        if modifiers.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            selectionAnchor = id
        } else if modifiers.contains(.shift), let anchor = selectionAnchor,
                  let from = visible.firstIndex(of: anchor), let to = visible.firstIndex(of: id) {
            let range = Set(visible[min(from, to)...max(from, to)])
            selection = range
        } else {
            selection = [id]
            selectionAnchor = id
        }
    }

    func selectOnly(_ id: UUID?) {
        selection = id.map { [$0] } ?? []
        selectionAnchor = id
    }

    /// ⇧↑ ⇧↓: grow the selection from the anchor to `id`. `current` is the
    /// row the keyboard is on. The anchor holds only while it is a visible
    /// row of the selection; when it is not (a delete removed it, the
    /// selection came from a menu, a restore), or the selection is one row,
    /// it is the keyboard's row, never a row remembered from before
    /// (round 12, CU bug 2: an old anchor grew a selection of eleven).
    func extendSelection(to id: UUID, visible: [UUID], from current: UUID? = nil) {
        var anchor = selectionAnchor
        if let held = anchor, !(selection.contains(held) && visible.contains(held)) { anchor = nil }
        if selection.count <= 1 { anchor = selection.first.flatMap { visible.contains($0) ? $0 : nil } ?? current }
        let start = anchor ?? current ?? id
        selectionAnchor = start
        guard let from = visible.firstIndex(of: start), let to = visible.firstIndex(of: id) else { return }
        selection = Set(visible[min(from, to)...max(from, to)])
    }

    /// The anchor of the current selection (tests).
    var selectionAnchorForTesting: UUID? { selectionAnchor }

    func clearSelection() {
        selection = []
        selectionAnchor = nil
    }

    /// Duplicate's copies become the selection (round 10).
    func selectCopies(_ ids: [UUID]) {
        selection = Set(ids)
        selectionAnchor = ids.first
    }

    /// What a key or menu command on `id` acts on: the whole selection when
    /// the row is part of a multi-selection, otherwise the row.
    func targets(for id: UUID) -> [UUID] {
        selection.count > 1 && selection.contains(id) ? orderedSelection() : [id]
    }

    /// The row ⌘C, ⌘D and ⇧⌘I act on: the focused row, else the first
    /// selected. While a subtask line has the keyboard there is none (round
    /// 10b): the parent is selected, but the key is not about it.
    func shortcutRow(focusedRow: UUID?, visible: Set<UUID>) -> UUID? {
        guard focusedSubtaskID == nil else { return nil }
        return (focusedRow ?? orderedSelection().first).flatMap { visible.contains($0) ? $0 : nil }
    }

    func orderedSelection() -> [UUID] {
        // In list order: the Done page's is its days' rows (round 6: a
        // restore of a selection there keeps the log's order).
        let visible = tab == .done ? doneDays().flatMap { $0.rows.map(\.id) } : rows(for: tab).map(\.id)
        return visible.filter(selection.contains) + selection.subtracting(visible).sorted { $0.uuidString < $1.uuidString }
    }

    private func queuePruneMissing(changedIDs: Set<UUID>?) {
        if let pending = pendingPruneChangedIDs, let changedIDs {
            pendingPruneChangedIDs = pending.union(changedIDs)
        } else {
            pendingPruneChangedIDs = nil
        }
        guard !pruneQueued else { return }
        pruneQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let changed = self.pendingPruneChangedIDs
            self.pendingPruneChangedIDs = []
            self.pruneQueued = false
            #if DEBUG
            self.selectionPruneExecutions += 1
            #endif
            self.pruneMissing(changedIDs: changed)
        }
    }

    private func pruneMissing(changedIDs: Set<UUID>?) {
        pruneTagPicks()
        let watched = selection.union([selectionAnchor, editingTitleID, newSubtaskParentID,
                                       renamingSubtaskID, renamingSubtaskParentID].compactMap { $0 })
        if let changedIDs, watched.isDisjoint(with: changedIDs) { return }

        let listed: [UUID: TaskRecord]
        if tab == .done {
            let relevant = changedIDs.map { watched.intersection($0) } ?? watched
            guard let found = store.listedRecords(withIDs: relevant) else { return }
            listed = found
        } else {
            listed = [:]
        }
        let live = { (id: UUID) in
            if let changedIDs, !changedIDs.contains(id) { return true }
            return self.tab == .done ? listed[id] != nil : self.store.record(withID: id) != nil
        }
        let keptSelection = selection.filter(live)
        if keptSelection != selection { selection = keptSelection }
        if let anchor = selectionAnchor, !live(anchor) { selectionAnchor = nil }
        // Check logical ownership, not the anchor's one-/two-line view
        // lifetime. Done-log rows remain valid while they are listed.
        func hasRow(_ id: UUID) -> Bool {
            if let changedIDs, !changedIDs.contains(id) { return true }
            guard live(id) else { return false }
            // Done reloads its paged projection asynchronously. An empty
            // intermediate page is not evidence that a listed task vanished.
            if tab == .done { return listed[id]?.status == .done }
            return rows(for: tab).contains { $0.id == id }
        }
        if let editingTitleID, !hasRow(editingTitleID) { cancelEditing() }
        if let newSubtaskParentID, !hasRow(newSubtaskParentID) { cancelEditing() }
        if let id = renamingSubtaskID {
            let parent = store.record(withID: id)?.parentID
            let hasOwner = parent.map { $0 == renamingSubtaskParentID && hasRow($0) } ?? false
            if !hasOwner { cancelSubtaskRename() }
        }
    }

    // MARK: - State changes

    /// The page's immediate, read-only projection of a pending command.
    /// Durable edits and Undo still go through the original command layer,
    /// after a chance to paint. A second command forces settlement first.
    func acknowledgeCommand(_ ids: [UUID], deleting: Bool = false,
                            preview: (inout TaskRecord) -> Void = { _ in },
                            command: @escaping () -> CommandOutcome,
                            settled: @escaping (CommandOutcome) -> Void) {
        settlePendingCompletionAcknowledgements()
        var proposed: [UUID: TaskRecord] = [:]
        for task in ids.compactMap({ store.listedRecord(withID: $0) }) {
            // A changed copy of the record: a value, shown until the command settles.
            var copy = task
            preview(&copy)
            proposed[task.id] = copy
        }
        guard !proposed.isEmpty else { settled(command()); return }
        if deleting { acknowledgedDeleted = Set(proposed.keys) }
        else { acknowledgedRows = proposed }
        acknowledgementRevision &+= 1
        let token = UUID()
        acknowledgedTaskToken = token
        acknowledgedTaskCommand = { [self] in
            let outcome = command()
            acknowledgedRows = [:]
            acknowledgedDeleted = []
            acknowledgementRevision &+= 1
            if !outcome.isApplied { ids.forEach(cancelHold) }
            recordAcknowledgementFailure(outcome)
            settled(outcome)
            return outcome.isApplied
        }
        Task { @MainActor [self, delay = services.acknowledgementDelay] in
            try? await Task.sleep(for: delay)
            if acknowledgedTaskToken == token { _ = settlePendingTaskAcknowledgement() }
        }
    }

    @discardableResult
    private func settlePendingTaskAcknowledgement() -> Bool {
        guard let command = acknowledgedTaskCommand else { return false }
        acknowledgedTaskCommand = nil
        acknowledgedTaskToken = nil
        return command()
    }

    private func recordAcknowledgementFailure(_ outcome: CommandOutcome) {
        if case let .failed(failure) = outcome, failure != .taskGone {
            acknowledgementFailures &+= 1
        }
    }

    func setStatusAcknowledged(_ status: TaskStatus, for ids: [UUID],
                               settled: @escaping (CommandOutcome) -> Void) {
        _ = settlePendingTaskAcknowledgement()
        if status == .done, tab != .done {
            let visible = rows(for: tab)
            for id in ids {
                if let index = visible.firstIndex(where: { $0.id == id }) { hold(id, tab: tab, at: index) }
            }
        }
        acknowledgeCommand(ids, preview: { $0.status = status },
                           command: { [self] in setStatus(status, for: ids) }, settled: settled)
    }

    func toggleDoneAcknowledged(_ ids: [UUID], settled: @escaping (CommandOutcome) -> Void) {
        _ = settlePendingTaskAcknowledgement()
        let tasks = ids.compactMap { store.listedRecord(withID: $0) }
        let reopening = !tasks.isEmpty && tasks.allSatisfy { $0.status == .done }
        if !reopening, tab != .done {
            let visible = rows(for: tab)
            for id in ids {
                if let index = visible.firstIndex(where: { $0.id == id }) { hold(id, tab: tab, at: index) }
            }
        }
        acknowledgeCommand(ids, preview: { task in
            task.status = reopening
                ? (TaskStatus(rawValue: task.completedFromRaw ?? "") ?? .todo) : .done
        }, command: { [self] in toggleDone(ids) }, settled: settled)
    }

    func moveToBacklogAcknowledged(_ ids: [UUID], settled: @escaping (CommandOutcome) -> Void) {
        acknowledgeCommand(ids, preview: { $0.status = .backlog },
                           command: { [self] in moveToBacklog(ids) }, settled: settled)
    }

    func moveToNowAcknowledged(_ ids: [UUID], settled: @escaping (CommandOutcome) -> Void) {
        acknowledgeCommand(ids, preview: { $0.status = .todo },
                           command: { [self] in moveToNow(ids) }, settled: settled)
    }

    func restoreToNowAcknowledged(_ ids: [UUID], settled: @escaping (CommandOutcome) -> Void) {
        acknowledgeCommand(ids, preview: { $0.status = .todo },
                           command: { [self] in restoreToNow(ids) }, settled: settled)
    }

    func setPriorityAcknowledged(_ priority: TaskPriority, for ids: [UUID],
                                 settled: @escaping (CommandOutcome) -> Void) {
        acknowledgeCommand(ids, preview: { $0.priority = priority },
                           command: { [self] in setPriority(priority, for: ids) }, settled: settled)
    }

    func setDueDayAcknowledged(_ day: DueDay?, for ids: [UUID],
                               settled: @escaping (CommandOutcome) -> Void) {
        acknowledgeCommand(ids, preview: { $0.dueDay = day },
                           command: { [self] in setDueDay(day, for: ids) }, settled: settled)
    }

    func toggleTagAcknowledged(_ tag: String, for ids: [UUID],
                               settled: @escaping (CommandOutcome) -> Void) {
        let removing = tagState(tag, for: ids) == .on
        acknowledgeCommand(ids, preview: { task in
            if removing { task.tags.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame } }
            else if !task.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                task.tags.append(tag)
            }
        }, command: { [self] in toggleTag(tag, for: ids) }, settled: settled)
    }

    func deleteAcknowledged(_ ids: [UUID], settled: @escaping (CommandOutcome) -> Void) {
        acknowledgeCommand(ids, deleting: true, command: { [self] in delete(ids) }, settled: settled)
    }

    func toggleWorkingAcknowledged(_ ids: [UUID], settled: @escaping (CommandOutcome) -> Void) {
        _ = settlePendingTaskAcknowledgement()
        let tasks = ids.compactMap { store.record(withID: $0) }
        let target: TaskStatus = !tasks.isEmpty && tasks.allSatisfy { $0.status == .inProgress } ? .todo : .inProgress
        acknowledgeCommand(ids, preview: { $0.status = target },
                           command: { [self] in toggleWorking(ids) }, settled: settled)
    }

    /// The title field leaves the list immediately. Its original text and
    /// chips are restored before the transaction; a failed save reopens the
    /// editor with exactly what was submitted and its existing Retry line.
    func commitTitleAcknowledged(settled: @escaping (Bool) -> Void = { _ in }) -> Bool {
        _ = settlePendingTaskAcknowledgement()
        guard let id = editingTitleID, let task = store.listedRecord(withID: id),
              let patch = titlePatch(for: task) else { return commitTitle() }
        let input = titleEdit
        editingTitleID = nil
        acknowledgeCommand([id], preview: { task in
            if let title = patch.title { task.title = title }
            if let priority = patch.priority { task.priority = priority }
            if let tags = patch.tags { task.tags = tags }
            if let day = patch.dueDay { task.dueDay = day }
            if let time = patch.dueTimeMinutes { task.dueTimeMinutes = time }
        }, command: { [self] in
            editingTitleID = id
            titleEdit = input
            return commitTitle() ? .applied : .failed(CommandFailure(library.lastErrorMessage ?? "Couldn’t save the title."))
        }, settled: { outcome in settled(outcome.isApplied) })
        return true
    }

    /// Composer creation has a stable logical UUID during the optimistic
    /// frame and its eventual all-or-nothing task+writing save. The preview
    /// never enters the physical store or Undo history.
    @discardableResult
    func createAcknowledged<Created>(_ draft: TaskDraft, save: @escaping (UUID) -> Created?,
                                     settled: @escaping (Created?) -> Void) -> UUID {
        settlePendingCompletionAcknowledgements()
        let id = UUID()
        var copy = TaskRecord(id: id, title: draft.title, status: draft.status, priority: draft.priority)
        copy.tags = draft.tags
        copy.dueDay = draft.dueDay
        copy.dueTimeMinutes = draft.dueTimeMinutes
        acknowledgedCreated = [copy]
        acknowledgementRevision &+= 1
        let token = UUID()
        acknowledgedTaskToken = token
        acknowledgedTaskCommand = { [self] in
            let created = save(id)
            acknowledgedCreated = []
            acknowledgementRevision &+= 1
            if created == nil { acknowledgementFailures &+= 1 }
            settled(created)
            return created != nil
        }
        Task { @MainActor [self, delay = services.acknowledgementDelay] in
            try? await Task.sleep(for: delay)
            if acknowledgedTaskToken == token { _ = settlePendingTaskAcknowledgement() }
        }
        return id
    }

    /// The circle's click and Space (Direction A: one-click completion):
    /// an open task (to do, in progress or Later) is done; a done task goes
    /// back to what it was.
    @discardableResult
    func toggleDone(_ id: UUID) -> CommandOutcome {
        IdleLatencyTrace.span("task_toggle") {
            settlePendingCompletionAcknowledgements()
            guard let task = store.listedRecord(withID: id) else { return .failed(.taskGone) }
            return task.status == .done ? reopen(id) : complete(id)
        }
    }

    /// The right-click menu on several tasks: all done, or (when all are
    /// done already) all back, each as one step.
    @discardableResult
    func toggleDone(_ ids: [UUID]) -> CommandOutcome {
        IdleLatencyTrace.span("task_toggle") {
            settlePendingCompletionAcknowledgements()
            let tasks = ids.compactMap { store.listedRecord(withID: $0) }
            let reopeningAll = !tasks.isEmpty && tasks.allSatisfy { $0.status == .done }
            let outcome: CommandOutcome
            if reopeningAll {
                outcome = tasks.count == 1 ? reopen(tasks[0].id) : AtticSounds.play(.undone, after: library.reopenTasks(tasks.map(\.id)))
            } else if ids.count == 1 {
                outcome = complete(ids[0])
            } else {
                outcome = AtticSounds.play(.done, after: library.updateTasks(tasks.filter { $0.status != .done }.map(\.id), status: .done))
            }
            if outcome.isApplied {
                if reopeningAll && tasks.count > 1 {
                    for task in tasks { cancelHold(task.id) }
                    reloadDoneLogAfterChange()
                }
                pruneInvisibleSelection(on: tab)
            }
            return outcome
        }
    }

    /// ⇧Space and the right-click menu: start working on the tasks (the
    /// circle's centre dot), or stop when every one is already started.
    @discardableResult
    func toggleWorking(_ ids: [UUID]) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        let tasks = ids.compactMap { store.record(withID: $0) }
        guard !tasks.isEmpty else { return ids.isEmpty ? .applied : .failed(.taskGone) }
        let target: TaskStatus = tasks.allSatisfy { $0.status == .inProgress } ? .todo : .inProgress
        return setStatus(target, for: tasks.map(\.id))
    }

    /// Done in one step, with any open subtasks. The row holds its place
    /// for about a second, then slides into "Completed today". The store
    /// records where the task was finished from, in the same save.
    @discardableResult
    func complete(_ id: UUID) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        guard let task = store.record(withID: id) else { return .failed(.taskGone) }
        guard task.status != .done else { return .applied }
        let holdTab: TasksTab? = tab == .done ? nil : tab
        let index = holdTab.flatMap { holdTab in rows(for: holdTab).firstIndex { $0.id == id } }
        if let holdTab, let index { hold(id, tab: holdTab, at: index) }
        return finishCompletion(id)
    }

    /// Row/keyboard acknowledgement: give AppKit a frame opportunity before
    /// the synchronous, duplicate-safe family transaction. Other callers keep
    /// complete(_:) and its immediate CommandOutcome/Undo semantics.
    func completionAcknowledgementPending(for id: UUID) -> Bool {
        completingAfterAcknowledgement.contains(where: { $0.id == id })
    }

    func completeAcknowledged(_ id: UUID, settled: @escaping (CommandOutcome) -> Void) {
        guard let task = store.record(withID: id) else { settled(.failed(.taskGone)); return }
        guard task.status != .done else { settled(.applied); return }
        guard !completingAfterAcknowledgement.contains(where: { $0.id == id }) else { return }
        let holdTab: TasksTab? = tab == .done ? nil : tab
        let index = holdTab.flatMap { rows(for: $0).firstIndex { $0.id == id } }
        if let holdTab, let index { hold(id, tab: holdTab, at: index) }
        completingAfterAcknowledgement.append((id, settled))
        Task { @MainActor [self, delay = services.acknowledgementDelay] in
            // The next main-queue callback is not necessarily a drawn frame.
            // Allow at least one display interval before the blocking save.
            try? await Task.sleep(for: delay)
            guard completingAfterAcknowledgement.contains(where: { $0.id == id }) else { return }
            settlePendingCompletionAcknowledgements(through: id)
        }
    }

    /// Serialize acknowledged clicks with the next command's Undo history.
    /// An immediate Undo or a following edit must not jump past a tick whose
    /// durable completion has not yet entered the history. A scheduled task
    /// for an already-settled click has no remaining work to do.
    @discardableResult
    func settlePendingCompletionAcknowledgements(through id: UUID? = nil) -> Bool {
        var savedAny = settlePendingTaskAcknowledgement()
        while !completingAfterAcknowledgement.isEmpty {
            let next = completingAfterAcknowledgement.removeFirst()
            let outcome = finishCompletion(next.id)
            savedAny = savedAny || outcome.isApplied
            recordAcknowledgementFailure(outcome)
            next.settled(outcome)
            if next.id == id { break }
        }
        return savedAny
    }

    private func finishCompletion(_ id: UUID) -> CommandOutcome {
        let outcome = AtticSounds.play(.done, after: library.completeTask(id))
        if !outcome.isApplied { cancelHold(id) }
        return outcome
    }

    /// A done task back to what it was before the circle finished it
    /// (Astra 20): the state and place the store recorded when it was
    /// finished, with the subtasks finished along with it, whatever the undo
    /// history holds and across relaunches (to do when unknown). A Done log
    /// task comes back with its family.
    @discardableResult
    func reopen(_ id: UUID) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        let outcome = AtticSounds.play(.undone, after: library.reopenTasks([id]))
        if outcome.isApplied {
            cancelHold(id)
            reloadDoneLogAfterChange()
            pruneInvisibleSelection(on: tab)
        }
        return outcome
    }

    /// The Done log's loaded pages after a change to a task in it.
    func reloadDoneLogAfterEdit() {
        doneLogNeedsRead = true
        loadDoneLogIfNeeded()
    }

    /// Whether an edit to `ids` touched the Done log's loaded tasks.
    func reachesDoneLogAfterEdit(_ ids: [UUID]) -> Bool {
        ids.contains { id in doneLogTasks.contains { $0.id == id } }
    }

    /// The Done log's loaded pages after a task left it.
    private func reloadDoneLogAfterChange() {
        guard doneLogQuery != nil else { return }
        doneLogNeedsRead = true
        loadDoneLogIfNeeded()
    }

    private func cancelHold(_ id: UUID) {
        holdTasks[id]?.cancel()
        holdTasks[id] = nil
        held[id] = nil
    }

    private func hold(_ id: UUID, tab: TasksTab, at index: Int) {
        held[id] = HeldPlace(tab: tab, index: index,
                             list: HeldList(view: viewOptions(for: tab), search: trimmedQuery(for: tab), tag: tagPicks(on: tab),
                                            folded: folded(on: tab)))
        holdTasks[id]?.cancel()
        let delay = services.doneHold
        holdTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.releaseHold(id)
        }
    }

    func releaseHold(_ id: UUID) {
        holdTasks[id] = nil
        guard let place = held[id] else { return }
        // Reduce Motion: no travel at all (review 22); a shorter slide is
        // still a slide.
        let reduceMotion = AtticMotionPreference.reducesMotion
        #if DEBUG
        TasksPageRenderProbe.releasingHold = id
        #endif
        withAnimation(reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.doneSlide.animation(reduceMotion: false)) {
            _ = held.removeValue(forKey: id)
        }
        #if DEBUG
        TasksPageRenderProbe.releasingHold = nil
        #endif
        pruneInvisibleSelection(on: place.tab)
    }

    @discardableResult
    func setStatus(_ status: TaskStatus, for ids: [UUID]) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        if status == .done {
            let outcome = ids.count == 1 ? complete(ids[0]) : AtticSounds.play(.done, after: library.updateTasks(ids, status: .done))
            if outcome.isApplied { pruneInvisibleSelection(on: tab) }
            return outcome
        }
        let loggedOrDone = ids.filter { store.record(withID: $0)?.status == .done || store.record(withID: $0) == nil }
        if loggedOrDone == ids, status == .todo {
            return restoreToNow(ids)
        }
        if ids.count == 1 {
            let outcome = library.updateTask(ids[0], status: status, allowingUnfinishedSubtasks: true)
            if outcome.isApplied { pruneInvisibleSelection(on: tab) }
            return outcome
        }
        let outcome = library.updateTasks(ids, status: status)
        if outcome.isApplied { pruneInvisibleSelection(on: tab) }
        return outcome
    }

    /// Priority from the menu or the selection bar: one step, and an Undo
    /// toast once it saved (owner fix 5: every change to existing tasks has
    /// one). Nothing to change is not a change.
    @discardableResult
    func setPriority(_ priority: TaskPriority, for ids: [UUID]) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        let changing = ids.filter { store.listedRecord(withID: $0).map { $0.priority != priority } == true }
        guard !changing.isEmpty else { return .applied }
        let (outcome, step) = recordingToastStep {
            reachesDoneLog(changing)
                ? library.updateListedTasks(changing, priority: priority)
                : changing.count == 1
                    ? library.updateTask(changing[0], priority: priority)
                    : library.updateTasks(changing, priority: priority)
        }
        if reachesDoneLogAfterEdit(changing) { reloadDoneLogAfterEdit() }
        guard outcome.isApplied else { return outcome }
        pruneInvisibleSelection(on: tab)
        let name = priority.spokenTitle
        showToast(changing.count == 1 ? name : String(localized: "\(changing.count) tasks: \(name)"), undoing: step)
        return outcome
    }

    /// ⌘B and the menu: to Later (the backlog), with an Undo toast (a move).
    @discardableResult
    func moveToBacklog(_ ids: [UUID]) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        let movable = ids.filter { store.record(withID: $0).map { $0.listedStatus != .backlog } == true }
        guard !movable.isEmpty else { return .applied }
        let (succeeded, step) = recordingToastStep {
            movable.count == 1
                ? library.updateTask(movable[0], status: .backlog, allowingUnfinishedSubtasks: true)
                : library.updateTasks(movable, status: .backlog)
        }
        guard succeeded.isApplied else { return succeeded }
        selection.subtract(movable)
        pruneInvisibleSelection(on: tab)
        showToast(movable.count == 1 ? String(localized: "Moved to Backlog") : String(localized: "Moved \(movable.count) tasks to Backlog"), undoing: step)
        return succeeded
    }

    /// Back to Now as to do (from Later), with an Undo toast.
    @discardableResult
    func moveToNow(_ ids: [UUID]) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        let movable = ids.filter { store.record(withID: $0)?.listedStatus == .backlog }
        guard !movable.isEmpty else { return .applied }
        let (succeeded, step) = recordingToastStep {
            movable.count == 1 ? library.updateTask(movable[0], status: .todo) : library.updateTasks(movable, status: .todo)
        }
        guard succeeded.isApplied else { return succeeded }
        selection.subtract(movable)
        pruneInvisibleSelection(on: tab)
        showToast(movable.count == 1 ? String(localized: "Moved to Now") : String(localized: "Moved \(movable.count) tasks to Now"), undoing: step)
        return succeeded
    }

    /// A finished task (today's or the Done log's) back to Now as to do.
    @discardableResult
    func restoreToNow(_ id: UUID) -> CommandOutcome {
        restoreToNow([id])
    }

    /// Restore to Now for the menu's targets: one step, one save, one
    /// count-aware toast, and the restored rows leave the selection, only
    /// once it saved (round 4).
    @discardableResult
    func restoreToNow(_ ids: [UUID]) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        guard !ids.isEmpty else { return .applied }
        let (outcome, step) = recordingToastStep { library.restoreToNow(ids) }
        guard outcome.isApplied else { return outcome }
        selection.subtract(ids)
        if tab == .done {
            showToast(ids.count == 1 ? String(localized: "Restored to Now") : String(localized: "Restored \(ids.count) tasks to Now"), undoing: step)
        }
        doneLogNeedsRead = true
        loadDoneLogIfNeeded()
        pruneInvisibleSelection(on: tab)
        return outcome
    }

    /// Delete: to Recently Deleted, with the Undo toast (6 s; ⌘Z works too).
    /// Selection, the quick look and the toast change only once the delete
    /// saved; the caller moves focus only then (Astra 6).
    @discardableResult
    func delete(_ ids: [UUID]) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        // Done's rows too (round 10): a Done log task goes to Recently
        // Deleted with its family, and Undo puts it back in the log.
        let live = ids.filter { store.listedRecord(withID: $0) != nil }
        guard !live.isEmpty else { return .failed(.taskGone) }
        let title = live.count == 1 ? store.listedRecord(withID: live[0])?.title : nil
        let archived = reachesDoneLog(live)
        let (outcome, step) = recordingToastStep { archived ? library.deleteListedTasks(live) : library.deleteTasks(live) }
        guard outcome.isApplied else { return outcome }
        AtticSounds.play(.trashed)
        if archived || tab == .done { reloadDoneLogAfterEdit() }
        if doneDetailID.map(live.contains) == true { doneDetailID = nil }
        selection.subtract(live)
        if let anchor = selectionAnchor, live.contains(anchor) { selectionAnchor = nil }
        expanded.subtract(live)
        pruneInvisibleSelection(on: tab)
        // Orchestrator decision 2026-10-23: deletion includes each task's writing.
        let withWriting = live.filter(noteOwners.contains).count
        if let title {
            showToast(String(localized: "“\(title)” deleted"), undoing: step)
        } else if withWriting > 0 {
            showToast(String(localized: "\(live.count) tasks deleted, \(withWriting) with writing"), undoing: step)
        } else {
            showToast(String(localized: "\(live.count) tasks deleted"), undoing: step)
        }
        return outcome
    }

    // MARK: - Order

    /// ⌘↑ ⌘↓: one place up or down within the task's group. At either end
    /// of the group nothing moves (`.applied`: nothing needed to change).
    @discardableResult
    func moveBy(_ id: UUID, offset: Int) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        guard let task = store.record(withID: id) else { return .failed(.taskGone) }
        let group = store.orderGroupRecords(of: task)
        guard let index = group.firstIndex(where: { $0.id == id }) else { return .failed(.taskGone) }
        let destination = index + offset
        guard group.indices.contains(destination) else { return .applied }
        // How the rows take their places is the page's to decide (its list
        // animates a reorder, or dissolves the two rows that exchanged
        // places, `TasksPage.reorderWithoutCrossing`): a transaction opened
        // here would override that choice.
        return library.moveTask(id, toIndex: destination)
    }

    /// A drag reorder: the row lands at `index` within its group.
    @discardableResult
    func move(_ id: UUID, toGroupIndex index: Int) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        return library.moveTask(id, toIndex: index)
    }

    // MARK: - Title and subtasks

    func beginEditingTitle(_ id: UUID) {
        settlePendingCompletionAcknowledgements()
        // A Done log task's title too (round 10: Done's Edit Title).
        guard let task = store.listedRecord(withID: id), editingTitleID != id else { return }
        // Another editor's changes are saved first (review 2).
        guard finishEditing() else { return }
        // The words the title already has stay words: only shorthand typed
        // now applies (review 17: a rename never re-reads "today").
        var edit = TaskAddBarText(text: task.title)
        edit.dismissAllRecognised(parser: parser)
        titleEdit = edit
        titleEditCaret = nil
        titleEditSelection = nil
        titleHistory.reset()
        editingTitleID = id
    }

    /// Return (or leaving the field) saves the title. The editor closes only
    /// once the save succeeded: a failed save keeps the field open with the
    /// text and "Not saved · Retry". Returns whether the edit is finished.
    @discardableResult
    func commitTitle() -> Bool {
        settlePendingCompletionAcknowledgements()
        guard let id = editingTitleID else { return true }
        guard let task = store.listedRecord(withID: id), let patch = titlePatch(for: task) else {
            editingTitleID = nil
            clearFailure(.title(id))
            return true
        }
        let saved = store.record(withID: id) == nil
            ? library.updateListedTasks([id], title: patch.title, priority: patch.priority, tags: patch.tags,
                                        dueDay: patch.dueDay.map { .some($0) },
                                        dueTimeMinutes: patch.dueTimeMinutes.map { .some($0) })
            : library.updateTask(id, title: patch.title, priority: patch.priority, tags: patch.tags,
                                 dueDay: patch.dueDay.map { .some($0) },
                                        dueTimeMinutes: patch.dueTimeMinutes.map { .some($0) })
        if store.record(withID: id) == nil { reloadDoneLogAfterEdit() }
        guard saved.isApplied else {
            failedSave = .title(id)
            return false
        }
        editingTitleID = nil
        clearFailure(.title(id))
        if patch.dueDay != nil { followDatedOutOfLater([id]) }
        pruneInvisibleSelection(on: tab)
        return true
    }

    /// What saving the title edit changes (review 17: a patch, never a
    /// rebuild): the title without its new shorthand; new tags added to the
    /// task's; a new date or priority replacing the old. Anything not typed
    /// stays as it was. Nil when nothing changes (or the title is empty).
    struct TitlePatch: Equatable {
        var title: String?
        var tags: [String]?
        var dueDay: DueDay?
        var dueTimeMinutes: Int?
        var priority: TaskPriority?
    }

    func titlePatch(for task: TaskRecord) -> TitlePatch? {
        let parts = titleEdit.parts(parser: parser, existingDay: task.dueDay)
        let title = TaskDraftBuilder.collapsed(parts.title)
        var patch = TitlePatch()
        // Only shorthand ("#home" alone) keeps the title it had.
        if !title.isEmpty, title != task.title { patch.title = title }
        let tags = AtticTag.normalizedSet(task.tags + parts.tags)
        if Set(tags.map { $0.lowercased() }) != Set(task.tags.map { $0.lowercased() }) { patch.tags = tags }
        if let day = parts.dueDay, day != task.dueDay { patch.dueDay = day }
        if let time = parts.dueTimeMinutes, time != task.dueTimeMinutes { patch.dueTimeMinutes = time }
        if let priority = parts.priority, priority != task.priority { patch.priority = priority }
        guard patch != TitlePatch() else { return nil }
        if title.isEmpty, patch.tags == nil, patch.dueDay == nil, patch.dueTimeMinutes == nil, patch.priority == nil { return nil }
        return patch
    }

    private func clearFailure(_ failure: FailedSave) {
        if failedSave == failure { failedSave = nil }
    }

    func cancelEditing() {
        if renamingSubtaskID != nil { cancelSubtaskRename() }
        if case .title? = failedSave { failedSave = nil }
        if case .newSubtask? = failedSave { failedSave = nil }
        // Only what changes (round 11): each assignment redraws every row
        // of the page shown, and a tab click came through here.
        if editingTitleID != nil { editingTitleID = nil }
        if newSubtaskParentID != nil { newSubtaskParentID = nil }
        if !newSubtaskTitle.isEmpty { newSubtaskTitle = "" }
    }

    func toggleExpanded(_ id: UUID) {
        if expanded.contains(id) {
            // Closing the quick look saves a subtask being written; if that
            // fails it stays open with the text and Retry (review 2).
            if newSubtaskParentID == id {
                guard commitNewSubtask() else { return }
                newSubtaskParentID = nil
                newSubtaskTitle = ""
            }
            // Likewise a subtask being renamed here: a failed save keeps
            // the quick look open with the text and Retry (round 10b).
            if let renaming = renamingSubtaskID, store.record(withID: renaming)?.parentID == id {
                guard commitSubtaskRename() else { return }
            }
            expanded.remove(id)
            quickLookOrder[id] = nil
        } else {
            expanded.insert(id)
        }
    }

    /// While a quick look is open its subtasks keep the order they had when
    /// it opened (review 21): ticking several never moves one away from the
    /// pointer. New ones join at the end; closing it lets the order settle.
    private var quickLookOrder: [UUID: [UUID]] = [:]

    func quickLookSubtasks(of id: UUID, _ subtasks: [TaskRecord]) -> [TaskRecord] {
        guard let order = quickLookOrder[id] else {
            quickLookOrder[id] = subtasks.map(\.id)
            return subtasks
        }
        let ranks = Dictionary(order.enumerated().lazy.map { ($0.element, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        var known: [(rank: Int, offset: Int, item: TaskRecord)] = []
        var new: [TaskRecord] = []
        for (offset, item) in subtasks.enumerated() {
            if let rank = ranks[item.id] {
                known.append((rank, offset, item))
            } else {
                new.append(item)
            }
        }
        // Physical replicas share a rank: they keep their input order.
        known.sort { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
        if !new.isEmpty { quickLookOrder[id] = order + new.map(\.id) }
        return known.map(\.item) + new
    }

    /// A subtask moved on purpose (round 10; also its Undo and Redo, round
    /// 10b): the open quick look takes the family's order again, and the
    /// rows built with the held order are dropped. (Ticking a box does not
    /// come here: it keeps the hold.)
    func releaseQuickLookOrder(of id: UUID) {
        quickLookOrder[id] = nil
        // The family's row may already be projected with the held order (a
        // store change syncs the drawn rows in its own call, before this
        // send): drop it on every tab, or the rebuilt list reuses it.
        for tab in Array(rowProjections.keys) { removeRowProjection(id, from: tab) }
        rowsCache = [:]
        queueRowStateSync()
    }

    func setExpanded(_ id: UUID, _ open: Bool) {
        if open != expanded.contains(id) { toggleExpanded(id) }
    }

    /// An empty editor's Backspace removes its own line, then edits the
    /// previous visible sibling at its end. Store deletion remains the
    /// library's duplicate-safe, fallible, undoable operation.
    @discardableResult
    func backspaceEmptySubtask() -> Bool {
        settlePendingCompletionAcknowledgements()
        if let parent = newSubtaskParentID {
            guard newSubtaskTitle.isEmpty else { return false }
            let previous = quickLookSubtasks(of: parent, store.subtaskRecords(of: parent)).last?.id
            newSubtaskParentID = nil
            if let previous { beginRenamingSubtask(previous) }
            library.undo.record(UndoStep(name: String(localized: "Remove empty subtask"), undoOutcome: { [weak self] in
                guard let self, self.store.record(withID: parent) != nil else { return .obsolete }
                guard self.canRestoreEmptySubtaskLine else { return .failed }
                self.cancelEditing()
                self.beginAddingSubtask(to: parent)
                return .applied
            }, redoOutcome: { [weak self] in
                guard let self, self.store.record(withID: parent) != nil else { return .obsolete }
                guard self.canRestoreEmptySubtaskLine else { return .failed }
                self.cancelEditing()
                if let previous { self.beginRenamingSubtask(previous) }
                return .applied
            }), in: .tasks)
            return true
        }
        guard let id = renamingSubtaskID, subtaskRename.isEmpty,
              let parent = store.record(withID: id)?.parentID else { return false }
        let siblings = quickLookSubtasks(of: parent, store.subtaskRecords(of: parent))
        let previous = siblings.firstIndex(where: { $0.id == id }).flatMap { $0 > 0 ? siblings[$0 - 1].id : nil }
        guard deleteSubtask(id).isApplied else { return false }
        if let previous { beginRenamingSubtask(previous) }
        return true
    }

    /// Undo closures must never save/record another history step while
    /// UndoRoute is applying one. Dirty native typing keeps its own Undo
    /// first; a direct page Undo also preserves that draft and its history.
    private var canRestoreEmptySubtaskLine: Bool {
        if hasUnsavedEdit { return false }
        if let id = renamingSubtaskID, subtaskRename != store.record(withID: id)?.title { return false }
        return newSubtaskTitle.isEmpty
    }

    func beginAddingSubtask(to id: UUID) {
        guard newSubtaskParentID != id else { return }
        guard finishEditing() else { return }
        expanded.insert(id)
        newSubtaskTitle = ""
        newSubtaskParentID = id
    }

    /// Return in the new-subtask field: adds it (shorthand understood) and
    /// keeps the field for the next one.
    @discardableResult
    func commitNewSubtask() -> Bool {
        settlePendingCompletionAcknowledgements()
        guard let parentID = newSubtaskParentID else { return true }
        let text = TaskAddBarText(text: newSubtaskTitle)
        guard let draft = text.draft(parser: parser, status: .todo, parentID: parentID) else {
            newSubtaskParentID = nil
            return true
        }
        guard library.createTasks([draft]) != nil else {
            failedSave = .newSubtask(parentID)
            return false
        }
        clearFailure(.newSubtask(parentID))
        newSubtaskTitle = ""
        return true
    }

    /// A subtask's box in the quick look. The outcome carries the store's
    /// reason on failure, also for failures the store files under the
    /// family (Astra 6): the quick look shows it where the box is.
    @discardableResult
    func toggleSubtask(_ id: UUID) -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        guard let task = store.record(withID: id) else { return .failed(.taskGone) }
        let isDone = task.status == .done
        return AtticSounds.play(isDone ? .undone : .done, after: library.updateTask(id, status: isDone ? .todo : .done))
    }

    // MARK: - Add bar

    /// The add bar always adds (Direction A): to Later on Later, to Now on
    /// Now and on Done.
    var addStatus: TaskStatus { tab == .backlog ? .backlog : newOpenStatus(from: tab) }

    /// A new open task's state from `tab`: In Progress while Now shows only
    /// in-progress tasks (Accepted 2026-11-13, "+" while filtered), so it
    /// doesn't vanish as you make it; otherwise to do.
    func newOpenStatus(from tab: TasksTab) -> TaskStatus {
        tab == .now && viewOptions(for: .now).status == .inProgress ? .inProgress : .todo
    }

    /// "+" while tags are picked: an empty draft starts with them (as the
    /// strip's Tags would add them), so the new task stays in view.
    func startDraftFromFilter() {
        let picks = tagPicks(on: tab)
        guard !picks.isEmpty, addBar == TaskAddBarText() else { return }
        addBar.picked.tags = picks.tags
        addBarState.seededTags = picks.tags
    }

    var addPlaceholder: String {
        switch tab {
        case .now, .done: String(localized: "Add a task")
        case .backlog: String(localized: "Add to Backlog")
        }
    }

    /// The Done page's search field.
    var searchPlaceholder: String { String(localized: "Search done tasks") }


    /// Return adds and keeps the bar focused; ⌘Return also reveals the new
    /// task. Returns the new task.
    @discardableResult
    func submitAddBar(openingPage: Bool = false) -> UUID? {
        settlePendingCompletionAcknowledgements()
        guard composerFilesReadyForSubmission() else { return nil }
        // Submitting finishes the words at the end (round 8, G1): a date or
        // priority typed after a pick, still at the caret (`Call !` then
        // Return), replaces the pick as a finished one does. Words that are
        // no piece (`friend`, `money`) stay words. Only the saved task sees
        // it: a failed save keeps the draft exactly as it was.
        var finished = addBar
        finished.typedReplacesPicks(parser: parser, caret: nil)
        guard let draft = finished.draft(parser: parser, status: addStatus) else { return nil }
        // Files added while it was written are saved with it, in the task's
        // own save (O17-06). They are all copied by now, or Return was
        // refused above, and they leave the draft only once it is saved.
        let files = composerFilesForSave()
        var saving = draft
        saving.attachments = files.references
        let (createdTasks, step) = recordingToastStep { library.createTasks([saving]) }
        guard let task = createdTasks?.first else { return nil }
        composerFilesSaved(files, on: task.title)
        addBarState.clearDraft()
        keepInView(task.id, on: tab)
        startDraftFromFilter()
        AtticSounds.play(.created)
        selectOnly(nil)
        var revealed = false
        if openingPage {
            revealed = show(task.id) == .shown
        }
        addedRequest = ScrollRequest(id: task.id)
        // A requested reveal can be blocked by another unsaved edit. Only
        // suppress the out-of-view feedback once the task is actually shown.
        if tab == .done, !revealed { showToast(String(localized: "Added to Now"), undoing: step) }
        // Added where the view or a Find hides it (item 6): say so.
        else if !revealed, narrows(tab), !rows(for: tab).contains(where: { $0.id == task.id }) {
            showToast(String(localized: "Added · hidden by this view"), undoing: step)
        }
        return task.id
    }

    /// Preparing a provider cannot consume this draft yet. Keep the choice
    /// explicit: a later file callback must never submit a changed draft.
    func composerFilesReadyForSubmission() -> Bool {
        // A file still being staged or copied: nothing is created and
        // nothing is cleared until Attic has its copy.
        guard !composerFilesArePrepared else { return true }
        toasts.show(String(localized: "Preparing files · try again in a moment"),
                    actionTitle: String(localized: "OK"), answersUndoKey: false, action: {})
        return false
    }

    /// Pasted lines: one task per line, or all of them as one task.
    /// The offer stays (with "Not saved · Retry") until the tasks exist.
    func acceptPaste(asOne: Bool) {
        settlePendingCompletionAcknowledgements()
        guard composerFilesReadyForSubmission() else { return }
        guard let offer = pasteOffer else { return }
        let builder = TaskDraftBuilder(parser: parser, status: addStatus)
        let drafts = builder.drafts(from: offer.text, mode: asOne ? .single : .onePerLine)
        // A paste consumes the same draft as Return. For one-per-line, its
        // files belong to the first task, which the page reveals, and are
        // saved with it in the batch's own save.
        let files = composerFilesForSave()
        var saving = drafts
        if !saving.isEmpty { saving[0].attachments = files.references }
        let (createdTasks, step) = recordingToastStep { library.createTasks(saving) }
        guard let created = createdTasks else {
            failedSave = .paste
            lastPasteAsOne = asOne
            return
        }
        composerFilesSaved(files, on: created.first?.title ?? "")
        clearFailure(.paste)
        pasteOffer = nil
        // The bar is empty once the tasks exist, as after a single add (round
        // 12, CU: the draft stayed behind the batch).
        addBarState.clearDraft()
        // The same observable success as a single add (round 4): the first
        // new row comes into view; from Done, a toast says where they went;
        // VoiceOver hears how many were added.
        if let first = created.first { addedRequest = ScrollRequest(id: first.id) }
        let message = created.count == 1
            ? (tab == .done ? String(localized: "Added to Now") : String(localized: "Added 1 task"))
            : (tab == .done ? String(localized: "Added \(created.count) tasks to Now") : String(localized: "Added \(created.count) tasks"))
        if tab == .done { showToast(message, undoing: step) }
        AccessibilityNotification.Announcement(message).post()
    }

    /// A task (or the first of pasted tasks) just added: the list brings it
    /// into view without selecting it.
    @StoredThenSent var addedRequest: ScrollRequest?

    private var lastPasteAsOne = false

    /// "Retry" after a failed paste: the same choice again.
    func retryPaste() {
        acceptPaste(asOne: lastPasteAsOne)
    }

    func dismissPasteOffer() {
        pasteOffer = nil
        clearFailure(.paste)
    }

    // MARK: - Undo and the toast

    /// ⌘Z with no text being edited (a field's own typing comes first).
    /// The toast goes only once the undo applied; a failure is the store's
    /// notice (Astra 23).
    @discardableResult
    func undo() -> CommandOutcome {
        // While this page's toast offers Undo, ⌘Z is that toast's button
        // (it says "Undo with Command-Z"): its own step, or why not. A
        // tick still waiting to save is newer than the toast: ⌘Z is its.
        let waiting = acknowledgedTaskCommand != nil || !completingAfterAcknowledgement.isEmpty
        return !waiting && toastOffersUndo ? toasts.performAction() : undo(exactly: nil)
    }

    /// ⌘Z, and the toast's Undo (`step`): the toast's own step and nothing
    /// else, while it offers it (board id toast-undo-obsolete-step).
    private func undo(exactly step: UUID?) -> CommandOutcome {
        let hadPending = acknowledgedTaskCommand != nil || !completingAfterAcknowledgement.isEmpty
        let savedPending = settlePendingCompletionAcknowledgements()
        // A failed acknowledged click never acquired an Undo step. Do not
        // let ⌘Z reach back into an unrelated earlier saved task edit. A
        // toast's Undo names its step and can't reach anything else: it
        // undoes that step, or its failure says why (review of PR 100).
        if step == nil, hadPending && !savedPending { return .applied }
        let outcome = step.map { library.undo(in: .tasks, exactly: $0) } ?? library.undo(in: .tasks)
        if outcome.isApplied {
            // Undo may restore a still-held completed row. Show its genuine
            // status immediately instead of keeping a false checked tick.
            for id in Array(held.keys) where store.record(withID: id)?.status != .done { cancelHold(id) }
            dismissToast()
            reloadDoneLogAfterChange()
            pruneInvisibleSelection(on: tab)
            // The step is undone: the next ⌘Z is the field's typing again,
            // and ⇧⌘Z brings the step back.
            stepAtLastTextEdit = library.undo.undoStepID(in: .tasks)
            taskRedoIsNext = true
        }
        return outcome
    }

    @discardableResult
    func redo() -> CommandOutcome {
        settlePendingCompletionAcknowledgements()
        let outcome = library.redo(in: .tasks)
        if outcome.isApplied {
            reloadDoneLogAfterChange()
            pruneInvisibleSelection(on: tab)
            stepAtLastTextEdit = library.undo.undoStepID(in: .tasks)
        }
        return outcome
    }

    // MARK: Who owns ⌘Z while a field has the keyboard (round 13)

    /// The newest Tasks step when the user last edited a draft (the add bar
    /// or a title editor). A step recorded after that is a change made
    /// elsewhere since (a row menu, a click) and is what ⌘Z reverses first,
    /// though a draft is still on screen (round 13, review 61: ⌘Z after a
    /// task-menu change edited the composer). Typing again gives ⌘Z back to
    /// the field.
    private var stepAtLastTextEdit: UUID?
    private var taskRedoIsNext = false

    /// A draft was edited: text Undo is the field's until a task change
    /// happens after this.
    func noteTextEdit() {
        settlePendingCompletionAcknowledgements()
        stepAtLastTextEdit = library.undo.undoStepID(in: .tasks)
        taskRedoIsNext = false
    }

    /// A task change is newer than the draft's last edit: ⌘Z belongs to it.
    var taskChangeOwnsUndo: Bool {
        if acknowledgedTaskCommand != nil || !completingAfterAcknowledgement.isEmpty { return true }
        guard let top = library.undo.undoStepID(in: .tasks) else { return false }
        return top != stepAtLastTextEdit
    }

    /// The step a claimed ⌘Z just undid is waiting for ⇧⌘Z.
    var taskChangeOwnsRedo: Bool {
        acknowledgedTaskCommand == nil && completingAfterAcknowledgement.isEmpty && taskRedoIsNext && library.undo.canRedo(in: .tasks)
    }

    /// Posts "… · Undo" to the shell's toast host (6 s, held while the
    /// pointer rests on it); its button undoes the step it announced, and
    /// only that step: a newer change (a task added, a title edited, an
    /// agent's edit) takes the toast away, and its button never reaches
    /// past the step it names.
    /// `step` is the one the command recorded (`recordingToastStep`); a
    /// command that recorded none has nothing to offer. It is passed, never
    /// kept: a step left by a command that showed no toast (an add on Now)
    /// can't be named by a later one.
    func showToast(_ message: String, undoing step: UUID?) {
        guard let step else { return }
        postedToastStep = step
        postedToastID = toasts.show(message, performing: { [weak self] in
            guard let self else { return .applied }
            let outcome = self.undo(exactly: step)
            // The toast says it where the Undo was pressed; the same
            // sentence is not repeated in the panel's notice.
            if let failure = outcome.failure, self.store.lastErrorMessage == failure.message { self.store.dismissError() }
            return outcome
        }).id
    }

    /// This page's toast still offers Undo: not once it says why one
    /// failed, nor once a newer step superseded it (its watch takes it
    /// down a turn later).
    private var toastOffersUndo: Bool {
        guard let current = toasts.current, current.id == postedToastID, !current.isFailure else { return false }
        return library.undo.undoStepID(in: .tasks) == postedToastStep
    }

    /// Runs a command whose toast may offer Undo: its value, and the step
    /// it recorded in the Tasks history, for `showToast(_:undoing:)`.
    func recordingToastStep<T>(_ command: () -> T) -> (value: T, step: UUID?) {
        library.undo.recordingStep(in: .tasks, command)
    }

    /// A change after the toast's step (or an undo of it) makes the toast
    /// stale: it goes.
    private func dismissToastIfSuperseded() {
        guard postedToastID != nil, library.undo.undoStepID(in: .tasks) != postedToastStep else { return }
        // A failed Undo's message stays until its own button (Retry, which
        // then finds nothing to do, or OK) or a newer toast.
        guard toasts.current?.isFailure != true else { return }
        dismissToast()
        postedToastID = nil
    }

    private var postedToastStep: UUID?

    /// Dismisses the toast only when it is this page's (another page's
    /// toast is not the Tasks history's to take away).
    func dismissToast() {
        guard let current = toasts.current, current.id == postedToastID else { return }
        toasts.dismiss()
    }

    private var postedToastID: UUID?

    /// Without the host's task pages (previews, tests): a task in the Done
    /// log opens its read-only details here, its subtasks and the files it
    /// kept. A task in the lists has nothing to open (its files show as
    /// its tiles; Accepted 2026-11-01 "Task rows: no paperclip count").
    func openPage(_ id: UUID) {
        guard store.record(withID: id) == nil, store.listedRecord(withID: id) != nil else { return }
        doneDetailID = id
    }

    /// The Done log task whose details are open.
    @StoredThenSent var doneDetailID: UUID? {
        didSet { if doneDetailID != oldValue { rowStatesChanged([oldValue, doneDetailID]) } }
    }

    struct DoneDetail: Equatable {
        let title: String
        let finished: String
        /// What the task still carries (follow-up part 2, L6): its due date,
        /// priority and tags, which its Done row does not show ("Due Tue 30
        /// Sep · !! High · #launch"); nil when it has none.
        var metadata: String? = nil
        let subtasks: [AtticSubtaskModel]
        let files: [TaskImageReference]

        static func == (lhs: DoneDetail, rhs: DoneDetail) -> Bool {
            lhs.title == rhs.title && lhs.finished == rhs.finished && lhs.metadata == rhs.metadata && lhs.files == rhs.files
                && lhs.subtasks.map(\.id) == rhs.subtasks.map(\.id)
        }
    }

    /// A finished task's metadata line for its details (L6): the due date
    /// in the row's words, the priority with its mark, then its tags.
    func doneMetadata(for task: TaskRecord) -> String? {
        var parts: [String] = []
        if let day = task.dueDay {
            parts.append(String(localized: "Due \(dueText(day))"))
        }
        if task.priority != .none, let mark = task.priority.mark {
            parts.append("\(mark) \(task.priority.detailTitle)")
        }
        if !task.tags.isEmpty {
            parts.append(task.tags.map { "#" + $0 }.joined(separator: " "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func doneDetail(for id: UUID) -> DoneDetail? {
        guard let task = store.listedRecord(withID: id) else { return nil }
        let calendar = services.calendar()
        let finished = task.completedAt.map {
            String(localized: "Finished \(TaskRowPresentation.doneDayTitle($0, today: services.now(), calendar: calendar, locale: services.locale))")
        } ?? String(localized: "Finished")
        let children = store.record(withID: id) != nil ? store.subtaskRecords(of: id) : (doneLogChildren[id] ?? store.doneLogSubtaskRecords(of: id))
        return DoneDetail(
            title: task.title,
            finished: finished,
            metadata: doneMetadata(for: task),
            subtasks: children.map { AtticSubtaskModel(id: $0.id, title: $0.title, isDone: $0.status == .done) },
            files: store.fileMigration.rowFiles(for: task)
        )
    }
}

// MARK: - Row states (slice 1b)

extension TasksPageModel {
    /// What the tab's list holds now, read without building anything: the
    /// rows as last built and the selection runs over them. Nil rows: the
    /// list is not built (each state keeps its row until it is). Lazy: an
    /// index of the rows only once more than a few are looked up, the runs
    /// only when a run is asked for with more than one row selected, Done's
    /// days flattened only for those.
    private struct RowStateList {
        private enum Source {
            case none
            case list(rows: [TasksListRow], ids: [UUID])
            case done([TasksDoneDay])
        }

        let tab: TasksTab
        private let source: Source
        private let selected: Set<UUID>
        private let expanded: Set<UUID>
        private var flat: [TasksListRow]?
        private var index: [UUID: Int]?
        private var runs: [UUID: AtticSelectionRun]?
        private var lookups = 0
        /// The DEBUG oracle's lists do not count as list work.
        var counts = true

        init(tab: TasksTab, list: (rows: [TasksListRow], ids: [UUID])?, done: [TasksDoneDay]?,
             selected: Set<UUID>, expanded: Set<UUID>) {
            self.tab = tab
            if let list { source = .list(rows: list.rows, ids: list.ids) } else if let done { source = .done(done) } else { source = .none }
            self.selected = selected
            self.expanded = expanded
        }

        var isBuilt: Bool { if case .none = source { false } else { true } }

        private mutating func rows() -> [TasksListRow] {
            switch source {
            case .none: return []
            case let .list(rows, _): return rows
            case let .done(days):
                if let flat { return flat }
                let rows = days.flatMap(\.rows)
                flat = rows
                if counts { TasksPageModel.noteRowStateListWork(tab) }
                return rows
            }
        }

        /// Every listed row, in order (Done's days flattened once).
        mutating func listedRows() -> [TasksListRow] { rows() }

        /// Whether any of `ids` is listed: a scan of the list as it is,
        /// building and counting nothing.
        func lists(any ids: Set<UUID>) -> Bool {
            switch source {
            case .none: return false
            case let .list(_, listIDs): return listIDs.contains(where: ids.contains)
            case let .done(days): return days.contains { $0.rows.contains { ids.contains($0.id) } }
            }
        }

        mutating func row(_ id: UUID) -> TasksListRow? {
            guard isBuilt else { return nil }
            lookups += 1
            if index == nil, lookups <= 4 {
                if case let .done(days) = source, flat == nil {
                    for day in days { if let row = day.rows.first(where: { $0.id == id }) { return row } }
                    return nil
                }
                return rows().first { $0.id == id }
            }
            if index == nil {
                let rows = rows()
                var built: [UUID: Int] = [:]
                built.reserveCapacity(rows.count)
                for (offset, row) in rows.enumerated() where built[row.id] == nil { built[row.id] = offset }
                index = built
                if counts { TasksPageModel.noteRowStateListWork(tab) }
            }
            return index?[id].map { rows()[$0] }
        }

        /// `TasksSelectionRuns.make`'s run for `id` (single with one row
        /// or none selected, without building anything).
        mutating func run(_ id: UUID) -> AtticSelectionRun {
            guard isBuilt, selected.count > 1 else { return .single }
            if runs == nil {
                let ids: [UUID]
                if case let .list(_, listIDs) = source { ids = listIDs } else { ids = rows().map(\.id) }
                runs = TasksSelectionRuns.make(ids: ids, selected: selected, expanded: expanded)
                if counts { TasksPageModel.noteRowStateListWork(tab) }
            }
            return runs?[id] ?? .single
        }
    }

    #if DEBUG
    /// Tests: how many times a tab's rows were indexed, flattened or had
    /// their runs worked out for row states.
    nonisolated(unsafe) static var rowStateListWork: [TasksTab: Int] = [:]
    #endif

    nonisolated fileprivate static func noteRowStateListWork(_ tab: TasksTab) {
        #if DEBUG
        rowStateListWork[tab, default: 0] += 1
        #endif
    }

    /// Side-effect free: reads the caches, builds and counts nothing.
    private func rowStateList(_ tab: TasksTab) -> RowStateList {
        if tab == .done {
            return RowStateList(tab: tab, list: nil, done: doneCache?.days, selected: selection, expanded: expanded)
        }
        let snapshot = rowsCache[tab]
        return RowStateList(tab: tab, list: snapshot.map { ($0.rows, $0.ids) }, done: nil, selected: selection, expanded: expanded)
    }

    /// The one derivation of a row's state from the model. Every writer
    /// and the DEBUG oracle call it; nothing sets a field by hand.
    private func derivedRowState(_ id: UUID, tab: TasksTab, row: TasksListRow, run: AtticSelectionRun) -> TasksRowStateValue {
        let renaming = renamingSubtaskID.flatMap { subtask in row.subtasks.contains { $0.id == subtask } ? subtask : nil }
        return TasksRowStateValue(
            row: row,
            isSelected: selection.contains(id),
            run: run,
            isExpanded: expanded.contains(id) && row.status != .done,
            isEditingTitle: editingTitleID == id,
            isFocused: keyboardFocus == AtticRowFocusID(page: tab.rawValue, id: id),
            failure: TasksRowFailureState(titleNotSaved: failedSave == .title(id),
                                          newSubtaskNotSaved: failedSave == .newSubtask(id),
                                          row: rowFailure?.id == id ? rowFailure : nil),
            isDoneDetailOpen: tab == .done && doneDetailID == id,
            subtaskEditing: TasksRowSubtaskEditing(isNewSubtaskParent: newSubtaskParentID == id,
                                                   isRenameParent: renamingSubtaskParentID == id,
                                                   renamingID: renaming,
                                                   renameFailed: subtaskRenameFailed && renaming != nil))
    }

    /// A list not built (its cache emptied until the next pass) keeps the
    /// state's row and run as they are.
    private func derived(_ state: TasksRowState, in list: inout RowStateList) -> TasksRowStateValue {
        guard list.isBuilt else { return derivedRowState(state.id, tab: state.tab, row: state.value.row, run: state.value.run) }
        let row = list.row(state.id) ?? state.value.row
        return derivedRowState(state.id, tab: state.tab, row: row, run: list.run(state.id))
    }

    /// The state a cell of `row` on `tab` observes: its live entry, or a
    /// new one (the row's cell builds for the first time, or again after
    /// the row left the list and came back), worked out from the row and
    /// run the page's pass already has: no list is read.
    func rowState(for row: TasksListRow, tab: TasksTab, run: AtticSelectionRun) -> TasksRowState {
        if let state = rowStates[tab]?[row.id] { return state }
        let state = TasksRowState(id: row.id, tab: tab, value: derivedRowState(row.id, tab: tab, row: row, run: run))
        // A tab's first state is made from the list as built now.
        if rowStates[tab]?.isEmpty ?? true { rowStatesBuild[tab] = rowListBuilds[tab, default: 0] }
        rowStates[tab, default: [:]][row.id] = state
        return state
    }

    // MARK: Row states follow their lists (PR 48 round 3)

    /// A tab's list was built (`keep`, Done's days). Nothing is written
    /// here: the read that built it may be running in a body. The tab's
    /// states are behind until `syncRowStates` brings them up.
    private func rowListBuilt(_ tab: TasksTab) {
        rowListBuilds[tab, default: 0] &+= 1
        guard !rowStateSyncing, rowStates[tab]?.isEmpty == false else { return }
        #if DEBUG
        rowListBuiltOutsideASyncBy[tab] = Thread.callStackReturnAddresses
        #endif
        queueRowStateSync()
    }

    #if DEBUG
    /// The frames of ours in `addresses`, and the run loop's and SwiftUI's
    /// that tell a pass in the run loop from one inside a send or a layout.
    private static func lateRouteFrames(_ addresses: [NSNumber]?) -> String {
        guard let addresses else { return "" }
        let marks = ["Attic", "CFRunLoopDo", "CFRUNLOOP_IS", "flushTransactions", "layoutSubtree", "displayIfNeeded",
                     "ObservableObjectPublisher", "withAnimation", "XCTestCase"]
        var names: [String] = []
        for address in addresses.dropFirst(2) {
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: address.uintValue), &info) != 0, let symbol = info.dli_sname else { continue }
            let name = String(cString: symbol)
            guard marks.contains(where: { name.contains($0) }), names.last != String(name.prefix(72)) else { continue }
            names.append(String(name.prefix(72)))
            if names.count == 14 { break }
        }
        return "; list built by " + names.joined(separator: " < ")
    }
    #endif

    /// Something a list is built from may have changed (every send of this
    /// model, a store revision, Done's results, the pager's drawn pages, a
    /// dropped list): one sync runs once the change is done, before the
    /// next frame is drawn. However many inputs one action changes, the
    /// sync builds each drawn list once. A run loop block runs as soon as
    /// the event, the main queue turn or the timer that made the change
    /// returns to the run loop, in that same pass and in any mode, so
    /// before the frame's commit (and before a test's drain returns); never
    /// inside a view update.
    func queueRowStateSync() {
        guard !rowStateSyncQueued, !rowStates.isEmpty else { return }
        rowStateSyncQueued = true
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            MainActor.assumeIsolated { self?.syncQueuedRowStates() }
        }
        CFRunLoopWakeUp(main)
    }

    private func syncQueuedRowStates() {
        guard rowStateSyncQueued else { return }
        syncRowStates()
    }

    /// The tabs the pager draws on its next pass (`TasksPagerPages`): the
    /// one shown and those a move passes, while Tasks is shown; and a tab
    /// about to be shown (`tab`'s and `isPageShown`'s `willSet`).
    private func rowStateDrawnTabs(arriving: TasksTab?) -> Set<TasksTab> {
        var tabs: Set<TasksTab> = arriving.map { [$0] } ?? []
        guard isPageShown || arriving != nil else { return tabs }
        tabs.insert(tab)
        let span = pagerSwipe.span
        for index in span.pages where index != span.skipped && TasksTab.allCases.indices.contains(index) {
            tabs.insert(TasksTab.allCases[index])
        }
        return tabs
    }

    /// A list input (`@StoredThenSent(listInput: true)`) was stored: the
    /// drawn rows catch up before its send, which can flush a graph whose
    /// bodies read the lists (TAB-STALL; a gesture's or an `onAppear`'s
    /// change, made inside a commit, renders before a queued sync runs).
    func listInputWillBeSent() { syncRowStates() }

    /// Outside any view update: each drawn tab's list is brought up to date
    /// (built only if what it is built from changed, as the next frame's
    /// read would build it), then every tab whose list was built since its
    /// states last caught up has them brought up to it (`rowStatesListed`;
    /// a frozen state takes the value in its mirror only). A tab not drawn
    /// is not built here: it is built when it is about to be drawn.
    func syncRowStates(arriving: TasksTab? = nil) {
        rowStateSyncQueued = false
        guard !rowStates.isEmpty else { return }
        rowStateSyncing = true
        defer { rowStateSyncing = false }
        let drawn = rowStateDrawnTabs(arriving: arriving)
        for tab in TasksTab.allCases where rowStates[tab]?.isEmpty == false {
            if drawn.contains(tab) {
                if tab == .done { _ = doneDays() } else { _ = cached(tab) }
            }
            let built = rowListBuilds[tab, default: 0]
            guard rowStatesBuild[tab] != built else { continue }
            rowStatesBuild[tab] = built
            #if DEBUG
            if let route = rowStatesDrawnBehind.removeValue(forKey: tab) {
                TasksRowStateCounts.lateCatchUps += 1
                TasksRowStateCounts.lateRoutes.append("\(tab): \(route)")
            }
            #endif
            rowStatesListed(tab)
        }
    }

    #if DEBUG
    /// A drawn cell of `tab` read its state: if the tab's states are behind
    /// its list, this frame drew them late (`TasksRowStateCounts.lateCatchUps`
    /// counts the catch-up that follows).
    func noteRowStateRead(tab: TasksTab, drawn: Bool) {
        guard drawn, let applied = rowStatesBuild[tab], applied != rowListBuilds[tab, default: 0],
              rowStatesDrawnBehind[tab] == nil else { return }
        rowStatesDrawnBehind[tab] = (rowListBuildReason[tab] ?? "unknown")
            + Self.lateRouteFrames(rowListBuiltOutsideASyncBy[tab])
    }
    #endif

    /// The model changed what `ids` show (nil: any listed row), on every
    /// tab: their live states are worked out again. `runs`: the selection
    /// or the quick looks changed, so any row whose selection run moved is
    /// written too. Equal values notify nobody; a frozen state takes the
    /// value in its mirror only. A tab is skipped, its list unread, when
    /// none of `ids` has a state there or is listed there: a run is made
    /// from its own list's rows only.
    func rowStatesChanged(_ ids: [UUID?]) {
        rowStatesChanged(Set(ids.compactMap { $0 }))
    }

    func rowStatesChanged(_ ids: Set<UUID>?, runs: Bool = false) {
        guard !rowStates.isEmpty, ids?.isEmpty != true || runs else { return }
        for (tab, states) in rowStates where !states.isEmpty {
            if let ids, !runs {
                // An id-only change: a tab that has none of the ids is
                // skipped without reading its list.
                let touched = ids.compactMap { states[$0] }
                guard !touched.isEmpty else { continue }
                var list = rowStateList(tab)
                for state in touched { state.apply(derived(state, in: &list)) }
                continue
            }
            var list = rowStateList(tab)
            if let ids, !ids.contains(where: { states[$0] != nil }), !list.lists(any: ids) { continue }
            for state in states.values {
                if ids?.contains(state.id) ?? true || list.run(state.id) != state.value.run {
                    state.apply(derived(state, in: &list))
                }
            }
        }
        queueRowStateCheck()
    }

    /// The tab's list was built again (`keep`, or Done's days), and
    /// `syncRowStates` brings its states up to it, outside any view update
    /// (never the read that built it): states of rows that left it go, so an "all rows" route never grows with the
    /// rows ever built; every other state is brought up to the new
    /// list (its row, its run). A row that comes back gets a fresh state.
    private func rowStatesListed(_ tab: TasksTab) {
        guard let states = rowStates[tab], !states.isEmpty else { return }
        var list = rowStateList(tab)
        guard list.isBuilt else { return }
        // One walk of the list, the states looked up by id: no index. A
        // duplicated id takes its first row, as `row(_:)` does.
        var kept: [UUID: TasksRowState] = [:]
        kept.reserveCapacity(states.count)
        for row in list.listedRows() where kept[row.id] == nil {
            guard let state = states[row.id] else { continue }
            state.apply(derivedRowState(row.id, tab: tab, row: row, run: list.run(row.id)))
            kept[row.id] = state
        }
        if kept.count < states.count { rowStateDrops[tab, default: 0] &+= 1 }
        rowStates[tab] = kept
        queueRowStateCheck()
    }

    #if DEBUG
    struct RowStateMount {
        let row: TasksRowID
        weak var state: TasksRowState?
        let drawn: Bool
    }

    /// A cell's body ran with this state (`cell` is the cell's own
    /// reports object, so a Done slot that draws another task replaces its
    /// entry).
    func noteRowStateMount(_ cell: AnyObject, row: TasksRowID, state: TasksRowState, drawn: Bool) {
        guard TasksRowStateOracle.isOn else { return }
        rowStateMounts[ObjectIdentifier(cell)] = RowStateMount(row: row, state: state, drawn: drawn)
    }

    func noteRowStateUnmount(_ cell: AnyObject) {
        rowStateMounts[ObjectIdentifier(cell)] = nil
    }

    /// Tests: the live states (the registry's size and membership).
    var rowStateIDsForTesting: [TasksTab: Set<UUID>] { rowStates.mapValues { Set($0.keys) } }

    /// The oracle: each live state against a fresh derivation, field by
    /// field; each state's untracked mirror against its tracked fields; and
    /// each cell drawn on the shown tab, whose row is still listed, holds
    /// that row's current state. Rebuilds no cache and counts nothing.
    func rowStateMismatches() -> [String] {
        var found: [String] = []
        for (tab, states) in rowStates {
            var list = rowStateList(tab); list.counts = false
            for (id, state) in states {
                if list.isBuilt, list.row(id) == nil {
                    // Frozen or not, a state lives only while its row is listed.
                    found.append("row \(id) on \(tab): its state lives but the row left the list")
                    continue
                }
                // A frozen state's fields wait for the thaw; its mirror is
                // checked below like any other.
                if !state.isFrozen, state.read(drawn: true) != state.value {
                    found.append("row \(id) on \(tab): the untracked mirror differs from its fields")
                }
                let fields = state.value.differences(from: derived(state, in: &list))
                if !fields.isEmpty {
                    found.append("row \(id) on \(tab): \(fields.joined(separator: ", ")) not as the model says")
                }
            }
        }
        if isPageShown {
            // A row's old cell can stay mounted while it animates out (a
            // delete undone mid-exit): a row is wrong only when none of its
            // drawn cells holds its current state.
            var holds: [UUID: Bool] = [:]
            for mount in rowStateMounts.values where mount.drawn && mount.row.tab == self.tab {
                let current = mount.state != nil && rowStates[mount.row.tab]?[mount.row.id] === mount.state
                holds[mount.row.id] = (holds[mount.row.id] ?? false) || current
            }
            var list = rowStateList(self.tab); list.counts = false
            // A listed row with no state yet (relisted by a read before its
            // cell's next pass, a delete undone mid-exit) is skipped: that
            // pass makes its state. A real stale cell's row has a state.
            for (id, held) in holds where !held && rowStates[self.tab]?[id] != nil && list.row(id) != nil {
                found.append("row \(id) on \(self.tab): no drawn cell holds its current state")
            }
        }
        return found
    }

    /// Runs the oracle on every page model alive (a test's settle).
    static func checkLiveRowStates() {
        live.allObjects.forEach { $0.checkRowStates() }
    }

    /// Runs the oracle now and reports each difference.
    func checkRowStates() {
        guard let report = TasksRowStateOracle.report else { return }
        // A sync still queued runs first: the oracle checks settled states.
        syncQueuedRowStates()
        rowStateMismatches().forEach(report)
    }

    /// After a write, the oracle runs once the main queue turns (every
    /// writer finished its mutation by then).
    private func queueRowStateCheck() {
        guard TasksRowStateOracle.isOn, !rowStateCheckQueued else { return }
        rowStateCheckQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            rowStateCheckQueued = false
            checkRowStates()
        }
    }
    #else
    private func queueRowStateCheck() {}
    #endif
}

/// A model value sent after it is stored (hb09-key-note §2; TAB-STALL,
/// host-boundary.md §5.1). `@Published` sends its change before the store:
/// with a transaction pending on a graph (a plain change just before, then
/// an animated one), SwiftUI flushed the graph inside that send, so a body
/// (the page's, a tab's list) read the old value and was marked clean, and
/// nothing sent again (a released row stayed held: item 4). Here the value
/// is stored, then `objectWillChange` is sent, then the projected
/// publisher. Every set is sent, as `@Published` does, unless the value was
/// declared `skipsEqual: true`: then a set equal to the stored value stores
/// and sends nothing (only for a value no reader needs re-sent; a request
/// stored again may be a deliberate re-fire). Observers run after
/// the send: whatever a body reads that a `didSet` would change belongs in
/// `willSet` (as `selection`'s revision). A class that declares its own
/// `objectWillChange` (as `TasksPageModel` does) gets nothing from
/// `@Published`, which then stores and sends nothing (T7, pr41-fable): every
/// published value of such a class is `@StoredThenSent`, or sent by hand.
/// An owner with values marked `@StoredThenSent(listInput: true)`.
@MainActor
protocol StoredListInputOwner: AnyObject {
    /// A list input was stored and is about to be sent.
    func listInputWillBeSent()
}

@MainActor
@propertyWrapper
struct StoredThenSent<Value> {
    private final class Box {
        var value: Value
        let changes = PassthroughSubject<Value, Never>()
        init(_ value: Value) { self.value = value }
    }

    private let box: Box
    /// A value the owner's row lists are built from (`listInput: true`):
    /// stored, then the owner's dependents catch up, then sent.
    private let listInput: Bool
    /// `skipsEqual: true`: a set equal to the stored value is dropped.
    private let isUnchanged: ((Value, Value) -> Bool)?

    init(wrappedValue: Value) {
        box = Box(wrappedValue)
        listInput = false
        isUnchanged = nil
    }

    init(wrappedValue: Value, listInput: Bool) {
        box = Box(wrappedValue)
        self.listInput = listInput
        isUnchanged = nil
    }

    init(wrappedValue: Value, skipsEqual: Bool) where Value: Equatable {
        box = Box(wrappedValue)
        listInput = false
        isUnchanged = skipsEqual ? { $0 == $1 } : nil
    }

    @available(*, unavailable, message: "@StoredThenSent is for ObservableObject classes only")
    var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }

    /// As `@Published`'s: the current value on subscription, then each new
    /// value, sent after it is stored.
    var projectedValue: AnyPublisher<Value, Never> {
        let box = box
        return Deferred { Just(box.value) }.append(box.changes).eraseToAnyPublisher()
    }

    static subscript<Owner: ObservableObject>(
        _enclosingInstance owner: Owner,
        wrapped _: ReferenceWritableKeyPath<Owner, Value>,
        storage storage: ReferenceWritableKeyPath<Owner, StoredThenSent<Value>>
    ) -> Value where Owner.ObjectWillChangePublisher == ObservableObjectPublisher {
        get { owner[keyPath: storage].box.value }
        set {
            let wrapper = owner[keyPath: storage]
            let box = wrapper.box
            if let isUnchanged = wrapper.isUnchanged, isUnchanged(box.value, newValue) { return }
            box.value = newValue
            // A send can flush a graph whose bodies read the new value's
            // lists (TAB-STALL): they are brought up before it.
            if wrapper.listInput { (owner as? StoredListInputOwner)?.listInputWillBeSent() }
            owner.objectWillChange.send()
            box.changes.send(newValue)
        }
    }
}
