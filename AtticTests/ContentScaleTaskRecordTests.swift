import AppKit
import Combine
import Observation
import SwiftUI
import SwiftData
import XCTest
@testable import Attic

/// The task store's value records (`TaskRecord`, `TaskRecordIndex`). The pages read these instead
/// of `TaskItem`s (design/content-scale-cause.md), so three things must hold: at every publish
/// the records equal the tasks the store shows and logs; the lists, families and lookups built
/// from records are the ones the store builds from its models; and reading them registers
/// nothing with Observation.
@MainActor
final class ContentScaleTaskRecordTests: XCTestCase {
    private final class Switch { var on = false }
    private final class Told: @unchecked Sendable { var value = false }
    private final class Clock { var value = Date(timeIntervalSince1970: 1_800_000_000) }
    private struct Refused: Error {}

    private func makeStore(failing: Switch = Switch(), clock: Clock = Clock()) throws -> TaskStore {
        try makeTestStore(now: { clock.value }, persist: { context in
            if failing.on { throw Refused() }
            try context.save()
        })
    }

    /// Every id the store has ever held in this test, so lookups are compared for gone ones too.
    private var known: Set<UUID> = []

    private func ids(_ tasks: [TaskItem]) -> [UUID] { tasks.map(\.id) }
    private func ids(_ records: [TaskRecord]) -> [UUID] { records.map(\.id) }

    /// The records against the models, everything a page asks: the two must give the same answer.
    private func assertInStep(_ store: TaskStore, _ step: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(store.recordCheckFailures, [], "\(step): a publish found records that differ from the shown tasks", file: file, line: line)
        XCTAssertEqual(store.shownRecordMismatches(), [], "\(step): the records differ from the shown tasks", file: file, line: line)
        XCTAssertEqual(try store.loggedRecordMismatches(), [], "\(step): the Done log's records differ from a fresh read", file: file, line: line)
        XCTAssertEqual(ids(store.shownRecords), ids(store.tasks), "\(step): the shown order", file: file, line: line)
        for scope in TaskScope.allCases {
            let models = store.snapshot(for: scope), records = store.recordSnapshot(for: scope)
            XCTAssertEqual(records.sections.map(\.status), models.sections.map(\.status), "\(step): \(scope) sections", file: file, line: line)
            XCTAssertEqual(records.sections.map { ids($0.tasks) }, models.sections.map { ids($0.tasks) }, "\(step): \(scope) order", file: file, line: line)
            XCTAssertEqual(records.visibleCount, models.visibleCount, "\(step): \(scope) visible", file: file, line: line)
            XCTAssertEqual(records.activeCount, models.activeCount, "\(step): \(scope) active", file: file, line: line)
            XCTAssertEqual(store.openItemRecordCount(for: scope, matching: "a", tags: .none),
                           store.openItemSearchCount(for: scope, matching: "a", tags: .none), "\(step): \(scope) find count", file: file, line: line)
        }
        XCTAssertEqual(ids(store.doneTodayRecords()), ids(store.doneTodayTasks()), "\(step): done today", file: file, line: line)
        for id in known {
            let model = store.task(withID: id), record = store.record(withID: id)
            XCTAssertEqual(record?.id, model?.id, "\(step): shown \(id)", file: file, line: line)
            let listed = store.listedTask(withID: id), listedRecord = store.listedRecord(withID: id)
            XCTAssertEqual(listedRecord?.id, listed?.id, "\(step): listed \(id)", file: file, line: line)
            if let listed, let listedRecord {
                XCTAssertEqual(listedRecord, TaskRecord(listed, replacing: listedRecord), "\(step): listed values \(id)", file: file, line: line)
            }
            XCTAssertEqual(ids(store.subtaskRecords(of: id)), ids(store.subtasks(of: id)), "\(step): family of \(id)", file: file, line: line)
            XCTAssertEqual(store.hasSubtaskRecords(id), store.hasSubtasks(id), "\(step): has family \(id)", file: file, line: line)
            XCTAssertEqual(store.attachmentOwnerRecordID(for: id), store.attachmentOwnerID(for: id), "\(step): file owner \(id)", file: file, line: line)
            XCTAssertEqual(ids(store.moveTargetRecords(forSubtask: id)), ids(store.moveTargets(forSubtask: id)), "\(step): move targets \(id)", file: file, line: line)
            if let model, let record {
                XCTAssertEqual(store.parentRecord(of: record)?.id, store.parent(of: model)?.id, "\(step): parent of \(id)", file: file, line: line)
                XCTAssertEqual(ids(store.orderGroupRecords(of: record)), ids(store.orderGroup(of: model)), "\(step): order group \(id)", file: file, line: line)
                XCTAssertEqual(store.matchesItemSearch(record, query: "a"), store.matchesItemSearch(model, query: "a"), "\(step): search \(id)", file: file, line: line)
            }
        }
        XCTAssertEqual(store.listedRecords(withIDs: known).map { Set($0.keys) }, store.listedTasks(withIDs: known).map { Set($0.keys) },
                       "\(step): listed batch", file: file, line: line)
        print("CSTREC step=\(step) shown=\(store.tasks.count) logged=\(store.recordIndex.logged.count) known=\(known.count)")
    }

