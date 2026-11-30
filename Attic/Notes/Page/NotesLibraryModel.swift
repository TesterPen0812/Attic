import SwiftData
import Combine
import Foundation
import SwiftUI

/// A short, case-preserving explanation of a library search result.
/// Prefer the title or a tag over body text, and show deep body matches
/// instead of always repeating the note's first line.
struct NoteSearchExcerpt: Equatable {
    let text: String
    let match: String

    static func find(title: String, tags: [String], body: String, files: [String], query: String) -> Self? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        if let title = excerpt(title, query: needle, label: "Title: ") { return title }
        for tag in tags {
            if let tag = excerpt("#" + tag, query: needle) { return tag }
        }
        if let body = excerpt(body, query: needle) { return body }
        for file in files {
            if let file = excerpt(file, query: needle, label: "File: ") { return file }
        }
        return nil
    }

    private static func excerpt(_ source: String, query: String, label: String = "") -> Self? {
        let normalized = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let range = normalized.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let before = normalized[..<range.lowerBound]
        let after = normalized[range.upperBound...]
        let preceding = before.split(separator: " ")
        let following = after.split(separator: " ")
        let head = preceding.suffix(5).joined(separator: " ")
        let tail = following.prefix(7).joined(separator: " ")
        let leading = preceding.count > 5 ? "…" : ""
        let trailing = following.count > 7 ? "…" : ""
        let found = String(normalized[range])
        // Keep the actual boundaries, including a match within a word.
        let text = label + leading + head + (before.last == " " ? " " : "") + found
            + (after.first == " " ? " " : "") + tail + trailing
        return Self(text: text, match: found)
    }
}

/// All notes: rows in date groups, an optional tag filter (the top line's
/// recent tags and More tags…), a search that reads away from the main
/// actor with loading and failure states, and the list's keyboard selection.
@MainActor
final class NotesLibrarySummaryCache {
    var bodies: [UUID: (revision: UUID?, content: Data?, plainText: String, body: NoteRowSummary.Body)] = [:]
}

@MainActor
final class NotesLibraryModel: ObservableObject {
    #if DEBUG
    /// Test seam (HiddenPagesCountersTests): what the task store's
    /// `$revision` sink did with each new revision. `taskSinkSends` counts
    /// only that sink's own `objectWillChange.send()`, apart from the
    /// model's other publishers.
    struct TaskSinkCounts: Equatable {
        /// Changed task IDs owned no note and the owner set was unchanged.
        var skippedDisjoint = 0
        /// Re-read the owners' metadata and found it unchanged.
        var unchanged = 0
        /// Re-read the owners' metadata, found it changed, and sent.
        var sends = 0
    }
    var taskSinkCounts = TaskSinkCounts()
    #endif
    /// The laid-out rows and cards (the keyboard's reveal, and where a note
    /// grows from). Not observed.
    let reveal = NotesLibraryReveal()
    enum SearchState: Equatable {
        case idle
        /// A search is running (shown only once it takes long enough to notice).
        case loading
        case failed(String)
    }

    struct Group: Identifiable {
        let id: String
        let title: String
        let rows: [AtticNoteRowModel]
    }

    /// Board or list (Accepted 2026-10-30, "Notes board"), kept per user
    /// in the identity's own defaults (none in tests and previews).
    @Published var layout: NotesLibraryLayout {
        didSet {
            guard layout != oldValue else { return }
            navigationGeneration &+= 1
            preferences?.set(layout.rawValue, forKey: NotesLibraryLayout.defaultsKey)
        }
    }
    private let preferences: UserDefaults?
    /// The board's column for each card, kept while the cards and their
    /// notes stay the same (estimated from content, never measured).
    private var boardCache: (key: BoardKey, order: [Int], columns: [Int])?
    private struct BoardKey: Equatable {
        let ids: [UUID]
        let revision: UInt64
        let taskRevision: UInt64
        /// A never-saved draft's estimate inputs: its edits move no store
        /// revision, so its title, text and images key the board.
        let drafts: [DraftEstimate]
    }
    private struct DraftEstimate: Equatable {
        let title: Int
        let snippet: Int
        let images: Int
    }

    /// What the search field holds.
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            // Other rows are about to show: the keyboard's row starts again.
            highlightedID = nil
            scheduleSearch()
        }
    }
    /// The notes the last finished search found; nil while not searching.
    @Published private(set) var matches: Set<UUID>?
    /// The query `matches` answers.
    @Published private(set) var matchedQuery = ""
    @Published private(set) var matchedRevision: UInt64?
    @Published private(set) var searchState: SearchState = .idle
    /// A search running long enough to show that it is running.
    @Published private(set) var showsLoading = false
    /// The row the keyboard's ↑ ↓ are on.
    @Published var highlightedID: UUID?
    /// The tags All notes shows (none: every note), several since 13 Nov
    /// with Any · All (Accepted 2026-11-13: Notes uses the same bar, with
    /// its own picks). A search looks inside them. They stay while the
    /// library is away and come back with it, unless the note you come back
    /// from would be hidden (`reconcileFilter`).
    @Published var tagPicks: TagPicks = .none {
        didSet {
            guard tagPicks != oldValue else { return }
            highlightedID = nil
        }
    }

    /// The groups folded by their header (Pinned, Today, This week,
    /// Earlier, or a search's results), for the panel's life, as Tasks'
    /// date groups are.
    @Published private(set) var foldedGroups: Set<String> = []
    /// The rows' page thumbnails, one per note revision.
    let thumbnails = NoteThumbnailCache()

    /// Runs a search; tests inject failures and delays.
    var search: (String) async throws -> Set<UUID>
    /// The whole text of a never-saved failed draft (they are searched here,
    /// not in the store), so a highlighted draft that still matches stays.
    var failedDraftText: (UUID) -> String? = { _ in nil }
    private let now: () -> Date
    private let calendar: Calendar
    private var searchTask: Task<Void, Never>?
    private var loadingTask: Task<Void, Never>?
    private weak var observedStore: NoteStore?
    private var storeSubscription: AnyCancellable?
    private var presentationSubscription: AnyCancellable?
    /// Kept across opening a search result. The hidden library suspends its
    /// search (no background rereads on autosave) and restores the query and
    /// keyboard row on Back.
    private var searchReturn: (query: String, highlightedID: UUID?)?
    var dateEnvironmentDidPublish: ((Notification) -> Void)?
    private var dateEnvironmentSubscription: AnyCancellable?
    private var storeRevision: UInt64 = 0
    private var searchGeneration: UInt64 = 0
    private var cache: (key: RowsKey, groups: [Group])?
    private var navigationGeneration: UInt64 = 0
    private var navigationCache: (generation: UInt64, ids: [UUID], positions: [UUID: Int])?
    private(set) var navigationBuildCount = 0
    /// Each stored note's preview body, read once per content identity,
    /// including fresh-context changes that keep the same revision token.
    private var proposalIDs: (revision: UInt64, ids: Set<UUID>)?
    private var failedProposalRevision: UInt64?
    private var summaries = NotesLibrarySummaryCache()
    /// How many note bodies the rows decoded (a profiling seam: a rebuild
    /// after one save decodes that note only).
    private(set) var bodyDecodeCount = 0
    /// Every tag, most recently edited first, for the store revision it was read at.
    private var recentTagsCache: (revision: UInt64, taskMetadata: [UUID: TaskMetadata], tags: [String])?

    /// What the rows and their commands show of a note's owner task, as values read in one fetch
    /// when a task or the set of owners changes. No view body reads a `TaskItem`.
    private struct TaskMetadata: Equatable {
        let title: String
        let tags: [String]
        let state: AtticTaskState
        /// The shown row of the task is not deleted (what `TaskStore.listedTask(withID:)` finds).
        let isListed: Bool
        let isSubtask: Bool
        /// Every stored row of the task is a root and not deleted: the first rule of
        /// `TaskNoteConversion.hasWriting`.
        let isLiveRoot: Bool
    }
    private var taskMetadata: [UUID: TaskMetadata] = [:]
    private(set) var taskMetadataFetchCount = 0
    private weak var taskStore: TaskStore?
    private weak var controller: NotesPageController?
    private var taskSubscription: AnyCancellable?
    private var taskRevision: UInt64 = 0
    private var taskMetadataKey: (revision: UInt64, owners: Set<UUID>)?
    /// The last owner read failed, so `taskMetadata` says nothing about the owners.
    private var taskMetadataUnread = false
    /// Each presented note's owner task, and the set of them, for the note revision read.
    private var noteOwners: (revision: UInt64, byNote: [UUID: UUID], owners: Set<UUID>)?

    /// The owner tasks of the presented notes at a note revision, from the store's records. A plain
    /// commit (`changed`) re-reads only its notes; anything else reads every record once.
    /// - Returns: the owners, and whether the set differs from the one known before.
    private func ownerTasks(_ store: NoteStore, noteRevision: UInt64, changed: Set<UUID>? = nil) -> (owners: Set<UUID>, moved: Bool) {
        if let known = noteOwners, known.revision == noteRevision { return (known.owners, false) }
        if var known = noteOwners, let changed, known.revision &+ 1 == noteRevision {
            var touched = false
            for id in changed {
                let owner = store.record(withID: id)?.taskID
                if known.byNote[id] != owner { known.byNote[id] = owner; touched = true }
            }
            let owners = touched ? Set(known.byNote.values) : known.owners
            let moved = touched && owners != known.owners
            noteOwners = (noteRevision, known.byNote, owners)
            return (owners, moved)
        }
        var byNote: [UUID: UUID] = [:]
        for record in store.records.values { if let owner = record.taskID { byNote[record.id] = owner } }
        let owners = Set(byNote.values)
        let moved = noteOwners?.owners != owners
        noteOwners = (noteRevision, byNote, owners)
        return (owners, moved)
    }

    /// The owner tasks' values for the current task revision and owners: kept, or read in one fetch.
    /// `noteRevision` is given by the note store's own publish, where `store.revision` is still old.
    private func readTaskMetadata(_ store: NoteStore, noteRevision: UInt64? = nil) -> [UUID: TaskMetadata] {
        let noteRevision = noteRevision ?? store.revision
        let owners = ownerTasks(store, noteRevision: noteRevision).owners
        let revision = taskStore == nil ? noteRevision : taskRevision
        if let key = taskMetadataKey, key.revision == revision, key.owners == owners { return taskMetadata }
        taskMetadataKey = (revision, owners)
        taskMetadataUnread = false
        let ids = Array(owners)
        guard !ids.isEmpty else {
            unreadableItemWriting = (noteRevision, [:])
            return [:]
        }
        taskMetadataFetchCount += 1
        let context = ModelContext(store.container)
        guard let rows = try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { ids.contains($0.id) })) else {
            taskMetadataUnread = true
            return [:]
        }
        readUnreadableItemWriting(store, owners: owners, noteRevision: noteRevision, in: context)
        var unsettled = Set<UUID>()
        for row in rows where row.parentID != nil || row.deletedAt != nil { unsettled.insert(row.id) }
        return Dictionary(uniqueKeysWithValues: TaskStore.canonicalReplicas(from: rows).map {
            ($0.id, TaskMetadata(title: $0.title, tags: $0.tags, state: TaskRowPresentation.state($0.status),
                                 isListed: $0.deletedAt == nil, isSubtask: $0.deletedAt == nil && $0.parentID != nil,
                                 isLiveRoot: !unsettled.contains($0.id)))
        })
    }
    private func tags(of note: NoteRecord) -> [String] {
        note.taskID.flatMap { taskMetadata[$0]?.tags } ?? note.tags
    }

    /// Items whose note holds no document this build can read (plain text from older builds), and
    /// for each whether it has writing by `TaskNoteConversion.hasWriting`: the stores are asked
    /// here, when the owners are read or a note of one changes, so a row's body asks nothing.
    /// Current for one note revision.
    private var unreadableItemWriting: (noteRevision: UInt64, byTask: [UUID: Bool]) = (0, [:])

    private func readUnreadableItemWriting(_ store: NoteStore, owners: Set<UUID>, noteRevision: UInt64, in context: ModelContext? = nil) {
        var found: [UUID: Bool] = [:]
        var context = context
        for owner in owners {
            guard let noteID = store.itemWritingIDs[owner], let record = store.record(withID: noteID), record.taskID == owner,
                  writing(of: record, store: store) == .unreadable else { continue }
            let reading = context ?? ModelContext(store.container)
            context = reading
            found[owner] = TaskNoteConversion.hasWriting(owner, in: reading)
        }
        unreadableItemWriting = (noteRevision, found)
    }

    /// A note revision moved without the owners being read again: the unreadable items' answers
    /// are asked again when a note of one may have changed, and carried over otherwise.
    private func carryUnreadableItemWriting(_ store: NoteStore, owners: Set<UUID>, to noteRevision: UInt64, changed: Set<UUID>?) {
        guard unreadableItemWriting.noteRevision != noteRevision else { return }
        let known = unreadableItemWriting.byTask
        if let changed, known.isEmpty || changed.allSatisfy({ id in
            guard let owner = store.record(withID: id)?.taskID else { return store.record(withID: id) != nil }
            return known[owner] == nil
        }) {
            unreadableItemWriting.noteRevision = noteRevision
            return
        }
        readUnreadableItemWriting(store, owners: owners, noteRevision: noteRevision)
    }

    /// What a library row's Add to Tasks / Remove from Tasks command needs to know about an item
    /// in Tasks, from the values this model already keeps for its rows, so a row's body asks no
    /// store. Nil when they do not cover it (the owner read failed or is not current, the note is
    /// not the item's writing with a readable document here): the caller asks the stores.
    func itemFacts(taskID: UUID, noteID: UUID, store: NoteStore) -> (hasWriting: Bool, isSubtask: Bool, tags: [String]?)? {
        guard observedStore === store, !taskMetadataUnread, noteOwners?.revision == store.revision,
              let key = taskMetadataKey, key.owners.contains(taskID),
              key.revision == (taskStore == nil ? store.revision : taskRevision),
              store.itemWritingIDs[taskID] == noteID,
              let record = store.record(withID: noteID), record.taskID == taskID else { return nil }
        var unreadable: Bool?
        switch writing(of: record, store: store) {
        case .has: break
        case .none: return nil
        case .unreadable:
            // No document to judge here: the answer the stores gave when this revision was read.
            guard unreadableItemWriting.noteRevision == store.revision, let known = unreadableItemWriting.byTask[taskID] else { return nil }
            unreadable = known
        }
        // No stored task: no command, and the note's own tags.
        guard let task = taskMetadata[taskID] else { return (false, false, nil) }
        return (unreadable ?? task.isLiveRoot, task.isSubtask, task.isListed ? task.tags : nil)
    }

    private struct RowsKey: Equatable {
        let taskMetadata: [UUID: TaskMetadata]
        let revision: UInt64
        let matches: Set<UUID>?
        let matchedQuery: String
        let attention: Set<UUID>
        let drafts: [UUID]
        let day: Int
        let dateEnvironment: DatePresentationEnvironment
        let tag: TagPicks
        let prepareSummaries: Bool
    }

    /// A task note's task state (the row's circle); nil leaves an open one.
    var taskState: ((UUID) -> AtticTaskState?)?

    init(search: @escaping (String) async throws -> Set<UUID>, store: NoteStore? = nil, controller: NotesPageController? = nil, taskStore: TaskStore? = nil, now: @escaping () -> Date = Date.init,
         calendar: Calendar = .autoupdatingCurrent) {
        self.search = search
        preferences = controller?.defaults
        _layout = Published(initialValue: NotesLibraryLayout(stored: controller?.defaults?.string(forKey: NotesLibraryLayout.defaultsKey)))
        if let controller {
            summaries = controller.librarySummaries
            taskState = { [weak controller] id in controller?.taskStateLookup?(id) }
        }
        self.controller = controller
        self.now = now
        self.calendar = calendar
        dateEnvironmentSubscription = Publishers.MergeMany(DatePresentationEnvironment.notifications.map {
            NotificationCenter.default.publisher(for: $0)
        }).sink { [weak self] notification in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.cache = nil
                self.objectWillChange.send()
                self.dateEnvironmentDidPublish?(notification)
            }
        }
        if let store { observeStore(store) }
        self.taskStore = taskStore
        taskRevision = taskStore?.revision ?? 0
        taskSubscription = taskStore?.$revision.sink { [weak self] revision in
            guard let self, revision != self.taskRevision else { return }
            self.taskRevision = revision
            guard let store = self.observedStore else { return }
            let owners = self.ownerTasks(store, noteRevision: store.revision).owners
            if let changed = self.taskStore?.revisionChangedTaskIDs,
               changed.isDisjoint(with: owners), self.taskMetadataKey?.owners == owners {
                // The published change cannot affect a displayed task note.
                // Advance the cache key so subsequent view passes stay cheap.
                self.taskMetadataKey = (revision, owners)
                #if DEBUG
                self.taskSinkCounts.skippedDisjoint += 1
                #endif
                return
            }
            let previous = self.taskMetadata
            self.taskMetadata = self.readTaskMetadata(store)
            guard self.taskMetadata != previous else {
                #if DEBUG
                self.taskSinkCounts.unchanged += 1
                #endif
                return
            }
            self.cache = nil
            #if DEBUG
            self.taskSinkCounts.sends += 1
            #endif
            self.objectWillChange.send()
            if self.isSearching { self.scheduleSearch() }
        }
        // Every exit route publishes here, including corner New Note and
        // Duplicate. Clear synchronously before hidden-editor autosaves.
        if let controller {
            presentationSubscription = controller.$isLibraryPresented.sink { [weak self, weak controller] shown in
                guard let self else { return }
                if !shown { self.clearSearch(); return }
                if let kept = self.searchReturn {
                    self.searchReturn = nil
                    self.query = kept.query
                    self.highlightedID = kept.highlightedID
                }
                self.failedProposalRevision = nil
                // Before the list is built: a filter that would hide the
                // note you came from never shows for a frame.
                if let store = self.observedStore {
                    self.reconcileFilter(store: store, selected: controller?.librarySelectionID)
                }
            }
            controller.liveLibraryModel = self
        }
    }

    private func observeStore(_ store: NoteStore) {
        guard observedStore !== store else { return }
        observedStore = store
        proposalIDs = nil
        failedProposalRevision = nil
        cache = nil
        storeRevision = store.revision
        storeSubscription = store.$revision.sink { [weak self, weak store] revision in
            guard let self, revision != self.storeRevision else { return }
            self.storeRevision = revision
            self.cache = nil
            if let store { self.noteRevisionMoved(store, to: revision) }
            if self.isSearching { self.scheduleSearch() }
        }
        if isSearching { scheduleSearch() }
    }

    /// The store's records are already current here (it brings them up to date before its revision
    /// moves). What the rows need beyond them is read now, so the view bodies that follow read
    /// values only. `store.revision` is still the old one inside its own publish.
    private func noteRevisionMoved(_ store: NoteStore, to revision: UInt64) {
        let owners = ownerTasks(store, noteRevision: revision, changed: store.revisionChangedNoteIDs)
        // A note gained or lost its task: the owners' values, once they have been read at all.
        if taskStore != nil, taskMetadataKey != nil, owners.moved {
            taskMetadata = readTaskMetadata(store, noteRevision: revision)
        }
        if taskMetadataKey != nil {
            carryUnreadableItemWriting(store, owners: owners.owners, to: revision, changed: store.revisionChangedNoteIDs)
        }
        // The waiting proposals, kept current while the rows are on screen. The rows make the first
        // read after the library appears themselves (`groups`), so a library whose rows were never
        // built, and a hidden one, read nothing here.
        if controller?.showsLibraryRows == true, proposalIDs != nil || failedProposalRevision != nil, !store.records.isEmpty {
            readProposals(store, revision: revision)
        }
    }

    /// One read of the waiting proposals per note revision, the same snapshot for every row. A
    /// failed read is not tried again for that revision.
    private func readProposals(_ store: NoteStore, revision: UInt64) {
        guard proposalIDs?.revision != revision, failedProposalRevision != revision else { return }
        do {
            let edits = try store.fetchAuxiliary(FetchDescriptor<NotePendingEdit>())
            proposalIDs = (revision, Set(edits.map(\.noteID)))
            failedProposalRevision = nil
        } catch {
            failedProposalRevision = revision
            store.reportProposalReadFailure(error)
        }
    }

    func waitForSearch() async {
        var generation: UInt64
        repeat {
            generation = searchGeneration
            await searchTask?.value
        } while generation != searchGeneration
    }

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Retry after "Couldn't search".
    func retry() {
        failedProposalRevision = nil
        scheduleSearch(immediately: true)
    }

    func clearSearch() { query = "" }

    /// Opening a note can await disk work while the user edits the query.
    /// Keep the current field, including any newer query, for Back; hidden
    /// libraries still clear the active query to avoid autosave searches.
    func dismissAfterOpenedNote(_ controller: NotesPageController, requestedQuery: String) {
        searchReturn = query.isEmpty ? nil : (query, highlightedID)
        controller.dismissLibrary()
    }

    private func scheduleSearch(immediately: Bool = false) {
        searchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration, revision = storeRevision
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            loadingTask?.cancel()
            matches = nil
            matchedQuery = ""
            matchedRevision = nil
            searchState = .idle
            showsLoading = false
            return
        }
        searchState = .loading
        loadingTask?.cancel()
        loadingTask = Task { [weak self] in
            // Earlier results stay; a spinner only for a search you'd notice.
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, self.searchState == .loading else { return }
            self.showsLoading = true
        }
        let run = search
        searchTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(60)) }
            guard !Task.isCancelled else { return }
            do {
                let found = try await run(text)
                guard !Task.isCancelled, let self, self.searchGeneration == generation,
                      self.storeRevision == revision,
                      self.query.trimmingCharacters(in: .whitespacesAndNewlines) == text else { return }
                // A highlight on a row the results no longer show goes.
                if let highlighted = self.highlightedID, !found.contains(highlighted),
                   self.failedDraftText(highlighted)?.localizedStandardContains(text) != true {
                    self.highlightedID = nil
                }
                self.matches = found
                self.matchedQuery = text
                self.matchedRevision = revision
                self.searchState = .idle
            } catch {
                guard !Task.isCancelled, let self, self.searchGeneration == generation,
                      self.storeRevision == revision,
                      self.query.trimmingCharacters(in: .whitespacesAndNewlines) == text else { return }
                self.searchState = .failed(error.localizedDescription)
            }
            self?.loadingTask?.cancel()
            self?.showsLoading = false
        }
    }

    // MARK: Rows

    /// The groups to show: Pinned, Today, This week, Earlier (by last edit;
    /// "This week" is the six days before today), or one group of results
    /// while searching. Drafts that were never saved (a failed first save)
    /// lead the list with their warning.
    func groups(store: NoteStore, drafts: [NoteSession], prepareSummaries: Bool = true) -> [Group] {
        observeStore(store)
        let attention = Set(drafts.map(\.noteID))
        var unsaved = drafts.filter { store.record(withID: $0.noteID) == nil }
        let searching = isSearching
        taskMetadata = IdleLatencyTrace.span("note_groups_metadata") { readTaskMetadata(store) }
        let key = RowsKey(taskMetadata: taskMetadata, revision: store.revision, matches: searching ? matches : nil,
                          matchedQuery: searching ? matchedQuery : "", attention: attention,
                          drafts: unsaved.map(\.noteID), day: calendar.ordinality(of: .day, in: .era, for: now()) ?? 0,
                          dateEnvironment: DatePresentationEnvironment(calendar: calendar),
                          tag: tagPicks, prepareSummaries: prepareSummaries)
        if let cache, cache.key == key, unsaved.isEmpty { return cache.groups }
        navigationGeneration &+= 1

        var notes = IdleLatencyTrace.span("note_groups_rows") {
            oneRowPerItem(store.orderedRecords(), writingIDs: store.itemWritingIDs, store: store)
        }
        IdleLatencyTrace.count("note_groups_rows_count", notes.count)
        // The controller keeps decoded summaries across library remounts.
        // Prune by identity, independent of count or the active search/filter.
        let isLive: (UUID) -> Bool = { store.record(withID: $0).map { $0.deletedAt == nil } ?? false }
        if summaries.bodies.keys.contains(where: { !isLive($0) }) {
            summaries.bodies = summaries.bodies.filter { isLive($0.key) }
        }
        if writingKnown.keys.contains(where: { !isLive($0) }) {
            writingKnown = writingKnown.filter { isLive($0.key) }
        }
        // One consistent proposal snapshot for every row in this render.
        // A later row must not turn a partially failed read into cacheable rows.
        // The first rows after the library appears read it here; from then on the store's publish
        // has read it already (`noteRevisionMoved`).
        if !notes.isEmpty { readProposals(store, revision: store.revision) }
        let allNotes = notes
        let picks = tagPicks
        if !picks.isEmpty {
            notes = notes.filter { picks.matches(tags(of: $0)) }
            unsaved = unsaved.filter { picks.matches($0.engine.tags) }
        }
        if searching {
            // The earlier rows stay while a search runs, but only rows of
            // this filter (review S4-R2).
            guard let matches else { return cache.flatMap { $0.key.tag == tagPicks ? $0.groups : nil } ?? [] }
            notes = notes.filter { matches.contains($0.id) }
        }
        let draftRows = unsaved.map { draftRow($0) }
        let result: [Group]
        if searching {
            // Never-saved drafts are searched through their whole text.
            let matchingDrafts = unsaved.filter { NoteTextExport.plainText($0.engine.document()).localizedStandardContains(matchedQuery) }
            let rows = matchingDrafts.map { draftRow($0) } + notes.map { row($0, store: store, attention: attention, prepareSummary: prepareSummaries) }
            let count = rows.count
            result = rows.isEmpty ? [] : [Group(id: "results", title: count == 1 ? String(localized: "1 note") : String(localized: "\(count) notes"), rows: rows)]
        } else {
            let today = calendar.startOfDay(for: now())
            let weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
            var pinned: [AtticNoteRowModel] = [], todayRows: [AtticNoteRowModel] = draftRows
            var week: [AtticNoteRowModel] = [], earlier: [AtticNoteRowModel] = []
            for note in notes {
                let model = row(note, store: store, attention: attention, prepareSummary: prepareSummaries)
                if note.isPinned { pinned.append(model) }
                else if note.updatedAt >= today { todayRows.append(model) }
                else if note.updatedAt >= weekStart { week.append(model) }
                else { earlier.append(model) }
            }
            thumbnails.keep(only: Set(allNotes.map(\.id)).union(draftRows.map(\.id)))
            result = [
                Group(id: "pinned", title: String(localized: "Pinned"), rows: pinned),
                Group(id: "today", title: String(localized: "Today"), rows: todayRows),
                Group(id: "week", title: String(localized: "This week"), rows: week),
                Group(id: "earlier", title: String(localized: "Earlier"), rows: earlier)
            ].filter { !$0.rows.isEmpty }
        }
        // A failed proposal read is unknown, so neither its badge nor the
        // enclosing rows may be cached as a successful absence.
        cache = notes.isEmpty || proposalIDs?.revision == store.revision ? (key, result) : nil
        return result
    }

    // MARK: Tags

    /// Every tag in Notes, the most recently edited note's first (ties by
    /// name). Read once per store revision.
    func recentTags(store: NoteStore) -> [String] {
        observeStore(store)
        let latest = readTaskMetadata(store)
        if let recentTagsCache, recentTagsCache.revision == store.revision, latest == recentTagsCache.taskMetadata { return recentTagsCache.tags }
        taskMetadata = latest
        let tags = Self.recentTags(store.records.values.lazy.filter { $0.deletedAt == nil }.map { (AtticTag.encode(self.tags(of: $0)), $0.updatedAt) })
        recentTagsCache = (store.revision, taskMetadata, tags)
        return tags
    }

    /// Tags ordered by the latest edit of a note that carries them.
    static func recentTags(_ notes: some Sequence<(tagsRaw: String, updatedAt: Date)>) -> [String] {
        var latest: [String: Date] = [:]
        for note in notes where !note.tagsRaw.isEmpty {
            for tag in AtticTag.decode(note.tagsRaw) where latest[tag].map({ $0 < note.updatedAt }) ?? true {
                latest[tag] = note.updatedAt
            }
        }
        return latest.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map(\.key)
    }

    /// The top line's tags after "All notes": the picked tags first (always
    /// shown), then the most recent others, up to `limit` in all.
    func tagTabs(store: NoteStore, limit: Int) -> [String] {
        let recent = recentTags(store: store)
        var tabs = tagPicks.tags
        for tag in recent where tabs.count < limit && !tagPicks.contains(tag) { tabs.append(tag) }
        return tabs
    }

    /// Clicking a tag: it joins the pick, or leaves it when picked; All
    /// (nil) shows every note. A search in progress stays and now looks
    /// inside them.
    func toggleTag(_ tag: String?) {
        tagPicks = tagPicks.toggling(tag)
    }

    /// The Any · All switch, with two or more tags picked.
    func setTagMatch(_ match: TagPicks.Match) {
        tagPicks = tagPicks.matching(match)
    }

    /// Opening All notes keeps the earlier filter only when it still shows
    /// the note you came from; a picked tag no note carries any more drops
    /// out (per tag); otherwise every note.
    func reconcileFilter(store: NoteStore, selected: UUID?) {
        guard !tagPicks.isEmpty else { return }
        taskMetadata = readTaskMetadata(store)
        var carried = Set<String>()
        for note in store.records.values where note.deletedAt == nil { carried.formUnion(tags(of: note)) }
        let kept = tagPicks.keeping(carried)
        if kept != tagPicks { tagPicks = kept }
        if let selected, let note = store.record(withID: selected), !tagPicks.matches(tags(of: note)) { tagPicks = .none }
    }

    // MARK: Words

    /// The search field's placeholder: the count, or the tag searched in.
    static func placeholder(count: Int, tags: TagPicks) -> String {
        if !tags.isEmpty { return String(localized: "Search \(tags.phrase)") }
        return count == 1 ? String(localized: "Search 1 note") : String(localized: "Search \(count) notes")
    }

    /// The line where the rows would be when a search finds nothing.
    static func noMatches(query: String, tags: TagPicks) -> String {
        if !tags.isEmpty { return String(localized: "No notes match “\(query)” in \(tags.phrase).") }
        return String(localized: "No notes match “\(query)”.")
    }

    /// The filter's line when no note carries the tag (any more).
    static func emptyFilter(tags: TagPicks) -> String { String(localized: "No notes in \(tags.phrase)") }

    /// The next step after no matches: a new note named for the search.
    static func newNoteTitle(query: String, tags: TagPicks) -> String {
        if !tags.isEmpty { return String(localized: "New note “\(query)” in \(tags.phrase)") }
        return String(localized: "New note “\(query)”")
    }

    /// The search that found nothing, when it finished for what the field
    /// holds now and did not fail: what "New note “…”" (and Return) would
    /// create. Nil otherwise (still searching, failed, or rows shown).
    func queryForNewNote(in groups: [Group]) -> String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, groups.isEmpty, matches != nil, searchState == .idle, matchedQuery == text else { return nil }
        return text
    }

    // MARK: Folding

    /// A header's click: its rows fold away or come back. A folded row
    /// can't keep the keyboard.
    func toggleGroup(_ id: String, in groups: [Group]) {
        navigationGeneration &+= 1
        if foldedGroups.contains(id) {
            foldedGroups.remove(id)
        } else {
            foldedGroups.insert(id)
            if let highlightedID, groups.first(where: { $0.id == id })?.rows.contains(where: { $0.id == highlightedID }) == true {
                self.highlightedID = nil
            }
        }
    }

    /// The groups whose rows show: what ↑ ↓, Return, ⌘⌫ and the actions
    /// reach (a folded group's rows are not in the list).
    func unfolded(_ groups: [Group]) -> [Group] {
        foldedGroups.isEmpty ? groups : groups.filter { !foldedGroups.contains($0.id) }
    }

    /// The rows the keyboard and the actions reach: the board has no
    /// headings, so nothing on it is folded away.
    func navigable(_ groups: [Group], layout: NotesLibraryLayout, store: NoteStore) -> [Group] {
        guard layout == .board else { return unfolded(groups) }
        return [Group(id: "board", title: "", rows: board(groups, store: store).rows)]
    }

    // MARK: Board

    /// The board's two columns: the rows in list order with the pinned
    /// first (search results too), no sections, each card in the shorter
    /// column by its estimated height.
    func boardColumns(_ groups: [Group], store: NoteStore) -> [[AtticNoteRowModel]] {
        let board = board(groups, store: store)
        var columns = [[AtticNoteRowModel]](repeating: [], count: NotesBoardMetrics.columns)
        for (row, column) in zip(board.rows, board.columns) { columns[column].append(row) }
        return columns
    }

    /// The board's flow (pinned first, stable) and each card's column,
    /// kept while the cards and what their estimates read stay the same.
    private func board(_ groups: [Group], store: NoteStore) -> (rows: [AtticNoteRowModel], columns: [Int]) {
        let rows = groups.flatMap(\.rows)
        let drafts = rows.compactMap { row in
            store.record(withID: row.id) == nil
                ? DraftEstimate(title: row.title.utf16.count, snippet: row.preview.utf16.count, images: row.images) : nil
        }
        let key = BoardKey(ids: rows.map(\.id), revision: store.revision, taskRevision: taskRevision, drafts: drafts)
        if let boardCache, boardCache.key == key {
            return (boardCache.order.map { rows[$0] }, boardCache.columns)
        }
        let pinned = rows.map { store.record(withID: $0.id)?.isPinned == true }
        let order = rows.indices.filter { pinned[$0] } + rows.indices.filter { !pinned[$0] }
        let flow = order.map { rows[$0] }
        let columns = NotesBoardLayout.columns(heights: flow.map { boardEstimate($0, store: store) })
        boardCache = (key, order, columns)
        return (flow, columns)
    }

    /// A card's height from its content alone: the title, the stored plain
    /// text after it (no document is decoded), and the image count. A
    /// never-saved draft uses its row.
    private func boardEstimate(_ row: AtticNoteRowModel, store: NoteStore) -> CGFloat {
        let title = row.title.utf16.count
        guard let note = store.record(withID: row.id) else {
            return NotesBoardLayout.estimatedHeight(titleLength: title, snippetLength: row.preview.utf16.count, images: row.images)
        }
        let text = store.withStoredDocument(forID: row.id) { $0.plainText.utf16.count } ?? 0
        let snippet = max(0, text - note.title.utf16.count - 1)
        return NotesBoardLayout.estimatedHeight(titleLength: title, snippetLength: snippet, images: note.imageCount)
    }

    // MARK: Rows

    /// What a library row draws beyond the shared row model: the first tag
    /// (not the one the list is filtered by) and the page thumbnail.
    struct RowDetails: Equatable {
        let row: AtticNoteRowModel
        let tag: String?
        let thumbnail: NoteThumbnailContent
    }

    /// Called by the lazy row's body, before anything is presented.
    func libraryRow(_ row: AtticNoteRowModel, store: NoteStore) -> RowDetails {
        let prepared = preparedRow(row, store: store)
        let tags = store.record(withID: row.id).map { self.tags(of: $0) } ?? []
        return RowDetails(row: prepared, tag: Self.firstTag(tags, filter: tagPicks),
                          thumbnail: NoteThumbnailContent(title: prepared.title, text: prepared.preview,
                                                          hasImages: prepared.images > 0))
    }

    /// The tag a row shows: its first, skipping the picked ones (the list
    /// is filtered by them).
    static func firstTag(_ tags: [String], filter: TagPicks) -> String? {
        tags.first { !filter.contains($0) }
    }

    /// The rows in list order, for ↑ ↓.
    func orderedIDs(_ groups: [Group]) -> [UUID] { groups.flatMap { $0.rows.map(\.id) } }

    /// What Return opens: the keyboard's row, or while searching the first
    /// result, and only ever a row the list shows now.
    func openTarget(in groups: [Group]) -> UUID? {
        let visible = orderedIDs(groups)
        if let highlightedID { return visible.contains(highlightedID) ? highlightedID : nil }
        return isSearching ? visible.first : nil
    }

    /// What ⌘⌫ deletes: the keyboard's row, or (outside the search field)
    /// the selected note, and only ever a row the list shows now.
    func deleteTarget(in groups: [Group], selected: UUID?, inField: Bool) -> UUID? {
        let visible = Set(orderedIDs(groups))
        if let highlightedID { return visible.contains(highlightedID) ? highlightedID : nil }
        guard !inField, let selected, visible.contains(selected) else { return nil }
        return selected
    }

    /// The row the library's actions (⇧⌘I, ⌘D, ⌥⇧⌘C, ⌘Z) act on: the
    /// keyboard's row, else the selected note, and only ever a row the list
    /// shows now. Unlike ⌘⌫ this also works with the search field focused
    /// (those chords are not text editing), so it never depends on focus.
    func commandTarget(in groups: [Group], selected: UUID?) -> UUID? {
        let visible = Set(orderedIDs(groups))
        if let highlightedID { return visible.contains(highlightedID) ? highlightedID : nil }
        guard let selected, visible.contains(selected) else { return nil }
        return selected
    }

    func moveHighlight(by step: Int, in groups: [Group], from selected: UUID?) {
        if navigationCache?.generation != navigationGeneration {
            let ids = orderedIDs(groups)
            navigationBuildCount += 1
            navigationCache = (navigationGeneration, ids,
                               Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) }))
        }
        guard let navigationCache else { return }
        let ids = navigationCache.ids
        guard !ids.isEmpty else { return }
        let current = highlightedID.flatMap { navigationCache.positions[$0] }
            ?? selected.flatMap { navigationCache.positions[$0] }
        let next = current.map { min(max($0 + step, 0), ids.count - 1) } ?? (step > 0 ? 0 : ids.count - 1)
        highlightedID = ids[next]
    }

    /// Called by the lazy row's body, before any preview is presented.
    func preparedRow(_ row: AtticNoteRowModel, store: NoteStore) -> AtticNoteRowModel {
        guard let note = store.record(withID: row.id) else { return row }
        return self.row(note, store: store, attention: row.needsAttention ? [row.id] : [])
    }

    private func row(_ note: NoteRecord, store: NoteStore, attention: Set<UUID>, prepareSummary: Bool = true) -> AtticNoteRowModel {
        let title = note.taskID.flatMap { taskMetadata[$0]?.title } ?? note.title
        if !prepareSummary {
            return AtticNoteRowModel(id: note.id, title: title, time: Self.time(note.updatedAt, now: now(), calendar: calendar), needsAttention: attention.contains(note.id), hasProposal: proposalIDs?.ids.contains(note.id) == true, preview: "", spoken: "")
        }
        let files = store.attachmentNames(for: note.id)
        var summary = summary(of: note, files: files, store: store)
        if note.taskID.flatMap({ taskMetadata[$0] }) != nil { summary.title = title }
        let time = Self.time(note.updatedAt, now: now(), calendar: calendar)
        let hasProposal = proposalIDs?.ids.contains(note.id) == true
        // An item in Tasks: its task's live title and circle, and no
        // "Task note" wording (one-item plan, "All notes rows").
        let rowTaskState: AtticTaskState? = note.taskID.map { taskMetadata[$0]?.state ?? self.taskState?($0) ?? AtticTaskState.todo }
        let excerpt = isSearching && matches?.contains(note.id) == true
            ? NoteSearchExcerpt.find(title: summary.title, tags: tags(of: note),
                                     body: store.withStoredDocument(forID: note.id) { $0.plainText } ?? "",
                                     files: files.map(\.originalFilename), query: matchedQuery)
            : nil
        let spoken = summary.spoken(time: time, needsAttention: attention.contains(note.id)) + (hasProposal ? ", proposal waiting" : "")
            + (excerpt.map { ", match: \($0.text)" } ?? "")
        return AtticNoteRowModel(
            id: note.id, title: summary.title, time: time, needsAttention: attention.contains(note.id), hasProposal: hasProposal,
            preview: excerpt?.text ?? summary.preview, checklist: summary.checklist, images: summary.images, files: summary.files,
            spoken: spoken, taskState: rowTaskState, searchMatch: excerpt?.match
        )
    }

    /// One row per item (one-item plan, "All notes rows"). Two live notes
    /// claiming one task (S10) show once: the note made first, by
    /// `(createdAt, UUID)` as the item's page chooses; the other stays
    /// reachable through the page's Review. An item in Tasks with no
    /// writing is not in All notes (owner answer 2: "Writing makes it a
    /// note"). Ordinary notes are untouched. Presentation only.
    private func oneRowPerItem(_ notes: [NoteRecord], writingIDs: [UUID: UUID], store: NoteStore) -> [NoteRecord] {
        // The registry and search choose using the oldest physical replica's
        // creation date, even if a newer canonical replica has another date.
        notes.filter { note in
            guard let taskID = note.taskID else { return true }
            // A document this build cannot read keeps its row (never hidden on an unknown).
            return writingIDs[taskID] == note.id && writing(of: note, store: store) != .none
        }
    }

    private enum Writing { case has, none, unreadable }

    /// Whether an item's note has writing, kept per stored revision. The document is read from the
    /// store by id, with its identity in the same read, and tells Observation nothing
    /// (`NoteStore.withStoredDocument`).
    private func writing(of note: NoteRecord, store: NoteStore) -> Writing {
        // The revision changes with every save; only legacy rows without one
        // compare their bytes.
        if note.revisionID != nil, let kept = writingKnown[note.id], kept.revision == note.revisionID { return kept.value }
        return store.withStoredDocument(forID: note.id) { stored -> Writing in
            let revision = stored.revisionID, content = stored.content
            if let kept = writingKnown[note.id], kept.revision == revision,
               revision != nil || kept.content == content { return kept.value }
            let value: Writing = content.flatMap { NoteContentCodec.decode($0).document }
                .map { TaskNoteConversion.documentHasWriting($0) ? .has : .none } ?? .unreadable
            writingKnown[note.id] = (revision, revision == nil ? content : nil, value)
            return value
        } ?? .unreadable
    }
    private var writingKnown: [UUID: (revision: UUID?, content: Data?, value: Writing)] = [:]

    /// A row's summary: the record's title, and the body and counts of the stored document from
    /// one read that tells Observation nothing. The body is decoded once per content identity.
    private func summary(of note: NoteRecord, files: [NoteAttachmentName], store: NoteStore) -> NoteRowSummary {
        store.withStoredDocument(forID: note.id) { stored -> NoteRowSummary in
            NoteRowSummary(title: note.title, stored: stored, attachments: files, body: body(of: note.id, stored: stored))
        } ?? NoteRowSummary(record: note, attachments: files, body: NoteRowSummary.Body([NoteRowSummary.Line]()))
    }

    private func body(of id: UUID, stored: StoredNoteDocument) -> NoteRowSummary.Body {
        let revision = stored.revisionID, content = stored.content, plainText = stored.plainText
        if let kept = summaries.bodies[id], kept.revision == revision, kept.content == content, kept.plainText == plainText { return kept.body }
        let body = NoteRowSummary.body(of: stored)
        bodyDecodeCount += 1
        summaries.bodies[id] = (revision, content, plainText, body)
        return body
    }

    private func draftRow(_ session: NoteSession) -> AtticNoteRowModel {
        let document = session.engine.document()
        let summary = NoteRowSummary(document: document, filename: { _ in nil })
        let time = Self.time(session.lastEditAt ?? now(), now: now(), calendar: calendar)
        let excerpt = isSearching ? NoteSearchExcerpt.find(title: summary.title, tags: session.engine.tags,
            body: NoteTextExport.plainText(document), files: [], query: matchedQuery) : nil
        return AtticNoteRowModel(id: session.noteID, title: summary.title, time: time, needsAttention: true,
                                 preview: excerpt?.text ?? summary.preview, checklist: summary.checklist, images: summary.images,
                                 files: summary.files, spoken: summary.spoken(time: time, needsAttention: true)
                                    + (excerpt.map { ", match: \($0.text)" } ?? ""), searchMatch: excerpt?.match)
    }

    /// Today "09:40", this week "Mon", then "12 Sep" (and the year when it
    /// is not this year).
    static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
        AtticRelativeDateFormatting.editTime(date, now: now, calendar: calendar)
    }
}