    private func create(_ store: TaskStore, _ title: String, status: TaskStatus = .todo, parent: UUID? = nil) throws -> UUID {
        let task = try XCTUnwrap(store.create(title: title, status: status, parentID: parent), "harness: created \(title)")
        known.insert(task.id)
        return task.id
    }

    /// Every kind of write, a reload, a write from outside and a refused save: the records are in
    /// step at each publish and give the answers the models give.
    func testRecordsStayInStepWithTheShownAndLoggedTasks() throws {
        TaskStore.checksRecordsAtPublish = true
        defer { TaskStore.checksRecordsAtPublish = false }
        let failing = Switch(), clock = Clock()
        let store = try makeStore(failing: failing, clock: clock)
        var publishes = 0
        let subscription = store.$revision.sink { _ in publishes += 1 }
        defer { subscription.cancel() }

        let alpha = try create(store, "Alpha")
        let beta = try create(store, "Beta", status: .inProgress)
        let gamma = try create(store, "Gamma", status: .backlog)
        let child1 = try create(store, "Alpha part one", parent: alpha)
        let child2 = try create(store, "Alpha part two", parent: alpha)
        let finished = try create(store, "Already had")
        try assertInStep(store, "create")

        func task(_ id: UUID) throws -> TaskItem { try XCTUnwrap(store.task(withID: id), "harness: \(id) is shown") }
        XCTAssertTrue(store.rename(try task(beta), to: "Beta again"))
        try assertInStep(store, "rename")
        XCTAssertTrue(store.setPriority(.high, for: try task(gamma)))
        XCTAssertTrue(store.setTags(["home", "area"], for: try task(alpha)))
        XCTAssertTrue(store.update(try task(beta), dueDay: .some(DueDay(rawValue: "2031-03-04")), dueTimeMinutes: .some(600)))
        try assertInStep(store, "fields")
        XCTAssertEqual(store.record(withID: beta)?.dueTimeMinutes, 600)
        XCTAssertEqual(store.record(withID: alpha)?.tags, ["area", "home"])

        XCTAssertTrue(store.setStatus(.done, for: try task(child1)))
        XCTAssertTrue(store.setStatus(.inProgress, for: try task(gamma)))
        try assertInStep(store, "status")
        XCTAssertTrue(store.reorder(taskID: gamma, relativeTo: beta))
        try assertInStep(store, "reorder")
        XCTAssertTrue(store.reparentSubtask(child2, to: beta))
        try assertInStep(store, "reparent")
        XCTAssertTrue(store.reparentSubtask(child2, to: nil))
        try assertInStep(store, "promote")

        let copies = try XCTUnwrap(store.duplicate(taskIDs: [alpha]), "harness: duplicated")
        known.formUnion(copies.map(\.id))
        try assertInStep(store, "duplicate")

        // Finished, then logged by the daily cleanup; then back to Now.
        XCTAssertTrue(store.setStatus(.done, for: try task(finished)))
        XCTAssertTrue(store.completeFamily(taskID: alpha))
        try assertInStep(store, "complete")
        clock.value = clock.value.addingTimeInterval(3 * 24 * 60 * 60)
        XCTAssertGreaterThan(store.moveCompletedToDoneLog(before: clock.value), 0, "harness: the cleanup logged finished tasks")
        try assertInStep(store, "logged")
        XCTAssertNil(store.record(withID: finished))
        XCTAssertNotNil(store.listedRecord(withID: finished)?.doneLoggedAt, "a logged task is listed, from the records")
        store.resetDoneLookupCounts()
        _ = store.listedRecord(withID: finished); _ = store.listedRecords(withIDs: [finished, alpha, beta])
        XCTAssertEqual(store.doneIndividualLookupFetches + store.doneBatchLookupFetches, 0, "a listed record needs no read")
        XCTAssertTrue(store.restoreToNow(taskIDs: [finished]))
        try assertInStep(store, "restore to Now")

        // Recently Deleted and back.
        XCTAssertTrue(store.delete(taskIDs: [beta]))
        try assertInStep(store, "delete")
        XCTAssertNil(store.listedRecord(withID: beta))
        XCTAssertTrue(store.restoreDeleted(taskIDs: [beta]))
        try assertInStep(store, "restore deleted")
        XCTAssertTrue(store.delete(taskIDs: [alpha], includingDoneLog: true))
        try assertInStep(store, "delete a logged family")

        // A reload that changes nothing, then a write from another context and a reload.
        let before = store.shownRecords
        store.refresh()
        try assertInStep(store, "reload")
        XCTAssertEqual(store.shownRecords, before, "a reload that changed nothing leaves every record equal")
        let outside = ModelContext(store.container)
        let row = try XCTUnwrap(outside.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == gamma })).first)
        row.title = "Gamma from outside"
        row.updatedAt = clock.value.addingTimeInterval(1)
        try outside.save()
        store.refresh()
        try assertInStep(store, "outside write")
        XCTAssertEqual(store.record(withID: gamma)?.title, "Gamma from outside")

        // A refused save rolls back: the records show what is stored.
        failing.on = true
        XCTAssertFalse(store.rename(try task(gamma), to: "Never saved"))
        failing.on = false
        try assertInStep(store, "refused save")
        XCTAssertEqual(store.record(withID: gamma)?.title, "Gamma from outside")
        XCTAssertNil(store.create(title: ""), "harness: a blank title is refused")
        try assertInStep(store, "refused create")

        // The writes that change the shown list before their save, each with the save refused:
        // the list and the records come back to what is stored, in the same order.
        XCTAssertTrue(store.setStatus(.done, for: try task(gamma)))
        clock.value = clock.value.addingTimeInterval(3 * 24 * 60 * 60)
        let stored = ids(store.tasks)
        failing.on = true
        XCTAssertNil(store.create(title: "Never saved either"))
        try assertInStep(store, "refused new task")
        _ = store.duplicate(taskIDs: [gamma])
        try assertInStep(store, "refused duplicate")
        XCTAssertFalse(store.delete(taskIDs: [gamma]))
        try assertInStep(store, "refused delete")
        XCTAssertEqual(store.moveCompletedToDoneLog(before: clock.value), 0)
        try assertInStep(store, "refused log move")
        failing.on = false
        XCTAssertEqual(Set(ids(store.tasks)), Set(stored), "the refused writes left the shown tasks as stored")
        XCTAssertEqual(ids(store.shownRecords), ids(store.tasks), "and the records in the list's order")
        XCTAssertGreaterThan(store.moveCompletedToDoneLog(before: clock.value), 0, "harness: the same log move saves once allowed")
        try assertInStep(store, "log move after the refusals")
        XCTAssertGreaterThan(publishes, 20, "harness: the store published at each step")
    }

    /// Reading records, their families and their lists tells Observation nothing, while the same
    /// reads of the models do (the control).
    func testRecordReadsTellObservationNothing() throws {
        let store = try makeStore()
        let parent = try create(store, "Parent")
        _ = try create(store, "Child", parent: parent)
        for index in 0..<6 { _ = try create(store, "Task \(index)", status: index % 2 == 0 ? .todo : .backlog) }

        let control = Told()
        let models = withObservationTracking {
            store.snapshot(for: .tasks).sections.flatMap(\.tasks).map(\.title) + store.subtasks(of: parent).map(\.title)
        } onChange: { control.value = true }
        for task in store.tasks { task.pokeObserversForTesting() }
        XCTAssertTrue(control.value, "control: the same reads of the models are told of a change")

        let told = Told()
        let records = withObservationTracking {
            store.recordSnapshot(for: .tasks).sections.flatMap(\.tasks).map(\.title) + store.subtaskRecords(of: parent).map(\.title)
                + store.shownRecords.map(\.title) + store.doneTodayRecords().map(\.title)
                + [store.record(withID: parent)?.title, store.listedRecord(withID: parent)?.title].compactMap { $0 }
                + ["\(store.openItemRecordCount(for: .backlog, matching: "Task", tags: .none))"]
        } onChange: { told.value = true }
        for task in store.tasks { task.pokeObserversForTesting() }
        XCTAssertFalse(told.value, "a record read registered an observer on a task")
        XCTAssertEqual(Array(records.prefix(models.count)), models, "the records give the lists the models give")
    }

    /// An edit that leaves a task's family as it was moves that task's slot only: no structure
    /// and no scope is built again. A new task builds the structure once, on the next read.
    func testAnEditThatKeepsTheFamilyRebuildsNoStructure() throws {
        let store = try makeStore()
        let parent = try create(store, "Parent")
        let child = try create(store, "Child", parent: parent)
        let other = try create(store, "Other", status: .inProgress)
        func read() -> [[UUID]] {
            TaskScope.allCases.flatMap { store.recordSnapshot(for: $0).sections.map { $0.tasks.map(\.id) } } + [store.subtaskRecords(of: parent).map(\.id)]
        }
        _ = read()
        let index = store.recordIndex
        index.resetStructureBuilds()
        let snapshots = index.snapshotBuilds

        XCTAssertTrue(store.rename(try XCTUnwrap(store.task(withID: other)), to: "Other, renamed"))
        XCTAssertTrue(store.setStatus(.done, for: try XCTUnwrap(store.task(withID: child))))
        XCTAssertTrue(store.setStatus(.backlog, for: try XCTUnwrap(store.task(withID: other))))
        let after = read()
        XCTAssertEqual(index.structureBuilds, 0, "an edit that kept the family rebuilt the structure")
        XCTAssertEqual(index.snapshotBuilds, snapshots, "an edit that kept the family rebuilt a scope")
        XCTAssertEqual(after, TaskScope.allCases.flatMap { store.snapshot(for: $0).sections.map { $0.tasks.map(\.id) } } + [store.subtasks(of: parent).map(\.id)],
                       "the slots moved in place are where the models' lists put them")
        XCTAssertEqual(store.recordSnapshot(for: .backlog).sections.first?.tasks.first?.title, "Other, renamed")

        _ = try create(store, "New")
        _ = read()
        XCTAssertEqual(index.structureBuilds, 1, "a new task builds the structure once")
    }

    /// A row shown ahead of its save is a changed copy of a record, with the model's own rules.
    /// PR 98 fix round 1: the Done page's reads take the records the index already holds (every
    /// listed task has one, kept in step at each publish: `loggedRecordMismatches`). A Done
    /// keystroke, a page, a family and a subtask read build no record for an indexed task, and
    /// what they return equals a record built from a fresh read, after a rename too.
    func testDoneReadsBuildNoRecordForATaskTheIndexAlreadyHolds() throws {
        let clock = Clock()
        let store = try makeStore(clock: clock)
        var parents: [UUID] = []
        for index in 0..<30 { parents.append(try create(store, "Finished task \(index)")) }
        let family = parents[0]
        let children = [try create(store, "Logged child A", parent: family), try create(store, "Logged child B", parent: family)]
        for id in children + parents { XCTAssertTrue(store.setStatus(.done, forID: id), "harness: finished \(id)") }
        clock.value = clock.value.addingTimeInterval(3 * 24 * 60 * 60)
        XCTAssertGreaterThan(store.moveCompletedToDoneLog(before: clock.value), 0, "harness: the cleanup logged the finished tasks")
        let renamed = parents[5]
        XCTAssertTrue(store.updateListed([renamed], title: "Renamed finished"), "harness: renamed a logged task")
        try assertInStep(store, "done reads")
        for id in children + parents {
            XCTAssertNotNil(store.recordIndex.logged[id], "harness: every finished task is indexed in the Done log")
        }

        let model = TasksPageModel(library: AtticLibrary(tasks: store))
        model.select(tab: .done)
        model.loadDoneLogIfNeeded()
        _ = model.doneDays()
        store.rowRecordsBuilt = 0
        for query in ["F", "Fi", "Finished", "Renamed", "Logged", "zzzz-no-hit", ""] {
            model.doneSearch = query
            model.loadDoneLogIfNeeded()
            _ = model.doneDays()
            _ = model.doneSearchCount()
            XCTAssertEqual(store.rowRecordsBuilt, 0, "query \"\(query)\": records built for tasks the index holds")
            let shown = model.doneLogTasks
            let fresh = Dictionary(uniqueKeysWithValues: store.doneLogTasks(withIDs: shown.map(\.id)).tasks.map { ($0.id, TaskRecord($0)) })
            for record in shown {
                XCTAssertEqual(record, fresh[record.id], "query \"\(query)\": the page's record equals a fresh read's")
            }
            if query == "Finished" { XCTAssertGreaterThan(shown.count, 20, "harness: the query found the logged tasks") }
            if query == "Renamed" { XCTAssertEqual(shown.map(\.title), ["Renamed finished"], "the renamed task is found by its new title") }
            store.rowRecordsBuilt = 0
        }

        let page = store.indexedDoneLogRecordPage(limit: 40)
        XCTAssertGreaterThan(page.tasks.count, 20, "harness: the page read the log")
        let familyRead = store.doneLogFamilyRecords(ofParents: page.tasks.map(\.id))
        XCTAssertEqual(Set(familyRead.families[family]?.map(\.id) ?? []), Set(children), "the logged family")
        XCTAssertEqual(Set(store.doneLogSubtaskRecords(of: family).map(\.id)), Set(children), "the logged subtasks")
        XCTAssertEqual(Set(try store.readListedSubtaskRecords(of: family).map(\.id)), Set(children), "the listed subtasks")
        XCTAssertEqual(store.doneLogRecords(withIDs: [renamed]).tasks.map(\.title), ["Renamed finished"])
        XCTAssertEqual(store.rowRecordsBuilt, 0, "the page, family and subtask reads built records for indexed tasks")
        for child in familyRead.families[family] ?? [] {
            XCTAssertEqual(child, store.recordIndex.logged[child.id], "a family's record is the indexed one")
        }
    }

    /// PR 98's full run 46373702156 (UI: `testDoneRowsAreDeletedAndRenamedWithTheirKeys`, "the
    /// title is saved") on the page model, with the UI test's seed: delete a Done row, undo it,
    /// then rename another Done row. The rename is saved, in the records and on the Done page.
    func testADoneRowRenamedAfterADeleteAndItsUndoIsSavedAndShown() throws {
        let container = try PersistenceController.makeContainer(inMemory: true, cloudSyncEnabled: false)
        try TasksPagePreview.seedDemo(in: container)
        let store = TaskStore(container: container)
        let model = TasksPageModel(library: AtticLibrary(tasks: store))
        model.select(tab: .done)
        model.loadDoneLogIfNeeded()
        func logged(_ title: String) -> UUID? { model.doneLogTasks.first { $0.title == title }?.id }
        let payRent = try XCTUnwrap(logged("Pay rent"), "harness: the seed's Done log")
        let bank = try XCTUnwrap(logged("Call the bank"), "harness: the seed's Done log")
        model.selectOnly(payRent)
        XCTAssertTrue(model.delete([payRent]).isApplied, "⌫ deletes the Done row")
        model.loadDoneLogIfNeeded()
        XCTAssertNil(logged("Pay rent"), "the deleted row left the log")
        XCTAssertTrue(model.undo().isApplied, "⌘Z")
        model.loadDoneLogIfNeeded()
        XCTAssertNotNil(logged("Pay rent"), "⌘Z put it back in the log")
        XCTAssertEqual(try store.loggedRecordMismatches(), [], "the Done log's records after the undo")
        XCTAssertNotNil(store.listedRecord(withID: bank), "the other Done task is still listed after the undo")

        model.selectOnly(bank)
        model.beginEditingTitle(bank)
        XCTAssertEqual(model.editingTitleID, bank, "Return edits the Done title")
        model.titleEdit = TaskAddBarText(text: "Call the bank again")
        XCTAssertTrue(model.commitTitle(), "the rename saved (failure: \(String(describing: model.failedSave)))")
        model.loadDoneLogIfNeeded()
        XCTAssertEqual(store.doneLogTasks(withIDs: [bank]).tasks.first?.title, "Call the bank again", "the saved title")
        XCTAssertEqual(store.listedRecord(withID: bank)?.title, "Call the bank again", "the record's title")
        XCTAssertEqual(logged("Call the bank again"), bank, "the Done page shows the saved title")
        XCTAssertEqual(store.listedRecord(withID: bank)?.status, .done, "and the task stays done")
    }

    /// PR 98 fix round 2: the same steps on a hosted Tasks page, through the row's title field and
    /// its Return (the page's commit, `commitTitleAcknowledged`), with the Done rows drawn. The Done
    /// list was cached on the loaded ids and the store's revision (`DoneKey`): the save's revision
    /// moment brought the drawn rows up from the records loaded before it, and the Done log's
    /// reload then put in fresh records under the same ids, so the page kept the old title.
    func testADoneRowRenamedInItsFieldOnAHostedPageShowsTheSavedTitle() throws {
        let container = try PersistenceController.makeContainer(inMemory: true, cloudSyncEnabled: false)
        try TasksPagePreview.seedDemo(in: container)
        let store = TaskStore(container: container)
        let model = TasksPageModel(library: AtticLibrary(tasks: store))
        let size = CGSize(width: 344, height: 520)
        let host = NSHostingView(rootView: TasksPage(model: model, store: store,
            layout: PanelPageLayout(cornerSize: 52, panelSize: size), addBarFocused: .constant(false))
            .frame(width: size.width, height: size.height).atticDesign(.default))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.close() }
        // The main queue drains (an expectation, no fixed wait): queued row-state syncs and
        // the page's updates run, then the host lays out.
        func update() {
            let drained = expectation(description: "main queue drained")
            DispatchQueue.main.async { drained.fulfill() }
            wait(for: [drained], timeout: 5)
            host.layoutSubtreeIfNeeded()
        }
        func titleField(in view: NSView) -> AtticTokenTextView? {
            if let field = view as? AtticTokenTextView, field.accessibilityIdentifier() == "AtticTitleField" { return field }
            for child in view.subviews { if let found = titleField(in: child) { return found } }
            return nil
        }
        func drawnTitles() -> [String] { model.doneDays().flatMap { $0.rows.map(\.model.title) } }
        update()
        model.select(tab: .done); update()
        model.loadDoneLogIfNeeded(); update()
        func logged(_ title: String) -> UUID? { model.doneLogTasks.first { $0.title == title }?.id }
        let payRent = try XCTUnwrap(logged("Pay rent"), "harness: the seed's Done log")
        let bank = try XCTUnwrap(logged("Call the bank"), "harness: the seed's Done log")
        XCTAssertTrue(drawnTitles().contains("Call the bank"), "harness: the Done page draws the log")

        // ⌫ and ⌘Z, as the UI test does.
        model.selectOnly(payRent)
        XCTAssertTrue(model.delete([payRent]).isApplied, "⌫ deletes the Done row"); update()
        XCTAssertTrue(model.undo().isApplied, "⌘Z"); update()
        XCTAssertTrue(drawnTitles().contains("Pay rent"), "⌘Z put it back on the Done page")

        // Return edits the title; the field takes the new words and Return saves them.
        model.selectOnly(bank)
        model.beginEditingTitle(bank); update()
        waitForTestOperation("the Done row's title field") { host.layoutSubtreeIfNeeded(); return titleField(in: host) != nil }
        let field = try XCTUnwrap(titleField(in: host), "Return edits a Done title: the row shows its field")
        field.selectAll(nil)
        field.insertText("Call the bank again", replacementRange: field.selectedRange())
        update()
        let returnKey = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil, characters: "\r",
                                                       charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        field.keyDown(with: returnKey)
        // The page's commit is acknowledged first and saved about 20 ms later.
        waitForTestOperation("the acknowledged rename's save") { store.listedRecord(withID: bank)?.title != "Call the bank" }
        update()

        XCTAssertNil(model.editingTitleID, "Return closed the editor")
        XCTAssertEqual(store.listedRecord(withID: bank)?.title, "Call the bank again", "the title is saved")
        XCTAssertEqual(model.doneLogTasks.first { $0.id == bank }?.title, "Call the bank again", "the Done log's loaded record")
        XCTAssertTrue(drawnTitles().contains("Call the bank again"),
                      "the Done page draws the saved title (drawn: \(drawnTitles()))")
        XCTAssertFalse(drawnTitles().contains("Call the bank"), "and not the old one")
    }

    func testARecordCopyFollowsTheModelsRules() throws {
        let store = try makeStore()
        let id = try create(store, "Dated")
        XCTAssertTrue(store.update(try XCTUnwrap(store.task(withID: id)), dueDay: .some(DueDay(rawValue: "2031-03-04")), dueTimeMinutes: .some(90)))
        var copy = try XCTUnwrap(store.record(withID: id))
        XCTAssertEqual(copy.dueTimeMinutes, 90)
        copy.dueDay = nil
        XCTAssertNil(copy.dueTimeMinutesRaw, "clearing the day clears the clock, as on the model")
        copy.status = .done
        copy.tags = ["b", "a"]
        XCTAssertEqual(copy.statusRaw, TaskStatus.done.rawValue)
        XCTAssertEqual(copy.tags, ["a", "b"])
        XCTAssertNotEqual(copy, store.record(withID: id), "the copy is its own value")
        XCTAssertEqual(store.record(withID: id)?.dueTimeMinutes, 90, "the store's record is untouched")
    }
}