/// What a row says about a note. A note with only images or files takes its
/// first file's name as its title and says "1 file" or "2 images".
///
/// The preview is the note's text without its formatting, read from the
/// blocks' kinds and styles (a heading, a list item, a quote, Mono) and
/// never by stripping patterns from the text: `__init__` in Mono, a URL
/// with `/__v1__/` or a paragraph that starts with "- " read as typed
/// (review P3, `d5e2c0d`). Emphasis is a mark beside the text, so the text
/// has none to strip.
struct NoteRowSummary: Equatable {
    var title: String
    var preview: String
    var checklist: (done: Int, total: Int)?
    var images: Int
    var files: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.preview == rhs.preview && lhs.images == rhs.images && lhs.files == rhs.files
            && lhs.checklist?.done == rhs.checklist?.done && lhs.checklist?.total == rhs.checklist?.total
    }

    /// One body line as a row reads it.
    struct Line: Equatable {
        enum Kind: Equatable { case text, listItem, checklist(checked: Bool), object }
        let text: String
        let kind: Kind

        /// A block's line: its text with no marker (the style says what it
        /// is); images, files, dividers and unsupported blocks are objects.
        init(_ block: NoteBlock) {
            switch block.kind {
            case .text:
                text = block.displayText.trimmingCharacters(in: .whitespaces)
                kind = block.style == "bullet" || block.style == "number" ? .listItem : .text
            case .checklist:
                text = block.displayText.trimmingCharacters(in: .whitespaces)
                kind = .checklist(checked: block.checked)
            case .table:
                // A table reads as its cells' text, in order.
                text = (block.table?.texts.flatMap { $0 } ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }.joined(separator: ", ")
                kind = .text
            case .image, .file, .divider, .opaque:
                text = ""
                kind = .object
            }
        }

        /// A line of text with no document behind it (stored bytes this build cannot read): as written, apart from the
        /// derived text's object lines and `[ ]` / `[x]` checklist lines.
        init(plain line: String) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "[Image]" || trimmed.hasPrefix("[File: ") || trimmed == "[Unsupported content]" {
                text = ""
                kind = .object
            } else if trimmed.hasPrefix("[ ] ") || trimmed.hasPrefix("[x] ") {
                text = String(trimmed.dropFirst(4))
                kind = .checklist(checked: trimmed.hasPrefix("[x] "))
            } else {
                text = trimmed
                kind = .text
            }
        }
    }

    /// What the preview and the checklist count take from the body: the
    /// first parts (about one line's worth) and the counts over the whole
    /// note. Small; the library keeps one per note revision.
    struct Body {
        private(set) var parts: [(text: String, isListItem: Bool)] = []
        private(set) var done = 0
        private(set) var total = 0

        init(_ lines: some Sequence<Line>) {
            var length = 0
            for line in lines {
                if case let .checklist(checked) = line.kind {
                    total += 1
                    if checked { done += 1 }
                }
                guard line.kind != .object, !line.text.isEmpty, length <= 160 else { continue }
                let isListItem = switch line.kind { case .listItem, .checklist: true; default: false }
                parts.append((line.text, isListItem))
                length += line.text.count + 1
            }
        }
    }

    /// The body of a stored note: its document's blocks or an unreadable document's derived text.
    @MainActor
    static func body(of note: NoteItem) -> Body {
        if note.usesDocumentFormat, let data = note.content, let document = NoteContentCodec.decode(data).document {
            return Body(document.blocks.dropFirst().lazy.map(Line.init))
        }
        return Body(note.plainText.components(separatedBy: "\n").dropFirst().lazy.map { Line(plain: $0) })
    }

    /// The body of a stored note read by id (`NoteStore.withStoredDocument`), as `body(of:)` reads it.
    @MainActor
    static func body(of stored: StoredNoteDocument) -> Body {
        if stored.usesDocumentFormat, let data = stored.content, let document = NoteContentCodec.decode(data).document {
            return Body(document.blocks.dropFirst().lazy.map(Line.init))
        }
        return Body(stored.plainText.components(separatedBy: "\n").dropFirst().lazy.map { Line(plain: $0) })
    }

    /// A library row's summary from the stored document read by id and its file rows' names.
    @MainActor
    init(title: String, stored: StoredNoteDocument, attachments: [NoteAttachmentName], body: Body) {
        let firstFile = stored.firstFileName ?? attachments.sorted { $0.sortIndex < $1.sortIndex }.first?.originalFilename
        self.init(title: title, body: body, images: stored.imageCount, files: stored.fileCount, firstFile: firstFile)
    }

    /// The same from the record alone.
    init(record: NoteRecord, attachments: [NoteAttachmentName], body: Body) {
        let firstFile = record.firstFileName ?? attachments.sorted { $0.sortIndex < $1.sortIndex }.first?.originalFilename
        self.init(title: record.title, body: body, images: record.imageCount, files: record.fileCount, firstFile: firstFile)
    }

    @MainActor
    init(note: NoteItem, attachments: [NoteAttachment], body: Body? = nil) {
        let images = note.imageCount, files = note.fileCount
        let firstFile = note.firstFileName ?? attachments.sorted { $0.sortIndex < $1.sortIndex }.first?.originalFilename
        self.init(title: note.title, body: body ?? Self.body(of: note), images: images, files: files, firstFile: firstFile)
    }

    @MainActor
    init(document: NoteDocument, filename: (UUID) -> String?) {
        let images = document.blocks.filter { $0.kind == .image }.count
        let files = document.blocks.filter { $0.kind == .file }.count
        let firstFile = document.blocks.first { $0.kind == .file }?.filename
            ?? document.blocks.first { $0.kind == .image }?.attachmentID.flatMap(filename)
        self.init(title: document.title, body: Body(document.blocks.dropFirst().lazy.map(Line.init)),
                  images: images, files: files, firstFile: firstFile)
    }

    private init(title: String, body: Body, images: Int, files: Int, firstFile: String?) {
        let previewParts = body.parts
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileOnly = cleanTitle.isEmpty && previewParts.isEmpty && images + files > 0
        self.title = !cleanTitle.isEmpty ? cleanTitle
            : fileOnly ? (firstFile ?? String(localized: "Untitled note")) : String(localized: "Untitled note")
        if fileOnly {
            let parts = [files > 0 ? (files == 1 ? String(localized: "1 file") : String(localized: "\(files) files")) : nil,
                         images > 0 ? (images == 1 ? String(localized: "1 image") : String(localized: "\(images) images")) : nil]
            preview = parts.compactMap { $0 }.joined(separator: ", ")
        } else {
            // A list reads as "Oat milk, Lemons, Rice"; other lines run on.
            var joined = ""
            for (index, part) in previewParts.enumerated() {
                if index > 0 { joined += previewParts[index - 1].isListItem && part.isListItem ? ", " : " " }
                joined += part.text
            }
            preview = joined
        }
        checklist = body.total > 0 ? (body.done, body.total) : nil
        self.images = images
        self.files = files
    }

    /// "Pricing page, edited 09:40, not saved, 1 of 3 checked, 1 image".
    func spoken(time: String, needsAttention: Bool) -> String {
        var parts = [title, String(localized: "edited \(time)")]
        if needsAttention { parts.append(String(localized: "not saved")) }
        if let checklist { parts.append(String(localized: "\(checklist.done) of \(checklist.total) checked")) }
        if images > 0 { parts.append(images == 1 ? String(localized: "1 image") : String(localized: "\(images) images")) }
        if files > 0 { parts.append(files == 1 ? String(localized: "1 file") : String(localized: "\(files) files")) }
        if !preview.isEmpty { parts.append(preview) }
        return parts.joined(separator: ", ")
    }
}
